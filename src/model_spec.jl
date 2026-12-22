"""
    GaussianFamily()

Marker for the Phase 1 Gaussian animal-model family.
"""
struct GaussianFamily end

"""
    AnimalModelSpec

Bridge-ready low-level specification for the first Gaussian animal-model
engine target.

The spec stores the response `y`, fixed-effect design `X`, animal-effect design
`Z`, sparse relationship precision `Ainv`, encoded animal `ids`, family marker,
fitting `method`, and optionally `relationship_diag`, a precomputed
`diag(inv(Ainv))` (`1 .+ F` for a pedigree `Ainv`; `nothing` when absent). It
validates dimensions only; it does not fit a model.
"""
struct AnimalModelSpec{TY<:AbstractVector,TX<:AbstractMatrix,TZ<:AbstractMatrix,TQ<:AbstractMatrix,TID<:AbstractVector}
    y::TY
    X::TX
    Z::TZ
    Ainv::TQ
    ids::TID
    family::GaussianFamily
    method::Symbol
    relationship_diag::Union{Nothing,Vector{Float64}}
end

AnimalModelSpec(y, X, Z, Ainv, ids, family::GaussianFamily, method::Symbol) =
    AnimalModelSpec(y, X, Z, Ainv, ids, family, method, nothing)

"""
    animal_model_spec(y, X, Z, Ainv; ids = nothing, family = GaussianFamily(),
                      method = :REML, relationship_diag = nothing)

Validate and store the low-level inputs for the first Gaussian animal-model
engine target.

This function checks dimensions, ID length, family, and `method`. It is the
Julia-side mirror of the R parser contract, not a fitting routine.

`relationship_diag`, when supplied, must be `diag(inv(Ainv))` in the row order of
`Ainv`: for a pedigree precision that is `1 .+ inbreeding_coefficients(pedigree)`
of the same normalized pedigree that built `Ainv`. [`reliability`](@ref) then reads
its denominator from it (under the default `method = :auto`) instead of a selected
inverse of `Ainv`. It is checked for length, finiteness, and positivity only — not
for consistency with `Ainv` — so pass it only when it comes from the same source.
The R bridge attaches it automatically when it builds `Ainv` from pedigree rows.
"""
function animal_model_spec(
    y::AbstractVector,
    X::AbstractMatrix,
    Z::AbstractMatrix,
    Ainv::AbstractMatrix;
    ids = nothing,
    family = GaussianFamily(),
    method = :REML,
    relationship_diag = nothing,
)
    normalized_method = _coerce_method(method)
    normalized_method in (:ML, :REML) ||
        throw(ArgumentError("method must be :ML or :REML"))

    family isa GaussianFamily ||
        throw(ArgumentError("family must be GaussianFamily() in Phase 1"))

    n = length(y)
    size(X, 1) == n ||
        throw(ArgumentError("X must have one row per response value"))
    size(Z, 1) == n ||
        throw(ArgumentError("Z must have one row per response value"))
    size(Ainv, 1) == size(Ainv, 2) ||
        throw(ArgumentError("Ainv must be square"))
    size(Z, 2) == size(Ainv, 1) ||
        throw(ArgumentError("Z columns must match Ainv dimensions"))

    encoded_ids = ids === nothing ? collect(1:size(Ainv, 1)) : collect(ids)
    length(encoded_ids) == size(Ainv, 1) ||
        throw(ArgumentError("ids length must match Ainv dimensions"))

    rdiag = relationship_diag === nothing ? nothing : Vector{Float64}(relationship_diag)
    if rdiag !== nothing
        length(rdiag) == size(Ainv, 1) ||
            throw(ArgumentError("relationship_diag length must match Ainv dimensions"))
        all(x -> isfinite(x) && x > 0, rdiag) ||
            throw(ArgumentError("relationship_diag must be finite and positive (it is diag(inv(Ainv)))"))
    end

    return AnimalModelSpec(y, X, Z, Ainv, encoded_ids, family, normalized_method, rdiag)
end

function _coerce_method(method::Symbol)
    return Symbol(uppercase(String(method)))
end

function _coerce_method(method::AbstractString)
    return Symbol(uppercase(method))
end

function _coerce_method(method)
    throw(ArgumentError("method must be :ML, :REML, \"ML\", or \"REML\""))
end

# ======================================================================
# R-twin model specification: the Julia equivalent of hsquared's
# hs_build_model_spec() (R/model-spec.R) and hs_build_bridge_payload()
# (R/bridge-payload.R). R's code is the authority; where R stops, this stops.
# ======================================================================

"""
    HSSpecList

An ordered name => value list, like an R named list: `x.name`, `x[:name]`,
`keys(x)` and `haskey(x, :name)` all work, and the order is R's.
"""
struct HSSpecList
    names::Vector{Symbol}
    values::Vector{Any}
end

HSSpecList() = HSSpecList(Symbol[], Any[])
HSSpecList(pairs::Pair...) = HSSpecList(Symbol[Symbol(p.first) for p in pairs], Any[p.second for p in pairs])

Base.keys(x::HSSpecList) = x.names
Base.values(x::HSSpecList) = x.values
Base.length(x::HSSpecList) = length(x.names)
Base.haskey(x::HSSpecList, k::Symbol) = k in getfield(x, :names)
Base.iterate(x::HSSpecList, i = 1) = i > length(x.names) ? nothing : (x.names[i] => x.values[i], i + 1)
Base.propertynames(x::HSSpecList, ::Bool = false) = Tuple(getfield(x, :names))
function Base.getindex(x::HSSpecList, k::Symbol)
    i = findfirst(==(k), getfield(x, :names))
    i === nothing && throw(KeyError(k))
    return getfield(x, :values)[i]
end
function Base.getproperty(x::HSSpecList, k::Symbol)
    (k === :names || k === :values) && return getfield(x, k)
    i = findfirst(==(k), getfield(x, :names))
    i === nothing && throw(KeyError(k))
    return getfield(x, :values)[i]
end
function Base.get(x::HSSpecList, k::Symbol, default)
    i = findfirst(==(k), getfield(x, :names))
    return i === nothing ? default : getfield(x, :values)[i]
end
function Base.push!(x::HSSpecList, p::Pair)
    push!(getfield(x, :names), Symbol(p.first))
    push!(getfield(x, :values), p.second)
    return x
end
Base.show(io::IO, x::HSSpecList) = print(io, "HSSpecList(", join(x.names, ", "), ")")

"""
    HSPedigreeSpec

A validated, topologically ordered pedigree (R's `hs_pedigree_spec`): `data`
(id, sire, dam in normalized order), `ids`, `observed_ids`, `parent_index`
(1-based rows, 0 = unknown) and `original_order`.
"""
struct HSPedigreeSpec
    data::NamedTuple{(:id, :sire, :dam),Tuple{Vector{String},Vector{Union{Missing,String}},Vector{Union{Missing,String}}}}
    columns::NamedTuple{(:id, :sire, :dam),Tuple{Int,Int,Int}}
    ids::Vector{String}
    observed_ids::Vector{String}
    parent_index::NamedTuple{(:sire, :dam),Tuple{Vector{Int},Vector{Int}}}
    original_order::Vector{Int}
end

Base.show(io::IO, p::HSPedigreeSpec) = print(io, "HSPedigreeSpec(", length(p.ids), " animals)")

"""
    HSModelSpec

What `build_model_spec` returns: the Julia mirror of R's `hs_build_model_spec()`
list. Fields: `formula`, `fixed_formula_text`, `family` (family, link), `method`
(`"REML"` or `"ML"`), `response`, `fixed` (terms, design, colnames, contrasts),
`random` (an [`HSSpecList`](@ref), same names as R) and `target_text`.
"""
struct HSModelSpec
    formula::Any
    fixed_formula_text::String
    family::NamedTuple{(:family, :link),Tuple{String,String}}
    method::String
    response::Any
    fixed::Any
    random::HSSpecList
    target_text::String
end

Base.show(io::IO, s::HSModelSpec) =
    print(io, "HSModelSpec(", s.response.name, " ~ ", join(s.fixed.terms, " + "), "; random: ", join(keys(s.random), ", "), ")")

"""
    HSPayload

What `build_payload` returns: the Julia mirror of R's `hs_build_bridge_payload()`
list. Fields keep R's names, order and `nothing` for R's `NULL`; read them with
`payload.y`, `payload[:X]`, `keys(payload)`.
"""
struct HSPayload
    fields::HSSpecList
end

Base.keys(p::HSPayload) = keys(getfield(p, :fields))
Base.haskey(p::HSPayload, k::Symbol) = haskey(getfield(p, :fields), k)
Base.getindex(p::HSPayload, k::Symbol) = getfield(p, :fields)[k]
Base.getproperty(p::HSPayload, k::Symbol) = k === :fields ? getfield(p, :fields) : getfield(p, :fields)[k]
Base.propertynames(p::HSPayload, ::Bool = false) = Tuple(keys(getfield(p, :fields)))
Base.show(io::IO, p::HSPayload) = print(io, "HSPayload(", join(keys(p), ", "), ")")

# ------------------------------------------------------------- model data

# `data` as the spec builder sees it: the phenotype columns, the bundle
# components (R's hs_data lookup scope) and the caller's scope.
struct _ModelData
    names::Vector{String}
    cols::Dict{String,Any}
    n::Int
    components::Vector{Pair{String,Any}}
    is_bundle::Bool
    genotype_id::Union{Nothing,String}
    genotype_ids::Vector{String}
    caller::Dict{Any,Function}
end

const _BUNDLE_COMPONENTS = ("phenotypes", "pedigree", "genotypes", "markers", "expression", "annotation", "environment")

function _model_data(data, f)
    caller = f.lookup
    if data isa HSData
        pheno = _table_columns(data.phenotypes)
        pheno === nothing && _stop("`data` is an `hs_data` object, but `data.phenotypes` is not a table.")
        comps = Pair{String,Any}[]
        for nm in _BUNDLE_COMPONENTS
            v = nm == "phenotypes" ? data.phenotypes : getfield(data, Symbol(nm))
            v === nothing || push!(comps, nm => v)
        end
        cols, n = _prep_columns(pheno)
        return _ModelData(first.(pheno), cols, n, comps, true, String(data.genotype_id), data.id_map.genotype_ids, caller)
    end
    pheno = _table_columns(data)
    pheno === nothing && return nothing
    cols, n = _prep_columns(pheno)
    return _ModelData(first.(pheno), cols, n, Pair{String,Any}[], false, nothing, String[], caller)
end

function _prep_columns(pairs)
    cols = Dict{String,Any}()
    n = isempty(pairs) ? 0 : length(last(first(pairs)))
    for (k, v) in pairs
        v isa AbstractVector || _stop("`data` column `", k, "` must be a vector.")
        length(v) == n || _stop("`data` columns must all have the same length.")
        cols[k] = _norm_col(v)
    end
    return cols, n
end

_component(md::_ModelData, name::AbstractString) =
    md.is_bundle ? get(Dict(md.components), String(name), nothing) : nothing

# Evaluate a named-argument expression the way R's eval(expr, data, env) does:
# data columns, then the bundle components, then the caller's scope. A literal
# is its own value. Throws on anything else.
function _eval_expr(expr, md::_ModelData)
    if expr isa Symbol
        haskey(md.cols, String(expr)) && return md.cols[String(expr)]
        for (k, v) in md.components
            k == String(expr) && return v
        end
        haskey(md.caller, expr) && return md.caller[expr]()
        error("object not found")
    end
    (expr isa Real || expr isa AbstractString || expr === nothing || expr === missing) && return expr
    haskey(md.caller, expr) && return md.caller[expr]()
    error("cannot evaluate")
end

function _fallback_scope(md::_ModelData)
    return function (s::Symbol)
        for (k, v) in md.components
            k == String(s) && return v
        end
        haskey(md.caller, s) && return md.caller[s]()
        error("object not found")
    end
end

# ------------------------------------------------------------- the builder

_plural(n, one, many) = n > 1 ? many : one
_ticks(xs) = join(("`$(x)`" for x in xs), ", ")

const _FAMILY_LINKS = Dict("gaussian" => "identity", "poisson" => "log", "binomial" => "logit")

function _family_object(family)
    if family isa Symbol || family isa AbstractString
        nm = String(family)
        return (family = nm, link = get(_FAMILY_LINKS, nm, "unknown"))
    elseif family isa NamedTuple && haskey(family, :family)
        nm = String(family.family)
        lk = haskey(family, :link) ? String(family.link) : get(_FAMILY_LINKS, nm, "unknown")
        return (family = nm, link = lk)
    end
    _stop("`family` must be a family such as `:gaussian`, `:poisson` or `:binomial`.")
end

"""
    build_model_spec(f::HSFormula, data; family = :gaussian, REML = true,
                     allow_families = (:gaussian,)) -> HSModelSpec

Turn a parsed formula and a data table into the model specification R's
`hs_build_model_spec()` makes: the response, the fixed-effect design
(`model.matrix()` columns, names and order), and the random-effect terms.
`data` is any Tables.jl table, a `NamedTuple` of columns, or an [`HSData`](@ref)
bundle (terms look in the data, then the bundle, then the caller). Anything R
refuses is refused here with an [`HSquaredError`](@ref).

```julia
f = @hs(y ~ sex + animal(1 | id, pedigree = ped))
spec = build_model_spec(f, (y = [1.0, 2.0, 3.0], sex = ["f", "m", "f"], id = ["a", "b", "c"]))
```
"""
function build_model_spec(f, data; family = :gaussian, REML = true, allow_families = (:gaussian,))
    f.lhs === nothing && _stop("`formula` must be a two-sided formula.")
    md = _model_data(data, f)
    md === nothing && _stop("`data` must be a table: a data frame, a NamedTuple of columns, or an `hs_data()` bundle.")
    fam = _validate_model_inputs(family, REML, allow_families)

    rhs_terms = _split_additive(f.rhs)
    any(t -> t === Symbol("."), rhs_terms) && _abort_unsupported(
        "The `.` all-columns shorthand is not supported. List the fixed-effect ",
        "terms explicitly, for example `y ~ sex + age + animal(1 | id, pedigree = ped)`.")

    planned = findfirst(t -> _is_planned_marker_call(t) && !_is_second_effect_call(t) &&
                             !_is_relinv_primary_call(t) && !_is_call(_unwrap(t), "metafounder"), rhs_terms)
    planned === nothing || _stop_planned_marker(rhs_terms[planned])

    animal_pos = findall(t -> _is_call(_unwrap(t), "animal"), rhs_terms)
    relinv_pos = findall(_is_relinv_primary_call, rhs_terms)
    metafounder_pos = findall(t -> _is_call(_unwrap(t), "metafounder"), rhs_terms)
    primary_pos = vcat(animal_pos, relinv_pos, metafounder_pos)
    isempty(primary_pos) && _abort_unsupported(
        "`formula` must contain exactly one primary term: ",
        "`animal(1 | id, pedigree = ped)`, `genomic(1 | id, Ginv = Ginv)`, ",
        "`metafounder(1 | id, pedigree = ped, group = mf_group, Gamma = Gamma)`, ",
        "`relmat(1 | id, K = K)`, or `precision(1 | id, Q = Q)`.")
    length(primary_pos) > 1 && _abort_unsupported(
        "`formula` can contain only one primary effect ",
        "(`animal()`, `genomic()`, `single_step()`, `metafounder()`, ",
        "`relmat()`, or `precision()`).")

    if length(animal_pos) == 1
        primary_type = "animal"
        primary = _parse_animal_call(rhs_terms[animal_pos[1]], md)
    elseif length(relinv_pos) == 1
        primary = _parse_relinv_primary_call(rhs_terms[relinv_pos[1]], md)
        primary_type = primary.type
    else
        primary_type = "metafounder"
        primary = _parse_metafounder_call(rhs_terms[metafounder_pos[1]], md)
    end

    second_pos = findall(_is_second_effect_call, rhs_terms)
    second = nothing
    if !isempty(second_pos) && primary_type != "animal"
        _abort_unsupported("A second random effect (`permanent()`/`common_env()`/",
            "`maternal_genetic()`) requires an `animal()` primary term, not `", primary_type, "()`.")
    end
    length(second_pos) > 1 && _abort_unsupported(
        "`formula` can contain at most one additional random effect ",
        "(`permanent()`, `common_env()`, or `maternal_genetic()`) alongside ",
        "`animal()`. For more independent random effects, use bare ",
        "`(1 | group)` terms with `target = \"multi_effect\"`.")
    length(second_pos) == 1 && (second = _parse_second_effect_call(rhs_terms[second_pos[1]], md, primary))

    leftover = setdiff(eachindex(rhs_terms), vcat(primary_pos, second_pos))
    dbl = findfirst(i -> _is_call(_unwrap(rhs_terms[i]), "||"), leftover)
    dbl === nothing || _stop_unsupported_random_effect(rhs_terms[leftover[dbl]])
    bar_pos = [i for i in leftover if _is_call(_unwrap(rhs_terms[i]), "|")]
    iid_effects = NamedTuple[]
    for pos in bar_pos
        _is_bare_iid_intercept(rhs_terms[pos]) ? push!(iid_effects, _parse_bare_iid_call(rhs_terms[pos], md)) :
            _stop_unsupported_random_effect(rhs_terms[pos])
    end
    for pos in leftover
        _check_nested_effect(rhs_terms[pos])
    end

    fixed_terms = Any[rhs_terms[i] for i in eachindex(rhs_terms) if !(i in primary_pos || i in second_pos || i in bar_pos)]
    off = findfirst(t -> _is_call(_unwrap(t), "offset"), fixed_terms)
    off === nothing || _abort_unsupported("Offset terms (`", _deparse(fixed_terms[off]),
        "`) are planned, not implemented in v0.1. Remove the `offset()` term ",
        "before fitting. Run `formula_status()` for the live list of which terms ",
        "parse and which fit.")

    fixed_rhs = isempty(fixed_terms) ? 1 : reduce((l, r) -> Expr(:call, :+, l, r), fixed_terms)
    fixed_text = string(_deparse(f.lhs), " ~ ", _deparse(fixed_rhs))

    tm = _terms(f.lhs, fixed_rhs)
    scope = _Scope(md.cols, md.n, _fallback_scope(md))
    values = Any[_eval(v, scope) for v in tm.vars]
    for (i, v) in enumerate(values)
        len = v isa _NumMat ? size(v.data, 1) : length(v)
        len == md.n || _stop("variable lengths differ (found for '", tm.labels[i], "')")
    end
    fixed_idx = 2:length(tm.vars)
    for i in fixed_idx
        _has_na(values[i]) && _stop("Missing values in fixed-effect variables are not implemented. ",
            "For multivariate responses, use `NA` only inside the `cbind()` ",
            "response matrix to mark missing trait records.")
    end

    response = _build_response_spec(f.lhs, values[1], fam)
    _validate_fixed_model_frame(tm, values, md.n)
    design, colnames, contrasts = _model_matrix(tm, values, md.n)
    _validate_fixed_design(design)

    random = HSSpecList()
    push!(random, Symbol(primary_type) => primary)
    if second !== nothing
        push!(random, Symbol(second.type) => second)
    end
    target = _primary_target(primary_type, primary)
    if second !== nothing
        target = second.type == "permanent" ? "fit_repeatability_reml(y, X, Z, Ainv; method = :REML)" :
            "fit_two_effect_reml(y, X, Z, Ainv, Z2, Ainv2; method = :REML)"
    end
    if !isempty(iid_effects)
        primary_type == "animal" || _abort_unsupported(
            "A bare `(1 | group)` i.i.d. random effect currently combines only with ",
            "an `animal(1 | id, pedigree = ped)` primary term, not `", primary_type,
            "()`. Genomic, single-step, and metafounder multi-effect models are ",
            "planned, not implemented.")
        primary.design == "random_regression" && _abort_unsupported(
            "A bare `(1 | group)` i.i.d. random effect does not (yet) combine with ",
            "an `animal(rr(...) | id)` random-regression design; both are opt-in, ",
            "and the combination is planned, not implemented.")
        second === nothing || _abort_unsupported(
            "A bare `(1 | group)` random effect cannot be combined with `", second.type,
            "()` in the same formula; the fit would silently drop it. ",
            "Remove the `(1 | group)` term, or drop `", second.type, "()` and use bare `(1 | group)` terms with ",
            "`target = \"multi_effect\"`.")
        push!(random, :iid_effects => iid_effects)
        target = "fit_multi_effect_reml(y, X, [(Z_i, Ainv_i) ...]; ids = [block.ids ...])"
    end
    primary.design == "random_regression" && second !== nothing && _abort_unsupported(
        "A `rr(...)` random-regression term in `animal()` is a single-effect, ",
        "opt-in model; combining it with a second random effect ",
        "(`permanent()`/`common_env()`/`maternal_genetic()`) is planned, not implemented.")
    if response.multivariate
        mv_permanent = second !== nothing && second.type == "permanent"
        if primary_type != "animal" || (second !== nothing && !mv_permanent) || !isempty(iid_effects)
            _abort_unsupported(
                "The multivariate path currently supports ",
                "`cbind(...) ~ fixed + animal(1 | id, pedigree = ped)` and the ",
                "experimental repeated-measures extension ",
                "`+ permanent(1 | id)` (hsquared#237). Multivariate genomic, ",
                "single-step, common-environment, maternal, and multi-effect ",
                "models are planned, not implemented.")
        end
        primary.design == "random_regression" && _abort_unsupported(
            "Multivariate random regression (`cbind(...)` response with a ",
            "`rr(...)` term) is planned, not implemented. Use a univariate ",
            "response with the opt-in `target = \"random_regression\"` path.")
        target = mv_permanent ? "fit_multivariate_repeatability_reml(Y, X, Z, Ainv; method = :REML)" :
            "fit_multivariate_reml(Y, X, Z, Ainv; method = :REML)"
    end

    return HSModelSpec(
        f, fixed_text, fam, REML ? "REML" : "ML", response,
        (terms = String[term_label(tm, t) for t in tm.terms], design = design, colnames = colnames, contrasts = contrasts),
        random, target)
end

function _validate_model_inputs(family, REML, allow_families)
    fam = _family_object(family)
    ok = Symbol(fam.family) in Symbol.(allow_families) && get(_FAMILY_LINKS, fam.family, nothing) == fam.link
    ok || _abort_unsupported(
        "The requested family `", fam.family, "(", fam.link, ")` is not fitted on this path. ",
        "The default path fits `family = :gaussian` (identity link). Non-Gaussian `:poisson` (log) and ",
        "`:binomial` (logit; binary 0/1, or `cbind(successes, failures)` counts) ",
        "fit through the experimental, opt-in non-Gaussian target: a latent-scale GLMM ",
        "(engine row V6-LAPLACE/VA, partial) with a Laplace marginal likelihood or hybrid ",
        "variational-Laplace objective; the 0.9 conditional three-field h2 contract remains ",
        "experimental and not coverage-calibrated. Use `build_model_spec` with `family = :gaussian` ",
        "to inspect the contract without fitting.")
    REML isa Bool || _stop("`REML` must be `true` or `false`.")
    return fam
end

function _has_na(v)
    v isa HSFactor && return any(==(0), v.codes)
    v isa _NumMat && return any(e -> ismissing(e) || isnan(e), v.data)
    return any(e -> ismissing(e) || (e isa AbstractFloat && isnan(e)), v)
end

# The model frame's factor/character columns need two observed levels to be
# coded as contrasts (R's hs_validate_fixed_model_frame).
function _validate_fixed_model_frame(tm::_Terms, values, n)
    nfixed = length(tm.vars) - 1
    nfixed == 0 && return
    n == 0 && _stop("The fixed-effect model frame has zero rows. Provide `data` with at ",
        "least one observed record before fitting.")
    for i in 2:length(tm.vars)
        v = values[i]
        (v isa HSFactor || (v isa AbstractVector && _kind(v) === :character)) || continue
        observed = v isa HSFactor ? unique(c for c in v.codes if c != 0) : unique(e for e in v if !ismissing(e))
        k = length(observed)
        k < 2 && _stop("The fixed-effect term `", tm.labels[i], "` has ",
            k == 0 ? "no observed levels" : "only one observed level",
            ", so it cannot be coded as a contrast. Drop it or supply at least two ",
            "levels before fitting.")
    end
end

function _validate_fixed_design(X::Matrix{Float64})
    size(X, 2) == 0 && return
    all(isfinite, X) || _stop("NA/NaN/Inf in foreign function call (arg 1)")
    _qr_rank(X) < size(X, 2) && _stop("The fixed-effect design matrix is rank deficient. Remove redundant ",
        "fixed-effect columns before fitting.")
end

# ----------------------------------------------------------------- response

function _build_response_spec(lhs, response, fam)
    # model.response() drops a one-column matrix to a vector.
    response isa _NumMat && size(response.data, 2) == 1 && (response = vec(response.data))
    is_cbind = _is_call(_unwrap(lhs), "cbind")
    is_matrix = response isa _NumMat
    if is_matrix && size(response.data, 2) == 2 && is_cbind && fam.family == "binomial" && fam.link == "logit"
        return _build_binomial_counts_response(lhs, response)
    end
    if response isa AbstractVector && is_cbind && _kind(response) === :character
        _validate_cbind_bare_columns(_unwrap(lhs))
        _stop("Multivariate `cbind()` responses must be numeric.")
    end
    if is_matrix
        is_cbind || _stop("Multivariate responses must use `cbind(trait1, trait2, ...)` on the left-hand side.")
        _validate_cbind_bare_columns(_unwrap(lhs))
        values = response.data
        size(values, 2) < 2 && _stop("Multivariate `cbind()` responses require at least two trait columns.")
        observed = [!(ismissing(e) || isnan(e)) for e in values]
        any(observed .& .!map(e -> ismissing(e) || isfinite(e), values)) && _stop(
            "Observed multivariate response values must be finite. Use `NA` for ",
            "missing trait records.")
        any(sum(observed; dims = 1) .== 0) && _stop(
            "Each trait in a multivariate `cbind()` response must have at least ",
            "one observed value.")
        names = response.colnames
        if names === nothing || any(isempty, names)
            names = String[string(s) for s in _all_vars(lhs)]
        end
        length(names) != size(values, 2) && (names = String["trait$(j)" for j in 1:size(values, 2)])
        _validate_multivariate_trait_names(names)
        return (name = _deparse(lhs), values = values, trait_names = names, multivariate = true)
    end
    k = _kind(response)
    (k === :numeric || k === :integer) || _stop("The v0.1 parser supports numeric Gaussian responses only.")
    any(e -> ismissing(e) || isnan(e), response) && _stop(
        "Missing values in the response are not implemented for univariate ",
        "models. Use a multivariate `cbind()` response only when missing trait ",
        "records are intended.")
    any(e -> !isfinite(e), response) && _stop("Response values must be finite.")
    return (name = _deparse(lhs), values = Float64[e for e in response], trait_names = nothing, multivariate = false)
end

function _all_vars(x, acc = Symbol[])
    if x isa Symbol
        x in acc || push!(acc, x)
    elseif x isa Expr
        for a in (x.head === :call ? x.args[2:end] : x.args)
            _all_vars(a isa Expr && a.head === :kw ? a.args[2] : a, acc)
        end
    end
    return acc
end

function _build_binomial_counts_response(lhs, response::_NumMat)
    _validate_cbind_bare_columns(_unwrap(lhs))
    values = response.data
    any(e -> ismissing(e) || !isfinite(e), values) && _stop(
        "A `cbind(successes, failures)` binomial response must be finite (no NA).")
    v = Float64.(values)
    (any(<(0), v) || any(e -> e != round(e), v)) && _stop(
        "`cbind(successes, failures)` binomial counts must be non-negative integers.")
    totals = v[:, 1] .+ v[:, 2]
    any(<(1), totals) && _stop("Each `cbind(successes, failures)` record must have at least one trial ",
        "(successes + failures >= 1).")
    vars = _all_vars(_unwrap(lhs))
    return (name = _deparse(lhs), values = v[:, 1], trait_names = isempty(vars) ? nothing : String(vars[1]),
        multivariate = false, binomial_counts = true, n_trials = Int.(totals))
end

function _validate_multivariate_trait_names(names)
    blank = [isempty(strip(n)) for n in names]
    dup = [count(==(n), names) > 1 for n in names]
    (any(blank) || any(dup)) || return
    detail = String[]
    any(blank) && push!(detail, "empty or missing names")
    any(dup) && push!(detail, "duplicate names: " * join(unique(names[dup .& .!blank]), ", "))
    _stop("Multivariate `cbind()` responses require unique, non-empty trait names",
        isempty(detail) ? "" : " (" * join(detail, "; ") * ")", ". Rename or wrap response columns before fitting.")
end

function _validate_cbind_bare_columns(lhs)
    args = lhs.args[2:end]
    bare = [a isa Symbol for a in args]
    all(bare) && return
    bad = String[_deparse(a) for a in args[.!bare]]
    _abort_unsupported(
        "v0.1 multivariate responses require bare trait columns inside ",
        "`cbind()`. Derived or transformed column", length(bad) > 1 ? "s " : " ",
        join(("`$(b)`" for b in bad), ", "), length(bad) > 1 ? " are " : " is ",
        "not supported. Create the columns in `data` first, then list them as ",
        "`cbind(trait1, trait2, ...)`.")
end

# ------------------------------------------------------ term recognition

const _PLANNED_GENOMIC = ("genomic", "single_step", "markers", "marker_scan", "qtl_scan")
const _PLANNED_QG = ("permanent", "common_env", "maternal_genetic", "maternal_env", "paternal_genetic",
    "paternal_env", "cytoplasmic", "imprinting", "dominance", "epistasis", "relmat", "precision",
    "group", "unknown_parent_group", "metafounder", "inbreeding")

_is_planned_marker_call(x) = (u = _unwrap(x); _is_call(u) && _call_name(u) in (_PLANNED_GENOMIC..., _PLANNED_QG...))
_is_second_effect_call(x) = (u = _unwrap(x); _is_call(u, "permanent") || _is_call(u, "common_env") || _is_call(u, "maternal_genetic"))
_is_relinv_primary_call(x) = (u = _unwrap(x); any(n -> _is_call(u, n), ("genomic", "single_step", "relmat", "precision")))

const _NEAREST_PATH = Dict(
    "maternal_env" => "The live maternal sibling is `maternal_genetic(1 | dam)` with `target = \"direct_maternal\"` (covered correlated 2x2 G / Willham triple) or `target = \"two_effect\"` (experimental independent maternal).",
    "paternal_genetic" => "The live genetic effect is `animal(1 | id, pedigree = ped)`.",
    "paternal_env" => "The live genetic effect is `animal(1 | id, pedigree = ped)`.",
    "inbreeding" => "Pedigree inbreeding F is already used internally when building Ainv; `inbreeding()` is a reserved future *effect*, not a missing coefficient.",
    "dominance" => "The live 'bring your own kernel' path is `relmat(1 | id, K = )` (or `precision(1 | id, Q = )`); that does not implement dominance.",
    "epistasis" => "The live 'bring your own kernel' path is `relmat(1 | id, K = )` (or `precision(1 | id, Q = )`); that does not implement epistasis.",
    "group" => "The live grouping path is bare `(1 | group)` with `target = \"multi_effect\"`.",
    "unknown_parent_group" => "The live grouping path is bare `(1 | group)` with `target = \"multi_effect\"`.",
    "cytoplasmic" => "The live maternal genetic sibling is `maternal_genetic(1 | dam)`.",
    "imprinting" => "The live maternal genetic sibling is `maternal_genetic(1 | dam)`.",
    "markers" => "The live marker path is `genomic(1 | id, markers = )` or `gwas(fit, markers)`.",
    "marker_scan" => "The live marker path is `genomic(1 | id, markers = )` or `gwas(fit, markers)`.",
    "qtl_scan" => "The live marker path is `genomic(1 | id, markers = )` or `gwas(fit, markers)`.",
)

function _stop_planned_marker(x)
    marker = _call_name(_unwrap(x))
    nearest = get(_NEAREST_PATH, marker, "")
    _abort_unsupported("`", marker, "()` is planned, not implemented.", isempty(nearest) ? "" : " " * nearest,
        " Run `formula_status()` for the live list of which terms parse and which fit.")
end

function _nested_effect_call_name(x)
    _is_call(x) || return nothing
    h = x.args[1]
    h isa Symbol && String(h) in ("animal", _PLANNED_GENOMIC..., _PLANNED_QG...) && return String(h)
    for a in x.args[2:end]
        hit = _nested_effect_call_name(a isa Expr && a.head === :kw ? a.args[2] : a)
        hit === nothing || return hit
    end
    return nothing
end

function _check_nested_effect(term)
    marker = _nested_effect_call_name(term)
    marker === nothing && return
    _abort_unsupported("`", marker, "()` cannot appear inside an interaction or function call (`", _deparse(term),
        "`). Name it as a top-level random effect, for example `y ~ ... + animal(1 | id, pedigree = ped)`. ",
        "Run `formula_status()` for the live list of which terms parse and which fit.")
end

function _is_bare_iid_intercept(x)
    bar = _unwrap(x)
    return _is_call(bar, "|") && _nargs(bar) == 2 && _is_one(_unwrap(bar.args[2]))
end

function _stop_unsupported_random_effect(term)
    _abort_unsupported("Unsupported random-effect term `", _deparse(term),
        "`. Only a bare random INTERCEPT `(1 | group)` is accepted as an i.i.d. ",
        "random effect; hsquared has no random-slope `(x | group)` or correlated ",
        "`(x || group)` estimator. Use a bare `(1 | group)` intercept, or name the ",
        "effect: `animal(1 | id, pedigree = ped)` for the additive ",
        "genetic effect, or an opt-in second effect such as `permanent(1 | id)`, ",
        "`common_env(1 | group)`, or `maternal_genetic(1 | dam)`.")
end

# Split `name(...)` into (arg names, arg values) with every spelling R's
# `as.list(call)[-1L]` gives.
_named(nms, vals) = Pair{String,Any}[n => v for (n, v) in zip(nms, vals) if n != ""]
_named_get(named, key) = (i = findfirst(p -> p.first == key, named); i === nothing ? nothing : named[i].second)
_named_has(named, key) = any(p -> p.first == key, named)
_named_names(named) = String[p.first for p in named]

# ------------------------------------------------------------- pedigree

_ped_columns(ped) = (cols = _table_columns(ped); cols)

function _pedigree_column_picks(names)
    low = lowercase.(names)
    pick(c) = something(findfirst(in(c), low), 0)
    picks = (id = pick(("id", "animal")), sire = pick(("sire", "father")), dam = pick(("dam", "mother")))
    any(==(0), picks) && (picks = (id = 1, sire = 2, dam = 3))
    return picks
end

function _normalize_parent(col)
    ids = _id_character(col)
    return Union{Missing,String}[(ismissing(v) || v == "" || v == "0") ? missing : v for v in ids]
end

function _validate_pedigree(ped, data_ids, group::AbstractString)
    pc = _ped_columns(ped)
    (pc === nothing || length(pc) < 3) && _stop("`pedigree` must be a table with at least three columns: ",
        "`id`, `sire`, and `dam`.")
    picks = _pedigree_column_picks(first.(pc))
    ids_raw = _id_character(last(pc[picks.id]))
    sire = _normalize_parent(last(pc[picks.sire]))
    dam = _normalize_parent(last(pc[picks.dam]))
    any(v -> ismissing(v) || v == "" || v == "0", ids_raw) && _stop(
        "`pedigree` individual IDs cannot be missing, empty, or `0`.")
    ids = String[v for v in ids_raw]
    length(unique(ids)) == length(ids) || _stop("`pedigree` contains duplicate individual IDs.")

    parent_values = unique(String[v for v in vcat(sire, dam) if !ismissing(v)])
    idset = Set(ids)
    missing_parents = [p for p in parent_values if !(p in idset)]
    isempty(missing_parents) || _stop("`pedigree` contains known parent ID", _plural(length(missing_parents), "", "s"),
        " not present as individual IDs: ", join(missing_parents, ", "),
        ". Add those IDs as founder rows (sire = NA, dam = NA), or recode ",
        "unknown parents as NA, 0, \"0\", or \"\".")
    any(i -> (!ismissing(sire[i]) && sire[i] == ids[i]) || (!ismissing(dam[i]) && dam[i] == ids[i]), eachindex(ids)) &&
        _stop("`pedigree` cannot list an individual as its own parent.")
    any(i -> !ismissing(sire[i]) && !ismissing(dam[i]) && sire[i] == dam[i], eachindex(ids)) && _stop(
        "`pedigree` rows with the same known sire and dam are not supported ",
        "in v0.1. Selfing and non-standard inheritance are planned later.")

    observed = _id_character(data_ids)
    any(v -> ismissing(v) || v == "" || v == "0", observed) && _stop(
        "`data` column `", group, "` cannot contain missing, empty, or `0` IDs.")
    observed_missing = [o for o in unique(String[v for v in observed]) if !(o in idset)]
    isempty(observed_missing) || _stop("`data` column `", group, "` contains ID",
        _plural(length(observed_missing), "", "s"), " not present in `pedigree`: ", join(observed_missing, ", "), ".")

    normalized = _topological_pedigree(ids, sire, dam)
    return HSPedigreeSpec(normalized.data, picks, normalized.data.id, unique(String[v for v in observed]),
        normalized.parent_index, normalized.original_order)
end

# R's hs_topological_pedigree: iterative DFS post-order (sire subtree, dam subtree, node).
function _topological_pedigree(ids::Vector{String}, sire, dam)
    n = length(ids)
    pos = Dict(id => i for (i, id) in enumerate(ids))
    sire_index = Int[ismissing(s) ? 0 : get(pos, s, 0) for s in sire]
    dam_index = Int[ismissing(s) ? 0 : get(pos, s, 0) for s in dam]
    state = zeros(Int, n)
    order = Int[]
    stack = Tuple{Int,Int}[]
    for start in 1:n
        state[start] == 0 || continue
        push!(stack, (start, 0))
        while !isempty(stack)
            index, phase = stack[end]
            if phase == 0
                if state[index] == 2
                    pop!(stack)
                    continue
                end
                state[index] == 1 && _stop("`pedigree` contains a parent-offspring cycle involving ID `", ids[index], "`.")
                state[index] = 1
                stack[end] = (index, 1)
                sire_index[index] != 0 && push!(stack, (sire_index[index], 0))
            elseif phase == 1
                stack[end] = (index, 2)
                dam_index[index] != 0 && push!(stack, (dam_index[index], 0))
            else
                state[index] = 2
                push!(order, index)
                pop!(stack)
            end
        end
    end
    position = zeros(Int, n)
    position[order] = 1:n
    remap(v) = Int[x == 0 ? 0 : position[x] for x in v[order]]
    data = (id = ids[order], sire = Union{Missing,String}[sire[i] for i in order], dam = Union{Missing,String}[dam[i] for i in order])
    return (data = data, parent_index = (sire = remap(sire_index), dam = remap(dam_index)), original_order = order)
end

function _eval_pedigree(expr, md)
    try
        return _eval_expr(expr, md)
    catch
        _stop("Could not evaluate `pedigree = ", _deparse(expr), "`. Provide a pedigree table in the formula environment.")
    end
end

function _resolve_animal_pedigree(named, md)
    if _named_has(named, "pedigree")
        return (data = _eval_pedigree(_named_get(named, "pedigree"), md), source = "formula")
    end
    comp = _component(md, "pedigree")
    comp === nothing || return (data = comp, source = "hs_data")
    _stop("`animal()` requires `pedigree = ped` in the v0.1 parser, unless ",
        "`data` is an `hs_data()` object with a pedigree component.")
end

# ----------------------------------------------------------- animal term

# Shared front of every `term(1 | group, ...)` parser: the bar expression.
function _bar_parts(call, term, example; formula_ok = true, positional_only = false)
    nms, vals = _call_args(call)
    cands = positional_only ? findall(==(""), nms) : findall(n -> n == "" || (formula_ok && n == "formula"), nms)
    length(cands) == 1 || _stop("`", term, "()` must have one random-effect expression, for example ", example, ".")
    bar = _unwrap(vals[cands[1]])
    return nms, vals, bar
end

function _parse_animal_call(call, md)
    call = _unwrap(call)
    nms, vals = _call_args(call)
    "formula" in nms && _stop("`animal()` does not accept `formula =`. Write the random-effect ",
        "expression as the first argument, for example `animal(1 | id, pedigree = ped)`.")
    repeated = unique([n for (i, n) in enumerate(nms) if n != "" && n in nms[1:(i - 1)]])
    isempty(repeated) || _stop("`animal()` argument ", join(("`$(r)`" for r in repeated), ", "),
        " was supplied more than once. The extra value would be ignored.")
    cands = findall(==(""), nms)
    length(cands) == 1 || _stop("`animal()` must have one random-effect expression, for example ",
        "`animal(1 | id, pedigree = ped)`.")
    bar = _unwrap(vals[cands[1]])
    (_is_call(bar, "|") && _nargs(bar) == 2) || _stop("The first `animal()` argument must be a random-effect expression ",
        "such as `1 | id`.")
    lhs = _unwrap(bar.args[2])
    group_expr = _unwrap(bar.args[3])
    rr = nothing
    if !_is_one(lhs)
        _is_call(lhs, "rr") ? (rr = _parse_rr_lhs(lhs, md)) : _stop_animal_non_intercept()
    end
    group_expr isa Symbol || _stop("The grouping variable in `animal()` must be a bare column name.")
    group = String(group_expr)
    haskey(md.cols, group) || _stop("`animal()` grouping variable `", group, "` was not found in `data`.")
    named = _named(nms, vals)
    unsupported = [n for n in unique(_named_names(named)) if n != "pedigree"]
    if !isempty(unsupported)
        "cov" in unsupported && _stop_animal_covariance_arg()
        _stop("`animal()` argument", _plural(length(unsupported), " ", "s "), join(("`$(u)`" for u in unsupported), ", "),
            length(unsupported) > 1 ? " are planned, not implemented in v0.1." : " is planned, not implemented in v0.1.")
    end
    ped_in = _resolve_animal_pedigree(named, md)
    ped = _validate_pedigree(ped_in.data, md.cols[group], group)
    spec = (type = "animal", term = _deparse(call), design = rr === nothing ? "intercept" : "random_regression", group = group,
        values = _id_character(md.cols[group]), relationship = "pedigree",
        covariance = rr === nothing ? "scalar" : "random_regression", pedigree_source = ped_in.source, pedigree = ped)
    return rr === nothing ? spec : merge(spec, (random_regression = rr,))
end

function _stop_animal_non_intercept()
    _abort_unsupported(
        "Only random-intercept syntax `animal(1 | id, pedigree = ped)` and the ",
        "opt-in random-regression syntax `animal(rr(covariate, order = k) | id, ",
        "pedigree = ped)` are implemented inside `animal()`. For the current opt-in ",
        "multivariate animal model, put traits on the left-hand side as ",
        "`cbind(trait1, trait2) ~ ... + animal(1 | id, pedigree = ped)` and use ",
        "`engine_control = list(target = \"multivariate\")`. Random regression uses ",
        "`engine_control = list(target = \"random_regression\")`. Long-format ",
        "`animal(trait | id, cov = ...)` and random-slope syntax are planned, not ",
        "implemented.")
end

function _stop_animal_covariance_arg()
    _abort_unsupported(
        "`animal()` argument `cov` is reserved, not parsed. For the current ",
        "multivariate animal model, put traits on the left-hand side as ",
        "`cbind(trait1, trait2) ~ ... + animal(1 | id, pedigree = ped)`; that ",
        "routes to the multivariate fitter on the default path, with no ",
        "`engine`/`target` argument. Long-format `cov = us()`, `cov = diag()`, ",
        "and `cov = lowrank(K = 2)` remain planned grammar. `cov = fa(K = 1)` ",
        "is also reserved and does not parse. A separate experimental FA opt-in ",
        "accepts exactly four complete Gaussian traits, pedigree `animal()` and ",
        "trait intercepts only: use `cbind(t1, t2, t3, t4) ~ ",
        "animal(1 | id, pedigree = ped)` with `hs_control(engine = \"julia\", ",
        "engine_control = list(target = \"multivariate\", genetic_structure = ",
        "\"factor_analytic\", rank = 1L, julia_project = ",
        "\"/path/to/HSquared.jl\"))`.")
end

# -------------------------------------------------- second random effects

function _parse_second_effect_call(call, md, primary)
    c = _unwrap(call)
    _is_call(c, "permanent") && return _parse_permanent_call(c, md, primary)
    _is_call(c, "common_env") && return _parse_common_env_call(c, md)
    return _parse_maternal_genetic_call(c, md, primary)
end

function _iid_group_values(md, group, term_label)
    raw = md.cols[group]
    _has_na(raw) && _stop(term_label, " grouping variable `", group, "` cannot contain missing values.")
    values = String[v for v in _as_character(raw)]
    return (values = values, levels = unique(values))
end

function _parse_common_env_call(call, md)
    nms, vals, bar = _bar_parts(call, "common_env", "`common_env(1 | litter)`")
    (_is_call(bar, "|") && _nargs(bar) == 2) || _stop("The `common_env()` argument must be a random-effect expression such as ",
        "`1 | litter`.")
    lhs = _unwrap(bar.args[2])
    group_expr = _unwrap(bar.args[3])
    _is_one(lhs) || _abort_unsupported("Only random-intercept syntax `common_env(1 | group)` is implemented. ",
        "Common-environment slopes are planned, not implemented.")
    group_expr isa Symbol || _stop("The grouping variable in `common_env()` must be a bare column name.")
    isempty(_named(nms, vals)) || _stop("`common_env()` takes no extra arguments in the v0.1 two-effect model.")
    group = String(group_expr)
    haskey(md.cols, group) || _stop("`common_env()` grouping variable `", group, "` was not found in `data`.")
    g = _iid_group_values(md, group, "`common_env()`")
    return (type = "common_env", term = _deparse(call), design = "intercept", group = group, values = g.values,
        levels = g.levels, relationship = "identity", covariance = "scalar")
end

_maternal_genetic_default_path_message() = string(
    "`maternal_genetic()` is not on the default path. ",
    "Two opt-in targets fit this formula; neither is auto-routed.\n\n",
    "Closest working call (covered correlated 2x2 G / Willham triple, ",
    "not a scalar h2): `target = \"direct_maternal\"`\n\n",
    "Experimental alternative (independent maternal): `target = \"two_effect\"`\n\n",
    "See formula_status() and the current-limits article.")

_maternal_genetic_parser_guidance() = string(
    "The grouping column (usually `dam`) must be a column of `data`: ",
    "mothers of the records, with IDs already in the animal pedigree. ",
    "The parser does not take dams from the pedigree table and does not ",
    "accept `pedigree=` on `maternal_genetic()`.\n\n", _maternal_genetic_default_path_message())

function _parse_maternal_genetic_call(call, md, primary)
    nms, vals, bar = _bar_parts(call, "maternal_genetic", "`maternal_genetic(1 | dam)`")
    (_is_call(bar, "|") && _nargs(bar) == 2) || _stop("The `maternal_genetic()` argument must be a random-effect expression ",
        "such as `1 | dam`.")
    lhs = _unwrap(bar.args[2])
    group_expr = _unwrap(bar.args[3])
    _is_one(lhs) || _abort_unsupported("Only random-intercept syntax `maternal_genetic(1 | dam)` is implemented. ",
        "Maternal slopes are planned, not implemented.")
    group_expr isa Symbol || _stop("The grouping variable in `maternal_genetic()` must be a bare column name.")
    isempty(_named(nms, vals)) || _abort_unsupported("`maternal_genetic()` takes no extra arguments. ",
        "Dam relationships come from the `animal()` pedigree, not a second ",
        "`pedigree=` argument.\n\n", _maternal_genetic_parser_guidance())
    group = String(group_expr)
    haskey(md.cols, group) || _stop("`maternal_genetic()` grouping variable `", group, "` was not found in `data`.\n\n",
        _maternal_genetic_parser_guidance())
    dam_values = _as_character(md.cols[group])
    ped_ids = primary.pedigree.ids
    idset = Set(ped_ids)
    unknown = [d for d in unique(dam_values) if ismissing(d) || !(d in idset)]
    isempty(unknown) || _stop("`maternal_genetic()` dams must be animals in the `animal()` pedigree. ",
        "Dam(s) not in the pedigree: ", join(("`$(ismissing(u) ? "NA" : u)`" for u in unknown[1:min(5, end)]), ", "), ".")
    return (type = "maternal_genetic", term = _deparse(call), design = "intercept", group = group,
        values = dam_values, levels = ped_ids, relationship = "pedigree", covariance = "scalar")
end

function _parse_permanent_call(call, md, primary)
    nms, vals, bar = _bar_parts(call, "permanent", "`permanent(1 | id)`")
    (_is_call(bar, "|") && _nargs(bar) == 2) || _stop("The `permanent()` argument must be a random-effect expression such as ",
        "`1 | id`.")
    lhs = _unwrap(bar.args[2])
    group_expr = _unwrap(bar.args[3])
    _is_one(lhs) || _abort_unsupported("Only random-intercept syntax `permanent(1 | id)` is implemented. ",
        "Permanent-environment slopes are planned, not implemented.")
    group_expr isa Symbol || _stop("The grouping variable in `permanent()` must be a bare column name.")
    isempty(_named(nms, vals)) || _stop("`permanent()` takes no extra arguments in the v0.1 repeatability model.")
    group = String(group_expr)
    group == primary.group || _stop("`permanent()` must use the same grouping variable as `animal()` ",
        "(the permanent-environment effect shares the animal incidence). Got ",
        "`permanent(1 | ", group, ")` with `animal(1 | ", primary.group, ")`.")
    return (type = "permanent", term = _deparse(call), design = "intercept", group = group,
        values = _as_character(md.cols[group]), relationship = "identity", covariance = "scalar")
end

function _parse_bare_iid_call(term, md)
    bar = _unwrap(term)
    group_expr = _unwrap(bar.args[3])
    group_expr isa Symbol || _stop("The grouping variable in a bare `(1 | group)` random effect must be a ",
        "bare column name.")
    group = String(group_expr)
    haskey(md.cols, group) || _stop("The `(1 | ", group, ")` grouping variable `", group, "` was not found in `data`.")
    g = _iid_group_values(md, group, string("The `(1 | ", group, ")`"))
    return (type = "iid", term = _deparse(term), design = "intercept", group = group, values = g.values,
        levels = g.levels, relationship = "identity", covariance = "scalar")
end

# ---------------------------------------------- engine target text (R's)

function _primary_target(type, primary)
    if type in ("relmat", "precision")
        return "fit_ai_reml(y, X, Z, Kinv; method = :REML)"
    elseif type in ("genomic", "single_step")
        src = primary.source
        src == "metafounder_construct" && return "fit_metafounder_single_step_reml(y, X, Z, pedigree, group_of, Gamma, G, genotyped_rows; method = :REML)"
        src == "construct" && return "fit_single_step_reml(y, X, Z, Ainv, A, G, genotyped_rows; method = :REML)"
        src == "markers" && return "fit_ai_reml(y, X, Z, genomic_relationship_inverse(genomic_relationship_matrix(markers)); method = :REML)"
        return string("fit_ai_reml(y, X, Z, ", type == "genomic" ? "Ginv" : "Hinv", "; method = :REML)")
    elseif type == "metafounder"
        return "metafounder_animal_model(y, X, Z, pedigree, group_of, Gamma, sigma_a2, sigma_e2)"
    elseif primary.design == "random_regression"
        return "fit_random_regression_reml(y, X, Phi, Z, Ainv; ids = ped.ids)"
    end
    return "fit_animal_model(y, X, Z, Ainv; method = :REML)"
end

# Stage 2 (relationship-matrix terms, metafounder, random regression) follows.
_parse_relinv_primary_call(call, md) = _stop("relationship-matrix primary terms are not implemented yet")
_parse_metafounder_call(call, md) = _stop("metafounder() is not implemented yet")
_parse_rr_lhs(lhs, md) = _stop("rr() is not implemented yet")

# ------------------------------------------------------------- the payload

function _incidence(index::Vector{Int}, q::Int)
    return sparse(collect(1:length(index)), index, ones(length(index)), length(index), q)
end

function _match_index(observed, ids, what)
    pos = Dict(id => i for (i, id) in enumerate(ids))
    idx = Int[ismissing(o) ? 0 : get(pos, o, 0) for o in observed]
    any(==(0), idx) && _stop("Internal bridge error: ", what)
    return idx
end

_pedigree_rows(ped::HSPedigreeSpec) = (id = ped.data.id, sire = ped.data.sire, dam = ped.data.dam,
    sire_index = ped.parent_index.sire, dam_index = ped.parent_index.dam, original_order = ped.original_order)

"""
    build_payload(spec::HSModelSpec) -> HSPayload

The bridge payload R's `hs_build_bridge_payload()` makes from a model
specification: `y`/`Y`, `X`, the sparse incidence `Z` (and `Z2`), the ordered
random-effect blocks, the pedigree rows and the metadata. Fields keep R's names.

```julia
payload = build_payload(spec)
size(payload.X), payload.metadata.fixed_colnames
```
"""
function build_payload(spec::HSModelSpec)
    rnd = spec.random
    for k in (:genomic, :single_step, :relmat, :precision)
        haskey(rnd, k) && return _build_relinv_payload(spec, rnd[k])
    end
    is_mf = !haskey(rnd, :animal)
    animal = is_mf ? rnd.metafounder : rnd.animal
    ped = animal.pedigree
    observed = animal.values
    ids = ped.ids
    id_index = _match_index(observed, ids, "observed animal IDs are not aligned with the validated pedigree.")
    Z = _incidence(id_index, length(ids))

    second = haskey(rnd, :common_env) ? rnd.common_env : get(rnd, :maternal_genetic, nothing)
    Z2 = nothing
    effect2 = nothing
    if second !== nothing
        idx2 = _match_index(second.values, second.levels, "second-effect values are not aligned with its levels.")
        Z2 = _incidence(idx2, length(second.levels))
        effect2 = (type = second.type, group = second.group, levels = second.levels, relationship = second.relationship)
    end
    rr = get(animal, :random_regression, nothing)

    prow = _pedigree_rows(ped)
    blocks = Any[(name = "animal", type = "pedigree", Z = Z, relmat_inverse = nothing, relmat_status = "build_in_julia",
        pedigree = prow, ids = ids)]
    if effect2 !== nothing
        iid2 = effect2.relationship == "identity"
        push!(blocks, (name = effect2.type == "maternal_genetic" ? "maternal" : effect2.type, type = iid2 ? "iid" : "pedigree",
            Z = Z2, relmat_inverse = nothing, relmat_status = iid2 ? "identity" : "build_in_julia",
            pedigree = iid2 ? nothing : prow, ids = effect2.levels))
    end
    if haskey(rnd, :permanent)
        push!(blocks, (name = "permanent", type = "iid", Z = Z, relmat_inverse = nothing, relmat_status = "identity",
            pedigree = nothing, ids = unique(String[v for v in rnd.permanent.values])))
    end
    for eff in get(rnd, :iid_effects, NamedTuple[])
        Zi = _incidence(_match_index(eff.values, eff.levels, "i.i.d. effect values are not aligned with its levels."), length(eff.levels))
        push!(blocks, (name = eff.group, type = "iid", Z = Zi, relmat_inverse = nothing, relmat_status = "identity",
            pedigree = nothing, ids = eff.levels))
    end

    mv = spec.response.multivariate
    rtype = mv ? "multivariate" : rr !== nothing ? "random_regression" : "univariate"
    meta = (
        response = spec.response.name, response_type = rtype, trait_names = spec.response.trait_names,
        random_regression = rr === nothing ? nothing : (covariate = rr.covariate, order = rr.order, lower = rr.lower, upper = rr.upper),
        fixed_colnames = spec.fixed.colnames, animal_id_column = animal.group, observed_ids = observed,
        observed_id_index = id_index, relationship = animal.relationship,
        gamma_source = is_mf ? "supplied" : nothing, fixed_terms = spec.fixed.terms, contrasts = spec.fixed.contrasts,
        ainv_status = "build_in_julia",
        ainv_target = "HSquared.pedigree_inverse(HSquared.normalize_pedigree(id, sire, dam))",
        julia_spec_target = is_mf ? "HSquared.metafounder_animal_model" :
            string("HSquared.animal_model_spec(y, X, Z, Ainv; ids = ids, method = :", spec.method, ")"),
        julia_fit_target = string("HSquared.", spec.target_text),
    )
    return HSPayload(HSSpecList(
        :payload_version => 2,
        :y => mv ? nothing : spec.response.values,
        :Y => mv ? spec.response.values : nothing,
        :X => spec.fixed.design, :Z => Z, :Z2 => Z2, :effect2 => effect2,
        :random_effects => blocks, :random_regression => rr, :Ainv => nothing,
        :group_of => is_mf ? animal.group_of : nothing, :Gamma => is_mf ? animal.Gamma : nothing,
        :gamma_labels => is_mf ? animal.gamma_labels : nothing,
        :relationship_source => is_mf ? "metafounder" : "pedigree",
        :method => spec.method, :family => spec.family.family, :n_trials => get(spec.response, :n_trials, nothing),
        :ids => ids, :pedigree => prow, :metadata => meta))
end

_build_relinv_payload(spec, primary) = _stop("relationship-matrix payloads are not implemented yet")

# --------------------------------------------------------------- hs_data()

"""
    hs_data(phenotypes; pedigree = nothing, genotypes = nothing, markers = nothing,
            expression = nothing, annotation = nothing, annotation_id = nothing,
            environment = nothing, environment_id = nothing, id = "id") -> HSData

The R spelling of [`HSData`](@ref): bundle the phenotype table with its
pedigree, genotypes and other tables. `genotypes` is a table with an `id`
column or an [`HSMatrix`](@ref) whose row names are the ids. Pass the result as
`data` to [`build_model_spec`](@ref): terms such as `animal(1 | id)` then find
the bundled pedigree, and names are looked up in the data, then the bundle,
then the caller.

```julia
bundle = hs_data((y = [1.0, 2.0], id = ["a", "b"]); pedigree = (id = ["a", "b"], sire = [missing, missing], dam = [missing, missing]))
```
"""
function hs_data(phenotypes; pedigree = nothing, genotypes = nothing, markers = nothing, expression = nothing,
                 annotation = nothing, annotation_id = nothing, environment = nothing, environment_id = nothing, id = "id")
    idsym = Symbol(id)
    ped_id = :id
    if pedigree !== nothing
        pc = _table_columns(pedigree)
        pc === nothing && _stop("`pedigree` must be a table when supplied.")
        length(pc) < 3 && _stop("`pedigree` must have at least three columns: `id`, `sire`, and `dam`.")
        ped_id = Symbol(first(pc[_pedigree_column_picks(first.(pc)).id]))
    end
    gids = nothing
    gmarkers = nothing
    if genotypes isa HSMatrix
        genotypes.rownames === nothing && _stop("`genotypes` matrix must have individual IDs as row names.")
        gids = genotypes.rownames
        gmarkers = genotypes.colnames
    end
    return HSData(phenotypes; id = idsym, pedigree = pedigree, pedigree_id = ped_id, genotypes = genotypes,
        genotype_id = idsym, genotype_ids = gids, genotype_marker_ids = gmarkers, markers = markers,
        expression = expression, expression_id = idsym, annotation = annotation,
        annotation_id = annotation_id === nothing ? nothing : Symbol(annotation_id), environment = environment,
        environment_id = environment_id === nothing ? nothing : Symbol(environment_id))
end
