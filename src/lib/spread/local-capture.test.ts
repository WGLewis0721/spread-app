import assert from "node:assert/strict";
import test from "node:test";
import { installBrowser } from "../../test-support/browser-env.ts";
import { collectFullPayload, fullBackupText, parseFullBackup, planRestoreAsNew } from "./backup.ts";
import { normalizeData, weekKey } from "./model.ts";
import { CURRENT_SCHEMA, SCHEMA_KEY } from "./schema.ts";
import { createMirrorWriter, restoreIfEmpty, type MirrorSlot } from "./native-mirror.ts";
import { noteSaved } from "./local-status.ts";
import { projectNativeV2 } from "./native-v2-projection.ts";

const storage = installBrowser();
const { useSpread } = await import("./store.ts");
const { createNativeV2Dispatcher } = await import("./native-v2-dispatch.ts");

async function setup(confirm?: (key: string, body: string) => Promise<boolean>) {
  storage.map.clear();
  storage.failWhen = null;
  noteSaved();
  storage.setItem(SCHEMA_KEY, String(CURRENT_SCHEMA));
  useSpread.setState({ ready: true, profiles: [], activeId: null });
  assert.equal(useSpread.getState().addProfile("Capture"), true);
  const profile = useSpread.getState().profiles[0];
  const router = createNativeV2Dispatcher("capture", confirm);
  const command = (action: unknown, owner = router) => {
    const read = owner.read()!;
    return {
      protocolVersion: 1, requestId: crypto.randomUUID(), sessionId: read.sessionId,
      expectedRevision: read.revision, expectedWeek: read.envelope.snapshot.weekKey,
      expectedProfileId: read.envelope.profileId, action,
    };
  };
  const reply = await router.dispatch(command({ type: "captureContext" }));
  assert.ok(reply.captureContext);
  const input = (payload: unknown) => ({
    version: 1, id: crypto.randomUUID(), generation: reply.captureContext!.generation,
    profileId: profile.id, destinationId: reply.captureContext!.destinations[0].id,
    capturedAt: "2026-12-08T19:00:00Z", payload,
  });
  const saved = () => normalizeData(JSON.parse(storage.getItem(profile.store)!));
  return { router, command, input, saved, profile };
}

test("calendar task and receipt save together, with retries after restart or deletion", async () => {
  const { router, command, input, saved, profile } = await setup();
  const capture = input({ type: "calendarTask", day: "2026-12-09", summary: "Design review", notes: "Original: 50 minutes\nLocation: Studio" });
  const action = { type: "saveLocalCapture", capture };
  const [first, second] = await Promise.all([router.dispatch(command(action)), router.dispatch(command(action))]);
  assert.ok(first.captureReceipt);
  assert.deepEqual(second.captureReceipt, first.captureReceipt);
  const initial = saved();
  const tasks = initial.weeks["2026-12-07"].boxes.flatMap((box) => box.tasks);
  assert.equal(tasks.length, 1);
  assert.equal(tasks[0].text, "Design review");
  assert.equal(tasks[0].done, false);
  assert.equal(tasks[0].estimateMinutes, undefined);
  assert.equal(tasks[0].allocationId, undefined);
  assert.equal(tasks[0].content!.blocks[0].type, "notes");
  assert.equal(initial.capture!.actualTime.length, 0);
  assert.equal(initial.capture!.receipts[0].effectId, tasks[0].id);
  const importedWeek = { ...initial, currentWeek: "2026-12-07" };
  assert.equal(projectNativeV2(importedWeek, profile.id).snapshot.tasks[0].calendarImport, undefined);
  const review = projectNativeV2(importedWeek, profile.id, { includeCalendarImports: true }).snapshot;
  assert.equal(review.tasks[0].calendarImport, true);
  assert.equal(review.tasks[0].allocationId, null);
  assert.ok(!JSON.stringify(review).includes("Location: Studio"));
  router.dispose();
  useSpread.setState({ data: initial });
  const relaunched = createNativeV2Dispatcher("relaunch");
  try {
    const changed = { ...capture, payload: { ...(capture.payload as object), summary: "Edited input" } };
    assert.equal((await relaunched.dispatch(command({ ...action, capture: changed }, relaunched))).error, "request-id-reused");
    useSpread.getState().openWeek("2026-12-07");
    useSpread.getState().deleteTask(capture.destinationId, tasks[0].id);
    assert.deepEqual((await relaunched.dispatch(command(action, relaunched))).captureReceipt, first.captureReceipt);
    assert.equal(saved().weeks["2026-12-07"].boxes.flatMap((box) => box.tasks).length, 0);
  } finally { relaunched.dispose(); }
});

test("quota refuses the effect and the receipt, while a mirror refusal can replay the saved pair", async () => {
  let confirmWrite = true;
  const { router, command, input, saved, profile } = await setup(async () => confirmWrite);
  try {
    const action = { type: "saveLocalCapture", capture: input({ type: "fixedTime", day: "2026-12-08", minutes: 15 }) };
    storage.failWhen = (key) => key === profile.store;
    assert.equal((await router.dispatch(command(action))).error, "save-failed");
    assert.equal(saved().capture!.actualTime.length, 0);
    assert.equal(useSpread.getState().data.capture!.receipts.length, 0);
    storage.failWhen = null;
    confirmWrite = false;
    assert.equal((await router.dispatch(command(action))).error, "capture-mirror-unavailable");
    assert.equal(saved().capture!.actualTime[0].days[0].seconds, 900);
    assert.equal(saved().capture!.receipts.length, 1);
    confirmWrite = true;
    const result = await router.dispatch(command(action));
    assert.equal(result.captureReceipt?.id, action.capture.id);
    assert.equal(saved().capture!.actualTime.length, 1);
    assert.equal(saved().capture!.receipts.length, 1);
  } finally { router.dispose(); }
});

test("restore and profile changes retire old commands without dropping restored time or receipts", async () => {
  const { router, command, input, saved, profile } = await setup();
  try {
    const capture = input({ type: "trackedTime", days: [{ day: "2026-12-06", seconds: 33 }, { day: "2026-12-07", seconds: 42 }] });
    const action = { type: "saveLocalCapture", capture };
    assert.equal((await router.dispatch(command(action))).ok, true);
    const backup = await parseFullBackup(await fullBackupText(collectFullPayload(storage, new Date(), null)));
    assert.ok(backup);
    const restored = planRestoreAsNew(backup.payload, [], () => crypto.randomUUID());
    assert.ok(restored.ok);
    const data = normalizeData(JSON.parse(restored.writes[0].value));
    assert.notEqual(data.capture!.generation, capture.generation);
    assert.deepEqual(data.capture!.actualTime, saved().capture!.actualTime);
    assert.deepEqual(data.capture!.receipts, saved().capture!.receipts);
    assert.equal(useSpread.getState().replaceData(saved()), true);
    assert.equal((await router.dispatch(command(action))).error, "stale-capture");
    assert.equal(useSpread.getState().addProfile("Other"), true);
    assert.notEqual(useSpread.getState().activeId, profile.id);
    assert.equal((await router.dispatch(command(action))).error, "stale-profile");
  } finally { router.dispose(); }
});

test("mirror read-back confirms the saved body and restore rotates its generation", async () => {
  const { router, command, input, profile, saved } = await setup();
  try {
    const action = { type: "saveLocalCapture", capture: input({ type: "fixedTime", day: "2026-12-08", minutes: 30 }) };
    assert.equal((await router.dispatch(command(action))).ok, true);
    const files = new Map<MirrorSlot, string>();
    let corrupt = true;
    const adapter = {
      async read(slot: MirrorSlot) { return files.get(slot) ?? null; },
      async write(slot: MirrorSlot, body: string) { files.set(slot, corrupt ? "short write" : body); },
    };
    const writer = createMirrorWriter(storage, adapter, { seq: 0 });
    assert.equal(await writer.confirm(profile.store, storage.getItem(profile.store)!), false);
    corrupt = false;
    assert.equal(await writer.confirm(profile.store, storage.getItem(profile.store)!), true);
    const expected = saved().capture!;
    storage.map.clear();
    storage.failWhen = (key) => key === SCHEMA_KEY;
    assert.equal((await restoreIfEmpty(storage, adapter)).restored, false);
    assert.equal(storage.getItem(profile.store), null);
    storage.failWhen = null;
    assert.equal((await restoreIfEmpty(storage, adapter)).restored, true);
    const recovered = saved().capture!;
    assert.notEqual(recovered.generation, expected.generation);
    assert.deepEqual(recovered.receipts, expected.receipts);
    assert.deepEqual(recovered.actualTime, expected.actualTime);
  } finally { router.dispose(); }
});

test("the current-week projection keeps budget, placed time, and actual time separate", async () => {
  const { router, command, input } = await setup();
  try {
    const week = weekKey();
    const day = week;
    const capture = input({ type: "trackedTime", days: [{ day, seconds: 7200 }] });
    useSpread.getState().openWeek(week);
    useSpread.getState().setHours(capture.destinationId, 8);
    useSpread.getState().addAllocation(capture.destinationId, day, 6);
    assert.equal((await router.dispatch(command({ type: "saveLocalCapture", capture }))).ok, true);
    const reply = await router.dispatch(command({ type: "captureContext" }));
    const area = reply.captureContext!.destinations.find((item) => item.id === capture.destinationId)!;
    assert.equal(reply.captureContext!.week, week);
    assert.equal(area.budgetSeconds - area.placedSeconds, 7200);
    assert.equal(area.budgetSeconds - area.actualSeconds, 21600);
  } finally { router.dispose(); }
});

test("time correction can undo a zeroed day and stale edits cannot replay after Undo", async () => {
  const { router, command, input, saved } = await setup();
  try {
    const day = "2026-12-08";
    const capture = input({ type: "fixedTime", day, minutes: 15 });
    const logged = await router.dispatch(command({ type: "saveLocalCapture", capture }));
    assert.ok(logged.captureReceipt);
    const correction = { id: logged.captureReceipt.effectId, generation: capture.generation, day,
      fromSeconds: 900, toSeconds: 0, revision: 0 };
    const send = (edit: typeof correction) => router.dispatch(command({ type: "correctActualTime", correction: edit }));
    assert.equal((await send(correction)).ok, true);
    assert.equal((await send(correction)).ok, true);
    assert.equal(saved().capture!.actualTime[0].days[0].seconds, 0);
    assert.equal((await send({ ...correction, fromSeconds: 0, toSeconds: 900, revision: 1 })).ok, true);
    assert.equal((await send(correction)).error, "stale-time-entry");
    assert.equal(saved().capture!.actualTime[0].days[0].seconds, 900);
    assert.equal(saved().capture!.receipts.length, 1);
  } finally { router.dispose(); }
});
