# R-facing plots: what R's `autoplot()` draws for an `hsquared_fit` and for a marker scan, as plain data.
# R's code (R/autoplot.R) is the authority for every type, default, refusal, warning and caveat text.
# Nothing here needs a plotting package. `autoplot_data` returns what is drawn, so tests can compare it;
# `autoplot` draws it, through the Makie extension (ext/HSquaredMakieExt.jl).
#
# A missing value in a plotted column is `NaN` (R's `NA`), so a missing interval end draws no whisker.

const _AUTOPLOT_FIT_TYPES = ("variance", "breeding_values", "g_matrix", "g_geometry", "reaction_norm",
    "rr_eigenfunctions", "rr_surface")
const _AUTOPLOT_GWAS_TYPES = ("manhattan", "qq")

_ap_stop(parts...) = throw(HSquaredError(:error, string(parts...)))

# R's match.arg(): the first choice when `type` is not given, a unique prefix, or an error.
function _ap_match_type(type, choices)
    type === nothing && return first(choices)
    ty = type isa Symbol ? String(type) : type
    exact = ty isa AbstractString && ty in choices
    hits = ty isa AbstractString && !isempty(ty) ? [c for c in choices if startswith(c, ty)] : String[]
    (exact || length(hits) == 1) || _ap_stop(
        "'arg' should be one of ", join(("\u201c" * c * "\u201d" for c in choices), ", "))
    return exact ? String(ty) : only(hits)
end

# Fields of a plot-data payload or table, whichever container the engine handed back.
_ap_has(x::Nothing, k::Symbol) = false
_ap_has(x::NamedTuple, k::Symbol) = haskey(x, k)
_ap_has(x::HSTable, k::Symbol) = haskey(x, k)
_ap_has(x::AbstractDict, k::Symbol) = haskey(x, k)
_ap_has(x, k::Symbol) = hasproperty(x, k)
_ap_get(x, k::Symbol) = _ap_has(x, k) ? (x isa Union{NamedTuple,HSTable,AbstractDict} ? x[k] : getproperty(x, k)) : nothing

# A numeric column with R's `NA` as `NaN`.
_ap_num(v) = Float64[x === nothing || ismissing(x) ? NaN : Float64(x) for x in (v isa AbstractVector ? v : [v])]
_ap_text(v) = String[string(x) for x in (v isa AbstractVector ? v : [v])]
_ap_recycle(v, n) = length(v) == n ? v : fill(only(v), n)

# R's hs_as_square_matrix(): a matrix, or a perfect-square vector of at least four numbers reshaped.
function _ap_square(x)
    x isa AbstractMatrix && return Matrix{Float64}(x)
    v = try
        _ap_num(x)
    catch
        return nothing
    end
    n = isqrt(length(v))
    return length(v) >= 4 && n * n == length(v) ? reshape(v, n, n) : nothing
end

# Is this the default evaluation grid of the engine's reaction-norm payloads? (R: hs_rr_use_default_payload_grid)
_ap_default_grid(at, n) = at === nothing && n isa Real && isfinite(n) && trunc(Int, n) == 25

_ap_meta(type; source = "fit", interval_status = "none", rotation_status = "not_applicable", notes = nothing) =
    (type = type, source = source, interval_status = interval_status, rotation_status = rotation_status, notes = notes)

"""
    autoplot_data(fit::HSquaredFit; type = "variance", low_h2 = 0.1, at = nothing, n = 25, correlation = false)
    autoplot_data(scan::HSGwas; type = "manhattan")

What R's `autoplot()` draws, as data, with no plotting package. Returns a named tuple:
`type`, `data` (the plotted columns), `title`, `subtitle`, `xlabel`, `ylabel` and `meta`
(`type`, `source`, `interval_status`, `rotation_status`, `notes`), plus `matrix`, `traits` or
`covariate` where a figure needs them. A missing value in a column is `NaN`. The `subtitle` is
the caveat that is printed on the figure.

Types for a fit, as in R: `"variance"` (the default), `"breeding_values"`, `"g_matrix"`,
`"g_geometry"`, `"reaction_norm"`, `"rr_eigenfunctions"` and `"rr_surface"`. A type may be
shortened to a unique start. For a marker scan: `"manhattan"` (the default) and `"qq"`.
Options a type does not use are ignored, as in R: `low_h2` (g_matrix), `at` and `n` (the
reaction-norm types) and `correlation` (rr_surface).

The engine's own plot data are used when the fit carries them; otherwise the figure is rebuilt
from the extractors. A type the fit cannot support stops with R's message. Non-finite
breeding values or p-values are dropped with a warning.

```julia
pd = autoplot_data(fit; type = "breeding_values")
pd.subtitle
```
"""
function autoplot_data(fit::HSquaredFit; type = nothing, low_h2 = 0.1, at = nothing, n = 25,
        correlation = false, kwargs...)
    ty = _ap_match_type(type, _AUTOPLOT_FIT_TYPES)
    try
        ty == "variance" && return _ap_variance(fit)
        ty == "breeding_values" && return _ap_breeding_values(fit)
        ty == "g_matrix" && return _ap_g_matrix(fit, low_h2)
        ty == "g_geometry" && return _ap_g_geometry(fit)
        ty == "reaction_norm" && return _ap_reaction_norm(fit, at, n)
        ty == "rr_eigenfunctions" && return _ap_rr_eigenfunctions(fit, at, n)
        return _ap_rr_surface(fit, at, n, correlation)
    catch err
        err isa HSquaredError || rethrow()
        throw(HSquaredError(err.class, _julia_text(err.message)))
    end
end

autoplot_data(x::Union{HSquaredFit,HSGwas}, type; kwargs...) = autoplot_data(x; type, kwargs...)

function autoplot_data(x::HSGwas; type = nothing, kwargs...)
    ty = _ap_match_type(type, _AUTOPLOT_GWAS_TYPES)
    return merge((type = ty,), gwas_plot_data(x; type = ty))
end

# ---- variance components and heritability ---------------------------------------------------------

function _ap_variance(fit::HSquaredFit)
    r = fit.result
    pd = get(r, :variance_components_plot_data, nothing)
    if pd !== nothing && _ap_has(pd, :term) && _ap_has(pd, :estimate)
        n = length(_ap_get(pd, :term))
        lo = _ap_has(pd, :lo) ? _ap_num(_ap_get(pd, :lo)) : fill(NaN, n)
        hi = _ap_has(pd, :hi) ? _ap_num(_ap_get(pd, :hi)) : fill(NaN, n)
        panel = _ap_has(pd, :panel) ? _ap_recycle(_ap_text(_ap_get(pd, :panel)), n) : fill("variance components", n)
        data = (term = _ap_text(_ap_get(pd, :term)), estimate = _ap_num(_ap_get(pd, :estimate)), panel = panel, lo = lo, hi = hi)
        status = _ap_get(pd, :interval_status)
        # Binary by design: the engine writes only "experimental_asymptotic" or "none".
        experimental = status !== nothing && string(status) != "none"
        # The [0,1] boundary note is for h^2 only; a variance whisker crossing zero is expected.
        boundary = any(panel .== "heritability" .&& isfinite.(lo) .&& isfinite.(hi) .&& (lo .< 0 .|| hi .> 1))
    else
        vc = get(r, :variance_components, nothing)
        (vc !== nothing && _ap_has(vc, :component) && _ap_has(vc, :estimate)) ||
            _ap_stop("This `hsquared_fit` has no variance-component estimates to plot.")
        terms = _ap_text(vc[:component])
        est = _ap_num(vc[:estimate])
        lo = fill(NaN, length(est))
        hi = fill(NaN, length(est))
        experimental = false
        se = get(r, :variance_component_se, nothing)
        if se !== nothing && _ap_has(se, :component) && _ap_has(se, :se)
            idx = [findfirst(==(t), _ap_text(se[:component])) for t in terms]
            sev = _ap_num(se[:se])
            sev = Float64[i === nothing ? NaN : sev[i] for i in idx]
            lo = est .- 1.96 .* sev
            hi = est .+ 1.96 .* sev
            experimental = any(isfinite, sev)
        end
        panel = fill("variance components", length(est))
        boundary = false
        her = get(r, :heritability, nothing)
        if her !== nothing && _ap_has(her, :term) && _ap_has(her, :estimate)
            hest = _ap_num(her[:estimate])
            hlo = fill(NaN, length(hest))
            hhi = fill(NaN, length(hest))
            hse = get(r, :heritability_se, nothing)
            if hse !== nothing
                hsev = _ap_num(hse isa HSTable ? hse[:se] : hse isa HSNamed ? hse.values : hse)
                length(hsev) == 1 && (hsev = fill(only(hsev), length(hest)))
                if length(hsev) == length(hest)
                    # RAW bounds, never clamped: a bound outside [0, 1] is the honest signal that h^2 is imprecise.
                    hlo = hest .- 1.96 .* hsev
                    hhi = hest .+ 1.96 .* hsev
                    experimental = experimental || any(isfinite, hsev)
                end
            end
            boundary = any(isfinite.(hlo) .&& isfinite.(hhi) .&& (hlo .< 0 .|| hhi .> 1))
            terms = vcat(terms, ["h\u00b2[" * t * "]" for t in _ap_text(her[:term])])
            est = vcat(est, hest)
            lo = vcat(lo, hlo)
            hi = vcat(hi, hhi)
            panel = vcat(panel, fill("heritability", length(hest)))
        end
        data = (term = terms, estimate = est, panel = panel, lo = lo, hi = hi)
    end
    sub = experimental ?
        "experimental +/- 1.96 SE (asymptotic, REML, not coverage-calibrated)" *
        (boundary ? "; h^2 CI crosses the [0,1] boundary" : "") : nothing
    return (type = "variance", data = data, title = "Variance components and heritability", subtitle = sub,
        xlabel = "estimate", ylabel = nothing, zero_line = true,
        meta = _ap_meta("variance"; interval_status = experimental ? "experimental_asymptotic" : "none",
            notes = "variance components + per-trait h^2; SEs asymptotic/REML, not coverage-calibrated"))
end

# ---- breeding values ------------------------------------------------------------------------------

# A tidy (id, value, pev[, trait]) frame from an attached `breeding_values_plot_data`, or `nothing`.
# Rename-robust: value/breeding_value and pev/prediction_error_variance. (R: hs_breeding_values_from_payload)
function _ap_bv_payload(pd)
    pd === nothing && return nothing
    pick(names...) = (for nm in names
        _ap_has(pd, nm) && return _ap_get(pd, nm)
    end; nothing)
    id = pick(:id, :ids)
    value = pick(:value, :values, :breeding_value, :breeding_values)
    (id === nothing || value === nothing || length(id) != length(value)) && return nothing
    out = (id = _ap_text(id), value = _ap_num(value))
    pev = pick(:pev, :prediction_error_variance)
    trait = pick(:trait)
    n = length(out.id)
    pev !== nothing && length(pev) == n && (out = merge(out, (pev = _ap_num(pev),)))
    trait !== nothing && length(trait) == n && (out = merge(out, (trait = _ap_text(trait),)))
    return out
end

function _ap_breeding_values(fit::HSquaredFit)
    r = fit.result
    bv = _ap_bv_payload(get(r, :breeding_values_plot_data, nothing))
    from_payload = bv !== nothing
    if !from_payload
        tab = breeding_values(fit)
        (tab !== nothing && _ap_has(tab, :id) && _ap_has(tab, :value)) ||
            _ap_stop("This `hsquared_fit` has no breeding values to plot.")
        bv = (id = _ap_text(tab[:id]), value = _ap_num(tab[:value]))
        _ap_has(tab, :trait) && (bv = merge(bv, (trait = _ap_text(tab[:trait]),)))
    end
    bad = .!isfinite.(bv.value)
    if any(bad)
        k = count(bad)
        @warn "Dropped $(k) non-finite breeding value$(k == 1 ? "" : "s") from the plot."
    end
    keep = .!bad
    bv = NamedTuple{keys(bv)}(map(c -> c[keep], values(bv)))
    has_trait = haskey(bv, :trait)
    nrows = length(bv.id)
    if from_payload
        pev = haskey(bv, :pev) ? bv.pev : fill(NaN, nrows)
    else
        pev = fill(NaN, nrows)
        pt = get(r, :prediction_error_variance, nothing)
        if pt !== nothing && _ap_has(pt, :id) && _ap_has(pt, :value)
            with_trait = has_trait && _ap_has(pt, :trait)
            key = with_trait ? string.(bv.id, " ", bv.trait) : bv.id
            pkey = with_trait ? string.(_ap_text(pt[:id]), " ", _ap_text(pt[:trait])) : _ap_text(pt[:id])
            pvals = _ap_num(pt[:value])
            pev = Float64[(j = findfirst(==(k), pkey); j === nothing ? NaN : pvals[j]) for k in key]
        end
    end
    # rank within trait (or overall), ties by position
    groups = has_trait ? bv.trait : fill("1", nrows)
    rank = zeros(Int, nrows)
    for g in unique(groups)
        idx = findall(==(g), groups)
        rank[idx[sortperm(bv.value[idx]; alg = MergeSort)]] = 1:length(idx)
    end
    half = 1.96 .* [p >= 0 ? sqrt(p) : NaN for p in pev]
    lo = bv.value .- half
    hi = bv.value .+ half
    has_band = any(isfinite, lo)
    data = has_trait ?
        (id = bv.id, trait = bv.trait, value = bv.value, pev = pev, rank = rank, lo = lo, hi = hi) :   # R's column order
        (id = bv.id, value = bv.value, pev = pev, rank = rank, lo = lo, hi = hi)
    return (type = "breeding_values", data = data, title = "Estimated breeding values",
        subtitle = has_band ? "sorted EBVs with +/- 1.96 sqrt(PEV) bands" : "sorted EBVs (no prediction error variances available)",
        xlabel = "rank", ylabel = "breeding value",
        meta = _ap_meta("breeding_values"; interval_status = has_band ? "pev_band" : "none",
            notes = "sorted EBVs; bands are +/- 1.96 sqrt(PEV) when available"))
end

# ---- genetic correlation heatmap ------------------------------------------------------------------

function _ap_g_matrix(fit::HSquaredFit, low_h2)
    pd = get(fit.result, :genetic_correlation_plot_data, nothing)
    rg = nothing
    names_ = nothing
    h2 = nothing
    # Use the engine payload only when it claims rotation invariance, since this figure says so.
    if pd !== nothing && _ap_get(pd, :genetic_correlations) !== nothing && _ap_get(pd, :rotation_invariant) !== false
        rg = _ap_square(_ap_get(pd, :genetic_correlations))
        if rg !== nothing
            tr = _ap_get(pd, :traits)
            tr !== nothing && (names_ = _ap_text(tr))
            h = _ap_get(pd, :heritabilities)
            h !== nothing && (h2 = _ap_num(h))
        end
    end
    if rg === nothing
        obj = genetic_correlation(fit)
        if obj isa AbstractMatrix && size(obj, 1) >= 2
            rg = Matrix{Float64}(obj)
            obj isa HSMatrix && obj.rownames !== nothing && (names_ = copy(obj.rownames))
        end
        h2 = nothing
    end
    (rg === nothing || size(rg, 1) < 2) && _ap_stop(
        "`type = \"g_matrix\"` needs a multivariate fit with a genetic correlation matrix (rotation-invariant). ",
        "Fit with `engine_control = list(target = \"multivariate\")`.")
    p = size(rg, 1)
    traits = names_ === nothing || length(names_) != p ? ["trait_$(i)" for i in 1:p] : names_
    if h2 === nothing
        her = get(fit.result, :heritability, nothing)
        if her !== nothing && _ap_has(her, :term) && _ap_has(her, :estimate)
            hterm = _ap_text(her[:term])
            hest = _ap_num(her[:estimate])
            h2 = Float64[(j = findfirst(==(t), hterm); j === nothing ? NaN : hest[j]) for t in traits]
        end
    end
    h2 !== nothing && length(h2) != p && (h2 = nothing)   # do not flag rather than mis-flag

    ri = repeat(1:p, p)
    ci = repeat(1:p; inner = p)
    value = Float64[rg[i, j] for (i, j) in zip(ri, ci)]
    label = [_fixed(v, 2) for v in value]
    dagger = "\u2020"
    flagged_any = false
    low = falses(length(value))
    if h2 !== nothing && any(isfinite, h2)
        h2r, h2c = h2[ri], h2[ci]
        low = (ri .!= ci) .& ((isfinite.(h2r) .& (h2r .< low_h2)) .| (isfinite.(h2c) .& (h2c .< low_h2)))
        label = [l ? lab * dagger : lab for (l, lab) in zip(low, label)]
        flagged_any = any(low)
    end
    base = "rotation-invariant; raw loadings are never plotted"
    sub = flagged_any ?
        string(base, "; ", dagger, " involves a low-h\u00b2 (< ", _r_character(low_h2), ") trait \u2014 correlation imprecise") : base
    return (type = "g_matrix",
        data = (row = traits[ri], col = traits[ci], value = value, label = label, low = collect(low)),
        traits = traits, matrix = rg, title = "Genetic correlation (G)", subtitle = sub, xlabel = nothing, ylabel = nothing,
        meta = _ap_meta("g_matrix"; rotation_status = "rotation_invariant",
            notes = "genetic correlations only; raw factor loadings are never plotted" *
                    (flagged_any ? "; low-h2 cells flagged (imprecise)" : "")))
end

# ---- genetic eigenstructure scree -----------------------------------------------------------------

function _ap_g_geometry(fit::HSquaredFit)
    pd = get(fit.result, :genetic_pca_plot_data, nothing)
    ev = nothing
    ve = nothing
    axis = nothing
    # A payload that disclaims eigenstructure status (it carries loadings) must not be drawn as a scree.
    if pd !== nothing && _ap_get(pd, :eigenvalues) !== nothing && _ap_get(pd, :rotation_invariant) !== false &&
            _ap_get(pd, :is_eigenstructure_not_loadings) !== false
        ev = _ap_num(_ap_get(pd, :eigenvalues))
        _ap_get(pd, :variance_explained) !== nothing && (ve = _ap_num(_ap_get(pd, :variance_explained)))
        _ap_get(pd, :axis_labels) !== nothing && (axis = _ap_text(_ap_get(pd, :axis_labels)))
    end
    if ev === nothing
        eg = eigen_G(fit)
        (eg === nothing || !haskey(eg, :values) || length(eg[:values]) < 2) && _ap_stop(
            "`type = \"g_geometry\"` needs a multivariate fit with a genetic covariance matrix ",
            "(`engine_control = list(target = \"multivariate\")`).")
        ev = _ap_num(eg[:values])
    end
    if ve === nothing || length(ve) != length(ev)
        total = sum(ev)
        ve = isfinite(total) && total > 0 ? ev ./ total : fill(NaN, length(ev))
    end
    (axis === nothing || length(axis) != length(ev)) && (axis = ["PC$(i)" for i in eachindex(ev)])
    # With a negative eigenvalue the shares are not a partition: omit the labels rather than print "116%".
    non_psd = any(e -> isfinite(e) && e < 0, ev)
    label = non_psd ? fill("", length(ev)) : [isfinite(v) ? _fixed(100 * v, 0) * "%" : "" for v in ve]
    sub = non_psd ?
        "rotation-invariant eigenvalues; G is non-positive-definite (variance shares omitted); axis directions / loadings are never shown" :
        "rotation-invariant eigenvalues (% variance explained); axis directions / loadings are never shown"
    return (type = "g_geometry",
        data = (axis = axis, eigenvalue = ev, variance_explained = ve, label = label),
        title = "Genetic eigenstructure (G)", subtitle = sub, xlabel = "genetic axis", ylabel = "eigenvalue (variance)",
        meta = _ap_meta("g_geometry"; rotation_status = "rotation_invariant",
            notes = "rotation-invariant eigenstructure (variance per genetic axis); axis directions/loadings not shown" *
                    (non_psd ? "; non-positive-definite G (variance shares omitted)" : "")))
end

# ---- random regression ----------------------------------------------------------------------------

_ap_grid_int(n) = n isa Real && isfinite(n) ? trunc(Int, n) : n

function _ap_reaction_norm(fit::HSquaredFit, at, n)
    pd = get(fit.result, :rr_genetic_variance_plot_data, nothing)
    gv = pd === nothing ? nothing : (_ap_get(pd, :value) !== nothing ? _ap_get(pd, :value) : _ap_get(pd, :genetic_variance))
    if _ap_default_grid(at, n) && pd !== nothing && _ap_get(pd, :covariate) !== nothing && gv !== nothing &&
            _ap_get(pd, :heritability) !== nothing
        cov = _ap_num(_ap_get(pd, :covariate))
        vals = vcat(_ap_num(gv), _ap_num(_ap_get(pd, :heritability)))
        covs = vcat(cov, cov)
    else
        vg = rr_genetic_variance(fit; at = at, n = _ap_grid_int(n))
        h2 = rr_heritability(fit; at = at, n = _ap_grid_int(n))
        covs = vcat(_ap_num(vg[:covariate]), _ap_num(h2[:covariate]))
        vals = vcat(_ap_num(vg[:value]), _ap_num(h2[:value]))
    end
    half = div(length(covs), 2)
    panel = vcat(fill("genetic variance", half), fill("heritability", half))
    return (type = "reaction_norm", data = (covariate = covs, value = vals, panel = panel),
        title = "Reaction norm (random regression)",
        subtitle = "genetic-variance and heritability trajectories; h2(t) experimental (homogeneous residual, no PE term)",
        xlabel = "covariate", ylabel = nothing,
        meta = _ap_meta("reaction_norm"; interval_status = "descriptive", rotation_status = "rotation_invariant",
            notes = "supplied-K_g descriptive trajectories; h2(t) can overstate without a PE term"))
end

function _ap_rr_eigenfunctions(fit::HSquaredFit, at, n)
    pd = get(fit.result, :rr_eigenfunctions_plot_data, nothing)
    ve = nothing
    if _ap_default_grid(at, n) && pd !== nothing && _ap_get(pd, :eigenfunctions) !== nothing &&
            _ap_get(pd, :covariate) !== nothing && _ap_get(pd, :rotation_invariant) !== false
        ef = Matrix{Float64}(_ap_get(pd, :eigenfunctions))   # m x k
        cov = _ap_num(_ap_get(pd, :covariate))
        _ap_get(pd, :variance_explained) !== nothing && (ve = _ap_num(_ap_get(pd, :variance_explained)))
        k = size(ef, 2)
        covariate = repeat(cov, k)
        axis = repeat(1:k; inner = length(cov))
        value = vec(ef)
    else
        ef = rr_eigenfunctions(fit; at = at, n = _ap_grid_int(n))
        tab = ef[:eigenfunctions]
        covariate = _ap_num(tab[:covariate])
        axis = Int.(tab[:axis])
        value = _ap_num(tab[:value])
        ve = _ap_num(ef[:variance_explained])
    end
    k = maximum(axis)
    (ve === nothing || length(ve) != k) && (ve = fill(NaN, k))
    lab = [isfinite(v) ? "axis $(j) ($(_fixed(100 * v, 0))%)" : "axis $(j)" for (j, v) in enumerate(ve)]
    return (type = "rr_eigenfunctions",
        data = (covariate = covariate, axis = axis, value = value, axis_label = lab[axis]),
        axis_labels = lab, title = "Reaction-norm eigenfunctions",
        subtitle = "rotation-invariant (% genetic variance per axis); eigenfunction signs are arbitrary, span-ambiguous under repeated eigenvalues",
        xlabel = "covariate", ylabel = "psi_j(t)",
        meta = _ap_meta("rr_eigenfunctions"; rotation_status = "rotation_invariant",
            notes = "rotation-invariant eigenfunctions of supplied K_g; signs arbitrary; span-ambiguous under repeated eigenvalues"))
end

function _ap_rr_surface(fit::HSquaredFit, at, n, correlation)
    pd = get(fit.result, :rr_covariance_surface_plot_data, nothing)
    if _ap_default_grid(at, n) && pd !== nothing && _ap_get(pd, :surface) !== nothing && _ap_get(pd, :covariate) !== nothing &&
            (correlation === true) == (_ap_get(pd, :is_correlation) === true)
        cov = _ap_num(_ap_get(pd, :covariate))
        surf = Matrix{Float64}(_ap_get(pd, :surface))
        is_corr = _ap_get(pd, :is_correlation) === true
    else
        k_g = Matrix{Float64}(rr_covariance(fit))   # stops for a fit that is not random regression
        pts = _rr_eval_points(fit, at, _ap_grid_int(n))
        phi = legendre_design(pts.t, pts.order)
        surf = phi * k_g * phi'
        surf = 0.5 .* (surf .+ surf')
        cov = pts.at
        is_corr = correlation === true
        if is_corr
            d = diag(surf)
            any(<=(0), d) && _ap_stop("`type = \"rr_surface\"` correlation is undefined: a covariate point has non-positive ",
                "genetic variance. Use `correlation = FALSE` or evaluate inside the genetic-variance support.")
            surf = surf ./ sqrt.(d * d')
        end
    end
    m = length(cov)
    ii = repeat(1:m, m)
    jj = repeat(1:m; inner = m)
    what = is_corr ? "correlation" : "covariance"
    return (type = "rr_surface",
        data = (i = ii, j = jj, covariate_i = cov[ii], covariate_j = cov[jj], value = Float64[surf[i, j] for (i, j) in zip(ii, jj)]),
        covariate = cov, surface = surf, is_correlation = is_corr,
        title = "Reaction-norm genetic " * what * " surface", subtitle = "supplied-K_g descriptive; rotation-invariant",
        xlabel = "covariate", ylabel = "covariate",
        meta = _ap_meta("rr_surface"; rotation_status = "rotation_invariant",
            notes = "supplied-K_g descriptive genetic " * what * " surface; rotation-invariant"))
end

# ---- plot(fit): R's plot.hsquared_fit ---------------------------------------------------------------

const _PLOT_FIT_TYPES = ("variance", "residuals")

"""
    plot_data(fit::HSquaredFit; type = "variance")

What R's `plot(fit)` draws, as data, with no plotting package (R: `plot.hsquared_fit`). `type` is
`"variance"` (the default; the variance-component estimates with `± 1.96 * SE` whiskers where the fit
carries variance-component standard errors) or `"residuals"` (residuals against fitted values), or a
unique start of either. Returns `type`, `data`, `title`, `xlabel`, `ylabel` and, for `"variance"`,
`has_se` and `ylim`. A missing whisker end is `NaN`. A fit without what the panel needs stops with R's
message. With a Makie backend loaded, `plot(fit)` draws it:

```julia
using CairoMakie, AlgebraOfGraphics
plot(fit)
plot(fit; type = "residuals")
```

Unlike R, which draws on the open device and returns the fit, `plot` returns the Makie figure.
"""
function plot_data(fit::HSquaredFit; type = nothing)
    ty = _ap_match_type(type, _PLOT_FIT_TYPES)
    ty == "variance" && return _plot_variance(fit)
    return _plot_residuals(fit)
end

function _plot_variance(fit::HSquaredFit)
    r = fit.result
    vc = get(r, :variance_components, nothing)
    (_ap_has(vc, :component) && _ap_has(vc, :estimate)) ||
        _ap_stop("This `hsquared_fit` has no variance-component estimates to plot.")
    est = _ap_num(_ap_get(vc, :estimate))
    comp = _ap_text(_ap_get(vc, :component))
    n = length(est)
    se = get(r, :variance_component_se, nothing)
    has_se = _ap_has(se, :component) && _ap_has(se, :se)
    lo = hi = fill(NaN, n)
    if has_se
        se_comp = _ap_text(_ap_get(se, :component))
        se_val = _ap_num(_ap_get(se, :se))
        se_v = Float64[(i = findfirst(==(c), se_comp); i === nothing ? NaN : se_val[i]) for c in comp]
        lo = est .- 1.96 .* se_v
        hi = est .+ 1.96 .* se_v
    end
    shown = filter(!isnan, vcat(est, lo, hi, 0.0))
    return (type = "variance", data = (component = comp, estimate = est, lo = lo, hi = hi), has_se = has_se,
        ylim = (minimum(shown), maximum(shown)),
        title = has_se ? "Variance components (experimental +/- 1.96 SE; not coverage-calibrated; asymptotic REML)" :
                         "Variance components",
        xlabel = "", ylabel = "variance")
end

function _plot_residuals(fit::HSquaredFit)
    p = get(fit.result, :predictions, nothing)
    fitted = _ap_has(p, Symbol(".fitted")) ? _ap_get(p, Symbol(".fitted")) : nothing
    y = _fit_field(fit.payload, :y)
    (fitted === nothing || y === nothing || length(fitted) != length(y)) &&
        _ap_stop("This `hsquared_fit` has no fitted values and response to plot residuals from.")
    f = _ap_num(fitted)
    return (type = "residuals", data = (fitted = f, residual = _ap_num(y) .- f),
        title = "Residuals vs fitted", xlabel = "fitted", ylabel = "residual")
end

# ---- drawing --------------------------------------------------------------------------------------

"""
    autoplot(fit::HSquaredFit; type = "variance", kwargs...)
    autoplot(scan::HSGwas; type = "manhattan")

Draw what R's `autoplot()` draws, with Makie. Experimental. The types, options, refusals,
warnings and caveats are those of [`autoplot_data`](@ref), which holds the plotted data; the
caveat is printed as the subtitle of the figure.

Drawing needs a Makie backend and AlgebraOfGraphics:

```julia
using CairoMakie, AlgebraOfGraphics
autoplot(fit)
autoplot(fit; type = "breeding_values")
```

Without them, this stops and says what to load. R's `theme_hsquared()` and
`hs_recovery_forest()` are not part of this package.
"""
function autoplot(x::Union{HSquaredFit,HSGwas}; kwargs...)
    Base.get_extension(HSquared, :HSquaredMakieExt) === nothing && throw(HSquaredError(:error,
        "`autoplot()` draws with Makie. Load a Makie backend and AlgebraOfGraphics first, " *
        "for example `using CairoMakie, AlgebraOfGraphics`. `autoplot_data()` returns the plotted data without them."))
    return _draw_autoplot(autoplot_data(x; kwargs...))
end

autoplot(x::Union{HSquaredFit,HSGwas}, type; kwargs...) = autoplot(x; type, kwargs...)

# The Makie extension adds the method for a plot-data named tuple.
function _draw_autoplot end
