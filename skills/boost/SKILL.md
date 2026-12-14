---
name: boost
description: SHA-locked adversarial DeepCoder -> Breaker solver loop for tricky correctness, numerical, Triton/CUDA kernel, concurrency, or distributed changes. Coder submits a git SHA in an isolated worktree; a read-only breaker tries to falsify that exact SHA; failures feed back to the same coder for up to 3 bounded rounds until PASS.
---

# Boost (DeepCoder → Breaker)

Use this workflow when a single-pass `coder → reviewer` loop is not enough — especially
for Triton/CUDA kernels, subtle numerical/gradient parity, concurrency/races, distributed
code, or any high-risk implementation where a passive review misses edge cases.

## Setup

1. **Lock the contract first.** Ensure the task states:
   - Goal and owned files.
   - Invariants and required checks.
   - Forbidden shortcuts (e.g. "no silent fallback", "no relaxing tolerances", "must beat baseline ms").
   - *(GPU/Slurm)* If testing requires a GPU, hold one fractional allocation (`sjob alloc --gpus=1 -t 2:00:00`) and pass `JOBID` to **both** `coder-high` and `breaker`.
2. **Isolate in a worktree:** `agent-lane new <lane>` (or use the dedicated lane if already created).

## Round Loop (max 3 rounds)

### Step 1: DeepCoder (`coder-high`)
- **Round 1:** Spawn `coder-high` (`wait: false`, `timeoutMs: 300000`) in `<lane dir>` with the locked contract, owned files, required checks, and optional `JOBID`. Require it to commit on the lane branch and report the exact `HEAD` SHA + checks run.
- **Rounds 2–3:** Resume the **same** `coder-high` via `agent_steer` (keeping its warm context) with the breaker's `BREAK` report and minimal reproducer. Require it to fix the root cause (never weaken tests), add a regression test covering the break, commit, and report the new `HEAD` SHA.

### Step 2: Adversarial Breaker (`breaker`)
- Spawn a **fresh** `breaker` (`/breaker-<lane>-r<N>`, `wait: false`, `timeoutMs: 300000`) pointing at `<lane dir>` and the exact commit `<sha>` (plus `JOBID` if GPU).
- Brief the breaker with the locked invariants, forbidden shortcuts, and the specific failure modes to attack (boundary shapes, dtypes, gradients, races, error paths, perf regressions).
- The breaker must **never** edit repo files; all scratch reproducers live in `/tmp/breaker-<lane>/`.

### Step 3: Gate on SHA-locked Verdict
- **`VERDICT: PASS <sha>`** (matching `git -C <lane dir> rev-parse HEAD`):
  - Loop succeeds (`ready_to_land`). Merge via `agent-lane merge <lane>` and `agent-lane rm <lane>`.
- **`VERDICT: BREAK <sha>`**:
  - If `round < 3`: feed the exact `BREAK` report + `/tmp` reproducer back to `coder-high` via `agent_steer` for the next round.
  - If `round == 3`: stop (`exhausted`), do **not** land blindly, and report the unresolved break + reproducer to the user.
- **`VERDICT: BLOCKED`** or **SHA mismatch**:
  - Resolve the blocker (or respawn breaker on the real `HEAD` SHA) before counting a round.

## Cleanup & Report

- Release any fractional GPU allocation created for the boost loop as soon as the loop ends.
- Report: rounds taken, final landed SHA (or exhausted state), attacks run by `breaker`, any breaks caught and fixed along the way, and residual blind spots.
