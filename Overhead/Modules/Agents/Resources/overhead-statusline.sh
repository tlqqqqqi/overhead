#!/bin/sh
# Overhead status line wrapper for Claude Code.
#
#   overhead-statusline.sh ['original status line command']
#
# Keeps a copy of the status line input (it carries the rate_limits Overhead shows) in
# Overhead's folder, then runs the original command on the same input, so its output and exit
# status pass through unchanged. With no original command it prints nothing. System tools only.

umask 077
dir=${OVERHEAD_USAGE_DIR:-"$HOME/Library/Application Support/Overhead"}
input=$(mktemp "${TMPDIR:-/tmp}/overhead-status.XXXXXX") || input=
if [ -z "$input" ]; then
    # No scratch file: still show the original line.
    [ $# -gt 0 ] && exec /bin/sh -c "$1"
    exit 0
fi
trap 'rm -f "$input"' EXIT
cat > "$input"

if [ -d "$dir" ]; then
    part="$dir/claude-statusline.json.$$"
    cp "$input" "$part" 2>/dev/null && mv -f "$part" "$dir/claude-statusline.json" 2>/dev/null
    rm -f "$part" 2>/dev/null
fi

status=0
if [ $# -gt 0 ]; then
    /bin/sh -c "$1" < "$input"
    status=$?
fi
exit $status
