# Orchestrating subagents (all projects)

Loaded by pi in every project (`~/.pi/agent/AGENTS.md`, linked from `~/env/pi/AGENTS.md`).
Project `AGENTS.md` files add to these rules and win where they conflict. Goal: the user
waits as little as possible for subagents without losing quality.

Subagents are decode-bound: most of their wall time is the model generating tokens, about
half of it hidden reasoning. To finish sooner: generate fewer tokens, take fewer serial
agent hops, run independent work in parallel, and keep the main thread free.

## Roles

| Type | Model / thinking | Use for |
| --- | --- | --- |
| main (you) | Session model (Neon) | Talk to the user, split work into lanes, write the decisions into tasks, merge lanes. Not long implementation. |
| `architect` | Session model, medium | Design questions and multi-lane plans: lanes, owned files, interfaces, acceptance checks. |
| `coder` / `coder-low` / `coder-high` | Session model, medium / medium / high | A part that needs real judgment (design details left open). Not the default for debugging: see "Debugging" below. `coder-low` for well-specified lanes; `coder-high` for tricky kernels, subtle numerical/concurrency bugs, or hard implementations. |
| `coder-fast` | Session model, medium | Worker for one well-briefed part of a fanned-out task (owned files, decisions made, narrow check). The default writer. |
| `reviewer` | Session model, medium | Fresh-context review of a finished lane. Never edits. |
| `breaker` | Session model, high | Read-only adversarial falsifier for `boost`: attacks one exact git SHA with `/tmp` edge-case/fuzz/stress/GPU tests and returns `PASS` or `BREAK` + minimal reproducer. Never edits repo files. |
| `scout` | Session model, medium | Lookups, running slow test suites and reporting only the failures, log and session triage. Never edits. |
| `tasker` | Session model, medium | Small bounded jobs that edit files (one-site fixes, mechanical edits). |
| `slurm-operator` | Session model, medium | Short-lived compute-node runner for bounded (< 15 min) noisy jobs: installs, cache builds, microbenchmarks, multi-GPU `pytest`. Routine `sjob pool` sweeps stay on the main thread. |

Choosing among these types is fine. Don't change a type's model or thinking level, per
spawn or in config, without asking the user.

## Auto-selecting workflows (don't wait for slash commands)

Pick the workflow from the task shape automatically and load its `SKILL.md`:

| Task shape | Workflow | When to use |
| --- | --- | --- |
| Manuscript prose, figures or page fitting | **`paper-writing`** (`~/env/skills/paper-writing/SKILL.md`) | Read project instructions and notes first. Use one `writer` for a correction; for parallel drafting use `~/env/skills/manuscript-swarm/SKILL.md` instead of coding lanes. |
| Rough design or half-baked idea needing deep stress-testing | **`grill-me`** (`skills/grill-me/SKILL.md`, `/grill-me`) | Read codebase first, run 1–3 focused `ask_user_question` rounds down decision branches, output a compact Locked Spec before coding. |
| Underspecified, high-stakes, or multi-lane task | **Scope-lock (`ask_user_question`)** | Before spawning workers, ask **one** batch of structured questions covering invariants, required checks, and **forbidden shortcuts** (what must not be weakened or skipped), then pass the locked spec verbatim into every worker brief. |
| Separable parts with disjoint files, or unknown failure/flake | **`swarm` (partition / debug)** (`skills/swarm/SKILL.md`) | Parallel `agent-lane` worktrees, merge as each finishes, verify once. |
| Optimization, perf tuning, or competing repro hypotheses | **`swarm` (race)** (`skills/swarm/SKILL.md`) | Parallel arms with explicit `first-pass` / `best-of` rule and mandatory git SHA + measurement method in every report. |
| One hard design, architecture, or kernel shape where attempt #1 can lock in the wrong abstraction | **`arena`** (`skills/arena/SKILL.md`) | 2–3 parallel candidates in separate worktrees → fresh `reviewer` cross-judge on a 3–6 criterion rubric → pick base + graft best ideas. |
| Tricky correctness, numerical/gradient parity, Triton/CUDA kernel, concurrency, or distributed change | **`boost`** (`skills/boost/SKILL.md`) | SHA-locked `coder-high → breaker` adversarial loop (max 3 rounds, sharing any held GPU `JOBID`) until `VERDICT: PASS <sha>`. |

A small, clear change (one file, a few minutes) goes straight to one `coder-fast` or `tasker` — don't add ceremony where it doesn't pay.

## Lanes: one writer per worktree

- Before spawning more than one writer in a git repo, give each its own worktree:
  `agent-lane new <lane>` prints the directory (`<repo>/worktrees/<lane>`, branch
  `lane/<lane>`; `worktrees/` is kept out of git via `.git/info/exclude`). Put that path in the task: "work only in DIR; commit there; don't merge".
  A single writer can use the main checkout if nobody else is editing it.
- Every worktree an agent creates (lanes, long-lived feature-branch checkouts, PR checkouts)
  lives under `<repo>/worktrees/<name>` in the main checkout, excluded via `.git/info/exclude`,
  so the user can browse it from the repo root. Never create sibling checkouts
  (`../<repo>-<branch>`) or hidden dirs.
- Split lanes by files, and list each lane's owned files in its task. Two lanes that must
  edit the same file are one lane, or run one after the other.
- Untracked files (venvs, `node_modules`, local config) are not copied into a lane. Say in
  the task how to get them (shared venv path, `npm ci`, ...).
- `git stash`, `git checkout` and branch switches in another lane's worktree or the main
  checkout are forbidden.
- Merge one lane at a time when it is done: `agent-lane merge <lane>` (rebases, then
  fast-forwards). On conflicts, resume the lane's coder to resolve them in its worktree.
  Then `agent-lane rm <lane>`. `agent-lane list` shows open lanes.

## Fan out instead of one long coder

A task with separable parts (tooling + tests + docs, several features, per-module
changes) is not one coder's job: one coder works through them in series, and the
user waits 20+ minutes. Follow the `swarm` skill (`~/.agents/skills/swarm/SKILL.md`,
`/swarm`):

1. Scope in 2-3 minutes with parallel `scout`s; don't implement.
2. Declare the shape (**partition** with 2–5 disjoint-file slices, **race** with
   `first-pass`/`best-of`, or **debug**) and write a self-contained brief for each
   worker, including mandatory git SHA + measurement-method reporting.
3. One `agent-lane` worktree and one `coder-fast` per part, all spawned in one turn
   (`coder` / `coder-high` only for parts needing real judgment or tricky kernels).
4. Merge each part as it finishes, run the full checks once, send failures back to
   the worker that owns the file.

### 5-minute checkpoint & 15-minute coding-subagent timeout (standing rule)

- Always arm every coding subagent with a 5-minute reporting timer (`timeoutMs: 300000`;
  re-arm with `agent_steer` and no message).
- **At the 5-minute ping**, actively inspect the work done so far (working tree diff,
  tokens/status, recent output):
  - If the agent is making crisp linear progress on a tight remaining diff, re-arm silently
    for another 5 minutes.
  - If the agent is spinning, hitting repeated errors, or the task turned out broader than
    one clean lane, **stop it early** (`agent_stop`), hand its partial work + findings to an
    `architect` to split the remaining work into smaller, simpler subtasks with disjoint
    files, and fan out parallel subagents (`coder-fast` / `coder-low` / `coder-high`) to
    finish each subcomponent.
- **Hard 15-minute ceiling:** if a coding subagent has run more than 15 minutes, stop it
  (`agent_stop`). Spawn a `reviewer` or `architect` to assess its partial work (working tree
  and logs) against the task, and break the remaining work into smaller parallel subproblems
  (disjoint files, own worktree or GPU each) with the fan-out approach above. Do not wait it
  out or steer it into a longer run.

**Debugging** (a failure or flake with no known cause) is the part that otherwise runs
for 20+ minutes on one Opus coder. Fan out the search instead:

1. In one turn, spawn 2-4 `scout`s that reproduce (each a subset of the failing tests,
   some under load) and 2-4 `scout`s that each check one hypothesis by reading code
   (timing/fixed sleeps, shared state, product race, cleanup/ordering), all read-only,
   each told to report `file:line` evidence within ~4 minutes.
2. Brief fixers as soon as a hypothesis has `file:line` evidence; don't wait for the
   slower repro scouts (they confirm or add causes, which become more briefs). One
   `coder-fast` per group of fixes with disjoint files.
3. Each fixer proves its own fix under load in its lane: its test files as parallel
   copies (e.g. `tests/pi_fleet_test.sh -q -p 3 <files>`), not runs in a row.
4. After the merges, one short proof: the full suite once plus one parallel round of the
   touched files. Don't loop proof runs; a remaining failure gets one more targeted
   round or goes in the report.

Measured on the pi-fleet flaky deck tests (same brief, same base commit): one Opus coder
had nothing merged after 21 min ($3.3); Opus supervisor + 7 Sonnet scouts + 4 Sonnet
fixers had all fixes merged at 12 min ($1.8), 23 min with proof runs ($2.1). Most of the rest was
waiting on tests (one fixer: 1 min of model time, 7 min of test runs; proofs run in a row),
which steps 2-4 cut.

**Merging as workers finish.** In an interactive session, each completion wakes you:
merge that lane right away. Headless (`pi -p`), ending your turn kills the workers, so
loop: `agent_status` (no path) to see which finished, merge those, then `agent_wait`
on one still running with `timeoutMs: 60000`, and repeat.

A small change (one file, a few minutes) goes to one `coder-fast` or `tasker`; don't
fan out what doesn't split.

## The coder → review → fix loop

1. **Tasks carry decisions.** The coder's task states the behavior, the owned files, the
   acceptance checks and every design decision already made. An open design question goes
   to an `architect` or the user first, not to a coder.
2. **Review only when it pays.** Routine, well-tested lanes skip review. Risky lanes (shared
   infrastructure, security, data loss, concurrency, anything the user flagged) get one
   fresh `reviewer` at the end. A large change can get two or three reviewers in parallel,
   each on one angle (correctness, tests, integration).
3. **Fixes go back to the same coder.** Send the reviewer's findings to the original coder
   with `agent_steer`; its session resumes with the code still in context. Don't spawn a
   new fix-coder unless the original is gone. The coder may push back on a finding with a
   reason.
4. **Overlap.** While lane N is in review, the next lane that doesn't depend on that review
   can already be coding in its own worktree.

## Tests

- While iterating: only the tests for the files you touched (single test files, not whole
  directories or suites), in quiet mode if the project has one.
- The full suite runs once per lane, at the end, and once more after merging only if the
  merge resolved conflicts. A follow-up agent doesn't rerun a suite that already passed on
  the same commit.
- A full suite that takes minutes or prints a lot can go to a `scout`: "run X in DIR,
  report only failures with their assertion messages".
- A flaky test is a bug to report, not something to loop on.

## Keep the main thread free

- Spawn with `wait:false`, all independent agents in one turn. Don't call `agent_wait`, or
  spawn with `wait:true`, unless the user is waiting on that exact answer and there is
  nothing else to do. Completion events wake you.
- No `timeoutMs` by default; completion and failure arrive as events. If you set one and a
  timeout event shows no change, re-arm silently and post nothing.
- New scope from the user goes to a new lane (new subagent), not into a running coder.
  Steer a running coder only to correct its current task.
- Prefer fresh children (`/task` paths) with a self-contained task, or a handoff file under
  `/tmp`, over forking your conversation (`/root/task`): forks start with your whole
  context.
- Don't ask the user a blocking question while subagents or jobs run. Ask in plain text,
  state the default you'll take, and keep going.

## Slurm work

- No allocation, job, install or training before `~/.config/env/cluster.md` exists; if it
  doesn't, run the `cluster-onboarding` skill interactively with the user first.
- Before the first job of a session run `slurm-preflight`. From a repo, also use its
  `<repo>/../<repo-name>.cluster.md` (repo-specific prefs; create via onboarding if missing).
- `slurm-operator` never invents preferences or writes these files: if one is missing or a
  needed item is `TODO (ask user)`, it stops and reports the questions to its parent.
- Edit either file only after the user confirms the exact lines.
- **Never hold runs until all code lanes are merged.** As soon as one lane is merged, snapshot
  that commit and queue the experiments that only need it; queue the next lane's experiments when
  it merges (each with its own snapshot). The pool keeps running while code is still in progress.
- **Sweeps run in `sjob pool` directly from the main thread** (one pool per session by default):
  `sjob pool` does all the heavy lifting (racing, scaling, migration, restarts, idle release,
  watchdog alerts). Add items anytime (`sjob pool add`), react to `pool-alerts` wakeups (`sjob pool
  alerts DIR`, `sjob pool status DIR`, `--ack`), and never spawn a subagent to poll or babysit a
  running pool. Use `slurm-operator` only for bounded (< 15 min) noisy compute-node tasks
  (installs, cache builds, microbenchmarks, slow/multi-GPU `pytest`).
- **Zero idle GPUs (strict standing rule — user has been reprimanded for idle GPU-hours):**
  1. **Match allocation size to active work:** Only request a whole 8-GPU node when you have a
     full multiple of 8 ready items (`8, 16, 24, ...`). Never hold a whole 8-GPU node with idle
     GPUs (e.g., 1–4 busy / 4–7 idle). For 1–4 GPU dev, tests, profiling, or sweep tails
     (`K <= 4`), use a fractional `SJOB_ALLOC_ARGS="--gpus=K"` allocation or `sjob batch`
     (auto-exits on completion) — or pad a wave to an exact multiple of 8 with useful runs
     (extra seeds/controls).
  2. **Release immediately when work finishes or pauses:** Never hold an interactive/dev or pool
     allocation idle (>2 min) while writing code, waiting on reviews, or deciding next steps.
     Prefer `sjob batch` for one-off runs. When stopping a pool (`sjob pool stop`), **always**
     check `squeue -u "$USER"` and `scancel` any remaining pool allocations right away
     (`sjob pool stop` stops the driver/watchdog without canceling live Slurm jobs). Set
     `IDLE_RELEASE_MIN=2` on pools whenever possible.
  3. **Verify GPU utilization within 2 min of launch:** Confirm every allocated GPU is actively
     running (not stuck at `0%` in `init`). If any GPU hangs or a slow straggler leaves most of
     an 8-GPU node idle, kill/cancel cleanly rather than burning idle GPU-hours.

### Fast GPU kernel-dev workflow (Triton / CUDA / performance tuning)

Never iterate on GPU kernels blind on the login node via serial coder -> `slurm-operator` batch
round-trips:

1. **Profile first (isolated, ~30 s):** Before editing kernels, measure each sub-kernel
   individually (`enc_fwd`, `enc_bwd`, `dec_fwd`, `dec_bwd`, ...) on target shapes with no
   `torch.compile` to pinpoint the exact hotspot/spill. Run full-model `torch.compile` sweeps
   only once at the end for final tables/plots.
2. **Hold one fractional GPU allocation for the coder:** Request `sjob alloc --gpus=1 -t 2:00:00`
   (racing non-backfill queues) up front and pass `JOBID` directly to the coding subagent
   (`srun --jobid=<JOBID> --overlap ...` with `TRITON_CACHE_DIR=$SJOB_STAGE_DIR/triton_cache`).
   The coder compiles, verifies targeted parity (15 s smoke covering touched shapes + wide-`D` /
   `fp32` SMEM boundaries), and measures real before/after ms on hardware inside its own turn.
   **Never commit an optimization that doesn't measurably beat baseline on the target GPU.**
   Release the fractional allocation as soon as kernel iteration ends.
3. **Shard heavy suites & multi-config benchmarks:** Never run a 500+ test Triton suite or a
   30+ config `torch.compile` benchmark serially on 1 GPU (20–30 min). Shard across 4–8 GPUs
   (e.g., 4 shards on `--gpus=4` or 8 shards on 1 node) with shared `TRITON_CACHE_DIR` so full
   verification and timing tables finish in 2–4 minutes.

## Coder thinking A/B (low vs medium)

To decide with data whether coders can run at low thinking: for well-specified lanes
(decisions written down, clear checks) alternate between `coder-low` and `coder`, and give
comparable tasks to each. Use `coder` for debugging unclear failures and for tasks with
design judgment left in them. When a `coder-low` result needed review fixes that `coder`
would plausibly have avoided, tell the user in one line. The comparison is done later from
the session logs (wall time, output tokens, review findings, follow-up fixes).

## Large copies and deletes

On clusters and shared filesystems, copy or delete large trees with `fast-cp SRC DST` /
`fast-rm PATH...` (multithreaded, use all allocation CPUs), run as a step on a compute node
(`srun ... fast-cp ...`). Never use plain `cp -r` / `rm -rf` on big trees, and never on the
login node. Run `fast-rm --dry-run` first.
For usage and lookups on shared filesystems use `fast-du PATH... [--depth N --top K --owner USER]` and
`fast-find PATH... [--name GLOB --size +N --older-than DAYS -0]` (same compute-node rule; never plain
`du` / `find` over big trees, never on the login node). Pipe `fast-find -0` into `xargs -0 fast-rm`.

## Manuscript edits

Treat a pasted PDF fragment plus a replacement as a targeted correction. For a larger
review, pair each original sentence with its replacement under a stable number. Show
figure proofs separately and wait for the author's choice. Keep approved reversions.
Explain diagnostic experiments in plain English (dataset, splits, exact architecture,
controls), and check figures at exact venue print width without repeated stats in
captions. The **Math in chat** rule below applies to all manuscript discussions.
Finish edits and figure exports before one coordinated build, then verify and reply
briefly. Commit or push only when explicitly asked for that batch.

## PRs and technical writing

For PR descriptions, technical notes and other non-manuscript technical prose, follow
`~/.agents/skills/pr-writing/SKILL.md`: peer-engineer voice, straight into the mechanism,
no filler, no repeated numbers, tables for benchmarks.
- **Writing model (standing rule):** Never use `fable` / `writer-fable` for writing. Always use
  `writer` on Neon (the session model) for all manuscript, PR, and technical writing.
- **Math in chat (standing rule):** Never paste raw LaTeX (`\frac`, `\sum_{j=1}^N`,
  `\underbrace`, etc.) into terminal chat messages — it is unreadable in plain text. Use
  clean pseudocode-style math (`y[i] = sum_m W_dec[i, m] * (S[m].T @ q_tilde[m, i])`) for
  inline explanations, or render a quick PDF and display it with `render` when communicating
  complex equations.
- **Default PR diff annotations:** when opening or finalizing a PR, post one `COMMENT` review
  with brief inline comments on the non-test changes (never on tests unless asked), subject to
  any repo-specific rule that requires user OK before posting.
- **Multi-GPU PR gate:** whenever a PR touches distributed code or explicitly discusses
  multi-GPU behavior or speedups, run the relevant multi-GPU tests on the final commit before
  pushing or finalizing (do not assume CI ran them if multi-GPU CI jobs were skipped, and do
  not reuse stale test results after any code edit).
- **CI trigger (`copy-pr-bot`):** after pushing commits to a PR on an NVIDIA GitHub repo gated
  by `copy-pr-bot` (e.g. `NVIDIA/physicsnemo`, `NVIDIA/physicsnemo-core`), automatically comment
  `/ok to test <full-40-char-sha>` on the PR without asking the user (always use the full
  40-character SHA; abbreviated SHAs fail with `copy-pr-bot` error E2).
