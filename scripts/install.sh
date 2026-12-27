#!/bin/bash
# Overhead installer.
#
#   curl -fsSL https://overhead.artsch.dev/install.sh | bash
#   curl -fsSL https://overhead.artsch.dev/install.sh | bash -s -- --uninstall
#
# Read it first: https://github.com/tlqqqqqi/overhead/blob/main/scripts/install.sh
# Every step says what it does before it runs; nothing optional happens without a yes.
#
# Options: see usage() below, or run it with --help.

set -euo pipefail

REPO="tlqqqqqi/overhead"
# The latest release's files by their fixed names. No GitHub API: its rate limit for anonymous
# calls (60 an hour per IP) refuses people behind a shared IP or VPN.
RELEASE_BASE="${OVERHEAD_RELEASE_BASE:-https://github.com/$REPO/releases/latest/download}"
BREW_DIRS="${OVERHEAD_BREW_DIRS:-/opt/homebrew/bin /usr/local/bin}"

ROOT="${OVERHEAD_INSTALL_ROOT:-}"
APP="$ROOT/Applications/Overhead.app"
SUPPORT="$HOME/Library/Application Support/Overhead"
BIN="$SUPPORT/bin"
BUNDLE_ID="dev.overhead.Overhead"
# The tools Overhead downloads (URL, SHA-256, signer), shared with the app's own Download button.
MANIFEST="${OVERHEAD_TOOLS_MANIFEST:-$APP/Contents/Resources/overhead-tools.json}"

ASSUME_YES=0 TOOLS=ask AGENTS=ask ACTION=install PURGE=0
usage() {
    cat <<'EOF'
Overhead installer.

  curl -fsSL https://overhead.artsch.dev/install.sh | bash
  curl -fsSL https://overhead.artsch.dev/install.sh | bash -s -- --uninstall

Options:
  --yes              no questions; optional steps are skipped unless asked for below
  --tools            install yt-dlp, deno, ffmpeg and ffprobe into Overhead's own folder
  --no-tools         skip that question
  --agents           connect Claude Code and Codex
  --no-agents        skip that question
  --uninstall        remove the app, Overhead's bin folder and its agent hooks
  --purge            with --uninstall: also remove settings, shelf and history
  --uninstall-hooks  remove only the agent hooks

For trying it out: OVERHEAD_INSTALL_ROOT=<folder> installs into <folder>/Applications instead
of /Applications and then never quits, opens or launches anything; OVERHEAD_DMG=<path> installs
a local Overhead.dmg instead of downloading the latest release.
EOF
}

for arg in "$@"; do
    case "$arg" in
        --yes) ASSUME_YES=1 ;;
        --tools) TOOLS=yes ;;
        --no-tools) TOOLS=no ;;
        --agents) AGENTS=yes ;;
        --no-agents) AGENTS=no ;;
        --uninstall) ACTION=uninstall ;;
        --uninstall-hooks) ACTION=uninstall-hooks ;;
        --purge) PURGE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
    esac
done

# ---- Output and questions ------------------------------------------------------------------

if [ -t 1 ]; then BOLD=$'\033[1m' DIM=$'\033[2m' RED=$'\033[31m' GREEN=$'\033[32m' RESET=$'\033[0m'
else BOLD="" DIM="" RED="" GREEN="" RESET=""; fi

step() { printf '\n%s==> %s%s\n' "$BOLD" "$1" "$RESET"; [ -z "${2:-}" ] || printf '    %s%s%s\n' "$DIM" "$2" "$RESET"; }
say() { printf '    %s\n' "$1"; }
ok() { printf '    %s%s%s\n' "$GREEN" "$1" "$RESET"; }
die() { printf '\n%sError: %s%s\n' "$RED" "$1" "$RESET" >&2; exit 1; }

# Piped into bash, the script's stdin is the script itself: questions read the terminal.
TTY=/dev/tty
{ : <"$TTY"; } 2>/dev/null || TTY=""

# ask "question": yes or no, default no. Without a terminal, or with --yes, the answer is no.
ask() {
    local answer=""
    [ "$ASSUME_YES" = 0 ] && [ -n "$TTY" ] || return 1
    printf '    %s [y/N] ' "$1"
    read -r answer <"$TTY" || true
    case "$answer" in [yY]*) return 0 ;; *) return 1 ;; esac
}

wait_enter() {
    local answer=""
    [ "$ASSUME_YES" = 0 ] && [ -n "$TTY" ] || return 1
    printf '    %s ' "$1"
    read -r answer <"$TTY" || true
    case "$answer" in [sS]*) return 1 ;; *) return 0 ;; esac
}

# A trial run (OVERHEAD_INSTALL_ROOT) never touches the real app or System Settings.
trial() { [ -n "$ROOT" ]; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/overhead-install.XXXXXX")
MOUNT=""
cleanup() {
    [ -z "$MOUNT" ] || hdiutil detach -quiet "$MOUNT" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

# ---- JSON, through JavaScript for Automation (always on macOS; python may not be) ----------

# The hook entries of docs/install.md step 7. "$HOME" stays literal: the agent's shell expands it.
read -r -d '' JS <<'EOF' || true
function read(p) {
    var s = $.NSString.stringWithContentsOfFileEncodingError(p, $.NSUTF8StringEncoding, null);
    return s.isNil() ? null : ObjC.unwrap(s);
}
var BRIDGE = '/Overhead/bin/overhead-bridge.sh';
function entries(agent) {
    var cmd = function (mode) {
        return '/bin/sh "$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh" ' + mode + ' ' + agent;
    };
    var event = function (matcher) {
        var group = { hooks: [{ type: 'command', async: true, command: cmd('event') }] };
        if (matcher) group = { matcher: '*', hooks: group.hooks };
        return [group];
    };
    var all = {
        PermissionRequest: [{ matcher: '*', hooks: [{ type: 'command', timeout: 120, command: cmd('permission') }] }],
        PreToolUse: event(true), PostToolUse: event(true), UserPromptSubmit: event(false),
        SubagentStart: event(false), SubagentStop: event(false), Stop: event(false), SessionEnd: event(false)
    };
    if (agent === 'claude') {
        // Claude Code before 2.1.101 ignores the whole settings file for one hook it does not know.
        if (isClaudeAtLeast(78)) {
            all.PostToolUseFailure = event(true);
            all.StopFailure = event(false);
        }
        // Never async there, and Claude Code before 2.1.335 warns about it at every start.
        if (isClaudeAtLeast(335)) all.Interrupt = [{ hooks: [{ type: 'command', command: cmd('event') }] }];
    }
    return all;
}
// 2.1.<patch> or later; false when the version is unknown.
function isClaudeAtLeast(patch) {
    var home = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey('HOME'));
    var seen = '';
    try { seen = String(JSON.parse(read(home + '/.claude.json')).lastReleaseNotesSeen); } catch (e) {}
    var v = seen.split('.').map(function (n) { return parseInt(n, 10) || 0; });
    if (v.length !== 3) return false;
    return v[0] !== 2 ? v[0] > 2 : v[1] !== 1 ? v[1] > 1 : v[2] >= patch;
}
function run(argv) {
    var op = argv[0];
    if (op === 'tools') {
        // One line per tool: name|url|sha256|file inside the zip (empty: not a zip)|signing team
        return JSON.parse(read(argv[1])).tools.map(function (t) {
            return [t.name, t.url, t.sha256, t.zipMember || '', t.teamID || ''].join('|');
        }).join('\n');
    }
    if (op === 'preview') {
        var all = entries(argv[1]);
        return Object.keys(all).map(function (name) {
            var h = all[name][0].hooks[0];
            return (name + '                  ').slice(0, 18) + h.command + (h.async ? '  (async)' : h.timeout ? '  (waits up to 120 s)' : '');
        }).join('\n');
    }
    // merge <file> <agent> | unmerge <file>: prints how many entries changed.
    var path = ObjC.unwrap($(argv[1]).stringByResolvingSymlinksInPath);
    var text = read(path);
    var config = text && text.trim() ? JSON.parse(text) : {};
    var hooks = config.hooks || {};
    var changed = 0;
    if (op === 'merge') {
        var want = entries(argv[2]);
        Object.keys(want).forEach(function (name) {
            var list = hooks[name] || [];
            var present = list.some(function (g) {
                return (g.hooks || []).some(function (h) { return h.command === want[name][0].hooks[0].command; });
            });
            if (!present) { list.push(want[name][0]); changed++; }
            hooks[name] = list;
        });
        config.hooks = hooks;
    } else if (op === 'unmerge') {
        Object.keys(hooks).forEach(function (name) {
            hooks[name] = hooks[name].filter(function (g) {
                var before = (g.hooks || []).length;
                g.hooks = (g.hooks || []).filter(function (h) { return (h.command || '').indexOf(BRIDGE) < 0; });
                changed += before - g.hooks.length;
                return g.hooks.length > 0 || before === 0;
            });
            if (hooks[name].length === 0) delete hooks[name];
        });
        if (Object.keys(hooks).length === 0) delete config.hooks;
    }
    if (changed > 0) {
        var ok = $(JSON.stringify(config, null, 2) + '\n')
            .writeToFileAtomicallyEncodingError(path, true, $.NSUTF8StringEncoding, null);
        if (!ok) throw new Error('could not write ' + path);
    }
    return String(changed);
}
EOF

jxa() { /usr/bin/osascript -l JavaScript - "$@" <<<"$JS"; }

# ---- Pieces --------------------------------------------------------------------------------

check_mac() {
    step "Checking this Mac" "Overhead needs Apple silicon and macOS 26 or later."
    local version
    version=$(sw_vers -productVersion)
    [ "${version%%.*}" -ge 26 ] || die "macOS $version is too old; Overhead needs macOS 26 (Tahoe) or later."
    [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] || die "Overhead needs a Mac with Apple silicon."
    ok "macOS $version on Apple silicon."
}

# sha256_check <file> <expected>
sha256_check() {
    local actual
    actual=$(shasum -a 256 "$1" | awk '{print $1}')
    [ "$actual" = "$2" ] || die "Checksum mismatch for $(basename "$1"): expected $2, got $actual. Nothing was installed from it."
    ok "SHA-256 matches."
}

# checksum_from <sums file> <name>: the hash listed for <name>, or the file's only hash.
checksum_from() {
    awk -v n="$2" '$2 == n || $2 == "*" n { print $1; found = 1 } END { if (!found && NR == 1) print $1 }' "$1"
}

fetch() { curl -fsSL --retry 2 -o "$2" "$1"; }

overhead_running_pids() { pgrep -f "$APP/Contents/MacOS/Overhead" || true; }

quit_overhead() {
    [ -n "$(overhead_running_pids)" ] || return 0
    say "Overhead is running; asking it to quit."
    # A trial run never sends a quit by bundle id: that would reach the real, running copy.
    trial || /usr/bin/osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        [ -n "$(overhead_running_pids)" ] || return 0
        [ "$i" = 3 ] && overhead_running_pids | xargs kill -TERM 2>/dev/null || true
        sleep 1
    done
    die "Overhead did not quit. Quit it (gear > Quit Overhead) and run the installer again."
}

install_app() {
    local dmg="$WORK/Overhead.dmg"
    if [ -n "${OVERHEAD_DMG:-}" ]; then
        step "Using the local disk image" "$OVERHEAD_DMG (OVERHEAD_DMG is set, so nothing is downloaded)."
        cp "$OVERHEAD_DMG" "$dmg"
    else
        step "Downloading Overhead" "The latest release from https://github.com/$REPO/releases/latest."
        fetch "$RELEASE_BASE/Overhead.dmg" "$dmg" || die "Could not download $RELEASE_BASE/Overhead.dmg."
        if fetch "$RELEASE_BASE/SHA256SUMS" "$WORK/dmg.sums"; then
            sha256_check "$dmg" "$(checksum_from "$WORK/dmg.sums" Overhead.dmg)"
        else
            say "This release publishes no checksum file; the download was checked by HTTPS only."
        fi
    fi

    step "Installing Overhead into ${ROOT:+$ROOT}/Applications" \
        "Mounts the disk image, copies Overhead.app, unmounts. Your settings and shelf stay."
    # curl does not mark its downloads as quarantined, so macOS shows no "Open Anyway" step for
    # a copy installed this way (the DMG you download in a browser does get that step).
    MOUNT="$WORK/mount"
    mkdir -p "$MOUNT"
    hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MOUNT" "$dmg" </dev/null ||
        die "Could not open the disk image."
    [ -d "$MOUNT/Overhead.app" ] || die "The disk image has no Overhead.app."
    quit_overhead
    mkdir -p "$ROOT/Applications"
    # Copy beside the old app first, so a failed copy leaves the old one in place.
    rm -rf "$APP.new"
    ditto "$MOUNT/Overhead.app" "$APP.new" || { rm -rf "$APP.new"; die "Could not copy Overhead.app."; }
    rm -rf "$APP"
    mv "$APP.new" "$APP"
    hdiutil detach -quiet "$MOUNT" && MOUNT=""
    ok "Installed $APP."
}

place() { mkdir -p "$BIN"; chmod 755 "$1"; mv -f "$1" "$BIN/$2"; ok "$2 -> $BIN/$2"; }

install_tools() {
    local brew_has=0 dir
    for dir in $BREW_DIRS; do
        [ -x "$dir/yt-dlp" ] && [ -x "$dir/ffmpeg" ] && [ -x "$dir/ffprobe" ] && brew_has=1
    done
    if [ "$TOOLS" = ask ]; then
        step "Downloads and conversion (optional)" \
            "yt-dlp downloads video, music and transcripts from a link (deno runs YouTube's player code for it); ffmpeg and ffprobe convert."
        if [ "$brew_has" = 1 ]; then say "Homebrew's yt-dlp and ffmpeg are installed; Overhead uses those."; return 0; fi
        say "Without them everything else works, and Overhead offers to fetch them itself when first needed."
        ask "Install yt-dlp, deno, ffmpeg and ffprobe (about 133 MB) into $BIN?" || return 0
    fi
    [ -f "$MANIFEST" ] || die "No tool list at $MANIFEST."

    # The same pinned builds as the app's Download button: yt-dlp's official yt-dlp_macos, deno's
    # official arm64 build (signed by Deno Land), and Martin Riedl's arm64 ffmpeg and ffprobe
    # (signed with his Developer ID).
    local name url sha member team file
    while IFS='|' read -r name url sha member team; do
        step "Installing $name" "$url"
        file="$WORK/$name.download"
        fetch "$url" "$file" || die "Could not download $name."
        sha256_check "$file" "$sha"
        if [ -n "$member" ]; then
            mkdir -p "$WORK/$name.d"
            ditto -x -k "$file" "$WORK/$name.d"
            file="$WORK/$name.d/$member"
            [ -f "$file" ] || die "The $name download holds no $member."
        fi
        if [ -n "$team" ]; then
            codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" \
                "$file" 2>/dev/null || die "$name is not signed by the expected developer ($team)."
            ok "Signed by Developer ID $team."
        fi
        place "$file" "$name"
    done < <(jxa tools "$MANIFEST")

    step "Updating yt-dlp" "Sites change often; yt-dlp checks for its newest release (Overhead repeats this daily)."
    "$BIN/yt-dlp" -U </dev/null 2>&1 | sed 's/^/    /' || say "yt-dlp could not update now; Overhead tries again later."
}

agent_files() {
    local files=()
    [ -d "$HOME/.claude" ] && files+=("claude:$HOME/.claude/settings.json")
    [ -d "$HOME/.codex" ] && files+=("codex:$HOME/.codex/hooks.json")
    [ ${#files[@]} -eq 0 ] || printf '%s\n' "${files[@]}"
}

# backup_then <file> <jxa args...>: backs up <file>, applies the change, keeps the backup only
# when something changed.
backup_then() {
    local file=$1 backup changed
    shift
    backup="$file.overhead-backup-$(date +%Y%m%d%H%M%S)"
    [ -e "$file" ] && cp -p "$file" "$backup"
    changed=$(jxa "$@") || { rm -f "$backup"; die "Could not read $file as JSON; it was left as it was."; }
    if [ "$changed" = 0 ]; then rm -f "$backup"; say "$file: already up to date."; return 0; fi
    [ -e "$backup" ] && chmod "$(stat -f %Lp "$backup")" "$file" && say "Backup: $backup"
    ok "$file: $changed entries changed."
}

connect_agents() {
    local pairs
    pairs=$(agent_files)
    if [ "$AGENTS" = ask ]; then
        step "Agents (optional)" \
            "Overhead shows Claude Code and Codex sessions and lets you Allow or Deny a command from the notch."
        [ -n "$pairs" ] || { say "Neither ~/.claude nor ~/.codex exists; nothing to connect."; return 0; }
        say "These hooks would be added to ~/.claude/settings.json; ~/.codex/hooks.json gets the same"
        say "with 'codex' in place of 'claude', without PostToolUseFailure, StopFailure and Interrupt."
        say "Both files are backed up first; your own entries stay."
        jxa preview claude | sed 's/^/      /'
        ask "Copy the bridge scripts to $BIN and add these hooks?" || return 0
    fi
    [ -n "$pairs" ] || { say "Neither ~/.claude nor ~/.codex exists; nothing to connect."; return 0; }

    step "Connecting agents" "Copies the bridge scripts out of the app (app updates never move them) and merges the hooks."
    mkdir -p "$BIN"
    cp "$APP/Contents/Resources/overhead-bridge.sh" "$APP/Contents/Resources/overhead-statusline.sh" "$BIN/"
    local pair
    while IFS= read -r pair; do
        mkdir -p "$(dirname "${pair#*:}")"
        backup_then "${pair#*:}" merge "${pair#*:}" "${pair%%:*}"
    done <<<"$pairs"
    say "The bridge never allows anything on its own: with Overhead closed, the agent asks in the terminal."
    case "$pairs" in *codex:*) say "Codex asks you once to trust the new hooks." ;; esac
}

remove_hooks() {
    step "Removing Overhead's agent hooks" "Only entries that run overhead-bridge.sh; everything else stays."
    local file
    for file in "$HOME/.claude/settings.json" "$HOME/.codex/hooks.json"; do
        [ -f "$file" ] || continue
        backup_then "$file" unmerge "$file"
        if grep -q 'overhead-statusline.sh' "$file"; then
            say "$file still runs overhead-statusline.sh as its status line; set your own statusLine back."
        fi
    done
}

# Each permission: one line of why, then its pane. The anchors are the ones Overhead's own
# Settings > Permissions opens.
permissions() {
    step "Permissions (all optional)" \
        "Overhead asks for each the first time a feature needs it; these panes are where you allow or change it."
    local line why url
    while IFS='|' read -r line why url; do
        say "${BOLD}$line${RESET}: $why"
        if trial; then say "${DIM}(trial run: not opening $url)${RESET}"; continue; fi
        wait_enter "Press Enter to open it, or type s and Enter to skip:" || continue
        open "$url"
        wait_enter "Press Enter when you are done." || true
    done <<'EOF'
Calendars and Reminders|your agenda, the month, adding and ticking off tasks.|x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars
Location|weather where your Mac is (or type a city in Settings).|x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices
Full Disk Access|Focus notices, and downloads that need your browser's sign-in. Add Overhead with +.|x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles
Paste from Other Apps|noticing a copied video link without a click.|x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard
Automation|showing what Spotify and QuickTime play, and Convert to PDF with Office, Pages, Numbers, Keynote.|x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation
Accessibility|only if you turn on Overhead's own volume and brightness keys (off by default).|x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility
EOF
}

uninstall() {
    step "Uninstalling Overhead" "Removes $APP and $BIN.$([ "$PURGE" = 1 ] && echo " --purge: also $SUPPORT.")"
    # Hooks first: if a settings file cannot be read, stop while the hook script still exists,
    # so the agents do not call a deleted script on every tool use.
    remove_hooks
    quit_overhead
    rm -rf "$APP" "$BIN"
    ok "Removed the app and its bin folder."
    if [ "$PURGE" = 1 ]; then rm -rf "$SUPPORT"; ok "Removed $SUPPORT."
    else say "Your settings, shelf and history stay in $SUPPORT (--purge removes them)."; fi
}

# ---- Main ----------------------------------------------------------------------------------

case "$ACTION" in
    uninstall) uninstall ;;
    uninstall-hooks) remove_hooks ;;
    install)
        printf '%sOverhead installer%s\n' "$BOLD" "$RESET"
        trial && say "Trial run into $ROOT: nothing is quit, opened or launched."
        check_mac
        install_app
        [ "$TOOLS" = no ] || install_tools
        [ "$AGENTS" = no ] || connect_agents
        [ "$ASSUME_YES" = 1 ] || [ -z "$TTY" ] || permissions
        if trial; then
            step "Done" "Trial install in $APP."
        else
            step "Starting Overhead" "It lives in the notch: hover it to open the panel."
            open "$APP"
        fi
        ;;
esac
