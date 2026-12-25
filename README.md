<div align="center">

# Overhead

### Your MacBook's notch, put to work

**Music, agent approvals, system stats, your calendar and a file shelf, living around the camera**

![macOS](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-555555)
![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-AppKit%20panel-0D96F6?logo=swift&logoColor=white)
![License](https://img.shields.io/badge/license-GPL--3.0-blue)
![Price](https://img.shields.io/badge/price-free-2ea44f)

[![Download for macOS](https://img.shields.io/badge/Download-for%20macOS-000000?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/tlqqqqqi/overhead/releases/latest)
[![Website](https://img.shields.io/badge/Website-overhead.artsch.dev-8A5CF6?style=for-the-badge)](https://overhead.artsch.dev)

[What it does](#what-it-does) · [Install](#install) · [Build from source](#build-from-source) ·
[Permissions](#permissions) · [Privacy](#privacy) · [License](#license)

</div>

<p align="center">
  <a href="https://overhead.artsch.dev/tour.mp4"><img src="media/tour-poster.png" alt="Watch the 30-second tour of Overhead" width="860"></a>
</p>

Overhead turns the notch into a small, quiet control surface. At rest it hugs the camera; live
things (a song, a timer, an agent waiting for you) sit in the "shoulders" beside it; hover and a
black panel grows out of the notch with a spring, with a Liquid Glass pill to switch sections.
It is a native app, Swift and SwiftUI inside an AppKit panel, with no Dock icon and no window.

## What it does

- **Music** - artwork, title, controls, progress and a live visualizer for Apple Music, Spotify,
  YouTube in the browser and more; artwork and sound bars in the shoulders while it plays.
- **Agents** - Claude Code and Codex sessions at a glance, with Allow and Deny for their
  permission requests right in the notch, and their usage limits.
- **System** - CPU per core, GPU, memory, network, disk, battery, temperatures and fans, top
  processes, with history graphs and alerts.
- **Connection** - the status of any macOS VPN client, uptime, speed and traffic, a notice when
  it drops, and every app's connections with Drop to cut one app's sockets.
- **Calendar** - Apple Calendar events and Reminders tasks on one page, quick add and edit in
  the notch, and meeting reminders with Join.
- **Shelf** - drop files on the notch, drag them out, AirDrop; convert, compress and zip;
  download video, music and transcripts from a link; Pinterest pins; paste text or pictures in;
  shake while dragging to open a floating pocket.
- **Timer** - a countdown with a ring in the shoulder.
- **Weather** - now, the next 48 hours or 10 days, for where your Mac is or a city you choose.
- **Bluetooth** - a notice when headphones connect, with their battery.
- **Focus** - a notice when a Focus mode turns on or off.
- **Volume and brightness** - an optional strip in the notch instead of the system overlay
  (off by default).

Every section, widget and notice can be hidden, reordered or turned off in Settings, and a
global shortcut (Option-Space by default) opens the panel from the keyboard.

## Install

In Terminal, one line (it asks before each optional step and skips macOS's "Open Anyway" check):

```sh
curl -fsSL https://overhead.artsch.dev/install.sh | bash
```

Or with the disk image:

1. Download `Overhead.dmg` from the [latest release](https://github.com/tlqqqqqi/overhead/releases/latest).
2. Drag Overhead into Applications.
3. Overhead is not notarized, so the first time macOS asks you to allow it in
   System Settings > Privacy & Security > Open Anyway. Or run once in Terminal:
   `xattr -dr com.apple.quarantine /Applications/Overhead.app`

The full walkthrough, including yt-dlp and ffmpeg for downloads and conversion and connecting
Claude Code and Codex, is in [docs/install.md](docs/install.md).

Requires a Mac with Apple silicon and macOS 26 (Tahoe) or later; made for MacBooks with a notch.

## Build from source

Requires Xcode 27 on macOS 26.

```sh
git clone https://github.com/tlqqqqqi/overhead.git
cd overhead
xcodebuild -scheme Overhead -destination 'platform=macOS' -configuration Release -derivedDataPath build build
cp -R build/Build/Products/Release/Overhead.app /Applications/
```

Run the tests with `xcodebuild -scheme Overhead -destination 'platform=macOS' test`.
Contributor notes are in [AGENTS.md](AGENTS.md); the design system is in [DESIGN.md](DESIGN.md).

## Permissions

Overhead asks only when a feature needs a permission, and every one is optional.
Settings > Permissions shows each status and opens the right System Settings pane.

| Permission | Used for |
|---|---|
| Calendars, Reminders | Calendar: your agenda and tasks |
| Location | Weather where your Mac is (or type a city instead) |
| Bluetooth | The headphones notice with their battery |
| Automation: Spotify, QuickTime Player | Showing and controlling what they play |
| Automation: Office and iWork apps | Converting documents to PDF on the Shelf |
| Full Disk Access | Focus notices, and downloads that need your browser's sign-in |
| Paste from Other Apps | Noticing a copied video link without a click |
| Accessibility | Only for the optional volume and brightness keys |

## Privacy

- **No account and no telemetry.** Overhead has no sign-in, no analytics and no crash reporter;
  settings and history stay on your Mac.
- **Network only for the feature you use:** your Mac's location (or the city you typed) goes
  to Open-Meteo for the weather; the playing track's artist and title go to Apple's iTunes Search
  for missing artwork; a link you paste or drop is read from its site (Spotify, Pinterest, or
  through yt-dlp for video sites). Once a day Overhead reads the newest version number from
  GitHub; a switch in Settings > General turns that off.
- **Agents stay local.** Approvals travel over a Unix socket on your Mac between the agent's
  hook and Overhead; nothing leaves the machine.

## License

Overhead is free software under the [GNU General Public License v3.0](LICENSE). Third-party
parts and trademarks are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
