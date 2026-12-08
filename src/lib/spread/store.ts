import { recoverNativeFiles, verifyNativeFiles, fileReferences } from "./native-life-files.ts";
import { collectFullPayload, fullBackupText, planRestoreAsNew, restoreCapacity, type FullBackupPayload } from "@/lib/spread/backup";
import { isNativeApp, syncStatusBar } from "@/lib/spread/native";
import { flushMirror, notifyStorageChanged, pinSnapshot } from "@/lib/spread/native-mirror";
import { CURRENT_SCHEMA, readSchemaVersion, runMigrations } from "@/lib/spread/schema";
import { newCaptureGeneration, rotateStoredCapture, type ActualTimeCorrection, type CaptureContext, type CaptureFailure, type CaptureResult, type LocalCapture } from "./local-capture.ts";
import { classifyStored } from "@/lib/spread/pristine";
import { commitRestore, recoverRestore } from "@/lib/spread/restore-tx";
import { planRollback } from "@/lib/spread/rollback";
import { saveFile, type SaveResult } from "@/lib/spread/save-file";
import {
  ACTIVE_PROFILE_KEY,
  PROFILES_KEY,
  legacyProfile,
  migrateRoster,
  withProfile,
  cleanName,
  type Profile,
} from "@/lib/spread/profiles";
import { carryOpenTasks, type CarryPick } from "@/lib/spread/task-rollover";
import { planAheadTransfer, type PlanAheadRequest, type PlanAheadPreview } from "@/lib/spread/plan-ahead";
import { applyRecurringPlan, previewRecurringPlan, stopRecurringPlan,
  type RecurringRequest, type RecurringPreview } from "@/lib/spread/recurring-plan.ts";
import { planWeekCopy, type WeekCopyPreview } from "@/lib/spread/week-copy.ts";
import { noteSaved, noteSaveFailed } from "@/lib/spread/local-status";
import { applyUndo, canUndo, makeEdit, pushEdit, type WeekEdit } from "@/lib/spread/week-edit";
import { assignTaskTo, repointTasks, type AssignFailure } from "@/lib/spread/task-schedule";
import {
  activeDeletedTasks, bulkRescheduleOverdue, dropRevivedDeletedTasks, moveTaskToRecentlyDeleted, overdueTasks,
  permanentlyDeleteRecentlyDeleted, previewBulkOverdue, purgeExpiredDeletedTasks,
  reorderDayTask, restoreRecentlyDeletedTask, type BulkOverdueOutcome, type OverdueTask,
} from "@/lib/spread/week-month-operations";
import { create } from "zustand";
import {
  cloneWeek,
  clampHours,
  defaultData,
  depositHours,
  bankedHours,
  ensureWeek,
  normalizeData,
  normalizeLifeIntention,
  ROLE_COLORS,
  SPREAD_CATEGORIES,
  shiftWeek,
  STORE_KEY,
  syncAllocationHours,
  THEME_KEY,
  uid,
  weekIsPopulated,
  weekKey,
  type Allocation,
  type DeletedTask,
  type License,
  type SpreadCategory,
  type SpreadData,
  type TaskContent,
  type WeekData,
  TASK_ESTIMATE_CHOICES,
} from "@/lib/spread/model";

export type LifePriorityPreview = {
  roleId: string; day: string; goalHours: number; reservedHours: number; bankHours: number;
  unassignedHours: number; additionalBudgetHours: number; shortageHours: number; reserveHours: number; eligible: boolean;
};
/** Pure proposal. Only this area's bank and the genuinely unassigned capacity can fund it. */
export function previewLifePriority(data: SpreadData, roleId: string, goalHours: number, day: string): LifePriorityPreview {
  const week = data.weeks[data.currentWeek];
  const box = week?.boxes.find((item) => item.hatId === roleId);
  const reservedHours = (week?.allocations ?? []).filter((item) => item.hatId === roleId)
    .reduce((sum, item) => sum + item.hours, 0);
  const bankHours = Math.max(0, (box?.hours ?? 0) - reservedHours);
  const assigned = week?.boxes.reduce((sum, item) => sum + item.hours, 0) ?? 0;
  const unassignedHours = Math.max(0, (week?.life?.capacityHours ?? 0) - assigned);
  const reserveHours = Math.max(0, goalHours - reservedHours);
  const additionalBudgetHours = Math.max(0, reserveHours - bankHours);
  const parsedDay = new Date(day + "T12:00:00Z");
  const validDay = Number.isFinite(parsedDay.getTime()) && parsedDay.toISOString().slice(0, 10) === day;
  const eligible = !!box && data.hats.some((item) => item.id === roleId) && week?.life?.version === 1 &&
    week.life.capacityHours !== undefined && validDay && day >= data.currentWeek && day < shiftWeek(data.currentWeek, 1) &&
    Number.isFinite(goalHours) && goalHours >= 0 && goalHours <= 168 && Number.isInteger(goalHours * 2);
  return { roleId, day, goalHours, reservedHours, bankHours, unassignedHours, additionalBudgetHours,
    shortageHours: Math.max(0, additionalBudgetHours - unassignedHours), reserveHours, eligible };
}

export type ThemeChoice = "system" | "light" | "dark";

export const ACCENTS = [
  { id: "blue", label: "Blue", color: "#007AFF", on: "#ffffff" },
  { id: "indigo", label: "Indigo", color: "#5856D6", on: "#ffffff" },
  { id: "purple", label: "Purple", color: "#AF52DE", on: "#ffffff" },
  { id: "pink", label: "Pink", color: "#FF2D55", on: "#ffffff" },
  { id: "red", label: "Red", color: "#FF3B30", on: "#ffffff" },
  { id: "orange", label: "Orange", color: "#FF9500", on: "#ffffff" },
  { id: "yellow", label: "Yellow", color: "#FFCC00", on: "#1d1d1f" },
  { id: "green", label: "Green", color: "#34C759", on: "#ffffff" },
  { id: "mint", label: "Mint", color: "#00C7BE", on: "#1d1d1f" },
  { id: "teal", label: "Teal", color: "#30B0C7", on: "#ffffff" },
  { id: "cyan", label: "Cyan", color: "#32ADE6", on: "#ffffff" },
  { id: "brown", label: "Brown", color: "#A2845E", on: "#ffffff" },
] as const;

export type AccentId = (typeof ACCENTS)[number]["id"];

const ACCENT_KEY = "spread-accent";

type Store = {
  ready: boolean;
  license: License | null;
  profiles: Profile[];
  activeId: string | null;
  data: SpreadData;
  theme: ThemeChoice;
  accent: AccentId | null;
  boot: () => void;
  enterBeta: (name?: string) => void;
  logout: () => void;
  setTheme: (theme: ThemeChoice) => void;
  setAccent: (accent: AccentId) => void;
  addProfile: (name: string) => boolean;
  renameProfile: (id: string, name: string) => boolean;
  switchProfile: (id: string) => void;
  removeProfile: (id: string) => boolean;
  captureContext: () => { context: CaptureContext; saved: CaptureSave } | null;
  correctActualTime: (correction: ActualTimeCorrection) => { error: CaptureFailure } | { saved: CaptureSave };
  saveLocalCapture: (command: LocalCapture, digest: string) => { result: CaptureResult; saved?: CaptureSave };
  moveWeek: (direction: -1 | 1 | "today") => void;
  openWeek: (key: string) => void;
  setHours: (hatId: string, hours: number) => void;
  /** Life-only week budget. Unlike setHours, never changes a role's global default. */
  setLifeBudget: (hatId: string, hours: number) => boolean;
  setLifeCapacity: (hours: number) => boolean;
  setLifePriority: (hatId: string | null, goalHours?: number, day?: string) => boolean;
  applyLifePriority: (hatId: string, goalHours: number, day: string) => boolean;
  lifeUndoable: (run: () => void) => string | null;
  editLifeRole: (hatId: string, name: string, color: string, category: SpreadCategory | undefined, intention?: string) => boolean;
  renameHat: (hatId: string, name: string) => void;
  removeHat: (hatId: string) => void;
  addHat: (name: string, hours: number, options?: { category?: SpreadCategory }) => void;
  addTask: (hatId: string, text: string, life?: boolean) => void;
  /** One atomic plan mutation; the viewed week stays unchanged even for a date in another month. */
  addTaskToDay: (hatId: string, day: string, text: string, life?: boolean) => boolean;
  toggleTask: (hatId: string, taskId: string) => void;
  /** Recoverable deletion, across profiles/weeks, including full task content. */
  deleteTask: (hatId: string, taskId: string) => void;
  recentlyDeleted: () => DeletedTask[];
  restoreDeletedTask: (taskId: string) => { ok: boolean; reason?: string };
  permanentlyDeleteTasks: (taskIds: string[]) => void;
  overdueTasks: (today: string) => OverdueTask[];
  previewOverdueMove: (taskIds: string[], targetDay: string, today: string) => BulkOverdueOutcome[];
  bulkMoveOverdue: (taskIds: string[], targetDay: string, today: string) => { moved: number; outcomes: BulkOverdueOutcome[] };
  reorderDayTask: (hatId: string, day: string, taskId: string, beforeId: string | null) => boolean;
  setTaskText: (hatId: string, taskId: string, text: string) => void;
  setTaskContent: (hatId: string, taskId: string, content: TaskContent) => void;
  setTaskEstimate: (hatId: string, taskId: string, minutes: number | null) => boolean;
  setTaskImportant: (hatId: string, taskId: string, important: boolean) => boolean;
  previewPlanAhead: (request: PlanAheadRequest) => PlanAheadPreview;
  previewRecurringPlan: (request: RecurringRequest) => RecurringPreview;
  saveRecurringPlan: (request: RecurringRequest) => boolean;
  stopRecurringPlan: (planId: string, fromWeek: string) => boolean;
  transferPlanAhead: (request: PlanAheadRequest) => boolean;
  previewWeekCopy: (batch: number) => WeekCopyPreview;
  copyWeekForward: (batch: number) => boolean;
  setHatColor: (hatId: string, color: string) => void;
  setHatCategory: (hatId: string, category: SpreadCategory) => void;
  addAllocation: (hatId: string, day: string, hours?: number) => void;
  setAllocationHours: (allocationId: string, hours: number) => void;
  moveAllocation: (allocationId: string, day: string, order?: number) => void;
  reorderAllocation: (allocationId: string, beforeId: string | null) => void;
  moveSpreadToDay: (hatId: string, day: string, hours?: number) => void;
  changeWeek: (direction: -1 | 1 | "today") => void;
  removeAllocation: (allocationId: string) => void;
  /** Move the chosen unfinished tasks to next week (ids kept). Returns how many moved. Safe to repeat. */
  carryOver: (picks: CarryPick[]) => number;
  /** Run one change and remember it so it can be undone. Returns an edit id, or null when nothing changed. */
  undoable: (run: () => void) => string | null;
  /** Reverse that change. False when the week has changed since, so newer work is never overwritten. */
  undoEdit: (editId: string) => boolean;
  redoEdit: (editId: string) => boolean;
  /** Put a task on a day (an allocation of its own role), or take it off every day with null. */
  assignTask: (hatId: string, taskId: string, allocationId: string | null) => { ok: true; changed: boolean } | { ok: false; reason: AssignFailure };
  rollover: (force?: boolean) => "done" | "confirm" | "empty";
  copyLastWeek: () => boolean;
  /** False if nothing was replaced: the open profile is synced, so a restore would delete on every device. */
  replaceData: (data: SpreadData) => boolean;
  restoreAsNew: (payload: FullBackupPayload, select?: string[]) => RestoreResult | Promise<RestoreResult>;
  /** Put the whole planner back from a safety copy's stored entries. Works with all ten slots in use. */
  rollbackToCopy: (entries: Record<string, string>) => RollbackResult;
  /** How many profiles a restore can add right now (free slots, plus an empty profile it may fill). */
  restoreRoom: () => number;
  /** Put a merged planner from iCloud Sync into the open profile. Keeps the week being viewed. */
  applySynced: (data: SpreadData, name: string | null) => void;
  setSyncId: (profileId: string, syncId: string | null) => boolean;
  /** Add a profile that is already linked to iCloud. Does not switch to it. Null if there is no room. */
  addSyncedProfile: (name: string, syncId: string, data: SpreadData) => string | null;
};

export type RollbackResult = { ok: true; profiles: number } | { ok: false; reason: "no-profiles" | "damaged" | "write-failed" | "rollback-failed" };

export type RestoreResult =
  | { ok: true; added: number; replacedEmpty: boolean; skipped: string[] }
  | { ok: false; reason: "no-room"; needed: number; free: number }
  | { ok: false; reason: "write-failed" }
  | { ok: false; reason: "rollback-failed" };

// The installed app has no sign-in step: whoever has the app has the planner. The license is
// never written to storage there, so it can't go stale or be removed by a storage reset.
const NATIVE_LICENSE: License = { ok: true, plan: "personal" };

// On the web the planner opens only for a verified beta session (see enterBeta and
// src/lib/beta-status.ts). Nothing in browser storage can open it, so the old stored
// license key and the public trial key no longer unlock anything.
function readLicense(): License | null {
  return isNativeApp() ? NATIVE_LICENSE : null;
}

function readData(): SpreadData {
  let raw: string | null = null;
  try {
    raw = localStorage.getItem(activeStore);
  } catch {
    return defaultData();
  }
  if (!raw) return defaultData();
  try {
    return normalizeData(JSON.parse(raw));
  } catch {
    // Unreadable text is about to be replaced by the next save. Keep a copy first so the
    // person (or support) can still recover it.
    keepUnreadable(activeStore, raw);
    return defaultData();
  }
}

export const RECOVERY_PREFIX = "spread.recovery.";

function keepUnreadable(store: string, raw: string) {
  const key = `${RECOVERY_PREFIX}${store}`;
  try {
    if (localStorage.getItem(key) === null) put(key, raw);
  } catch {
    /* storage is unavailable: nothing more to do */
  }
}

function readTheme(): ThemeChoice {
  const value = localStorage.getItem(THEME_KEY);
  if (value === "light" || value === "dark" || value === "system") return value;
  return "system";
}

export function applyTheme(theme: ThemeChoice) {
  const root = document.documentElement;
  if (theme === "system") root.removeAttribute("data-theme");
  else root.setAttribute("data-theme", theme);
  const dark =
    theme === "dark" ||
    (theme === "system" && window.matchMedia("(prefers-color-scheme: dark)").matches);
  document.querySelector('meta[name="theme-color"]')?.setAttribute("content", dark ? "#000000" : "#F2F2F7");
  syncStatusBar(theme);
}

export function applyAccent(accent: AccentId | null) {
  const root = document.documentElement;
  const item = ACCENTS.find((entry) => entry.id === accent);
  if (!item) {
    root.style.removeProperty("--accent");
    root.style.removeProperty("--on-accent");
    return;
  }
  root.style.setProperty("--accent", item.color);
  root.style.setProperty("--on-accent", item.on);
}

function readAccent(): AccentId | null {
  return accentFrom(localStorage.getItem(ACCENT_KEY));
}

function accentFrom(value: string | null): AccentId | null {
  return ACCENTS.some((entry) => entry.id === value) ? (value as AccentId) : null;
}

let activeStore = STORE_KEY;

export type SaveFailure = "full" | "unavailable" | "newer";

const failureListeners = new Set<(failure: SaveFailure) => void>();
let failureReported = false;

/** Hear about a save that didn't land (storage full or blocked). Reported once per run of failures. */
export function onSaveFailure(listener: (failure: SaveFailure) => void) {
  failureListeners.add(listener);
  return () => {
    failureListeners.delete(listener);
  };
}

function isFullError(error: unknown) {
  if (!(error instanceof DOMException)) return false;
  return error.name === "QuotaExceededError" || error.name === "NS_ERROR_DOM_QUOTA_REACHED" || error.code === 22 || error.code === 1014;
}

function reportFailure(failure: SaveFailure) {
  if (failureReported) return;
  failureReported = true;
  for (const listener of failureListeners) listener(failure);
}

/** Set when the stored planner was written by a newer build. Nothing may be written then. */
let schemaLocked = false;

/**
 * Every planner write goes through here. A full or blocked store used to throw out of the action
 * that caused it, which left the screen and the saved data out of step. Now the screen keeps the
 * change, the failure is announced once, and the next write that works clears the alarm.
 */
function put(key: string, value: string): boolean {
  if (schemaLocked) {
    noteSaveFailed("newer");
    reportFailure("newer");
    return false;
  }
  try {
    localStorage.setItem(key, value);
  } catch (error) {
    const kind = isFullError(error) ? "full" : "unavailable";
    noteSaveFailed(kind);
    reportFailure(kind);
    return false;
  }
  noteSaved();
  failureReported = false;
  notifyStorageChanged();
  return true;
}

function drop(key: string) {
  if (schemaLocked) return;
  try {
    localStorage.removeItem(key);
  } catch {
    return;
  }
  notifyStorageChanged();
}

const rosterStorage = {
  getItem: (key: string) => localStorage.getItem(key),
  setItem: (key: string, value: string) => {
    put(key, value);
  },
  removeItem: drop,
};

/**
 * An existing profile with nothing in it that is not linked to iCloud, which a restore may fill.
 * The open profile is preferred. Content is judged from what is saved, never guessed.
 */
function emptyProfileId(state: { profiles: Profile[]; activeId: string | null }): string | null {
  const candidates = [...state.profiles].sort((a, b) => Number(b.id === state.activeId) - Number(a.id === state.activeId));
  for (const profile of candidates) {
    if (profile.syncId) continue;
    try {
      // Judge what is saved (the caller has flushed pending edits). A profile whose saved text is
      // unreadable is not empty: it holds something, so it is never overwritten.
      let saved = localStorage.getItem(profile.store);
      if (saved) {
        const data = JSON.parse(saved) as SpreadData;
        if (data?.capture?.actualTime?.length === 0 && data.capture.receipts?.length === 0) {
          const { capture: _capture, ...planner } = data;
          saved = JSON.stringify(planner);
        }
      }
      const kind = classifyStored(saved).kind;
      if (kind === "absent" || kind === "pristine") return profile.id;
    } catch {
      /* unreadable: not treated as empty */
    }
  }
  return null;
}

/** True only if the roster reached storage. Callers must not change what the screen shows when it did not. */
function writeProfiles(profiles: Profile[]): boolean {
  return put(PROFILES_KEY, JSON.stringify(profiles));
}

/** Storage as the restore transaction sees it: the same lock and failure rules as every other write. */
const txStorage = {
  getItem: (key: string) => localStorage.getItem(key),
  setItem: (key: string, value: string) => {
    if (schemaLocked) throw new Error("planner is locked");
    localStorage.setItem(key, value);
  },
  removeItem: (key: string) => {
    if (schemaLocked) throw new Error("planner is locked");
    localStorage.removeItem(key);
  },
};

function loadProfiles(license: License | null): Profile[] {
  const saved = migrateRoster(rosterStorage);
  if (saved.length > 0) return saved;
  if (localStorage.getItem(STORE_KEY)) {
    const profile = legacyProfile(uid(), readTheme(), readAccent());
    writeProfiles([profile]);
    put(ACTIVE_PROFILE_KEY, profile.id);
    return [profile];
  }
  if (!license) return [];
  const created = withProfile([], "Me", uid());
  if (!created) return [];
  writeProfiles(created);
  put(ACTIVE_PROFILE_KEY, created[0].id);
  return created;
}

function adopt(profile: Profile) {
  activeStore = profile.store;
  const theme = profile.theme;
  const accent = accentFrom(profile.accent);
  applyTheme(theme);
  applyAccent(accent);
  return { theme, accent, data: readData() };
}

function ensureProfile(set: (partial: Partial<Store>) => void, get: () => Store, name?: string) {
  if (get().profiles.length > 0) return;
  const next = withProfile([], name ?? "", uid());
  if (!next) return;
  const profile = next[0];
  writeProfiles(next);
  put(ACTIVE_PROFILE_KEY, profile.id);
  activeStore = profile.store;
  applyTheme(profile.theme);
  applyAccent(null);
  set({ profiles: next, activeId: profile.id, theme: profile.theme, accent: null });
}

let flushBound = false;

function bindFlush() {
  if (flushBound) return;
  flushBound = true;
  const flushAll = () => {
    flushSpread();
    flushMirror();
  };
  window.addEventListener("pagehide", flushAll);
  window.addEventListener("blur", flushAll);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") flushAll();
  });
}

function persist(data: SpreadData) {
  put(activeStore, JSON.stringify(data));
}

/** A week another change also wrote (carry-over writes the week after the open one), as it was and as it became. */
type WeekChange = { key: string; before: WeekData | undefined; after: WeekData | undefined };
/** A reversible week change, plus what else it altered: Recently Deleted entries it created and other weeks it wrote. */
type UndoEdit = WeekEdit & {
  deletions?: DeletedTask[];
  others?: WeekChange[];
  /** Role list before and after: setting hours also changes the role's default, which the week does not hold. */
  hats?: { before: SpreadData["hats"]; after: SpreadData["hats"] };
};
let editStack: UndoEdit[] = [];
let redoStack: UndoEdit[] = [];

/**
 * Puts back, or reapplies, only the roles this change altered, and only while each is still as the change left
 * it. A later, unrelated edit to another role (a rename, a colour) never blocks Undo and is never overwritten.
 */
function withHats(data: SpreadData, edit: UndoEdit, side: "before" | "after"): SpreadData {
  if (!edit.hats) return data;
  const from = side === "before" ? edit.hats.after : edit.hats.before;
  const to = edit.hats[side];
  let changed = false;
  const hats = data.hats.map((hat) => {
    const was = from.find((item) => item.id === hat.id);
    const next = to.find((item) => item.id === hat.id);
    if (!was || !next || JSON.stringify(was) === JSON.stringify(next) ||
        JSON.stringify(hat) !== JSON.stringify(was)) return hat;
    changed = true;
    return next;
  });
  return changed ? { ...data, hats } : data;
}

function otherWeeksChanged(before: SpreadData, after: SpreadData): WeekChange[] {
  const keys = new Set([...Object.keys(before.weeks), ...Object.keys(after.weeks)]);
  keys.delete(after.currentWeek);
  return [...keys].flatMap((key) => {
    const was = before.weeks[key];
    const now = after.weeks[key];
    return JSON.stringify(was ?? null) === JSON.stringify(now ?? null) ? [] : [{ key, before: was, after: now }];
  });
}

/** True while every other week the change wrote is still as that change left it ("after") or as it was ("before"). */
function weeksAre(data: SpreadData, changes: WeekChange[] | undefined, side: "before" | "after"): boolean {
  return (changes ?? []).every((change) =>
    JSON.stringify(data.weeks[change.key] ?? null) === JSON.stringify(change[side] ?? null));
}

function withWeeks(data: SpreadData, changes: WeekChange[] | undefined, side: "before" | "after"): SpreadData {
  if (!changes?.length) return data;
  const weeks = { ...data.weeks };
  for (const change of changes) {
    const week = change[side];
    if (week === undefined) delete weeks[change.key];
    else weeks[change.key] = week;
  }
  return { ...data, weeks };
}

/** Recently Deleted entries a change created. Its undo drops them, so its redo must put them back. */
function deletionsCreated(before: SpreadData, after: SpreadData): DeletedTask[] {
  const earlier = before.deletedTasks ?? [];
  return (after.deletedTasks ?? []).filter((entry) =>
    !earlier.some((item) => JSON.stringify(item) === JSON.stringify(entry)));
}

function withDeletions(data: SpreadData, entries: DeletedTask[] | undefined): SpreadData {
  if (!entries?.length) return data;
  const kept = (data.deletedTasks ?? []).filter((item) => !entries.some((entry) => entry.id === item.id));
  return { ...data, deletedTasks: [...kept, ...entries] };
}

type LifeEdit = { id: string; profileId: string; weekKey: string; before: SpreadData; after: SpreadData; undone: boolean };
let lifeEdits: LifeEdit[] = [];

let pending: SpreadData | null = null;
let persistTimer: number | null = null;
type CaptureSave = { key: string; value: string };

function writeCheckedProfile(set: (partial: { data: SpreadData }) => void, data: SpreadData): CaptureSave | null {
  const saved = { key: activeStore, value: JSON.stringify(data) };
  if (!put(saved.key, saved.value)) return null;
  pending = null;
  if (persistTimer !== null) window.clearTimeout(persistTimer);
  persistTimer = null;
  set({ data });
  return saved;
}

function savedCaptureProfile(): CaptureSave | null {
  try {
    const value = localStorage.getItem(activeStore);
    return value === null ? null : { key: activeStore, value };
  } catch {
    return null;
  }
}

function captureProfileAvailable(state: Store): boolean {
  return state.ready && !!state.activeId && !schemaLocked &&
    state.profiles.some((profile) => profile.id === state.activeId && !profile.syncId && profile.store === activeStore) &&
    readSchemaVersion(localStorage) === CURRENT_SCHEMA;
}

export function flushSpread() {
  if (persistTimer !== null) {
    window.clearTimeout(persistTimer);
    persistTimer = null;
  }
  if (!pending) return;
  const data = pending;
  pending = null;
  persist(data);
}

function commit(set: (partial: { data: SpreadData }) => void, next: SpreadData) {
  next = purgeExpiredDeletedTasks(next);
  pending = null;
  if (persistTimer !== null) {
    window.clearTimeout(persistTimer);
    persistTimer = null;
  }
  persist(next);
  set({ data: next });
}

function stage(set: (partial: { data: SpreadData }) => void, next: SpreadData) {
  next = purgeExpiredDeletedTasks(next);
  pending = next;
  set({ data: next });
  if (persistTimer !== null) window.clearTimeout(persistTimer);
  persistTimer = window.setTimeout(flushSpread, 400);
}

function mapBox(data: SpreadData, hatId: string, update: (box: WeekData["boxes"][number]) => WeekData["boxes"][number]) {
  const next = ensureWeek(data);
  const key = next.currentWeek;
  const week = next.weeks[key];
  return {
    ...next,
    weeks: {
      ...next.weeks,
      [key]: {
        ...week,
        boxes: week.boxes.map((box) => (box.hatId === hatId ? update(box) : box)),
      },
    },
  };
}

function writeWeek(data: SpreadData, week: WeekData) {
  const next = ensureWeek(data);
  // Legacy week actions may supply only boxes/allocations; retain Life metadata.
  const synced = syncAllocationHours({ ...next.weeks[next.currentWeek], ...week });
  return {
    ...next,
    weeks: { ...next.weeks, [next.currentWeek]: synced },
  };
}

let arriving = false;

export function consumeArrival() {
  const value = arriving;
  arriving = false;
  return value;
}

function readSession() {
  if (typeof window === "undefined") return null;
  try {
    bindFlush();
    // Finish or undo a restore that was interrupted before it committed.
    recoverRestore(txStorage);
    const migration = runMigrations(localStorage, {
      snapshot: (label, entries) => {
        if (isNativeApp()) void pinSnapshot(label, entries);
      },
    });
    schemaLocked = migration.status === "newer";
    const license = readLicense();
    const profiles = loadProfiles(license);
    const savedId = localStorage.getItem(ACTIVE_PROFILE_KEY);
    const active = profiles.find((profile) => profile.id === savedId) ?? profiles[0] ?? null;
    if (active && savedId !== active.id) put(ACTIVE_PROFILE_KEY, active.id);
    const loaded = active
      ? adopt(active)
      : { theme: readTheme(), accent: readAccent(), data: defaultData() };
    if (!active) {
      applyTheme(loaded.theme);
      applyAccent(loaded.accent);
    }
    if (license) document.documentElement.setAttribute("data-spread", "in");
    return {
      ready: true as const,
      license,
      profiles,
      activeId: active?.id ?? null,
      ...loaded,
    };
  } catch {
    return null;
  }
}

// The installed app restores its storage snapshot first (see native-mirror.ts), so it reads the
// session from `boot()` once that has finished instead of at import time.
const restored = isNativeApp() ? null : readSession();

export const useSpread = create<Store>((set, get) => ({
  ready: restored?.ready ?? false,
  license: restored?.license ?? null,
  profiles: restored?.profiles ?? [],
  activeId: restored?.activeId ?? null,
  data: restored?.data ?? defaultData(),
  theme: restored?.theme ?? "system",
  accent: restored?.accent ?? null,
  boot: () => {
    if (get().ready) return;
    const session = readSession();
    if (!session) return;
    set(session);
  },
  captureContext: () => {
    const state = get();
    if (!captureProfileAvailable(state) || !state.activeId) return null;
    const capture = state.data.capture ?? newCaptureGeneration();
    const current = savedCaptureProfile();
    const data = state.data.capture ? state.data : { ...state.data, capture };
    const saved = current?.value === JSON.stringify(data) ? current : writeCheckedProfile(set, data);
    if (!saved) return null;
    const thisWeek = weekKey();
    const nextWeek = shiftWeek(thisWeek, 1);
    const week = ensureWeek({ ...state.data, currentWeek: thisWeek }).weeks[thisWeek];
    const seconds = new Map<string, number>();
    for (const entry of capture.actualTime) {
      const total = entry.days.reduce((sum, day) =>
        sum + (day.day >= thisWeek && day.day < nextWeek ? day.seconds : 0), 0);
      seconds.set(entry.roleId, (seconds.get(entry.roleId) ?? 0) + total);
    }
    return { saved, context: {
      profileId: state.activeId, generation: capture.generation, week: thisWeek,
      destinations: state.data.hats.map(({ id, name }) => ({
        id, name, actualSeconds: seconds.get(id) ?? 0,
        budgetSeconds: Math.round((week.boxes.find((box) => box.hatId === id)?.hours ?? 0) * 3600),
        placedSeconds: Math.round(3600 * week.allocations.reduce((total, block) => total + (block.hatId === id ? block.hours : 0), 0)),
      })),
      history: capture.actualTime.flatMap((entry) => entry.days.map((day) => ({
        ...day, revision: day.revision ?? 0, id: entry.id, roleId: entry.roleId,
      }))).filter((entry) => entry.seconds > 0 && entry.day >= shiftWeek(thisWeek, -25) && entry.day < nextWeek)
        .sort((a, b) => b.day.localeCompare(a.day)).slice(0, 500),
    } };
  },
  correctActualTime: (correction) => {
    const state = get();
    const capture = state.data.capture;
    if (!captureProfileAvailable(state)) return { error: "capture-unavailable" };
    if (capture?.generation !== correction.generation) return { error: "stale-capture" };
    const entry = capture.actualTime.find((item) => item.id === correction.id);
    const previous = entry?.days.find((day) => day.day === correction.day);
    if (!entry || !previous || !state.data.hats.some((role) => role.id === entry.roleId)) return { error: "stale-time-entry" };
    const revision = previous.revision ?? 0;
    const alreadyApplied = revision === correction.revision + 1 && previous.seconds === correction.toSeconds;
    if (!alreadyApplied && (revision !== correction.revision || previous.seconds !== correction.fromSeconds)) return { error: "stale-time-entry" };
    const updated = { ...entry, days: entry.days.map((day) => day === previous
      ? { ...day, seconds: correction.toSeconds, revision: revision + 1 } : day) };
    const data = alreadyApplied ? state.data : {
      ...state.data, capture: { ...capture, actualTime: capture.actualTime.map((item) => item === entry ? updated : item) },
    };
    const saved = writeCheckedProfile(set, data);
    return saved ? { saved } : { error: "save-failed" };
  },
  saveLocalCapture: (command, digest) => {
    const state = get();
    const fail = (error: Extract<CaptureResult, { ok: false }>["error"]) => ({ result: { ok: false as const, error } });
    if (!state.ready) return fail("not-ready");
    if (command.profileId !== state.activeId) return fail("stale-profile");
    if (!captureProfileAvailable(state)) return fail("capture-unavailable");
    const capture = state.data.capture;
    if (!capture || capture.generation !== command.generation) return fail("stale-capture");
    const prior = capture.receipts.find((item) => item.id === command.id && item.generation === command.generation);
    if (prior) {
      if (prior.digest !== digest) return fail("request-id-reused");
      const saved = savedCaptureProfile();
      if (!saved) return fail("save-failed");
      // Only a receipt in the current saved body may acknowledge a request after a restart.
      try {
        const diskCapture = (JSON.parse(saved.value) as SpreadData).capture;
        if (diskCapture?.generation !== command.generation ||
            !diskCapture.receipts?.some((item) => item.id === command.id && item.digest === digest)) return fail("save-failed");
      } catch { return fail("save-failed"); }
      return { result: { ok: true, receipt: prior }, saved };
    }
    if (!state.data.hats.some((role) => role.id === command.destinationId)) return fail("no-role");
    const payload = command.payload;
    const effectId = crypto.randomUUID();
    const receipt = { id: command.id, generation: command.generation, digest, effectId };
    let data = state.data;
    let actualTime = capture.actualTime;
    if (payload.type === "calendarTask") {
      const target = weekKey(new Date(`${payload.day}T12:00:00`));
      const seeded = ensureWeek({ ...data, currentWeek: target });
      const week = seeded.weeks[target];
      const boxes = week.boxes.map((box) => box.hatId === command.destinationId
        ? { ...box, tasks: [...box.tasks, {
          id: effectId, text: payload.summary, done: false,
          content: { blocks: [{ id: crypto.randomUUID(), type: "notes" as const, text: payload.notes }] },
          ...(payload.estimateMinutes === undefined ? {} : { estimateMinutes: payload.estimateMinutes }),
        }] }
        : box);
      data = { ...seeded, currentWeek: data.currentWeek, weeks: { ...seeded.weeks, [target]: { ...week, boxes } } };
    } else {
      const days = payload.type === "fixedTime" ? [{ day: payload.day, seconds: payload.minutes * 60 }] : payload.days;
      actualTime = [...actualTime, { id: effectId, roleId: command.destinationId, capturedAt: command.capturedAt, days }];
    }
    const saved = writeCheckedProfile(set, {
      ...data, capture: { ...capture, actualTime, receipts: [...capture.receipts, receipt] },
    });
    return saved ? { result: { ok: true, receipt }, saved } : fail("save-failed");
  },
  enterBeta: (name) => {
    ensureProfile(set, get, name);
    const license: License = { ok: true, plan: "personal" };
    document.documentElement.setAttribute("data-spread", "in");
    if (!get().license) arriving = true;
    set({ license });
  },
  logout: () => {
    if (isNativeApp()) return;
    flushSpread();
    document.documentElement.removeAttribute("data-spread");
    set({ license: null });
  },
  setTheme: (theme) => {
    applyTheme(theme);
    const profiles = get().profiles.map((profile) => (profile.id === get().activeId ? { ...profile, theme } : profile));
    const saved = profiles.length > 0 ? writeProfiles(profiles) : true;
    set({ theme, profiles: saved && profiles.length > 0 ? profiles : get().profiles });
  },
  setAccent: (accent) => {
    applyAccent(accent);
    const profiles = get().profiles.map((profile) => (profile.id === get().activeId ? { ...profile, accent } : profile));
    const saved = profiles.length > 0 ? writeProfiles(profiles) : true;
    set({ accent, profiles: saved && profiles.length > 0 ? profiles : get().profiles });
  },
  addProfile: (name) => {
    if (!cleanName(name)) return false;
    const next = withProfile(get().profiles, name, uid());
    const profile = next?.[next.length - 1];
    if (!next || !profile) return false;
    flushSpread();
    const data = defaultData();
    if (!put(profile.store, JSON.stringify(data))) return false;
    if (!writeProfiles(next)) {
      drop(profile.store);
      return false;
    }
    put(ACTIVE_PROFILE_KEY, profile.id);
    activeStore = profile.store;
    applyTheme(profile.theme);
    applyAccent(null);
    set({ profiles: next, activeId: profile.id, data, theme: profile.theme, accent: null });
    return true;
  },
  renameProfile: (id, name) => {
    const label = cleanName(name);
    if (!label) return false;
    const profiles = get().profiles.map((profile) => (profile.id === id ? { ...profile, name: label } : profile));
    if (!writeProfiles(profiles)) return false;
    set({ profiles });
    return true;
  },
  switchProfile: (id) => {
    if (id === get().activeId) return;
    const profile = get().profiles.find((item) => item.id === id);
    if (!profile) return;
    flushSpread();
    put(ACTIVE_PROFILE_KEY, profile.id);
    lifeEdits = [];
    const loaded = adopt(profile);
    set({ activeId: profile.id, ...loaded });
  },
  removeProfile: (id) => {
    const profiles = get().profiles;
    if (profiles.length <= 1 || schemaLocked) return false;
    const profile = profiles.find((item) => item.id === id);
    if (!profile) return false;
    flushSpread();
    const next = profiles.filter((item) => item.id !== id);
    // The roster goes first: if it cannot be written the profile stays listed, with its data.
    if (!writeProfiles(next)) return false;
    drop(profile.store);
    if (get().activeId !== id) {
      set({ profiles: next });
      return true;
    }
    put(ACTIVE_PROFILE_KEY, next[0].id);
    const loaded = adopt(next[0]);
    set({ profiles: next, activeId: next[0].id, ...loaded });
    return true;
  },
  moveWeek: (direction) => {
    const data = get().data;
    const currentWeek = direction === "today" ? weekKey() : shiftWeek(data.currentWeek, direction);
    const next = ensureWeek({ ...data, currentWeek });
    if (currentWeek !== data.currentWeek) lifeEdits = [];
    commit(set, next);
  },
  openWeek: (key) => {
    const data = get().data;
    if (data.currentWeek === key) return;
    lifeEdits = [];
    commit(set, ensureWeek({ ...data, currentWeek: key }));
  },
  setHours: (hatId, hours) => {
    const current = ensureWeek(get().data);
    const value = clampHours(hours);
    const data = mapBox(current, hatId, (box) => ({ ...box, hours: value }));
    const week = data.weeks[data.currentWeek];
    if (week.recurrenceSource?.[hatId]) {
      data.weeks[data.currentWeek] = { ...week, recurrenceSource: {
        ...week.recurrenceSource,
        [hatId]: { ...week.recurrenceSource[hatId], manual: true },
      } };
    }
    data.hats = data.hats.map((hat) => (hat.id === hatId ? { ...hat, defaultHours: value } : hat));
    commit(set, data);
  },
  setLifeCapacity: (hours) => {
    if (!Number.isFinite(hours) || hours < 0 || hours > 168 || !Number.isInteger(hours * 2)) return false;
    const data = ensureWeek(get().data);
    const week = data.weeks[data.currentWeek];
    const assigned = week.boxes.reduce((total, box) => total + box.hours, 0);
    if (week.life && week.life.version !== 1) return false;
    if (assigned > hours) return false; // Never repair an existing over-capacity plan.
    commit(set, writeWeek(data, { ...week, life: { ...week.life, version: 1, capacityHours: hours } }));
    return true;
  },
  setLifeBudget: (hatId, hours) => {
    if (!Number.isFinite(hours) || hours < 0 || hours > 168 || !Number.isInteger(hours * 2)) return false;
    const data = ensureWeek(get().data);
    const week = data.weeks[data.currentWeek];
    const existing = week.boxes.find((box) => box.hatId === hatId);
    const capacity = week.life?.capacityHours;
    if (!existing) return false;
    const legacyCorrection = capacity === undefined && week.boxes.reduce((sum, item) => sum + item.hours, 0) > 168 && hours < existing.hours;
    if (capacity === undefined && !legacyCorrection) return false;
    const reserved = week.allocations.filter((item) => item.hatId === hatId).reduce((sum, item) => sum + item.hours, 0);
    const assigned = week.boxes.reduce((sum, item) => sum + (item.hatId === hatId ? hours : item.hours), 0);
    if ((week.life && week.life.version !== 1) || hours < reserved || (capacity !== undefined && assigned > capacity && hours >= existing.hours)) return false;
    const boxes = week.boxes.map((box) => box.hatId === hatId ? { ...box, hours } : box);
    const recurrenceSource = week.recurrenceSource?.[hatId]
      ? { ...week.recurrenceSource, [hatId]: { ...week.recurrenceSource[hatId], manual: true } }
      : week.recurrenceSource;
    commit(set, writeWeek(data, { ...week, boxes, ...(recurrenceSource ? { recurrenceSource } : {}) }));
    return true;
  },
  setLifePriority: (hatId, goalHours, day) => {
    const data = ensureWeek(get().data);
    if (hatId !== null && !data.hats.some((role) => role.id === hatId)) return false;
    const week = data.weeks[data.currentWeek];
    if (week.life && week.life.version !== 1) return false;
    if ((goalHours === undefined) !== (day === undefined)) return false;
    if (goalHours !== undefined && (!Number.isFinite(goalHours) || goalHours < 0 || goalHours > 168 || !Number.isInteger(goalHours * 2))) return false;
    if (day !== undefined && (day < data.currentWeek || day >= shiftWeek(data.currentWeek, 1) || !/^\d{4}-\d{2}-\d{2}$/.test(day))) return false;
    commit(set, writeWeek(data, { ...week,
      life: { ...week.life, version: 1, priorityRoleId: hatId ?? undefined,
        priorityGoalHours: hatId === null ? undefined : goalHours, priorityDay: hatId === null ? undefined : day } }));
    return true;
  },
  applyLifePriority: (hatId, goalHours, day) => {
    const data = ensureWeek(get().data);
    const preview = previewLifePriority(data, hatId, goalHours, day);
    if (!preview.eligible || preview.shortageHours > 0) return false;
    const week = data.weeks[data.currentWeek];
    const boxes = week.boxes.map((box) => box.hatId === hatId
      ? { ...box, hours: box.hours + preview.additionalBudgetHours } : box);
    const allocations = week.allocations.map((item) => ({ ...item }));
    if (preview.reserveHours > 0) {
      const existing = allocations.find((item) => item.hatId === hatId && item.day === day);
      if (existing) existing.hours += preview.reserveHours;
      else allocations.push({ id: uid(), hatId, day, hours: preview.reserveHours,
        order: allocations.filter((item) => item.day === day).length });
    }
    commit(set, writeWeek(data, { ...week, boxes, allocations,
      life: { ...week.life, version: 1, priorityRoleId: hatId, priorityGoalHours: goalHours, priorityDay: day } }));
    return true;
  },
  editLifeRole: (hatId, name, color, category, intention) => {
    const trimmed = name.trim();
    const data = get().data;
    if (!trimmed || !/^#[0-9A-Fa-f]{6}$/.test(color) || !data.hats.some((hat) => hat.id === hatId)) return false;
    const hats = data.hats.map((hat) => hat.id === hatId
      ? { ...hat, name: trimmed, color, category,
          ...(intention === undefined ? {} : { intention: normalizeLifeIntention(intention) }) }
      : hat);
    commit(set, { ...data, hats });
    return true;
  },
  renameHat: (hatId, name) => {
    const trimmed = name.trim();
    if (!trimmed) return;
    const data = get().data;
    const next = { ...data, hats: data.hats.map((hat) => (hat.id === hatId ? { ...hat, name: trimmed } : hat)) };
    commit(set, next);
  },
  removeHat: (hatId) => {
    const data = get().data;
    const weeks: SpreadData["weeks"] = {};
    for (const [key, week] of Object.entries(data.weeks)) {
      weeks[key] = {
        ...week,
        ...(week.life?.priorityRoleId === hatId ? { life: { ...week.life, priorityRoleId: undefined, priorityGoalHours: undefined, priorityDay: undefined } } : {}),
        boxes: week.boxes.filter((box) => box.hatId !== hatId),
        allocations: (week.allocations ?? []).filter((item) => item.hatId !== hatId),
      };
    }
    const next = { ...data, hats: data.hats.filter((hat) => hat.id !== hatId), weeks,
      ...(data.recurringPlans ? { recurringPlans: data.recurringPlans.filter((p) => p.roleId !== hatId) } : {}) };
    commit(set, next);
  },
  addHat: (name, hours, options) => {
    const trimmed = name.trim();
    if (!trimmed) return;
    const data = get().data;
    const preset = SPREAD_CATEGORIES.find((item) => item.id === options?.category);
    const hat = {
      id: uid(),
      name: trimmed,
      defaultHours: clampHours(hours),
      color: preset?.color ?? ROLE_COLORS[data.hats.length % ROLE_COLORS.length],
      ...(preset ? { category: preset.id } : {}),
    };
    const withHat = ensureWeek({ ...data, hats: [...data.hats, hat] });
    const next = mapBox(withHat, hat.id, (box) => ({ ...box, hours: hat.defaultHours }));
    commit(set, next);
  },
  addTask: (hatId, text, life = false) => {
    const trimmed = text.trim();
    if (!trimmed) return;
    const next = mapBox(get().data, hatId, (box) => ({
      ...box,
      tasks: [...box.tasks, { id: uid(), text: trimmed, done: false, ...(life ? { estimateMinutes: 30 } : {}) }],
    }));
    commit(set, next);
  },
  addTaskToDay: (hatId, day, text, life = false) => {
    const trimmed = text.trim();
    if (!trimmed || !get().data.hats.some((role) => role.id === hatId)) return false;
    const target = weekKey(new Date(day + "T12:00:00"));
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !Number.isFinite(new Date(day + "T12:00:00").getTime()))
      return false;
    const data = get().data;
    const seeded = ensureWeek({ ...data, currentWeek: target });
    const week = seeded.weeks[target];
    const allocation = week.allocations.find((item) =>
      item.hatId === hatId && item.day === day && item.hours > 0);
    const boxes = week.boxes.map((box) => box.hatId === hatId
      ? { ...box, tasks: [...box.tasks, { id: uid(), text: trimmed, done: false, ...(life ? { estimateMinutes: 30 } : {}),
          ...(allocation ? { allocationId: allocation.id } : {}) }] }
      : box);
    commit(set, { ...seeded, currentWeek: data.currentWeek,
      weeks: { ...seeded.weeks, [target]: { ...week, boxes } } });
    return true;
  },
  toggleTask: (hatId, taskId) => {
    const next = mapBox(get().data, hatId, (box) => ({
      ...box,
      tasks: box.tasks.map((task) => (task.id === taskId ? { ...task, done: !task.done } : task)),
    }));
    commit(set, next);
  },
  deleteTask: (hatId, taskId) => {
    const result = moveTaskToRecentlyDeleted(get().data, hatId, taskId);
    if (result.changed) commit(set, result.data);
  },
  recentlyDeleted: () => {
    const current = get().data;
    const cleaned = purgeExpiredDeletedTasks(current);
    if (cleaned !== current) commit(set, cleaned);
    return activeDeletedTasks(cleaned);
  },
  restoreDeletedTask: (taskId) => {
    const result = restoreRecentlyDeletedTask(get().data, taskId);
    if (result.changed) commit(set, result.data);
    return { ok: result.changed, reason: result.reason };
  },
  permanentlyDeleteTasks: (taskIds) => {
    const next = permanentlyDeleteRecentlyDeleted(get().data, taskIds);
    if (JSON.stringify(next.deletedTasks) !== JSON.stringify(get().data.deletedTasks))
      commit(set, next);
  },
  overdueTasks: (today) => overdueTasks(get().data, today),
  previewOverdueMove: (ids, targetDay, today) => previewBulkOverdue(get().data, ids, targetDay, today),
  bulkMoveOverdue: (ids, targetDay, today) => {
    const result = bulkRescheduleOverdue(get().data, ids, targetDay, today);
    if (result.moved > 0) commit(set, result.data);
    return { moved: result.moved, outcomes: result.outcomes };
  },
  reorderDayTask: (hatId, day, taskId, beforeId) => {
    const result = reorderDayTask(get().data, hatId, day, taskId, beforeId);
    if (result.changed) commit(set, result.data);
    return result.changed;
  },
  setTaskText: (hatId, taskId, text) => {
    const next = mapBox(get().data, hatId, (box) => ({
      ...box,
      tasks: box.tasks.map((task) => (task.id === taskId ? { ...task, text } : task)),
    }));
    stage(set, next);
  },
  setTaskContent: (hatId, taskId, content) => {
    const next = mapBox(get().data, hatId, (box) => ({
      ...box,
      tasks: box.tasks.map((task) => (task.id === taskId ? { ...task, content } : task)),
    }));
    stage(set, next);
  },
  previewRecurringPlan: (request) => previewRecurringPlan(get().data, request),
  saveRecurringPlan: (request) => {
    const result = applyRecurringPlan(get().data, request);
    if (!result.preview.eligible || result.data === get().data) return false;
    commit(set, result.data);
    return true;
  },
  stopRecurringPlan: (planId, fromWeek) => {
    const next = stopRecurringPlan(get().data, planId, fromWeek);
    if (!next) return false;
    commit(set, next);
    return true;
  },
  previewPlanAhead: (request) => planAheadTransfer(get().data, request).preview,
  transferPlanAhead: (request) => {
    const result = planAheadTransfer(get().data, request);
    if (!result.preview.eligible) return false;
    commit(set, result.data);
    return true;
  },
  previewWeekCopy: (batch) => planWeekCopy(get().data, batch).preview,
  copyWeekForward: (batch) => {
    const result = planWeekCopy(get().data, batch);
    if (!result.preview.eligible || !result.data) return false;
    commit(set, result.data);
    return true;
  },
  setTaskImportant: (hatId, taskId, important) => {
    const week = get().data.weeks[get().data.currentWeek];
    const task = week?.boxes.find((box) => box.hatId === hatId)?.tasks
      .find((item) => item.id === taskId);
    if (!task) return false;
    if (Boolean(task.important) === important) return true;
    const next = mapBox(get().data, hatId, (box) => ({
      ...box,
      tasks: box.tasks.map((item) => item.id === taskId
        ? { ...item, important: important || undefined } : item),
    }));
    commit(set, next);
    return true;
  },
  setTaskEstimate: (hatId, taskId, minutes) => {
    if (minutes !== null && !TASK_ESTIMATE_CHOICES.some((choice) => choice === minutes)) return false;
    const week = get().data.weeks[get().data.currentWeek];
    if (!week?.boxes.find((b) => b.hatId === hatId)?.tasks.some((t) => t.id === taskId)) return false;
    const next = mapBox(get().data, hatId, (box) => ({ ...box,
      tasks: box.tasks.map((task) => task.id === taskId
        ? { ...task, estimateMinutes: minutes ?? undefined } : task) }));
    stage(set, next);
    return true;
  },
  setHatColor: (hatId, color) => {
    if (!ROLE_COLORS.includes(color as (typeof ROLE_COLORS)[number]) && !/^#[0-9A-Fa-f]{6}$/.test(color)) return;
    const data = get().data;
    const next = { ...data, hats: data.hats.map((hat) => (hat.id === hatId ? { ...hat, color } : hat)) };
    commit(set, next);
  },
  setHatCategory: (hatId, category) => {
    const preset = SPREAD_CATEGORIES.find((item) => item.id === category);
    if (!preset) return;
    const data = get().data;
    const next = {
      ...data,
      hats: data.hats.map((hat) => (hat.id === hatId ? { ...hat, category: preset.id, color: preset.color } : hat)),
    };
    commit(set, next);
  },
  addAllocation: (hatId, day, hours = 1) => {
    const data = ensureWeek(get().data);
    const week = data.weeks[data.currentWeek];
    const bank = week.boxes.find((box) => box.hatId === hatId)?.hours ?? 0;
    const spent = week.allocations.filter((item) => item.hatId === hatId).reduce((sum, item) => sum + item.hours, 0);
    const existing = week.allocations.find((item) => item.hatId === hatId && item.day === day);
    let allocations: Allocation[];
    if (existing) {
      const nextHours = bankedHours(existing.hours, bank, spent - existing.hours, existing.hours + hours);
      if (nextHours === existing.hours) return;
      allocations = week.allocations.map((item) => (item.id === existing.id ? { ...item, hours: nextHours } : item));
    } else {
      const take = depositHours(bank, spent, hours);
      if (take <= 0) return;
      const order = week.allocations.filter((item) => item.day === day).reduce((max, item) => Math.max(max, item.order), -1) + 1;
      allocations = [...week.allocations, { id: uid(), hatId, day, hours: take, order }];
    }
    const next = writeWeek(data, { ...week, allocations });
    commit(set, next);
  },
  setAllocationHours: (allocationId, hours) => {
    const data = ensureWeek(get().data);
    const week = data.weeks[data.currentWeek];
    const current = week.allocations.find((item) => item.id === allocationId);
    if (!current) return;
    const bank = week.boxes.find((box) => box.hatId === current.hatId)?.hours ?? 0;
    const others = week.allocations
      .filter((item) => item.hatId === current.hatId && item.id !== allocationId)
      .reduce((sum, item) => sum + item.hours, 0);
    const nextHours = bankedHours(current.hours, bank, others, hours);
    if (nextHours === current.hours) return;
    const allocations = week.allocations.map((item) => (item.id === allocationId ? { ...item, hours: nextHours } : item));
    const next = writeWeek(data, { ...week, allocations });
    commit(set, next);
  },
  moveAllocation: (allocationId, day, order) => {
    const data = ensureWeek(get().data);
    const week = data.weeks[data.currentWeek];
    const current = week.allocations.find((item) => item.id === allocationId);
    if (!current) return;
    const sameDay = week.allocations.find((item) => item.hatId === current.hatId && item.day === day && item.id !== allocationId);
    let allocations = week.allocations.filter((item) => item.id !== allocationId);
    if (sameDay && day !== current.day) {
      allocations = allocations.map((item) =>
        item.id === sameDay.id ? { ...item, hours: clampHours(item.hours + current.hours) } : item,
      );
      // Tasks on the folded allocation follow the one that survives.
      const next = writeWeek(data, repointTasks({ ...week, allocations }, current.id, sameDay.id));
      commit(set, next);
      return;
    } else {
      const siblings = allocations.filter((item) => item.day === day);
      const nextOrder = order ?? siblings.reduce((max, item) => Math.max(max, item.order), -1) + 1;
      allocations = [...allocations, { ...current, day, order: nextOrder }];
      allocations = allocations
        .filter((item) => item.day === day)
        .sort((a, b) => a.order - b.order)
        .map((item, index) => ({ ...item, order: index }))
        .concat(allocations.filter((item) => item.day !== day));
    }
    const next = writeWeek(data, { ...week, allocations });
    commit(set, next);
  },
  reorderAllocation: (allocationId, beforeId) => {
    const data = ensureWeek(get().data);
    const week = data.weeks[data.currentWeek];
    const current = week.allocations.find((item) => item.id === allocationId);
    if (!current) return;
    const siblings = week.allocations
      .filter((item) => item.day === current.day && item.id !== allocationId)
      .sort((a, b) => a.order - b.order);
    const index = beforeId ? siblings.findIndex((item) => item.id === beforeId) : siblings.length;
    if (index < 0) return;
    siblings.splice(index, 0, current);
    const allocations = week.allocations
      .filter((item) => item.day !== current.day)
      .concat(siblings.map((item, order) => ({ ...item, order })));
    const next = writeWeek(data, { ...week, allocations });
    commit(set, next);
  },
  moveSpreadToDay: (hatId, day, hours = 1) => {
    get().addAllocation(hatId, day, hours);
  },
  changeWeek: (direction) => {
    get().moveWeek(direction);
  },
  carryOver: (picks) => {
    const data = ensureWeek(get().data);
    const result = carryOpenTasks(data, picks);
    if (result.data !== data) commit(set, result.data);
    return result.moved;
  },
  lifeUndoable: (run) => {
    const state = get();
    const before = structuredClone(state.data);
    run();
    flushSpread();
    const after = structuredClone(get().data);
    if (JSON.stringify(before) === JSON.stringify(after)) return null;
    const id = `life-${uid()}`;
    lifeEdits = [...lifeEdits.filter((item) => !item.undone), {
      id, profileId: state.activeId ?? "", weekKey: before.currentWeek, before, after, undone: false,
    }].slice(-10);
    return id;
  },
  undoable: (run) => {
    const before = get().data;
    run();
    const after = get().data;
    const edit = makeEdit(uid(), get().activeId ?? "", before, after);
    if (!edit) return null;
    const deletions = deletionsCreated(before, after);
    const others = otherWeeksChanged(before, after);
    const hatsChanged = JSON.stringify(before.hats) !== JSON.stringify(after.hats);
    const stored: UndoEdit = {
      ...edit,
      ...(deletions.length ? { deletions } : {}),
      ...(others.length ? { others } : {}),
      ...(hatsChanged ? { hats: { before: before.hats, after: after.hats } } : {}),
    };
    editStack = pushEdit(editStack, stored);
    redoStack = [];
    return edit.id;
  },
  undoEdit: (editId) => {
    const life = lifeEdits.find((item) => item.id === editId);
    if (life) {
      const state = get();
      if (life.undone || state.activeId !== life.profileId || state.data.currentWeek !== life.weekKey ||
          JSON.stringify(state.data) !== JSON.stringify(life.after)) return false;
      commit(set, structuredClone(life.before)); life.undone = true; return true;
    }
    const edit = editStack.find((item) => item.id === editId);
    if (!edit) return false;
    const state = get();
    if (!canUndo(edit, state.activeId ?? "", state.data) ||
        !weeksAre(state.data, edit.others, "after")) return false;
    editStack = editStack.filter((item) => item.id !== editId);
    const restored = withHats(withWeeks(state.data, edit.others, "before"), edit, "before");
    commit(set, dropRevivedDeletedTasks(applyUndo(edit, restored)));
    redoStack = pushEdit(redoStack, edit);
    return true;
  },
  redoEdit: (editId) => {
    const life = lifeEdits.find((item) => item.id === editId);
    if (life) {
      const state = get();
      if (!life.undone || state.activeId !== life.profileId || state.data.currentWeek !== life.weekKey ||
          JSON.stringify(state.data) !== JSON.stringify(life.before)) return false;
      commit(set, structuredClone(life.after)); life.undone = false; return true;
    }
    const edit = redoStack.find((item) => item.id === editId);
    const state = get();
    if (!edit || edit.profileId !== (state.activeId ?? "") ||
        JSON.stringify(state.data.weeks[edit.weekKey]) !== JSON.stringify(edit.before) ||
        !weeksAre(state.data, edit.others, "before")) return false;
    redoStack = redoStack.filter((item) => item.id !== editId);
    const reapplied = withHats(
      withWeeks({ ...state.data, weeks: { ...state.data.weeks, [edit.weekKey]: edit.after } }, edit.others, "after"),
      edit, "after");
    commit(set, withDeletions(reapplied, edit.deletions));
    editStack = pushEdit(editStack, edit);
    return true;
  },
  assignTask: (hatId, taskId, allocationId) => {
    const data = ensureWeek(get().data);
    const result = assignTaskTo(data, hatId, taskId, allocationId);
    if (result.ok && result.changed) commit(set, result.data);
    return result.ok ? { ok: true, changed: result.changed } : result;
  },
  removeAllocation: (allocationId) => {
    const data = ensureWeek(get().data);
    const week = data.weeks[data.currentWeek];
    const allocations = week.allocations.filter((item) => item.id !== allocationId);
    const boxes = week.boxes.map((box) => ({
      ...box,
      tasks: box.tasks.map((task) => (task.allocationId === allocationId ? { ...task, allocationId: undefined } : task)),
    }));
    const next = writeWeek(data, { boxes, allocations });
    commit(set, next);
  },
  rollover: (force = false) => {
    const data = ensureWeek(get().data);
    const source = data.weeks[data.currentWeek];
    if (!source || source.boxes.length === 0) return "empty";
    const nextKey = shiftWeek(data.currentWeek, 1);
    const destination = data.weeks[nextKey];
    if (!force && weekIsPopulated(destination)) return "confirm";
    const copied = cloneWeek(source);
    const next = {
      ...data,
      currentWeek: nextKey,
      weeks: { ...data.weeks, [nextKey]: copied },
    };
    commit(set, next);
    return "done";
  },
  copyLastWeek: () => {
    const data = ensureWeek(get().data);
    const previous = data.weeks[shiftWeek(data.currentWeek, -1)];
    if (!previous) return false;
    // cloneWeek gives every task and allocation a new id (and re-points each task at its own
    // allocation), so the copy can never share an identity with the week it came from.
    const copy = cloneWeek(previous);
    const next = {
      ...data,
      weeks: { ...data.weeks, [data.currentWeek]: copy },
    };
    commit(set, next);
    return true;
  },
  replaceData: (incoming) => {
    const open = get().profiles.find((profile) => profile.id === get().activeId);
    if (open?.syncId) return false;
    let data = normalizeData(incoming);
    if (data.capture || get().data.capture) {
      if (readSchemaVersion(localStorage) !== CURRENT_SCHEMA) return false;
      data = { ...data, capture: newCaptureGeneration(data.capture) };
    }
    return writeCheckedProfile(set, purgeExpiredDeletedTasks(data)) !== null;
  },
  applySynced: (incoming, name) => {
    const data = normalizeData(incoming);
    // A merge that did not reach storage must not look applied: the sync state would then run
    // ahead of the saved planner, and the next pass would read the old planner as an edit that
    // undoes iCloud's change. Throwing lets the session put its state back.
    pending = null;
    if (persistTimer !== null) {
      window.clearTimeout(persistTimer);
      persistTimer = null;
    }
    if (!put(activeStore, JSON.stringify(data))) throw new Error("couldn't save the synced changes");
    set({ data });
    const { activeId, profiles } = get();
    const label = name ? cleanName(name) : "";
    if (label && activeId) {
      const next = profiles.map((profile) => (profile.id === activeId && profile.name !== label ? { ...profile, name: label } : profile));
      if (next.some((profile, i) => profile !== profiles[i]) && writeProfiles(next)) set({ profiles: next });
    }
  },
  setSyncId: (profileId, syncId) => {
    const next = get().profiles.map((profile) => {
      if (profile.id !== profileId) return profile;
      const { syncId: _old, ...rest } = profile;
      void _old;
      return syncId ? { ...rest, syncId } : rest;
    });
    if (!writeProfiles(next)) return false;
    set({ profiles: next });
    return true;
  },
  addSyncedProfile: (name, syncId, incoming) => {
    const id = uid();
    const created = withProfile(get().profiles, name, id);
    const profile = created?.[created.length - 1];
    if (!created || !profile) return null;
    if (!put(profile.store, JSON.stringify(normalizeData(incoming)))) return null;
    const next = created.map((item) => (item.id === id ? { ...item, syncId } : item));
    if (!writeProfiles(next)) {
      drop(profile.store);
      return null;
    }
    set({ profiles: next });
    return id;
  },
  restoreRoom: () => {
    flushSpread();
    return restoreCapacity(get().profiles.length, emptyProfileId(get()) !== null);
  },
  rollbackToCopy: (entries) => {
    flushSpread();
    const plan = planRollback(entries);
    if (!plan.ok) return { ok: false, reason: plan.reason };
    const profileKeys = new Set(plan.profiles.map((profile) => profile.store));
    let writes = plan.writes;
    try {
      writes = writes.map((write) => profileKeys.has(write.key)
        ? { ...write, value: rotateStoredCapture(write.value) } : write);
      for (const key of profileKeys) {
        if (writes.some((write) => write.key === key)) continue;
        const value = localStorage.getItem(key);
        if (value === null) continue;
        const rotated = rotateStoredCapture(value);
        if (rotated !== value) writes.push({ key, value: rotated });
      }
    } catch {
      return { ok: false, reason: "damaged" };
    }
    const committed = commitRestore(txStorage, { writes, rosterKey: PROFILES_KEY, rosterValue: plan.rosterValue });
    if (!committed.ok) return { ok: false, reason: committed.rolledBack ? "write-failed" : "rollback-failed" };
    // The roster is the commit point; bodies of profiles that are no longer listed are only leftovers.
    const keep = new Set(plan.profiles.map((profile) => profile.store));
    for (const old of get().profiles) if (!keep.has(old.store)) drop(old.store);
    failureReported = false;
    notifyStorageChanged();
    const active = plan.profiles.find((profile) => profile.id === plan.activeId) ?? plan.profiles[0];
    pending = null;
    const loaded = adopt(active);
    set({ profiles: plan.profiles, activeId: active.id, ...loaded });
    return { ok: true, profiles: plan.profiles.length };
  },
  restoreAsNew: (payload, select) => {
    flushSpread();
    const emptyId = emptyProfileId(get());
    const plan = planRestoreAsNew(payload, get().profiles, uid, { select, replaceEmpty: emptyId });
    if (!plan.ok) return plan;
    const apply = (): RestoreResult => {
    // All or nothing: bodies, then the roster as the commit point, with every key journalled so a
    // failure (or a kill part-way) puts everything back.
    const committed = commitRestore(txStorage, { writes: plan.writes, rosterKey: PROFILES_KEY, rosterValue: JSON.stringify(plan.profiles) });
    if (!committed.ok) return { ok: false, reason: committed.rolledBack ? "write-failed" : "rollback-failed" };
    failureReported = false;
    notifyStorageChanged();
    if (plan.replacedId && plan.replacedId === get().activeId) {
      const filled = plan.profiles.find((profile) => profile.id === plan.replacedId);
      if (filled) {
        const loaded = adopt(filled);
        set({ profiles: plan.profiles, ...loaded });
        return { ok: true, added: plan.writes.length, replacedEmpty: true, skipped: plan.skipped };
      }
    }
    set({ profiles: plan.profiles });
    return { ok: true, added: plan.writes.length, replacedEmpty: plan.replacedId !== null, skipped: plan.skipped };
    };
    const restoreBaseline = JSON.stringify({ profiles: get().profiles, activeId: get().activeId, data: get().data });
    const entries = payload.nativeFiles ?? [];
    if (!entries.length && !fileReferences(payload.stores).length) return apply();
    return (async (): Promise<RestoreResult> => {
      if (!await verifyNativeFiles(payload.stores, entries)) return { ok: false, reason: "write-failed" };
      const mapped = entries.filter(e => plan.profileMap[e.profileId]).map(e => ({ ...e, profileId: plan.profileMap[e.profileId] }));
      try {
        return await recoverNativeFiles(mapped, (): RestoreResult => {
          const unchanged = restoreBaseline === JSON.stringify({ profiles: get().profiles, activeId: get().activeId, data: get().data });
          return unchanged ? apply() : { ok: false, reason: "write-failed" };
        });
      } catch { return { ok: false, reason: "write-failed" }; }
    })();
  },
}));

/**
 * Back up the whole planner: every profile, the roster and the settings. The active profile is
 * taken from memory, so a change that has not reached storage yet is still in the file.
 */
/** The text of a full backup file for the open planner. Shared by the web save and the native sheet. */
export async function buildBackupText(data: SpreadData): Promise<string> {
  flushSpread();
  const payload = collectFullPayload(localStorage, new Date(), null);
  const activeId = useSpread.getState().activeId;
  if (activeId) payload.stores[activeId] = JSON.stringify(data);
  return fullBackupText(payload);
}

export async function saveBackup(data: SpreadData): Promise<SaveResult> {
  const blob = new Blob([await buildBackupText(data)], { type: "application/octet-stream" });
  return saveFile(blob, `Spread-${data.currentWeek}.spread`);
}

/** Retry the existing in-memory plan after a storage failure; no alternate snapshot or migration. */
export function retrySpreadSave(): boolean {
  flushSpread();
  return put(activeStore, JSON.stringify(useSpread.getState().data));
}
