# Spread V1 reliability baseline

Source baseline dd2216772bb6090582dc390779048228a9c6d2f6. Windows, Node 22.23.5, npm 10.9.9. Lockfile SHA-256 5a949fe9bbb9304ce6c92a7bd2987efd5585aaffa0d16f2005536b103d57c5ed.

| Acceptance | Evidence | Remaining |
| --- | --- | --- |
| 08-AC01/02 | Bridge recovery test reloads saved data into a new dispatcher and refuses a stale command. Existing cases cover profile, week and revision changes. | Device offline termination and return. |
| 08-AC03/04 | Prepared dispatch/recovery/upgrade suite checks refused storage, explicit retry, historical fixtures and unsupported versions. | Verify draft and retry on installed iPhone and iPad. |
| 08-AC05/06 | Unsigned simulator workflow offers focused durability runs. | Device startup, memory and repeat-interaction measurements and iPhone/iPad validation. |

`npm ci --offline --ignore-scripts` completed with the pinned lockfile. The four focused projection, dispatch, recovery and upgrade suites passed 96 tests with exit 0.

For device measurements use the same authorized build, fixture, device, OS, power and thermal conditions for both runs. Use an empty/small fixture and the existing dense fixture with offline local data. Capture 10 cold starts from process launch to the first interactive Life control, warm returns, and peak memory during repeated card selection and task edits. Record raw times, median and range, capture device/OS/fixture/toolchain, and report missing runs as owed. Store no task text, role names or photos in measurement logs.
