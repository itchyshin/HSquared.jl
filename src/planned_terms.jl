const PLANNED_GENOMIC_QTL_TERMS = (:genomic, :single_step, :markers, :marker_scan, :qtl_scan)

const PLANNED_QUANTGEN_TERMS = (
    :permanent,
    :common_env,
    :maternal_genetic,
    :maternal_env,
    :paternal_genetic,
    :paternal_env,
    :cytoplasmic,
    :imprinting,
    :dominance,
    :epistasis,
    :relmat,
    :precision,
    :group,
    :unknown_parent_group,
    :inbreeding,
)

const PLANNED_MODEL_TERMS = (PLANNED_GENOMIC_QTL_TERMS..., PLANNED_QUANTGEN_TERMS...)

const FORMULA_STATUS_TERMS = (
    "animal(1 | id, pedigree = ped)",
    "permanent(1 | id)",
    "common_env(1 | group)",
    "maternal_genetic(1 | dam)",
    "maternal_env(1 | dam)",
    "paternal_genetic(1 | sire, pedigree = ped)",
    "paternal_env(1 | sire)",
    "cytoplasmic(1 | maternal_line)",
    "imprinting(1 | id, pedigree = ped, parent = \"maternal\")",
    "dominance(1 | id, pedigree = ped)",
    "epistasis(1 | id, pedigree = ped)",
    "relmat(1 | id, K = K)",
    "precision(1 | id, Q = Q)",
    "genomic(1 | id, Ginv = Ginv)",
    "single_step(1 | id, Hinv = Hinv)",
    "markers(M, model = \"random\")",
    "marker_scan(M, map = marker_map)",
    "qtl_scan(position, genotype_probs = probs)",
    "animal(trait | id, pedigree = ped, cov = us())",
    "animal(trait | id, pedigree = ped, cov = fa(K = 2))",
)

const FORMULA_STATUS_CATEGORIES = (
    "v0.1 animal model",
    fill("standard quantitative genetics", 6)...,
    fill("inheritance and relationship kernels", 6)...,
    fill("genomic and marker models", 5)...,
    fill("multivariate and factor analytic", 2)...,
)

const FORMULA_STATUS_PHASES = (
    "Phase 1",
    fill("Phase 2", 6)...,
    fill("Phase 3+", 6)...,
    fill("Phase 5", 5)...,
    fill("Phase 3-4", 2)...,
)

# Terms a formula can fit: see `_EFFECT_TARGETS` in hs_route.jl, which the tests compare.
const FITTED_FORMULA_TERMS =
    (:animal, :permanent, :common_env, :maternal_genetic, :relmat, :precision, :genomic, :single_step)

_status_term_fits(term) = Symbol(first(split(term, '('))) in FITTED_FORMULA_TERMS && !startswith(term, "animal(trait")

const FORMULA_STATUS_SYNTAX = map(FORMULA_STATUS_TERMS) do term
    _status_term_fits(term) ? "parsed" : startswith(term, "animal(trait") ? "planned" : "reserved"
end

const FORMULA_STATUS_FITTING = map(term -> _status_term_fits(term) ? "experimental" : "not available", FORMULA_STATUS_TERMS)

const FORMULA_STATUS_BEHAVIOR = map(FORMULA_STATUS_TERMS) do term
    _status_term_fits(term) ?
    "Use inside `hsquared(@hs(...), data)`, with R's spelling. The interface is experimental; the model keeps the status of its own row in validation_status()." :
    term == "animal(trait | id, pedigree = ped, cov = us())" ?
    "Roadmap syntax, refused in a formula. Fit several traits with `cbind(t1, t2) ~ ... + animal(1 | id, pedigree = ped)`." :
    startswith(term, "animal(trait") ?
    "R cov = fa() formula syntax remains reserved. The bounded Gaussian T4/K1 fit is a separate expert-control route; see validation_status() and the FA capability record." :
    "Reserved name, refused in a formula. Separate Julia engine functions have their own status."
end

"""
    FormulaStatusRow

Typed engine-term status row returned by [`formula_status`](@ref).

Rows use the same columns as the R twin's `formula_status()`: `term`, `category`,
`phase`, `syntax_status`, `fitting_status`, and `current_behavior`.
"""
struct FormulaStatusRow
    term::String
    category::String
    phase::String
    syntax_status::String
    fitting_status::String
    current_behavior::String
end

"""
    FormulaStatus

Container returned by [`formula_status`](@ref).
"""
struct FormulaStatus
    rows::Vector{FormulaStatusRow}
end

Base.length(status::FormulaStatus) = length(status.rows)
Base.firstindex(status::FormulaStatus) = firstindex(status.rows)
Base.lastindex(status::FormulaStatus) = lastindex(status.rows)
Base.getindex(status::FormulaStatus, index::Int) = status.rows[index]
Base.iterate(status::FormulaStatus, state...) = iterate(status.rows, state...)

"""
    formula_status()

List the model terms known to `HSquared.jl` and whether a formula can use them.

`parsed` terms work inside [`hsquared`](@ref) with R's spelling; that interface is
experimental. `reserved` and `planned` terms are refused. R defines the grammar and
its own `formula_status()` lists more rows, such as `rr()` and `metafounder()`, which
also work here. Bounded FA and genetic GLLVM expert-control fits are separate routes
and are not activated by `cov = fa()`. A parsed term says nothing about how well its
model has been validated; see [`validation_status`](@ref) for that.
"""
function formula_status()
    rows = [
        FormulaStatusRow(
            FORMULA_STATUS_TERMS[i],
            FORMULA_STATUS_CATEGORIES[i],
            FORMULA_STATUS_PHASES[i],
            FORMULA_STATUS_SYNTAX[i],
            FORMULA_STATUS_FITTING[i],
            FORMULA_STATUS_BEHAVIOR[i],
        ) for i in eachindex(FORMULA_STATUS_TERMS)
    ]

    return FormulaStatus(rows)
end

"""
    planned_model_terms()

Return the planned model-term names reserved by `HSquared.jl`.

These names mirror the R twin's inert formula markers. They reserve formula
vocabulary only; calling a term does not fit a model. Some corresponding direct
Julia utilities are available through separate entry points.
"""
planned_model_terms() = PLANNED_MODEL_TERMS

"""
    planned_genomic_qtl_terms()

Return the planned genomic, single-step, marker, and QTL term names.
"""
planned_genomic_qtl_terms() = PLANNED_GENOMIC_QTL_TERMS

"""
    planned_quantgen_terms()

Return the planned standard quantitative-genetic, parental, inheritance, and
custom-kernel term names.
"""
planned_quantgen_terms() = PLANNED_QUANTGEN_TERMS

function _planned_model_term_error(name::Symbol)
    direct = if name === :genomic
        " For direct genomic fitting, see `fit_gblup()` or `fit_gblup_reml()`."
    elseif name === :single_step
        " For direct single-step fitting, see `fit_single_step()` or `fit_single_step_reml()`."
    elseif name === :markers
        " For direct marker-effect fitting, see `fit_snp_blup()` or `fit_snp_blup_reml()`."
    elseif name === :marker_scan
        " For a direct marker scan, see `single_marker_scan()` or `mixed_model_marker_scan()`."
    elseif name === :group || name === :unknown_parent_group
        " The grouping term that works is a bare `(1 | group)` with `target = \"multi_effect\"`."
    elseif name === :inbreeding
        " Pedigree inbreeding is already used when the relationship inverse is built."
    else
        ""
    end
    # `rr()` and `metafounder()` work in a formula but are not rows of formula_status().
    name === :rr && throw(ArgumentError(
        "`rr()` is a formula term, not a function to call on its own. Use it inside an animal term, for example " *
        "`hsquared(@hs(y ~ animal(rr(age, order = 2) | id, pedigree = ped)), data; control = hs_control(" *
        "engine_control = (target = \"random_regression\",)))`; see `formula_status()`."))
    name === :metafounder && throw(ArgumentError(
        "`metafounder()` is a formula term, not a function to call on its own. Use it inside a formula, for example " *
        "`hsquared(@hs(y ~ metafounder(1 | id, pedigree = ped, group = mf_group, Gamma = Gamma)), data; " *
        "control = hs_control(engine_control = (target = \"metafounder\",)))`; see `formula_status()`."))
    name in FITTED_FORMULA_TERMS && throw(ArgumentError(
        "`$(name)()` is a formula term, not a function to call on its own. Use it inside a formula, for example " *
        "`hsquared(@hs(y ~ animal(1 | id, pedigree = ped) + ...), data)`; see `formula_status()`." * direct))
    throw(
        ArgumentError(
            "`$(name)()` is a reserved formula term; this formula-term route is not implemented." * direct,
        ),
    )
end

"""
    genomic(args...; kwargs...)

Genomic relationship model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling. Calling it on
its own is an error.
"""
genomic(args...; kwargs...) = _planned_model_term_error(:genomic)

"""
    single_step(args...; kwargs...)

Single-step pedigree/genomic relationship model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling. Calling it on
its own is an error.
"""
single_step(args...; kwargs...) = _planned_model_term_error(:single_step)

"""
    markers(args...; kwargs...)

Planned marker-effect model term.

Mirrors the R `markers()` formula marker. This function is intentionally
not implemented yet.
"""
markers(args...; kwargs...) = _planned_model_term_error(:markers)

"""
    marker_scan(args...; kwargs...)

Planned marker-scan / GWAS model term.

Mirrors the R `marker_scan()` formula marker. This function is intentionally
not implemented yet.
"""
marker_scan(args...; kwargs...) = _planned_model_term_error(:marker_scan)

"""
    qtl_scan(args...; kwargs...)

Planned QTL interval-scan model term.

Mirrors the R `qtl_scan()` formula marker. This function is intentionally
not implemented yet.
"""
qtl_scan(args...; kwargs...) = _planned_model_term_error(:qtl_scan)

"""
    permanent(args...; kwargs...)

Permanent-environment model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling. Calling it on
its own is an error.
"""
permanent(args...; kwargs...) = _planned_model_term_error(:permanent)

"""
    common_env(args...; kwargs...)

Common-environment model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling. Calling it on
its own is an error.
"""
common_env(args...; kwargs...) = _planned_model_term_error(:common_env)

"""
    maternal_genetic(args...; kwargs...)

Maternal-genetic model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling. Calling it on
its own is an error. Note: the correlated 2×2 direct–
maternal capability IS covered at validation scale (opt-in) via
`fit_direct_maternal_reml` / R `target="direct_maternal"`.
"""
maternal_genetic(args...; kwargs...) = _planned_model_term_error(:maternal_genetic)

"""
    maternal_env(args...; kwargs...)

Planned maternal-environment model term.

Mirrors the R `maternal_env()` formula marker. This function is intentionally
not implemented yet.
"""
maternal_env(args...; kwargs...) = _planned_model_term_error(:maternal_env)

"""
    paternal_genetic(args...; kwargs...)

Planned paternal-genetic model term.

Mirrors the R `paternal_genetic()` formula marker. This function is
intentionally not implemented yet.
"""
paternal_genetic(args...; kwargs...) = _planned_model_term_error(:paternal_genetic)

"""
    paternal_env(args...; kwargs...)

Planned paternal-environment model term.

Mirrors the R `paternal_env()` formula marker. This function is intentionally
not implemented yet.
"""
paternal_env(args...; kwargs...) = _planned_model_term_error(:paternal_env)

"""
    cytoplasmic(args...; kwargs...)

Planned cytoplasmic-inheritance model term.

Mirrors the R `cytoplasmic()` formula marker. This function is intentionally
not implemented yet.
"""
cytoplasmic(args...; kwargs...) = _planned_model_term_error(:cytoplasmic)

"""
    imprinting(args...; kwargs...)

Planned parent-of-origin / imprinting model term.

Mirrors the R `imprinting()` formula marker. This function is intentionally
not implemented yet.
"""
imprinting(args...; kwargs...) = _planned_model_term_error(:imprinting)

"""
    dominance(args...; kwargs...)

Planned dominance relationship model term.

Mirrors the R `dominance()` formula marker. This function is intentionally
not implemented yet.
"""
dominance(args...; kwargs...) = _planned_model_term_error(:dominance)

"""
    epistasis(args...; kwargs...)

Planned epistatic relationship model term.

Mirrors the R `epistasis()` formula marker. This function is intentionally
not implemented yet.
"""
epistasis(args...; kwargs...) = _planned_model_term_error(:epistasis)

"""
    relmat(args...; kwargs...)

Custom relationship-matrix model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling. Calling it on
its own is an error.
"""
relmat(args...; kwargs...) = _planned_model_term_error(:relmat)

"""
    precision(args...; kwargs...)

Custom precision-matrix model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling. Calling it on
its own is an error.
"""
precision(args...; kwargs...) = _planned_model_term_error(:precision)

"""
    animal(args...; kwargs...)

Additive-genetic (animal) model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling, for example
`animal(1 | id, pedigree = ped)`. Calling it on its own is an error.
"""
animal(args...; kwargs...) = _planned_model_term_error(:animal)

"""
    group(args...; kwargs...)

Reserved genetic-group model term.

Mirrors the R `group()` formula marker. A formula that uses it is refused. For a
grouping term that works, see bare `(1 | group)` with `target = "multi_effect"`.
"""
group(args...; kwargs...) = _planned_model_term_error(:group)

"""
    unknown_parent_group(args...; kwargs...)

Reserved unknown-parent-group model term.

Mirrors the R `unknown_parent_group()` formula marker. A formula that uses it is
refused.
"""
unknown_parent_group(args...; kwargs...) = _planned_model_term_error(:unknown_parent_group)

"""
    inbreeding(args...; kwargs...)

Reserved inbreeding-effect model term.

Mirrors the R `inbreeding()` formula marker. A formula that uses it is refused.
Pedigree inbreeding is already used when the relationship inverse is built.
"""
inbreeding(args...; kwargs...) = _planned_model_term_error(:inbreeding)

"""
    metafounder(args...; kwargs...)

Metafounder model term.

Use it inside a formula given to [`hsquared`](@ref), with R's spelling, for example
`metafounder(1 | id, pedigree = ped, group = mf_group, Gamma = Gamma)`. It fits
with `target = "metafounder"`. Calling it on its own is an error.
"""
metafounder(args...; kwargs...) = _planned_model_term_error(:metafounder)

"""
    rr(args...; kwargs...)

Random-regression marker for an animal term.

Use it inside an animal term given to [`hsquared`](@ref), with R's spelling:
`animal(rr(age, order = 2) | id, pedigree = ped)`. Calling it on its own is an error.
"""
rr(args...; kwargs...) = _planned_model_term_error(:rr)
