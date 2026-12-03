#!/bin/bash
# Tests bin/render-watch on Linux/macOS using fake ssh/rsync/open scripts, plus
# checks that bootstrap.sh's launchd plist template is well-formed XML.
#
#   tests/render_watch_test.sh [-q]    -q: print only failures and the summary

set -uo pipefail

quiet=0
case "${1:-}" in
    -q|--quiet) quiet=1 ;;
    "") ;;
    *) echo "usage: $0 [-q]" >&2; exit 2 ;;
esac

repo_dir=$(cd "$(dirname "$0")/.." && pwd -P)
RW="$repo_dir/bin/render-watch"
W=$(mktemp -d "${TMPDIR:-/tmp}/render-watch-test.XXXXXX")
PIDS=()
cleanup() {
    local p
    for p in ${PIDS[@]+"${PIDS[@]}"}; do
        kill "$p" 2>/dev/null || true
    done
    wait 2>/dev/null || true
    rm -rf "$W"
}
trap cleanup EXIT

failed=0
check() {
    local name="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        [ "$quiet" = 1 ] || echo "ok   $name"
    else
        echo "FAIL $name"
        failed=$((failed + 1))
    fi
}

waitFor() {
    local i
    for i in $(seq 1 160); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.05
    done
    return 1
}

check_wait() {
    local name="$1"
    shift
    check "$name" waitFor "$@"
}

# Fake rsync: ignores flags until HOST:REMOTE LOCAL, copies REMOTE (under $FAKE_REMOTE_ROOT) to LOCAL.
cat > "$W/fake-rsync" << 'EOF'
#!/bin/bash
set -euo pipefail
while [ $# -gt 2 ]; do
    case "$1" in
        -e) shift 2 ;;
        -*) shift ;;
        *) break ;;
    esac
done
src="$1"
dst="$2"
remote="${src#*:}"
cp "$FAKE_REMOTE_ROOT$remote" "$dst"
EOF
chmod +x "$W/fake-rsync"

# Fake open / open-bg: record one line per invocation (arguments TAB-separated).
cat > "$W/fake-open" << 'EOF'
#!/bin/bash
{
    printf '%s' "$1"
    shift
    for a in "$@"; do printf '\t%s' "$a"; done
    printf '\n'
} >> "$FAKE_OPEN_LOG"
EOF
chmod +x "$W/fake-open"

cat > "$W/fake-open-bg" << 'EOF'
#!/bin/bash
{
    printf '%s' "$1"
    shift
    for a in "$@"; do printf '\t%s' "$a"; done
    printf '\n'
} >> "$FAKE_OPEN_BG_LOG"
EOF
chmod +x "$W/fake-open-bg"

# Fake ssh: strips ssh options, extracts host + remote cmd, dispatches:
#   - `cat -- '...'` -> copies the quoted path from $FAKE_REMOTE_ROOT
#   - `~/env/bin/render --follow` -> runs $FAKE_FOLLOW_DIR/<host>
cat > "$W/fake-ssh" << 'EOF'
#!/bin/bash
set -euo pipefail
while [ $# -gt 0 ]; do
    case "$1" in
        -o|-i|-p|-l|-F|-S|-W) shift 2 ;;
        -*) shift ;;
        *) break ;;
    esac
done
host="$1"
shift
cmd="$*"
case "$cmd" in
    *"cat -- "*)
        # Strip leading `cat -- ` and eval the single-quoted path safely via python3/sh.
        path=$(sh -c "printf '%s' ${cmd#cat -- }")
        cat "$FAKE_REMOTE_ROOT$path"
        ;;
    *"render --follow"*)
        exec "$FAKE_FOLLOW_DIR/$host"
        ;;
    *)
        echo "fake-ssh: unexpected cmd: $cmd" >&2
        exit 1
        ;;
esac
EOF
chmod +x "$W/fake-ssh"

export FAKE_REMOTE_ROOT="$W/remote"
export FAKE_FOLLOW_DIR="$W/follow"
export FAKE_OPEN_LOG="$W/open.log"
export FAKE_OPEN_BG_LOG="$W/open-bg.log"
export RENDER_CACHE="$W/cache"
export RENDER_SSH="$W/fake-ssh"
export RENDER_RSYNC="$W/fake-rsync"
export RENDER_OPEN="$W/fake-open"
export RENDER_OPEN_BG="$W/fake-open-bg"
export RENDER_WATCH_BACKOFF_MIN=1
export RENDER_WATCH_BACKOFF_MAX=2
export RENDER_WATCH_STALE=20

mkdir -p "$FAKE_REMOTE_ROOT/data/plots" "$FAKE_REMOTE_ROOT/data/my dir" "$FAKE_FOLLOW_DIR"
printf 'png-a' > "$FAKE_REMOTE_ROOT/data/plots/a.png"
printf 'png-b' > "$FAKE_REMOTE_ROOT/data/plots/b.png"
printf 'pdf-c' > "$FAKE_REMOTE_ROOT/data/plots/c.pdf"
printf 'pdf-d' > "$FAKE_REMOTE_ROOT/data/plots/d.pdf"
printf 'space-img' > "$FAKE_REMOTE_ROOT/data/my dir/plot 1.png"
printf 'cluster2-img' > "$FAKE_REMOTE_ROOT/data/plots/x.png"

# --- Test 1: help flag ---
check "-h exits 0" "$RW" -h
check "bad arg exits 2" bash -c "'$RW' --bogus >/dev/null 2>&1; [ \$? = 2 ]"

# --- Test 2: grouped opens, changed, malformed lines, spaces, reconnect, multi-cluster ---
# Cluster alpha:
#   Run 1: emits hello, a 2-file group (id1), a malformed line, a path-traversal line,
#          a changed event, a space-containing path (id2), then exits to trigger reconnect.
#   Run 2 (after reconnect): emits hello, a 1-file open (id3), then sleeps until killed.
cat > "$FAKE_FOLLOW_DIR/host-alpha" << EOF
#!/bin/bash
count_file="$W/alpha.runs"
n=0
[ -f "\$count_file" ] && n=\$(cat "\$count_file")
n=\$((n + 1))
printf '%s\n' "\$n" > "\$count_file"
printf 'hello\talpha-node\n'
if [ "\$n" -eq 1 ]; then
    printf 'open\tid1\t/data/plots/a.png\n'
    printf 'open\tid1\t/data/plots/b.png\n'
    printf 'not-a-valid-line\n'
    printf 'open\tid-bad\t/data/../etc/passwd\n'
    printf 'open\tid-rel\trelative/path.png\n'
    printf 'changed\t/data/plots/c.pdf\n'
    printf 'open\tid2\t/data/my dir/plot 1.png\n'
    printf 'ping\n'
    exit 0
else
    printf 'open\tid3\t/data/plots/d.pdf\n'
    sleep 30
fi
EOF
chmod +x "$FAKE_FOLLOW_DIR/host-alpha"

# Cluster beta: emits hello and one open, then sleeps (must stay connected).
cat > "$FAKE_FOLLOW_DIR/host-beta" << EOF
#!/bin/bash
echo run >> "$W/beta.runs"
printf 'hello\tbeta-node\n'
printf 'open\tbeta1\t/data/plots/x.png\n'
sleep 30
EOF
chmod +x "$FAKE_FOLLOW_DIR/host-beta"

inode_of() {
    stat -c %i "$1" 2>/dev/null || stat -f %i "$1"
}

# Pre-seed c.pdf in the cache so we can verify `changed` preserves its inode.
mkdir -p "$RENDER_CACHE/alpha/data/plots"
printf 'pdf-c-old' > "$RENDER_CACHE/alpha/data/plots/c.pdf"
c_inode_before=$(inode_of "$RENDER_CACHE/alpha/data/plots/c.pdf")

RENDER_WATCH_HOSTS="alpha=host-alpha beta=host-beta" "$RW" 2>"$W/watch.log" &
PIDS+=("$!")

# Wait for group 1 (a.png + b.png in a single RENDER_OPEN invocation)
exp_group1="$RENDER_CACHE/alpha/data/plots/a.png"$'\t'"$RENDER_CACHE/alpha/data/plots/b.png"
check_wait "grouped open calls RENDER_OPEN once with both files" \
    grep -Fxq -- "$exp_group1" "$FAKE_OPEN_LOG"
check "group file a.png copied to mirrored cache" \
    [ "$(cat "$RENDER_CACHE/alpha/data/plots/a.png" 2>/dev/null)" = "png-a" ]
check "group file b.png copied to mirrored cache" \
    [ "$(cat "$RENDER_CACHE/alpha/data/plots/b.png" 2>/dev/null)" = "png-b" ]

# Changed event -> rsync + RENDER_OPEN_BG
exp_changed="$RENDER_CACHE/alpha/data/plots/c.pdf"
check_wait "changed calls RENDER_OPEN_BG" \
    grep -Fxq -- "$exp_changed" "$FAKE_OPEN_BG_LOG"
check "changed file copied to mirrored cache" \
    [ "$(cat "$RENDER_CACHE/alpha/data/plots/c.pdf" 2>/dev/null)" = "pdf-c" ]
check "changed preserves inode so Preview refreshes in place" \
    [ "$(inode_of "$RENDER_CACHE/alpha/data/plots/c.pdf")" = "$c_inode_before" ]

# Space-containing path via ssh cat fallback
exp_space="$RENDER_CACHE/alpha/data/my dir/plot 1.png"
check_wait "path with spaces fetched and opened" \
    grep -Fxq -- "$exp_space" "$FAKE_OPEN_LOG"
check "space path content matches" \
    [ "$(cat "$RENDER_CACHE/alpha/data/my dir/plot 1.png" 2>/dev/null)" = "space-img" ]

# Reconnect after follower exits
exp_reconn="$RENDER_CACHE/alpha/data/plots/d.pdf"
check_wait "reconnected and handled post-reconnect open" \
    grep -Fxq -- "$exp_reconn" "$FAKE_OPEN_LOG"
check "alpha follower ran at least twice" \
    [ "$(cat "$W/alpha.runs" 2>/dev/null || echo 0)" -ge 2 ]

# Second cluster (beta) handled concurrently
exp_beta="$RENDER_CACHE/beta/data/plots/x.png"
check_wait "second cluster open handled" \
    grep -Fxq -- "$exp_beta" "$FAKE_OPEN_LOG"
check "second cluster file in its own cache subdir" \
    [ "$(cat "$RENDER_CACHE/beta/data/plots/x.png" 2>/dev/null)" = "cluster2-img" ]
# The group flushes on a read timeout; that must not drop the connection
# (bash 3.2's read -t returns 1 on a timeout, like EOF). Backoff is 1 s.
sleep 3
check "connection stays up after an open group" \
    [ "$(wc -l < "$W/beta.runs" | tr -d ' ')" = 1 ]

# Malformed / traversal lines ignored
check "traversal path not opened" \
    bash -c "! grep -q 'passwd' '$FAKE_OPEN_LOG'"
check "relative path not opened" \
    bash -c "! grep -q 'relative/path.png' '$FAKE_OPEN_LOG'"
check "malformed lines logged" \
    grep -q 'ignored malformed line' "$W/watch.log"

kill "${PIDS[0]}" 2>/dev/null || true
wait "${PIDS[0]}" 2>/dev/null || true
PIDS=()

# --- Test 3: launchd plist template in bootstrap.sh is well-formed XML ---
if command -v python3 >/dev/null 2>&1; then
    plist_out="$W/test.plist"
    # Extract xml_escape and render_watch_plist from bootstrap.sh and render with sample paths.
    bash -c '
        set -euo pipefail
        ENV_REPO_DIR="/Users/alice/env"
        HOME="/Users/alice"
        eval "$(sed -n "/^xml_escape()/,/^}/p; /^render_watch_plist()/,/^}/p" "$1")"
        render_watch_plist
    ' _ "$repo_dir/bootstrap.sh" > "$plist_out"
    check "bootstrap launchd plist is well-formed XML" \
        python3 -c '
import sys, xml.etree.ElementTree as ET
tree = ET.parse(sys.argv[1])
root = tree.getroot()
assert root.tag == "plist", root.tag
keys = [k.text for k in root.findall("./dict/key")]
for req in ("Label", "ProgramArguments", "RunAtLoad", "KeepAlive", "EnvironmentVariables", "StandardOutPath", "StandardErrorPath"):
    assert req in keys, f"missing {req}"
' "$plist_out"
fi

if [ "$failed" -gt 0 ]; then
    echo "$failed test(s) failed"
    exit 1
fi
echo "ALL OK"
