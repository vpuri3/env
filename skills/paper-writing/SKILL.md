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
- **Scoped claims & averages over peaks:** State the exact scope of every comparison ("isolates the token mixer in a shared residual backbone", "lowest errors among the efficient models compared"). In the Abstract and Contributions, report **average** error reductions and iso-accuracy speedups across benchmarks rather than cherry-picked peak ("up to") numbers. Never state unablated hypotheses or intuitive analogies (e.g., "acts like a finite-difference stencil") as proven facts, and never call empirical depth/compute trends "scaling laws". Concede losses and limitations plainly. Never invent, interpolate, or silently reconcile numbers, and never leave "planned" / future-work caveats (e.g., "(with X planned)") in main-body prose.
- **Emphasis:** Use `\emph{}` sparingly (primarily when coining a key term). Reserve `\textbf{}` for contribution bullet lead-ins, table headers, best-result entries, and figure caption titles.
- **Terminology:** Introduce coined terms explicitly in the introduction and use them consistently throughout. Use **"full softmax attention"** (not "full self-attention" or "vanilla attention") in prose.
- **Tone calibration:** Check the project's `NOTES.md` for whether tone is finalized or TBD (e.g., between FLARE's more assertive framing and FLARE++'s more restrained voice).

## Section Architecture
1. **Abstract (~140–175 words, TMI-free):** Problem → prior family's structural limitation → "We introduce X" → core mechanism in 1–2 sentences → what is preserved (linear complexity, scalability) → headline empirical results (using **average** error reduction and **average** iso-accuracy speedup). Keep abstracts TMI-free: omit hyperparameter values (like specific $M, r$), per-step runtime trivia, raw diminishing-returns numbers, and exhaustive dataset lists; state the problem, structural insight, method, and headline outcome cleanly.
2. **Introduction (heavy lifting, ~1–1.5 pages):**
   - Contextualize the problem and the landscape of competing neural PDE surrogates.
   - Motivate the quadratic-cost bottleneck and the latent-routing family.
   - Pinpoint the structural flaw of prior latent models.
   - **Minimal math in the introduction:** Explain limitations and the proposed mechanism in clear, compelling prose with next to no equations or symbol clutter (save formal equations for Method and Analysis), paired with a clean diagram reference. Keep subject–verb alignment crisp when contrasting regional vs. per-point features.
   - **Do not over-claim secondary toggles:** Never frame a pre-existing option or minor implementation toggle as a co-equal contribution; reserve contribution bullets for the core analysis, core architecture, and Pareto-dominant empirical results (omitting dataset lists and low-level kernel implementation trivia from the bullets).
   - Close with 3–4 `\item` contribution bullets (`\textbf{Short noun phrase.} 1--2 sentences.`).
3. **Related Work (concise, to the point):**
   - Organized as tight topic bullets or short `\paragraph{}` blocks, each clearly explaining *why* those works are grouped together and ending with a single sentence positioning our method.
   - Do not bloat the main body; push exhaustive comparisons to the appendix if needed.
4. **Method (~1–1.5 pages):**
   - Crisp preliminaries defining the baseline operator accurately in **matrix form** with explicit tensor shapes (never invent normalizations the baseline does not use).
   - Lead immediately with the single main architectural modification; do not say the method "modifies X in two ways" if one change is secondary.
   - Show the exact step-by-step tensor flow (shapes at encode, decode, readout) before or alongside the effective mixing matrix.
   - **Move normalization TMI to Appendix A:** Keep feature/routing normalization to one compact phrase in the main body (`normalized so that |\qtilde_i^\top \ktilde_j| \le 1`), deferring gain flags, scale factors, and norm identities to Appendix A.
   - **Avoid redundant boilerplate subsections:** Omit standalone "Design choices" or "Complexity" headings when those details belong in Ablations or fold cleanly into the hardware-implementation paragraph.
   - **Hardware/systems subsection:** Explicitly define the underlying attention primitive (e.g., $\SDPA(Q, K, V) = \softmax(Q K^\top / \sqrt{D}) V$) and state how the model's encode/decode passes map onto it; explain wall-clock behavior honestly (memory-bandwidth bound vs. compute bound, register-spill bounds on $r$, and why native PyTorch SDPA is retained for baselines). Defer full kernel details to Appendix A.
5. **Analysis (~1–1.5 pages, accessible and concrete):**
   - State explicitly in the opening sentence which operator(s) are being analyzed, and define every symbol locally rather than assuming implicit row notation from an earlier section.
   - **Minimize jargon; ground trade-offs in concrete examples:** Do not assume every reader knows terms like "near-Dirac selection", "zero row entropy", "detailed balance", or "open full-measure set". Explain bottlenecks with concrete numbers or physical scenarios (e.g., $N = 200{,}000$ points into $M = 64$ latents $\approx 3{,}000$ points/latent; upstream wing to downstream wake for directional transport), and defer formal proofs, entropy inequalities, and Gram/WLS derivations to Appendix B.
   - Pair theory with empirical diagnostics on trained models (eigenspectrum, singular-value decay) to verify that trained networks use the expanded operator class.
6. **Experiments (~2–3 pages):**
   - **Equi-backbone framing:** Open by explicitly stating that comparisons are **equi-backbone**—all models share the identical residual transformer backbone (fixed channel width $C$, heads $H$, depth $B$, norms, feed-forward blocks, and input/output projections) and differ *only* in the token-mixing layer, isolating the mixer's contribution. State fixed backbone constants ($C$, $H$) once cleanly in the setup prose rather than repeating them in every paragraph and caption.
   - **No training or dataset-split boilerplate in the main body (FLARE++ pattern):** Do not inundate the main text or captions with training details (epochs, optimizer hyperparameters, schedules, weight decay, EMA, batch size) or per-dataset train/test splits and target-field lists. Name the benchmarks cleanly in Section 5.1 and place all splits, fields, and shared/per-dataset hyperparameters in compact **Appendix C tables** (`tab:config_shared`, `tab:config_dataset`).
   - **Float placement hygiene:** Place every figure and table in the exact subsection that discusses it—never inject a table into an earlier section as a float-placement hack. Put summary tables at the **end** of their subsection rather than interrupting its opening.
   - **Main results table hygiene:** Keep one concise row per proposed method (reporting its best/canonical configuration) in the comparable-setting main results table; defer hyperparameter selection (e.g., $M$ and $r$) to an Appendix subsection.
   - **Pareto & rank-bound scaling plots:**
     - Pareto plots: **GPU-hours vs. test relative $L^2$ error** sweeping depth $B$ at fixed $C, H, M$, showing only the canonical configuration (e.g., $r = 8$) so panels stay clean and comparable across datasets.
     - Capacity/latent scaling plots: when comparing models whose rank bound differs by a factor $r$ ($M$ vs. $Mr$), plot against the **shared rank bound $R$** ($M$ or $Mr$) with fixed-$M$ curves sweeping $r$ (marker shape = $r$) so iso-rank comparisons read directly along vertical lines.
   - **Ablations & scalability:** Keep only completed, load-bearing rows in main ablation tables (no empty `--` rows in the main body).
7. **Conclusion (1 concise paragraph, no math, no citations):** Tight plain-prose synthesis of the core mechanism and high-level Pareto-optimality takeaway—do not restate numbers verbatim, list datasets, write equations, cite prior papers, or append future-work caveats. Followed by venue-required statements (Impact Statement, GenAI disclosure).
8. **Appendices (structured like FLARE++):**
   - **A:** Implementation & fused kernels (including fair-baseline optimizations such as chunked SDPA, kernel structure, precision, memory, step times).
   - **B:** Extended analysis, full proofs, mixing-matrix/region diagnostics, hyperparameter selection (e.g., $M$ and $r$), and extended ablations.
   - **C:** Datasets, protocols, compact shared and per-dataset hyperparameter tables (`tab:config_shared`, `tab:config_dataset`), and baseline reproducibility notes.
   - **D:** Extended results (full sweeps, secondary metrics, seed variance, kernel reproduction checks).
   - **E:** Qualitative field visualizations and rendering conventions.

## Notation & LaTeX Conventions
- **Symbols:** $N$ tokens/points, $M \ll N$ latents, $C$ width, $H$ heads, $D = C/H$ head dimension, $B$ blocks, $r$ rank. Input $X \in \mathbb{R}^{N \times C}$; per-head $Q_h, K_h, V_h$; routing softmaxes $W_{\mathrm{enc}}, W_{\mathrm{dec}}$ and $P = W_{\mathrm{dec}} W_{\mathrm{enc}}$ (or $W_{\mathrm{eff}}$); $\operatorname{SDPA}(Q,K,V)$; complexity $\mathcal{O}(\cdot)$.
- **Typesetting:** Use `\operatorname{softmax}`, `^\top`, `\mathcal{O}`, `\mathbb{R}`, and `\RelLtwo` (reported in `%` in tables/text, e.g., `$4.95\%$`). **Always write explicit transposes** for vector inner products (`\qtilde_i^\top \ktilde_j`, `q_m^\top k_i`), never bare `\cdot`. Drop trivial edge-case wrappers like `\min(Mr, N)` when $M, r \ll N$ is already assumed. Keep display equations compact so equation numbers never wrap onto a second line. Use `\autoref{...}` for sections/figures/tables/appendices and `\citep{...}` / `\citet{...}` for citations.
- **One sentence per line** in every `.tex` file to keep git diffs clean and reviewable. Put equations, figures, tables, and environments on their own lines with blank lines around them.
- **Tables:** `booktabs` (`\toprule`, `\midrule`, `\bottomrule`), **bold** for best, `\underline{}` for second-best. Include `% Source: ...` provenance comments above data tables. Mark unrun/provisional cells explicitly with `% TODO(...)` or `\text{--}` (never fabricate numbers). In main results tables, keep one concise row per proposed method (best/canonical configuration) and move hyperparameter sweeps to the appendix.
- **Figures:**
  - **Draw at native paper width** (~`7.2–7.8 in` for two-column `figure*`, ~`3.4–5.5 in` for single-column `figure`) so rendered fonts stay readable (7.5–9 pt on the page); never draw a `12+ in` canvas and shrink it by `0.55×` in LaTeX.
  - **Zero wasted whitespace:** Share x-axes across stacked rows (`sharex="col"`), tuck legends inside empty plot corners instead of multi-row external legends, keep `aspect="equal"` panels 1:1 while expanding adjacent panels via `width_ratios` to close dead gutters, trim repeated `Rel L^2` text from y-labels when already in the caption, and keep subplot x-labels short so neighboring panels never collide.
  - **Uncluttered curves:** Show a small, readable subset of curves (e.g., two latent counts $M \in \{16, 64\}$ in spectral plots; canonical $r = 8$ only in Pareto panels) and keep legend labels symmetric across methods (e.g., `FLARE (SDPA)`, `FLARE++ (SDPA)`, `FLARE 3 (SDPA)` vs. `(optimized)` / `(fused)`).
  - **Mathtext hygiene:** When `usetex=False`, never put LaTeX backslash escapes like `vs.\ ` inside plain strings (in `cmr10`, `\` renders as `“`).
- **Captions:** Start with `\textbf{Short title.}` followed by 1–2 concise sentences stating what is plotted, defining every plotted symbol (e.g., $\mu$, $\rho = \max_k |\mu_k|$), and giving the primary visual takeaway—never re-narrate every curve or repeat training boilerplate.
- **Verification:** Recompile after every edit with `latexmk -pdf -interaction=nonstopmode -halt-on-error main.tex`, check `main.log` for undefined references, multiply defined labels, overfull boxes, and LaTeX/natbib warnings, **visually inspect rendered pages/figures** (catching tiny fonts, wrapped equation numbers, colliding labels, misplaced floats), and verify `0` unintended PDF `/Rotate` flags before committing (macOS Preview can silently auto-save page rotations!).

## Prose Editing & Review Workflow
- **Numbered, sentence-interleaved diffs for prose edits:** Whenever trimming, condensing, or rewriting manuscript prose across sections, present the changes back to the user as a **numbered, sentence-by-sentence interleaved diff** (pairing each `-` original sentence/cluster directly with its `+` replacement, numbered `1.1`, `1.2`, `2.1`, … by section) so the user can give fast, surgical item-by-item feedback (keep, restore, or tweak) without hunting through block diffs.
- **No extra cutting:** Hit the venue page limit cleanly (e.g., 8.0 pages for ICML) without over-trimming past it; if cuts leave noticeable headroom on the last page, surface what was cut so the user can restore high-value details or examples.
