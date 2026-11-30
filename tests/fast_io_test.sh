#!/bin/bash
# Tests bin/fast-cp, fast-rm, fast-du and fast-find on a temp tree (run on a compute node, not a login node).
set -uo pipefail
repo_dir=$(cd "$(dirname "$0")/.." && pwd -P)
CP="$repo_dir/bin/fast-cp"; RM="$repo_dir/bin/fast-rm"
DU="$repo_dir/bin/fast-du"; FIND="$repo_dir/bin/fast-find"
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

# fast-du / fast-find vs du / find (tree has symlinks, a hard link)
ln "$S/a/big.bin" "$S/a/big.hard"
touch -d '30 days ago' "$S/a/b/f1.txt"
nf=$(find "$S" -type f | wc -l); nb=$(du -sb --apparent-size "$S" | cut -f1)
"$DU" "$S" --depth 1 --no-progress --json "$W/du.json" >"$W/du.out" 2>&1
jq_get() { python3 -c "import json;t=json.load(open('$W/du.json'))['total'];print(t['$1'])"; }
du_hard=$(find "$S" -type f -printf '%i\n' | sort -u | wc -l)
check "du files == unique-inode find count" test "$(jq_get files)" = "$du_hard"
check "du apparent bytes == du -sb" test "$(jq_get apparent)" = "$nb"
check "du depth0 total same" bash -c "'$DU' '$S' --depth 0 --no-progress --json '$W/d0.json' >/dev/null && python3 -c \"import json;assert json.load(open('$W/d0.json'))['total']['apparent']==$nb\""
check "du --top/--sort" "$DU" "$S" --top 1 --sort files --no-progress
check "du --owner me" bash -c "'$DU' '$S' --owner \$(id -un) --no-progress --json '$W/o.json' >/dev/null && python3 -c \"import json;assert json.load(open('$W/o.json'))['total']['files']==$du_hard\""
check "du --owner root none" bash -c "'$DU' '$S' --owner 0 --no-progress --json '$W/o0.json' >/dev/null; python3 -c \"import json;assert json.load(open('$W/o0.json'))['total']['files']==0\""
check "du --older-than 10 = 1 file" bash -c "'$DU' '$S' --older-than 10 --no-progress --json '$W/ol.json' >/dev/null && python3 -c \"import json;assert json.load(open('$W/ol.json'))['total']['files']==1\""
fcmp() { diff <("$FIND" "$S" "$@" 2>/dev/null | sort) <(find "$S" "${FARGS[@]}" | sort); }
FARGS=(); check "find all" fcmp
FARGS=(-name '*.txt'); check "find --name" fcmp --name '*.txt'
FARGS=(-type f); check "find --type f" fcmp --type f
FARGS=(-type d); check "find --type d" fcmp --type d
FARGS=(-type l); check "find --type l" fcmp --type l
FARGS=(-type f -size +1000000c); check "find --size" fcmp --type f --size +1000000
FARGS=(-type f -mtime +10); check "find --older-than" fcmp --type f --older-than 10
FARGS=(-type f -mtime -10); check "find --newer-than" fcmp --type f --newer-than 10
FARGS=(-user "$(id -un)" -type f); check "find --owner" fcmp --owner "$(id -un)" --type f
check "find -0 | xargs -0 count" bash -c "[ \$('$FIND' '$S' --type f -0 | xargs -0 -n1 echo | wc -l) = $nf ]"

[ "$failed" -eq 0 ] && echo "ALL OK" || { echo "$failed FAILED"; exit 1; }
