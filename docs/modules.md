# Module contract

How a module plugs into the shell. Agents building a module are briefed from this file. The
interface itself is `Overhead/Modules/Core/NotchModule.swift`; read its comments for the details.

## What a module owns

- `Overhead/Modules/<Name>/` and `OverheadTests/<Name>/`, and nothing else. Both are buildable
  folders: new files join their target with no project edit.
- It starts as a stub (`<Name>Module.swift`). The module replaces the folder's contents and keeps
  the class name `<Name>Module`, its `id`, and an `init()` with no arguments, so
  `ModuleRegistry` never changes.
- Never edit: `Overhead/Shell/`, `Overhead/Modules/Core/`, `Overhead/App/`, another module's
  folder, `Overhead.xcodeproj`, `DESIGN.md`, `AGENTS.md`.

## What a module offers (all optional)

| Member | What it is |
|---|---|
| `section` | Its tab in the open panel: id, title, SF Symbol, body size, content. `nil` leaves the pill |
| `widgets` | Its glances on Home, usually one: an id, a title for the Home editor, a natural width and content. A widget's own controls act in place; a click on its background opens the module's section. Which widgets show, and in what order, is the Home list (Settings), not the module's choice |
| `liveItems` | What sits in the closed notch now: one `LiveItem` per `FeatureKind`, with shoulder content (lead: a symbol, the artwork tile or a progress ring; trail: a value, sound bars or a symbol), an optional peek for urgent kinds and an optional hover action. A lone feature splits lead and trail across both shoulders; with `oneSided` it shows its compact form on the right shoulder only |
| `notices` | Every live state, peek and level strip it can raise, each a `Notice` (id, title, `defaultOn`, kind live, peek or level) with its own switch in Settings, Notch & Notices. Ids are stable and module-qualified (`timer.finished`), separate from peek coalescing keys. `LiveItem`, `PeekItem` and `LevelItem` name theirs in `notice`; nil (or a module that declares none) means the catch-all `<module>.other`, on by default. The host gates every delivery path, so a module never filters its own arrays. A new notice also gets a sample in `Overhead/Settings/NoticeDemo.swift` (maintainer), else it shows a generic demo |
| `usageChanged(_:)` | Called after attach and on each change with whether the module is in use. Not in use = tab hidden, no widget on Home, every notice off. Stop and start optional work (polling, sampling, watching) idempotently and cancel stale completions; owed work goes on (a running countdown, a waiting approval, a download in flight). On resume take a silent baseline, so resuming never peeks |
| `settingsContent` | The module's own page in Settings of small values, one control per value, read and written through `context.settings` |

Through the `ModuleContext` handed to `attach`:

- `changed()` after the section, widget or live items change (their presence, size or values the
  shell reads). SwiftUI content observing the module's own `@Observable` state needs no call.
- `peek(_:)` for a peek-only event (track changed, timer finished).
- `showSection(_:)` to switch the open panel to a section.
- `holdPanelOpen(_:showing:)` to open the panel and keep it open during something the user is
  doing right now (a file drag); always release it.
- `beginKeyboardSession(onEnd:)` to take the keyboard for one edit (see Keyboard sessions).
- `withdrawPeek(_:)` to drop a peek of this key that still waits in the queue.
- `startTimer(minutes:label:originID:)` to run Overhead's Timer for one of the module's items
  (see Timer capability).
- `now()` is the shell clock; use it for anything a test must control.
- `settings` is the SettingsStore (one versioned document, `app.settings.v1`), built before any
  module attaches; a module's notices and small values are read and written here.

## Rules

- **Visibility:** `visibilityChanged` says `hidden`, `glance` (widget on Home) or `full` (own
  section shown). Poll, animate and subscribe only as far as that needs; live items may still
  need a slow source while hidden.
- **Sizes:** a section's body is clamped to 360 x 140 ... 1040 x 380 pt, camera strip (the top
  32 pt) included; the shell adds the side padding and resizes with a spring. Home is 170 pt
  tall; a widget gets about 118 pt of height and the width it asks for.
- **Look:** `DESIGN.md` only: black body, its type scale, colours and states (every section
  designs loading, empty and error). No glass inside the body.
- **Focus:** the panel never becomes key except during a keyboard session (below). Controls
  are pointer-only; a text field shows only inside a keyboard session, with the
  maintainer's say.
- **Main actor:** modules and their views are `@MainActor`; work off the main actor comes back
  to it before touching module state.
- **Storage:** user-facing values in `context.settings`; session data and hand-set switches in
  `UserDefaults` under `module.<id>.`; secrets in the Keychain; no
  personal data, server addresses or real calendar or task data in the repo or in tests.
- **Tests:** Swift Testing in `OverheadTests/<Name>/`; rules as plain types with a manually
  advanced clock, as the shell does; system sources behind a protocol with a fake.
- **APIs:** public macOS 26 APIs, checked against current Apple documentation before use; a private API only
  after a written spike and the maintainer's say.

## Keyboard sessions

`context.beginKeyboardSession(onEnd:)` lets the panel take the keyboard for one edit (quick
add), only after an explicit click in the module's own section while the panel is open; it
returns nil otherwise. While the returned `KeyboardSession` is active the panel may become key,
is key, and stays open wherever the pointer goes - a hold of its own, separate from
`holdPanelOpen`, so releasing either leaves the other. Focus the field on the next run-loop turn
after beginning. Call `end()` on Add, Cancel and Esc. `onEnd` runs exactly once with the reason:
`.ended` (the module ended it), `.sectionChanged` (another tab, or the section left the pill),
`.resignedKey` (a click outside the panel or another app took the keyboard), `.panelHidden`
(the notch screen went away) or `.replaced` (a newer session took over). Keep the draft on
anything but `.ended`. On end the panel resigns key and the keyboard returns to the app that had
it; the previous app is not reactivated. One session at a
time: a second request replaces the first, and the panel stays key for the new one - unless the
replaced session's `onEnd` switched tab or hid the panel, which ends the new one too. A request
is refused while another module's tab is shown and while the panel is being hidden (an `onEnd`
cannot start a new session then).

## Timer capability

`context.startTimer(minutes:label:originID:)` asks the Timer to count down `minutes` (clamped
to 1...120) for one of the module's items - Calendar runs a task this way. ModuleHost routes the
request to the module that is `TimerProviding` (the Timer); no module holds a reference to
another. The answer is `.started`, or `.busy` while a countdown or the stopwatch runs or is
paused, or the alarm rings - the Timer never replaces what the user is timing - and also when
there is no Timer. On `.started` the Timer shows `label` on its shoulder (for the first seconds
of every 15 while it runs) and in the finish peek ("Send notes finished").

The Timer saves the origin - the asking module's id, its section and `originID` - with the
countdown, so it survives a relaunch; a reset, a new length on the dial or the stopwatch clears
it. When the countdown finishes (or is found finished at launch), the finish peek opens the
origin's section on hover, and the Timer calls `context.timerFinished(origin)`; ModuleHost then
calls `timerFinished(originID:)` on the origin module if it adopts `TimerFinishReceiving`
(Calendar opens its tab on the task, or on today when the task is gone). Only the Timer calls
`timerFinished`.

## Live kinds

`FeatureKind` (Shell/LiveLayout.swift) ranks what may sit in the closed notch; tiers 1-2 peek on
appearing. Tier 1: `agentApproval`. Tier 2: `meetingSoon`, `systemAlert`. Tier 3:
`timer`, `nowPlaying`. Tier 4: `agentWorking`, `agentFinished`, `download`, `conversion`.
`conversion` is the Shelf's running conversions together: one progress ring (a fraction
only when every job measures one), the count past one; its finish and failure peeks come from
the module, not from the kind's tier.

While a video plays full screen on the notch screen (`FullScreenVideoWatcher`), the shell hides
every live kind and drops peeks whose notice `VideoNotices` does not allow; the level strip and
hovering the panel open still work. A new urgent notice id must be added to `VideoNotices`.

## What needs the maintainer

A new `FeatureKind` or a change to its tier; a Swift package or any project-file change; an
entitlement or `Info.plist` key; anything in the shell or Core; a new idea outside the module's
approved design (it is raised as an issue first).
