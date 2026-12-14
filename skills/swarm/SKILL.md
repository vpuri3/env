---
name: swarm
description: Unified parallel fan-out and race workflow across isolated git worktrees. Supports partition mode (disjoint files, merge as each finishes), race mode (parallel variants or hypotheses with first-pass / best-of selection and mandatory SHA + measurement method), and parallel debugging.
---

# Swarm (Partition, Race, and Parallel Debug)

Optimize for wall-clock time: `/root` plans, briefs, merges, and verifies; workers execute
in parallel in isolated `agent-lane` worktrees.

## Phase 1: Frame & Scope (2–3 min)

1. Read only what you need to split or frame the work. Send lookups and slow commands to
   parallel `scout`s (`wait: false`). Don't implement anything yourself.
2. Declare the **shape** and **done predicate** up front:
   - **Partition** — 2–5 slices with **disjoint files** (parts that touch the same file are
     one slice, or run sequentially).
   - **Race** — N parallel workers on the same goal (e.g. kernel/perf optimizations, flaky
     repros, competing approaches). Declare the selection rule up front:
     `first-pass`, `best-of` (with metric), or `rank-all`.
   - **Debug** — unknown failure or flake: 2–4 `scout`s reproducing subsets (some under
     load) + 2–4 `scout`s each checking one code hypothesis (`file:line` evidence in ~4 min).
3. If the task is underspecified or high-stakes, lock invariants, required checks, and
   **forbidden shortcuts** first via one `ask_user_question` batch.

## Phase 2: Fan Out (one turn)

- Create one worktree per writing worker: `agent-lane new <part>`.
- Spawn all independent workers in **one turn** (`wait: false`, `timeoutMs: 300000`):
  - `coder-fast` / `coder-low` for well-briefed slices; `coder` / `coder-high` for tricky
    judgment or kernel work; `scout` for read-only repro/hypotheses.
- Every worker brief is **self-contained** (workers don't see this conversation):
  - Worktree path ("Work only in `<lane dir>`"), owned files (and files not to touch).
  - Locked decisions, invariants, forbidden shortcuts, and shared commands/conventions.
  - Narrow verification check (single test file or name filter; never the full suite).
  - **Mandatory reporting contract:** every worker must report `PASS`, `ISSUES`, or
    `BLOCKED`, its exact git commit **SHA**, and — for any benchmark/timing/parity check —
    the exact **measurement method** (command, shapes, sample count, GPU/device).
- **Debugging flow:** brief `coder-fast` fixers as soon as any hypothesis has `file:line`
  evidence (don't wait for slow repro scouts). Each fixer proves its fix under load in its
  lane with parallel copies (`-p 3`), not serial runs.
- **5-min checkpoint / 15-min ceiling:** at the 5-min ping, inspect diff/output; if making
  crisp progress, re-arm silently (`agent_steer` with `timeoutMs: 300000` only). If
  spinning, stop early and split further. Never let a coding worker run past 15 min.

## Phase 3: Aggregate & Merge As Workers Finish

- **Validate reports:** drop any result missing its required git SHA or measurement method
  and resume (`agent_steer`) that worker once to supply it; after a second miss, record a
  gap (a gap never counts as a pass). Proceed with N−1 on dropouts and note them.
- **Partition mode:** merge each lane as soon as it finishes (`agent-lane merge <part>`,
  then `agent-lane rm <part>`). On rebase conflicts, resume the owning worker to resolve
  them in its lane. Never hold experiments until all lanes merge — queue each lane's
  experiments as soon as it lands.
- **Race mode:** apply the declared selection rule (`first-pass` cancels losers and lands
  the winner; `best-of` compares verified SHAs/metrics, lands the winner, and removes
  losing lanes).

## Phase 4: Verify Once & Report

- Run the full suite once after the last merge (plus one parallel round of touched test
  files for flake fixes), or delegate noisy suites to a `scout`. Do not loop proof runs.
- Send any failure back to the owning worker (`agent_steer`). Review with a fresh
  `reviewer` (or run `boost`) only if the change is risky.
- **Report:** compact result table (slice/arm, worker, SHA, verdict/metric), commits
  merged, check results, and any dropouts/gaps or flagged risks.

*(Interactive session: end your turn while workers run; completion events wake you.
Headless `pi -p`: loop `agent_status` → merge finished → `agent_wait` with `timeoutMs: 60000`.)*
