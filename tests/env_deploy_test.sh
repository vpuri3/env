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

# --defaults --only omits -t and forwards the flags to bootstrap.sh.
: > "$ssh_log"
: > "$bootstrap_env_log"
HOME="$local_home" PATH="$stub_bin:$PATH" "$repo/bin/env-deploy" mycluster --defaults --only pi,skills >/dev/null 2>&1
check "--defaults omits -t on ssh" bash -c "! grep -qE '(^| )-t( |$)' '$ssh_log'"
check "--defaults --only forwarded" grep -Fq -- '_ --defaults --only pi\,skills' "$bootstrap_env_log"

printf 'env_deploy_test: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
