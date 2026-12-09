import { z } from "zod";

export const CAPTURE_STORAGE_SCHEMA = 6;
// These limits also bound the payload that can cross the native bridge.
const identifier = z.string().min(1).max(200);
const captureID = z.uuid().transform((value) => value.toLowerCase());
const instant = z.iso.datetime().refine((value) => Number.isFinite(Date.parse(value)));
const day = z.iso.date();
export const TASK_ESTIMATE_CHOICES = [15, 30, 45, 60, 90, 120, 180, 240, 480] as const;

const actualDay = z.strictObject({ day, seconds: z.number().int().min(1).max(90_000) });
const actualDays = z.array(actualDay).min(1).max(8).refine((days) =>
  days.every((entry, index) => index === 0 || days[index - 1].day < entry.day) &&
  days.reduce((total, entry) => total + entry.seconds, 0) <= 7 * 86_400);

const storedDays = z.array(actualDay.extend({
  seconds: z.number().int().min(0).max(90_000), revision: z.number().int().nonnegative().optional(),
})).min(1).max(8)
  .refine((days) => days.every((entry, index) => index === 0 || days[index - 1].day < entry.day));

export const actualTimeCorrection = z.strictObject({
  id: identifier, generation: captureID, day, revision: z.number().int().nonnegative(),
  fromSeconds: z.number().int().min(0).max(90_000), toSeconds: z.number().int().min(0).max(90_000),
});
export type ActualTimeCorrection = z.infer<typeof actualTimeCorrection>;

export const localCaptureRequest = z.strictObject({
  version: z.literal(1),
  id: captureID,
  profileId: identifier,
  destinationId: identifier,
  generation: captureID,
  capturedAt: instant,
  payload: z.discriminatedUnion("type", [
    z.strictObject({ type: z.literal("fixedTime"), day, minutes: z.literal([15, 30, 60]) }),
    z.strictObject({ type: z.literal("trackedTime"), days: actualDays }),
    z.strictObject({
      type: z.literal("calendarTask"),
      day,
      summary: z.string().trim().min(1).max(4096).regex(/^[^\r\n\v\f\u0085\u2028\u2029]+$/u),
      notes: z.string().max(18_432).refine((value) => value.trim().length > 0),
      estimateMinutes: z.literal(TASK_ESTIMATE_CHOICES).optional(),
    }),
  ]),
});

export type LocalCapture = z.infer<typeof localCaptureRequest>;

const receipt = z.strictObject({
  id: captureID,
  generation: captureID,
  digest: z.string().regex(/^[0-9a-f]{64}$/),
  effectId: identifier,
});

const actual = z.strictObject({
  id: identifier,
  roleId: identifier,
  capturedAt: instant,
  days: storedDays,
});

export const captureLedgerSchema = z.strictObject({
  version: z.literal(1),
  generation: captureID,
  receipts: z.array(receipt),
  actualTime: z.array(actual),
}).refine((ledger) => {
  const receiptIds = new Set(ledger.receipts.map((item) => `${item.generation}/${item.id}`));
  const effects = new Set(ledger.receipts.map((item) => item.effectId));
  const actualIds = new Set(ledger.actualTime.map((item) => item.id));
  return receiptIds.size === ledger.receipts.length && effects.size === ledger.receipts.length &&
    actualIds.size === ledger.actualTime.length && ledger.actualTime.every((item) => effects.has(item.id));
});

export type CaptureLedger = z.infer<typeof captureLedgerSchema>;
export type CaptureReceipt = z.infer<typeof receipt>;
export type CaptureContext = {
  profileId: string;
  generation: string;
  week: string;
  destinations: { id: string; name: string; actualSeconds: number; budgetSeconds: number; placedSeconds: number }[];
  history: { id: string; roleId: string; day: string; seconds: number; revision: number }[];
};
export type CaptureFailure =
  | "not-ready" | "stale-profile" | "stale-capture" | "no-role" | "request-id-reused"
  | "save-failed" | "capture-mirror-unavailable" | "capture-unavailable" | "stale-time-entry";
export type CaptureResult = { ok: true; receipt: CaptureReceipt } | { ok: false; error: CaptureFailure };

export function newCaptureGeneration(previous?: CaptureLedger): CaptureLedger {
  return { version: 1, actualTime: [], receipts: [], ...previous, generation: crypto.randomUUID() };
}

/** Restore retains the effect/receipt history and revokes native commands from the earlier timeline. */
export function rotateStoredCapture(text: string): string {
  const data = JSON.parse(text);
  if (data?.capture === undefined) return text;
  return JSON.stringify({ ...data, capture: newCaptureGeneration(captureLedgerSchema.parse(data.capture)) });
}
