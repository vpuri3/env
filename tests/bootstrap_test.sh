#!/bin/bash
# Runs bootstrap.sh against throwaway home directories and checks the result.
# Uses $SHELL (bash or zsh) to choose which startup files are exercised.
#
#   SHELL=/bin/zsh tests/bootstrap_test.sh
#   SHELL=/bin/bash tests/bootstrap_test.sh
#   SHELL=/bin/bash tests/bootstrap_test.sh -q    only FAIL lines and the summary

set -euo pipefail

quiet=
case "${1:-}" in
    -q | --quiet) quiet=1 ;;
    "") ;;
    *)
        echo "usage: SHELL=/bin/bash|/bin/zsh $0 [-q]" >&2
        exit 2
        ;;
esac
started=$(date +%s)

repo=$(cd "$(dirname "$0")/.." && pwd -P)
shell_name=$(basename "$SHELL")
os=$(uname -s)

if [ "$os" = Linux ] && [ "$shell_name" = zsh ]; then
    # bootstrap refuses Linux + zsh; the bash run checks that refusal.
    echo "skipped: Linux + zsh is not supported (SHELL=/bin/bash $0 checks the refusal)"
    exit 0
fi

# Test homes live under the checkout, not /tmp: bootstrap rejects PY_WD on
# temporary storage.
work=$(mktemp -d "$repo/.bootstrap-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

failures=0
pass() { [ -n "$quiet" ] || printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; failures=$((failures + 1)); }
check() {
    local name="$1"
    shift
    if "$@"; then pass "$name"; else fail "$name"; fi
}

is_real_file() { [ -f "$1" ] && [ ! -L "$1" ]; }
is_exec_file() { [ -f "$1" ] && [ -x "$1" ]; }
is_absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
no_rc_files() { is_absent "$1/.bashrc" && is_absent "$1/.zshrc" && is_absent "$1/.bash_profile"; }

base_path="/usr/bin:/bin:/usr/sbin:/sbin"

# Every home gets its own ~/env: the checkout as it is (uncommitted and untracked files included),
# without its .git (tens of MB in a main checkout, a pointer file in a worktree) but in a fresh
# repository, so bootstrap sets up the remotes there. Copied once; homes get hard links to it
# (bootstrap and the checks never write a repo file in place), or a copy where cp -l is missing.
template="$work/env-template"
mkdir -p "$template"
(cd "$repo" && tar --exclude=./.git --exclude=./.worktrees --exclude=./worktrees --exclude='.bootstrap-test.*' --exclude=./bin/gh --exclude=./bin/glab -cf - .) | (cd "$template" && tar -xf -)
git init -q "$template"

new_home() {
    local home="$work/$1"
    mkdir -p "$home"
    if ! cp -al "$template" "$home/env" 2>/dev/null; then
        rm -rf "$home/env"
        mkdir -p "$home/env"
        (cd "$template" && tar -cf - .) | (cd "$home/env" && tar -xf -)
    fi
    printf '%s\n' "$home"
}

# run_in_home HOME [VAR=value ...] -- command...
run_in_home() {
    local home="$1"
    shift
    local vars=()
    while [ "$1" != "--" ]; do
        vars+=("$1")
        shift
    done
    shift
    env -i HOME="$home" PATH="$base_path" SHELL="$SHELL" USER="${USER:-runner}" TERM=dumb ENV_BOOTSTRAP_TEST=1 \
        ${vars[@]+"${vars[@]}"} "$@"
}

bootstrap() {
    local home="$1"
    shift
    run_in_home "$home" "$@" -- bash "$home/env/bootstrap.sh" --defaults --skip-installs </dev/null >/dev/null
}

rc_files() {
    if [ "$shell_name" = zsh ]; then
        printf '%s\n' .zshrc
    else
        printf '%s\n' .bashrc .bash_profile
    fi
}

snapshot() {
    local home="$1" f
    for f in $(rc_files) .gitconfig .ssh/config .config/env/local.sh; do
        printf '== %s\n' "$f"
        cat "$home/$f"
    done
}

interactive_probe() {
    local home="$1" cmd="$2"
    if [ "$shell_name" = zsh ]; then
        run_in_home "$home" -- zsh -i -c "$cmd" </dev/null 2>/dev/null
    else
        run_in_home "$home" -- bash -l -i -c "$cmd" </dev/null 2>/dev/null
    fi
}

noninteractive_probe() {
    local home="$1" cmd="$2"
    if [ "$shell_name" = zsh ]; then
        run_in_home "$home" -- zsh -c ". \"\$HOME/.zshrc\"; $cmd" </dev/null 2>&1
    else
        run_in_home "$home" -- bash -c ". \"\$HOME/.bashrc\"; $cmd" </dev/null 2>&1
    fi
}

[ -n "$quiet" ] || echo "# $os + $shell_name"

###
### personal machine: PY_WD inside $HOME
###
home=$(new_home personal)
printf 'set number\n' > "$home/.vimrc"
if [ "$shell_name" = bash ]; then
    # Like Ubuntu's /etc/skel/.bashrc: returns early when not interactive.
    printf '%s\n' 'case $- in *i*) ;; *) return;; esac' "alias ll='ls -alF'" > "$home/.bashrc"
fi
if [ "$os" = Darwin ]; then
    cursor_user="$home/Library/Application Support/Cursor/User"
else
    cursor_user="$home/.config/Cursor/User"
fi
mkdir -p "$cursor_user"
printf '{}\n' > "$cursor_user/settings.json"
mkdir -p "$home/.ssh"
printf 'Host mybox\n    ForwardAgent yes\n' > "$home/.ssh/config"
printf 'Host cl1\n    HostName cl-login-01.example.org\nHost cl*\n    ForwardAgent yes\n' > "$home/.ssh/config.local"
chmod 600 "$home/.ssh/config.local" # ssh ignores a group-writable one (umask 002)
# A skill link left by an older checkout (the skill was renamed); a foreign one stays.
mkdir -p "$home/.agents/skills" "$home/other-skill"
ln -s "$home/env/skills/leavemealone" "$home/.agents/skills/leavemealone"
ln -s "$home/other-skill" "$home/.agents/skills/other"
ln -s "$home/nowhere" "$home/.agents/skills/dangling-elsewhere"
check "bootstrap succeeds" bootstrap "$home"
first=$(snapshot "$home")
check "re-run succeeds" bootstrap "$home"
check "re-run changes nothing" [ "$first" = "$(snapshot "$home")" ]

for f in $(rc_files); do
    check "one managed block in $f" [ "$(grep -c '^# >>> env (managed' "$home/$f")" = 1 ]
done
check "existing ~/.vimrc backed up" [ -n "$(find "$home/.env-backup" -name .vimrc -type f)" ]
check "~/.vimrc linked into repo" [ "$(readlink "$home/.vimrc")" = "$home/env/vimrc" ]
check "existing Cursor settings backed up" [ -n "$(find "$home/.env-backup" -name settings.json -type f)" ]
check "Cursor settings linked into repo" [ "$(readlink "$cursor_user/settings.json")" = "$home/env/vscode_settings.json" ]
check "Cursor keybindings linked into repo" [ "$(readlink "$cursor_user/keybindings.json")" = "$home/env/vscode_keybindings.json" ]
check "pi keybindings linked into repo" [ "$(readlink "$home/.pi/agent/keybindings.json")" = "$home/env/pi/keybindings.json" ]
check "pi extensions linked into repo" [ "$(readlink "$home/.pi/agent/extensions")" = "$home/env/pi/extensions" ]
check "pi-fleet extension visible to pi" is_real_file "$home/.pi/agent/extensions/fleet/index.ts"
check "pi-fleet CLI executable in ~/bin" is_exec_file "$home/bin/pi-fleet"
check "pi deck attach executable in ~/bin" is_exec_file "$home/bin/pi-deck-attach"
# The deck's own tmux config loads (throwaway server, never the user's or the real deck's).
deck_conf_loads() {
    local sock="envtest-deck-$$" ok=1
    command -v tmux >/dev/null 2>&1 || return 0
    if tmux -L "$sock" -f "$1" new-session -d -s t 'sleep 30' 2>/dev/null &&
        [ "$(tmux -L "$sock" show -gv @deck_list_pct 2>/dev/null)" = 50 ] &&
        [ "$(tmux -L "$sock" show -gv @deck_list_height_pct 2>/dev/null)" = 40 ] &&
        [ "$(tmux -L "$sock" show -gv @deck_nvim_height_pct 2>/dev/null)" = 40 ]; then
        ok=0
    fi
    tmux -L "$sock" kill-server 2>/dev/null || true
    rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$sock"
    return "$ok"
}
check "pi deck tmux config loads" deck_conf_loads "$home/env/pi/deck.tmux.conf"
check "pi prompts linked into repo" [ "$(readlink "$home/.pi/agent/prompts")" = "$home/env/pi/prompts" ]
check "pi global AGENTS.md linked into repo" [ "$(readlink "$home/.pi/agent/AGENTS.md")" = "$home/env/pi/AGENTS.md" ]
check "scout agent matches repo" cmp -s "$home/env/pi/agents/scout.md" "$home/.pi/agent/subagent-manager/agents/scout.md"
check "coder-low agent matches repo" cmp -s "$home/env/pi/agents/coder-low.md" "$home/.pi/agent/subagent-manager/agents/coder-low.md"
check "coder-fast agent matches repo" cmp -s "$home/env/pi/agents/coder-fast.md" "$home/.pi/agent/subagent-manager/agents/coder-fast.md"
check "lane worktrees not copied into test homes" is_absent "$home/env/worktrees"
check "agent-lane executable in ~/bin" is_exec_file "$home/bin/agent-lane"
check "slurm-operator agent is a real file" is_real_file "$home/.pi/agent/subagent-manager/agents/slurm-operator.md"
check "slurm-operator agent matches repo" cmp -s "$home/env/pi/agents/slurm-operator.md" "$home/.pi/agent/subagent-manager/agents/slurm-operator.md"
check "pi settings.json is a real file" is_real_file "$home/.pi/agent/settings.json"
if [ "$(uname -s)" = Linux ]; then
    check "pi theme pinned to dark on Linux" grep -Fq '"theme": "dark"' "$home/.pi/agent/settings.json"
else
    check "pi theme left alone off Linux" sh -c '! grep -Fq "\"theme\"" "$1"' _ "$home/.pi/agent/settings.json"
fi
check "env-deploy skill linked into repo" [ "$(readlink "$home/.agents/skills/env-deploy")" = "$home/env/skills/env-deploy" ]
check "slurm-jobs skill linked into repo" [ "$(readlink "$home/.agents/skills/slurm-jobs")" = "$home/env/skills/slurm-jobs" ]
check "env-add-cluster skill linked into repo" [ "$(readlink "$home/.agents/skills/env-add-cluster")" = "$home/env/skills/env-add-cluster" ]
check "run-autonomously skill linked into repo" [ "$(readlink "$home/.agents/skills/run-autonomously")" = "$home/env/skills/run-autonomously" ]
check "stale leavemealone skill link removed" is_absent "$home/.agents/skills/leavemealone"
check "foreign skill links kept" sh -c '[ -L "$1" ] && [ -L "$2" ]' _ "$home/.agents/skills/other" "$home/.agents/skills/dangling-elsewhere"
check "no VS Code settings created when VS Code is absent" is_absent "$(dirname "$(dirname "$cursor_user")")/Code"
check "~/.gitconfig is a real file" is_real_file "$home/.gitconfig"
check "~/.ssh/config is a real file" is_real_file "$home/.ssh/config"
check "PY_WD recorded" grep -Fqx "export PY_WD='$home/python'" "$home/.config/env/local.sh"
check "no CACHE_ROOT when PY_WD is in home" bash -c "! grep -q CACHE_ROOT '$home/.config/env/local.sh'"
check "no TOOLS_ROOT when PY_WD is in home" bash -c "! grep -q TOOLS_ROOT '$home/.config/env/local.sh'"
check "~/env stays a real directory when STORAGE_DIR is unset" sh -c '[ -d "$1" ] && [ ! -L "$1" ]' _ "$home/env"
check "no ~/.pi/agent/skills symlink when STORAGE_DIR is unset" is_absent "$home/.pi/agent/skills"
out=$(noninteractive_probe "$home" 'printf "%s|%s|%s|%s|%s|%s|%s" "${TOOLS_ROOT:-}" "${PI_CODING_AGENT_DIR:-}" "${PI_FLEET_NODE:-}" "${PI_FLEET_BIN:-}" "${PI_FLEET_DECK_CONF:-}" "${PI_FLEET_CACHE_DIR:-}" "${PI_FLEET_STATE_DIR:-}"')
check "TOOLS_ROOT and PI_* vars unset when STORAGE_DIR is unset" [ "$out" = "||||||" ]

prompt_var=PS1
[ "$shell_name" = zsh ] && prompt_var=PROMPT
probe=$(interactive_probe "$home" "alias tmls >/dev/null && printf '%s' \"\$$prompt_var\"") || probe=""
check "interactive shell has aliases and prompt" [ -n "$probe" ]
if [ "$shell_name" = zsh ]; then
    check "zsh prompt uses zsh escapes" bash -c "case '$probe' in *%F*) exit 0;; esac; exit 1"
    keymap=$(run_in_home "$home" EDITOR=vi -- zsh -i -c 'bindkey "^R"' </dev/null 2>/dev/null) || keymap=""
    check "zsh keeps emacs keys when started with EDITOR=vi (tmux)" [ "$keymap" = '"^R" history-incremental-search-backward' ]
fi

out=$(noninteractive_probe "$home" 'printf "%s" "$PY_WD"')
check "non-interactive shell is silent and has PY_WD" [ "$out" = "$home/python" ]
out=$(noninteractive_probe "$home" 'alias tmls 2>/dev/null || printf none')
check "non-interactive shell has no aliases" [ "$out" = none ]
if [ "$shell_name" = bash ]; then
    check "one early block in .bashrc" [ "$(grep -c '^# >>> env:early' "$home/.bashrc")" = 1 ]
    out=$(interactive_probe "$home" 'alias ll')
    check "our ll wins over the distribution's" [ "${out#*=}" != "'ls -alF'" ]
fi

check "shared gitconfig included" [ -n "$(run_in_home "$home" -- git config --get alias.alog)" ]
check "git identity left unset under --defaults" bash -c "! env -i HOME='$home' PATH='$base_path' git config --get user.email"

ssh_opt() { run_in_home "$home" -- ssh -G -F "$home/.ssh/config" "$1" 2>/dev/null | awk -v k="$2" '$1 == k { print $2 }'; }
check "agent forwarded to own cluster account" [ "$(ssh_opt eagle forwardagent)" = yes ]
check "no agent forwarding to unknown hosts" [ "$(ssh_opt example.org forwardagent)" = no ]
check "machine's own host settings beat the defaults" [ "$(ssh_opt mybox forwardagent)" = yes ]
check "hosts from ~/.ssh/config.local apply" [ "$(ssh_opt cl1 hostname)" = cl-login-01.example.org ]
check "wildcards from ~/.ssh/config.local apply" [ "$(ssh_opt cl1 forwardagent)" = yes ]
first_directive=$(awk '!/^[[:space:]]*(#|$)/ { print $1; exit }' "$home/.ssh/config")
check "host includes are top-level (visible to Cursor)" [ "$first_directive" = Include ]

check "fetch over https" [ "$(cd "$home/env" && git config --get remote.origin.url)" = https://github.com/vpuri3/env.git ]
check "push over ssh" [ "$(cd "$home/env" && git config --get remote.origin.pushurl)" = git@github.com:vpuri3/env.git ]

###
### cluster: PY_WD on project space outside $HOME
###
home=$(new_home cluster-home)
project="$work/project/vpuri"
check "bootstrap with PY_WD outside home" bootstrap "$home" PY_WD="$project"
check "CACHE_ROOT follows PY_WD" grep -Fqx "CACHE_ROOT='$project/cache'" "$home/.config/env/local.sh"
mode=$(stat -c %a "$project/cache" 2>/dev/null || stat -f %Lp "$project/cache")
check "cache dir is private (700)" [ "$mode" = 700 ]
out=$(noninteractive_probe "$home" 'printf "%s|%s|%s" "$XDG_CACHE_HOME" "$TRITON_CACHE_DIR" "$HF_TOKEN_PATH"')
check "cache vars exported, HF token kept in home" [ "$out" = "$project/cache|$project/cache/triton|$home/.config/huggingface/token" ]
check "UV_LINK_MODE unset on one filesystem" bash -c "! grep -q UV_LINK_MODE '$home/.config/env/local.sh'"

if [ "$os" = Linux ] && [ -d /dev/shm ]; then
    home=$(new_home split-fs)
    check "bootstrap with cache on another filesystem" \
        bootstrap "$home" PY_WD="$work/project2" ENV_CACHE_ROOT="/dev/shm/env-test-$$"
    check "UV_LINK_MODE=copy across filesystems" grep -Fqx "export UV_LINK_MODE='copy'" "$home/.config/env/local.sh"
    rm -rf "/dev/shm/env-test-$$"
fi

###
### cluster set up by env-deploy: values passed in as ENV_*
###
home=$(new_home deployed)
storage="$work/fsw/users/vpuri"
mkdir -p "$home/.cursor-server/bin"
printf 'x\n' > "$home/.cursor-server/bin/server"
check "bootstrap with env-deploy values" bootstrap "$home" ENV_MACHINE=dfw ENV_PY_WD="$work/fsw/projects/vpuri" ENV_STORAGE_DIR="$storage"
check "MACHINE from env-deploy" grep -Fqx "MACHINE='dfw'" "$home/.config/env/local.sh"
check "PY_WD from env-deploy" grep -Fqx "export PY_WD='$work/fsw/projects/vpuri'" "$home/.config/env/local.sh"
check "STORAGE_DIR recorded" grep -Fqx "export STORAGE_DIR='$storage'" "$home/.config/env/local.sh"
check "CACHE_ROOT under STORAGE_DIR" grep -Fqx "CACHE_ROOT='$storage/cache'" "$home/.config/env/local.sh"
check "TOOLS_ROOT under STORAGE_DIR" grep -Fqx "TOOLS_ROOT='$storage/.local'" "$home/.config/env/local.sh"
mode=$(stat -c %a "$storage/.local" 2>/dev/null || stat -f %Lp "$storage/.local")
check "TOOLS_ROOT dir is private (700)" [ "$mode" = 700 ]
mode=$(stat -c %a "$storage/.local/pi-agent" 2>/dev/null || stat -f %Lp "$storage/.local/pi-agent")
check "pi-agent dir is private (700)" [ "$mode" = 700 ]
check "TOOLS_ROOT subdirs created" sh -c '[ -d "$1/bin" ] && [ -d "$1/pi-agent" ] && [ -d "$1/cache/pi-fleet" ] && [ -d "$1/state/pi-fleet" ]' _ "$storage/.local"
check "~/env relocated to TOOLS_ROOT/env" [ "$(readlink "$home/env")" = "$storage/.local/env" ]
check "TOOLS_ROOT/env is a real directory" sh -c '[ -d "$1" ] && [ ! -L "$1" ] && [ -f "$1/bootstrap.sh" ]' _ "$storage/.local/env"
check "pi keybindings linked into TOOLS_ROOT/pi-agent" [ "$(readlink "$storage/.local/pi-agent/keybindings.json")" = "$storage/.local/env/pi/keybindings.json" ]
check "pi skills linked into TOOLS_ROOT/pi-agent" [ "$(readlink "$storage/.local/pi-agent/skills")" = "$storage/.local/env/skills" ]
out=$(noninteractive_probe "$home" 'printf "%s" "$XDG_CACHE_HOME"')
check "caches exported under STORAGE_DIR" [ "$out" = "$storage/cache" ]
out=$(noninteractive_probe "$home" 'printf "%s|%s|%s|%s|%s|%s|%s" "$TOOLS_ROOT" "$PI_CODING_AGENT_DIR" "$PI_FLEET_NODE" "$PI_FLEET_BIN" "$PI_FLEET_DECK_CONF" "$PI_FLEET_CACHE_DIR" "$PI_FLEET_STATE_DIR"')
check "vars.sh exports TOOLS_ROOT and PI_* vars" [ "$out" = "$storage/.local|$storage/.local/pi-agent|$storage/.local/bin/node|$storage/.local/env/bin/pi-fleet|$storage/.local/env/pi/deck.tmux.conf|$storage/.local/cache/pi-fleet|$storage/.local/state/pi-fleet" ]
out=$(noninteractive_probe "$home" 'printf "%s" "$PATH"')
check "PATH order puts TOOLS_ROOT/bin then TOOLS_ROOT/env/bin ahead of ~/.local/bin and ~/bin" bash -c 'case "$1" in "$2/bin:$2/env/bin:$3/.local/bin:$3/bin:"*) exit 0;; esac; exit 1' _ "$out" "$storage/.local" "$home"
check "~/.cursor-server moved to STORAGE_DIR" [ "$(readlink "$home/.cursor-server")" = "$storage/.cursor-server" ]
check "~/.cursor-server contents kept" [ -f "$storage/.cursor-server/bin/server" ]
check "~/.vscode-server kept in STORAGE_DIR" [ "$(readlink "$home/.vscode-server")" = "$storage/.vscode-server" ]
mode=$(stat -c %a "$storage/.cursor-server" 2>/dev/null || stat -f %Lp "$storage/.cursor-server")
check "relocated editor servers are private (700)" [ "$mode" = 700 ]
out=$(interactive_probe "$home" 'cds >/dev/null; pwd')
check "cds goes to STORAGE_DIR" [ "$out" = "$storage" ]
if [ "$shell_name" = zsh ]; then rc=.zshrc; else rc=.bashrc; fi
out=$(run_in_home "$home" SLURM_JOB_ID=1 -- "$shell_name" -c ". \"\$HOME/$rc\"; printf '%s' \"\$MACHINE\"" </dev/null 2>/dev/null)
check "prompt names the node inside a Slurm job" [ "$out" = "dfw:$(hostname -s)" ]
check "re-run with new env-deploy PY_WD" bootstrap "$home" ENV_MACHINE=dfw ENV_PY_WD="$work/fsw/projects2/vpuri" ENV_STORAGE_DIR="$storage"
check "env-deploy PY_WD replaces the saved one" grep -Fqx "export PY_WD='$work/fsw/projects2/vpuri'" "$home/.config/env/local.sh"
check "re-run keeps ~/env symlink to TOOLS_ROOT/env" [ "$(readlink "$home/env")" = "$storage/.local/env" ]

###
### TOOLS_ROOT override and relocate_pi_agent
###
home=$(new_home tools-custom)
storage="$work/fsw-custom/users/vpuri"
tools_custom="$work/fsw-custom/tools"
mkdir -p "$home/.pi/agent/sessions/proj" "$tools_custom/pi-agent/sessions/proj"
printf '{"token":"a1"}\n' > "$home/.pi/agent/auth.json"
printf '{"v":1}\n' > "$home/.pi/agent/models.json"
printf '{"custom":true}\n' > "$home/.pi/agent/settings.json"
printf 'old-s1\n' > "$home/.pi/agent/sessions/proj/s1.jsonl"
printf 'old-s2\n' > "$home/.pi/agent/sessions/proj/s2.jsonl"
printf 'keep-s1\n' > "$tools_custom/pi-agent/sessions/proj/s1.jsonl"
check "bootstrap with ENV_TOOLS_ROOT override" bootstrap "$home" ENV_PY_WD="$storage" ENV_STORAGE_DIR="$storage" ENV_TOOLS_ROOT="$tools_custom"
check "ENV_TOOLS_ROOT recorded" grep -Fqx "ENV_TOOLS_ROOT='$tools_custom'" "$home/.config/env/local.sh"
check "TOOLS_ROOT uses ENV_TOOLS_ROOT" grep -Fqx "TOOLS_ROOT='$tools_custom'" "$home/.config/env/local.sh"
check "~/env relocated to custom TOOLS_ROOT/env" [ "$(readlink "$home/env")" = "$tools_custom/env" ]
check "no migrating dir left behind after relocate_env_repo" sh -c 'set -- "$1"/.env.migrating.*; [ ! -e "$1" ]' _ "$home"
check "auth.json synced to pi-agent" cmp -s "$home/.pi/agent/auth.json" "$tools_custom/pi-agent/auth.json"
mode=$(stat -c %a "$tools_custom/pi-agent/auth.json" 2>/dev/null || stat -f %Lp "$tools_custom/pi-agent/auth.json")
check "auth.json is mode 600" [ "$mode" = 600 ]
check "models.json synced to pi-agent" cmp -s "$home/.pi/agent/models.json" "$tools_custom/pi-agent/models.json"
mode=$(stat -c %a "$tools_custom/pi-agent/models.json" 2>/dev/null || stat -f %Lp "$tools_custom/pi-agent/models.json")
check "models.json is mode 600" [ "$mode" = 600 ]
check "settings.json copied to pi-agent" grep -Fq '"custom":true' "$tools_custom/pi-agent/settings.json"
check "missing session copied to pi-agent" cmp -s "$home/.pi/agent/sessions/proj/s2.jsonl" "$tools_custom/pi-agent/sessions/proj/s2.jsonl"
check "existing session in pi-agent not clobbered" grep -Fqx "keep-s1" "$tools_custom/pi-agent/sessions/proj/s1.jsonl"

# Newer models.json in ~/.pi/agent (e.g. forwarded by env-deploy) syncs via --only pi,
# while settings.json in pi-agent is not overwritten.
printf '{"v":2}\n' > "$home/.pi/agent/models.json"
touch -t 203001010000 "$home/.pi/agent/models.json"
printf '{"custom":false}\n' > "$home/.pi/agent/settings.json"
check "--only pi syncs newer models.json into TOOLS_ROOT/pi-agent" \
    run_in_home "$home" -- bash "$home/env/bootstrap.sh" --defaults --only pi </dev/null >/dev/null
check "newer models.json synced" grep -Fq '{"v":2}' "$tools_custom/pi-agent/models.json"
mode=$(stat -c %a "$tools_custom/pi-agent/models.json" 2>/dev/null || stat -f %Lp "$tools_custom/pi-agent/models.json")
check "re-synced models.json is mode 600" [ "$mode" = 600 ]
check "existing settings.json not overwritten" grep -Fq '"custom":true' "$tools_custom/pi-agent/settings.json"

# install_pi_packages must install packages when $PI_AGENT_DIR/npm/node_modules is
# absent (e.g. migrated settings.json), and skip already-listed ones once present.
cat > "$tools_custom/bin/pi" <<'STUB'
#!/bin/sh
case "$1" in
    list)
        while IFS= read -r spec || [ -n "$spec" ]; do
            case "$spec" in ''|'#'*) continue ;; esac
            printf '  %s\n' "$spec"
        done < "$HOME/env/pi/packages.txt"
        ;;
    install)
        printf '%s|%s\n' "$PI_CODING_AGENT_DIR" "$2" >> "$HOME/pi-install.log"
        ;;
esac
STUB
chmod +x "$tools_custom/bin/pi"
check "--only install-pi installs packages when npm/node_modules is absent" \
    run_in_home "$home" -- bash "$home/env/bootstrap.sh" --defaults --only install-pi </dev/null >/dev/null
first_pkg=$(awk 'NF && $0 !~ /^#/ { print; exit }' "$home/env/pi/packages.txt")
check "pi install ran with PI_CODING_AGENT_DIR for packages.txt" grep -Fqx "$tools_custom/pi-agent|$first_pkg" "$home/pi-install.log"
rm -f "$home/pi-install.log"
mkdir -p "$tools_custom/pi-agent/npm/node_modules"
check "--only install-pi skips listed packages once npm/node_modules exists" \
    run_in_home "$home" -- bash "$home/env/bootstrap.sh" --defaults --only install-pi </dev/null >/dev/null
check "pi install not called when packages are already installed" is_absent "$home/pi-install.log"

home=$(new_home tools-rel-bad)
check "rejects relative ENV_TOOLS_ROOT" bash -c "! env -i HOME='$home' PATH='$base_path' SHELL='$SHELL' ENV_BOOTSTRAP_TEST=1 ENV_PY_WD='$work/fsw-bad' ENV_STORAGE_DIR='$work/fsw-bad' ENV_TOOLS_ROOT='rel/tools' bash '$home/env/bootstrap.sh' --defaults --skip-installs </dev/null >/dev/null 2>&1"

machine_in() {
    run_in_home "$1" -- "$shell_name" -c ". \"\$HOME/$rc\"; printf '%s' \"\$MACHINE\"" </dev/null 2>/dev/null
}
home=$(new_home named-nodes)
check "bootstrap with node names" bootstrap "$home" ENV_MACHINE=dfw ENV_MACHINE_NAMES="other-01=dfw1 $(hostname -s)=dfw2" ENV_PY_WD="$work/fsw-named/vpuri" ENV_STORAGE_DIR="$work/fsw-named/vpuri"
check "node names recorded" grep -Fqx "MACHINE_NAMES='other-01=dfw1 $(hostname -s)=dfw2'" "$home/.config/env/local.sh"
check "listed node shows its ssh alias" [ "$(machine_in "$home")" = dfw2 ]
home=$(new_home unnamed-node)
check "bootstrap with names for other nodes" bootstrap "$home" ENV_MACHINE=dfw ENV_MACHINE_NAMES="other-01=dfw1 x$(hostname -s)=dfw9" ENV_PY_WD="$work/fsw-unnamed/vpuri" ENV_STORAGE_DIR="$work/fsw-unnamed/vpuri"
check "unlisted node shows cluster:node" [ "$(machine_in "$home")" = "dfw:$(hostname -s)" ]

###
### earlier layout: editor servers under $STORAGE_DIR/home
###
home=$(new_home old-layout)
storage="$work/fsw-old/users/vpuri"
mkdir -p "$storage/home/.cursor-server/bin" "$storage/home/.vscode-server"
printf 'x\n' > "$storage/home/.cursor-server/bin/server"
ln -s "$storage/home/.cursor-server" "$home/.cursor-server"
ln -s "$storage/home/.vscode-server" "$home/.vscode-server"
check "bootstrap migrates the old layout" bootstrap "$home" ENV_PY_WD="$storage" ENV_STORAGE_DIR="$storage"
check "editor server moved to the top of STORAGE_DIR" [ "$(readlink "$home/.cursor-server")" = "$storage/.cursor-server" ]
check "editor server contents kept" [ -f "$storage/.cursor-server/bin/server" ]
check "empty home/ removed" is_absent "$storage/home"

# env-deploy's identity defaults fill in an unset identity, never replace one.
gid_home=$(new_home git-identity)
bootstrap "$gid_home" ENV_GIT_NAME="Test Name" ENV_GIT_EMAIL=test@example.com
check "ENV_GIT_NAME fills an unset user.name" [ "$(run_in_home "$gid_home" -- git config --global --get user.name)" = "Test Name" ]
check "ENV_GIT_EMAIL fills an unset user.email" [ "$(run_in_home "$gid_home" -- git config --global --get user.email)" = test@example.com ]
run_in_home "$gid_home" -- git config --global user.email mine@example.com
bootstrap "$gid_home" ENV_GIT_NAME="Other" ENV_GIT_EMAIL=other@example.com
check "existing user.email is kept" [ "$(run_in_home "$gid_home" -- git config --global --get user.email)" = mine@example.com ]
check "existing user.name is kept" [ "$(run_in_home "$gid_home" -- git config --global --get user.name)" = "Test Name" ]

# env-deploy's pi default model overrides settings.json; standalone bootstrap leaves it alone.
pi_home=$(new_home pi-default-model)
check "bootstrap applies ENV_PI_DEFAULT_PROVIDER/MODEL" bootstrap "$pi_home" ENV_PI_DEFAULT_PROVIDER=custom-hub ENV_PI_DEFAULT_MODEL=vendor/model-x
check "defaultProvider updated" grep -Fq '"defaultProvider": "custom-hub"' "$pi_home/.pi/agent/settings.json"
check "defaultModel updated" grep -Fq '"defaultModel": "vendor/model-x"' "$pi_home/.pi/agent/settings.json"
check "re-run without ENV_PI_DEFAULT_* keeps model" bootstrap "$pi_home"
check "defaultProvider preserved" grep -Fq '"defaultProvider": "custom-hub"' "$pi_home/.pi/agent/settings.json"
check "defaultModel preserved" grep -Fq '"defaultModel": "vendor/model-x"' "$pi_home/.pi/agent/settings.json"
check "re-run with new ENV_PI_DEFAULT_* updates model" bootstrap "$pi_home" ENV_PI_DEFAULT_PROVIDER=other-hub ENV_PI_DEFAULT_MODEL=vendor/model-y
check "defaultModel replaced" grep -Fq '"defaultModel": "vendor/model-y"' "$pi_home/.pi/agent/settings.json"

###
### --only: just the named steps
###
home=$(new_home only)
check "--only pi,skills succeeds" bash -c "env -i HOME='$home' PATH='$base_path' SHELL='$SHELL' ENV_BOOTSTRAP_TEST=1 bash '$home/env/bootstrap.sh' --defaults --only pi,skills </dev/null >/dev/null"
check "--only links pi keybindings" [ "$(readlink "$home/.pi/agent/keybindings.json")" = "$home/env/pi/keybindings.json" ]
check "--only links skills" [ "$(readlink "$home/.agents/skills/env-deploy")" = "$home/env/skills/env-deploy" ]
check "--only writes no local.sh" [ ! -e "$home/.config/env/local.sh" ]
check "--only touches no rc files" no_rc_files "$home"
check "--only touches no gitconfig" [ ! -e "$home/.gitconfig" ]
home=$(new_home only-bad)
check "--only rejects an unknown step" bash -c "! env -i HOME='$home' PATH='$base_path' SHELL='$SHELL' bash '$home/env/bootstrap.sh' --defaults --only pi,nope </dev/null >/dev/null 2>&1"
check "--only rejects an empty list" bash -c "! env -i HOME='$home' PATH='$base_path' SHELL='$SHELL' bash '$home/env/bootstrap.sh' --defaults --only '' </dev/null >/dev/null 2>&1"
check "--only with an unknown step runs nothing" is_absent "$home/.pi"

# install-gh with a stub gh on PATH and GitHub out of reach: no download, and
# the token file reaches `gh auth login` on stdin, never on its command line.
home=$(new_home only-gh)
mkdir -p "$home/stub" "$home/.config/env"
cat > "$home/stub/gh" << 'STUB'
#!/bin/sh
case "$1" in
    --version) echo "gh version 99.0.0 (stub)" ;;
    auth)
        case "$2" in
            status) [ -f "$HOME/gh-stub.loggedin" ] ;;
            login) echo "login $*" >> "$HOME/gh-stub.log"; cat > "$HOME/gh-stub.stdin"; touch "$HOME/gh-stub.loggedin" ;;
        esac ;;
    config) echo "config $*" >> "$HOME/gh-stub.log" ;;
esac
STUB
chmod +x "$home/stub/gh"
printf 'dummy-token-123\n' > "$home/.config/env/gh_token"
gh_only() {
    run_in_home "$home" PATH="$home/stub:$base_path" https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 -- \
        bash "$home/env/bootstrap.sh" --defaults --only install-gh </dev/null >/dev/null 2>&1
}
check "--only install-gh succeeds offline" gh_only
check "install-gh downloads nothing when gh is on PATH" is_absent "$home/env/bin/gh"
check "install-gh logs in with the token file on stdin" grep -Fqx dummy-token-123 "$home/gh-stub.stdin"
check "install-gh keeps the token off the command line" sh -c '! grep -q dummy-token "$1"' _ "$home/gh-stub.log"
check "install-gh sets the ssh git protocol" grep -Fq "config set -h github.com git_protocol ssh" "$home/gh-stub.log"
mode=$(stat -c %a "$home/.config/env/gh_token" 2>/dev/null || stat -f %Lp "$home/.config/env/gh_token")
check "gh token file is private (600)" [ "$mode" = 600 ]
rm "$home/gh-stub.log"
check "install-gh re-run succeeds" gh_only
check "install-gh re-run leaves a stored login alone" is_absent "$home/gh-stub.log"

# install-glab with a stub glab on PATH and GitLab out of reach: no download,
# and each host's token reaches `glab auth login` on stdin, never on its
# command line.
home=$(new_home only-glab)
mkdir -p "$home/stub" "$home/.config/env"
cat > "$home/stub/glab" << 'STUB'
#!/bin/sh
case "$1" in
    --version) echo "glab 99.0.0 (stub)" ;;
    auth)
        case "$2" in
            status) [ -f "$HOME/glab-stub.loggedin" ] ;;
            login) echo "login $*" >> "$HOME/glab-stub.log"; cat > "$HOME/glab-stub.stdin"; touch "$HOME/glab-stub.loggedin" ;;
        esac ;;
esac
STUB
chmod +x "$home/stub/glab"
printf 'gitlab.example.com\tdummy-glab-token-456\n' > "$home/.config/env/glab_tokens"
glab_only() {
    run_in_home "$home" PATH="$home/stub:$base_path" https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 -- \
        bash "$home/env/bootstrap.sh" --defaults --only install-glab </dev/null >/dev/null 2>&1
}
check "--only install-glab succeeds offline" glab_only
check "install-glab downloads nothing when glab is on PATH" is_absent "$home/env/bin/glab"
check "install-glab logs in with the token file on stdin" grep -Fqx dummy-glab-token-456 "$home/glab-stub.stdin"
check "install-glab keeps the token off the command line" sh -c '! grep -q dummy-glab-token "$1"' _ "$home/glab-stub.log"
check "install-glab targets the host from glab_tokens" grep -Fq -- "--hostname gitlab.example.com" "$home/glab-stub.log"
check "install-glab sets the ssh git protocol" grep -Fq -- "--git-protocol ssh" "$home/glab-stub.log"
mode=$(stat -c %a "$home/.config/env/glab_tokens" 2>/dev/null || stat -f %Lp "$home/.config/env/glab_tokens")
check "glab token file is private (600)" [ "$mode" = 600 ]
rm "$home/glab-stub.log"
check "install-glab re-run succeeds" glab_only
check "install-glab re-run leaves a stored login alone" is_absent "$home/glab-stub.log"

# render step: installs the launchd plist on Darwin, no-op on Linux.
home=$(new_home only-render)
render_out=$(run_in_home "$home" -- bash "$home/env/bootstrap.sh" --defaults --only render </dev/null 2>&1)
render_rc=$?
check "--only render succeeds" [ "$render_rc" = 0 ]
plist="$home/Library/LaunchAgents/com.github.env.render-watch.plist"
if [ "$os" = Darwin ]; then
    check "render step writes launchd plist on Darwin" is_real_file "$plist"
    check "render plist points to bin/render-watch" grep -Fq "<string>$home/env/bin/render-watch</string>" "$plist"
    if command -v plutil >/dev/null 2>&1; then
        check "render plist passes plutil -lint" plutil -lint "$plist" >/dev/null
    elif command -v python3 >/dev/null 2>&1; then
        check "render plist is well-formed XML" python3 -c "import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])" "$plist"
    fi
    before_plist=$(cat "$plist")
    check "--only render re-run succeeds" run_in_home "$home" -- bash "$home/env/bootstrap.sh" --defaults --only render </dev/null >/dev/null
    check "render plist is idempotent" [ "$(cat "$plist")" = "$before_plist" ]
else
    check "render step prints skip info on Linux" grep -qi "macOS" <<< "$render_out"
    check "render step creates no plist on Linux" is_absent "$plist"
fi

###
### refusals: nothing may be written
###
home=$(new_home tmp-py-wd)
check "refuses PY_WD on temp storage" bash -c "! env -i HOME='$home' PATH='$base_path' SHELL='$SHELL' PY_WD=/tmp/env-test-py bash '$home/env/bootstrap.sh' --defaults --skip-installs </dev/null >/dev/null 2>&1"
check "no local.sh after refusal" [ ! -e "$home/.config/env/local.sh" ]

home=$(new_home in-job)
check "refuses to run inside a batch job" bash -c "! env -i HOME='$home' PATH='$base_path' SHELL='$SHELL' SLURM_JOB_ID=1 bash '$home/env/bootstrap.sh' --defaults </dev/null >/dev/null 2>&1"
check "no rc files after job refusal" no_rc_files "$home"

home=$(new_home no-tty)
check "refuses without a terminal unless --defaults" bash -c "! env -i HOME='$home' PATH='$base_path' SHELL='$SHELL' bash '$home/env/bootstrap.sh' --skip-installs </dev/null >/dev/null 2>&1"

if [ "$os" = Linux ]; then
    home=$(new_home linux-zsh)
    check "refuses linux + zsh" bash -c "! env -i HOME='$home' PATH='$base_path' SHELL=/bin/zsh bash '$home/env/bootstrap.sh' --defaults </dev/null >/dev/null 2>&1"
    check "no rc files after linux + zsh refusal" no_rc_files "$home"
    if command -v zsh >/dev/null 2>&1; then
        out=$(run_in_home "$home" -- zsh -c ". \"\$HOME/env/shellrc\"; print alive" 2>/dev/null)
        check "shellrc under linux zsh warns and returns instead of exiting" [ "$out" = alive ]
    fi
fi

###
### migration from the previous bootstrap (bash only)
###
if [ "$shell_name" = bash ]; then
    home=$(new_home legacy)
    cat > "$home/.bash_profile" << EOF
# https://github.com/vpuri3/env/bootstrap.sh
[ -f \$HOME/.bashrc ] && source \$HOME/.bashrc
# Python
export PY_WD=$home/legacy-python
alias cdp='cd \$PY_WD; s'
# General environment variables
source \$HOME/env/bash_vars
source \$HOME/env/bash_alias
EOF
    ln -s "$home/env/gitconfig" "$home/.gitconfig"
    ln -s "$home/env/condarc" "$home/.condarc"
    check "bootstrap migrates legacy setup" bootstrap "$home"
    check "legacy PY_WD carried over" grep -Fqx "export PY_WD='$home/legacy-python'" "$home/.config/env/local.sh"
    check "legacy source lines removed" bash -c "! grep -q 'env/bash_vars' '$home/.bash_profile'"
    check "~/.bashrc loaded once from ~/.bash_profile" [ "$(grep -c '\.bashrc' "$home/.bash_profile")" = 1 ]
    check "legacy ~/.gitconfig link replaced by a real file" is_real_file "$home/.gitconfig"
    check "dangling legacy ~/.condarc removed" is_absent "$home/.condarc"
fi

elapsed="$(($(date +%s) - started)) s"
[ -n "$quiet" ] || echo
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed ($os + $shell_name, $elapsed)"
    exit 1
fi
echo "all checks passed ($os + $shell_name, $elapsed)"
