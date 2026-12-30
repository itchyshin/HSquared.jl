# R-facing marker scan (GWAS) surface: what R's `gwas()`, `gwas_table()`, `lod_scores()` and the
# marker plot data compute themselves, around the engine scans that already exist in genomic.jl.
# R's code (R/gwas.R, R/extractors.R, R/autoplot.R) is the authority for every default, order,
# check and message here; the engine functions are called with the arguments R passes.

_gwas_stop(msg::AbstractString) = throw(HSquaredError(:error, String(msg)))

"""
    HSGwas

A marker scan result, the Julia counterpart of R's `hs_gwas` data frame: `columns` holds
`marker, effect, se, z, chisq, p_value, bonferroni_p, bh_qvalue, lod` (plus `genome_wide_p`
when the genome-wide permutation was run), `scan_method` is `"mixed"`, `"single"` or `"loco"`,
and `calibration` is `nothing` or the calibration metadata of the genome-wide scan.

Built by [`gwas`](@ref). The nominal p-value columns are not genome-wide calibrated; printing
the object says so, exactly as R does.
"""
struct HSGwas
    columns::NamedTuple
    scan_method::String
    calibration::Union{Nothing,NamedTuple}
end

# ---- reading the fit -----------------------------------------------------------------------------

"""
    gwas_inputs(fit)

The pieces of a fitted animal model that R's `gwas()` reads, as a plain NamedTuple:
`family`, `converged`, `optimizer_status`, `y`, `X`, `Z` (records by animals), `ids`, `sire`,
`dam` (the normalized pedigree), and `components`, `estimates` (the variance-component table).
A piece that is absent is `nothing`. A NamedTuple is returned with the missing keys filled in.
"""
function gwas_inputs(x::NamedTuple)
    defaults = (family = "gaussian", converged = nothing, optimizer_status = nothing, y = nothing,
                X = nothing, Z = nothing, ids = nothing, sire = nothing, dam = nothing,
                components = nothing, estimates = nothing)
    return merge(defaults, x)
end

const _GWAS_NEEDS_PEDIGREE =
    "`gwas()` requires a fitted pedigree animal model (the default " *
    "`hsquared(y ~ ... + animal(1 | id, pedigree = ped))` path)."

# R: hs_validate_gwas_fit
function _validate_gwas_fit(f; uses_variances = true)
    family = f.family === nothing ? "gaussian" : String(f.family)
    family == "gaussian" || _gwas_stop(
        "`gwas()` reuses an additive/residual variance decomposition, so it needs a Gaussian " *
        "animal-model fit; `" * family * "` fits are not supported.")
    if f.converged === false || f.optimizer_status == "not_converged"
        _gwas_stop(
            "`gwas()` cannot use this fit because it did not converge; its variance components " *
            "are not valid inputs for a marker scan. Inspect `fit_diagnostics(fit)` before running `gwas()`.")
    end
    if f.ids === nothing || f.Z === nothing || f.y === nothing || f.X === nothing
        _gwas_stop(_GWAS_NEEDS_PEDIGREE)
    end
    if f.components === nothing || !("animal" in f.components && "residual" in f.components)
        _gwas_stop(
            "`gwas()` needs a fit reporting `animal` and `residual` variance components; " *
            "multivariate, genomic, single-step, SNP-BLUP, and second-effect fits are not supported.")
    end
    ignored = [c for c in f.components if !(c in ("animal", "residual"))]
    (!uses_variances || isempty(ignored)) || _gwas_stop(
        "`gwas()` uses only the `animal` and `residual` variances. This fit also has " *
        join(("`" * c * "`" for c in ignored), ", ") *
        ", which the scan would ignore, so its standard errors and p-values could be too small. " *
        "Use a fit with only the animal effect instead, for example `y ~ animal(1 | id, pedigree = ped)`; " *
        "the variance you left out then goes into the animal variance, the residual, or both, so do not read heritability from the animal-only fit.")
    return nothing
end

# R: hs_validate_gwas_genome_wide_design
function _validate_gwas_genome_wide_design(X)
    intercept_only = size(X, 2) == 1 && length(X) > 0 && all(isfinite, X) &&
                     maximum(abs.(X .- 1)) <= 1e-12
    intercept_only && return nothing
    _gwas_stop(
        "`genome_wide = TRUE` is validated for an intercept-only design (`y ~ animal(...)`). " *
        "This fit has covariates; supplied-covariate X is an experimental residual-permutation " *
        "utility and is not type-I-control validated. Refit without covariates or run `genome_wide = FALSE`.")
end

# R: hs_validate_gwas_genome_wide_records
# The permutation test treats records as interchangeable, so refuse two records of one animal, or two
# recorded animals that share an ancestor or where one is an ancestor of the other (additive
# relationship above 0). Repeated records are checked first. The pair named is the first record that
# has an earlier relative, with the earliest record it is related to.
function _validate_gwas_genome_wide_records(f)
    (f.sire === nothing || f.dam === nothing) && _gwas_stop(_GWAS_NEEDS_PEDIGREE)
    ids = _r_character.(f.ids)
    rows, cols, vals = findnz(sparse(f.Z))
    column = zeros(Int, size(f.Z, 1))
    for (r, c, v) in zip(rows, cols, vals)
        iszero(v) || (column[r] = c)
    end
    records = String[ids[c] for c in column if c > 0]
    head = "`genome_wide = TRUE` needs one record per animal and unrelated animals. "
    tail = "Use `method = \"mixed\"` and read its `bonferroni_p` column instead."

    seen = Set{String}()
    for animal in records
        animal in seen && _gwas_stop(head * "Animal `" * animal * "` has more than one record. " *
            "The permutation test treats records as interchangeable, so with repeated records it " *
            "reports too many false positives. " * tail)
        push!(seen, animal)
    end

    parents = Dict(zip(ids, zip(_parents_for_engine(f.sire), _parents_for_engine(f.dam))))
    # animal or ancestor => the record that reached it first. Until a pair is found the records'
    # ancestor sets do not overlap, so the walk stops at a reached animal and visits each one once.
    reached = Dict{String,Int}()
    stack = String[]
    for (k, animal) in pairs(records)
        earliest = k
        push!(stack, animal)
        while !isempty(stack)
            a = pop!(stack)
            owner = get(reached, a, 0)
            if owner == 0
                reached[a] = k
                for p in get(parents, a, ())
                    (p == "0" || p == "") || push!(stack, p)
                end
            else
                earliest = min(earliest, owner)
            end
        end
        earliest < k && _gwas_stop(head * "Animals `" * records[earliest] * "` and `" * animal *
            "` are related in the pedigree. The permutation test treats records as " *
            "interchangeable, so with related animals it reports too many false positives. " * tail)
    end
    return nothing
end

# ---- argument checks (R: hs_validate_gwas_markers, hs_gwas_marker_ids, hs_gwas_marker_groups) -----

_isna(x) = x === nothing || ismissing(x) || (x isa AbstractFloat && isnan(x))

# R's as.character() for the values that arrive here
_r_character(x::AbstractString) = String(x)
_r_character(x::Symbol) = String(x)
_r_character(x::Bool) = x ? "TRUE" : "FALSE"
_r_character(x::Integer) = string(x)
_r_character(x::AbstractFloat) = _fmt_double(Float64(x))      # 100000.0 is "1e+05", as in R

# R: match.arg(method) with partial matching, error text as R 4.x prints it
function _match_method(method)
    choices = ("mixed", "single", "loco")
    method === nothing && return "mixed"                     # R: match.arg(NULL) is the first choice
    given = method isa Symbol ? String(method) : method
    err = "'arg' should be one of " * join(("\u201c" * c * "\u201d" for c in choices), ", ")
    given isa AbstractString || _gwas_stop(err)
    exact = findfirst(==(given), choices)
    exact === nothing || return choices[exact]
    hits = [c for c in choices if !isempty(given) && startswith(c, given)]
    length(hits) == 1 || _gwas_stop(err)
    return only(hits)
end

# R: as.integer(x) for a length-one-or-more argument; NA when it does not coerce
function _as_integer_vector(x)
    vals = x isa AbstractVector ? collect(x) : [x]
    return map(vals) do v
        if v isa AbstractString
            n = tryparse(Float64, strip(v))
            if n === nothing
                @warn "NAs introduced by coercion"
                return missing
            end
            v = n
        end
        v === nothing && return missing
        v isa Bool && return Int(v)
        v isa Real || return missing
        isnan(v) && return missing
        if abs(v) >= 2.0^31
            @warn "NAs introduced by coercion to integer range"
            return missing
        end
        Int(trunc(v))
    end
end

function _validate_gwas_markers(markers, rownames, n_animals::Int, ids::AbstractVector)
    markers === nothing && _gwas_stop("`markers` is required.")
    markers isa AbstractMatrix || _gwas_stop("`markers` must be a numeric matrix.")
    et = nonmissingtype(eltype(markers))
    (et <: Real && !(et <: Bool)) || _gwas_stop("`markers` must be a numeric matrix.")
    size(markers, 1) == n_animals || _gwas_stop(
        "`markers` must have one row per animal in the fit's pedigree (" * string(n_animals) *
        " rows, in pedigree order); got " * string(size(markers, 1)) * ".")
    rownames === nothing && _gwas_stop(
        "`markers` must have row names matching the fit's pedigree IDs so they can be reordered " *
        "to normalized pedigree order.")
    rn = [_isna(r) ? missing : _r_character(r) for r in rownames]
    (any(ismissing, rn) || any(isempty, skipmissing(rn)) || length(unique(rn)) != length(rn)) &&
        _gwas_stop("`markers` row names must be unique, non-missing, and nonempty.")
    pedigree_ids = _r_character.(ids)
    Set(rn) == Set(pedigree_ids) ||
        _gwas_stop("`markers` row names must match the fit's pedigree IDs exactly.")
    ordered = markers[[findfirst(==(id), rn) for id in pedigree_ids], :]
    size(ordered, 2) >= 1 || _gwas_stop("`markers` must have at least one marker column.")
    all(v -> !ismissing(v) && isfinite(v), ordered) ||
        _gwas_stop("`markers` must contain only finite dosages.")
    return Matrix{Float64}(ordered)
end

# R labels a missing name with the text "missing", a side effect of its bridge to Julia. A marker
# without a name is refused here instead.
function _marker_labels(v, what)
    any(_isna, v) && _gwas_stop("`" * what * "` must not contain missing values.")
    return String[_r_character(x) for x in v]
end

function _gwas_marker_ids(marker_ids, colnames, m::Int)
    if marker_ids !== nothing
        length(marker_ids) == m || _gwas_stop(
            "`marker_ids` must have one entry per marker column (" * string(m) * ").")
        return _marker_labels(marker_ids, "marker_ids")
    end
    if colnames === nothing || length(colnames) != m
        return string.(1:m)
    end
    return _marker_labels(colnames, "colnames")
end

function _gwas_marker_groups(marker_groups, m::Int, method::String)
    if method != "loco"
        marker_groups === nothing ||
            _gwas_stop("`marker_groups` is only used when `method = \"loco\"`.")
        return nothing
    end
    marker_groups === nothing && _gwas_stop(
        "`method = \"loco\"` requires `marker_groups` (one group label per marker column, e.g. a chromosome).")
    length(marker_groups) == m || _gwas_stop(
        "`marker_groups` must have one entry per marker column (" * string(m) * "); got " *
        string(length(marker_groups)) * ".")
    any(_isna, marker_groups) && _gwas_stop("`marker_groups` must not contain missing labels.")
    groups = String[_r_character(g) for g in marker_groups]
    any(isempty, groups) && _gwas_stop("`marker_groups` must not contain empty labels.")
    length(unique(groups)) < 2 && _gwas_stop(
        "LOCO needs at least two distinct marker groups (a marker's relationship correction is " *
        "built from the other groups).")
    return groups
end

# ---- stats::p.adjust (the two methods R's gwas() uses) -------------------------------------------

"""
    p_adjust(p, method)

`stats::p.adjust` for `method = "bonferroni"` or `"BH"`: NA (`missing`) and NaN entries stay as
they are and are not counted in `n`, as in R. Returns a `Vector{Union{Missing,Float64}}`.
"""
function p_adjust(p::AbstractVector, method::AbstractString)
    method in ("bonferroni", "BH") || _gwas_stop("p_adjust supports \"bonferroni\" and \"BH\" only.")
    vals = Union{Missing,Float64}[ismissing(v) ? missing : Float64(v) for v in p]
    keep = findall(v -> !ismissing(v) && !isnan(v), vals)
    out = copy(vals)
    n = length(keep)
    n == 0 && return out
    pv = Float64[vals[i] for i in keep]
    adj = if method == "bonferroni"
        min.(1.0, n .* pv)
    else
        o = sortperm(pv; rev = true)               # R: order(p, decreasing = TRUE)
        i = collect(n:-1:1)
        c = accumulate(min, (n ./ i) .* pv[o])
        res = similar(pv)
        res[o] = min.(1.0, c)
        res
    end
    out[keep] = adj
    return out
end

# ---- single-marker OLS residual mean square (R: hs_gwas_single_ols_residual_mse) -----------------

# R's lm.fit residuals and rank: columns are taken in order and dropped when what is left after
# removing the earlier columns is below 1e-7 of their own length (the rule of LINPACK dqrdc2).
function _lm_fit_residuals(design::AbstractMatrix, y::AbstractVector)
    Q = Vector{Vector{Float64}}()
    for j in axes(design, 2)
        v = Float64.(design[:, j])
        norm0 = sqrt(sum(abs2, v))
        for _ in 1:2, q in Q
            v .-= dot(q, v) .* q
        end
        nv = sqrt(sum(abs2, v))
        (norm0 > 0 && nv > 1e-7 * norm0) && push!(Q, v ./ nv)
    end
    r = Float64.(y)
    for _ in 1:2, q in Q
        r .-= dot(q, r) .* q
    end
    return r, length(Q)
end

function _single_ols_residual_mse(y, X, markers)
    centered = markers .- sum(markers; dims = 1) ./ size(markers, 1)
    return map(axes(centered, 2)) do j
        resid, rank = _lm_fit_residuals(hcat(X, centered[:, j]), y)
        df = length(y) - rank
        df < 1 && _gwas_stop("The single-marker OLS regression has no residual degrees of freedom.")
        mse = sum(abs2, resid) / df
        (isfinite(mse) && mse > 0) ||
            _gwas_stop("The single-marker OLS residual mean square must be positive and finite.")
        mse
    end
end

# R: hs_gwas_lod_threshold
# The engine's threshold is a chi-square at the fit's residual variance: threshold * sigma_e2 is the
# sum of squares a marker must explain (`ssr`). The `lod` column divides by each regression's own
# residual variance, (sst - ssr) / (n - 2) for an intercept-only design, so the same `ssr` gives
# chi-square ssr * (n - 2) / (sst - ssr). That rises with `ssr`, so the markers keep their order. When
# only an exact fit reaches the threshold it has no finite value there, and the largest number stands
# for it. `chisq` is the engine's column and `lod` the reported one. The last lines keep
# `lod >= threshold` equal to `chisq >= threshold` at ties, where the two calculations can round
# differently. Markers tied to within 1e-12 that the engine's rounding put on both sides all reach the
# new threshold.
function _gwas_lod_threshold(threshold, chisq, lod, y, sigma_e2)
    ssr = threshold * sigma_e2
    sst = sum(abs2, y .- sum(y) / length(y))
    moved = sst - ssr > 1e-10 * sst ? ssr * (length(y) - 2) / (sst - ssr) / (2 * log(10)) :
            floatmax(Float64)
    reached = chisq .>= threshold
    tied = abs.(chisq .- threshold) .<= 1e-12 * threshold
    any(reached .& tied) && (reached = reached .| tied)
    moved = maximum(lod[.!reached] .* (1 + eps()); init = moved)
    return minimum(lod[reached]; init = moved)
end

# ---- calibration metadata (R: hs_validate_gwas_calibration_metadata) -----------------------------

const _GWAS_CALIBRATION_FIELDS = (:calibration_method, :threshold_scale, :threshold, :alpha,
    :empirical_type1, :marker_panel_mode, :scan_method, :n_replicates, :seed, :engine, :package_version)

# R's hs_scalar_character / hs_scalar_numeric: anything that is not length one becomes NA
_scalar(x) = x isa AbstractVector ? (length(x) == 1 ? x[1] : missing) : (x === nothing ? missing : x)
function _scalar_character(x)
    v = _scalar(x)
    return ismissing(v) ? missing : _r_character(v)
end
function _scalar_numeric(x)
    v = _scalar(x)
    v isa AbstractString && (v = something(tryparse(Float64, strip(v)), missing))
    return ismissing(v) || !(v isa Real) ? missing : Float64(v)
end
_notfinite(x) = ismissing(x) || !isfinite(x)

"""
    validate_gwas_calibration(calibration; scan_method = "mixed")

Check calibration metadata (a `NamedTuple` or `Dict` with the fields R requires) and return it as a
`NamedTuple` in R's field order, or `nothing` when `calibration` is `nothing`. Throws R's messages.
"""
function validate_gwas_calibration(calibration; scan_method::AbstractString = "mixed")
    calibration === nothing && return nothing
    (calibration isa NamedTuple || calibration isa AbstractDict) ||
        _gwas_stop("GWAS calibration metadata must be a named list.")
    get_field(k) = calibration isa NamedTuple ? get(calibration, k, nothing) :
                   get(calibration, k, get(calibration, String(k), nothing))
    has_field(k) = calibration isa NamedTuple ? haskey(calibration, k) :
                   (haskey(calibration, k) || haskey(calibration, String(k)))
    absent = [String(k) for k in _GWAS_CALIBRATION_FIELDS if !has_field(k)]
    isempty(absent) || _gwas_stop(
        "GWAS calibration metadata is incomplete; missing field" * (length(absent) == 1 ? " " : "s ") *
        "`" * join(absent, "`, `") * "`.")

    method = _scalar_character(get_field(:calibration_method))
    (ismissing(method) || isempty(method) || method == "none") && _gwas_stop(
        "GWAS calibration metadata must name an activated calibration method other than `none`.")

    scale = _scalar_character(get_field(:threshold_scale))
    (!ismissing(scale) && scale in ("p_value", "lod")) ||
        _gwas_stop("GWAS calibration `threshold_scale` must be `p_value` or `lod`.")

    threshold = _scalar_numeric(get_field(:threshold))
    (_notfinite(threshold) || threshold <= 0) &&
        _gwas_stop("GWAS calibration `threshold` must be positive and finite.")
    scale == "p_value" && threshold > 1 &&
        _gwas_stop("GWAS calibration p-value thresholds must be between 0 and 1.")

    alpha = _scalar_numeric(get_field(:alpha))
    type1 = _scalar_numeric(get_field(:empirical_type1))
    (_notfinite(alpha) || alpha <= 0 || alpha >= 1) &&
        _gwas_stop("GWAS calibration `alpha` must be between 0 and 1.")
    if method == "permutation_addone"
        if !_isna(type1) && (type1 < 0 || type1 > 1)
            _gwas_stop("GWAS calibration `empirical_type1` must be NA or between 0 and 1 for the " *
                       "`permutation_addone` method.")
        end
        ref = _scalar_character(has_field(:validation_reference) ? get_field(:validation_reference) : missing)
        (ismissing(ref) || isempty(ref)) && _gwas_stop(
            "GWAS calibration method `permutation_addone` requires a non-empty `validation_reference` " *
            "(the external type-I-control evidence), because the per-dataset permutation rule has no " *
            "per-call empirical type-I.")
    elseif _notfinite(type1) || type1 < 0 || type1 > 1
        _gwas_stop("GWAS calibration `empirical_type1` must be between 0 and 1.")
    end

    panel = _scalar_character(get_field(:marker_panel_mode))
    (!ismissing(panel) && panel in ("fixed", "fresh", "realistic_ld", "real_panel")) || _gwas_stop(
        "GWAS calibration `marker_panel_mode` must be one of `fixed`, `fresh`, `realistic_ld`, or `real_panel`.")

    payload_method = _scalar_character(get_field(:scan_method))
    (!ismissing(payload_method) && payload_method == scan_method) || _gwas_stop(
        "GWAS calibration `scan_method` must match the scan result method (`" * scan_method * "`).")

    n_rep = _scalar_numeric(get_field(:n_replicates))
    (_notfinite(n_rep) || n_rep < 1 || n_rep != trunc(n_rep)) &&
        _gwas_stop("GWAS calibration `n_replicates` must be a positive whole number.")

    seed = get_field(:seed)
    (seed === nothing || (seed isa AbstractVector && isempty(seed)) || any(_isna, seed isa AbstractVector ? seed : [seed])) &&
        _gwas_stop("GWAS calibration `seed` must contain at least one non-missing value.")

    engine = _scalar_character(get_field(:engine))
    version = _scalar_character(get_field(:package_version))
    (ismissing(engine) || isempty(engine)) &&
        _gwas_stop("GWAS calibration `engine` must be a non-empty string.")
    (ismissing(version) || isempty(version)) &&
        _gwas_stop("GWAS calibration `package_version` must be a non-empty string.")

    return (calibration_method = method, threshold_scale = scale, threshold = threshold, alpha = alpha,
            empirical_type1 = type1 === missing || isnan(type1) ? missing : type1,
            marker_panel_mode = panel, scan_method = payload_method, n_replicates = Int(n_rep), seed = seed,
            engine = engine, package_version = version,
            validation_reference = _scalar_character(has_field(:validation_reference) ?
                                                     get_field(:validation_reference) : missing))
end

# ---- gwas ----------------------------------------------------------------------------------------

const _GWAS_VALIDATION_REFERENCE =
    "HSquared.jl production REBUILD gate " *
    "(https://github.com/itchyshin/HSquared.jl/blob/main/sim/phase5_qtl_rebuild_production_gate.jl): " *
    "per-dataset add-one permutation type-I 0.0504/0.0542 at alpha=0.05 (fixed-effect, " *
    "intercept-only, unrelated animals with one record each); the (1-alpha) quantile rule is anti-conservative (#202)."

"""
    gwas(fit, markers; rownames, colnames = nothing, marker_ids = nothing, method = "mixed",
         marker_groups = nothing, genome_wide = false, n_permutations = 1000, seed = 1)

Post-fit marker scan of a fitted Gaussian animal model, as R's `gwas()`. `fit` is read through
`gwas_inputs`. `markers` is an animals-by-markers dosage matrix whose rows are named by
`rownames` (they must be the fit's pedigree ids; the rows are reordered to the pedigree).
The scan uses only the `animal` and `residual` variances. A fit that also has another variance
component (a `permanent` or `common_env` effect, or a second random effect) is refused by `method = "mixed"`, `"loco"` and `genome_wide = true`, because the
scan would ignore that variance and report standard errors that could be too small. Use a fit with only
the animal effect; the variance you leave out then goes into the animal variance, the residual, or both,
so do not read heritability from that fit. `method = "single"` without `genome_wide` reads neither
variance, so it works on such a fit and gives the same scan as the animal-only fit.
Direct-maternal and random-regression fits are refused by every method.

- `method = "mixed"`: relatedness-corrected GLS scan ([`mixed_model_marker_scan`](@ref)).
- `"single"`: relatedness-uncorrected OLS scan, one marker at a time ([`single_marker_scan`](@ref)).
- `"loco"`: leave-one-group-out scan; needs `marker_groups`, one label per marker.
- `genome_wide = true` (only `"single"`, intercept-only design): adds `genome_wide_p` from the
  add-one permutation null ([`genome_wide_marker_scan`](@ref)) and the calibration metadata.
  It needs one record per animal and unrelated animals, and stops otherwise (see below).

**`genome_wide = true` needs unrelated animals with one record each.**

The permutation test treats records as interchangeable. `gwas()` therefore stops when an animal has
more than one record, or when two animals with records are related in the fit's pedigree (they share
an ancestor, or one is an ancestor of the other), whatever the estimated animal variance. Animals
without records do not matter by themselves. `genome_wide_p` is calibrated for unrelated animals
with one record each, as far as the pedigree shows; relatives missing from the pedigree are not
detected.

Why, from a simulation of 1,000 datasets per case (300 records, 300 markers with no effect, 199
permutations), giving the share of datasets with a false positive at a nominal 0.05:

| records | heritability or animal variance share | share with a false positive |
| :--- | :--- | :--- |
| unrelated animals, one record each | 0.6 | 0.044 |
| full sibs, 60 families of 5 | 0, 0.3, 0.6 | 0.055, 0.240, 0.509 |
| paternal half sibs, 60 families of 5 | 0.3, 0.6 | 0.079, 0.127 |
| unrelated animals, 3 records each | 0, 0.3, 0.6 | 0.050, 0.532, 0.955 |

For related animals or repeated records, use `method = "mixed"` and read `bonferroni_p`. That is
not a calibrated genome-wide test either. The simulation ran it only with one record each and only
at the true variances (0.035 to 0.055 for the family designs at heritability 0.3 and 0.6), not at
estimated ones.

With unrelated animals and one record each, a default fit is usually refused. REML cannot separate
the animal and residual variances, so `gwas()` usually stops because the fit did not converge.
Supply the two variances when you fit the model:

```julia
hsquared(@hs(y ~ animal(1 | id, pedigree = ped)), dat;
         control = hs_control(engine_control = (target = "henderson_mme",
             variance_components = (sigma_a2 = 0.5, sigma_e2 = 0.5))))
```

`genome_wide_p` does not depend on the values you supply.

With `genome_wide = true`, the nominal columns are those of the plain `method = "single"` scan. The
`se`, `z`, `chisq`, `lod`, `p_value`, `bonferroni_p` and `bh_qvalue` columns use each marker
regression's own residual variance, so they do not depend on the variances you supply either. They
are still not genome-wide calibrated: read genome-wide significance from `genome_wide_p`. The
`threshold` in `calibration` is on the scale of the `lod` column. It is the 95% point of the
permutation maxima, for display; `genome_wide_p` is the decision rule, and the two can disagree close
to the limit. When only a marker that fits the phenotype exactly could reach the threshold, it is the
largest number the computer can hold.

The nominal `p_value`, `bonferroni_p` and `bh_qvalue` columns are not genome-wide calibrated.
Returns an [`HSGwas`](@ref); throws R's messages for every refusal R makes.

```julia
fit = (y = y, X = X, Z = Z, ids = ids, sire = sire, dam = dam,
       components = ["animal", "residual"], estimates = [0.6, 0.9])
scan = gwas(fit, markers; rownames = ids, method = "single")
scan.columns.p_value
```
"""
function gwas(fit, markers; rownames = markers isa HSMatrix ? markers.rownames : nothing,
              colnames = markers isa HSMatrix ? markers.colnames : nothing, marker_ids = nothing,
              method = "mixed", marker_groups = nothing, genome_wide = false,
              n_permutations = 1000, seed = 1)
    method = _match_method(method)
    gw = genome_wide === true
    nperm = 0
    seed_i = 0
    if gw
        method == "single" || _gwas_stop(
            "`genome_wide = TRUE` is supported only for `method = \"single\"` (the validated " *
            "fixed-effect permutation calibration). The relatedness-corrected mixed-model / LOCO " *
            "genome-wide null is not yet calibrated.")
        np = _as_integer_vector(n_permutations)
        (length(np) != 1 || ismissing(np[1]) || np[1] < 1) &&
            _gwas_stop("`n_permutations` must be a positive whole number.")
        nperm = np[1]
        sd = _as_integer_vector(seed)
        (length(sd) != 1 || ismissing(sd[1])) && _gwas_stop("`seed` must be a single integer.")
        seed_i = sd[1]
    end
    f = gwas_inputs(fit)
    # plain `single` reads neither variance (its own OLS residual variance), so it is not refused
    _validate_gwas_fit(f; uses_variances = method != "single" || gw)
    gw && _validate_gwas_genome_wide_design(f.X)
    gw && _validate_gwas_genome_wide_records(f)
    sigma_a2 = Float64(f.estimates[findfirst(==("animal"), f.components)])
    sigma_e2 = Float64(f.estimates[findfirst(==("residual"), f.components)])

    M = _validate_gwas_markers(markers, rownames, length(f.ids), f.ids)
    m = size(M, 2)
    names = _gwas_marker_ids(marker_ids, colnames, m)
    groups = _gwas_marker_groups(marker_groups, m, method)

    y = Float64.(f.y)
    X = Matrix{Float64}(f.X)
    Mrec = Matrix{Float64}(f.Z * M)
    genome_wide_scan = calibration = nothing
    if gw
        # the permutation test; its chi-squares and threshold are on the scale of the fit's residual variance
        genome_wide_scan = genome_wide_marker_scan(y, X, Mrec; n_permutations = nperm, alpha = 0.05,
            sigma_e2 = sigma_e2, marker_ids = names, rng = Random.MersenneTwister(seed_i))
        calibration = validate_gwas_calibration(
            (calibration_method = string(genome_wide_scan.calibration.method), threshold_scale = "lod",
             threshold = genome_wide_scan.genome_wide_threshold / (2 * log(10)), alpha = genome_wide_scan.alpha,
             empirical_type1 = missing,
             marker_panel_mode = string(genome_wide_scan.calibration.marker_panel_mode),
             scan_method = method, n_replicates = genome_wide_scan.n_permutations, seed = seed_i,
             engine = "HSquared.genome_wide_marker_scan", package_version = string(pkgversion(HSquared)),
             validation_reference = _GWAS_VALIDATION_REFERENCE);
            scan_method = method)
    end
    single_mse = method == "single" ? _single_ols_residual_mse(y, X, Mrec) : nothing

    scan = if method == "mixed"
        ped = normalize_pedigree(_r_character.(f.ids), _parents_for_engine(f.sire), _parents_for_engine(f.dam))
        mixed_model_marker_scan(y, X, f.Z, pedigree_inverse(ped), Mrec, sigma_a2, sigma_e2;
                                marker_ids = names)
    elseif method == "loco"
        prec = loco_relationship_precisions(M, groups)
        loco_mixed_model_marker_scan(y, X, f.Z, prec, groups, Mrec, sigma_a2, sigma_e2; marker_ids = names)
    else        # `genome_wide = true` reports the same columns beside `genome_wide_p`
        parts = [single_marker_scan(y, X, Mrec[:, j:j]; sigma_e2 = single_mse[j], marker_ids = names[j:j])
                 for j in axes(Mrec, 2)]
        pick(field) = [only(getproperty(s, field)) for s in parts]
        (marker_ids = pick(:marker_ids), effects = pick(:effects), standard_errors = pick(:standard_errors),
         z_scores = pick(:z_scores), chisq = pick(:chisq), p_values = pick(:p_values),
         bonferroni_p_values = pick(:p_values), bh_q_values = pick(:p_values), lod_scores = pick(:lod_scores))
    end

    bonferroni = Float64.(scan.bonferroni_p_values)
    bh = Float64.(scan.bh_q_values)
    if method == "single"
        bonferroni = Float64.(p_adjust(scan.p_values, "bonferroni"))
        bh = Float64.(p_adjust(scan.p_values, "BH"))
    end
    cols = (marker = String.(scan.marker_ids), effect = Float64.(scan.effects),
            se = Float64.(scan.standard_errors), z = Float64.(scan.z_scores), chisq = Float64.(scan.chisq),
            p_value = Float64.(scan.p_values), bonferroni_p = bonferroni, bh_qvalue = bh,
            lod = Float64.(scan.lod_scores))
    if gw
        cols = merge(cols, (genome_wide_p = Float64.(genome_wide_scan.genome_wide_p_values),))
        calibration = merge(calibration, (threshold = _gwas_lod_threshold(
            genome_wide_scan.genome_wide_threshold, genome_wide_scan.chisq, cols.lod, y, sigma_e2),))
    end
    return HSGwas(cols, method, calibration)
end

# R: hs_parent_for_julia (unknown parent -> "0")
_parents_for_engine(p) = String[_isna(v) ? "0" : _r_character(v) for v in p]

# ---- tables and LOD scores (R: gwas_table.hs_gwas, lod_scores.hs_gwas) ---------------------------

"""
    lod_scores(scan::HSGwas)

The `marker` and `lod` columns of a marker scan, with its `scan_method` and `calibration`, as R's
`lod_scores()`. Returns an `HSTable`; `scan_method` and `calibration` are in its `attrs`.
"""
function lod_scores end

function lod_scores(x::HSGwas)
    (haskey(x.columns, :marker) && haskey(x.columns, :lod)) || _gwas_stop(
        "`lod_scores()` requires an `hs_gwas` object with `marker` and `lod` columns.")
    return _scan_table(x, (:marker, :lod))
end

"""
    gwas_table(scan::HSGwas)

The scan's columns with its `scan_method` and `calibration`, as R's `gwas_table()` on an `hs_gwas`
object: an `HSTable` with those two in its `attrs`. (Existing `gwas_table` methods for raw
engine scans are unchanged.)
"""
gwas_table(x::HSGwas) = _scan_table(x, keys(x.columns))

_scan_table(x::HSGwas, names_) = HSTable([k => x.columns[k] for k in names_];
    attrs = Dict{Symbol,Any}(:scan_method => x.scan_method, :calibration => x.calibration))

"""
    marker_extractor_default_message(name)

The text R's `marker_effects()`, `qtl_table()`, `gwas_table()`, ... give for an object that is not a
fit with marker results. For the fit methods that read `result` to use as the refusal.
"""
function marker_extractor_default_message(name::AbstractString)
    return "`" * name * "()` requires an `hsquared_fit` object with marker/QTL/eQTL results. " *
           "`marker_effects()` and `marker_variance_explained()` are populated only by opt-in SNP-BLUP " *
           "fits. For a relatedness-corrected post-fit marker scan, use `gwas(fit, markers)` " *
           "(experimental; nominal / Bonferroni / BH p-values, NOT genome-wide calibrated), then call " *
           "`gwas_table(scan)` or `lod_scores(scan)` on the returned `hs_gwas` object. Fit-level " *
           "`gwas_table()` plus `qtl_table()` / `eqtl_table()` remain reserved for the planned " *
           "map-annotated scan API and any future calibrated-threshold activation."
end

# ---- printing (R: print.hs_gwas) -----------------------------------------------------------------

_fixed(x::Real, digits::Int) = isinf(x) ? (x > 0 ? "Inf" : "-Inf") : isnan(x) ? "NaN" :
                               Base.Ryu.writefixed(Float64(x), digits)
function _gwas_g2(x::Real)  # C's %.2g for the alpha shown in the banner
    s = string(round(Float64(x); sigdigits = 2))
    return endswith(s, ".0") ? s[1:end-2] : s
end

"""
    gwas_banner(scan::HSGwas)

The caveat lines R's `print()` writes above the table, as a vector of strings.
"""
function gwas_banner(x::HSGwas)
    if x.scan_method == "single"
        lines = ["<hs_gwas> dense single-marker (OLS) scan -- relatedness-UNcorrected",
                 "  EXPERIMENTAL: no pedigree/relatedness correction (a naive contrast to",
                 "  the relatedness-corrected `method = \"mixed\"` scan)."]
        if haskey(x.columns, :genome_wide_p)
            cal = x.calibration
            method = cal === nothing ? "permutation_addone" : cal.calibration_method
            alpha = cal === nothing ? 0.05 : cal.alpha
            append!(lines, ["  The `genome_wide_p` column IS genome-wide calibrated for unrelated",
                "  animals with one record each, as far as the pedigree shows. Relatives",
                "  missing from the pedigree are not detected. It is the exact per-dataset",
                "  add-one permutation p (HSquared.jl `genome_wide_marker_scan`,",
                "  $(method), type-I-control validated).",
                "  Significant when genome_wide_p <= $(_gwas_g2(alpha)).",
                "  The nominal `p_value`/`bonferroni_p`/`bh_qvalue` columns remain NOT",
                "  genome-wide calibrated."])
        else
            append!(lines, ["  p-values are NOT genome-wide calibrated (nominal Wald + Bonferroni/BH",
                "  only). Pass `genome_wide = TRUE` for a calibrated `genome_wide_p`",
                "  column, for unrelated animals with one record each. Do not report",
                "  genome-wide significance from the nominal p's."])
        end
        return lines
    elseif x.scan_method == "loco"
        return ["<hs_gwas> dense leave-one-group-out (LOCO) genomic marker scan",
                "  EXPERIMENTAL: each marker is corrected by a genomic relationship built",
                "  from the OTHER marker groups. Variance components are reused from the",
                "  pedigree fit while the LOCO relationship is genomic (a scale mismatch),",
                "  so the effect/SE scale is not a calibrated genomic-VC quantity (use the",
                "  relative ranking, not the magnitudes). p-values are NOT genome-wide",
                "  calibrated (nominal Wald + Bonferroni/BH; Julia fixed-panel smoke is",
                "  banked, but no R significance threshold is activated).",
                "  Do not report genome-wide significance from these."]
    end
    return ["<hs_gwas> dense supplied-variance relatedness-corrected marker scan",
            "  EXPERIMENTAL: p-values are NOT genome-wide calibrated. They are nominal",
            "  Wald p-values + Bonferroni/BH over the supplied markers only (one whole-",
            "  pedigree correction; no R threshold activation, no permutation, no",
            "  external comparator; Julia fixed-panel smoke banked in PR #134).",
            "  `method = \"single\"`/`\"loco\"` give the relatedness-",
            "  uncorrected and leave-one-group-out variants. Do not report genome-wide",
            "  significance from these."]
end

# R: print.hs_gwas. The banner, then `print(head(table, n), row.names = FALSE)`: R's own number layout.
function _print_gwas(io::IO, x::HSGwas; n::Integer = 6)
    foreach(l -> println(io, l), gwas_banner(x))
    names_ = collect(keys(x.columns))
    m = min(n, length(x.columns[1]))
    cells = [nm == :marker ? String[string(v) for v in x.columns[nm][1:m]] :
             _r_format_column(x.columns[nm][1:m]) for nm in names_]
    _r_print_frame(io, String.(names_), cells)
    return nothing
end

Base.show(io::IO, ::MIME"text/plain", x::HSGwas) = _print_gwas(io, x)
Base.show(io::IO, x::HSGwas) = print(io, "HSGwas(", x.scan_method, ", ", length(x.columns[1]), " markers)")

# ---- Manhattan and QQ plot data (R: autoplot.hs_gwas) --------------------------------------------

# qchisq(q, df = 1) by inverting the engine's chi-square tail; q at or above 1 is Inf as in R
function _qchisq1(q::Float64)
    q <= 0 && return 0.0
    q >= 1 && return Inf
    upper = 1 - q
    lo, hi = 0.0, 200.0
    for _ in 1:200
        mid = (lo + hi) / 2
        _chisq_sf(mid, 1.0) > upper ? (lo = mid) : (hi = mid)
    end
    return (lo + hi) / 2
end
const _QCHISQ1_HALF = _qchisq1(0.5)

# median(qchisq(1 - p, df = 1)). The quantile falls as p rises, so only the middle p is inverted.
function _median_qchisq1(p::Vector{Float64})
    s = sort(p)
    n = length(s)
    isodd(n) ? _qchisq1(1 - s[(n + 1) ÷ 2]) : (_qchisq1(1 - s[n ÷ 2]) + _qchisq1(1 - s[n ÷ 2 + 1])) / 2
end

function _gwas_method_note(method::String)
    method == "single" && return "; relatedness-UNcorrected (single-marker, OLS)"
    method == "loco" && return "; LOCO genomic correction (pedigree-estimated VCs)"
    return ""
end

"""
    gwas_plot_data(scan::HSGwas; type = "manhattan")

What R's `autoplot()` draws for a marker scan, as data: `type = "manhattan"` gives `-log10(p)` per
marker with the Bonferroni line (`0.05 / m`); `type = "qq"` gives observed against expected
`-log10(p)` and the genomic-inflation `lambda_gc` (a diagnostic only). Non-finite p-values are dropped
with a warning, as R does. Returns `(data, title, subtitle, xlabel, ylabel, meta, bonferroni_line | lambda_gc)`.
"""
function gwas_plot_data(x::HSGwas; type = "manhattan")
    ty = type isa Symbol ? String(type) : type
    choices = ("manhattan", "qq")
    hits = ty isa AbstractString ? [c for c in choices if c == ty || (!isempty(ty) && startswith(c, ty))] : String[]
    exact = ty in choices
    (exact || length(hits) == 1) || _gwas_stop(
        "'arg' should be one of " * join(("\u201c" * c * "\u201d" for c in choices), ", "))
    ty = exact ? ty : only(hits)
    method = x.scan_method
    haskey(x.columns, :p_value) || _gwas_stop("This `hs_gwas` object has no `p_value` column to plot.")
    p = Float64[ismissing(v) ? NaN : Float64(v) for v in x.columns.p_value]
    finite = isfinite.(p)
    any(finite) || _gwas_stop("`p_value` must contain at least one finite value to plot.")
    if !all(finite)
        k = count(!, finite)
        @warn "Dropped $(k) non-finite `p_value` value$(k == 1 ? "" : "s") before plotting."
    end
    kept = NamedTuple{keys(x.columns)}(map(c -> c[finite], values(x.columns)))
    p = p[finite]
    m = length(p)
    note = _gwas_method_note(method)
    pf = max.(p, floatmin(Float64))
    if ty == "manhattan"
        bonf = -log10(0.05 / m)
        data = merge(kept, (index = collect(1:m), neglog10p = -log10.(pf)))
        return (data = data, bonferroni_line = bonf, title = "Marker scan (Manhattan)",
                subtitle = "EXPERIMENTAL: nominal Wald p-values, NOT genome-wide calibrated " *
                           "(no R threshold activation)" * note,
                xlabel = "marker", ylabel = "-log10(p)",
                meta = (type = "manhattan", source = "gwas", interval_status = "uncalibrated",
                        rotation_status = "not_applicable",
                        notes = "nominal Wald p-values; Bonferroni line is visual only; not genome-wide " *
                                "calibrated; Julia fixed-panel smoke is not an R threshold activation" * note))
    end
    a = m <= 10 ? 3 / 8 : 1 / 2
    expected = -log10.(((1:m) .- a) ./ (m + 1 - 2a))
    observed = -log10.(sort(pf))
    lambda = _median_qchisq1(pf) / _QCHISQ1_HALF
    lab = _fixed(lambda, 2)
    return (data = (expected = expected, observed = observed), lambda_gc = lambda, title = "Marker scan (QQ)",
            subtitle = "EXPERIMENTAL: nominal Wald p-values, NOT genome-wide calibrated (no R threshold " *
                       "activation); genomic inflation lambda_GC = " * lab * " (diagnostic only; >1 may " *
                       "reflect structure/polygenicity, not corrected)" * note,
            xlabel = "expected -log10(p)", ylabel = "observed -log10(p)",
            meta = (type = "qq", source = "gwas", interval_status = "uncalibrated",
                    rotation_status = "not_applicable",
                    notes = "QQ of nominal Wald p-values; y=x is the null; lambda_GC = " * lab *
                            " is diagnostic only; not genome-wide calibrated"))
end

# ---- marker variance explained from SNP-BLUP effects (R: hs_marker_variance_explained_from_snp_blup) --

"""
    snp_blup_variance_explained(effects, markers; marker_labels = nothing, allele_frequencies = nothing)

R's descriptive marker variance share: `centered_marker_variance * effect^2`, normalized across
markers (labels: `marker_labels`, else `colnames`, else 1, 2, ...) (`proportion` is `missing` when the total is zero). Markers are centered at their column means,
or at `2p` when `allele_frequencies` are given. Returns a NamedTuple of columns `marker, effect,
centered_marker_variance, contribution, proportion`. Not a scan p-value or a causal decomposition.
"""
function snp_blup_variance_explained(effects, markers::AbstractMatrix; marker_labels = nothing,
                                     colnames = markers isa HSMatrix ? markers.colnames : nothing,
                                     allele_frequencies = nothing)
    eff = Float64[ismissing(v) ? NaN : Float64(v) for v in effects]
    (size(markers, 2) == length(eff)) || _gwas_stop(
        "Internal bridge error: marker effects and marker matrix columns are not aligned.")
    (size(markers, 1) < 1 || size(markers, 2) < 1) &&
        _gwas_stop("Internal bridge error: marker matrix is empty.")
    (all(isfinite, eff) && all(v -> !ismissing(v) && isfinite(v), markers)) || _gwas_stop(
        "Internal bridge error: marker variance explained requires finite marker effects and marker dosages.")
    M = convert(Matrix{Float64}, markers)
    af = nothing
    if allele_frequencies !== nothing
        af = Float64[ismissing(v) ? NaN : Float64(v) for v in allele_frequencies]
        (length(af) != size(M, 2) || !all(isfinite, af)) &&
            _gwas_stop("Internal bridge error: allele frequencies must align with marker columns.")
        any(v -> v < 0 || v > 1, af) &&
            _gwas_stop("Internal bridge error: allele frequencies must lie in [0, 1].")
    end
    labels = if marker_labels !== nothing && length(marker_labels) == length(eff)
        String.(marker_labels)
    elseif colnames !== nothing && length(colnames) == length(eff)
        String.(colnames)
    else
        string.(1:length(eff))
    end
    center = af === nothing ? vec(sum(M; dims = 1)) ./ size(M, 1) : 2 .* af
    cmv = vec(sum(abs2, M .- transpose(center); dims = 1)) ./ size(M, 1)
    contribution = cmv .* eff .^ 2
    total = sum(contribution)
    proportion = total > 0 ? contribution ./ total : fill(missing, length(contribution))
    return (marker = labels, effect = eff, centered_marker_variance = cmv, contribution = contribution,
            proportion = proportion)
end
