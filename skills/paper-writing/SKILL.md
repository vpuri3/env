---
name: paper-writing
description: Vedant Puri's academic paper-writing style, voice, notation, LaTeX source conventions, and manuscript structure for ML/SciML conference papers (ICML, ICLR, NeurIPS). Read before drafting or editing any manuscript section.
---

# Academic Paper Writing Style (Vedant Puri)

Canonical style guide derived from the FLARE (arXiv:2508.12594) and FLARE++ (arXiv:2608.11519) manuscripts and the author's preferences.

## Voice and Tone
- **Person & tense:** First-person plural ("we"), active voice, present tense for method/results/claims.
- **Clarity & density:** Crisp, technical, peer-to-peer prose (15–30 words per sentence). Avoid filler, hype, and textbook preamble.
- **No em dashes (hard rule):** Never use em dashes (`---` or `—`) anywhere in prose; use commas, colons, parentheses, or separate sentences instead.
- **Explain trends, not table/figure numbers (critical):** Never recite or dump exact numbers from adjacent tables or figures into the surrounding prose—it inundates the reader and is counterproductive. Prose around every table and figure must clarify the **trend**, its **meaning**, the **physical or mathematical reasons**, and its **consequences** (cite at most one anchor ratio or headline quantity when genuinely needed for an argument).
- **Scoped claims:** State the exact scope of every comparison ("isolates the token mixer in a shared residual backbone", "lowest errors among the efficient models compared"). Concede losses and limitations plainly. Never invent, interpolate, or silently reconcile numbers.
- **Emphasis:** Use `\emph{}` sparingly (primarily when coining a key term). Reserve `\textbf{}` for contribution bullet lead-ins, table headers, best-result entries, and figure caption titles.
- **Terminology:** Introduce coined terms explicitly in the introduction and use them consistently throughout. Use "full self-attention" (not "vanilla attention") in prose.
- **Tone calibration:** Check the project's `NOTES.md` for whether tone is finalized or TBD (e.g., between FLARE's more assertive framing and FLARE++'s more restrained voice).

## Section Architecture
1. **Abstract (~140–175 words, TMI-free):** Problem → prior family's structural limitation → "We introduce X" → core mechanism in 1–2 sentences → what is preserved (linear complexity, scalability) → headline empirical results. Keep abstracts TMI-free: omit hyperparameter values (like specific $M, r$), raw diminishing-returns numbers, and exhaustive dataset lists in the abstract; state the problem, structural insight, method, and headline outcome cleanly.
2. **Introduction (heavy lifting, ~1–1.5 pages):**
   - Contextualize the problem and the landscape of competing neural PDE surrogates.
   - Motivate the quadratic-cost bottleneck and the latent-routing family.
   - Pinpoint the structural flaw of prior latent models.
   - **Minimal math in the introduction:** Explain limitations and the proposed mechanism in clear, compelling prose with next to no equations or symbol clutter (save formal equations for Method and Analysis), paired with a clean diagram reference.
   - Summarize headline results and close with 3–4 `\item` contribution bullets (`\textbf{Short noun phrase.} 1--2 sentences.`).
3. **Related Work (concise, to the point):**
   - Organized as tight topic bullets or short `\paragraph{}` blocks, each ending with a single sentence positioning our method.
   - Do not bloat the main body; push exhaustive comparisons to the appendix if needed.
4. **Method (~1–1.5 pages):**
   - Crisp preliminaries defining the baseline operator (e.g., FLARE) before introducing the new operator.
   - Display equations introduced mid-sentence and continued with "where...".
   - Complexity summary table (operations, time, space) and a clear architecture figure.
   - Dedicated short subsection for fused kernel / systems implementation (what is fused, why it matters, and the measured per-step speedup on the target benchmark), deferring full kernel details to Appendix A.
5. **Analysis (core differentiator):**
   - Do not merely propose an architecture—explain the mechanism deeply (algebraic decompositions, rank/spectral properties, regression/operator interpretations).
   - Pair theory with empirical diagnostics on trained models (eigenspectrum, rank decay, mixing-matrix structure) to show *why* the method works.
6. **Experiments (~2–3 pages):**
   - **Equi-backbone framing:** Open by explicitly stating that comparisons are **equi-backbone**—all models share the identical residual transformer backbone (fixed channel width $C$, heads $H$, depth $B$, norms, feed-forward blocks, and input/output projections) and differ *only* in the token-mixing layer, isolating the mixer's contribution. State fixed backbone constants ($C$, $H$) once cleanly in the setup prose rather than repeating them in every paragraph and caption.
   - **No training boilerplate in the main body (FLARE++ pattern):** Do not inundate the main text or captions with training details (epochs, optimizer hyperparameters, learning-rate schedules, weight decay, EMA, batch size, etc.). Place all shared and per-dataset training and architecture settings in compact **Appendix hyperparameter tables** (mirroring FLARE++'s `tab:config_shared` and `tab:config_dataset`).
   - **Main results table hygiene:** Keep one concise row per proposed method (reporting its best configuration or headline canonical result) in the comparable-setting main results table; defer hyperparameter selection (e.g., latent count $M$ and rank $r$) to an Appendix subsection with dedicated diagnostic plots/tables.
   - Pareto / scaling plots: **GPU-hours vs. test relative $L^2$ error** sweeping depth $B$ (e.g., $B \in \{2, \dots, 16\}$) at fixed $C, H, M$ (the fairest comparison across architectures).
   - Ablations & scalability: component ladder (e.g., `FLARE -> +QK-Norm -> FLARE 3`), design ablations, and large-$N$ (up to 1M–2M points) step time and memory benchmarks comparing fused and unfused implementations.
7. **Conclusion (1 paragraph):** Tight synthesis of the mechanism, main empirical takeaway, and scope/limitations. Followed by venue-required statements (Impact Statement, GenAI disclosure).
8. **Appendices (structured like FLARE++):**
   - **A:** Implementation & fused kernels (including fair-baseline optimizations such as chunked SDPA, kernel structure, precision, memory, step times).
   - **B:** Extended analysis, full proofs, mixing-matrix/region diagnostics, hyperparameter selection (e.g., $M$ and $r$), and extended ablations.
   - **C:** Datasets, protocols, compact shared and per-dataset hyperparameter tables (`tab:config_shared`, `tab:config_dataset`), and baseline reproducibility notes.
   - **D:** Extended results (full sweeps, secondary metrics, seed variance, kernel reproduction checks).
   - **E:** Qualitative field visualizations and rendering conventions.

## Notation & LaTeX Conventions
- **Symbols:** $N$ tokens/points, $M \ll N$ latents, $C$ width, $H$ heads, $D = C/H$ head dimension, $B$ blocks, $r$ rank. Input $X \in \mathbb{R}^{N \times C}$; per-head $Q_h, K_h, V_h$; routing softmaxes $W_{\mathrm{enc}}, W_{\mathrm{dec}}$ and $P = W_{\mathrm{dec}} W_{\mathrm{enc}}$ (or $W_{\mathrm{eff}}$); $\operatorname{SDPA}(Q,K,V)$; complexity $\mathcal{O}(\cdot)$.
- **Typesetting:** Use `\operatorname{softmax}`, `^\top`, `\mathcal{O}`, `\mathbb{R}`, and `\RelLtwo` (reported in `%` in tables/text, e.g., `$4.95\%$`). Use `\autoref{...}` for sections/figures/tables/appendices and `\citep{...}` / `\citet{...}` for citations.
- **One sentence per line** in every `.tex` file to keep git diffs clean and reviewable. Put equations, figures, tables, and environments on their own lines with blank lines around them.
- **Tables:** `booktabs` (`\toprule`, `\midrule`, `\bottomrule`), **bold** for best, `\underline{}` for second-best. Include `% Source: ...` provenance comments above data tables. Mark unrun/provisional cells explicitly with `% TODO(...)` or `\text{--}` (never fabricate numbers). In main results tables, keep one concise row per proposed method (best/canonical configuration) and move hyperparameter sweeps to the appendix.
- **Figures:** Keep figures tight and space-efficient with zero wasted whitespace; show only panels where the visual trend is clear and informative, moving secondary or noisy breakdowns to the appendix.
- **Captions:** Start with `\textbf{Short title.}` followed by 1–2 concise sentences stating what is plotted and the primary visual takeaway—never re-narrate every curve or repeat training boilerplate.
- **Verification:** Compile with `latexmk -pdf -interaction=nonstopmode -halt-on-error main.tex`, then check `main.log` for undefined references, multiply defined labels, overfull boxes, and LaTeX/natbib warnings.
