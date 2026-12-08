#!/bin/sh
# Overhead agents bridge: a Claude Code or Codex hook command.
#
#   overhead-bridge.sh permission claude|codex   (PermissionRequest)
#   overhead-bridge.sh event claude|codex        (every other hook, registered async)
#
# Reads the hook's JSON on stdin and sends it, as one line, to Overhead's Unix socket. For a
# permission request it waits for "<request id> allow|deny" and prints the matching decision.
# Never allows by default: no socket, no answer, a timeout or any other reply prints nothing
# and exits 0, so the agent shows its own terminal prompt. System tools only.

mode=$1
agent=$2
case $mode in permission|event) ;; *) exit 0 ;; esac
case $agent in claude|codex) ;; *) exit 0 ;; esac

sock=${OVERHEAD_AGENTS_SOCKET:-"$HOME/Library/Application Support/Overhead/agents.sock"}
deadline=${OVERHEAD_BRIDGE_TIMEOUT:-100}
case $deadline in ''|*[!0-9]*) deadline=100 ;; esac

# Raw newlines in JSON are only whitespace between tokens, so removing them keeps it valid.
event=$(tr -d '\r\n')
[ -n "$event" ] || exit 0
[ -S "$sock" ] || exit 0

id=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
[ ${#id} -eq 32 ] || exit 0

# The agent's own process, for liveness: our parent, or its parent when a shell runs us.
pid=$PPID
parent=$(ps -o comm= -p "$pid" 2>/dev/null)
case ${parent##*/} in
    sh|bash|zsh|dash|-sh|-bash|-zsh)
        up=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
        case $up in ''|*[!0-9]*) ;; *) pid=$up ;; esac
        ;;
esac

line=$(printf '{"v":1,"mode":"%s","agent":"%s","id":"%s","pid":%s,"event":%s}' "$mode" "$agent" "$id" "$pid" "$event")

if [ "$mode" = event ]; then
    printf '%s\n' "$line" | nc -U -w 2 "$sock" >/dev/null 2>&1
    exit 0
fi

reply=$(printf '%s\n' "$line" | nc -U -w "$deadline" "$sock" 2>/dev/null | head -n 1)
case $reply in
    "$id allow")
        printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
        ;;
    "$id deny")
        printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from Overhead"}}}'
        ;;
esac
exit 0
