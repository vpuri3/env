---
name: arena
description: Spawn N parallel candidates in isolated worktrees on one hard design, architecture, or kernel optimization problem, cross-judge them with a fresh read-only reviewer against an explicit 3-6 criterion rubric, pick the winning base, and graft the strongest parts of the losers into it.
---

# Arena (Parallel Candidates → Cross-Judge → Graft)

Use this workflow when a single attempt at a non-trivial design, architecture, tricky
refactor, or kernel optimization could lock in the wrong shape — and comparing 2–3
independent attempts pays for itself.

## Phase 1: Frame (before spawning anything)

1. **Define the artifact** each candidate must produce (code patch, kernel variant, design doc).
2. **Write a concrete rubric (3–6 gradeable criteria)** — e.g., correctness/invariants, API simplicity, measured GPU latency/SMEM, extensibility, test coverage.
   - Keep the rubric for the judge and picker; candidates see only the task, invariants, and checks (and optional distinct design hints if you want diverse directions).
3. **Create N isolated worktrees** (typically N = 2 or 3):
   `agent-lane new arena-<slug>-1`, `arena-<slug>-2`, ...

## Phase 2: Fan Out Candidates

- Spawn all N candidates in **one turn** (`wait: false`, `timeoutMs: 300000`) using `coder` or `coder-high` (one per worktree).
- Each candidate brief includes:
  - Its worktree path and owned files.
  - The task, invariants, forbidden shortcuts, and verification command (plus `JOBID` / measurement method if benchmarking).
  - Instruction to commit its solution on its lane branch and return a short rationale naming alternatives considered and rejected, plus the commit SHA and check/benchmark results.
- If a candidate drops out or fails, proceed with N−1 and note the dropout.

## Phase 3: Cross-Judge

- Once candidates finish, spawn **one fresh read-only `reviewer`** (`/arena-judge-<slug>`, `wait: false`) with:
  - The rubric (3–6 criteria).
  - Each candidate's worktree path + commit SHA (labeled `candidate-1`, `candidate-2`, ...).
  - Instruction to score every candidate criterion-by-criterion with concrete `file:line` evidence, recommend a winning base, and list 1–2 specific ideas from each losing candidate worth grafting.

## Phase 4: Pick Base & Graft

1. Inspect the cross-judge's rubric table and verify any disagreements directly in the diffs.
2. **Pick one base** (prefer the cleanest boundary / strongest invariant preservation on ties).
   - If candidates converged on essentially the same shape, ship the cleanest one without grafting.
   - If they wildly diverged because the prompt was under-specified, stop and re-frame instead of averaging.
3. **Graft cleanly:** resume the winning candidate's coder via `agent_steer` (or edit in the winning worktree) to fold in the 1–2 strongest ideas from the losers cohesively — never copy-paste mechanically.
4. **Verify once** on the synthesized result (or hand the winning SHA to `boost` if high-risk).

## Phase 5: Land & Report

- Merge the winning lane (`agent-lane merge arena-<slug>-<winner>`) and remove **all** arena lanes (`agent-lane rm ...`).
- Report: rubric table, winning base and why, each graft with its source candidate, what was rejected, any dropouts, and final verification output.
