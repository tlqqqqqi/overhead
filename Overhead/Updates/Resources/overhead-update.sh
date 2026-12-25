#!/bin/sh
# Swaps Overhead for its update once the running copy has quit, and puts the old copy back when
# the new one does not report that it started. The app runs it as a separate process
# (UpdateSwap); nobody runs it by hand.
#
#   overhead-update.sh <pid> <app> <staging> <state> <version> <requirement> [seconds]
#
#   <staging>      a folder beside the app holding the checked update as new/<app's name>
#   <state>        a folder where the new copy writes its version to `started`; a swap that was
#                  undone leaves the update's version in `failed`
#   <requirement>  the code requirement the update must meet, checked again just before the swap
#   [seconds]      how long to wait for the old copy to quit and for the new one to start
set -u

pid=$1 app=$2 staging=$3 state=$4 version=$5 requirement=$6 patience=${7:-30}
name=${app##*/}
new=$staging/new/$name
old=$staging/old/$name
binary=$app/Contents/MacOS/

give_up() {
    mkdir -p "$state"
    printf '%s' "$version" >"$state/failed"
}
# within <seconds> <command...>: true once the command is, false when the time is up.
within() {
    tries=$(($1 * 5)); shift
    while ! "$@"; do
        [ "$tries" -gt 0 ] || return 1
        tries=$((tries - 1))
        sleep 0.2
    done
}
gone() { ! kill -0 "$1" 2>/dev/null; }
started() { [ "$(cat "$state/started" 2>/dev/null)" = "$version" ]; }
# The processes running from the app's own folder, compared as text, not as a pattern.
copies() { ps -axww -o pid=,comm= | while read -r id command; do
    case $command in "$binary"*) echo "$id" ;; esac; done; }
none_left() { [ -z "$(copies)" ]; }
meets_requirement() { /usr/bin/codesign --verify --deep --strict -R="$requirement" "$1" 2>/dev/null; }
# Moves the update out of the way and the old copy back. Never onto an app still in place: mv
# would put the old copy inside it.
restore() {
    [ ! -e "$app" ] || mv "$app" "$new" || return 1
    mv "$old" "$app"
}

rm -f "$state/started" "$state/failed"
if ! within "$patience" gone "$pid"; then   # it still runs: leave it alone
    give_up; rm -rf "$staging"; exit 1
fi
if ! meets_requirement "$new"; then
    give_up; rm -rf "$staging"; /usr/bin/open "$app"; exit 1
fi
mkdir -p "$staging/old"
if ! mv "$app" "$old"; then
    give_up; rm -rf "$staging"; /usr/bin/open "$app"; exit 1
fi
# Checked again in its final place, so nothing slipped in between the check and the move.
if mv "$new" "$app" && meets_requirement "$app"; then
    /usr/bin/open "$app"
    if within "$patience" started; then rm -rf "$staging"; exit 0; fi
    copies | while read -r id; do kill "$id"; done
    within 5 none_left || copies | while read -r id; do kill -9 "$id"; done
fi
give_up
# Only a good start deletes the old copy: if it cannot go back, it runs from where it is.
if ! within 5 restore; then /usr/bin/open "$old"; exit 1; fi
rm -rf "$staging"
/usr/bin/open "$app"
exit 1
