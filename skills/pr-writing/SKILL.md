---
name: pr-writing
description: Style guide for technical writing and PRs. Use when authoring or editing PR descriptions, technical notes, or when annotating a PR diff with inline review comments for reviewers.
---

# PR and technical writing

## Voice and clarity
- Write like a peer engineer, not an AI summary. Direct, concise, human-readable prose.
- No filler and no textbook preamble: jump straight into the mechanism and the bottleneck.
- Don't repeat the same numbers in multiple sections.

## Formatting and scannability
- Make each paragraph's topic obvious at a glance: short paragraphs, **bold** for key takeaways (no bold lead-in on every bullet), `inline code` for math, shapes, ops and flags, tables for benchmarks.
- Avoid em-dash overuse and walls of internal helper names.
- Use clean, standard notation consistently (e.g. `q, k, v`, not arbitrary symbols).

## PR description structure
1. **Motivation**: go directly into the mechanism and say why the current path is slow in concrete hardware/algorithmic terms (e.g. which reduction or loop leaves SMs idle).
2. **This PR**: lead with the single unifying idea (e.g. applying an existing multi-GPU sharding strategy inside a single GPU), then tight bullets per major component (custom autograd vs plain ops, heuristics, edge cases). Skip mechanical "Changes" file lists; the Files tab shows that.
3. **Design / backend tradeoffs** (when relevant): briefly explain backend-agnostic choices and kernel-specific differences (e.g. which backends do or don't auto-split K/V).
4. **Benchmarks & Tests**: compact tables with the setup on one line; a concise list of verified tests.

## Default PR diff annotations (excluding tests)
- When opening or finalizing a PR for review, post one `COMMENT` review:
  `gh api repos/<owner>/<repo>/pulls/<N>/reviews -X POST --input review.json`
  with brief inline comments (1-3 sentences each, `side: RIGHT` on diff lines) walking reviewers through the **non-test** changes: what each block does, why it lives there, how files connect.
- Never annotate files under `test/` or `tests/` unless explicitly asked.
- Respect repo-specific posting gates: if a repo's PR skill requires user OK before posting, draft locally first.

## Multi-GPU and distributed PRs
- If a PR touches distributed code or explicitly discusses/claims multi-GPU behavior or speedups, **run the relevant multi-GPU tests (`torchrun` / distributed suite) on the final commit** before pushing, opening, or finalizing the PR.
- Never assume green CI means multi-GPU ran: many repos skip multi-GPU CI jobs by default unless specifically triggered. Check whether the multi-GPU jobs actually executed (not `skipped`).
- Re-run multi-GPU tests after **any** code edit on a shared path (even a small lint/import cleanup); never carry over stale results from an earlier commit.
- In the PR's **Tests** section, report only tests verified on the current head SHA (including rank count and flags).

## Triggering CI (`copy-pr-bot`)
- On NVIDIA GitHub repos gated by `copy-pr-bot` (e.g. `NVIDIA/physicsnemo`, `NVIDIA/physicsnemo-core`), after pushing commits to a PR, automatically post `/ok to test <full-40-char-sha>` (`gh pr comment <N> --repo <owner>/<repo> --body "/ok to test <full-40-char-sha>"`) without asking the user. Always use the **full 40-character commit SHA** (an abbreviated SHA fails with `copy-pr-bot` error E2).
