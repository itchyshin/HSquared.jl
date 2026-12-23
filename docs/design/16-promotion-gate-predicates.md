# Promotion-gate predicates (what `covered` requires)

Status: **the bar, not the state.** This doc states, per capability, the
falsifiable predicate required to move `partial` / `covered_external` / `planned`
→ `covered`. It **promotes nothing**. Repository state — the `status` field of
`validation_status()` and the passing tests — decides what *is* true; this doc
decides what *would be required*. Keyed by the `validation_status()` row `id`
(the canonical key in `src/validation_status.jl`) so the gate and the engine
table never drift.

Generalizes three existing precedents: the v0.1 Promotion Predicate
(`hsquared/docs/design/01-v0.1-contract.md`), the V4-MV-REML substitutable gate
(`hsquared/docs/design/33-v4-multivariate-promotion-gate-review.md` +
`docs/dev-log/decisions/2026-06-22-mv-reml-substitutable-gate.md`), and the
validation hierarchy (`docs/design/04-validation-canon.md` / `AGENTS.md` DoD).

## Generic covered predicate (the universal floor)

Every capability must clear ALL of:

- **G1** implementation in `src/`.
- **G2** deterministic, RNG-free in-suite tests (`test/runtests.jl`).
- **G3** docs + a runnable example, or an explicit not-public-yet note.
- **G4** a `capability-status.md` row (R lane, where user-facing).
- **G5** a `validation-debt-register.md` row + a `validation_status()` row.
- **G6** check-log evidence (exact commands + outcomes).
- **G7** an after-task report (`docs/dev-log/after-task/`).
- **G8** a real **Rose** claim-vs-evidence audit (a spawned subagent, not a lens).
- **G9** clean local checks (`Pkg.test`, `docs/make.jl`) + clean CI if pushed.
- **G10** maintainer **explicit sign-off** (covered is a public claim).
- **G11** for any ESTIMATOR additionally: a **known-truth recovery** result under
  a **pre-declared** pass gate (no post-hoc threshold relaxation — the
  `docs/dev-log/decisions/2026-06-14-calibration-failure-response` rule) **AND** a
  **same-estimand external comparator** (its KIND fixed — REML-vs-REML; Bayesian
  agreement such as MCMCglmm/JWAS does NOT substitute).

### Substitutability rule (from doc-33)

When no second *open* same-estimand comparator exists (the open-package reality
for multivariate-animal-model REML — only `sommer`), G11's comparator clause is
satisfiable by **either** (a) a second independent same-estimand REML lineage
(ASReml/BLUPF90/DMU/WOMBAT) **or** (b) a passing **pre-declared** known-truth
recovery gate, on top of the one existing same-estimand leg. The same-estimand
**kind** requirement is never waived.

## Per-capability predicate (delta on top of the floor)

Rather than copy 41 rows here (they would drift), the **capability-specific delta
for each row is its `missing` field in `validation_status()`** — that field is, by
construction, exactly "what remains before covered." Read it as the predicate:
the row reaches `covered` when the generic floor holds **and** every item in its
`missing` field is discharged (or substituted per the rule above). The
auto-generated burn-down (`sim/summarize_validation_debt.jl`, slice I9) lists
those `missing` items verbatim per open row.

### Worked exemplars (precedent, transcribed not invented)

- **v0.1 univariate Gaussian animal model** (`V1-AI-REML` covered; R `hsquared()`
  covered): the 4-item v0.1 predicate — gryphon published-REML anchor + `sommer`
  same-estimand agreement + known-truth DGP recovery + `at_boundary` surfacing
  (`01-v0.1-contract.md`). All satisfied.
- **`V1-MRODE-FIT` / `V1-COMPARATORS`** (`covered_external`): the published-canon
  + external-comparator legs of the same predicate. Covered *externally* — they
  still carry open `missing` debts (e.g. ASReml), so they appear in the burn-down.
- **`V4-MV-REML`** (`covered`, 2026-06-22): the substitutable gate via path (b) —
  one `sommer` same-estimand leg + a **pre-declared** 48-seed recovery gate that
  passed + a real Rose audit + sign-off. Retained debts (a 2nd same-estimand
  comparator, the in-suite unstructured-`sommer` test, broader-DGP recovery, the
  deep-inbreeding boundary) are **not retired** — see the next section.
- **`V5-MARKER-THRESHOLD`** (`covered`, scoped, 2026-06-30): the FIRST
  **non-point-estimator** covered row — the estimand is **type-I error control** of a
  genome-wide significance rule, not parameter recovery. The substitutable gate is the
  **type-I-control adaptation of G11**: where G11 wants a known-truth *recovery* gate, a
  significance rule wants a known-null *type-I* gate. The recovery-gate slot is filled by
  **pre-declared type-I gates** on the EXACT per-dataset add-one rule (`genome_wide_pvalue`):
  #203 single-design + #204 design-grid + the #207 **production** REBUILD gate, each
  `mean type-I − α ≤ 2·MCSE` (one-sided upper; production means 0.0542/0.0504 at α=0.05).
  The external-comparator slot is filled by **PLINK 1.9 max(T)** (#205, an independent
  permutation implementation reproducing the rule). Banked NEGATIVES fix the SCOPE: the
  `(1-α)` quantile rule FAILED anti-conservative (#202) and the fixed-null-reuse simulation
  shortcut is mildly anti-conservative (diagnosed as a sim artifact) — so the covered claim
  is fenced to the **exact per-dataset rule, type-I CONTROL only, fixed-effect/intercept-only**,
  on the tested LD designs. **Scope narrowed (2026-12-23):** unrelated animals with one record
  each only; with related animals or repeated records the rule gave too many false positives, and
  `gwas()` now refuses them as far as the fit's pedigree shows. Retained debts (a 2nd external comparator e.g. GCTA/statgenGWAS,
  mixed-model genome-wide calibration, broader-LD/covariate-adjusted + coverage, the #45
  dependency) are **not retired**. The R public surface stays experimental
  (engine-covered ≠ R-public-covered).
- **`V6-ORDINAL` + `V6-GAMMA`** (`covered`, scoped, 2026-07-01): the first NON-GAUSSIAN
  FITTING families promoted via path (b). Each has a JOINT estimator
  (`fit_laplace_reml(family=:ordered_probit)` estimates σ²a + the K−1 cutpoints;
  `family=:gamma` estimates σ²a + the shape ν), ONE same-estimand comparator leg on an
  A=I/repeated-records reduction (ordinal → `ordinal::clmm` Laplace-ML, since glmmTMB
  cannot fit cumulative-link ordinal; Gamma → `glmmTMB Gamma(link="log")`; the ML-vs-REML
  σ²a Δ~3% with an essentially-exact family parameter), and a PASSING pre-declared 48-seed
  recovery gate (both 48/48 converged, `|bias| ≤ 2·MCSE`, predeclaration committed BEFORE
  the run — Rose re-ran both gates byte-identically). A final full-chain Rose
  (PROMOTE-with-changes) governed the flip, incl. the correction that this is engine-covered
  8→10 with **`public_covered_count` held at 1**. SCOPED to the tested A=I/repeated-records
  single design, Laplace-only, dense, INTERNAL. Retained debts (broader-DGP + pedigree-A
  recovery; a 2nd same-estimand comparator — MCMCglmm `threshold` is Bayesian-agreement-only
  for ordinal, and MCMCglmm has no general Gamma; the `:symbol` payload + observation-scale
  h²; R activation) are **not retired**. The R public surface stays experimental
  (engine-covered ≠ R-public-covered — public-covered fitting stays 1).

## "Covered" does NOT retire debt

Promotion keeps the row's open `missing` items. `covered` means the predicate was
met at the declared scope (often experimental / validation-scale / opt-in — NOT
the public default), not that every related limitation is gone. The burn-down
(I9) therefore still lists a covered row's residual `missing` items.

## Maintenance

Keyed to `validation_status()` row IDs. When a row is added or promoted in
`src/validation_status.jl`, update its predicate understanding here in the same
slice. **Non-goals:** this is the human-authored gate — NOT the auto-generated
burn-down tracker (I9, `sim/summarize_validation_debt.jl`) and NOT the
mission-control `status.json` (A6). It records *what would be required*; those
report *what is*.
