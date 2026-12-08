---
name: slurm-jobs
description: Get interactive Slurm allocations, submit batch jobs and restart chains, run commands inside allocations, monitor queues and job health with the `sjob` CLI from ~/env/bin. Use for any work on a Slurm cluster - installs, data prep, training, sweeps, checking the queue - and to decide what to delegate to a slurm-operator subagent.
---

# Slurm jobs with `sjob`

`sjob` (on PATH; source ~/env/bin/sjob) wraps `salloc`/`sbatch`/`srun`/
`squeue`/`sacct` in independent subcommands. `sjob help` lists them.

Site values are **not** in this repo. They come from `SJOB_*` variables:

| Variable | Meaning |
| --- | --- |
| `SJOB_ACCOUNT` | `--account` (many sites reject jobs without one) |
| `SJOB_PARTITION` | default for `alloc` (an interactive partition) |
| `SJOB_BATCH_PARTITION` | default for `batch` / `chain` |
| `SJOB_TIME` | default walltime |
| `SJOB_NAME_PREFIX` | prefix for job names, e.g. a site naming convention |
| `SJOB_ALLOC_ARGS` | extra args for every allocation, e.g. `--exclusive` or `--gres=gpu:8` |
| `SJOB_STAGE_DIR` | staged batch scripts and logs (use a shared filesystem) |

Set them in one of:

- **default:** the export block in `~/.config/env/cluster.md` (untracked, one per cluster; written
  by `cluster-onboarding`; run `slurm-preflight` before the first job of a session). Load it with
  `eval "$(sed -n '/^```bash/,/^```/{/^```/d;p}' ~/.config/env/cluster.md)"`;
- a repo wrapper, only where a repo has one (exports them and `exec sjob "$@"`);
- `~/.config/env/slurm.sh`: legacy (sjob still reads it).

Check with `sjob config`. Discover site limits with `sjob limits`.

## Allocations

Every job races the queues in the cluster file's race list by default (see "Racing queues" below;
never only one queue). Report the race up front: per racer, queue, job id and state.

```bash
sjob alloc -n myproj.install -t 1:00:00 > out 2>&1 &   # prints JOBID=<id> once granted; poll squeue
sjob run <id> -- nvidia-smi -L               # step on the node with all its CPUs
sjob run <id> --log /path/install.log -- bash scripts/install.sh
sjob run <id> --bg --log /path/train.log -- bash train.sh   # detached; prints PID and LOG
sjob shell <id>                              # human: interactive shell on the node
sjob left <id>; sjob gpus <id>
sjob cancel <id>                             # release it when done
```

`sjob run` passes `--overlap --cpu-bind=none` and all of the node's CPUs, so
dataloaders do not get squeezed onto one core. Several `run` steps can share one
allocation (e.g. install in one, download in another). `--bg` steps survive the
calling shell; their srun exits when the command ends or the allocation expires.

Agents: never block on the queue. Run `sjob alloc ... > out 2>&1 &`, then poll `squeue -u $USER`
every 30-60 s (report every 2-5 min); `out` gets `JOBID=<id>` when granted.

## Batch jobs and restart chains

```bash
sjob batch -t 4:00:00 -n myproj.train train.sh --resume     # staged copy, prints JOBID=<id>
sjob batch -t 0:30:00 --wrap 'python prep.py'
sjob chain 4 -t 4:00:00 -n myproj.train train.sh             # 4 links, each afterany the previous
sjob tail <id> 40; sjob info <id>; sjob hist 2
```

- The script is copied at submit time, so later edits do not change queued jobs.
- Logs go to `$SJOB_STAGE_DIR/logs/%x-%j.out` unless `-o` is given.
- A chain link must be **resumable**: on start, resume from the latest checkpoint if
  one exists, else start fresh; exit 0 when training is already complete so the
  remaining links finish instantly. `afterany` runs the next link even after a
  timeout, which is what you want for walltime-limited training.
- Cancel the rest of a chain with `sjob cancel <id>` for each pending link
  (`sjob q` shows them as `(Dependency)`).

## Monitoring

- `sjob q` for the queue, `sjob info <id>` for one job (state, reason, nodes, stdout).
- Long jobs: confirm launch (log has first steps, `sjob gpus <id>` shows load), then
  poll every 30-60 s and report every 2-5 min, appending to a status file; look at it
  rather than streaming logs. Scan logs with
  `rg -n 'Traceback|CUDA error|NaN|Inf|Killed|OOM' LOG | tail -20`.

## Work pools (`sjob pool`)

For many independent items (a sweep, eval batches, preprocessing shards, downloads), use a
pull-based pool instead of hand-rolled loops: `sjob pool help`. Any Slurm work, not only GPUs.

```bash
sjob pool init [DIR] --slots 8 --slot-bind gpu --max-nodes 4 --race "interactive:2:00:00 batch:4:00:00" \
    [--plugin <repo plugin>] [--scope session|repo|cluster]
sjob pool start DIR                  # driver + watchdog, detached (setsid nohup); refuses a 2nd copy
sjob pool add DIR 010-a train_a.sh   # name sort order = claim order; add any time
sjob pool status DIR; sjob pool alerts DIR [--ack]; sjob pool stop DIR [--drain|--release]
```

- **Scope:** default `session` = one pool per agent session (DIR defaults to
  `$SJOB_STAGE_DIR/pools/s-<session8>-<repo>`; `stop` it when the session's sweep ends). Standing
  pools are allowed with `--scope repo` (name = repo basename) or `--scope cluster` (name `cluster`).
- **Shape:** each node runs SLOTS slot loops; `--slot-bind gpu` gives slot i its own
  CUDA_VISIBLE_DEVICES (`--gpus-per-slot`), `none` only sets POOL_SLOT/POOL_SLOTS. Node shape =
  `--alloc-args` (default SJOB_ALLOC_ARGS). Items needing another shape go in another pool.
- **Item contract:** a bash script run as `cd $POOL_REPO && POOL_DIR=.. POOL_ITEM=.. POOL_SLOT=..
  bash running/<file>`, output appended to `logs/<name>.log`. Exit 0 = done, 75 = requeue (resume
  later; checkpoint before the allocation ends), other = retried once, then `failed/`. A dead
  allocation's items go back to the queue, so long items must be resumable. Header
  `# pool: min_left=30` lowers the minutes left needed to claim it (default `--min-left 45`).
  Items may enqueue follow-ups with `sjob pool add "$POOL_DIR" ...`. `add` records the adding
  session as `# pool-owner: <id>`.
- **Plugin** (repo file, `--plugin`): `ALERT_REGEX`, `ALERT_IGNORE_REGEX`, `PROGRESS_REGEX`,
  `STALL_MIN`, `NO_NODES_MIN`; functions `pool_on_done NAME`, `pool_status_extra`,
  `pool_request_stop NAME ITEMFILE`.
- **Migration:** replacement nodes are filled immediately: running items on allocations with
  < MIN_LEFT left are asked to checkpoint and move as soon as idle slots exist elsewhere; a plugin
  needs `pool_request_stop` for this. The driver (login node, `cd $POOL_REPO`, env `POOL_DIR
  POOL_ITEM POOL_JOB POOL_SLOT POOL_TARGET_JOB`) writes `running/<file>.stop_requested` and calls
  the hook once per item (soonest-ending allocation first, one item per idle slot); the hook must
  return fast and make the item checkpoint and exit 75 (e.g. touch a file the trainer polls).
  Without the hook, items leave at their own deadline; either way the idle replacement node is
  kept for them, and an emptied expiring allocation is released at once.
- **Wake the parent when results land:** `--notify-done REGEX` (pool.env/plugin `NOTIFY_DONE_REGEX`)
  adds one `item_done` alert (msg = last `PROGRESS_REGEX` line) per exit-0 item whose name matches.
- **Alerts:** the watchdog (every 150 s; driver and watchdog restart each other) appends to
  `DIR/alerts.jsonl`: `item_failed`, `item_retry`, `log_alert`, `stall`, `no_nodes`, `pool_done`,
  `driver_restarted`, `watchdog_restarted`, each with `owners` (item alerts: the item's owner; pool
  alerts: the session that owns the pool, else the owners of active items).
- **Waiting:** after the first items pass warmup, nobody polls. An operator subagent calls
  `agent_pause`; the pi `pool-alerts` extension delivers new alerts to the owning main session
  (subagents share its session id but never receive alerts), which wakes it; it resumes the operator
  or handles them itself: `sjob pool alerts DIR`, `sjob pool status DIR`, act, `--ack`.

### Adopt an existing pool dir

A hand-rolled pool with the same layout (`queue/ running/<name>@<jobid>.<slot>.job done/ failed/
retries/ workers/ logs/ races/`) can be adopted in place:

1. Stop its old driver (`touch DIR/DRIVER_STOP`, wait until its pid is gone). Its running workers
   keep going; the new driver doesn't start a second worker on an allocation that has
   `workers/<id>.started`.
2. `sjob pool init DIR --race '...' [--plugin ...]`. The pool name must equal the old one (Slurm
   job names `<prefix><name>.gNNN`); old `POOLNAME=`, `REPO=`, `GPUS=` (→ `SLOTS`, `--slot-bind gpu`)
   and `MIN_LEFT_TRAIN=` are taken over unless you pass `--name/--repo/--slots/--slot-bind/--min-left`.
   Other old lines stay, so old helper scripts that source `pool.env` keep working.
3. Short items that used a suffix rule for less time left need the header `# pool: min_left=N`.
   Per-item env the old worker set (e.g. `NGPU=1`) is now the item's job: add it to queued items
   (write to `tmp/`, then `mv` over) and to whatever generates them.
4. `sjob pool start DIR` from a login node, on the old driver's host if its `driver.pid` remains.

## Delegate to a `slurm-operator` subagent

Hand these to a `slurm-operator` (pi subagent type from `~/env/pi/agents`), not the
main thread, so queue polling and build logs stay out of the main context:

- environment installs and builds (always on compute nodes),
- dataset downloads + extraction,
- launching training / sweeps and babysitting them past warmup,
- restart chains and anything that waits on the queue.

Give it: the project path, the cluster skill to read, the exact goal, whether to
keep or release the allocation, and where to write logs/status. Expect back job ids,
paths and a one-line status.

## Racing queues (default for every job)

Submit the same request to every queue in the cluster file's race list (priority order; skip any
whose walltime/node caps the job exceeds, and never backfill, reservation-only, reserved, admin or
"never" queues). All racers are the same kind: `alloc` everywhere for interactive-style work
(`sjob run` steps), `batch` everywhere for batch scripts; never mix. The per-queue choice
(QOS/partition) is **not** in `SJOB_ALLOC_ARGS`; each racer adds its own. Keep the one that starts
and cancel the rest at once; if several start together, keep the one highest in the race order.

```bash
eval "$(sed -n '/^```bash/,/^```/{/^```/d;p}' ~/.config/env/cluster.md)"
sjob alloc -n myproj.train -t 2:00:00 -- --qos=short > race-short.out 2>&1 &
sjob alloc -n myproj.train -t 2:00:00 -- --qos=normal > race-normal.out 2>&1 &
sjob alloc -n myproj.train -t 2:00:00 -- --qos=long > race-long.out 2>&1 &
squeue -u $USER -n myproj.train          # poll every 30-60 s, report every 2-5 min
sjob cancel <loser-id>                   # each loser, own jobs only
# batch racers (no `--` passthrough): per-command SJOB_ALLOC_ARGS
SJOB_ALLOC_ARGS="$SJOB_ALLOC_ARGS --qos=short" sjob batch -n myproj.train -t 2:00:00 train.sh > race-short.out 2>&1 &
```

**CPU partition 2-min fallback:** do not sit pending on a CPU partition (`cpu` / `cpu_datamover`)
for more than 2 minutes. If a CPU job is still `PD` after 2 min, immediately submit a 1–2 GPU
fractional job on the GPU partition (`--gpus=1` or `--gpus=2`, no `--exclusive`) racing the
cluster's non-backfill queues against the pending CPU job; keep whichever starts first and
cancel the rest.

**CPU partition 2-min fallback:** do not sit pending on a CPU partition (`cpu` / `cpu_datamover`)
for more than 2 minutes. If a CPU job is still `PD` after 2 min, immediately submit a 1–2 GPU
fractional job on the GPU partition (`--gpus=1` or `--gpus=2`, no `--exclusive`) racing the
cluster's non-backfill queues against the pending CPU job; keep whichever starts first and
cancel the rest.

`sjob cancel` refuses `$SLURM_JOB_ID` without `--force`.

## Backfill (only on request, never raced)

Backfill runs only as `sjob batch` (never alloc: a requeued salloc has no script to rerun), with
`--requeue` and the backfill QOS; the script runs the repo's auto-restart launch with the repo
prefs file's Backfill flags. It may pend indefinitely: the cluster file states a max wait; past it,
cancel and report.

```bash
eval "$(sed -n '/^```bash/,/^```/{/^```/d;p}' ~/.config/env/cluster.md)"
SJOB_ALLOC_ARGS="$SJOB_ALLOC_ARGS --qos=<backfill> --requeue" sjob batch -n myproj.train -t 4:00:00 train.sh
```

## Safety

- Never cancel the allocation your shell runs in (`$SLURM_JOB_ID`), nor others' jobs.
- To stop misbehaving work inside an allocation, kill that step's processes, not the job.
- Do not run installs, builds or training on login nodes.
- Stage or clean large trees with `fast-cp SRC DST` / `fast-rm PATH...` (multithreaded, all
  allocation CPUs) as a compute-node step, not `cp -r` / `rm -rf`; `fast-rm --dry-run` first.
- Measure or search big trees with `fast-du PATH... --depth 1` / `fast-find PATH... --name GLOB`
  (multithreaded) as a compute-node step, not plain `du` / `find`.
