---
name: env-deploy
description: "Deploy or update the ~/env dotfiles repo on a remote cluster with ~/env/bin/env-deploy (runs on the laptop, installs the ssh key, clones/updates ~/env on the cluster and runs bootstrap.sh). Use when asked to set up, update, sync, redeploy or probe ~/env on a cluster, or to debug a failed env-deploy run. For a cluster that has no config yet, use env-add-cluster first."
---

# Deploy ~/env to a cluster

`env-deploy` runs on the laptop, never on the cluster. It reads per-cluster
values from `~/.config/env/clusters/<cluster>.sh` (private, not in the repo).

## Before you start

1. List the known clusters: `ls ~/.config/env/clusters/`. If the one asked for
   is missing, switch to the `env-add-cluster` skill.
2. Read that file to see its `SSH_HOST`, `PY_WD` and `STORAGE_DIR`. Don't paste
   its values into anything committed to ~/env (the repo is public).
3. Make sure the cluster gets what you expect. env-deploy deploys
   **`origin/<current branch>`**, not the local working tree:
   ```bash
   git -C ~/env status --short --branch
   git -C ~/env log --oneline -1 origin/$(git -C ~/env branch --show-current)
   ```
   Unpushed commits will **not** reach the cluster. Push them first, but only
   if the user agreed to push.

## Run it

```bash
~/env/bin/env-deploy <cluster> --probe   # read-only: host, paths, disk, quotas, key status
~/env/bin/env-deploy <cluster>           # install key if needed, clone/update, bootstrap
```

- **Probe first** for a cluster you haven't deployed recently. It changes
  nothing except installing the ssh key when key login fails.
- **The real deploy is interactive.** It runs `ssh -t` and `bootstrap.sh`
  asks questions, with defaults pre-filled from the cluster file. It may also
  ask for a password once (one shared ssh connection). Run it where the user
  can answer: tell them the command, or run it in a tmux window
  (`tmux new-window -n deploy '~/env/bin/env-deploy <cluster>; read'`). Don't
  run it through a non-interactive tool call that cannot take input.
- **To update every cluster**, loop over the files one at a time, each
  interactive. Ask before doing all of them.

## Read the output

| Line | Meaning |
| --- | --- |
| `== key login to X already works` | fine |
| `== installing ~/.ssh/id_ed25519.pub on X` | first deploy; a password prompt follows. Override the key with `ENV_DEPLOY_KEY=` |
| `key login still fails; X may not accept keys` | the cluster may require passwords or 2FA; deploy still works over the shared connection |
| `local ~/env differs from origin/<branch>` | unpushed or unpulled commits; the cluster gets origin |
| `== forwarding your gh token to X` | the laptop's `gh auth token` went (over ssh stdin) to the cluster's `~/.config/env/gh_token`, mode 600; bootstrap's `install-gh` step logs gh in with it |
| `could not forward the gh token` | harmless; log in on the cluster with `gh auth login -h github.com -p ssh -w` |
| `== forwarding your glab token(s) to X` | the laptop's `glab` host tokens went (over ssh stdin) to the cluster's `~/.config/env/glab_tokens`, mode 600; bootstrap's `install-glab` step logs glab in with them |
| `could not forward glab tokens` | harmless; log in on the cluster with `glab auth login` |
| `== forwarding ~/PATH to X` | forwarded `~/.pi/agent/models.json` or an entry from `~/.config/env/forward_files` over ssh stdin, mode 600 |
| `== bootstrapping ~/env (branch B) on X` | handed over to bootstrap.sh on the cluster |

## Forwarded private config & pi defaults

Before running `bootstrap.sh`, `env-deploy` forwards private laptop state over
ssh stdin (umask 077, mode 600, never on a command line):

- **`~/.pi/agent/models.json`** (if present) — custom pi providers and models.
- **`~/.config/env/forward_files`** (if present) — one path relative to `$HOME`
  per line (`#` comments and blank lines ignored; e.g. `.config/env/api_key`),
  written to the matching path under `$HOME` on the cluster.
- **pi default model** — `defaultProvider` and `defaultModel` from the laptop's
  `~/.pi/agent/settings.json` are passed via `ENV_PI_DEFAULT_PROVIDER` and
  `ENV_PI_DEFAULT_MODEL`, and `bootstrap.sh` applies them to the cluster's
  `~/.pi/agent/settings.json`.

## GitHub CLI login

If `gh auth token` works on the laptop, env-deploy copies the token to the
cluster's `~/.config/env/gh_token` (umask 077, through stdin, never on a
command line or in output) before bootstrap runs. Bootstrap installs gh in
`~/env/bin/gh` and runs `gh auth login --with-token` with it unless gh is
already logged in there. No gh login on the laptop means no forwarding; then
bootstrap prints `gh auth login -h github.com -p ssh -w` for the user to run.
Never print, paste or commit the token. To refresh only gh on a cluster after
deploying: `ssh <SSH_HOST> '~/env/bootstrap.sh --defaults --only install-gh'`.

## After deploying

- Verify on the cluster:
  ```bash
  ssh <SSH_HOST> 'cat ~/.config/env/local.sh; git -C ~/env log --oneline -1'
  ```
- New shells pick up the changes. Existing tmux panes on the cluster keep
  their old environment until reopened.

## Common failures

| Symptom | Cause / fix |
| --- | --- |
| `no ~/.config/env/clusters/<c>.sh` | not set up yet: use `env-add-cluster` |
| `SSH_HOST is not set` / `PY_WD is not set` | fill in the cluster file |
| bootstrap: `running inside a batch job (compute node)` | `SSH_HOST` points at a compute node or the shell is in an allocation; use a login node alias |
| bootstrap: `stdin is not a terminal` | it was run without a tty; run env-deploy from a real terminal |
| `PY_WD is on temporary storage` | pick project space, not scratch, `/tmp` or a node-local disk (`--probe` shows each path's disk) |
| `git clone` fails on the cluster | `--probe` prints `github: unreachable`; the cluster has no outbound HTTPS, so a proxy is needed. Ask the user |
| stuck at the ssh connection | VPN or a 2FA prompt; a stale master can be closed with `ssh -o ControlPath=~/.ssh/cm/%C -O exit <SSH_HOST>` |
| home quota full | rerun the deploy and accept moving `~/.cursor-server` / `~/.vscode-server` into `STORAGE_DIR` |

## Don't

- Edit `~/.config/env/local.sh` on the cluster by hand to fix values. Fix the
  laptop's cluster file and redeploy, so they stay in sync.
- Run `bootstrap.sh --defaults` on a cluster without being asked. It accepts
  every default, including tool installs.
