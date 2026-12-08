# Canonical capture transaction

V2-02 requires the planner effect and its receipt to survive the same save, including a crash after save and before acknowledgement. A stable task ID catches a replay while that task still exists. After deletion, Undo, or restore of an older snapshot, the ID alone can no longer prove that capture was applied. The native App Group inbox holds requests in transit. It has no planner state or canonical acknowledgement.

## Save and recovery contract

1. The app publishes a disposable destination snapshot with the active profile ID, an opaque generation UUID, and stable Life IDs. Only a bounded allowlist of display fields goes to the widget. A switch or restore revokes the old snapshot before publishing the new context. Ingress already captures version, profile, generation, destination, timestamp and an immutable request ID. The writer verifies all of them against the current planner before applying a request. Deleted destinations and older generations remain reviewable. Reassignment requires explicit confirmation and a replacement command.
2. Reconciliation runs in the existing serialized dispatcher. Check the persisted receipt before the mutation. Use one checked profile-store write to commit both a new incomplete task or actual time record and its receipt. Calendar creation includes its one-line title, the existing plain Notes block and the optional supported estimate in that one write. A missing estimate stays unset. Ordinary debounced staging is unsuitable for this operation. If the same ID has different input, report a conflict. Duplicate delivery of identical input returns the first result, including after the user deletes or corrects the original entry.
3. Keep the App Group file until the app receives durable acknowledgement for that same request and profile. The current localStorage write and native mirror flush are distinct. Reconcile their failure modes before sending acknowledgement. If mirror persistence fails after local mutation, retain ingress and retry publication of the same committed pair. A receipt needs a profile-scoped effect ID, commit status, and a digest of its normalized command. It needs no event title, note, meeting URL or task text. If either local copy recovers from interruption, it must contain both fields or neither. The existing `flushMirror()` starts a background flush and returns no outcome. A checked path needs to confirm the matching saved snapshot and report refusal to the reconciler.
4. Rotate the generation on each replace or recovery that rolls a profile back, within the checked restore operation. Preserve previously applied effects and receipts from the restored copy together. Reject stale automatic replay following restore. Keep a pending command visible to the user if it no longer reconciles, with explicit retry or discard. “Saved to your plan” is reserved for a confirmed commit. Existing sync remains suspended and cannot implicitly begin carrying actual-time or capture data.

## Additive storage and backup

- Bump the existing version guard from schema 5 to 6 before a writer can produce V2 data. Add optional validated per-profile capture metadata and actual-time entries. Existing profiles load with no captured receipts and no actual-time records, so the migration needs no bulk rewrite. Use the existing pre-migration snapshot. An older build sees the newer marker and locks writes. Do not lower that marker to roll back the UI.
- Keep the existing full-backup envelope format and checksum. The profile payload already carries the stored profile text. Validate the optional V2 data on intake and round-trip the complete effect and receipt pair. A full restore into a new profile assigns a new capture generation and never imports the device-local App Group inbox. For an existing-profile restore from a legacy one-profile file, rotate generation inside the replace transaction before publishing the restored context. Suppress duplicate recovery without restoring or reapplying a pending request from another profile.
- Receipt compaction must invalidate all replay tokens covered by the removed receipts. Keep receipts for the accepted generation. If retention eventually needs compaction, rotate generation and surface old unresolved commands for review before dropping their receipts. The writer must never apply an old-generation command as new simply because the receipt was compacted.
- A closed Quick Time record stores seconds and stable identity. Tracking assigns each active segment to calendar days in the zone captured at Start. Fixed logs use the local day of the action. Weekly projections use the planner’s Monday boundary. Paused segments contribute zero. An uncertain open segment requires review and the user can save only previously verified segments. V1 Focus remains a countdown and creates no actual-time records. The app and extension use Darwin’s continuous monotonic clock to include device sleep when checking continuity. [Apple continuous time API](https://developer.apple.com/documentation/kernel/1646199-mach_continuous_time)

## Requested file exception

| File | Reason |
| --- | --- |
| `src/lib/spread/schema.ts` | Protect the additive profile format and prevent a downgrade from discarding new fields on write. |
| `src/lib/spread/model.ts` | Define and normalize the optional profile ledger and receipt metadata. |
| `src/lib/spread/store.ts` | Add one checked planner write and ensure generation changes in the existing replace/clone paths. Scope excludes unrelated store behavior. |
| `src/lib/spread/backup.ts` | Validate schema 6 intake and preserve the paired state through full and legacy backup restore. |
| `src/lib/spread/native-mirror.ts` | Expose a checked native persistence outcome for the existing mirror if verification confirms its current flush cannot acknowledge the commit. Preserve recovery behavior and existing callers. |

The existing dispatcher and native bridge may receive narrowly scoped command and status wiring. Start without changing `restore-tx.ts` or `restore-apply.ts`. The requester must approve any newly demonstrated need to widen the restricted files. Cloud, sync, server, backup transport and release remain outside this exception.

## Required acceptance before wiring either producer

| Case | Expected |
| --- | --- |
| Crash before publishing ingress | No planner effect and no accepted request. |
| Crash after ingress, before canonical save | The original request remains pending. One replay can commit it. |
| Crash between mutation and acknowledgement | Recovered state has both the effect and receipt or neither. Replay never adds a second effect. |
| Duplicate ID, changed payload or deletion of effect | Changed payload fails validation. An identical replay returns the stored receipt without resurrecting the effect. |
| Multiple producers, disk refusal, stale destination or profile switch | Queue or retry confirmed commands without auto-reassigning or claiming success. |
| Interrupted upgrade, older binary, full or legacy restore, mirror-only recovery | Preserve saved planner data and retire stale native ingress. No duplicate effects. |

The owner approved this exception. The local transaction, typed acknowledgement and both native producers are implemented. Tests use synthetic profiles and cover receipt replay, storage refusal, mirror read-back, restore, the downgrade guard and stale correction after Undo. The unsigned simulator demonstrated a fixed 15-minute save in the application using the isolated audit inbox. A physical build is required to verify the shared container across the production widget, Share Extension and app processes. [Native evidence](README.md)
