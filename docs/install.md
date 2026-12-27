# Installing Overhead

Overhead is free and open source. It is not notarized by Apple (that needs a paid Apple Developer
account), so macOS asks you once to allow it. This guide walks through every step.

**You need:** a Mac with Apple silicon, macOS 26 (Tahoe) or later. Overhead is made for MacBooks
with a notch.

## Option A: one line in Terminal

Open **Terminal** (Applications > Utilities) and paste:

```sh
curl -fsSL https://overhead.artsch.dev/install.sh | bash
```

It installs the latest Overhead into Applications, then asks before each optional step: the
download tools (yt-dlp with deno, ffmpeg and ffprobe, about 133 MB, into Overhead's own folder,
no Homebrew needed), connecting Claude Code and Codex (it shows the hooks first and backs up your settings),
and a walk through the permissions, opening each System Settings pane. A copy installed this way
skips the Open Anyway step below: macOS only checks apps downloaded by a browser.

**Read it first.** Piping a script into `bash` runs it as you. The installer is short and every
step says what it does before it runs: [scripts/install.sh](https://github.com/tlqqqqqi/overhead/blob/main/scripts/install.sh).
To read it before running it:

```sh
curl -fsSL https://overhead.artsch.dev/install.sh -o install.sh
less install.sh
bash install.sh
```

Options: `--yes` (no questions, optional steps skipped), `--tools`, `--agents`, `--no-tools`,
`--no-agents`, `--uninstall` (with `--purge` to remove your data too), `--uninstall-hooks`. Pass
them after `bash -s --`, for example `curl -fsSL https://overhead.artsch.dev/install.sh | bash -s -- --uninstall`.

Then go on with [Meet the notch](#4-meet-the-notch).

## Option B: the disk image

## 1. Download

1. Open the [latest release](https://github.com/tlqqqqqi/overhead/releases/latest).
2. Under **Assets**, click `Overhead.dmg`. It goes to your Downloads folder.

## 2. Move Overhead into Applications

1. Double-click `Overhead.dmg` in Downloads. A window opens with the Overhead icon and an
   Applications folder.
2. Drag the **Overhead** icon onto the **Applications** folder.
3. Close the window, then eject the disk: in Finder's sidebar, click the eject button next to
   **Overhead**.

Run Overhead from Applications, not from the disk image or Downloads.

## 3. Open it the first time

Moving the app into Applications does not skip this step: macOS checks every app downloaded from the
internet the first time it opens, wherever it is.

1. Open **Applications** and double-click **Overhead**.
2. macOS says it cannot check Overhead for malicious software. Click **Done** (not Move to Trash).
3. Open **System Settings** > **Privacy & Security**.
4. Scroll down to **Security**. Next to the message about Overhead, click **Open Anyway**. The button
   stays there for about an hour after step 1; if it is gone, do step 1 again.
5. Enter your Mac's login password and click **OK**, then click **Open** if macOS asks once more.

Or, instead of steps 2-5, one command in Terminal after Overhead is in Applications. It removes the
"downloaded from the internet" mark that makes macOS ask:

```sh
xattr -dr com.apple.quarantine /Applications/Overhead.app
```

From now on Overhead opens like any other app. Apple's own guide:
[Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unidentified-developer-mh40616/mac).

Prefer not to allow an app macOS could not check? Build it yourself from the source instead
(see [Build from source](#build-from-source)); every line is in this repository.

## 4. Meet the notch

Overhead has no Dock icon and no window. It lives in the notch:

- **Hover the notch** to open the panel. Move the pointer away to close it.
- Switch sections in the glass pill under the panel.
- **Option-Space** opens and closes the panel from the keyboard (change it in Settings > Shortcuts).
- Open **Settings** with the gear button in the open panel, or **Cmd-,** while the panel is open.
- Turn on **Launch at login** in Settings > General so Overhead starts with your Mac.

## 5. Allow what you use

Overhead asks for a permission only when a feature needs it. Settings > Permissions shows each one
and opens the right System Settings pane. All are optional.

| Permission | Used for |
|---|---|
| Calendars, Reminders | Calendar and tasks: your agenda, the month, adding and ticking off tasks |
| Location | Weather where your Mac is (or type a city in Settings instead) |
| Bluetooth | The notice when headphones connect, with their battery |
| Automation: Spotify, QuickTime Player | Showing and controlling what they play |
| Automation: Word, Excel, PowerPoint, Pages, Numbers, Keynote | Convert to PDF on the Shelf |
| Full Disk Access | Focus notices, and downloads that need your browser's sign-in (cookies) |
| Paste from Other Apps | Noticing a copied video link without a click |
| Accessibility | Only if you turn on "Replace the macOS volume and brightness pop-ups" in Settings (off by default) |

## Updates

Overhead looks for a new release once a day. When there is one, an **Update** button appears beside
the gear in the open panel, and in **Settings > General** with what's new. One click downloads it,
checks it and reopens Overhead; your settings and permissions stay. If a download, a conversion or
an agent's question is under way, it waits for that first. If the new version does not start, the
previous one comes back by itself.

- To look now: **Settings > General > Check for Updates**. The daily check has its switch there.
- Versions up to 1.1.1 have no Update button: install the next release by hand once, as above.
  macOS then asks for the permissions one last time.
- If Overhead cannot replace itself (it runs from the disk image, or your account may not change
  Applications), the button opens the release page instead.

## 6. Downloads and conversion: install yt-dlp and ffmpeg

Downloading video, music and transcripts from a link, and converting video and audio, use two free
command-line tools, yt-dlp and ffmpeg (with its ffprobe).

The first time a download or conversion needs them, the Shelf offers to fetch them: click
**Download**. Overhead downloads fixed builds (yt-dlp's own `yt-dlp_macos`; deno, which yt-dlp
needs for YouTube, from deno's releases; ffmpeg and ffprobe for Apple silicon from
ffmpeg.martin-riedl.de), checks each one's SHA-256 and, for deno and ffmpeg, its maker's signature,
and keeps them in `~/Library/Application Support/Overhead/bin`. It updates its own yt-dlp once a day
at most. The one-line installer (Option A) can fetch the same builds. Settings > Shelf shows where
each tool comes from and its version.

Prefer Homebrew? Overhead also finds the tools where Homebrew installs them:

1. If you do not have Homebrew, install it from [brew.sh](https://brew.sh) (one command in Terminal).
2. In Terminal, run:

   ```sh
   brew install yt-dlp ffmpeg
   ```

3. Keep yt-dlp current; sites change often and old versions stop working:

   ```sh
   brew upgrade yt-dlp
   ```

Everything else in Overhead works without them.

## 7. Agents: connect your coding agents (optional)

Overhead shows agent sessions and lets you Allow or Deny a command from the notch. It works with
Claude Code, Codex, omp, OpenCode and Devin (they ask in the notch) and with Copilot and
Antigravity (progress only: they have no hook that asks).

**The easy way:** open Overhead's Settings > Agents and click **Connect** beside each agent you
use. A preview shows exactly what will be written to that agent's own settings before anything
changes; a backup of every changed file is kept under
`~/Library/Application Support/Overhead/backups/`, and **Disconnect** takes out only what Overhead
added. Agents not found on this Mac are dimmed; "Not tested" marks harnesses wired from their docs
only.

**By hand (Claude Code and Codex), if you prefer:** the steps below do the same through two small
shell scripts that ship inside the app. The one-line installer (Option A) also does them for you;
`--uninstall-hooks` takes them out again.

1. Copy the scripts to a fixed place (so app updates never break the path). In Terminal:

   ```sh
   mkdir -p "$HOME/Library/Application Support/Overhead/bin"
   cp /Applications/Overhead.app/Contents/Resources/overhead-bridge.sh \
      /Applications/Overhead.app/Contents/Resources/overhead-statusline.sh \
      "$HOME/Library/Application Support/Overhead/bin/"
   ```

2. **Claude Code:** add these hooks to `~/.claude/settings.json` (merge them into an existing
   `"hooks"` block if you have one):

   ```json
   {
     "hooks": {
       "PermissionRequest": [{ "matcher": "*", "hooks": [{ "type": "command", "timeout": 120,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" permission claude" }] }],
       "PreToolUse": [{ "matcher": "*", "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "PostToolUse": [{ "matcher": "*", "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "UserPromptSubmit": [{ "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "SubagentStart": [{ "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "SubagentStop": [{ "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "Stop": [{ "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "SessionEnd": [{ "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "PostToolUseFailure": [{ "matcher": "*", "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "StopFailure": [{ "hooks": [{ "type": "command", "async": true,
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }],
       "Interrupt": [{ "hooks": [{ "type": "command",
         "command": "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude" }] }]
     }
   }
   ```

   Leave `Interrupt` out if `claude --version` says less than 2.1.335: older versions warn about it
   each time they start. Leave `PostToolUseFailure` and `StopFailure` out too if it says less than
   2.1.78: such a version ignores your whole settings file for a hook it does not know. **Connect**
   and the installer add each only when Claude Code is new enough.

3. **Codex:** add the same entries to `~/.codex/hooks.json`, with `codex` in place of `claude` at the
   end of each command, but without the last three, which only Claude Code has.

Connected before Overhead had the last three? Click **Connect** once more in Settings > Agents. It adds
only what is missing.

The bridge never allows anything on its own: if Overhead is not running, or you do not answer, the
agent shows its usual prompt in the terminal.

### Keep the Mac awake while they work

The bolt beside the gear on Home. Click it and choose:

- **Auto** - the Mac stays awake, also with the lid closed, until the agents are done.
  A command an agent leaves running, such as a build, counts for up to an hour after its turn. Only
  Claude Code and omp report these themselves; for the others Overhead looks at the running processes, so a
  command started in an editor's own terminal, or let go outside the project's folder, is missed.
- **Manual** - 1 hour, 3 hours, or until you turn it off.
- **Turn Screen Off Now** - the screen only. While the Mac is held awake everything keeps running;
  otherwise it may sleep as usual. The bolt's tooltip says which it is.

The screen turns itself off when you close the lid, and after 5 minutes without input with the lid
open (not during a video or a call, nor with an external display). Normal sleep returns at 5% battery
off the charger, when the Mac gets too hot, and after 12 hours in a row; the bolt is orange when the
Mac is not held as you asked. An agent waiting for your approval or your answer does not keep the Mac
awake, in the notch or in the terminal; what runs beside the question still does. Some questions
Overhead cannot tell from work, and they count until the limits below: a command of another agent than Claude
Code, or a tool from an MCP server, that only the terminal still asks about; and in Claude Code a form from an
MCP server or a sandboxed command's question about the network. A command that Claude Code
itself lets go with `nohup` or `&`, and does not list as a background task, is not noticed. A helper that
another agent starts while a command runs may count for up to an hour. After you turn a plan down with a comment, the
Mac may sleep if Claude then thinks for more than 90 seconds before its next tool.

An agent that says nothing for an hour, or for two in the middle of a tool, no longer counts. Press Esc in
Claude Code and it stops counting at once; this needs Claude Code 2.1.335 or later. Before that, and with the
other agents, those limits apply. A scheduled wake-up of Claude Code counts from half an hour before it is
due until it must have come, up to 30 minutes late.

Behind a closed lid, a program that tells macOS someone is using the Mac (`caffeinate -u`, for example)
ends the hold: macOS checks again 10 seconds later and the Mac goes to sleep. No app can
prevent that. Overhead covers the lid again once you open it; after three such sleeps in a row of work it
leaves the lid alone and the bolt stays orange: choose Off and then Auto again.

Quitting Overhead ends it, and so does a crash. If the Mac still does not sleep when you close the
lid, open Overhead once or restart the Mac: nothing in the macOS settings is changed.

## Updating

Installed with the one line: run it again. It quits Overhead, replaces it and asks the optional
questions again (answer no to keep what you have; hooks are never added twice).

Download the new `Overhead.dmg` and drag Overhead onto Applications again; choose **Replace**. Your
settings and shelf stay. macOS may ask you to allow the new version once, as in step 3.

## Uninstalling

With the installer: `curl -fsSL https://overhead.artsch.dev/install.sh | bash -s -- --uninstall`
removes the app, `~/Library/Application Support/Overhead/bin` and the agent hooks, and keeps your
settings and shelf (`--uninstall --purge` removes those too). By hand:

1. Quit Overhead: open the panel, click the gear, then **Quit Overhead**.
2. Drag **Overhead** from Applications to the Trash.
3. Optional, to remove its data too: in Finder press **Cmd-Shift-G**, go to
   `~/Library/Application Support/Overhead`, and move that folder to the Trash.
4. If you connected agents, remove the Overhead entries from `~/.claude/settings.json` and
   `~/.codex/hooks.json`.

## Build from source

Requires Xcode 27 on macOS 26.

```sh
git clone https://github.com/tlqqqqqi/overhead.git
cd overhead
xcodebuild -scheme Overhead -destination 'platform=macOS' -configuration Release -derivedDataPath build build
cp -R build/Build/Products/Release/Overhead.app /Applications/
```

A build you make yourself is not quarantined, so step 3 does not apply.

## Something is wrong

- **No Open Anyway button:** try to open Overhead again, then look within the hour. On a Mac managed
  by an organisation the button may be hidden by its settings.
- **Downloads fail with "yt-dlp not found":** click **Download** on the Shelf's card, or run
  `brew install yt-dlp ffmpeg` (step 6).
- **A video site refuses:** Overhead updates its own yt-dlp daily; for Homebrew's, run
  `brew upgrade yt-dlp`.
- **Agents show nothing:** check that the scripts exist in
  `~/Library/Application Support/Overhead/bin` and that the hooks point there (step 7).
