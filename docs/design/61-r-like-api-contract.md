# R-like user API: internal contract

Status: implemented, experimental (`V0-FORMULA-API`). Written before the code; where they differ, the code and `docs/src/coming-from-r.md` are right.

HSquared.jl will accept the hsquared R formula spelling, for example
`hsquared(@hs(y ~ sex + animal(1 | id, pedigree = ped)), dat)`, and return R's
labelled results. R defines the grammar; Julia mirrors it. This file fixes the
shapes shared by the parser, the model specification, the fit object and the
result functions.

## Parsed formula

    struct HSFormula
        lhs                      # AST node (response)
        rhs                      # AST node (whole right-hand side, R precedence and grouping)
        source::String           # formula as text, R spelling
        lookup::Dict{Any,Function}   # AST node => zero-argument closure giving the caller's value
    end

AST nodes are plain Julia values in ONE normal form, identical from `@hs(...)` and `hs"..."`:
- names: Symbol (`:sex`, Symbol("body.mass")); numbers: Int when written as an integer, else Float64;
  strings: String; TRUE/FALSE: Bool; NULL: nothing; NA: missing
- operators and calls: Expr(:call, head::Symbol, args...) with R's operator name as head:
  :+ :- :* :/ :^ Symbol(":") Symbol("%in%") Symbol("|") Symbol("||") Symbol("\$") :~ and any function name
- named arguments: Expr(:kw, name::Symbol, value), kept in written order
- parentheses: Expr(:call, Symbol("("), x), as in R's own parse tree
`lookup` has one closure per named-argument value inside a function-call term, and one per
Symbol appearing in it, evaluated in the caller's scope. A closure may throw UndefVarError; callers handle it.
Helpers: `rhs_terms(f)` splits top-level `+` into an ordered vector (R's hs_split_additive_rhs);
`r_deparse(node)` gives R text.

## Model specification, tables and fit object

Files and owners (nobody edits another owner's file; src/HSquared.jl only gets your own include/export lines):
- src/formula.jl ............ formula builder
- src/model_spec.jl ......... spec builder
- src/hs_fit.jl, src/hs_extractors.jl ... results builder
- src/hs_gwas.jl ............ marker builder
- src/hs_route.jl ........... routing: hsquared()

Table: `struct HSTable; columns::Vector{Pair{Symbol,AbstractVector}}; end` in src/hs_fit.jl. R column names and order.
Tables.jl column access; `t.estimate` and `t[:estimate]` return the column; prints like an R data.frame. R's NA is `missing`; R's NaN stays NaN.

Spec: `build_model_spec(f::HSFormula, data; family = :gaussian, REML = true, allow_families)` returns
`HSModelSpec` with fields that mirror R's hs_build_model_spec() list:
  formula, fixed_formula_text, family (family, link), method, response (name, values, trait_names, multivariate, n_trials...),
  fixed (terms, design, colnames, contrasts), random (ordered name => NamedTuple, same names as R), target_text
and `build_payload(spec)` returns `HSPayload` with fields that mirror R's hs_build_bridge_payload():
  y, Y, X, Z (sparse), Z2, effect2, random_effects, random_regression, Ainv, group_of, Gamma, gamma_labels,
  relationship_source, method, family, n_trials, ids, pedigree (id, sire, dam, sire_index, dam_index, original_order), metadata
Data: any Tables.jl table, a NamedTuple of vectors, or an `hs_data()` bundle. Text and categorical columns behave as R
character and factor columns (character: levels sorted as R sorts them; categorical: its own level order).

Fit: `mutable struct HSquaredFit; formula; spec::NamedTuple (method, family, target); payload; native; result::OrderedDict-like{Symbol,Any}; warnings::Vector{String}; engine::String; end`
`result` has the SAME keys, nesting, labels and units as R's `fit$result`. For the default animal model:
  variance_components(component, estimate) heritability(term, estimate) breeding_values(id, value)
  fixed_effects(named) random_effects(animal=>table) loglik df nobs predictions(.fitted) diagnostics converged
  prediction_error_variance reliability heritability_interval(estimate, lower, upper, level, se, method)
  variance_component_se(component, se) heritability_se variance_components_plot_data breeding_values_plot_data se_method
Result functions read `result` (and payload where R does) only. None refits or recomputes from `native`.
Named vectors: `HSNamed(names, values)` in src/hs_fit.jl, indexable by name and position.

Errors: `HSquaredError(class::Symbol, message)` in src/hs_fit.jl; class is R's condition class when it has one
(e.g. :hsquared_unsupported_syntax), else :error. Message text follows R's, with R-only code replaced by the Julia equivalent.
Existing engine functions, methods and results must not change. Existing generics (heritability, breeding_values, ...) get
new methods for ::HSquaredFit; never widen or alter an existing method. New dependencies allowed: StatsAPI, Tables only.
