# Spread V2 implementation evidence

Branch `codex/spread-v2`. Baseline `dd2216772bb6090582dc390779048228a9c6d2f6`. The baseline was reverified against the remote. The V1 assignment drafts were open and kept in their own worktrees. The existing local and cloud storage formats are at schema 5.

## What exists on this branch

| Assignment | Status and evidence |
| --- | --- |
| V2-00 | The approved Life card and task Notes designs are paired with the proposed medium/small widget, expanded activity and calendar import states. Actual native baseline evidence is linked below. |
| V2-01 | Debug-only WidgetKit and ActivityKit instrumentation publishes synthetic action markers. Foundation `NSItemProvider` tests exercise a temporary `.ics` file and an arbitrary URL. The parser covers structured input and never fetches a link. Native host observations are tracked below. |
| V2-02 | A versioned, immutable pending inbox uses an atomic file publish and an interprocess lock. Tests exercise reopening, collisions, validation, full inbox and writer contention. Canonical commit and acknowledgement require the [storage exception](canonical-capture.md). |
| QT-01–04 | The independent calculations keep placed and actual seconds separate and split verified active segments at midnight, excluding pauses. Production sessions, balances, history, widget actions and Dynamic Island controls require canonical acknowledgement. |
| CI-01–03 | Bounded preview and Notes formatting exist. Saving the event into the selected Life card requires the approved transaction. The Share Extension target and import sheet remain pending. |
| CI-04 | Existing file sharing is the first candidate. An alternate EventKit workflow requires a separate owner decision. |

## Source map and limits

| Surface | Current owner | V2 decision |
| --- | --- | --- |
| Life card and Focus | `Life/LifeRoot.swift`, `Life/LifeWalletStack.swift`, `Focus/SpreadFocusSession.swift`, `Focus/SpreadFocusIntents.swift`, `Focus/SpreadFocusLiveActivityController.swift` | The current remaining-hours label measures placement. V2 measures actual time separately. An activity is a projection of a session. A V1 Focus completion alone is insufficient to calculate actual time. |
| Widget projection | `Widget/SpreadLifeCardsPublisher.swift`, `ios/App/SpreadWidget/SpreadTodayWidget.swift`, the existing App Group | Use the role identifier, the role name, and the number relevant to that widget. Reduce available controls by family. The debug route probe records only a test action. |
| Calendar ingress | `Capture/SpreadCalendarProvider.swift`, `Capture/SpreadCalendarPayload.swift` | Prefer an iCalendar file or calendar event representation and validate structured text. The reader takes ownership inside the provider callback and releases the private copy. The probe permits 128 KiB and 12 events in a payload, enforces line and field bounds, and returns explicit failures for unsupported content. |
| Task and Notes | `Sheets/TaskSheet.swift`, `Life/LifeTaskContent.swift`, `src/lib/spread/model.ts` | Preserve the user-editable one-line title, event details in the existing Notes block, and an optional supported estimate. A 50-minute event retains 50 minutes in Notes. The event’s time is a suggestion for planning. |
| Canonical writer | `Planner/LivePlanner.swift`, `src/lib/spread/native-v2-dispatch.ts`, `store.ts`, `native-mirror.ts` | The existing replay map is volatile. Creating the task and modifying its estimate with separate calls would allow partial import. Save the whole effect and receipt in one checked operation. |

Paths without a root prefix are in `ios/SpreadNativeV2/Sources/SpreadNativeV2/` or `src/lib/spread/` as listed.

Initial parsing is limited to a single VCALENDAR, with one or more selectable VEVENTs. It preserves UTC, supported IANA zones, floating local values, and all-day dates with an exclusive end. It rejects duplicate event UIDs within a payload, canceled events, recurrence rules and exceptions, unknown TZIDs, mismatched endpoints, and duration-only events. The current triage for these inputs is to export a single dated event as an `.ics` file or enter the task manually. Source-app behavior determines which branches are offered to users.

## V2-00 and G1 comparisons

- The [comparison board](storyboard.html) pairs the [focused native Work card](captures/native-life-work-focused.jpg) and [approved task Notes reference](../life-ios-reference/final-task-notes.png) with the compositions. The [native Life stack](captures/native-life-baseline.jpg) and focused Work frame came from the fixture in [run 48144013421](https://github.com/WGLewis0721/spread-app/actions/runs/48144013421). The [approved Life card reference](../life-ios-reference/final-life-focus.png) shows the established focus and task layout. The [matching-tree native launch capture](captures/native-main-launch.jpg) is from iPhone 17 Pro Max, iOS 26.5, Xcode 26.6 build 17F113. The source tree in [run 47969152603](https://github.com/WGLewis0721/spread-app/actions/runs/47969152603) equals the baseline tree. Five individual regression journeys failed before the target surfaces could be exercised. The launch image shows What’s New.
- The native simulator rendered the expanded synthetic probe. The follow-up log confirmed the tap reached Spread’s intent. The write failed in the unsigned simulator and the activity showed “Test storage unavailable.” Shared persistence requires separate verification. [Expanded probe](captures/native-synthetic-activity-ready.jpg) · [Storage failure feedback](captures/native-synthetic-activity-storage-unavailable.jpg) · [First simulator recording](captures/native-synthetic-activity.mp4) · [Follow-up recording](captures/native-synthetic-activity-response.mp4)
- Dime’s large weekly quantity and Daylish’s active identity and control grouping were reviewed against the proposed surfaces. Notion’s picker informs explicit destination choice. Things demonstrates sharing from a source app and preserving context in Notes. Spread’s active `LifePalette`, editorial role art and existing control sizes govern the proposed rendering. The browser board uses a system UI font for mock controls and does not reproduce the native typeface, safe areas, Dynamic Island cutout or home-screen materials. [Dime widget](https://refero.design/screens/c938dca3-861e-4fa6-b0e8-3f387cef91cc) · [Daylish activity](https://refero.design/screens/6f87bb65-78dc-428c-8d39-2c4bca2e29fe) · [Notion picker](https://refero.design/screens/3dac8990-8db8-4a04-af9f-d2653f071c5a) · [Things sharing](https://culturedcode.com/things/support/articles/2803569/)
- The board uses `Left to spend this week` for the widget so it reads independently of the card’s placed hours. The compact layout uses one 44 px browser control. An opaque panel and visible edge keep the dark activity readable. The timer digits stay on one line as the role and action row wrap. The Add to Spread composition contains one editable summary, one destination, a supported estimate, a Notes disclosure and a Save action. Its waiting state retains the displayed confirmed balance.
- Browser evidence from Chromium Headless Shell 153.0.8010.12 with reduced motion for the primary stills. [Light phone](captures/phone-light.jpg) · [Dark split width](captures/split-width-dark.jpg) · [Light side-by-side](captures/comparison-light.jpg) · [320 px dark at 150% text](captures/phone-large-text-dark.jpg) · [Unavailable share composition](captures/unsupported-share-composition.jpg) · [Interaction recording](captures/storyboard-interactions.webm)

| Gate | Fit and finish | Look and feel | Polish | Precision | UI/UX | Remaining evidence |
| --- | --- | --- | --- | --- | --- | --- |
| G1 | Needs work | Needs work | Unreviewed | Needs work | Needs work | Browser compositions reviewed. Compare final native widget, activity and sheet with preserved Life/Notes. |
| G2 | Unreviewed | Unreviewed | Unreviewed | Unreviewed | Unreviewed | Native supported families, installed iPad, safe areas, keyboard, large text and VoiceOver. |
| G3 | Unreviewed | Unreviewed | Unreviewed | Unreviewed | Unreviewed | Real action and host-return recordings, app and planner persistence, failure paths. |
| G4 | Unreviewed | Unreviewed | Unreviewed | Unreviewed | Unreviewed | In-flight frame and rapid-tap traces, transition and accessibility settings. |
| G5 | Unreviewed | Unreviewed | Unreviewed | Unreviewed | Unreviewed | Physical device review and owner signoff. |

## V2-01 route inventory

| Source | Exercised input and observation | Evidence owed |
| --- | --- | --- |
| Synthetic Foundation provider | A typed file and structured UTF-8 text returned the expected event preview. Ordinary shared text failed validation. An arbitrary URL was rejected without invoking its representation. | Run the same inputs from a native host with the Share Extension present. |
| Files | A [synthetic `.ics` file](synthetic-review.ics) is available for a repeatable fixture. | Files app version/OS, Open or Share, observed registered UTIs, transient copy, Cancel and host return. |
| Mail | Fixture can be sent as an attachment by the device tester. | Mail app version/OS, MIME/UTI, return to message, unsupported body and attachment cases. |
| Apple Calendar | Direct event Share to Spread is unverified. | Try Event details on physical iPhone/iPad. Record the exact options and values and whether a share representation is present. |
| Google Calendar and Outlook | Direct event sharing is unverified. | Record app versions, supported menu options and actual payloads with a synthetic event in each. |
| Home Screen widget | Debug-only Capture Route Probe has a test action. | Add the probe widget, background Spread, tap once and confirm the recorded result without app foreground. Record replay and timeline behavior. |
| Dynamic Island and Lock Screen | In the iOS 26.5 simulator, an expanded Dynamic Island tap reached the intent and showed the resulting storage failure. The action is configured to require system authentication. | Verify a successful shared write on an authorized physical build. Cover Dynamic Island and Lock Screen with authentication accepted and canceled, activity disabled, dismissed and unavailable. |

An unsupported host still has the manual task path. A future share extension can offer retry with an exported supported file once the route is proven. There is no EventKit permission prompt in these increments. The provider copies before the callback returns as required by Foundation. [Apple provider API](https://developer.apple.com/documentation/foundation/nsitemprovider/loadfilerepresentation(fortypeidentifier:completionhandler:)) · [Widget interactivity](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities) · [ActivityKit presentations and lifetime](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities) · [RFC 5545](https://www.rfc-editor.org/rfc/rfc5545)

### Repeat the native checks

1. Use an authorized Debug install and a disposable planner. Run the unsigned native verification workflow with `v2-capture-audit` for the fixture-based Life card, task Notes and Focus timer, plus the synthetic activity. Read the individual tests and their attachments. The probe launcher accepts the Debug argument `-SpreadV2StartCaptureProbe` and requests one activity after the scene becomes active.
2. On an iPhone, add the Debug **Capture Route Probe** widget. Return to the Home Screen and tap **Test action** while Spread is backgrounded and again after termination. Record whether the widget updates and whether the app foregrounds. Try the live probe in compact and expanded Island, Lock Screen, and with Live Activities disabled. Record the result after accepting and canceling authentication. Use the Lock Screen and widgets on an iPad where system support allows.
3. After the share target is available, send [the synthetic fixture](synthetic-review.ics) through Files and Mail. Use a matching synthetic event in Apple Calendar, Google Calendar and Outlook. Record app and OS versions, share steps, type identifiers and synthetic payload shape. Try a web link, ordinary text and an unsupported attachment as recovery cases. Confirm the host remains usable after Cancel and after a capture. Keep actual calendar data out of screenshots and logs.

## Engineering record

| Check | Result |
| --- | --- |
| Windows, Node 22.23.5, npm 10.9.9, pinned lockfile | `npm ci --offline --ignore-scripts --no-audit --no-fund`, exit 0. `npm run typecheck`, exit 0. `npm run lint`, exit 0 with seven existing warnings. |
| Planner / bridge | `npm run test:spread` with Git’s unzip on PATH, exit 0. 594 passed. |
| Scripts | `npm run test:scripts`, exit 1, with eight path-related design-doc failures on Windows. The same eight reproduced directly on the unchanged, matching baseline tree. |
| Local web build | `node scripts/with-app-env.mjs node node_modules/vite/bin/vite.js build`, exit 0. Produced a local output directory only. |
| Storyboard | `node docs/evidence/spread-v2/capture-storyboard.mjs`, exit 0. Four layouts checked for overflow, missing images and controls under 44 CSS px. Keyboard activation, pending feedback, pause/resume, explicit destination, 50-minute details and cancel were exercised in Chromium. |
| Swift packages | [Run 48092807000](https://github.com/WGLewis0721/spread-app/actions/runs/48092807000), candidate `f98067e0ff0dda4a6ec2e730ba8cc252d48621af`, Xcode 26.6, Apple Swift 6.3.3. Package job passed. The earlier `addffb8` compile caught optional summary unwrapping and was superseded. |
| Draft candidate | [PR #282](https://github.com/WGLewis0721/spread-app/pull/282), candidate `6e7c8374e0e2b6408fd9c445ddca313c479569b9`. Repository CI, source preflight and iOS 17 target type-check passed. The macOS job ran 167 native package and 45 unchanged cloud package tests with zero failures. It included the synthetic text provider and exact-seconds accounting tests. |
| iOS 17 simulator SDK | [Run 48093569264](https://github.com/WGLewis0721/spread-app/actions/runs/48093569264), candidate `fce21f54a73e7033e40bc3d79b79a3a6a0cda5f1`. Widget and package type checks passed. |
| Initial installed audit | [Run 48093345665](https://github.com/WGLewis0721/spread-app/actions/runs/48093345665), candidate `fce21f54a73e7033e40bc3d79b79a3a6a0cda5f1`. App and widget built without signing, passed manifest and device-family checks, and launched on iPhone 17 Pro Max, iOS 26.5. The strict UI audit failed 2 of 2. The late What’s New sheet blocked the Life card. The expanded activity rendered its action, but the action did not produce confirmation within eight seconds. |
| Recovery audit | [Run 48097713754](https://github.com/WGLewis0721/spread-app/actions/runs/48097713754), candidate `51b4948fc1094f7effeb5f1dd289e029a01572da`. The build and launch passed. The route logs proved intent execution and a failed shared write. The fallback appeared in the Island. The fixture still stalled at Opening your plan, so Notes and Focus were not captured by this run. |
| Installed payload and route | [Run 48139565538](https://github.com/WGLewis0721/spread-app/actions/runs/48139565538), candidate `54d0ea22615fba0770fe72a6f0ffdc52329de489`. The installed app registered and used `com.apple.ical.ics` for the 178-byte synthetic file, preserving the title and exact 50 minutes in UTC. The Dynamic Island journey passed route and feedback checks and logged that the shared App Group container was unavailable. The fixture exposed the Work card in the accessibility hierarchy, but the test waited for its covered center before trying the exposed strip. |
| Final baseline retry | [Run 48144013421](https://github.com/WGLewis0721/spread-app/actions/runs/48144013421), candidate `f8e8ddf479cb3495b0aaf364476ba1c0454efdb2`. Unsigned build, iPhone/iPad manifest checks, launch, installed calendar file and the Dynamic Island route passed. The tap on the exposed strip opened the Work card and the recording includes the Focus entry point. The strict baseline journey failed while waiting for the Tasks button, so native task Notes and the Focus timer sheet remain owed. |

Revert the branch commits to remove the probes. They do not create planner records. The only platform configuration change is the branch-specific Vercel deployment opt-out for unsigned remote verification.
