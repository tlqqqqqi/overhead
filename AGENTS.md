# Overhead - contributor and agent guide

Canonical, vendor-neutral instructions for anyone changing this repository, human or coding
agent. `CLAUDE.md` points here; do not copy rules into it.

Overhead is a macOS notch app: a compact idle state around the camera, a panel that opens on
hover with spring animations and Liquid Glass, and live "shoulders" beside the camera. Modules:
music, agent approvals, system stats, VPN status, calendar and tasks, file shelf with downloads
and conversion, timer, weather, Bluetooth, Focus and volume/brightness levels. Native Xcode
project, Swift + SwiftUI inside an AppKit panel, macOS 26+, Apple silicon.

## Rules

1. **Test first.** Every behaviour change starts with a failing Swift Testing test, then the
   smallest code that makes it pass. Tests prove behaviour, not the presence of strings.
2. **No secrets or personal data in the repo:** no VPN server addresses, subscription links,
   keys, credentials, real calendar or task data, real device addresses or personal links in
   fixtures. Secrets live in the Keychain. Fixtures use made-up names (`example.com`,
   `AA:BB:CC:...`, placeholder ids).
3. **Public APIs first.** Check current Apple documentation for SwiftUI, AppKit, IOKit,
   SystemConfiguration and the like before using them. A private API only after a written spike
   shows it works and how it fails.
4. **English** in code, comments, UI strings, docs and commits. No emoji.
5. **System hooks are off by default.** Anything that taps events, needs Accessibility or cuts
   connections ships disabled and is reviewed before it is turned on.

## Project layout

| Path | What |
|---|---|
| `Overhead/App/` | App entry point and launch wiring |
| `Overhead/Shell/` | The notch panel: geometry, hover, the state machine, shoulders, peeks, the pill |
| `Overhead/Modules/Core/` | The module contract (`NotchModule.swift`), registry, host and palette |
| `Overhead/Modules/<Name>/` | One feature module each (Music, Agents, System, VPN, Calendar, Shelf, ...) |
| `Overhead/Settings/` | The Settings window |
| `OverheadTests/` | Swift Testing suites, one folder per module |
| `Config/` | `Info.plist` and entitlements |
| `DESIGN.md` | The design system: tokens, type, motion, states. New screens follow it |
| `docs/product.md` | What the app does, module by module |
| `docs/modules.md` | How a module plugs into the shell; read it before writing a module |
| `docs/install.md` | The user install guide |

A module owns `Overhead/Modules/<Name>/` and `OverheadTests/<Name>/` only; shell, Core, project
and build-setting changes are separate, reviewed changes (see `docs/modules.md`).

## Commands

`Overhead.xcodeproj` uses the Xcode 27 JSON format (`project.xcproj`) with buildable folders:
new files in `Overhead/` and `OverheadTests/` join their target with no project edit. After
editing `project.xcproj` by hand, run `xcrun xcprojformatter --update Overhead.xcodeproj`.

| What | Command |
|---|---|
| Build | `xcodebuild -scheme Overhead -destination 'platform=macOS' build` |
| Test | `xcodebuild -scheme Overhead -destination 'platform=macOS' test` |
| One suite | add `-only-testing:OverheadTests/<SuiteName>` |

Debug builds are ad-hoc signed and need no Apple developer account.

Opt-in tests read environment variables and are skipped without them:
`OVERHEAD_RENDER_DIR` (writes rendered views as PNGs to that folder), `OVERHEAD_LIVE_FFMPEG`,
`OVERHEAD_LIVE_PINTEREST`, `OVERHEAD_LIVE_SPOTIFY_TRACK`, `OVERHEAD_LIVE_TRANSCRIPT_URL`
(network or tool checks), `OVERHEAD_VPN_SMOKE`, `OVERHEAD_CUT_SMOKE`, `OVERHEAD_OFFICE_SMOKE`
(touch real system services or apps) and `OVERHEAD_MEASURE_BUDGET` (CPU budget measurements).

## Changes

- One change per branch; commit messages in the imperative, English, short subject line.
- Run the full test suite before opening a pull request, and say in it what you checked by hand
  (hover, clicks, full screen and the look need a real notched Mac).
- Third-party code is added only under a GPL-3.0-compatible license and listed in
  `THIRD_PARTY_NOTICES.md`.
