# Cleaning Party

Cleaning Party turns household cleaning into a short, shared session — a
"party" — instead of a lonely open-ended chore. One person starts a run, the
household joins on their own devices, everyone picks tasks off the same list,
and when the timer ends the app produces a **Done together** card showing who
did what.

Built for households where getting started is the hard part: tasks are broken
into small steps with a defined first action and a clear stopping point, and a
finished party can be re-run in one tap.

## Features

- **Task parties** — start a timed cleaning session and work through a shared
  task list together, in real time.
- **Task groups** — save sets of tasks (e.g. a "weekly refresh" group) and
  start a party from a group.
- **One-tap re-run** — re-run a finished party exactly as it was, from its
  frozen task snapshot, even if the group has since been edited or deleted.
  Starting is always manual — nothing ever fires on a schedule.
- **Done together card** — at the end of a run, a summary card tallies each
  member's completed tasks, in completion order, with total elapsed time,
  ready to share.
- **Household wrap-up style** — connected household members share the Done
  together presentation choice; sound and reminder settings stay on each
  device.
- **Household sharing via CloudKit** — parties sync between household
  members' devices using iCloud; sharing is optional and the app works fully
  solo.
- **Bite-size tasks** — every task carries small steps, a first action, a
  stopping point and a shorter "bite" version for low-energy days.
- **Widgets and Apple Watch** — home-screen widgets and a Watch companion
  show the live party state.

## Structure

- `Sources/` — the iOS app (SwiftUI) plus the shared core logic: party store,
  task groups, CloudKit sync (`CloudSync.swift`), reminders and widgets.
- `Shared/` — code shared between the app, widgets and Watch app (party
  snapshots, the Watch companion contract).
- `WatchApp/`, `WatchWidget/`, `Widget/` — the Apple Watch app and the
  widget extensions.
- `Resources/` — starter task catalogue (`StarterTasks.json`) and sticker
  artwork.
- `Config/` — entitlements, Info.plists, privacy manifests and the CloudKit
  collections schema (`CollectionsSchema.md`).
- `Tests/` — the SwiftPM unit/logic test suite (117 tests).
- `UITests/` — UI tests.
- `Package.swift` — SwiftPM package for the core logic and its tests.
- `project.yml` — the XcodeGen spec the committed `CleaningParty.xcodeproj`
  was generated from.

## Building

Requirements: Xcode 16 or later, an Apple ID signed into Xcode.

```sh
# Core logic tests (no simulator needed)
swift test

# App
open CleaningParty.xcodeproj   # scheme: CleaningParty
```

The project is configured with the author's development team and iCloud
container (`iCloud.com.aydinsareffhibbert.cleaningparty`). To run it under
your own account, change the development team, bundle identifiers, app group
and iCloud container to your own — CloudKit sharing needs a container you
own. Everything else (parties, groups, re-run, Done together) works without
any backend.

## Licence

MIT — see [LICENSE](LICENSE). The sticker artwork in `Resources/Stickers/`
is part of this project and covered by the same licence.
