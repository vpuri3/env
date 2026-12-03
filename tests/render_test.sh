#!/bin/bash
# Tests bin/render (queue, watches, --status, --follow) with a throwaway RENDER_DIR.
#
#   tests/render_test.sh [-q]     -q: print only failures and the summary
set -uo pipefail

quiet=0; [ "${1:-}" = -q ] && quiet=1
repo_dir=$(cd "$(dirname "$0")/.." && pwd -P)
R="$repo_dir/bin/render"
W=$(mktemp -d "${TMPDIR:-/tmp}/render-test.XXXXXX")
export RENDER_DIR="$W/rd"
FPID=""
cleanup() { [ -n "$FPID" ] && kill "$FPID" 2>/dev/null; rm -rf "$W"; }
trap cleanup EXIT
failed=0

check() {
    local n="$1"; shift
    if "$@" >/dev/null 2>&1; then [ "$quiet" = 1 ] || echo "ok   $n"; else echo "FAIL $n"; failed=$((failed + 1)); fi
}
# waitFor DESC COMMAND...: poll up to ~6 s
waitFor() {
    local i
    for i in $(seq 1 120); do "$@" >/dev/null 2>&1 && return 0; sleep 0.05; done
    return 1
}
check_wait() { local n="$1"; shift; check "$n" waitFor "$@"; }
fails() { ! "$@"; }
nlines() { [ -f "$1" ] && wc -l <"$1" | tr -d ' '; }
has() { grep -qxF -- "$2" "$1"; }
q="$RENDER_DIR/queue"

mkdir -p "$W/img/sub"
echo x >"$W/img/a.png"; echo x >"$W/img/b.PDF"; echo x >"$W/img/sub/c.jpeg"
echo x >"$W/img/notes.txt"; echo x >"$W/img/$(printf 'ta\tb').png"

# queuing
out=$("$R" "$W/img/a.png" "$W/img/b.PDF" "$W/img/sub/c.jpeg" 2>&1); rc=$?
check "queue exit 0" [ "$rc" = 0 ]
check "queue 3 lines" [ "$(nlines "$q")" = 3 ]
check "queue shared id" [ "$(cut -f1 "$q" | sort -u | wc -l | tr -d ' ')" = 1 ]
check "queue id format" grep -qE '^[0-9]+-.+-[0-9]+	open	' "$q"
check "queue abs paths" has "$q" "$(head -1 "$q" | cut -f1)"$'\topen\t'"$W/img/a.png"
check "no viewer warns" grep -q 'no Mac viewer connected.*queued anyway' <<<"$out"
(cd "$W/img/sub" && "$R" ../a.png) >/dev/null 2>&1
check "relative resolved" has <(tail -1 "$q" | cut -f2-) $'open\t'"$W/img/a.png"
n=$(nlines "$q")
for bad in "$W/img/nope.png" "$W/img/sub" "$W/img/notes.txt" "$W/img/$(printf 'ta\tb').png"; do
    "$R" "$W/img/a.png" "$bad" >/dev/null 2>&1; rc=$?
    check "reject $(basename "$bad") exit 2" [ "$rc" = 2 ]
done
check "rejects queue nothing" [ "$(nlines "$q")" = "$n" ]

# heartbeat present
h=$(hostname -s 2>/dev/null || hostname)
touch "$RENDER_DIR/viewer.$h"
out=$("$R" "$W/img/a.png" 2>&1)
check "viewer present: sent message" [ "$out" = "render: sent 1 file(s) to the Mac viewer" ]
check "status connected" bash -c "'$R' --status | grep -q '^connected ($h, '"
touch -d '2 minutes ago' "$RENDER_DIR/viewer.$h"
check "stale heartbeat = no viewer" fails "$R" --status
out=$("$R" --status); check "status text" [ "$out" = "no viewer connected" ]
rm -f "$RENDER_DIR/viewer.$h"

# rotation
head -c 1100000 /dev/zero | tr '\0' 'a' >"$q"; echo >>"$q"
"$R" "$W/img/a.png" >/dev/null 2>&1
check "rotated to queue.old" [ -s "$q.old" ]
check "new queue has 1 line" [ "$(nlines "$q")" = 1 ]

# watches
"$R" --watch "$W/img/a.png" "$W/img/b.PDF" >/dev/null 2>&1
check "watch lists both" [ "$("$R" --list-watches | wc -l | tr -d ' ')" = 2 ]
check "watch also queues" grep -q "open	$W/img/b.PDF" "$q"
"$R" --unwatch "$W/img/a.png"
check "unwatch removes one" [ "$("$R" --list-watches)" = "$W/img/b.PDF" ]
"$R" --unwatch-all
check "unwatch-all clears" [ -z "$("$R" --list-watches)" ]
printf '%s\t%s\n' "$(( $(date +%s) - 90000 ))" "$W/old.png" >"$RENDER_DIR/watches"
printf '%s\t%s\n' "$(date +%s)" "$W/img/c.png" >>"$RENDER_DIR/watches"
"$R" --watch "$W/img/a.png" >/dev/null 2>&1
check "24h expiry drops old" fails grep -q old.png "$RENDER_DIR/watches"
check "24h expiry keeps recent" grep -q c.png "$RENDER_DIR/watches"
"$R" --unwatch-all

# follow
printf 'old\topen\t/old.png\n' >>"$q"
F="$W/follow.out"
"$R" --follow >"$F" 2>"$W/follow.err" &
FPID=$!
check_wait "follow hello" has "$F" "hello	$h"
check_wait "follow ping" has "$F" ping
check_wait "heartbeat created" test -e "$RENDER_DIR/viewer.$h"
printf '7-h-1\topen\t/new1.png\n7-h-1\topen\t/new2.png\n' >>"$q"
check_wait "follow open line" has "$F" $'open\t7-h-1\t/new1.png'
check_wait "follow open line 2" has "$F" $'open\t7-h-1\t/new2.png'
check "old queue not replayed" fails grep -q old.png "$F"
printf '8-h-1\topen\t/par' >>"$q"; sleep 1.2
check "partial held" fails grep -q '/par' "$F"
printf 'tial.png\n' >>"$q"
check_wait "partial completed" has "$F" $'open\t8-h-1\t/partial.png'
printf 'garbage\n' >>"$q"; printf '9-h-1\topen\t/after.png\n' >>"$q"
check_wait "malformed skipped" has "$F" $'open\t9-h-1\t/after.png'
check "malformed not emitted" fails grep -q garbage "$F"
mv "$q" "$q.old"; printf '10-h-1\topen\t/rot.png\n' >"$q"
check_wait "rotation handled" has "$F" $'open\t10-h-1\t/rot.png'
"$R" "$W/img/a.png" >/dev/null 2>&1
check_wait "render after rotation seen" grep -qP "^open.*\t$W/img/a.png" "$F"
# watched changes
echo v1 >"$W/img/w.png"
printf '%s\t%s\n' "$(date +%s)" "$W/img/w.png" >"$RENDER_DIR/watches"
sleep 1.2
check "first sighting no changed" fails grep -q '^changed' "$F"
echo v2-longer >"$W/img/w.png"
check_wait "changed emitted" has "$F" $'changed\t'"$W/img/w.png"
kill "$FPID"; wait "$FPID" 2>/dev/null; FPID=""
check_wait "heartbeat removed on exit" test ! -e "$RENDER_DIR/viewer.$h"

# follow exits when its reader goes away
mkfifo "$W/fifo"
"$R" --follow >"$W/fifo" 2>/dev/null &
FPID=$!
exec 7<"$W/fifo"
read -r -u 7 line
check "fifo hello" [ "$line" = "hello	$h" ]
exec 7<&-
waitFor_dead() { ! kill -0 "$FPID" 2>/dev/null; }
ok=0; for _ in $(seq 1 200); do waitFor_dead && { ok=1; break; }; sleep 0.05; done
check "follow exits when reader closes" [ "$ok" = 1 ]
[ "$ok" = 1 ] && wait "$FPID" 2>/dev/null; FPID=""

if [ "$failed" -eq 0 ]; then echo "ALL OK"; else echo "$failed FAILED"; exit 1; fi
