/**
 * Durable snapshot of the planner for the installed iOS app.
 *
 * Spread stays local-first: web storage in the app's WebView is still the live store. iOS can
 * discard WebView storage (low disk space, a reset of the WebView's data), so the app also keeps
 * a copy of every `spread.*` key in a file under the app's own Library folder. At launch, if web
 * storage holds no planner data at all and a valid snapshot exists, the snapshot is put back.
 * Nothing is read from the snapshot while web storage has data, so the normal path is unchanged.
 *
 * Two files are written in turn, so an interrupted write can never take out the only good copy.
 */
import { STORE_KEY } from "./model.ts";
import { CAPTURE_STORAGE_SCHEMA, rotateStoredCapture } from "./local-capture.ts";
import { PROFILES_KEY } from "./profiles.ts";
import { SCHEMA_KEY } from "./schema.ts";

export const MIRROR_VERSION = 1;

export type MirrorSlot = "a" | "b";

export type MirrorAdapter = {
  read(slot: MirrorSlot): Promise<string | null>;
  write(slot: MirrorSlot, text: string): Promise<void>;
};

export type KeyStore = {
  readonly length: number;
  key(index: number): string | null;
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
};

export type MirrorEnvelope = {
  kind: "spread-mirror";
  version: typeof MIRROR_VERSION;
  seq: number;
  savedAt: string;
  entries: Record<string, string>;
};

/** Every key the planner owns: `spread.*` plus the accent key, which predates the dotted names. */
export function isMirrorKey(key: string): boolean {
  return key === "spread-accent" || key.startsWith("spread.");
}

/** Keys that hold planner content (the roster or a profile's weeks), as opposed to settings. */
export function isPlannerKey(key: string): boolean {
  return (
    key === PROFILES_KEY ||
    key === "spread.people" ||
    key === STORE_KEY ||
    key.startsWith(`${STORE_KEY}.`)
  );
}

export function hasPlannerData(storage: KeyStore): boolean {
  for (let index = 0; index < storage.length; index += 1) {
    const key = storage.key(index);
    if (key && isPlannerKey(key)) return true;
  }
  return false;
}

export function collectEntries(storage: KeyStore): Record<string, string> {
  const entries: Record<string, string> = {};
  for (let index = 0; index < storage.length; index += 1) {
    const key = storage.key(index);
    if (!key || !isMirrorKey(key)) continue;
    const value = storage.getItem(key);
    if (typeof value === "string") entries[key] = value;
  }
  return entries;
}

export function buildEnvelope(storage: KeyStore, seq: number, savedAt: Date): MirrorEnvelope {
  return {
    kind: "spread-mirror",
    version: MIRROR_VERSION,
    seq,
    savedAt: savedAt.toISOString(),
    entries: collectEntries(storage),
  };
}

export function parseEnvelope(text: string | null): MirrorEnvelope | null {
  if (!text) return null;
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch {
    return null;
  }
  if (!raw || typeof raw !== "object") return null;
  const file = raw as Record<string, unknown>;
  if (file.kind !== "spread-mirror" || file.version !== MIRROR_VERSION) return null;
  if (typeof file.seq !== "number" || !Number.isFinite(file.seq) || file.seq < 0) return null;
  if (typeof file.savedAt !== "string") return null;
  const entries = file.entries;
  if (!entries || typeof entries !== "object" || Array.isArray(entries)) return null;
  const clean: Record<string, string> = {};
  for (const [key, value] of Object.entries(entries as Record<string, unknown>)) {
    if (typeof value !== "string" || !isMirrorKey(key)) return null;
    clean[key] = value;
  }
  if (!Object.keys(clean).some(isPlannerKey)) return null;
  return {
    kind: "spread-mirror",
    version: MIRROR_VERSION,
    seq: file.seq,
    savedAt: file.savedAt,
    entries: clean,
  };
}

export function newestEnvelope(texts: (string | null)[]): MirrorEnvelope | null {
  let best: MirrorEnvelope | null = null;
  for (const text of texts) {
    const candidate = parseEnvelope(text);
    if (!candidate) continue;
    if (
      !best ||
      candidate.seq > best.seq ||
      (candidate.seq === best.seq && candidate.savedAt > best.savedAt)
    )
      best = candidate;
  }
  return best;
}

export function restoreEntries(storage: KeyStore, entries: Record<string, string>): number {
  let failed = 0;
  for (const [key, value] of Object.entries(entries)) {
    if (!isMirrorKey(key)) continue;
    try {
      storage.setItem(key, value);
    } catch {
      failed += 1;
    }
  }
  return failed;
}

export type RestoreResult = { restored: boolean; seq: number };

/**
 * Put the snapshot back only when web storage has no planner data. `cancelled` lets a caller
 * that gave up waiting (see `prepareNativeStorage`) stop a late restore from landing after the
 * planner has already opened.
 */
export async function restoreIfEmpty(
  storage: KeyStore,
  adapter: MirrorAdapter,
  cancelled: () => boolean = () => false,
  observed?: (snapshot: MirrorEnvelope) => void,
): Promise<RestoreResult> {
  const [a, b] = await Promise.all([
    adapter.read("a").catch(() => null),
    adapter.read("b").catch(() => null),
  ]);
  const newest = newestEnvelope([a, b]);
  const seq = newest?.seq ?? 0;
  if (newest) observed?.(newest);
  if (!newest || hasPlannerData(storage) || cancelled()) return { restored: false, seq };
  const entries = { ...newest.entries };
  const version = entries[SCHEMA_KEY];
  if (version !== undefined && Number(version) >= CAPTURE_STORAGE_SCHEMA) {
    // Refuse recovery of newer profile bodies unless their downgrade guard is in place.
    if (restoreEntries(storage, { [SCHEMA_KEY]: version }) !== 0) return { restored: false, seq };
    delete entries[SCHEMA_KEY];
  }
  for (const [key, value] of Object.entries(entries)) {
    if (key !== STORE_KEY && !key.startsWith(`${STORE_KEY}.`)) continue;
    // Older mirror bytes may have omitted a later receipt. Keep recovered data but revoke
    // the old capture tokens before the planner can accept another request.
    try { entries[key] = rotateStoredCapture(value); }
    catch { /* Preserve unreadable raw data for the existing on-device recovery flow. */ }
  }
  restoreEntries(storage, entries);
  return { restored: hasPlannerData(storage), seq };
}

export type MirrorWriter = {
  /** Note a change. Writes after `delayMs`, and a burst of changes shares one write. */
  schedule(): void;
  /** Write now (the app is going to the background). Resolves when the write has settled. */
  flush(): Promise<void>;
  /** Verify the exact checked profile snapshot in the next slot before acknowledging capture. */
  confirm(key: string, value: string): Promise<boolean>;
};

export function createMirrorWriter(
  storage: KeyStore,
  adapter: MirrorAdapter,
  options: { seq: number; delayMs?: number; now?: () => Date },
): MirrorWriter {
  const delayMs = options.delayMs ?? 1000;
  const now = options.now ?? (() => new Date());
  let seq = options.seq;
  let dirty = false;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let chain: Promise<void> = Promise.resolve();

  function run(expected?: { key: string; value: string }): Promise<boolean> {
    const operation = chain.then(async () => {
      if (!dirty && !expected) return true;
      try {
        // Never replace a good snapshot with one that holds no planner data.
        if (!hasPlannerData(storage)) return false;
        const snapshot = buildEnvelope(storage, seq + 1, now());
        if (expected && snapshot.entries[expected.key] !== expected.value) return false;
        dirty = false;
        const slot = snapshot.seq % 2 === 0 ? "a" : "b";
        const text = JSON.stringify(snapshot);
        await adapter.write(slot, text);
        if (expected && await adapter.read(slot) !== text) {
          dirty = true;
          return false;
        }
        seq = snapshot.seq;
        return true;
      } catch {
        dirty = true;
        return false;
      }
    });
    chain = operation.then(() => undefined);
    return operation;
  }

  return {
    schedule() {
      dirty = true;
      if (timer !== null) return;
      timer = setTimeout(() => {
        timer = null;
        void run();
      }, delayMs);
    },
    flush() {
      if (timer !== null) {
        clearTimeout(timer);
        timer = null;
      }
      return run().then(() => undefined);
    },
    confirm(key, value) {
      return run({ key, value });
    },
  };
}

// --- Device glue: the only part that touches Capacitor. -------------------------------------

let writer: MirrorWriter | null = null;
let preparing: Promise<{ restored: boolean }> | null = null;

const changeListeners = new Set<() => void>();

/** Hear about every planner write (the iCloud backup uses this). Returns the unsubscribe. */
export function onStorageChanged(listener: () => void) {
  changeListeners.add(listener);
  return () => {
    changeListeners.delete(listener);
  };
}

/** Called whenever planner data is written to web storage. A no-op until the mirror is running. */
export function notifyStorageChanged() {
  writer?.schedule();
  for (const listener of changeListeners) {
    try {
      listener();
    } catch {
      /* a listener must never break a save */
    }
  }
}

/** Called when the app is going to the background. */
export function flushMirror() {
  if (writer) void writer.flush();
}

export async function confirmCaptureMirror(key: string, value: string): Promise<boolean> {
  return writer ? writer.confirm(key, value) : false;
}

async function filesystemAdapter(): Promise<MirrorAdapter> {
  const { Filesystem, Directory, Encoding } = await import("@capacitor/filesystem");
  // Debug simulator fixtures use a fresh WebKit store. Keep their mirrors equally isolated.
  const audit = (window as Window & { __SpreadAuditMirrorNamespace?: string }).__SpreadAuditMirrorNamespace;
  const prefix = audit && /^[a-f0-9-]{36}$/i.test(audit) ? `spread-audit-${audit}` : "spread-mirror";
  const path = (slot: MirrorSlot) => `${prefix}-${slot}.json`;
  return {
    async read(slot) {
      try {
        const result = await Filesystem.readFile({
          path: path(slot),
          directory: Directory.Library,
          encoding: Encoding.UTF8,
        });
        return typeof result.data === "string" ? result.data : null;
      } catch {
        return null;
      }
    },
    async write(slot, text) {
      // Only the Debug iOS harness injects this flag before document startup.
      if ((window as Window & { __SpreadDisableMirror?: boolean }).__SpreadDisableMirror === true)
        throw new Error("Mirror writer disabled by negative-control harness");
      await Filesystem.writeFile({
        path: path(slot),
        data: text,
        directory: Directory.Library,
        encoding: Encoding.UTF8,
      });
    },
  };
}

import { PINNED_PREFIX, pinsToDelete } from "./pins.ts";

export type PinnedCopy = { name: string; label: string; savedAt: string };

/**
 * Keep a labelled copy of the planner that is never overwritten: every copy gets its own
 * timestamped name, the 15 most recent are kept. Resolves true only once the file has been read
 * back and matches, so a caller that is about to do something destructive can refuse when it is
 * false. `entries` must already be copied, because the write happens later.
 */
export async function pinSnapshot(
  label: string,
  entries: Record<string, string>,
): Promise<boolean> {
  try {
    const safe = label.replace(/[^a-z0-9-]/gi, "-");
    const { Filesystem, Directory, Encoding } = await import("@capacitor/filesystem");
    const savedAt = new Date().toISOString();
    const text = JSON.stringify({ kind: "spread-pinned", version: 1, label, savedAt, entries });
    const path = `${PINNED_PREFIX}${savedAt.replace(/[^0-9]/g, "")}-${safe}.json`;
    await Filesystem.writeFile({
      path,
      data: text,
      directory: Directory.Library,
      encoding: Encoding.UTF8,
    });
    const back = await Filesystem.readFile({
      path,
      directory: Directory.Library,
      encoding: Encoding.UTF8,
    });
    if (back.data !== text) return false;
    await prunePinned().catch(() => undefined);
    return true;
  } catch {
    return false;
  }
}

async function pinnedFiles(): Promise<string[]> {
  const { Filesystem, Directory } = await import("@capacitor/filesystem");
  const { files } = await Filesystem.readdir({ path: "", directory: Directory.Library });
  return files
    .map((file) => file.name)
    .filter((name) => name.startsWith(PINNED_PREFIX) && name.endsWith(".json"))
    .sort();
}

async function prunePinned(): Promise<void> {
  const { Filesystem, Directory } = await import("@capacitor/filesystem");
  for (const name of pinsToDelete(await pinnedFiles())) {
    await Filesystem.deleteFile({ path: name, directory: Directory.Library }).catch(
      () => undefined,
    );
  }
}

/** Safety copies kept on this device, newest first. */
export async function listPinned(): Promise<PinnedCopy[]> {
  try {
    const out: PinnedCopy[] = [];
    for (const name of (await pinnedFiles()).reverse()) {
      const read = await readPinned(name);
      if (read) out.push({ name, label: read.label, savedAt: read.savedAt });
    }
    return out;
  } catch {
    return [];
  }
}

export async function readPinned(
  name: string,
): Promise<{ label: string; savedAt: string; entries: Record<string, string> } | null> {
  try {
    if (!name.startsWith(PINNED_PREFIX) || name.includes("/")) return null;
    const { Filesystem, Directory, Encoding } = await import("@capacitor/filesystem");
    const read = await Filesystem.readFile({
      path: name,
      directory: Directory.Library,
      encoding: Encoding.UTF8,
    });
    const parsed = JSON.parse(String(read.data)) as {
      kind?: string;
      label?: string;
      savedAt?: string;
      entries?: Record<string, string>;
    };
    if (parsed.kind !== "spread-pinned" || !parsed.entries || typeof parsed.entries !== "object")
      return null;
    return {
      label: String(parsed.label ?? ""),
      savedAt: String(parsed.savedAt ?? ""),
      entries: parsed.entries,
    };
  } catch {
    return null;
  }
}

function timeout<T>(work: Promise<T>, ms: number): Promise<T | "timeout"> {
  return new Promise((resolve) => {
    const timer = setTimeout(() => resolve("timeout"), ms);
    work.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      () => {
        clearTimeout(timer);
        resolve("timeout");
      },
    );
  });
}

/** Launch may stop waiting for a slow plugin, but persistence must still start when it answers.
 * Cancellation gates restoration only; it never disables the future writer. */
export async function prepareMirrorSession(
  storage: KeyStore,
  adapter: MirrorAdapter,
  waitMs: number,
  onWriter: (writer: MirrorWriter) => void,
  recovery?: {
    protect(snapshot: MirrorEnvelope): Promise<boolean>;
    notice(protectedCopy: boolean): void;
  },
): Promise<{ restored: boolean }> {
  let gaveUp = false;
  const hadData = hasPlannerData(storage);
  let observed: MirrorEnvelope | null = null;
  const restoring = restoreIfEmpty(
    storage,
    adapter,
    () => gaveUp,
    (snapshot) => {
      observed = snapshot;
    },
  );
  const start = async (result: RestoreResult) => {
    if (observed && ((gaveUp && !hadData) || snapshotWouldLosePlannerEntries(observed, storage))) {
      let protectedCopy = false;
      try {
        protectedCopy = (await recovery?.protect(observed)) ?? false;
      } catch {
        /* keep the old mirror */
      }
      recovery?.notice(protectedCopy);
      if (!protectedCopy) return;
    }
    const next = createMirrorWriter(storage, adapter, { seq: result.seq });
    onWriter(next);
    next.schedule();
  };
  const result = await timeout(restoring, waitMs);
  if (result === "timeout") {
    gaveUp = true;
    void restoring.then(start).catch(() => undefined);
    return { restored: false };
  }
  await start(result);
  return { restored: result.restored };
}

function snapshotWouldLosePlannerEntries(snapshot: MirrorEnvelope, storage: KeyStore): boolean {
  const ids = (text: string | null | undefined): string[] => {
    try {
      const rows: unknown = JSON.parse(text ?? "[]");
      return Array.isArray(rows)
        ? rows.flatMap((row) => (row && typeof row.id === "string" ? [row.id] : []))
        : [];
    } catch {
      return [];
    }
  };
  const oldIds = ids(snapshot.entries[PROFILES_KEY]);
  const currentIds = new Set(ids(storage.getItem(PROFILES_KEY)));
  if (oldIds.some((id) => !currentIds.has(id))) return true;
  return Object.entries(snapshot.entries).some(
    ([key, value]) =>
      isPlannerKey(key) &&
      (storage.getItem(key) === null || (oldIds.length === 0 && storage.getItem(key) !== value)),
  );
}

let recoveryNotice: string | null = null;
const recoveryListeners = new Set<() => void>();
export const getNativeRecoveryNotice = () => recoveryNotice;
export function onNativeRecoveryNotice(listener: () => void) {
  recoveryListeners.add(listener);
  return () => {
    recoveryListeners.delete(listener);
  };
}
function announceRecovery(protectedCopy: boolean) {
  recoveryNotice = protectedCopy
    ? "An earlier plan was found and saved as a verified safety copy. Open Backup and restore to review it."
    : "An earlier plan is protected in storage. Automatic backups are paused. Free storage and reopen Spread to recover it safely.";
  for (const listener of recoveryListeners) {
    try {
      listener();
    } catch {
      /* presentation cannot break storage */
    }
  }
}

/**
 * Run once at launch, before the planner reads web storage. Restores a snapshot if web storage
 * was emptied, then starts keeping the snapshot current. Never blocks launch for long and never
 * throws: if anything goes wrong the planner simply opens from web storage as it always did.
 */
export function prepareNativeStorage(
  storage?: KeyStore,
  waitMs = 3000,
): Promise<{ restored: boolean }> {
  preparing ??= (async () => {
    try {
      const target = storage ?? window.localStorage;
      const adapter = await filesystemAdapter();
      return await prepareMirrorSession(
        target,
        adapter,
        waitMs,
        (next) => {
          writer = next;
        },
        {
          protect: (snapshot) => pinSnapshot("Recovered-native-plan", snapshot.entries),
          notice: announceRecovery,
        },
      );
    } catch {
      return { restored: false };
    }
  })();
  return preparing;
}
