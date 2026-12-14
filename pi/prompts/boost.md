---
description: Run a SHA-locked DeepCoder -> adversarial Breaker loop (max 3 rounds) until PASS
argument-hint: "<task>"
---
Read and follow the `boost` skill (~/.agents/skills/boost/SKILL.md) for the task below: isolate in an `agent-lane` worktree, run `coder-high` → fresh read-only `breaker` on the exact commit SHA (passing any held GPU `JOBID` to both), iterate up to 3 bounded rounds on `BREAK`, and merge only on a SHA-matched `PASS`.

Task: $@
