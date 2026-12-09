#!/bin/sh
# Overhead agents bridge: a hook command for Claude Code, Codex, Devin, Antigravity and Copilot.
#
#   overhead-bridge.sh permission <kind>   (PermissionRequest)
#   overhead-bridge.sh event <kind>        (every other hook, registered async)
#
# kind: claude codex devin antigravity copilot. Devin runs Claude-format hooks, so claude with
# DEVIN_PROJECT_DIR set becomes devin. The envelope carries cwd (DEVIN_PROJECT_DIR, else $PWD)
# for events that carry none.
#
# Reads the hook's JSON on stdin and sends it, as one line, to Overhead's Unix socket. For a
# permission request it waits for "<request id> allow|deny" and prints the matching decision.
# Never allows by default: no socket, no answer, a timeout or any other reply prints nothing
# and exits 0, so the agent shows its own terminal prompt. System tools only.

mode=$1
agent=$2
case $mode in permission|event) ;; *) exit 0 ;; esac
case $agent in claude|codex|devin|antigravity|copilot) ;; *) exit 0 ;; esac
[ "$agent" = claude ] && [ -n "${DEVIN_PROJECT_DIR:-}" ] && agent=devin

sock=${OVERHEAD_AGENTS_SOCKET:-"$HOME/Library/Application Support/Overhead/agents.sock"}
deadline=${OVERHEAD_BRIDGE_TIMEOUT:-100}
case $deadline in ''|*[!0-9]*) deadline=100 ;; esac

# Raw newlines in JSON are only whitespace between tokens, so removing them keeps it valid.
event=$(tr -d '\r\n')
[ -n "$event" ] || exit 0

# Antigravity requires a decision from PreToolUse; "allow" hands the call on to its own policy.
if [ "$mode:$agent" = event:antigravity ] &&
    printf '%s' "$event" | grep -Eq '"hookEventName"[[:space:]]*:[[:space:]]*"PreToolUse"'; then
    printf '%s\n' '{"decision":"allow"}'
fi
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

# cwd as a JSON string: escape backslashes and quotes, drop control characters.
cwd=${DEVIN_PROJECT_DIR:-$PWD}
cwd=$(printf '%s' "$cwd" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')

line=$(printf '{"v":1,"mode":"%s","agent":"%s","id":"%s","pid":%s,"cwd":"%s","event":%s}' "$mode" "$agent" "$id" "$pid" "$cwd" "$event")

if [ "$mode" = event ]; then
    printf '%s\n' "$line" | nc -U -w 2 "$sock" >/dev/null 2>&1
    exit 0
fi

reply=$(printf '%s\n' "$line" | nc -U -w "$deadline" "$sock" 2>/dev/null | head -n 1)
case $reply in
    "$id allow") decision=allow ;;
    "$id deny") decision=deny ;;
    *) exit 0 ;;
esac
case $agent:$decision in
    devin:allow) out='{"decision":"approve"}' ;;
    devin:deny) out='{"decision":"block","reason":"Denied from Overhead"}' ;;
    copilot:allow) out='{"behavior":"allow"}' ;;
    copilot:deny) out='{"behavior":"deny","message":"Denied from Overhead"}' ;;
    antigravity:allow) out='{"decision":"auto_approve"}' ;;
    antigravity:deny) out='{"decision":"deny","reason":"Denied from Overhead"}' ;;
    *:allow) out='{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}' ;;
    *:deny) out='{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from Overhead"}}}' ;;
esac
printf '%s\n' "$out"
exit 0
