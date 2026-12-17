#!/bin/bash
# Tests bin/env-deploy forwarding (~/.pi/agent/models.json,
# ~/.config/env/forward_files, and pi defaultProvider/defaultModel) with a stub
# ssh that executes remote commands against a throwaway remote $HOME.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/env-deploy-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

pass=0 fail=0
check() {
    local label="$1"; shift
    if "$@"; then
        pass=$((pass + 1))
    else
        printf 'FAIL: %s\n' "$label" >&2
        fail=$((fail + 1))
    fi
}

local_home="$work/local"
remote_home="$work/remote"
stub_bin="$work/bin"
ssh_log="$work/ssh.log"
bootstrap_env_log="$work/bootstrap_env.log"
mkdir -p "$local_home/.config/env/clusters" "$local_home/.pi/agent" "$remote_home" "$stub_bin"

# Minimal git repo at $local_home/env with a local bare origin so git fetch works offline.
git init -q --bare "$work/origin.git"
git init -q -b main "$local_home/env"
git -C "$local_home/env" config user.name "Test"
git -C "$local_home/env" config user.email "test@example.com"
printf 'ok\n' > "$local_home/env/README"
git -C "$local_home/env" add README
git -C "$local_home/env" commit -q -m init
git -C "$local_home/env" remote add origin "$work/origin.git"
git -C "$local_home/env" push -q origin main

cat > "$local_home/.config/env/clusters/mycluster.sh" <<'EOF'
SSH_HOST=mycluster1
MACHINE=mycluster
PY_WD=/project/me/work
STORAGE_DIR=/project/me/storage
EOF

cat > "$local_home/.pi/agent/models.json" <<'EOF'
{
  "providers": {
    "example-hub": {
      "baseUrl": "https://api.example.invalid/v1",
      "api": "openai-completions",
      "apiKey": "!cat \"$HOME/.config/env/example_key\"",
      "models": [{"id": "example/model-1", "name": "Example 1"}]
    }
  }
}
EOF

cat > "$local_home/.pi/agent/settings.json" <<'EOF'
{
  "defaultProvider": "example-hub",
  "defaultModel": "example/model-1"
}
EOF

printf 'super-secret-value-123\n' > "$local_home/.config/env/example_key"
printf 'second-secret-456\n' > "$local_home/.config/env/other_key"

cat > "$local_home/.config/env/forward_files" <<'EOF'
# comment line

  .config/env/example_key
~/.config/env/other_key
./.config/env/example_key
.pi/agent/models.json
.config/env/missing_key
/etc/passwd
../escape
.config/env/../escape
EOF

# Stub ssh: accept control-master / BatchMode checks, run remote bash commands
# against $remote_home, and capture the final bootstrap call's ENV_* values.
cat > "$stub_bin/ssh" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$ssh_log"
# ControlMaster check or key_login_works probe
for arg in "\$@"; do
    case "\$arg" in
        check|true) exit 0 ;;
    esac
done
# Remote command is the last argument.
cmd="\${@: -1}"
case "\$cmd" in
    *bootstrap.sh*)
        printf '%s\n' "\$cmd" > "$bootstrap_env_log"
        exit 0
        ;;
esac
exec env HOME="$remote_home" bash -c "\$cmd"
EOF
chmod +x "$stub_bin/ssh"

# Stub gh so the host's real gh auth token is not touched.
cat > "$stub_bin/gh" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$stub_bin/gh"

out="$work/out.log"
err="$work/err.log"
HOME="$local_home" PATH="$stub_bin:$PATH" "$repo/bin/env-deploy" mycluster >"$out" 2>"$err"

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

check "models.json forwarded" cmp -s "$local_home/.pi/agent/models.json" "$remote_home/.pi/agent/models.json"
check "models.json is mode 600" [ "$(mode_of "$remote_home/.pi/agent/models.json")" = 600 ]
check "example_key forwarded" cmp -s "$local_home/.config/env/example_key" "$remote_home/.config/env/example_key"
check "example_key is mode 600" [ "$(mode_of "$remote_home/.config/env/example_key")" = 600 ]
check "other_key forwarded via ~/ prefix" cmp -s "$local_home/.config/env/other_key" "$remote_home/.config/env/other_key"
check "other_key is mode 600" [ "$(mode_of "$remote_home/.config/env/other_key")" = 600 ]
check "secrets never appear on ssh command line" bash -c "! grep -Fq 'super-secret-value-123' '$ssh_log' && ! grep -Fq 'second-secret-456' '$ssh_log'"
check "duplicate models.json forwarded once" [ "$(grep -c 'forwarding ~/.pi/agent/models.json' "$out")" = 1 ]
check "duplicate example_key forwarded once" [ "$(grep -c 'forwarding ~/.config/env/example_key' "$out")" = 1 ]
check "missing file warns" grep -Fq 'skipping missing ~/.config/env/missing_key' "$err"
check "absolute path rejected" grep -Fq 'ignoring invalid path /etc/passwd' "$err"
check "parent traversal rejected" grep -Fq 'ignoring invalid path ../escape' "$err"
check "embedded .. rejected" grep -Fq 'ignoring invalid path .config/env/../escape' "$err"
check "ENV_PI_DEFAULT_PROVIDER passed" grep -Fq 'ENV_PI_DEFAULT_PROVIDER=example-hub' "$bootstrap_env_log"
check "ENV_PI_DEFAULT_MODEL passed" grep -Fq 'ENV_PI_DEFAULT_MODEL=example/model-1' "$bootstrap_env_log"
check "ENV_TOOLS_ROOT forwarded (empty when unset)" grep -Fq "ENV_TOOLS_ROOT=''" "$bootstrap_env_log"

# --defaults --only omits -t and forwards the flags to bootstrap.sh.
: > "$ssh_log"
: > "$bootstrap_env_log"
HOME="$local_home" PATH="$stub_bin:$PATH" "$repo/bin/env-deploy" mycluster --defaults --only pi,skills >/dev/null 2>&1
check "--defaults omits -t on ssh" bash -c "! grep -qE '(^| )-t( |$)' '$ssh_log'"
check "--defaults --only forwarded" grep -Fq -- '_ --defaults --only pi\,skills' "$bootstrap_env_log"

# TOOLS_ROOT in cluster config is forwarded as ENV_TOOLS_ROOT, and remote_script
# clones directly into $TOOLS_ROOT/env with chmod 700 and a ~/env symlink.
remote_storage="$work/remote-storage"
remote_tools="$work/remote-custom-tools"
cat > "$local_home/.config/env/clusters/customtools.sh" <<EOF
SSH_HOST=custom1
MACHINE=custom
PY_WD=$remote_storage/work
STORAGE_DIR=$remote_storage
TOOLS_ROOT=$remote_tools
EOF

: > "$ssh_log"
: > "$bootstrap_env_log"
HOME="$local_home" PATH="$stub_bin:$PATH" "$repo/bin/env-deploy" customtools >/dev/null 2>&1
check "ENV_TOOLS_ROOT forwarded from cluster config" grep -Fq "ENV_TOOLS_ROOT=$remote_tools" "$bootstrap_env_log"

# Execute the captured remote_script against a fresh remote home (no ~/env yet)
# using a stub git that clones from our local bare origin and a stub bootstrap.sh.
fresh_remote="$work/fresh-remote"
fresh_bin="$work/fresh-bin"
mkdir -p "$fresh_remote" "$fresh_bin"
cat > "$local_home/env/bootstrap.sh" <<'EOF'
#!/bin/sh
printf 'ran-bootstrap:%s\n' "$0" > "$HOME/bootstrap.ran"
EOF
git -C "$local_home/env" add bootstrap.sh
git -C "$local_home/env" commit -q -m "add stub bootstrap"
git -C "$local_home/env" push -q origin main

real_git=$(command -v git)
git_clone_log="$work/git-clone.log"
cat > "$fresh_bin/git" <<EOF
#!/bin/sh
if [ "\$1" = clone ]; then
    printf '%s\n' "\$*" >> "$git_clone_log"
    exec "$real_git" clone "$work/origin.git" "\$3"
fi
exec "$real_git" "\$@"
EOF
chmod +x "$fresh_bin/git"

remote_cmd=$(cat "$bootstrap_env_log")
HOME="$fresh_remote" PATH="$fresh_bin:$PATH" bash -c "$remote_cmd" >/dev/null 2>&1
check "remote_script cloned into TOOLS_ROOT/env" [ -d "$remote_tools/env/.git" ]
check "remote_script set TOOLS_ROOT mode 700" [ "$(mode_of "$remote_tools")" = 700 ]
check "remote_script linked ~/env -> TOOLS_ROOT/env" [ "$(readlink "$fresh_remote/env")" = "$remote_tools/env" ]
check "remote_script executed bootstrap.sh" grep -Fq "ran-bootstrap:$fresh_remote/env/bootstrap.sh" "$fresh_remote/bootstrap.ran"

# Pre-existing TOOLS_ROOT/env/.git with missing ~/env: links without re-cloning.
relink_remote="$work/relink-remote"
mkdir -p "$relink_remote"
: > "$git_clone_log"
HOME="$relink_remote" PATH="$fresh_bin:$PATH" bash -c "$remote_cmd" >/dev/null 2>&1
check "remote_script links pre-existing TOOLS_ROOT/env without cloning" [ ! -s "$git_clone_log" ]
check "remote_script linked ~/env -> pre-existing TOOLS_ROOT/env" [ "$(readlink "$relink_remote/env")" = "$remote_tools/env" ]
check "remote_script ran bootstrap after relinking" grep -Fq "ran-bootstrap:$relink_remote/env/bootstrap.sh" "$relink_remote/bootstrap.ran"

# Existing real ~/env directory with no TOOLS_ROOT/env yet: stage-copy migrates
# before executing bootstrap.sh and cleans up .env.migrating.*.
migrate_remote="$work/migrate-remote"
migrate_tools="$work/migrate-tools"
mkdir -p "$migrate_remote"
cp -a "$local_home/env" "$migrate_remote/env"
cat > "$local_home/.config/env/clusters/migratetools.sh" <<EOF
SSH_HOST=migrate1
MACHINE=migrate
PY_WD=$remote_storage/work
STORAGE_DIR=$remote_storage
TOOLS_ROOT=$migrate_tools
EOF
: > "$bootstrap_env_log"
HOME="$local_home" PATH="$stub_bin:$PATH" "$repo/bin/env-deploy" migratetools >/dev/null 2>&1
migrate_cmd=$(cat "$bootstrap_env_log")
HOME="$migrate_remote" PATH="$fresh_bin:$PATH" bash -c "$migrate_cmd" >/dev/null 2>&1
check "remote_script migrated real ~/env to TOOLS_ROOT/env" [ -d "$migrate_tools/env/.git" ]
check "remote_script set migrated TOOLS_ROOT mode 700" [ "$(mode_of "$migrate_tools")" = 700 ]
check "remote_script linked migrated ~/env -> TOOLS_ROOT/env" [ "$(readlink "$migrate_remote/env")" = "$migrate_tools/env" ]
check "remote_script cleaned up .env.migrating.*" sh -c 'set -- "$1"/.env.migrating.*; [ ! -e "$1" ]' _ "$migrate_remote"
check "remote_script ran bootstrap after migration" grep -Fq "ran-bootstrap:$migrate_remote/env/bootstrap.sh" "$migrate_remote/bootstrap.ran"

printf 'env_deploy_test: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
