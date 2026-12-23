# Get Started

!!! warning "Experimental · engine utilities"
    `HSquared.jl` is the computational twin of [hsquared](https://itchyshin.github.io/hsquared/).
    Applied users type the R formula. This page documents the engine. To write the
    R formula in Julia, see [Coming from R](coming-from-r.md).
    Not in Julia General — install with
    `Pkg.add(url = "https://github.com/itchyshin/HSquared.jl")`;
    do **not** `Pkg.add("HSquared")`
    by name. `public_covered_count` is a claims-register label; read
    [`validation_status()`](validation-status.md) rather than a screenshot.

```@raw html
<figure class="hs-figure-wide">
<img src="./assets/animal-model-path.svg" alt="Flowchart of the engine-side univariate animal model: pedigree and phenotype become a validated spec, AI-REML returns variance components, heritability, and breeding values. Genomic and multivariate paths are not shown.">
<figcaption>Univariate Gaussian REML (engine utilities). Genomic, QTL, and multivariate routes are separate pages — not this arrow.</figcaption>
</figure>
```

`HSquared.jl` is the Julia engine twin of
[hsquared](https://github.com/itchyshin/hsquared). R users who want a
formula should start there. This page walks engine utilities and
experimental low-level fitting. For formulas, see [Coming from R](coming-from-r.md).

## Route this first

For an applied analysis, start in the
[hsquared R package](https://itchyshin.github.io/hsquared/). Continue here
only when you need an engine utility or want to inspect the Julia layer.
Before a fit, use [Standard QG models](standard-qg-models.md) to choose a
route and its scope. After a fit, use [Validation status](validation-status.md)
before extracting or reporting a point estimate.

## Normalize A Pedigree

```@example quickstart
using HSquared

ped = normalize_pedigree(
    ["offspring", "parent_a", "parent_b"],
    ["parent_a", "0", "0"],
    ["parent_b", "0", "0"],
)
```

The returned pedigree is sorted so known parents precede offspring.

```@example quickstart
ped.ids
```

Unknown parents are encoded as `0` in the normalized parent-index vectors.

```@example quickstart
ped.sire, ped.dam
```

## Build A Sparse `Ainv`

```@example quickstart
Ainv = pedigree_inverse(ped)
Matrix(Ainv)
```

This matrix is the sparse inverse additive relationship matrix used by later
animal-model fitting code.

## Validate A Low-Level Model Spec

The first bridge-ready Julia spec validates `y`, `X`, `Z`, `Ainv`, IDs, family,
and ML/REML method. It still does not fit the model.

```@example quickstart
using LinearAlgebra, SparseArrays

y = [1.0, 2.0, 3.0]
X = [1.0 0.0; 1.0 1.0; 1.0 2.0]
Z = sparse(I, 3, 3)

spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = "REML")
spec.method
```

R bridge code can pass sparse design matrices without densifying by using CSC
slots from `Matrix::dgCMatrix`.

```@example quickstart
Z_from_slots = sparse_csc_matrix(
    size(Z, 1),
    size(Z, 2),
    Z.colptr .- 1,
    Z.rowval .- 1,
    Z.nzval,
)

Z_from_slots == Z
```

```@raw html
<figure class="hs-figure-wide">
<img src="./assets/twin-bridge.svg" alt="Two-column diagram of the R to Julia twin bridge. Formula language stays in R; y, X, Z CSC, pedigree indices, and target metadata cross the bridge; solvers stay in Julia; result_payload returns variance components, heritability, and breeding values. Default engine equals fit for v0.1; other targets are opt-in experimental.">
<figcaption>Bridge payload (center) vs lane-local syntax and solvers. Default <code>engine = "fit"</code> is v0.1 only; other models need explicit <code>target</code>. Twin R tour: <a href="https://itchyshin.github.io/hsquared/articles/fitting-models.html">Fitting models</a>.</figcaption>
</figure>
```

The twin R article is
[Fitting quantitative-genetic models](https://itchyshin.github.io/hsquared/articles/fitting-models.html).

## Evaluate The Gaussian Likelihood

The first likelihood function evaluates ML or REML at supplied variance
components. It is a checked objective value, not an optimizer.

```@example quickstart
lik = gaussian_loglik(spec, 1.0, 1.0)
lik.loglik
```

The first sparse likelihood utility evaluates the same REML objective with the
Henderson mixed-model-equation determinant identity at supplied variance
components.

```@example quickstart
sparse_lik = sparse_reml_loglik(spec, 1.0, 1.0)
isapprox(sparse_lik.loglik, lik.loglik)
```

## Fit Variance Components Experimentally

`fit_variance_components` optimizes the dense objective for a validated spec.
This is the first low-level fitting path, but it is still for tiny validation
examples rather than production sparse analysis.

```@example quickstart
fit = fit_variance_components(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
fit.variance_components
```

The same dense path is available through the direct bridge-shaped payload:

```@example quickstart
payload_fit = fit_animal_model(
    y,
    X,
    Z,
    Ainv;
    ids = ped.ids,
    method = :REML,
    initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
)
payload_fit isa AnimalModelFit
```

The sparse REML validation optimizer uses `sparse_reml_loglik()` inside the
objective. It is REML-only. It is not AI-REML, not the default public R fitting
path, and not production sparse fitting.

```@example quickstart
sparse_fit = fit_sparse_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
fit_diagnostics(sparse_fit).target
```

For supplied-variance equation solving, the same validated spec can target
Henderson MME explicitly:

```@example quickstart
target_mme = fit_animal_model(
    spec;
    target = :henderson_mme,
    variance_components = (sigma_a2 = 1.0, sigma_e2 = 1.0),
)
target_mme isa HendersonMMEResult
```

This target is a solver at supplied variance components. It does not estimate
variance components and does not return log-likelihood, AIC, `df`, or optimizer
diagnostics.

The dense validation path is size-guarded. The guard is intended for tiny/local
bridge checks and fails before the current implementation forms dense
covariance or relationship matrices.

```@example quickstart
try
    fit_variance_components(spec; max_dense_cells = 17)
catch err
    sprint(showerror, err)
end
```

## Solve Henderson Equations At Supplied Variances

The first sparse equation-solve utility uses Henderson's mixed-model equations
at supplied variance components.

```@example quickstart
mme = henderson_mme(spec, 1.0, 1.0)
fixed_effects(mme)
```

```@example quickstart
breeding_values(mme).values
```

```@example quickstart
EBV(mme).values
```

This solves for fixed effects and animal-effect BLUPs/EBVs given variance
components. It does not estimate those variance components. The same tiny
validation path can expose supplied variance components, simple `h2`,
PEV (sparse selected inverse by default for a sparse `Ainv`), and reliability for the
supplied-variance MME result:

```@example quickstart
variance_components(mme)
```

```@example quickstart
heritability(mme)
```

```@example quickstart
prediction_error_variance(mme).values
```

```@example quickstart
reliability(mme).values
```

`accuracy(mme)` is available only when the derived reliability values are
finite and within `[0, 1]`. It errors instead of clipping validation-scale
values outside that range.

The test suite pins the same supplied-variance Henderson fixture as the R twin:
`sigma_a2 = 1.2`, `sigma_e2 = 0.8`, expected fixed effects, EBVs, fitted
values, and `h2 = 0.6`. That fixture is validation for equation solving only,
not variance-component estimation or fitted Mrode output validation.

## Extract Experimental Low-Level Results

The dense validation path has first extractors for variance components,
fixed effects, breeding values, EBV/BLUP aliases, fitted values, simple
univariate heritability, prediction error variance, reliability, and derived
accuracy. The variance-component,
heritability, PEV, and reliability extractors also accept supplied-variance
`HendersonMMEResult` objects. `breeding_values(fit)` and `fitted_values(fit)`
use the Henderson MME solve at the fit's variance components.

```@example quickstart
variance_components(fit)
```

```@example quickstart
breeding_values(fit).values
```

```@example quickstart
BLUP(fit).values
```

```@example quickstart
heritability(fit)
```

!!! warning "Syntax demonstration, not a heritability estimate"
    This three-animal toy response is exactly explained by its fixed-effect
    design. Both fitted variance components are therefore near zero, and the
    displayed heritability is an unstable ratio of two near-zero numbers. It
    carries no information about population heritability and must not be
    interpreted or reported.

```@example quickstart
prediction_error_variance(fit).values
```

```@example quickstart
reliability(fit).values
```

```@example quickstart
accuracy(fit).values
```

For R bridge work, `result_payload` returns the current bridge-facing names:

```@example quickstart
keys(result_payload(fit))
```

`fit_diagnostics()` returns compact metadata already stored on the result
object:

```@example quickstart
fit_diagnostics(fit)
```

These outputs are useful for tiny validation examples. They are not yet sparse
production EBVs, reliabilities, or prediction error variances.

For fitted `AnimalModelFit` objects, `result_payload(fit)` includes
`prediction_error_variance` and `reliability` as standard `(ids, values)` fields
computed through the `:selinv` selected-inversion path. The R twin can unpack
those top-level fields directly. This is still validation-scale bridge evidence,
not a production large-pedigree reliability claim.

For supplied-variance MME results, `fit_diagnostics(mme)` reports
`target = :henderson_mme`, supplied-variance status, `nobs`, and
`loglik = nothing`. It does not compute optimizer diagnostics or add
log-likelihood output to the Henderson target.

For checking R formula parity before fitting, the R twin also exposes
`model_spec()`. It validates `animal(1 | id, pedigree = ped)` and previews the
bridge payload and Julia targets without executing Julia.

## Julia Entry Points and Remaining Gaps

The generic Julia `fit_animal_model` entry point remains a placeholder. The
specialized Julia fitters, including `fit_ai_reml`, are implemented; the R
package dispatches supported models to those fitters through its bridge.

```@example quickstart
try
    fit_animal_model(nothing)
catch err
    sprint(showerror, err)
end
```

Large-pedigree performance hardening, production-scale reliability and
prediction-error variance, and relationship-object marshalling beyond sparse
`Z` remain development targets.

## R Syntax

R users write the public `hsquared` syntax. The standard supported route selects
the Julia engine automatically; explicit experimental targets use
`hs_control(engine = "julia")`:

```r
hsquared(
  y ~ sex + age + animal(1 | id, pedigree = ped),
  data = dat,
  family = gaussian(),
  control = hs_control(engine = "julia")
)
```

This R call is executable when the R and Julia packages are installed and the
local Julia project is configured. The Julia package supplies the engine pieces;
R defines the formula grammar, and Julia mirrors it ([Coming from R](coming-from-r.md)).

## Non-Gaussian marginal caveat

The experimental Poisson and binomial animal-model route defaults to the
Laplace marginal approximation. For binary data with one record per latent
animal effect, a converged interior Laplace fit can still underestimate the
additive latent variance. On the 874-record *Plodia* pupation full-sib dataset
reported in issue #430, Laplace estimated `V_A = 0.872`, 42% below an
exact-likelihood reference (`V_A = 1.500`); the package's variational fit gave
`V_A = 1.502` but was substantially slower on that dataset. This is one
dataset-specific bias measurement, not a universal correction factor.

For consequential binary analyses, compare `marginal = :laplace` with
`marginal = :variational` and report the chosen approximation. Their objective
values are not directly comparable: the variational value is an evidence lower
bound, while the Laplace value approximates the marginal log likelihood.
