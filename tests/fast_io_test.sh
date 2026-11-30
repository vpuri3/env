#!/bin/bash
# Tests bin/fast-cp and bin/fast-rm on a temp tree (run on a compute node, not a login node).
set -uo pipefail
repo_dir=$(cd "$(dirname "$0")/.." && pwd -P)
CP="$repo_dir/bin/fast-cp"; RM="$repo_dir/bin/fast-rm"
W=$(mktemp -d "${TMPDIR:-/tmp}/fast-io-test.XXXXXX")
trap 'rm -rf "$W"' EXIT
failed=0
check() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok   $n"; else echo "FAIL $n"; failed=$((failed+1)); fi; }
fails() { ! "$@"; }

S="$W/src"; mkdir -p "$S/a/b/c" "$S/empty"
for i in $(seq 1 300); do echo "f$i" > "$S/a/b/f$i.txt"; done
head -c 3000000 /dev/urandom > "$S/a/big.bin"
echo x > "$S/a/b/c/deep"; ln -s b/c/deep "$S/a/link"; ln -s b "$S/a/dirlink"; ln -s nowhere "$S/dangling"

check "cp copies" "$CP" "$S" "$W/dst" --workers 4
check "cp identical (diff -r --no-dereference)" diff -r --no-dereference "$S" "$W/dst"
check "cp keeps symlinks" test -L "$W/dst/a/dirlink" -a -L "$W/dst/dangling"
check "cp keeps empty dir" test -d "$W/dst/empty"
rm "$W/dst/a/big.bin"; echo yyyy > "$W/dst/a/b/f1.txt"
check "cp skip-existing" bash -c "'$CP' '$S' '$W/dst' --skip-existing | grep -q 'files=2 '"
check "cp skip-existing restored missing" cmp "$S/a/big.bin" "$W/dst/a/big.bin"
check "cp dry-run no change" bash -c "'$CP' '$S' '$W/dry' --dry-run | grep -q dry-run && [ ! -e '$W/dry' ]"
check "cp no tqdm" env PYTHONPATH= python3 -S "$CP" "$S" "$W/dst2" --workers 2
check "cp no tqdm identical" diff -r --no-dereference "$S" "$W/dst2"
mkdir -p "$W/fake/tqdm"; echo 'raise ImportError("hidden")' > "$W/fake/tqdm/__init__.py"
check "cp tqdm broken" env PYTHONPATH="$W/fake" python3 "$CP" "$S" "$W/dst3"

check "rm dry-run no change" bash -c "'$RM' '$W/dst' --dry-run | grep -q dry-run && diff -r --no-dereference '$S' '$W/dst2'"
check "rm refuses /" fails "$RM" /
check "rm refuses HOME" fails "$RM" "$HOME"
mkdir -p "$W/repo/.git"; touch "$W/repo/x"
check "rm refuses repo root" fails "$RM" "$W/repo"
check "rm dir symlink refused" fails "$RM" "$S/a/dirlink"
check "rm force-root" "$RM" "$W/repo" --force-root --no-progress
check "rm removes all" "$RM" "$W/dst" "$W/dst2" --workers 4
check "rm gone" test ! -e "$W/dst" -a ! -e "$W/dst2"
check "rm no tqdm" env python3 -S "$RM" "$W/dst3"
check "rm source untouched" test -f "$S/a/b/c/deep"
check "rm missing fails" fails "$RM" "$W/nope"
check "rm missing-ok" "$RM" "$W/nope" --missing-ok

[ "$failed" -eq 0 ] && echo "ALL OK" || { echo "$failed FAILED"; exit 1; }
