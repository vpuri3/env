---
name: manuscript-swarm
description: Multi-agent manuscript authoring workflow for parallel LaTeX drafting with subagents. Covers modular file decomposition, parallel fan-out, conflict-free ownership, and build/review passes.
---

# Multi-Agent Manuscript Workflow (Swarm Pattern)

When drafting or restructuring a conference manuscript, decompose the project so many parallel subagents can write simultaneously without file conflicts.

## 1. Modular Directory Layout (No Monolithic `main.tex`)
Break `main.tex` into a thin driver that `\input`s fine-grained subfiles grouped by section and appendix:
```text
main.tex                 # preamble, macros, title/abstract, \input tree
macros.tex               # paper-specific macros (+ vpack.tex, math_commands.tex)
references.bib           # shared bibliography
sections/
  00_abstract.tex
  01_intro/              # e.g., context.tex, key_idea.tex, contributions.tex
  02_related_work.tex
  03_method/             # e.g., preliminaries.tex, layer.tex, fused_kernel.tex, complexity.tex
  04_analysis/           # e.g., theory.tex, interpretations.tex, empirical_spectrum.tex
  05_experiments/        # e.g., setup.tex, main_results.tex, scaling.tex, ablations.tex
  06_conclusion.tex
appendices/
  A_implementation/      # e.g., chunked_sdpa.tex, triton_kernels.tex, precision_memory.tex
  B_analysis/            # e.g., proofs.tex, mixing_matrix.tex, extended_ablations.tex
  C_protocols.tex
  D_extended_results.tex
  E_visualizations.tex
figs/                    # style.py, data/, plot_*.py, generated *.pdf
```
Every leaf `.tex` file should be ~40–150 lines so each subagent owns 1–3 disjoint files and never collides with a sibling.

## 2. Shared Ground Truth Before Fan-Out
Before spawning writing subagents, the coordinator creates and freezes:
- `AGENTS.md` — repo rules, build command, evidence policy, one-sentence-per-line rule.
- `NOTES.md` — canonical notation table, coined terminology, tone guidance, framing decisions, provisional-data policy, and label registry (`\label{sec:...}`, `\label{eq:...}`, `\label{tab:...}`, `\label{fig:...}`, `\label{app:...}`) so parallel writers cross-reference accurately without guessing labels.
- `PLAN.md` & `TODO.md` — page budget, ownership map, and open experiments/items.

## 3. Subagent Selection and Fan-Out
- **Default writing agent:** `writer-fable` (inherits the session model at medium thinking; or `coder-low` if `writer-fable` is not yet registered in the active session).
- **Mandatory reading list in every subagent brief:**
  1. `~/env/skills/paper-writing/SKILL.md`
  2. `<manuscript>/AGENTS.md` and `<manuscript>/NOTES.md` (notation & label registry)
  3. The exact source notes / data files for that subagent's assigned section.
- **Disjoint file ownership:** List the exact files each subagent may write; forbid touching `main.tex` or sibling files.
- **Parallel dispatch:** Spawn all independent writing, bibliography, and plotting subagents with `wait: false` in one batch, then collect results as they complete.

## 4. Integration, Build, and Review
1. **Build locally** (TinyTeX / `latexmk -pdf -interaction=nonstopmode -halt-on-error main.tex`; on macOS, `~/Library/TinyTeX/bin/universal-darwin`). Recompile after every edit; never rely on Overleaf.
2. **Log audit:** Grep `main.log` for `undefined|multiply defined|Overfull|LaTeX Warning|Package natbib Warning` and fix all broken refs/citations.
3. **Visual & PDF hygiene check:** Render touched pages/figures to PNG and inspect them to catch tiny downscaled fonts (draw `figure*` at native ~7.5 in width, not 12+ in), wrapped equation numbers, colliding subplot labels, mathtext glyph glitches (`\` in `cmr10`), floats landing in the wrong section, and accidental macOS Preview `/Rotate` saves before committing `main.pdf`.
4. **Consistency & review pass:** Spawn a `reviewer` subagent to audit claims vs. source numbers, average vs. peak headline claims, explicit transposes, notation consistency across subfiles, page budget (e.g., 8-page ICML limit), and double-blind compliance.
