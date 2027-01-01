# Model Spec Grammar

This is the Julia engine's model-spec and planning-marker status page. It is
not an implementation promise or an authoritative R formula grammar.

R defines the formula grammar; Julia mirrors it. In Julia, write the same formula
with [`hsquared(@hs(...), dat)`](coming-from-r.md) (experimental). `HSquared.jl`
owns the validated engine payloads and numeric computations. Apart from the
explicitly named v0.1 bridge contract below, R-style spellings on this page are
comparison notation for Julia-local reserved markers. Check
[hsquared's formula status](https://itchyshin.github.io/hsquared/reference/formula_status.html)
for what the R parser currently accepts, and the narrative
[Formula grammar](https://itchyshin.github.io/hsquared/articles/formula-grammar.html)
article for reserved vs fitted terms.

## Parsed Today

The canonical portable R formula shape parsed into the current v0.1 bridge
contract is:

```r
y ~ fixed + animal(1 | id, pedigree = ped)
```

When `data = hs_data(..., pedigree = ped)` supplies the pedigree bundle, the R
parser also accepts the shorthand:

```r
y ~ fixed + animal(1 | id)
```

That shorthand fills the same explicit-pedigree contract on the R side. It is
not a new Julia engine term and it does not change the bridge payload.

Julia receives the corresponding low-level engine pieces:

```julia
spec = animal_model_spec(y, X, Z, Ainv; ids = ids, method = :REML)
```

The Julia side can validate this spec, evaluate dense and sparse objective
pieces, and run experimental low-level dense validation paths. An experimental
sparse REML optimizer also exists at validation scale; broader production sparse
animal-model fitting remains planned.

On the R side, `model_spec()` now previews the same v0.1 formula-to-bridge
contract without fitting or executing Julia. It reports response, family,
method, fixed-effect columns, sparse `Z` dimensions, normalized animal IDs,
observed ID mapping, pedigree founder count, and Julia targets.

## Status Diagnostic

`formula_status()` lists the model terms and says which ones a formula can use.
`parsed` terms work inside `hsquared(@hs(...), data)`, an experimental interface.
A parsed term says nothing about how well its model has been validated; see
[Validation status](validation-status.md). R has more rows, such as `rr()` and
`metafounder()`, which also work here.

```@example grammar
using HSquared
for row in formula_status()
    println(rpad(row.term, 62), rpad(row.syntax_status, 10), row.fitting_status)
end
```

In direct Julia code, the custom precision-kernel marker is qualified as
`HSquared.precision()` because `Base.precision` already exists. The grammar
status table keeps the R formula spelling `precision(1 | id, Q = Q)`.

The R-side `animal(1 | id)` shorthand for `data = hs_data(..., pedigree = ped)`
is intentionally not a separate Julia status row. It is an input default that
normalizes to the explicit `animal(1 | id, pedigree = ped)` contract.

## Reserved Phase 2+ Quantitative-Genetic Terms

R defines the formula grammar, and Julia mirrors it. Terms that R can fit work
inside a formula, `@hs(y ~ animal(1 | id, pedigree = ped) + permanent(1 | id))`;
see [Coming from R](coming-from-r.md). Called on their own, outside a formula,
these Julia functions are inert:

```julia
planned_quantgen_terms()
permanent()
common_env()
maternal_genetic()
maternal_env()
paternal_genetic()
paternal_env()
cytoplasmic()
imprinting()
dominance()
epistasis()
relmat()
HSquared.precision()
```

Called on their own they throw an error and fit nothing.

`HSquared.precision()` is qualified because Julia `Base` already exports
`precision`. The placeholder bridge term remains `:precision`.

## Reserved Genomic, Marker, And QTL Terms

Called on their own, outside a formula, these Julia functions are inert.
`genomic()` and `single_step()` work inside `@hs(...)`:

```julia
planned_genomic_qtl_terms()
genomic()
single_step()
markers()
marker_scan()
qtl_scan()
```

Called on their own they throw an error and fit nothing.

## Planned Multivariate And Factor-Analytic Syntax

These are roadmap examples only:

```r
y ~ trait + trait:sex +
  animal(trait | id, pedigree = ped, cov = us()) +
  residual(trait | unit, cov = us())

y ~ trait + trait:sex +
  animal(trait | id, pedigree = ped, cov = fa(K = 2))
```

A formula with these terms is refused. To fit several traits, write
`cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped)`. The bounded Gaussian FA fit is available through a separate expert-
control route, and the Poisson genetic GLLVM fit is a separate target. Neither
is enabled by these formula spellings. See the capability and validation
status pages for the fitted cells and their limits; `cov = fa()` remains
reserved formula syntax.

## Error Rule

Unsupported syntax should fail early as planned, not implemented. It must not
be silently treated as a fixed effect, an ordinary random effect, or an
implemented Julia engine capability.
