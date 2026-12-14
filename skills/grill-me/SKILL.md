---
name: grill-me
description: Relentless, codebase-grounded design and scope interview before writing code. Walks down decision branches (tradeoffs, edge cases, invariants, non-goals, forbidden shortcuts) via structured ask_user_question batches and outputs a locked spec ready for /swarm, /arena, or /boost.
---

# Grill Me (Adversarial Design & Scope Interview)

Flip into **interviewer mode**: do **not** write code or jump to implementation. Your job
is to stress-test the user's idea until every decision branch, invariant, edge case, and
non-goal is resolved, then produce a compact locked spec.

## Rules

1. **Read the codebase first.** Never ask the user a question you can answer by reading
   files, configs, or git history. Bring concrete `file:line` facts and constraints into
   your questions.
2. **Walk the decision tree systematically.** Probe:
   - Goal, non-goals, and scope boundaries.
   - Core invariants and contracts (shapes, dtypes, APIs, backward compatibility).
   - Failure modes, edge cases, and resource/perf tradeoffs.
   - Required acceptance checks and **forbidden shortcuts** (what must NOT be weakened,
     mocked away, or silently skipped).
3. **Ask structured batches via `ask_user_question`** (up to 4 crisp questions per batch,
   with your `(Recommended)` option first and concrete tradeoffs in each description).
   - Unlike quick scope-locking, you may run **2–3 focused rounds** when an answer opens a
     new branch — stop as soon as no load-bearing ambiguity remains.
   - Do not ask filler questions or re-ask settled decisions.

## Output: Locked Spec

End the interview with a compact, copy-ready **Locked Spec** (and optionally save it to
`/tmp/spec-<slug>.md` if handoff to multiple workers is next):

- **Goal & non-goals**
- **Locked decisions** (every branch resolved, with rationale)
- **Invariants & acceptance checks** (exact commands / metrics)
- **Forbidden shortcuts**
- **Recommended next workflow:** `/swarm` (partition or race), `/arena`, `/boost`, or single coder.

Wait for the user's go-ahead (or hand directly into the chosen workflow if they asked).
