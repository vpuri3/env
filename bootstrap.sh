#!/bin/bash
# Machine bootstrap for ~/env. Supported: macOS bash, macOS zsh, Linux bash.
#
# Writes only under $HOME and the chosen PY_WD. Never uses system package
# managers or root, and leaves any existing Homebrew alone, so it is safe on
# company-managed machines and shared clusters. Safe to re-run.

if [ -z "${BASH_VERSION:-}" ]; then
    printf '%s\n' "bootstrap.sh must be run with bash." >&2
    exit 1
fi

set -eo pipefail

ENV_REPO_DIR="$HOME/env"
ENV_REPO_HTTPS="https://github.com/vpuri3/env.git"
ENV_REPO_SSH="git@github.com:vpuri3/env.git"
LOCAL_CONFIG="$HOME/.config/env/local.sh"
LEGACY_HEADER="# https://github.com/vpuri3/env/bootstrap.sh"

# Pinned so every machine runs the same editor; bump and re-run to upgrade.
NVIM_VERSION="v0.12.6"
NVIM_MIN_MINOR=12
TREE_SITTER_VERSION="v0.27.2"

ASSUME_DEFAULTS=0
SKIP_INSTALLS=0
BACKUP_DIR=""
LEGACY_PY_WD=""
ONLY_STEPS=""
ONLY=0
STEP_NAMES="dotfiles editors git ssh codex pi skills shell macos render install-nvim install-uv install-codex install-claude install-pi install-gh install-glab"
TOOLS_ROOT_VALUE=""
TOOLS_OVERRIDE_VALUE=""
LOCAL_PREFIX="$HOME/.local"
LOCAL_BIN="$LOCAL_PREFIX/bin"
PI_AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"

usage() {
    cat << 'EOF'
Usage: ~/env/bootstrap.sh [--defaults] [--skip-installs] [--only STEP,...]

  --defaults       Accept every default without prompting. Required when
                   stdin is not a terminal.
  --skip-installs  Configure shell startup, dotfiles, git and ssh only.
  --only STEPS     Run just these comma-separated steps, e.g. --only pi,skills.
                   Skips the machine questions and everything else.

Steps for --only:
  dotfiles editors git ssh codex pi skills shell macos render
  install-nvim install-uv install-codex install-claude install-pi install-gh install-glab
EOF
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --defaults) ASSUME_DEFAULTS=1 ;;
            --skip-installs) SKIP_INSTALLS=1 ;;
            --only)
                if [ $# -lt 2 ]; then usage >&2; exit 2; fi
                ONLY=1
                ONLY_STEPS="$2"
                shift
                ;;
            --only=*) ONLY=1; ONLY_STEPS="${1#--only=}" ;;
            -h|--help) usage; exit 0 ;;
            *) usage >&2; exit 2 ;;
        esac
        shift
    done
}

info() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

###
### prompts
###
ask_yes_no() {
    local question default hint reply
    question="$1"
    default="$2"
    if [ "$default" = y ]; then hint="[Y/n]"; else hint="[y/N]"; fi

    if [ "$ASSUME_DEFAULTS" = 1 ]; then
        info "$question $hint -> $default (default)"
        [ "$default" = y ]
        return
    fi

    read -r -p "$question $hint " reply || reply=""
    case "$reply" in
        [yY]*) return 0 ;;
        [nN]*) return 1 ;;
        *) [ "$default" = y ] ;;
    esac
}

# Sets ANSWER.
ask_value() {
    local question default reply
    question="$1"
    default="$2"

    if [ "$ASSUME_DEFAULTS" = 1 ]; then
        info "$question [$default] -> default"
        ANSWER="$default"
        return 0
    fi

    read -r -p "$question [$default] " reply || reply=""
    ANSWER="${reply:-$default}"
    case "$ANSWER" in
        "~") ANSWER="$HOME" ;;
        "~/"*) ANSWER="$HOME/${ANSWER#"~/"}" ;;
    esac
}

# Asks until the answer is non-empty. $2 is the machine's current value, if any.
ask_required() {
    local question current reply
    question="$1"
    current="$2"

    while :; do
        if [ -n "$current" ]; then
            read -r -p "$question [$current] " reply || reply=""
            ANSWER="${reply:-$current}"
        else
            read -r -p "$question " reply || die "no answer given for: $question"
            ANSWER="$reply"
        fi
        if [ -n "$ANSWER" ]; then
            return 0
        fi
    done
}

###
### path helpers
###
shell_quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# Physical absolute path, even if the tail does not exist yet.
resolve_path() {
    local path suffix
    path="$1"
    suffix=""
    while [ ! -d "$path" ]; do
        suffix="/$(basename "$path")$suffix"
        path=$(dirname "$path")
    done
    path=$(cd "$path" && pwd -P)
    if [ "$path" = / ] && [ -n "$suffix" ]; then
        path=""
    fi
    printf '%s%s\n' "$path" "$suffix"
}

path_is_under() {
    case "$1/" in
        "$2"/*) return 0 ;;
    esac
    return 1
}

# Device id of the filesystem holding $1 (or its nearest existing parent).
fs_id() {
    local path
    path="$1"
    while [ ! -e "$path" ]; do
        path=$(dirname "$path")
    done
    stat -c %d "$path" 2>/dev/null || stat -f %d "$path"
}

is_temp_path() {
    local candidate root
    candidate="$1"
    for root in /tmp /var/tmp /dev/shm /private/tmp /private/var/tmp \
        "${TMPDIR:-}" "${TMP:-}" "${SLURM_TMPDIR:-}"; do
        if [ -z "$root" ] || [ ! -d "$root" ]; then
            continue
        fi
        root=$(cd "$root" && pwd -P)
        if path_is_under "$candidate" "$root"; then
            return 0
        fi
    done
    return 1
}

###
### backups and managed blocks
###
ensure_backup_dir() {
    if [ -z "$BACKUP_DIR" ]; then
        BACKUP_DIR="$HOME/.env-backup/$(date +%Y%m%d-%H%M%S)"
        mkdir -p "$BACKUP_DIR"
        chmod 700 "$HOME/.env-backup"
    fi
}

backup_destination() {
    local rel
    rel="${1#"$HOME"/}"
    rel="${rel#/}"
    ensure_backup_dir
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    printf '%s\n' "$BACKUP_DIR/$rel"
}

backup_copy() {
    local dest
    dest=$(backup_destination "$1")
    # Some NFS homes refuse to preserve modes on the copy; keep the content anyway.
    cp -pL "$1" "$dest" 2>/dev/null || cp -L "$1" "$dest"
}

backup_move() {
    local dest
    dest=$(backup_destination "$1")
    mv "$1" "$dest"
    info "moved existing $1 to $dest"
}

# Marker lines for a managed block; $1 is an optional tag for files that
# hold more than one block.
block_begin() { printf '# >>> env%s (managed by ~/env/bootstrap.sh) >>>' "${1:+:$1}"; }
block_end() { printf '# <<< env%s <<<' "${1:+:$1}"; }

# Prints $1 without the managed block tagged $2 (default: untagged).
strip_managed_block() {
    awk -v b="$(block_begin "${2:-}")" -v e="$(block_end "${2:-}")" '
        $0 == b { skip = 1; next }
        skip && $0 == e { skip = 0; next }
        !skip
    ' "$1"
}

# Replaces (or adds) the bootstrap-managed block in $1 and leaves the rest of
# the file untouched. $2 is "top" or "bottom".
# write_managed_block FILE top|bottom CONTENT [TAG]
write_managed_block() {
    local file position content tag begin end tmp_body tmp_new
    file="$1"
    position="$2"
    content="$3"
    tag="${4:-}"
    begin=$(block_begin "$tag")
    end=$(block_end "$tag")

    mkdir -p "$(dirname "$file")"
    if [ ! -e "$file" ]; then
        : > "$file"
    fi

    tmp_body=$(mktemp)
    tmp_new=$(mktemp)
    strip_managed_block "$file" "$tag" > "$tmp_body"

    if [ "$position" = top ]; then
        {
            printf '%s\n%s\n%s\n' "$begin" "$content" "$end"
            if grep -q '[^[:space:]]' "$tmp_body"; then
                printf '\n'
                awk 'NF { started = 1 } started' "$tmp_body"
            fi
        } > "$tmp_new"
    else
        {
            cat "$tmp_body"
            if [ -s "$tmp_body" ] && [ -n "$(tail -n 1 "$tmp_body")" ]; then
                printf '\n'
            fi
            printf '%s\n%s\n%s\n' "$begin" "$content" "$end"
        } > "$tmp_new"
    fi

    if ! cmp -s "$tmp_new" "$file"; then
        if [ -s "$file" ]; then
            backup_copy "$file"
        fi
        cat "$tmp_new" > "$file"
        info "updated $file"
    fi
    rm -f "$tmp_body" "$tmp_new"
}

file_mentions_outside_block() {
    local tmp found
    if [ ! -f "$1" ]; then
        return 1
    fi
    tmp=$(mktemp)
    strip_managed_block "$1" early > "$tmp"
    found=1
    if strip_managed_block "$tmp" | grep -Fq "$2"; then
        found=0
    fi
    rm -f "$tmp"
    return "$found"
}

points_into_repo() {
    if [ ! -L "$1" ]; then
        return 1
    fi
    case "$(readlink "$1")" in
        "$ENV_REPO_DIR"/*|"$HOME/env"/*) return 0 ;;
    esac
    return 1
}

link_file() {
    local source_path target_path
    source_path="$1"
    target_path="$2"

    if [ -L "$target_path" ] && [ "$(readlink "$target_path")" = "$source_path" ]; then
        return 0
    fi
    if [ -e "$target_path" ] || [ -L "$target_path" ]; then
        backup_move "$target_path"
    fi
    mkdir -p "$(dirname "$target_path")"
    ln -s "$source_path" "$target_path"
    info "linked $target_path -> $source_path"
}

###
### checks
###
configure_shell_targets() {
    local os shell_name
    os=$(uname -s)
    shell_name=$(basename "${SHELL:-}")

    if [ "$os" = Linux ] && [ "$shell_name" = zsh ]; then
        die "linux + zsh is not supported. Switch your login shell to bash, then re-run bootstrap.sh."
    fi

    case "$os:$shell_name" in
        Darwin:zsh) SHELL_FAMILY=zsh ;;
        Darwin:bash|Linux:bash) SHELL_FAMILY=bash ;;
        *) die "unsupported OS/shell: $os + ${shell_name:-unset}. Supported: macOS bash, macOS zsh, Linux bash." ;;
    esac
}

check_environment() {
    if [ -n "${SLURM_JOB_ID:-}${PBS_JOBID:-}${LSB_JOBID:-}" ]; then
        die "running inside a batch job (compute node). Run bootstrap.sh from a login node."
    fi
    if [ "$ASSUME_DEFAULTS" != 1 ] && [ ! -t 0 ]; then
        die "stdin is not a terminal. Run interactively, or pass --defaults to accept every default."
    fi
}

check_prerequisites() {
    local tool
    if [ "$(uname -s)" = Darwin ] && ! xcode-select -p >/dev/null 2>&1; then
        if ask_yes_no "Xcode command line tools (git, clang, make) are missing. Open the installer?" y; then
            xcode-select --install || true
        fi
        die "re-run bootstrap.sh once the command line tools are installed."
    fi
    for tool in git curl; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            die "$tool is required. Ask your admin, or install it, then re-run bootstrap.sh."
        fi
    done
}

###
### repo
###
repo_git() {
    (cd "$ENV_REPO_DIR" && git "$@")
}

# Fetch over HTTPS (works anywhere, no key needed); push over SSH (works once
# a key or forwarded agent is available).
ensure_repo() {
    if [ ! -d "$ENV_REPO_DIR" ]; then
        git clone "$ENV_REPO_HTTPS" "$ENV_REPO_DIR"
    fi
    if [ ! -d "$ENV_REPO_DIR/.git" ]; then
        warn "$ENV_REPO_DIR is not a git checkout; skipping remote setup"
        return 0
    fi
    if repo_git config --get remote.origin.url >/dev/null; then
        repo_git remote set-url origin "$ENV_REPO_HTTPS"
    else
        repo_git remote add origin "$ENV_REPO_HTTPS"
    fi
    repo_git remote set-url --push origin "$ENV_REPO_SSH"
}

###
### migration from the previous symlink/append-based bootstrap
###
migrate_legacy_links() {
    local link
    for link in "$HOME/.condarc" "$HOME/.codex/openrouter.env" "$HOME/.gitignore"; do
        if points_into_repo "$link"; then
            rm "$link"
            info "removed legacy link $link"
        fi
    done

    # These are written to by tools (gh, ssh-copy-id, codex), so they become
    # real local files that include the shared copy.
    for link in "$HOME/.gitconfig" "$HOME/.ssh/config"; do
        if points_into_repo "$link"; then
            rm "$link"
            info "replaced legacy link $link with a local file"
        fi
    done
    if points_into_repo "$HOME/.codex/config.toml"; then
        rm "$HOME/.codex/config.toml"
        cp "$ENV_REPO_DIR/codex/config.toml" "$HOME/.codex/config.toml"
        info "replaced legacy link ~/.codex/config.toml with a local copy"
    fi
}

migrate_legacy_bash_profile() {
    local file tmp
    file="$HOME/.bash_profile"
    if [ ! -f "$file" ] || ! grep -Fqx "$LEGACY_HEADER" "$file"; then
        return 0
    fi

    tmp=$(mktemp)
    awk -v header="$LEGACY_HEADER" '
        $0 == header { next }
        $0 == "[ -f $HOME/.bashrc ] && source $HOME/.bashrc" { next }
        $0 == "# General environment variables" { next }
        $0 == "source $HOME/env/bash_vars" { next }
        $0 == "source $HOME/env/bash_alias" { next }
        $0 == "# Python" { next }
        index($0, "export PY_WD=") == 1 { next }
        index($0, "alias cdp=") == 1 { next }
        index($0, "alias cdj=") == 1 { next }
        { print }
    ' "$file" > "$tmp"
    backup_copy "$file"
    cat "$tmp" > "$file"
    rm -f "$tmp"
    info "removed legacy env lines from $file"
}

legacy_py_wd() {
    if [ -f "$HOME/.bash_profile" ] && grep -Fqx "$LEGACY_HEADER" "$HOME/.bash_profile"; then
        sed -n 's/^export PY_WD=//p' "$HOME/.bash_profile" | tail -n 1
    fi
}

###
### machine-local config (~/.config/env/local.sh)
###
local_value() {
    if [ ! -f "$LOCAL_CONFIG" ]; then
        return 0
    fi
    (
        unset "$1"
        # shellcheck disable=SC1090
        . "$LOCAL_CONFIG" >/dev/null 2>&1
        eval "printf '%s' \"\${$1:-}\""
    )
}

# Asks for a persistent absolute directory and creates it.
ask_absolute_dir() {
    local question default resolved
    question="$1"
    default="$2"
    while :; do
        ask_value "$question" "$default"
        case "$ANSWER" in
            /*) ;;
            *)
                [ "$ASSUME_DEFAULTS" = 1 ] && die "must be an absolute path: $ANSWER"
                warn "enter an absolute path"
                continue
                ;;
        esac
        resolved=$(resolve_path "$ANSWER")
        if is_temp_path "$resolved"; then
            [ "$ASSUME_DEFAULTS" = 1 ] && die "on temporary storage and may be wiped: $ANSWER"
            warn "$ANSWER is on temporary storage and may be wiped; choose persistent storage"
            continue
        fi
        if ! mkdir -p "$ANSWER" 2>/dev/null; then
            [ "$ASSUME_DEFAULTS" = 1 ] && die "cannot create $ANSWER"
            warn "cannot create $ANSWER; check the path and your permissions"
            continue
        fi
        return 0
    done
}

configure_machine() {
    local current
    current="${ENV_MACHINE:-$(local_value MACHINE)}"
    MACHINE_NAMES_VALUE="${ENV_MACHINE_NAMES:-$(local_value MACHINE_NAMES)}"
    if [ -n "$MACHINE_NAMES_VALUE" ]; then
        info "node names for the prompt: $MACHINE_NAMES_VALUE"
        ask_value "Cluster name for the prompt on other nodes (shown as name:node)?" "${current:-$(hostname -s)}"
    else
        ask_value "Machine name for the prompt?" "${current:-$(hostname -s)}"
    fi
    MACHINE_NAME="$ANSWER"
}

apply_tools_paths() {
    LOCAL_PREFIX="${TOOLS_ROOT_VALUE:-$HOME/.local}"
    LOCAL_BIN="$LOCAL_PREFIX/bin"
    if [ -n "$TOOLS_ROOT_VALUE" ]; then
        PI_AGENT_DIR="$TOOLS_ROOT_VALUE/pi-agent"
        export PI_CODING_AGENT_DIR="$PI_AGENT_DIR"
        if [ -L "$HOME/env" ] && [ "$(readlink "$HOME/env")" = "$TOOLS_ROOT_VALUE/env" ]; then
            ENV_REPO_DIR="$TOOLS_ROOT_VALUE/env"
        fi
    else
        PI_AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
    fi
    PATH="$LOCAL_BIN:$PATH"
}

is_stale_home_local() {
    [ -n "$TOOLS_ROOT_VALUE" ] && [ -n "$1" ] && path_is_under "$1" "$HOME/.local"
}

configure_python() {
    local current resolved home_resolved override tools_override uv_cache

    # ENV_* values come from env-deploy on the Mac and take precedence.
    current="${ENV_PY_WD:-$(local_value PY_WD)}"
    current="${current:-${LEGACY_PY_WD:-${PY_WD:-$HOME/python}}}"

    while :; do
        ask_value "Python work directory (persistent storage, not a node-local or temp disk)?" "$current"
        case "$ANSWER" in
            /*) ;;
            *)
                if [ "$ASSUME_DEFAULTS" = 1 ]; then
                    die "PY_WD must be an absolute path: $ANSWER"
                fi
                warn "enter an absolute path"
                continue
                ;;
        esac
        resolved=$(resolve_path "$ANSWER")
        if is_temp_path "$resolved"; then
            if [ "$ASSUME_DEFAULTS" = 1 ]; then
                die "PY_WD is on temporary storage and may be wiped: $ANSWER"
            fi
            warn "$ANSWER is on temporary storage and may be wiped; choose persistent project space"
            continue
        fi
        break
    done
    PY_WD_VALUE="$ANSWER"
    mkdir -p "$PY_WD_VALUE"

    home_resolved=$(resolve_path "$HOME")
    STORAGE_DIR_VALUE=""
    if [ "$resolved" != "$home_resolved" ] && ! path_is_under "$resolved" "$home_resolved"; then
        current="${ENV_STORAGE_DIR:-$(local_value STORAGE_DIR)}"
        ask_absolute_dir "Personal storage for caches and data (STORAGE_DIR)?" "${current:-$PY_WD_VALUE}"
        STORAGE_DIR_VALUE="$ANSWER"
    fi

    # Caches go to STORAGE_DIR off $HOME, where cluster home quotas are small.
    # ENV_CACHE_ROOT (env or local.sh) overrides, e.g. to point at scratch.
    override="${ENV_CACHE_ROOT:-$(local_value ENV_CACHE_ROOT)}"
    case "$override" in
        ""|/*) ;;
        *) die "ENV_CACHE_ROOT must be an absolute path: $override" ;;
    esac
    CACHE_OVERRIDE_VALUE="$override"
    if [ -n "$override" ]; then
        CACHE_ROOT_VALUE="$override"
    elif [ -n "$STORAGE_DIR_VALUE" ]; then
        CACHE_ROOT_VALUE="$STORAGE_DIR_VALUE/cache"
    else
        CACHE_ROOT_VALUE=""
    fi

    if [ -n "$CACHE_ROOT_VALUE" ]; then
        mkdir -p "$CACHE_ROOT_VALUE"
        if [ -O "$CACHE_ROOT_VALUE" ]; then
            chmod 700 "$CACHE_ROOT_VALUE"
        else
            warn "$CACHE_ROOT_VALUE is not owned by you; leaving its permissions unchanged"
        fi
        info "caches: $CACHE_ROOT_VALUE"
    else
        info "caches: tool defaults under \$HOME (PY_WD is inside \$HOME)"
    fi

    # uv hardlinks from its cache into .venv only within one filesystem.
    uv_cache="${CACHE_ROOT_VALUE:-$HOME/.cache}/uv"
    if [ "$(fs_id "$PY_WD_VALUE")" != "$(fs_id "$uv_cache")" ]; then
        UV_LINK_MODE_VALUE=copy
        info "uv cache and PY_WD are on different filesystems; setting UV_LINK_MODE=copy"
    else
        UV_LINK_MODE_VALUE=""
    fi

    # User-local tools, pi-agent, pi-fleet state/cache, and ~/env move off $HOME
    # onto STORAGE_DIR when STORAGE_DIR is set (clusters with slow/small NFS homes).
    TOOLS_OVERRIDE_VALUE=""
    TOOLS_ROOT_VALUE=""
    if [ -n "$STORAGE_DIR_VALUE" ]; then
        tools_override="${ENV_TOOLS_ROOT:-$(local_value ENV_TOOLS_ROOT)}"
        case "$tools_override" in
            ""|/*) ;;
            *) die "ENV_TOOLS_ROOT must be an absolute path: $tools_override" ;;
        esac
        TOOLS_OVERRIDE_VALUE="$tools_override"
        if [ -n "$tools_override" ]; then
            TOOLS_ROOT_VALUE="$tools_override"
        else
            TOOLS_ROOT_VALUE="$STORAGE_DIR_VALUE/.local"
        fi
        mkdir -p \
            "$TOOLS_ROOT_VALUE/bin" \
            "$TOOLS_ROOT_VALUE/pi-agent" \
            "$TOOLS_ROOT_VALUE/cache/pi-fleet" \
            "$TOOLS_ROOT_VALUE/state/pi-fleet"
        if [ -O "$TOOLS_ROOT_VALUE" ]; then
            chmod 700 "$TOOLS_ROOT_VALUE"
        else
            warn "$TOOLS_ROOT_VALUE is not owned by you; leaving its permissions unchanged"
        fi
        if [ -O "$TOOLS_ROOT_VALUE/pi-agent" ]; then
            chmod 700 "$TOOLS_ROOT_VALUE/pi-agent"
        else
            warn "$TOOLS_ROOT_VALUE/pi-agent is not owned by you; leaving its permissions unchanged"
        fi
        info "tools: $TOOLS_ROOT_VALUE"
    fi
    apply_tools_paths
}

configure_julia() {
    JULIA_DEPOT_VALUE=$(local_value JULIA_DEPOT_PATH)
    INSTALL_JULIA=0
    if [ "$SKIP_INSTALLS" = 1 ]; then
        return 0
    fi
    if ask_yes_no "Set up Julia (depot path, julia-vim, juliaup, Project.toml links)?" n; then
        ask_value "JULIA_DEPOT_PATH?" "${JULIA_DEPOT_VALUE:-$HOME/.julia}"
        case "$ANSWER" in
            /*) JULIA_DEPOT_VALUE="$ANSWER" ;;
            *) JULIA_DEPOT_VALUE="$HOME/.julia" ;;
        esac
        INSTALL_JULIA=1
    fi
}

write_local_config() {
    local tmp
    mkdir -p "$(dirname "$LOCAL_CONFIG")"
    tmp=$(mktemp)
    {
        printf '%s\n' "# Generated by ~/env/bootstrap.sh for this machine; re-run it to change values."
        printf 'MACHINE=%s\n' "$(shell_quote "$MACHINE_NAME")"
        if [ -n "$MACHINE_NAMES_VALUE" ]; then
            printf 'MACHINE_NAMES=%s\n' "$(shell_quote "$MACHINE_NAMES_VALUE")"
        fi
        printf 'export PY_WD=%s\n' "$(shell_quote "$PY_WD_VALUE")"
        if [ -n "$STORAGE_DIR_VALUE" ]; then
            printf 'export STORAGE_DIR=%s\n' "$(shell_quote "$STORAGE_DIR_VALUE")"
        fi
        if [ -n "$CACHE_OVERRIDE_VALUE" ]; then
            printf 'ENV_CACHE_ROOT=%s\n' "$(shell_quote "$CACHE_OVERRIDE_VALUE")"
        fi
        if [ -n "$CACHE_ROOT_VALUE" ]; then
            printf 'CACHE_ROOT=%s\n' "$(shell_quote "$CACHE_ROOT_VALUE")"
        fi
        if [ -n "$TOOLS_OVERRIDE_VALUE" ]; then
            printf 'ENV_TOOLS_ROOT=%s\n' "$(shell_quote "$TOOLS_OVERRIDE_VALUE")"
        fi
        if [ -n "$TOOLS_ROOT_VALUE" ]; then
            printf 'TOOLS_ROOT=%s\n' "$(shell_quote "$TOOLS_ROOT_VALUE")"
        fi
        if [ -n "$UV_LINK_MODE_VALUE" ]; then
            printf 'export UV_LINK_MODE=%s\n' "$(shell_quote "$UV_LINK_MODE_VALUE")"
        fi
        if [ -n "$JULIA_DEPOT_VALUE" ]; then
            printf 'export JULIA_DEPOT_PATH=%s\n' "$(shell_quote "$JULIA_DEPOT_VALUE")"
            printf 'export JULIAUP_DEPOT_PATH=%s\n' "$(shell_quote "$JULIA_DEPOT_VALUE/juliaup")"
        fi
    } > "$tmp"

    if cmp -s "$tmp" "$LOCAL_CONFIG"; then
        rm -f "$tmp"
        return 0
    fi
    if [ -f "$LOCAL_CONFIG" ]; then
        backup_copy "$LOCAL_CONFIG"
    fi
    mv "$tmp" "$LOCAL_CONFIG"
    info "wrote $LOCAL_CONFIG"
}

###
### dotfiles, git, ssh, shell startup
###
# Relocates ~/env onto $TOOLS_ROOT_VALUE/env behind a ~/env symlink so scripts
# and git operations stay off slow NFS $HOME on clusters.
relocate_env_repo() {
    local target_dir stage_dir migrating_dir
    if [ -z "$TOOLS_ROOT_VALUE" ]; then
        return 0
    fi
    target_dir="$TOOLS_ROOT_VALUE/env"
    if [ -L "$HOME/env" ] && [ "$(readlink "$HOME/env")" = "$target_dir" ]; then
        ENV_REPO_DIR="$target_dir"
        return 0
    fi
    if [ -d "$HOME/env" ] && [ ! -L "$HOME/env" ]; then
        if [ -e "$target_dir" ]; then
            warn "$target_dir already exists; leaving ~/env in place"
            return 0
        fi
        stage_dir="$TOOLS_ROOT_VALUE/env.tmp.$$"
        migrating_dir="$HOME/.env.migrating.$$"
        cp -a "$HOME/env" "$stage_dir"
        mv "$stage_dir" "$target_dir"
        mv "$HOME/env" "$migrating_dir"
        ln -s "$target_dir" "$HOME/env"
        ENV_REPO_DIR="$target_dir"
        cd "$target_dir"
        rm -rf "$migrating_dir" 2>/dev/null || warn "remove $migrating_dir after bootstrap exits"
        info "moved ~/env to $target_dir and linked ~/env -> $target_dir"
    fi
}

# Syncs user data from ~/.pi/agent into $PI_AGENT_DIR when TOOLS_ROOT is set.
# auth.json and models.json sync whenever the copy in ~/.pi/agent is missing in
# $PI_AGENT_DIR or newer (so env-deploy's forwarded models.json always lands).
relocate_pi_agent() {
    local old_dir f src rel dst
    if [ -z "$TOOLS_ROOT_VALUE" ]; then
        return 0
    fi
    mkdir -p "$PI_AGENT_DIR"
    if [ -O "$PI_AGENT_DIR" ]; then
        chmod 700 "$PI_AGENT_DIR"
    fi
    old_dir="$HOME/.pi/agent"
    if [ ! -d "$old_dir" ] || { [ -L "$old_dir" ] && [ "$(readlink "$old_dir")" = "$PI_AGENT_DIR" ]; }; then
        return 0
    fi
    for f in auth.json models.json; do
        if [ -f "$old_dir/$f" ] && { [ ! -e "$PI_AGENT_DIR/$f" ] || [ "$old_dir/$f" -nt "$PI_AGENT_DIR/$f" ]; }; then
            (umask 077; cp -p "$old_dir/$f" "$PI_AGENT_DIR/$f" 2>/dev/null || cp "$old_dir/$f" "$PI_AGENT_DIR/$f")
            chmod 600 "$PI_AGENT_DIR/$f"
            info "synced $f to $PI_AGENT_DIR/$f"
        fi
    done
    if [ -f "$old_dir/settings.json" ] && [ ! -e "$PI_AGENT_DIR/settings.json" ]; then
        cp "$old_dir/settings.json" "$PI_AGENT_DIR/settings.json"
        info "copied settings.json to $PI_AGENT_DIR/settings.json"
    fi
    if [ -d "$old_dir/sessions" ]; then
        mkdir -p "$PI_AGENT_DIR/sessions"
        (cd "$old_dir/sessions" && find . -type d -exec mkdir -p "$PI_AGENT_DIR/sessions/{}" \;)
        find "$old_dir/sessions" -type f -print0 \
            | xargs -0 -P 16 -I{} sh -c '
                src="$1"; old="$2"; dst_root="$3"
                rel="${src#"$old/"}"
                dst="$dst_root/$rel"
                if [ ! -e "$dst" ]; then
                    cp -p "$src" "$dst" 2>/dev/null || cp "$src" "$dst"
                fi
            ' _ {} "$old_dir/sessions" "$PI_AGENT_DIR/sessions"
    fi
}

# Only files no tool writes back to are symlinked into the repo.
link_dotfiles() {
    link_file "$ENV_REPO_DIR/bin" "$HOME/bin"
    link_file "$ENV_REPO_DIR/emacs.conf" "$HOME/.emacs"
    link_file "$ENV_REPO_DIR/vimrc" "$HOME/.vimrc"
    link_file "$ENV_REPO_DIR/tmux.conf" "$HOME/.tmux.conf"
    link_file "$ENV_REPO_DIR/nvim" "$HOME/.config/nvim"
}

# Links shared settings into each VS Code-family editor that has been opened
# on this machine. Changes made in the editor's settings UI land in the repo.
# Remote editor servers grow to several GB; on clusters with small home
# quotas keep them in STORAGE_DIR behind a symlink.
relocate_editor_servers() {
    local name source_dir target_dir old_dir
    if [ -z "$STORAGE_DIR_VALUE" ]; then
        return 0
    fi
    for name in .cursor-server .vscode-server; do
        source_dir="$HOME/$name"
        target_dir="$STORAGE_DIR_VALUE/$name"
        # Earlier versions used $STORAGE_DIR/home/<name>.
        old_dir="$STORAGE_DIR_VALUE/home/$name"
        if [ -L "$source_dir" ] && [ "$(readlink "$source_dir")" = "$old_dir" ] \
            && [ -d "$old_dir" ] && [ ! -e "$target_dir" ]; then
            mv "$old_dir" "$target_dir"
            rm "$source_dir"
            ln -s "$target_dir" "$source_dir"
            rmdir "$STORAGE_DIR_VALUE/home" 2>/dev/null || true
            info "moved $old_dir to $target_dir"
            continue
        fi
        if [ -L "$source_dir" ] && [ "$(readlink "$source_dir")" = "$target_dir" ]; then
            continue
        fi
        if ! ask_yes_no "Keep ~/$name in $target_dir (symlinked from home)?" y; then
            continue
        fi
        if [ -d "$source_dir" ] && [ ! -L "$source_dir" ]; then
            if [ -e "$target_dir" ]; then
                warn "$target_dir already exists; leaving ~/$name in place"
                continue
            fi
            info "moving ~/$name to $target_dir (disconnect any editor using it first)"
            mv "$source_dir" "$target_dir"
        else
            mkdir -p "$target_dir"
            if [ -e "$source_dir" ] || [ -L "$source_dir" ]; then
                backup_move "$source_dir"
            fi
        fi
        # Project storage is often group-readable; editor servers hold tokens.
        chmod 700 "$target_dir"
        ln -s "$target_dir" "$source_dir"
        info "linked ~/$name -> $target_dir"
    done
}

configure_editors() {
    local app_support name user_dir
    case "$(uname -s)" in
        Darwin) app_support="$HOME/Library/Application Support" ;;
        *) app_support="$HOME/.config" ;;
    esac
    for name in Cursor Code; do
        if [ ! -d "$app_support/$name" ]; then
            continue
        fi
        if ! ask_yes_no "Link shared settings and keybindings into $name (current files are backed up)?" y; then
            continue
        fi
        user_dir="$app_support/$name/User"
        link_file "$ENV_REPO_DIR/vscode_settings.json" "$user_dir/settings.json"
        link_file "$ENV_REPO_DIR/vscode_keybindings.json" "$user_dir/keybindings.json"
    done
}

configure_git() {
    local file name email
    file="$HOME/.gitconfig"

    # At the top, so this machine's own settings below it take precedence.
    write_managed_block "$file" top "$(printf '[include]\n\tpath = %s' "$ENV_REPO_DIR/gitconfig")"

    # The machine's own identity wins; ENV_GIT_NAME / ENV_GIT_EMAIL (from
    # env-deploy) only fill in what is not set yet.
    name=$(git config --file "$file" --get user.name || true)
    email=$(git config --file "$file" --get user.email || true)
    if [ "$ASSUME_DEFAULTS" = 1 ]; then
        if [ -z "$name" ] && [ -n "${ENV_GIT_NAME:-}" ]; then
            name="$ENV_GIT_NAME"
            git config --file "$file" user.name "$name"
        fi
        if [ -z "$email" ] && [ -n "${ENV_GIT_EMAIL:-}" ]; then
            email="$ENV_GIT_EMAIL"
            git config --file "$file" user.email "$email"
        fi
        if [ -z "$name" ] || [ -z "$email" ]; then
            info "git identity not set; run: git config --file ~/.gitconfig user.name \"<name>\""
            info "                           git config --file ~/.gitconfig user.email <email>"
        fi
        return 0
    fi
    ask_required "git user.name on this machine?" "${name:-${ENV_GIT_NAME:-}}"
    git config --file "$file" user.name "$ANSWER"
    ask_required "git user.email on this machine (work email on company machines)?" "${email:-${ENV_GIT_EMAIL:-}}"
    git config --file "$file" user.email "$ANSWER"
}

configure_ssh() {
    local file content
    file="$HOME/.ssh/config"

    mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh"
    # ssh rejects included files that are group- or world-writable
    # (common on clusters with umask 002).
    chmod go-w "$ENV_REPO_DIR/sshconfig" "$ENV_REPO_DIR/sshconfig_defaults"

    # Hosts are included at the top, outside any Host block: Cursor and VS
    # Code don't follow Includes nested in a Host block. The trailing `Host *`
    # keeps the included files' last Host block from capturing this file's
    # own top-level options.
    content=""
    if [ -f "$HOME/.ssh/config.local" ]; then
        content="Include $HOME/.ssh/config.local
"
    fi
    content="${content}Include $ENV_REPO_DIR/sshconfig
Host *"
    write_managed_block "$file" top "$content" hosts

    # Defaults go last so every host-specific value above wins.
    content="# Machine-specific hosts go above this block (ssh uses the first value it finds).
Host *
    Include $ENV_REPO_DIR/sshconfig_defaults"
    write_managed_block "$file" bottom "$content"
    chmod 600 "$file"
}

configure_codex() {
    if [ -e "$HOME/.codex/config.toml" ] || [ -L "$HOME/.codex/config.toml" ]; then
        return 0
    fi
    mkdir -p "$HOME/.codex"
    cp "$ENV_REPO_DIR/codex/config.toml" "$HOME/.codex/config.toml"
    info "copied codex/config.toml to ~/.codex/config.toml"
}

# Agent skills in skills/<name>/SKILL.md, linked one by one so skills from
# other sources in ~/.agents/skills stay. pi and Codex read this directory.
# Links into skills/ whose skill is gone (renamed or removed) are deleted;
# rm on the link itself never follows it.
configure_skills() {
    local dir link
    for dir in "$ENV_REPO_DIR"/skills/*/; do
        dir="${dir%/}"
        if [ -f "$dir/SKILL.md" ]; then
            link_file "$dir" "$HOME/.agents/skills/$(basename "$dir")"
        fi
    done
    for link in "$HOME"/.agents/skills/*; do
        if [ -L "$link" ] && [ ! -e "$link" ]; then
            case "$(readlink "$link")" in
                "$ENV_REPO_DIR"/skills/*|"$HOME/env"/skills/*)
                    rm -f "$link"
                    info "removed stale skill link $link"
                    ;;
            esac
        fi
    done
}

# pi rewrites settings.json (changelog version, saved model), so it is copied
# once; keybindings and extensions are never written by pi and are linked.
configure_pi() {
    local agent_dir="${PI_AGENT_DIR:-${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}}"
    link_file "$ENV_REPO_DIR/pi/keybindings.json" "$agent_dir/keybindings.json"
    link_file "$ENV_REPO_DIR/pi/extensions" "$agent_dir/extensions"
    link_file "$ENV_REPO_DIR/pi/prompts" "$agent_dir/prompts"
    # Global instructions pi loads in every project (subagent orchestration rules).
    link_file "$ENV_REPO_DIR/pi/AGENTS.md" "$agent_dir/AGENTS.md"
    if [ -n "$TOOLS_ROOT_VALUE" ]; then
        link_file "$ENV_REPO_DIR/skills" "$agent_dir/skills"
    fi
    # Subagent types for pi-subagent-manager: full definitions (*.md) and settings
    # overlays (*.yml, e.g. thinkingLevel). It refuses symlinked agent files,
    # so copy them; a copy that differs from the repo is backed up and replaced.
    # Agents from other sources (or made in /agents types) stay.
    local agent_file agent_target
    for agent_file in "$ENV_REPO_DIR"/pi/agents/*.md "$ENV_REPO_DIR"/pi/agents/*.yml; do
        [ -f "$agent_file" ] || continue
        agent_target="$agent_dir/subagent-manager/agents/$(basename "$agent_file")"
        if [ -f "$agent_target" ] && [ ! -L "$agent_target" ] && cmp -s "$agent_file" "$agent_target"; then
            continue
        fi
        if [ -e "$agent_target" ] || [ -L "$agent_target" ]; then
            backup_move "$agent_target"
        fi
        mkdir -p "$(dirname "$agent_target")"
        cp "$agent_file" "$agent_target"
        info "copied $agent_target from pi/agents"
    done
    if [ ! -e "$agent_dir/settings.json" ] && [ ! -L "$agent_dir/settings.json" ]; then
        cp "$ENV_REPO_DIR/pi/settings.json" "$agent_dir/settings.json"
        info "copied pi/settings.json to $agent_dir/settings.json"
    fi
    # Linux clusters often run an old tmux (e.g. 3.2a) that does not answer pi's
    # terminal-colour query, so the default "system" theme falls back to bare ANSI
    # colours with no panel backgrounds. Pin the dark theme there unless a theme
    # is already chosen. macOS keeps "system".
    if [ "$(uname -s)" = Linux ]; then
        pi_set_default_theme "$agent_dir/settings.json" dark
    fi
    if [ -n "${ENV_PI_DEFAULT_PROVIDER:-}" ] && [ -n "${ENV_PI_DEFAULT_MODEL:-}" ]; then
        pi_set_default_model "$agent_dir/settings.json" "$ENV_PI_DEFAULT_PROVIDER" "$ENV_PI_DEFAULT_MODEL"
    fi
}

# Set defaultProvider and defaultModel in pi's settings.json when env-deploy
# forwards the laptop's default model.
pi_set_default_model() {
    local file="$1" provider="$2" model="$3"
    [ -f "$file" ] || return 0
    if ! command -v python3 >/dev/null 2>&1; then
        warn "python3 not found; set defaultProvider/defaultModel in $file by hand"
        return 0
    fi
    local result
    result=$(python3 - "$file" "$provider" "$model" <<'EOF'
import json, sys
path, provider, model = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(path) as f:
        settings = json.load(f)
except (OSError, ValueError):
    print("unreadable")
    sys.exit(0)
if not isinstance(settings, dict):
    print("unreadable")
    sys.exit(0)
if settings.get("defaultProvider") == provider and settings.get("defaultModel") == model:
    print("kept")
    sys.exit(0)
settings["defaultProvider"] = provider
settings["defaultModel"] = model
with open(path, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
print("set")
EOF
)
    case "$result" in
        set) info "set pi default model to $provider/$model in $file" ;;
        unreadable) warn "could not parse $file; pi default model left unchanged" ;;
    esac
}

# Add "theme": <name> to a pi settings.json that has no theme yet.
pi_set_default_theme() {
    local file="$1" theme="$2"
    [ -f "$file" ] || return 0
    if ! command -v python3 >/dev/null 2>&1; then
        warn "python3 not found; set \"theme\": \"$theme\" in $file by hand"
        return 0
    fi
    local result
    result=$(python3 - "$file" "$theme" <<'EOF'
import json, sys
path, theme = sys.argv[1], sys.argv[2]
try:
    with open(path) as f:
        settings = json.load(f)
except (OSError, ValueError):
    print("unreadable")
    sys.exit(0)
if not isinstance(settings, dict) or "theme" in settings:
    print("kept")
    sys.exit(0)
settings["theme"] = theme
with open(path, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
print("set")
EOF
)
    case "$result" in
        set) info "set pi theme to $theme in $file" ;;
        unreadable) warn "could not parse $file; pi theme left unchanged" ;;
    esac
}

configure_shell_startup() {
    local source_line rc_content profile_content bashrc_loaded

    source_line='if [ -f "$HOME/env/shellrc" ]; then . "$HOME/env/shellrc"; fi'

    if [ "$SHELL_FAMILY" = zsh ]; then
        # ~/.zshrc runs for every interactive zsh (login or not) and after
        # /etc/zshrc, so the prompt set by shellrc is not overwritten.
        write_managed_block "$HOME/.zshrc" bottom "$source_line"
        return 0
    fi

    migrate_legacy_bash_profile

    # RHEL-family clusters need /etc/bashrc for `module` in non-login shells.
    rc_content="$source_line"
    if [ -f /etc/bashrc ] && ! file_mentions_outside_block "$HOME/.bashrc" /etc/bashrc; then
        rc_content='if [ -f /etc/bashrc ]; then . /etc/bashrc; fi'"
$source_line"
    fi
    write_managed_block "$HOME/.bashrc" bottom "$rc_content"
    # Distribution .bashrc files often return early when not interactive, so
    # the block above would never run for `ssh host cmd`, cron and friends.
    # Interactive shells load shellrc from the bottom block instead, after
    # the distribution's prompt and aliases, so ours win.
    write_managed_block "$HOME/.bashrc" top \
        'case $- in *i*) ;; *) if [ -f "$HOME/env/shellrc" ]; then . "$HOME/env/shellrc"; fi ;; esac' early

    # Login bash reads only ~/.bash_profile. Keep ~/.profile (Ubuntu adds
    # ~/.local/bin there) and load ~/.bashrc exactly once.
    profile_content=""
    bashrc_loaded=0
    if file_mentions_outside_block "$HOME/.bash_profile" "/.bashrc"; then
        bashrc_loaded=1
    fi
    if [ -f "$HOME/.profile" ] && ! file_mentions_outside_block "$HOME/.bash_profile" "/.profile"; then
        profile_content='if [ -f "$HOME/.profile" ]; then . "$HOME/.profile"; fi'
        if grep -Fq "/.bashrc" "$HOME/.profile"; then
            bashrc_loaded=1
        fi
    fi
    if [ "$bashrc_loaded" = 0 ]; then
        profile_content="${profile_content:+$profile_content
}"'if [ -f "$HOME/.bashrc" ]; then . "$HOME/.bashrc"; fi'
    elif [ -n "$TOOLS_ROOT_VALUE" ]; then
        # Ubuntu's ~/.profile prepends ~/bin and ~/.local/bin after sourcing
        # ~/.bashrc; re-apply vars.sh so $TOOLS_ROOT/bin stays first on PATH.
        profile_content="${profile_content:+$profile_content
}"'if [ -f "$HOME/env/vars.sh" ]; then . "$HOME/env/vars.sh"; fi'
    fi
    write_managed_block "$HOME/.bash_profile" bottom \
        "${profile_content:-# ~/.bashrc is already loaded above.}"
}

configure_macos() {
    if [ "$(uname -s)" != Darwin ]; then
        return 0
    fi
    # `defaults` ignores $HOME, so test runs must not reach it.
    if [ "${ENV_BOOTSTRAP_TEST:-0}" = 1 ]; then
        return 0
    fi
    # Key repeat instead of the accent popup (user-level preference).
    defaults write -g ApplePressAndHoldEnabled -bool false
}

xml_escape() {
    printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

render_watch_plist() {
    local prog log
    prog=$(xml_escape "$ENV_REPO_DIR/bin/render-watch")
    log=$(xml_escape "$HOME/Library/Logs/env-render-watch.log")
    cat << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.github.env.render-watch</string>
    <key>ProgramArguments</key>
    <array>
        <string>$prog</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
    </dict>
    <key>StandardOutPath</key>
    <string>$log</string>
    <key>StandardErrorPath</key>
    <string>$log</string>
</dict>
</plist>
EOF
}

configure_render() {
    local plist tmp changed=0 uid
    if [ "$(uname -s)" != Darwin ]; then
        info "render-watch launchd agent is macOS-only; skipping on $(uname -s)"
        return 0
    fi
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    plist="$HOME/Library/LaunchAgents/com.github.env.render-watch.plist"
    tmp=$(mktemp "$HOME/Library/LaunchAgents/.render-watch.plist.XXXXXX")
    render_watch_plist > "$tmp"
    if [ ! -f "$plist" ] || ! cmp -s "$tmp" "$plist"; then
        mv -f "$tmp" "$plist"
        changed=1
    else
        rm -f "$tmp"
    fi
    # Never touch the real launchd session from throwaway test homes.
    if [ "${ENV_BOOTSTRAP_TEST:-0}" = 1 ]; then
        return 0
    fi
    uid=$(id -u)
    if [ "$changed" = 1 ] || ! launchctl print "gui/$uid/com.github.env.render-watch" >/dev/null 2>&1; then
        launchctl bootout "gui/$uid" "$plist" 2>/dev/null || true
        launchctl bootstrap "gui/$uid" "$plist" || warn "could not load $plist with launchctl"
    fi
}

###
### optional user-local installs (all under ~/.local)
###
download_to() {
    curl -fsSL --retry 2 "$1" -o "$2"
}

# Prints the version of an nvim binary (e.g. 0.12.6), or nothing if it does not run.
nvim_version_of() {
    [ -n "$1" ] || return 0
    "$1" --version 2>/dev/null | sed -n '1s/^NVIM v\([0-9][0-9.]*\).*/\1/p' || true
}

# True if version $1 is at least 0.$NVIM_MIN_MINOR.
nvim_is_supported() {
    local major minor
    [ -n "$1" ] || return 1
    major=${1%%.*}
    minor=${1#*.}
    minor=${minor%%.*}
    [ "$major" -gt 0 ] || [ "$minor" -ge "$NVIM_MIN_MINOR" ]
}

install_neovim() {
    local archive_name install_root tmp_dir extracted_dir

    install_root="$LOCAL_PREFIX/neovim"
    case "$(uname -s):$(uname -m)" in
        Darwin:arm64) archive_name="nvim-macos-arm64.tar.gz" ;;
        Darwin:x86_64) archive_name="nvim-macos-x86_64.tar.gz" ;;
        Linux:x86_64) archive_name="nvim-linux-x86_64.tar.gz" ;;
        Linux:aarch64|Linux:arm64) archive_name="nvim-linux-arm64.tar.gz" ;;
        *) warn "no Neovim build for $(uname -s) $(uname -m)"; return 1 ;;
    esac

    mkdir -p "$LOCAL_BIN"
    tmp_dir=$(mktemp -d "$LOCAL_PREFIX/.nvim-install.XXXXXX")
    if ! download_to "https://github.com/neovim/neovim/releases/download/$NVIM_VERSION/$archive_name" "$tmp_dir/$archive_name" \
        || ! tar -C "$tmp_dir" -xzf "$tmp_dir/$archive_name"; then
        warn "Neovim download failed; keeping the current install"
        rm -rf "$tmp_dir"
        return 1
    fi

    extracted_dir=$(find "$tmp_dir" -maxdepth 1 -mindepth 1 -type d -name 'nvim-*' | head -n 1)
    if [ -z "$(nvim_version_of "${extracted_dir:-/nonexistent}/bin/nvim")" ]; then
        warn "downloaded Neovim does not run on this machine (often an old glibc); keeping the current install"
        rm -rf "$tmp_dir"
        return 1
    fi

    if [ -e "$install_root" ]; then
        mv "$install_root" "$tmp_dir/previous"
    fi
    mv "$extracted_dir" "$install_root"
    ln -sfn "$install_root/bin/nvim" "$LOCAL_BIN/nvim"
    rm -rf "$tmp_dir"
    hash -r
    info "installed Neovim $NVIM_VERSION in $install_root"
}

# Prints the version of the tree-sitter CLI on PATH (e.g. 0.27.2), or nothing.
tree_sitter_version() {
    local ts_bin
    ts_bin=$(command -v tree-sitter 2>/dev/null || true)
    if is_stale_home_local "$ts_bin"; then
        return 0
    fi
    [ -n "$ts_bin" ] || return 0
    "$ts_bin" --version 2>/dev/null | sed -n '1s/^tree-sitter \([0-9][0-9.]*\).*/\1/p' || true
}

# nvim-treesitter (main branch) builds parsers with tree-sitter CLI 0.26.1+.
tree_sitter_is_supported() {
    local version minor patch
    version=$(tree_sitter_version)
    [ -n "$version" ] || return 1
    minor=${version#*.}
    patch=${minor#*.}
    minor=${minor%%.*}
    [ "${version%%.*}" -gt 0 ] || [ "$minor" -gt 26 ] || { [ "$minor" -eq 26 ] && [ "${patch%%.*}" -ge 1 ]; }
}

install_tree_sitter() {
    local asset tmp_dir

    case "$(uname -s):$(uname -m)" in
        Darwin:arm64) asset="tree-sitter-macos-arm64.gz" ;;
        Darwin:x86_64) asset="tree-sitter-macos-x64.gz" ;;
        Linux:x86_64) asset="tree-sitter-linux-x64.gz" ;;
        Linux:aarch64|Linux:arm64) asset="tree-sitter-linux-arm64.gz" ;;
        *) warn "no tree-sitter build for $(uname -s) $(uname -m)"; return 1 ;;
    esac

    mkdir -p "$LOCAL_BIN"
    tmp_dir=$(mktemp -d "$LOCAL_PREFIX/.tree-sitter-install.XXXXXX")
    if ! download_to "https://github.com/tree-sitter/tree-sitter/releases/download/$TREE_SITTER_VERSION/$asset" "$tmp_dir/tree-sitter.gz" \
        || ! gunzip "$tmp_dir/tree-sitter.gz"; then
        warn "tree-sitter download failed"
        rm -rf "$tmp_dir"
        return 1
    fi
    chmod +x "$tmp_dir/tree-sitter"
    if ! "$tmp_dir/tree-sitter" --version >/dev/null 2>&1; then
        warn "downloaded tree-sitter does not run on this machine (often an old glibc)"
        rm -rf "$tmp_dir"
        return 1
    fi
    mv "$tmp_dir/tree-sitter" "$LOCAL_BIN/tree-sitter"
    rm -rf "$tmp_dir"
    hash -r
    info "installed tree-sitter $TREE_SITTER_VERSION in $LOCAL_BIN"
}

# Installs plugins (packer, configured in nvim/lua/nvconf/packer.lua) and
# treesitter parsers headless, so the first interactive launch is clean.
# Never updates plugins that are already installed; run :PackerSync for that.
setup_neovim_plugins() {
    local nvim_bin data_dir packer_dir log parser_count

    nvim_bin=$1
    data_dir=$("$nvim_bin" --headless --clean -c 'lua io.stdout:write(vim.fn.stdpath("data"))' -c 'qa!' 2>/dev/null)
    if [ -z "$data_dir" ]; then
        warn "could not locate the Neovim data directory; skipping plugin setup"
        return 0
    fi
    log="$data_dir/env-bootstrap.log"
    mkdir -p "$data_dir"
    : > "$log"

    # Cloning packer up front stops packer.lua from starting its own async
    # sync, which a headless run would cut short.
    packer_dir="$data_dir/site/pack/packer/start/packer.nvim"
    if [ ! -d "$packer_dir" ] \
        && ! git clone --quiet --depth 1 https://github.com/wbthomason/packer.nvim "$packer_dir" >>"$log" 2>&1; then
        warn "could not download packer.nvim; see $log"
        return 0
    fi

    info "installing Neovim plugins..."
    if ! "$nvim_bin" --headless -c 'autocmd User PackerComplete quitall' -c 'PackerInstall' >>"$log" 2>&1; then
        warn "Neovim plugin install reported errors; see $log"
    fi

    if ! tree_sitter_is_supported && ! install_tree_sitter; then
        warn "skipping treesitter parsers (needs tree-sitter CLI 0.26.1+)"
        return 0
    fi
    if ! command -v cc >/dev/null 2>&1; then
        warn "no C compiler (cc) found; skipping treesitter parsers"
        return 0
    fi

    info "building treesitter parsers..."
    "$nvim_bin" --headless \
        -c 'lua local p = vim.g.env_treesitter_parsers; if p then require("nvim-treesitter").install(p):wait(900000) end' \
        -c 'qa!' >>"$log" 2>&1 || true
    parser_count=$(find "$data_dir/site/parser" -name '*.so' 2>/dev/null | wc -l | tr -d ' ')
    info "treesitter parsers installed: $parser_count (log: $log)"
}

maybe_install_neovim() {
    local local_nvim other_nvim current nvim_bin

    local_nvim="$LOCAL_PREFIX/neovim/bin/nvim"
    current=$(nvim_version_of "$local_nvim")
    if [ -n "$current" ]; then
        if [ "v$current" = "$NVIM_VERSION" ]; then
            info "Neovim $NVIM_VERSION already installed in $LOCAL_PREFIX/neovim"
        elif ask_yes_no "Switch user-local Neovim from v$current to $NVIM_VERSION?" y; then
            install_neovim || true
        fi
    else
        other_nvim=$(command -v nvim 2>/dev/null || true)
        if [ -n "$other_nvim" ] && ! is_stale_home_local "$other_nvim"; then
            current=$(nvim_version_of "$other_nvim")
            if nvim_is_supported "$current"; then
                if ask_yes_no "Neovim v$current found at $other_nvim. Also install $NVIM_VERSION in $LOCAL_PREFIX/neovim?" n; then
                    install_neovim || true
                fi
            elif ask_yes_no "Neovim at $other_nvim is ${current:+v}${current:-not runnable}; the config needs 0.$NVIM_MIN_MINOR+. Install $NVIM_VERSION in $LOCAL_PREFIX/neovim?" y; then
                install_neovim || true
            fi
        elif ask_yes_no "Install Neovim $NVIM_VERSION in $LOCAL_PREFIX/neovim?" y; then
            install_neovim || true
        fi
    fi

    nvim_bin=$(command -v nvim || true)
    current=$(nvim_version_of "$nvim_bin")
    if ! nvim_is_supported "$current"; then
        info "no Neovim 0.$NVIM_MIN_MINOR+ on PATH; skipping plugin setup"
        return 0
    fi
    if ask_yes_no "Install Neovim plugins and treesitter parsers?" y; then
        setup_neovim_plugins "$nvim_bin"
    fi
}

maybe_install_uv() {
    local uv_bin
    uv_bin=$(command -v uv 2>/dev/null || true)
    if [ -n "$uv_bin" ] && ! is_stale_home_local "$uv_bin"; then
        info "uv found at $uv_bin; skipping"
        return 0
    fi
    if ask_yes_no "Install uv in $LOCAL_BIN?" y; then
        mkdir -p "$LOCAL_BIN"
        if ! curl -LsSf https://astral.sh/uv/install.sh \
            | env UV_INSTALL_DIR="$LOCAL_BIN" UV_NO_MODIFY_PATH=1 sh; then
            warn "uv install failed"
        fi
    fi
}

# Node.js 22.19+ (pi's minimum) is the one requirement for every npm-based
# tool here (Codex CLI, pi, pi packages). This is the only place bootstrap
# installs it, in $LOCAL_PREFIX/node, and it asks at most once per run, so the tools
# share one install. Any node + npm already on PATH that is new enough is used.
NODE_MIN_MAJOR=22
NODE_MIN_MINOR=19
NODE_STATE=""  # "", ok or unavailable

node_is_supported() {
    local node_bin npm_bin
    node_bin=$(command -v node 2>/dev/null || true)
    npm_bin=$(command -v npm 2>/dev/null || true)
    if [ -z "$node_bin" ] || [ -z "$npm_bin" ]; then
        return 1
    fi
    if is_stale_home_local "$node_bin" || is_stale_home_local "$npm_bin"; then
        return 1
    fi
    "$node_bin" -e "const [a, b] = process.versions.node.split('.').map(Number); process.exit(a > $NODE_MIN_MAJOR || (a === $NODE_MIN_MAJOR && b >= $NODE_MIN_MINOR) ? 0 : 1)" >/dev/null 2>&1
}

# ensure_node <what needs it>: succeeds when a supported node + npm is on PATH.
ensure_node() {
    if [ "$NODE_STATE" = ok ] || node_is_supported; then
        NODE_STATE=ok
        return 0
    fi
    if [ "$NODE_STATE" = unavailable ]; then
        return 1
    fi
    NODE_STATE=unavailable
    if ! ask_yes_no "$1 needs Node.js $NODE_MIN_MAJOR.$NODE_MIN_MINOR+ and npm. Install Node.js LTS in $LOCAL_PREFIX/node?" y; then
        return 1
    fi
    if ! install_nodejs_user_local; then
        return 1
    fi
    hash -r
    if ! node_is_supported; then
        warn "Node.js in $LOCAL_PREFIX/node is not usable"
        return 1
    fi
    NODE_STATE=ok
}

install_nodejs_user_local() {
    local os arch node_arch index version archive_name install_root bin_dir tmp_dir extracted_dir

    os=$(uname -s | tr '[:upper:]' '[:lower:]')
    arch=$(uname -m)
    install_root="$LOCAL_PREFIX/node"
    bin_dir="$LOCAL_BIN"

    case "$arch" in
        x86_64) node_arch="x64" ;;
        aarch64|arm64) node_arch="arm64" ;;
        *) warn "no Node.js build for $arch"; return 1 ;;
    esac

    # LTS releases carry a codename string; non-LTS entries have "lts":false.
    index=$(curl -fsSL https://nodejs.org/dist/index.json || true)
    version=$(printf '%s\n' "$index" | tr '{' '\n' | grep -m1 '"lts":"' | sed -E 's/.*"version":"([^"]+)".*/\1/' || true)
    if [ -z "$version" ]; then
        warn "could not determine the latest Node.js LTS version"
        return 1
    fi

    archive_name="node-$version-$os-$node_arch.tar.xz"
    mkdir -p "$bin_dir"
    tmp_dir=$(mktemp -d "$LOCAL_PREFIX/.node-install.XXXXXX")
    if ! download_to "https://nodejs.org/dist/$version/$archive_name" "$tmp_dir/$archive_name" \
        || ! tar -C "$tmp_dir" -xf "$tmp_dir/$archive_name"; then
        rm -rf "$tmp_dir"
        warn "Node.js download failed"
        return 1
    fi

    extracted_dir="$tmp_dir/node-$version-$os-$node_arch"
    if ! "$extracted_dir/bin/node" --version >/dev/null 2>&1; then
        rm -rf "$tmp_dir"
        warn "downloaded Node.js does not run on this machine (often an old glibc)"
        return 1
    fi

    if [ -e "$install_root" ]; then
        mv "$install_root" "$tmp_dir/previous"
    fi
    mv "$extracted_dir" "$install_root"
    ln -sfn "$install_root/bin/node" "$bin_dir/node"
    ln -sfn "$install_root/bin/npm" "$bin_dir/npm"
    ln -sfn "$install_root/bin/npx" "$bin_dir/npx"
    rm -rf "$tmp_dir"
}

maybe_install_codex() {
    local codex_bin npm_cache
    codex_bin=$(command -v codex 2>/dev/null || true)
    if [ -n "$codex_bin" ] && ! is_stale_home_local "$codex_bin"; then
        info "codex found at $codex_bin; skipping"
        return 0
    fi
    if ! ask_yes_no "Install OpenAI Codex CLI in $LOCAL_PREFIX?" n; then
        return 0
    fi
    if ! ensure_node "Codex CLI"; then
        warn "skipping Codex CLI"
        return 0
    fi
    # --prefix keeps the install out of whatever prefix owns node (Homebrew, IT).
    npm_cache="${CACHE_ROOT_VALUE:-$LOCAL_PREFIX/cache}/npm"
    if [ -n "$TOOLS_ROOT_VALUE" ] || [ -n "${CACHE_ROOT_VALUE:-}" ]; then
        mkdir -p "$npm_cache"
        if ! npm_config_cache="$npm_cache" npm install -g --prefix "$LOCAL_PREFIX" @openai/codex; then
            warn "Codex CLI install failed"
        fi
    else
        if ! npm install -g --prefix "$LOCAL_PREFIX" @openai/codex; then
            warn "Codex CLI install failed"
        fi
    fi
}

maybe_install_claude() {
    if command -v claude >/dev/null 2>&1; then
        info "claude found at $(command -v claude); skipping"
        return 0
    fi
    if ask_yes_no "Install Claude Code in ~/.local?" n; then
        if ! curl -fsSL https://claude.ai/install.sh | bash; then
            warn "Claude Code install failed"
        fi
    fi
}

# GitHub CLI: the latest release, in ~/env/bin/gh (on PATH as ~/bin/gh,
# gitignored). Kept current on each run; a gh elsewhere on PATH that is at
# least as new (or any on macOS, where Homebrew keeps it current) is used instead.
# Offline, whatever is installed stays. Then logs gh in when it can.
GH_TOKEN_FILE="$HOME/.config/env/gh_token"

# Prints the version of a gh binary (e.g. 2.83.1), or nothing if it does not run.
gh_version_of() {
    [ -n "$1" ] || return 0
    "$1" --version 2>/dev/null | sed -n '1s/^gh version \([0-9][0-9.]*\).*/\1/p' || true
}

# Prints the latest gh release (e.g. 2.105.0), or nothing when GitHub is out of reach.
gh_latest_version() {
    local url version
    url=$(curl -fsSLI --max-time 20 -o /dev/null -w '%{url_effective}' \
        https://github.com/cli/cli/releases/latest 2>/dev/null) || return 0
    version=${url##*/tag/v}
    case "$version" in
        [0-9]*.[0-9]*) case "$version" in *[!0-9.]*) ;; *) printf '%s\n' "$version" ;; esac ;;
    esac
}

# True if dotted version $1 >= $2.
version_at_least() {
    local a b i x y
    IFS=. read -r -a a <<< "$1"
    IFS=. read -r -a b <<< "$2"
    for i in 0 1 2 3; do
        x=${a[$i]:-0}
        y=${b[$i]:-0}
        if [ "$((10#$x))" -gt "$((10#$y))" ]; then return 0; fi
        if [ "$((10#$x))" -lt "$((10#$y))" ]; then return 1; fi
    done
    return 0
}

# The first gh on PATH that is not ~/env/bin/gh, if any.
other_gh() {
    local candidate ours
    ours=$(resolve_path "$ENV_REPO_DIR/bin/gh" 2>/dev/null || true)
    while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        if [ "$(resolve_path "$candidate" 2>/dev/null || true)" != "$ours" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done <<< "$(type -ap gh 2>/dev/null || true)"
}

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{ print $1 }'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{ print $1 }'
    fi
}

install_gh() {
    local version="$1" os arch asset base tmp_dir sum want target="$ENV_REPO_DIR/bin/gh"
    case "$(uname -s)" in
        Linux) os=linux ;;
        Darwin) os=macOS ;;
        *) warn "no gh build for $(uname -s)"; return 1 ;;
    esac
    case "$(uname -m)" in
        x86_64|amd64) arch=amd64 ;;
        aarch64|arm64) arch=arm64 ;;
        *) warn "no gh build for $(uname -m)"; return 1 ;;
    esac
    base="gh_${version}_${os}_${arch}"
    if [ "$os" = macOS ]; then asset="$base.zip"; else asset="$base.tar.gz"; fi

    tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/env-gh.XXXXXX")
    if ! download_to "https://github.com/cli/cli/releases/download/v$version/$asset" "$tmp_dir/$asset"; then
        warn "gh download failed"
        rm -rf "$tmp_dir"
        return 1
    fi
    if download_to "https://github.com/cli/cli/releases/download/v$version/gh_${version}_checksums.txt" "$tmp_dir/checksums.txt"; then
        want=$(awk -v f="$asset" '$2 == f { print $1 }' "$tmp_dir/checksums.txt")
        sum=$(sha256_of "$tmp_dir/$asset")
        if [ -n "$sum" ] && [ "$sum" != "$want" ]; then
            warn "gh $asset does not match its published checksum; not installing"
            rm -rf "$tmp_dir"
            return 1
        fi
    fi
    if [ "$os" = macOS ]; then
        unzip -q "$tmp_dir/$asset" -d "$tmp_dir" || true
    else
        tar -C "$tmp_dir" -xzf "$tmp_dir/$asset" || true
    fi
    if [ -z "$(gh_version_of "$tmp_dir/$base/bin/gh")" ]; then
        warn "downloaded gh does not run on this machine; keeping the current install"
        rm -rf "$tmp_dir"
        return 1
    fi
    # Copied next to the target first, so the final mv is atomic.
    cp "$tmp_dir/$base/bin/gh" "$target.new"
    chmod 755 "$target.new"
    mv -f "$target.new" "$target"
    rm -rf "$tmp_dir"
    hash -r
    info "installed gh $version in $target"
}

# Prints the gh to use: ~/env/bin/gh if present, else the first one on PATH.
find_gh() {
    if [ -x "$ENV_REPO_DIR/bin/gh" ]; then
        printf '%s\n' "$ENV_REPO_DIR/bin/gh"
    else
        other_gh
    fi
}

maybe_install_gh() {
    local ours="$ENV_REPO_DIR/bin/gh" other other_version ours_version latest
    other=$(other_gh)
    other_version=$(gh_version_of "$other")
    ours_version=$(gh_version_of "$ours")
    latest=$(gh_latest_version)
    if [ -n "$other_version" ] && [ "$(uname -s)" = Darwin ]; then
        info "gh $other_version found at $other; skipping"
    elif [ -z "$latest" ]; then
        if [ -n "$ours_version" ] || [ -n "$other_version" ]; then
            info "gh: cannot reach GitHub to check for a newer release; keeping gh ${ours_version:-$other_version}"
        else
            warn "gh: cannot reach GitHub; skipping the gh install"
        fi
    elif [ -n "$other_version" ] && version_at_least "$other_version" "$latest"; then
        info "gh $other_version found at $other; skipping"
    elif [ "$ours_version" = "$latest" ]; then
        info "gh $latest is current in $ours"
    elif [ -n "$ours_version" ] || ask_yes_no "Install GitHub CLI (gh) in ~/env/bin?" y; then
        install_gh "$latest" || warn "gh install failed"
    fi
    configure_gh_auth
}

# Logs gh in to github.com, from GH_TOKEN / GITHUB_TOKEN or the private file
# ~/.config/env/gh_token (env-deploy forwards the laptop's token there).
# The token only ever travels on stdin.
configure_gh_auth() {
    local gh_bin from
    gh_bin=$(find_gh)
    [ -n "$gh_bin" ] || return 0
    # A stored login, not one borrowed from the token variables.
    if env -u GH_TOKEN -u GITHUB_TOKEN "$gh_bin" auth status -h github.com >/dev/null 2>&1; then
        info "gh: logged in to github.com"
        return 0
    fi
    if [ -n "${GH_TOKEN:-}" ]; then
        from=GH_TOKEN
    elif [ -n "${GITHUB_TOKEN:-}" ]; then
        from=GITHUB_TOKEN
    elif [ -s "$GH_TOKEN_FILE" ]; then
        from="$GH_TOKEN_FILE"
        chmod 600 "$GH_TOKEN_FILE"
    else
        info "gh: not logged in; run: gh auth login -h github.com -p ssh -w"
        return 0
    fi
    if gh_login_from "$from" | env -u GH_TOKEN -u GITHUB_TOKEN \
            "$gh_bin" auth login --with-token -h github.com 2>&1 | sed 's/^/  /' \
        && env -u GH_TOKEN -u GITHUB_TOKEN "$gh_bin" auth status -h github.com >/dev/null 2>&1; then
        env -u GH_TOKEN -u GITHUB_TOKEN "$gh_bin" config set -h github.com git_protocol ssh || true
        info "gh: logged in to github.com with the token from $from"
    else
        warn "gh: login with the token from $from failed; run: gh auth login -h github.com -p ssh -w"
    fi
}

# Writes the token from $1 (a variable name or the token file) to stdout.
gh_login_from() {
    case "$1" in
        GH_TOKEN) printf '%s\n' "$GH_TOKEN" ;;
        GITHUB_TOKEN) printf '%s\n' "$GITHUB_TOKEN" ;;
        *) cat "$1" ;;
    esac
}

# GitLab CLI: the latest release, in ~/env/bin/glab (on PATH as ~/bin/glab,
# gitignored). Kept current on each run; a glab elsewhere on PATH that is at
# least as new (or any on macOS, where Homebrew keeps it current) is used instead.
# Offline, whatever is installed stays. Then logs glab in when it can.
GLAB_TOKENS_FILE="$HOME/.config/env/glab_tokens"

# Prints the version of a glab binary (e.g. 1.138.0), or nothing if it does not run.
glab_version_of() {
    [ -n "$1" ] || return 0
    "$1" --version 2>/dev/null | sed -En '1s/^glab (version )?([0-9][0-9.]*).*/\2/p' || true
}

# Prints the latest glab release (e.g. 1.138.0), or nothing when GitLab is out of reach.
glab_latest_version() {
    local url version
    url=$(curl -fsSLI --max-time 20 -o /dev/null -w '%{url_effective}' \
        https://gitlab.com/gitlab-org/cli/-/releases/permalink/latest 2>/dev/null) || return 0
    version=${url##*/releases/v}
    case "$version" in
        [0-9]*.[0-9]*) case "$version" in *[!0-9.]*) ;; *) printf '%s\n' "$version" ;; esac ;;
    esac
}

# The first glab on PATH that is not ~/env/bin/glab, if any.
other_glab() {
    local candidate ours
    ours=$(resolve_path "$ENV_REPO_DIR/bin/glab" 2>/dev/null || true)
    while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        if [ "$(resolve_path "$candidate" 2>/dev/null || true)" != "$ours" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done <<< "$(type -ap glab 2>/dev/null || true)"
}

install_glab() {
    local version="$1" os arch asset tmp_dir sum want target="$ENV_REPO_DIR/bin/glab"
    case "$(uname -s)" in
        Linux) os=linux ;;
        Darwin) os=darwin ;;
        *) warn "no glab build for $(uname -s)"; return 1 ;;
    esac
    case "$(uname -m)" in
        x86_64|amd64) arch=amd64 ;;
        aarch64|arm64) arch=arm64 ;;
        *) warn "no glab build for $(uname -m)"; return 1 ;;
    esac
    asset="glab_${version}_${os}_${arch}.tar.gz"

    tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/env-glab.XXXXXX")
    if ! download_to "https://gitlab.com/gitlab-org/cli/-/releases/v$version/downloads/$asset" "$tmp_dir/$asset"; then
        warn "glab download failed"
        rm -rf "$tmp_dir"
        return 1
    fi
    if download_to "https://gitlab.com/gitlab-org/cli/-/releases/v$version/downloads/checksums.txt" "$tmp_dir/checksums.txt"; then
        want=$(awk -v f="$asset" '$2 == f { print $1 }' "$tmp_dir/checksums.txt")
        sum=$(sha256_of "$tmp_dir/$asset")
        if [ -n "$sum" ] && [ -n "$want" ] && [ "$sum" != "$want" ]; then
            warn "glab $asset does not match its published checksum; not installing"
            rm -rf "$tmp_dir"
            return 1
        fi
    fi
    tar -C "$tmp_dir" -xzf "$tmp_dir/$asset" || true
    if [ -z "$(glab_version_of "$tmp_dir/bin/glab")" ]; then
        warn "downloaded glab does not run on this machine; keeping the current install"
        rm -rf "$tmp_dir"
        return 1
    fi
    # Copied next to the target first, so the final mv is atomic.
    cp "$tmp_dir/bin/glab" "$target.new"
    chmod 755 "$target.new"
    mv -f "$target.new" "$target"
    rm -rf "$tmp_dir"
    hash -r
    info "installed glab $version in $target"
}

# Prints the glab to use: ~/env/bin/glab if present, else the first one on PATH.
find_glab() {
    if [ -x "$ENV_REPO_DIR/bin/glab" ]; then
        printf '%s\n' "$ENV_REPO_DIR/bin/glab"
    else
        other_glab
    fi
}

maybe_install_glab() {
    local ours="$ENV_REPO_DIR/bin/glab" other other_version ours_version latest
    other=$(other_glab)
    other_version=$(glab_version_of "$other")
    ours_version=$(glab_version_of "$ours")
    latest=$(glab_latest_version)
    if [ -n "$other_version" ] && [ "$(uname -s)" = Darwin ]; then
        info "glab $other_version found at $other; skipping"
    elif [ -z "$latest" ]; then
        if [ -n "$ours_version" ] || [ -n "$other_version" ]; then
            info "glab: cannot reach GitLab to check for a newer release; keeping glab ${ours_version:-$other_version}"
        else
            warn "glab: cannot reach GitLab; skipping the glab install"
        fi
    elif [ -n "$other_version" ] && version_at_least "$other_version" "$latest"; then
        info "glab $other_version found at $other; skipping"
    elif [ "$ours_version" = "$latest" ]; then
        info "glab $latest is current in $ours"
    elif [ -n "$ours_version" ] || ask_yes_no "Install GitLab CLI (glab) in ~/env/bin?" y; then
        install_glab "$latest" || warn "glab install failed"
    fi
    configure_glab_auth
}

# Logs glab in to each host in the private file ~/.config/env/glab_tokens
# (tab-separated "<host>\t<token>" lines; env-deploy forwards the laptop's
# tokens there). Tokens only ever travel on stdin.
configure_glab_auth() {
    local glab_bin host tok login_args
    glab_bin=$(find_glab)
    [ -n "$glab_bin" ] || return 0
    if [ ! -s "$GLAB_TOKENS_FILE" ]; then
        if env -u GITLAB_TOKEN -u GITLAB_ACCESS_TOKEN -u OAUTH_TOKEN \
                "$glab_bin" auth status >/dev/null 2>&1; then
            info "glab: logged in"
        else
            info "glab: not logged in; run: glab auth login"
        fi
        return 0
    fi
    chmod 600 "$GLAB_TOKENS_FILE"
    while IFS=$'\t' read -r host tok || [ -n "$host" ]; do
        case "$host" in ''|'#'*) continue ;; esac
        [ -n "$tok" ] || continue
        if env -u GITLAB_TOKEN -u GITLAB_ACCESS_TOKEN -u OAUTH_TOKEN \
                "$glab_bin" auth status --hostname "$host" >/dev/null 2>&1; then
            info "glab: logged in to $host"
            continue
        fi
        login_args=(--hostname "$host" --stdin --api-protocol https --git-protocol ssh)
        if [ "$(uname -s)" != Darwin ]; then
            login_args+=(--insecure-storage)
        fi
        if printf '%s\n' "$tok" | env -u GITLAB_TOKEN -u GITLAB_ACCESS_TOKEN -u OAUTH_TOKEN \
                "$glab_bin" auth login "${login_args[@]}" 2>&1 | sed 's/^/  /' \
            && env -u GITLAB_TOKEN -u GITLAB_ACCESS_TOKEN -u OAUTH_TOKEN \
                "$glab_bin" auth status --hostname "$host" >/dev/null 2>&1; then
            info "glab: logged in to $host with the token from $GLAB_TOKENS_FILE"
        else
            warn "glab: login to $host with the token from $GLAB_TOKENS_FILE failed; run: glab auth login --hostname $host"
        fi
    done < "$GLAB_TOKENS_FILE"
}

install_julia() {
    local version
    mkdir -p "$HOME/.vim/pack/plugins/start"
    if [ ! -d "$HOME/.vim/pack/plugins/start/julia-vim" ]; then
        git clone https://github.com/JuliaEditorSupport/julia-vim.git "$HOME/.vim/pack/plugins/start/julia-vim"
    fi

    if ! command -v juliaup >/dev/null 2>&1; then
        if ! curl -fsSL https://install.julialang.org \
            | env JULIA_DEPOT_PATH="$JULIA_DEPOT_VALUE" JULIAUP_DEPOT_PATH="$JULIA_DEPOT_VALUE/juliaup" sh; then
            warn "juliaup install failed"
        fi
    fi

    mkdir -p "$JULIA_DEPOT_VALUE/config"
    ln -sfn "$ENV_REPO_DIR/startup.jl" "$JULIA_DEPOT_VALUE/config/startup.jl"
    for version in v1.9 v1.10 v1.11 v1.12 v1.13; do
        mkdir -p "$JULIA_DEPOT_VALUE/environments/$version"
        ln -sfn "$ENV_REPO_DIR/JL_Project.toml" "$JULIA_DEPOT_VALUE/environments/$version/Project.toml"
    done
}

# Installs the packages in pi/packages.txt that pi does not list yet. Needs pi
# itself; package declarations land in pi's settings.json, which pi owns.
find_pi() {
    local managed="${PI_AGENT_DIR:-${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}}/bin/pi"
    if [ -n "$TOOLS_ROOT_VALUE" ]; then
        if [ -x "$LOCAL_BIN/pi" ]; then
            printf '%s\n' "$LOCAL_BIN/pi"
            return 0
        fi
        if [ -x "$managed" ]; then
            printf '%s\n' "$managed"
            return 0
        fi
        return 0
    fi
    if command -v pi 2>/dev/null; then
        return 0
    fi
    if [ -x "$managed" ]; then
        printf '%s\n' "$managed"
    fi
}

# Runs a command without a controlling terminal, so installers that read
# /dev/tty take their non-interactive defaults instead of asking.
run_without_tty() {
    if command -v setsid >/dev/null 2>&1; then
        setsid "$@"
    elif command -v perl >/dev/null 2>&1; then
        perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127' "$@"
    else
        "$@"
    fi
}

# pi's official installer: a managed install under $PI_AGENT_DIR, launched from
# $LOCAL_BIN/pi and upgraded with `pi update`. Node.js comes first from
# ensure_node, because the installer would otherwise fetch its own copy, with
# Homebrew, the system package manager as root, or into ~/.local/share/pi-node.
maybe_install_pi() {
    local pi_bin script fake_home npm_cache
    pi_bin=$(find_pi)
    if [ -n "$pi_bin" ]; then
        info "pi found at $pi_bin; skipping"
        return 0
    fi
    if ! ask_yes_no "Install the pi coding agent in $PI_AGENT_DIR?" y; then
        return 0
    fi
    if ! ensure_node pi; then
        warn "skipping pi"
        return 0
    fi
    script=$(mktemp)
    if [ -n "$TOOLS_ROOT_VALUE" ]; then
        fake_home=$(mktemp -d "$LOCAL_PREFIX/.pi-install.XXXXXX")
        mkdir -p "$fake_home/.local/bin" "$fake_home/.cache" "$fake_home/.config" "$fake_home/.local/share" "$fake_home/.local/state"
        npm_cache="${CACHE_ROOT_VALUE:-$LOCAL_PREFIX/cache}/npm"
        mkdir -p "$npm_cache"
        if download_to https://pi.dev/install.sh "$script" \
            && (
                unset PI_CODING_AGENT_DIR
                export HOME="$fake_home"
                export PATH="$LOCAL_BIN:$fake_home/.local/bin:/usr/local/bin:/usr/bin:/bin"
                export XDG_CACHE_HOME="$fake_home/.cache"
                export XDG_CONFIG_HOME="$fake_home/.config"
                export XDG_DATA_HOME="$fake_home/.local/share"
                export XDG_STATE_HOME="$fake_home/.local/state"
                export npm_config_cache="$npm_cache"
                run_without_tty sh "$script"
            ) </dev/null 2>&1 | sed 's/^/  /' \
            && [ -d "$fake_home/.pi/agent/bin" ] && [ -d "$fake_home/.pi/agent/install" ]; then
            mkdir -p "$PI_AGENT_DIR" "$LOCAL_BIN"
            rm -rf "$PI_AGENT_DIR/bin" "$PI_AGENT_DIR/install"
            mv "$fake_home/.pi/agent/bin" "$PI_AGENT_DIR/bin"
            mv "$fake_home/.pi/agent/install" "$PI_AGENT_DIR/install"
            ln -sfn "$PI_AGENT_DIR/bin/pi" "$LOCAL_BIN/pi"
            hash -r
            info "installed pi in $PI_AGENT_DIR"
        else
            warn "pi install failed"
        fi
        rm -rf "$fake_home" "$script"
        return 0
    fi
    # ~/.local/bin leads PATH (see main), so the installer links pi there and
    # neither touches Homebrew's bin nor offers to edit shell rc files. Without
    # a terminal it skips its menus and its "Start pi now?" prompt.
    if download_to https://pi.dev/install.sh "$script" \
        && run_without_tty sh "$script" </dev/null 2>&1 | sed 's/^/  /'; then
        info "installed pi"
    else
        warn "pi install failed"
    fi
    rm -f "$script"
}

install_pi_packages() {
    local pi_bin installed spec npm_cache
    local -a pi_env
    pi_bin=$(find_pi)
    if [ -z "$pi_bin" ]; then
        return 0
    fi
    npm_cache="${CACHE_ROOT_VALUE:-$LOCAL_PREFIX/cache}/npm"
    if [ -n "$TOOLS_ROOT_VALUE" ] || [ -n "${CACHE_ROOT_VALUE:-}" ]; then
        mkdir -p "$npm_cache"
        pi_env=(PI_CODING_AGENT_DIR="$PI_AGENT_DIR" npm_config_cache="$npm_cache")
    else
        pi_env=(PI_CODING_AGENT_DIR="$PI_AGENT_DIR")
    fi
    if [ -d "$PI_AGENT_DIR/npm/node_modules" ]; then
        installed=$(env "${pi_env[@]}" "$pi_bin" list 2>/dev/null || true)
    else
        installed=""
    fi
    while IFS= read -r spec || [ -n "$spec" ]; do
        case "$spec" in ''|'#'*) continue ;; esac
        if printf '%s\n' "$installed" | grep -Fqx "  $spec"; then
            continue
        fi
        if env "${pi_env[@]}" "$pi_bin" install "$spec" >/dev/null 2>&1; then
            info "installed pi package $spec"
        else
            warn "could not install pi package $spec"
        fi
    done < "$ENV_REPO_DIR/pi/packages.txt"
}

install_tools() {
    maybe_install_neovim
    maybe_install_uv
    maybe_install_codex
    maybe_install_claude
    maybe_install_pi
    install_pi_packages
    maybe_install_gh
    maybe_install_glab
    if [ "$INSTALL_JULIA" = 1 ]; then
        install_julia
    fi
}

# Steps --only can run alone: none needs the answers to the machine
# questions (PY_WD, STORAGE_DIR, Julia) or writes local.sh.
run_step() {
    case "$1" in
        dotfiles) link_dotfiles ;;
        editors) configure_editors ;;
        git) configure_git ;;
        ssh) configure_ssh ;;
        codex) configure_codex ;;
        pi) relocate_pi_agent; configure_pi ;;
        skills) configure_skills ;;
        shell) configure_shell_startup ;;
        macos) configure_macos ;;
        render) configure_render ;;
        install-nvim) maybe_install_neovim ;;
        install-uv) maybe_install_uv ;;
        install-codex) maybe_install_codex ;;
        install-claude) maybe_install_claude ;;
        install-pi) maybe_install_pi; install_pi_packages ;;
        install-gh) maybe_install_gh ;;
        install-glab) maybe_install_glab ;;
        *) die "unknown step '$1' (see --help)" ;;
    esac
}

run_only_steps() {
    local step steps
    IFS=, read -r -a steps <<< "$ONLY_STEPS"
    if [ "${#steps[@]}" -eq 0 ]; then
        die "--only needs at least one step (see --help)"
    fi
    for step in "${steps[@]}"; do
        case " $STEP_NAMES " in
            *" $step "*) ;;
            *) die "unknown step '$step' (see --help)" ;;
        esac
    done
    if [ ! -d "$ENV_REPO_DIR" ]; then
        die "$ENV_REPO_DIR is missing; run bootstrap.sh without --only first."
    fi
    # In bootstrap's own order, so pi's settings.json is in place before
    # `pi install` would create a default one.
    for step in $STEP_NAMES; do
        case ",$ONLY_STEPS," in
            *",$step,"*) run_step "$step" ;;
        esac
    done
}

main() {
    parse_args "$@"
    configure_shell_targets
    check_environment
    check_prerequisites
    PATH="$HOME/.local/bin:$PATH"

    if [ "$ONLY" = 1 ]; then
        TOOLS_ROOT_VALUE="${ENV_TOOLS_ROOT:-$(local_value TOOLS_ROOT)}"
        CACHE_ROOT_VALUE="${ENV_CACHE_ROOT:-$(local_value CACHE_ROOT)}"
        apply_tools_paths
        run_only_steps
        if [ -n "$BACKUP_DIR" ]; then
            info "Replaced files were saved in $BACKUP_DIR"
        fi
        return 0
    fi

    ensure_repo
    LEGACY_PY_WD=$(legacy_py_wd)
    migrate_legacy_links

    configure_machine
    configure_python
    configure_julia
    write_local_config
    relocate_env_repo

    link_dotfiles
    configure_editors
    relocate_editor_servers
    configure_git
    configure_ssh
    configure_codex
    relocate_pi_agent
    configure_pi
    configure_skills
    configure_shell_startup
    configure_macos
    configure_render

    if [ "$SKIP_INSTALLS" != 1 ]; then
        install_tools
    fi

    info ""
    if [ -n "$BACKUP_DIR" ]; then
        info "Replaced files were saved in $BACKUP_DIR"
    fi
    info "Done. Open a new shell to load the environment."
}

main "$@"
