#!/bin/bash
# Tests scripts/install.sh against a temporary root and a fake HOME: a fake Overhead.dmg built
# with hdiutil from a dummy app, a fake release and fake tools served as file:// URLs.
# Touches nothing outside its temporary folder (the disk image is mounted with -nobrowse).
#
#   scripts/test-install.sh

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
INSTALL="$HERE/install.sh"
RESOURCES="$HERE/../Overhead/Modules/Agents/Resources"
T=$(mktemp -d "${TMPDIR:-/tmp}/overhead-install-test.XXXXXX")
RUNNING_PID=""
trap '[ -z "$RUNNING_PID" ] || kill "$RUNNING_PID" 2>/dev/null || true; rm -rf "$T"' EXIT

PASS=0 FAIL=0
check() { # check "what" command...
    local what=$1; shift
    if "$@"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$what"
    else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$what"; fi
}
sha() { shasum -a 256 "$1" | awk '{print $1}'; }
count() { grep -o "$1" "$2" 2>/dev/null | wc -l | tr -d ' '; }

export HOME="$T/home"
export OVERHEAD_INSTALL_ROOT="$T/root"
export OVERHEAD_BREW_DIRS="$T/no-homebrew"
APP="$T/root/Applications/Overhead.app"
BIN="$HOME/Library/Application Support/Overhead/bin"
mkdir -p "$HOME/.claude" "$HOME/.codex" "$T/srv"

# --- Fake tools and their manifest ---
for name in yt-dlp ffmpeg ffprobe; do
    printf '#!/bin/sh\necho "fake %s $*"\n' "$name" >"$T/srv/$name"
    chmod 755 "$T/srv/$name"
done
(cd "$T/srv" && ditto -c -k ffmpeg ffmpeg.zip && ditto -c -k ffprobe ffprobe.zip)
manifest() { # manifest <yt-dlp sha>
    cat <<EOF
{ "tools": [
  { "name": "yt-dlp", "version": "1", "url": "file://$T/srv/yt-dlp", "sha256": "$1", "size": 1 },
  { "name": "ffmpeg", "version": "1", "url": "file://$T/srv/ffmpeg.zip", "sha256": "$(sha "$T/srv/ffmpeg.zip")", "size": 1, "zipMember": "ffmpeg" },
  { "name": "ffprobe", "version": "1", "url": "file://$T/srv/ffprobe.zip", "sha256": "$(sha "$T/srv/ffprobe.zip")", "size": 1, "zipMember": "ffprobe" }
] }
EOF
}

# --- Fake Overhead.dmg and release ---
make_dmg() { # make_dmg <version>
    local src="$T/dmg-src-$1"
    mkdir -p "$src/Overhead.app/Contents/MacOS" "$src/Overhead.app/Contents/Resources"
    # Runs until told to stop, so a "running copy" can be simulated.
    printf '#!/bin/sh\ntrap "exit 0" TERM\nwhile :; do sleep 1; done\n' >"$src/Overhead.app/Contents/MacOS/Overhead"
    chmod 755 "$src/Overhead.app/Contents/MacOS/Overhead"
    cp "$RESOURCES/overhead-bridge.sh" "$RESOURCES/overhead-statusline.sh" "$src/Overhead.app/Contents/Resources/"
    manifest "$(sha "$T/srv/yt-dlp")" >"$src/Overhead.app/Contents/Resources/overhead-tools.json"
    echo "$1" >"$src/Overhead.app/Contents/Resources/version"
    hdiutil create -quiet -ov -fs APFS -volname Overhead -srcfolder "$src" -format UDZO "$T/srv/Overhead-$1.dmg"
}
release() { # release <dmg> <sha written into SHA256SUMS>: the files a release's latest/download serves
    cp "$1" "$T/srv/Overhead.dmg"
    printf '%s  Overhead.dmg\n' "$2" >"$T/srv/SHA256SUMS"
}
export OVERHEAD_RELEASE_BASE="file://$T/srv"
make_dmg 1
make_dmg 2

# Existing agent settings that must survive every step.
cat >"$HOME/.claude/settings.json" <<'EOF'
{
  "model": "opus",
  "statusLine": { "type": "command", "command": "echo mine" },
  "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "say done" } ] } ] }
}
EOF
chmod 600 "$HOME/.claude/settings.json"
run() { bash "$INSTALL" "$@" >"$T/out" 2>&1; }

echo "# install, tools and agents"
release "$T/srv/Overhead-1.dmg" "$(sha "$T/srv/Overhead-1.dmg")"
check "install succeeds" run --yes --tools --agents
check "the app is in the root's Applications" test "$(cat "$APP/Contents/Resources/version")" = 1
for name in yt-dlp ffmpeg ffprobe; do
    check "$name is an executable in the bin folder" test -x "$BIN/$name"
done
for name in overhead-bridge.sh overhead-statusline.sh; do # the hooks run them through /bin/sh
    check "$name is in the bin folder" test -f "$BIN/$name"
done
check "the tools are the served files" cmp -s "$BIN/ffprobe" "$T/srv/ffprobe"
check "Claude gets the 7 event hooks every version knows" test "$(count 'overhead-bridge.sh\\" event claude' "$HOME/.claude/settings.json")" = 7
check "no Interrupt hook for an unknown version" bash -c "! grep -q '\"Interrupt\"' '$HOME/.claude/settings.json'"
check "Claude gets the permission hook" test "$(count 'overhead-bridge.sh\\" permission claude' "$HOME/.claude/settings.json")" = 1
check "Codex gets its 8 hooks" test "$(count 'overhead-bridge.sh\\" [a-z]* codex' "$HOME/.codex/hooks.json")" = 8
check "existing settings stay" grep -q '"say done"' "$HOME/.claude/settings.json"
check "the status line stays" grep -q '"echo mine"' "$HOME/.claude/settings.json"
check "the model stays" grep -q '"opus"' "$HOME/.claude/settings.json"
check "the file mode stays 600" test "$(stat -f %Lp "$HOME/.claude/settings.json")" = 600
check "a backup was made" test "$(find "$HOME/.claude" -name 'settings.json.overhead-backup-*' | wc -l | tr -d ' ')" = 1
check "nothing was launched or opened in a trial" grep -q 'Trial install' "$T/out"

check "no GitHub API call (its rate limit refuses shared IPs)" bash -c "! grep -q 'api.github.com' '$INSTALL'"

for version in 2.1.77:0:0 2.1.78:1:0 2.1.334:1:0 2.1.335:1:1 3.0.0:1:1; do
    IFS=: read -r number failure interrupt <<<"$version"
    printf '{"lastReleaseNotesSeen":"%s"}' "$number" >"$HOME/.claude.json"
    cp -p "$HOME/.claude/settings.json" "$T/settings-before.json"
    check "Claude Code $number connects" run --yes --no-tools --agents
    check "Claude Code $number gets $interrupt Interrupt hooks" test "$(count '"Interrupt"' "$HOME/.claude/settings.json")" = "$interrupt"
    check "Claude Code $number gets $failure StopFailure hooks" test "$(count '"StopFailure"' "$HOME/.claude/settings.json")" = "$failure"
    check "Claude Code $number gets $failure PostToolUseFailure hooks" test "$(count '"PostToolUseFailure"' "$HOME/.claude/settings.json")" = "$failure"
    cp -p "$T/settings-before.json" "$HOME/.claude/settings.json"
done
rm "$HOME/.claude.json"
find "$HOME/.claude" -name 'settings.json.overhead-backup-*' | sort | tail -n +2 | tr '\n' '\0' | xargs -0 rm -f

echo "# merging again adds nothing"
sleep 1 # backups are named by the second
check "second run succeeds" run --yes --no-tools --agents
check "still one permission hook" test "$(count 'permission claude' "$HOME/.claude/settings.json")" = 1
check "still 8 Codex hooks" test "$(count 'overhead-bridge.sh\\" [a-z]* codex' "$HOME/.codex/hooks.json")" = 8
check "it says already up to date" grep -q 'already up to date' "$T/out"
check "no second backup" test "$(find "$HOME/.claude" -name 'settings.json.overhead-backup-*' | wc -l | tr -d ' ')" = 1

echo "# re-install over a running copy"
"$APP/Contents/MacOS/Overhead" &
RUNNING_PID=$!
sleep 1
release "$T/srv/Overhead-2.dmg" "$(sha "$T/srv/Overhead-2.dmg")"
check "re-install succeeds" run --yes --no-tools --no-agents
check "the running copy was quit" bash -c "! kill -0 $RUNNING_PID 2>/dev/null"
RUNNING_PID=""
check "the new version is installed" test "$(cat "$APP/Contents/Resources/version")" = 2
check "it said it asked Overhead to quit" grep -q 'asking it to quit' "$T/out"

echo "# a local disk image"
check "OVERHEAD_DMG installs without a download" bash -c "OVERHEAD_DMG='$T/srv/Overhead-1.dmg' \
    OVERHEAD_RELEASE_BASE='file://$T/missing' bash '$INSTALL' --yes --no-tools --no-agents >'$T/out' 2>&1"
check "the local version is installed" test "$(cat "$APP/Contents/Resources/version")" = 1

echo "# checksum mismatches abort"
release "$T/srv/Overhead-2.dmg" "0000000000000000000000000000000000000000000000000000000000000000"
check "a wrong DMG checksum fails" bash -c "! bash '$INSTALL' --yes --no-tools --no-agents >'$T/out' 2>&1"
check "it names the mismatch" grep -q 'Checksum mismatch' "$T/out"
check "the installed app was left alone" test "$(cat "$APP/Contents/Resources/version")" = 1
release "$T/srv/Overhead-1.dmg" "$(sha "$T/srv/Overhead-1.dmg")"
rm -f "$BIN/yt-dlp"
manifest "1111111111111111111111111111111111111111111111111111111111111111" >"$T/bad-tools.json"
check "a wrong tool checksum fails" bash -c "! OVERHEAD_TOOLS_MANIFEST='$T/bad-tools.json' bash '$INSTALL' --yes --tools --no-agents >'$T/out' 2>&1"
check "the bad tool was not placed" test ! -e "$BIN/yt-dlp"

echo "# a settings file that is not JSON is left alone"
cp "$HOME/.codex/hooks.json" "$T/codex-good.json"
printf '{ not json' >"$HOME/.codex/hooks.json"
check "merging into broken JSON fails" bash -c "! bash '$INSTALL' --uninstall-hooks >'$T/out' 2>&1"
check "the broken file is unchanged" test "$(cat "$HOME/.codex/hooks.json")" = "{ not json"
check "uninstalling with a broken settings file fails" bash -c "! bash '$INSTALL' --uninstall >'$T/out' 2>&1"
check "the app stays when its hooks could not be removed" test -d "$APP"
check "the hook script stays when its hooks could not be removed" test -f "$BIN/overhead-bridge.sh"
cp "$T/codex-good.json" "$HOME/.codex/hooks.json"

echo "# help"
check "--help works when the script comes through a pipe" bash -c "bash -s -- --help <'$INSTALL' | grep -q -- '--uninstall-hooks'"

echo "# uninstall"
mkdir -p "$HOME/Library/Application Support/Overhead/Shelf"
check "--uninstall-hooks succeeds" run --uninstall-hooks
check "no Overhead hooks left for Claude" test "$(count 'overhead-bridge' "$HOME/.claude/settings.json")" = 0
check "no Overhead hooks left for Codex" test "$(count 'overhead-bridge' "$HOME/.codex/hooks.json")" = 0
check "the user's own hook stays" grep -q '"say done"' "$HOME/.claude/settings.json"
check "--uninstall succeeds" run --uninstall
check "the app is gone" test ! -e "$APP"
check "the bin folder is gone" test ! -e "$BIN"
check "user data stays" test -d "$HOME/Library/Application Support/Overhead/Shelf"
check "--uninstall --purge succeeds" run --uninstall --purge
check "user data is gone" test ! -e "$HOME/Library/Application Support/Overhead"

if command -v shellcheck >/dev/null; then
    check "shellcheck install.sh" shellcheck "$INSTALL"
    check "shellcheck test-install.sh" shellcheck "$0"
else
    echo "skip shellcheck (not installed)"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
