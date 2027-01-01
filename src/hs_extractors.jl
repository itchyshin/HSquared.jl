# Extractors for `HSquaredFit`: Julia methods for every R function and S3 method
# that takes an `hsquared_fit` (R/extractors.R, R/fit-object.R, R/evolvability.R).
#
# R's code is the authority, not its docs. Each function reads `fit.result` (and the
# payload where R does) and nothing else; none refits. Where R stops, Julia stops
# with an `HSquaredError` whose first sentence is R's. Where R warns, Julia `@warn`s.

import StatsAPI
import StatsAPI: coef, confint, dof, fitted, loglikelihood, aic, bic, nobs, predict, residuals, vcov
import StatsAPI: aicc, deviance, dof_residual, isfitted, islinear, modelmatrix, response

export sdest, varest, isreml, isconverged, VarCorr, hs_formula

# R names that exist in the engine already get new methods; the rest are created here.
for f in (:repeatability, :permanent_effects, :common_env_effects, :maternal_effects,
    :common_env_proportion, :maternal_proportion, :common_env_proportion_interval,
    :maternal_proportion_interval, :covariance_standard_errors, :residual_covariance,
    :residual_correlation, :G_matrix, :R_matrix, :gamma_matrix, :metafounder_groups,
    :metafounder_effects, :specific_variance, :latent_breeding_values, :eigen_G,
    :lod_scores, :fixef, :ranef, :rr_covariance, :random_coefficients,
    :direct_heritability, :direct_variance, :partner_variance,
    :direct_maternal_covariance, :total_heritability, :profile, :anova)
    @eval function $f end
end

_fit_stop(parts...) = throw(HSquaredError(:error, join(string.(parts))))
_warn(parts...) = @warn join(string.(parts))

# ---------------------------------------------------------------------------
# Shared helpers (R: fit-object.R)
# ---------------------------------------------------------------------------

function _result_sibling(name::Symbol)
    name in (:qtl_table, :gwas_table, :eqtl_table, :lod_scores) ?
    " Use `gwas(fit, markers)` for a marker scan, then `gwas_table(scan)` or `lod_scores(scan)` on the returned `hs_gwas` object." : ""
end

function _skipped_hint(fit::HSquaredFit, name::Symbol)
    name in (:prediction_error_variance, :reliability) &&
        _fit_field(fit.result, :diagnostics, :skip_pev_reliability) === true ?
    " This fit used `skip_pev_reliability = true`; refit without it to get prediction error variances and reliability." : ""
end

function _fit_result(fit::HSquaredFit, name::Symbol, label::AbstractString)
    value = get(fit.result, name, nothing)
    value === nothing && _fit_stop("This `hsquared_fit` object (target = \"", _target_label(fit),
        "\") does not contain ", label, ". The current result payload did not provide this field.",
        _result_sibling(name), _skipped_hint(fit, name))
    value
end

_not_converged(fit::HSquaredFit) = get(fit.result, :converged, nothing) === false ||
    _fit_field(fit.result, :diagnostics, :optimizer_status) == "not_converged"

function _gen_corr_boundary(fit::HSquaredFit; tol = 1e-6)
    _target_label(fit) == "multivariate" || return nothing
    r = get(fit.result, :genetic_correlation, nothing)
    (r isa AbstractMatrix && eltype(r) <: Real && size(r, 1) >= 2 && size(r, 1) == size(r, 2) &&
     all(isfinite, r)) || return nothing
    any(abs(r[i, j]) >= 1 - tol for i in axes(r, 1), j in axes(r, 2) if i != j)
end

# Boundary class of the variance components: "zero", "negative", false (interior) or
# nothing when the layout has no single primary component.
function _boundary_class(fit::HSquaredFit; tol = 1e-4)
    vc = get(fit.result, :variance_components, nothing)
    vc isa HSTable && haskey(vc, :estimate) && haskey(vc, :component) || return nothing
    est = vc.estimate
    comp = vc.component
    count(c -> c in ("animal", "genomic", "single_step", "metafounder"), comp) == 1 || return nothing
    all(v -> v !== missing && isfinite(v), est) || return nothing
    minimum(est) < 0 && return "negative"
    total = sum(est)
    total <= 0 && return nothing
    minimum(est ./ total) <= tol ? "zero" : false
end
function _boundary_flag(fit::HSquaredFit; tol = 1e-4)
    cls = _boundary_class(fit; tol)
    cls === nothing ? nothing : cls in ("zero", "negative")
end
function _boundary_condition_label(cls)
    cls === nothing || cls === false ? nothing :
    cls == "zero" ? "at/near zero (clean boundary)" :
    cls == "negative" ? "negative (inadmissible variance)" : nothing
end
function _search_boundary_flag(fit::HSquaredFit)
    b = get(fit.result, :boundary, nothing)
    b isa Bool ? b : nothing
end
function _search_boundary_condition_label(flag)
    flag === nothing && return nothing
    flag ? "single-variance search stopped on the rail of the log-scale bracket log(initial\$sigma_a2) +/- 6, or (with restart_check = TRUE) the two starts disagreed; either way the estimate is a function of the search, not the data (HSquared.jl#327)" : "interior"
end

# Warn (and still return the number) when the fit is not an ordinary interior estimate.
function _warn_if_unusable(fit::HSquaredFit; what = "heritability")
    nc = _not_converged(fit)
    boundary = _boundary_flag(fit) === true
    !nc && !boundary && return false
    if !nc
        _warn("This `hsquared_fit` object is at a variance-component boundary. The ", what,
            " number is not reportable as an ordinary interior estimate, but the engine number is ",
            "returned for inspection. Inspect `fit_diagnostics(fit)` before reading any number.")
        return true
    end
    extra = boundary ?
        " A variance component is also at or near a boundary, so a near-zero value is a failed-fit artefact, not evidence that heritability is zero." :
        " A near-zero value is not evidence that heritability is zero."
    iters = _fit_field(fit.result, :diagnostics, :iterations)
    remedy = _target_label(fit) == "multivariate" && iters isa Real && isfinite(iters) ?
        string(" The optimizer used ", Int(iters), " iterations. If that is its iteration limit (the default is 2000), ",
            "it stopped at the limit before the fit finished. Raise the limit and refit by setting ",
            "`iterations` in your existing `engine_control` to a larger value than your current limit ",
            "(for example `iterations = 10000`) and keeping its other entries (such as `target`, ",
            "`genetic_structure`, `rank` and `julia_project`), because dropping them changes the ",
            "model; a larger limit can take several times as long.") : ""
    _warn("This `hsquared_fit` object did not converge. The ", what,
        " number is not an estimate; do not report it.", extra, remedy,
        " Inspect `fit_diagnostics(fit)` before reading any number.")
    true
end

_is_genomic(fit) = _target(fit) == "genomic"
_is_multivariate(fit) = _target(fit) == "multivariate" || _fit_field(fit.payload, :Y) !== nothing
_is_random_regression(fit) = _target(fit) == "random_regression" ||
    get(fit.result, :coefficient_covariance, nothing) !== nothing
_is_direct_maternal(fit) = _target(fit) == "direct_maternal" ||
    (get(fit.result, :direct_variance, nothing) !== nothing &&
     get(fit.result, :partner_variance, nothing) !== nothing)

_reject_dots(kwargs, fn) = isempty(kwargs) || _fit_stop(fn, " does not accept ",
    join(("`$k`" for k in keys(kwargs)), ", "), " in `...`. Those arguments would be ignored.")

# ---------------------------------------------------------------------------
# Model specification and data
# ---------------------------------------------------------------------------

isfitted(fit::HSquaredFit) = !isempty(fit.result)

"""Whether the engine explicitly reported convergence."""
isconverged(fit::HSquaredFit) = get(fit.result, :converged, false) === true

function islinear(fit::HSquaredFit)
    family = _fit_field(fit.spec, :family)
    string(_or(_fit_field(family, :family), family)) == "gaussian"
end

"""Whether the fit used REML, giving the engine's recorded method precedence."""
function isreml(fit::HSquaredFit)
    method = _fit_field(fit.result, :diagnostics, :method)
    if method === nothing
        reml = _fit_field(fit.spec, :REML)
        reml isa Bool && return reml
        method = _fit_field(fit.spec, :method)
    end
    string(method) in ("REML", "AI-REML", "SNP-BLUP-REML")
end

"""The original formula. The frontend stores it separately from the fitted specification."""
hs_formula(fit::HSquaredFit) = _or(_fit_field(fit.spec, :formula), fit.formula)

function response(fit::HSquaredFit)
    y = _or(_fit_field(fit.payload, :Y), _fit_field(fit.payload, :y))
    y === nothing && _fit_stop("The fit payload does not contain a response (`y` or `Y`).")
    y
end

function modelmatrix(fit::HSquaredFit)
    X = _fit_field(fit.payload, :X)
    X === nothing && _fit_stop("The fit payload does not contain a fixed-effect design matrix (`X`).")
    X
end

# ---------------------------------------------------------------------------
# Variance components, heritability, breeding values
# ---------------------------------------------------------------------------

"""
    variance_components(fit::HSquaredFit)

Variance components table (`component`, `estimate`). Warns when the fit did not
converge or sits at a variance-component boundary, and still returns the table.

    variance_components(fit)
"""
function variance_components(fit::HSquaredFit)
    _warn_if_unusable(fit; what = "variance-component")
    _fit_result(fit, :variance_components, "variance components")
end

"""Residual variance of a converged univariate Gaussian fit."""
function varest(fit::HSquaredFit)
    _is_multivariate(fit) && _fit_stop("A multivariate fit has no single residual variance. Use `R_matrix(fit)`.")
    islinear(fit) || _fit_stop("Residual variance requires a Gaussian fit.")
    isconverged(fit) && !_not_converged(fit) || _fit_stop("Residual variance requires a converged fit.")
    vc = _fit_result(fit, :variance_components, "variance components with a residual variance")
    hasproperty(vc, :component) && hasproperty(vc, :estimate) ||
        _fit_stop("The variance components do not contain a residual variance.")
    rows = findall(==("residual"), vc.component)
    length(rows) == 1 || _fit_stop("Expected one residual variance in the variance components.")
    ve = vc.estimate[only(rows)]
    ve isa Real && isfinite(ve) && ve >= 0 ||
        _fit_stop("The residual variance must be finite and nonnegative.")
    ve
end

"""Residual standard deviation of a converged univariate Gaussian fit."""
sdest(fit::HSquaredFit) = sqrt(varest(fit))

"""
    VarCorr(fit::HSquaredFit)

Variance components and standard deviations, retaining trait labels when present.
Omit covariance rows and floor estimates at zero only when computing standard deviations.
"""
function VarCorr(fit::HSquaredFit)
    vc = variance_components(fit)
    keep = vc.component .!= "covariance"
    cols = Pair{Symbol,AbstractVector}[(k == :estimate ? :variance : k) => v[keep] for (k, v) in _cols(vc)]
    push!(cols, :sd => sqrt.(max.(vc.estimate[keep], 0)))
    HSTable(cols)
end

_vc_value(vc, name) = Float64.(collect(vc.estimate[vc.component .== name]))

# Willham direct-maternal quantities (sigma_ad, sigma_am, sigma_dm, sigma_e2, sigma_P).
function _willham(fit)
    vc = fit.result[:variance_components]
    ad, am, dm, e2 = (_vc_value(vc, n) for n in ("direct", "maternal", "covariance", "residual"))
    P = ad .+ am .+ dm .+ e2
    (; ad, am, dm, e2, P)
end

_h2_total_willham(w) = only(w.P) > 0 ? only((w.ad .+ 1.5 .* w.dm .+ 0.5 .* w.am) ./ w.P) : NaN

"""
    heritability(fit::HSquaredFit)

Heritability table as R reports it. For non-Gaussian fits the table has one row per
scale (`h2_latent`, `h2_observation`, `h2_liability`); do not read an
observation-scale row as the latent heritability. Direct-maternal fits return the
labelled triple plus `r_am` with a warning; random-regression and genetic GLLVM fits
stop.

    heritability(fit)
"""
function heritability(fit::HSquaredFit)
    _target(fit) == "genetic_gllvm" && _fit_stop("Heritability is not defined by this genetic GLLVM route. G and trait genetic conditional modes are on the link scale; no response-scale heritability is supplied.")
    _warn_if_unusable(fit)
    if _is_direct_maternal(fit)
        w = _willham(fit)
        P = only(w.P)
        h2d = P > 0 ? only(w.ad) / P : missing
        m2 = P > 0 ? only(w.am) / P : missing
        h2T = P > 0 ? _h2_total_willham(w) : missing
        gc = fit.result[:genetic_correlation]
        ram = Float64(first(gc.estimate))
        out = HSTable(:component => ["h2_direct", "m2_maternal", "h2_total_willham", "r_am"],
            :estimate => Union{Missing,Float64}[h2d, m2, h2T, ram];
            attrs = Dict{Symbol,Any}(:interpretation => join(["Direct-maternal correlated model (target = \"direct_maternal\"):",
                "heritability() returns the labelled triple (Willham 1963, 1972).",
                "h2_direct = sigma_ad / sigma^2_P (direct narrow-sense heritability);",
                "m2_maternal = sigma_am / sigma^2_P (maternal variance ratio, NOT a",
                "heritability); h2_total_willham = (sigma_ad + 1.5*sigma_dm +",
                "0.5*sigma_am) / sigma^2_P (Willham total heritability - PREDICTS",
                "RESPONSE TO MASS SELECTION; can be LOWER than h2_direct when r_am < 0);",
                "r_am = genetic correlation between direct and maternal effects.",
                "sigma^2_P = sigma_ad + sigma_am + sigma_dm + sigma_e2 (Willham 1972).",
                "h2 is denominator-dependent under maternal effects; compare",
                "(co)variance components rather than h2 across software.",
                "Use direct_heritability() or total_heritability() for targeted accessors."], " ")))
        _warn("`heritability()` on a `direct_maternal` fit returns the labelled triple (h2_direct, ",
            "m2_maternal, h2_total_willham, r_am; Willham 1963, 1972). h2_total_willham < h2_direct is ",
            "expected when r_am < 0. Use `direct_heritability()` or `total_heritability()` to suppress ",
            "this warning.")
        return out
    end
    _is_random_regression(fit) && _fit_stop("`heritability()` is not defined for the opt-in random-regression ",
        "(reaction-norm) model (`target = \"random_regression\"`), where heritability is a TRAJECTORY ",
        "h2(t) over the covariate rather than a scalar. Use `rr_heritability()` for the h2(t) curve, and ",
        "`rr_genetic_variance()` / `rr_correlation()` / `rr_eigenfunctions()` for the other ",
        "reaction-norm trajectories.")
    _fit_result(fit, :heritability, "heritability estimates")
end

"""
    breeding_values(fit::HSquaredFit)

Predicted breeding values (`id`, `value`). `EBV` and `BLUP` are aliases.

    breeding_values(fit)
"""
function breeding_values(fit::HSquaredFit)
    _warn_if_unusable(fit; what = "breeding-value")
    _fit_result(fit, :breeding_values, "breeding values")
end
EBV(fit::HSquaredFit) = breeding_values(fit)
BLUP(fit::HSquaredFit) = breeding_values(fit)

prediction_error_variance(fit::HSquaredFit) =
    _fit_result(fit, :prediction_error_variance, "prediction error variances")
reliability(fit::HSquaredFit) = _fit_result(fit, :reliability, "reliability estimates")

"""
    accuracy(fit::HSquaredFit)

Square root of reliability. Stops when a reliability value is missing or outside
[0, 1] instead of clipping it.

    accuracy(fit)
"""
function accuracy(fit::HSquaredFit)
    _warn_if_unusable(fit; what = "accuracy")
    rel = reliability(fit)
    rel isa HSTable && haskey(rel, :value) || _fit_stop("Reliability results must be a data frame with a `value` column to compute accuracy.")
    v = rel.value
    (any(x -> ismissing(x) || isnan(x), v) || any(<(0), v) || any(>(1), v)) &&
        _fit_stop("Reliability values must be between 0 and 1 to compute accuracy.")
    cols = Pair{Symbol,AbstractVector}[k => (k === :value ? sqrt.(x) : x) for (k, x) in rel.columns]
    HSTable(cols; rownames = rel.rownames, attrs = rel.attrs)
end

repeatability(fit::HSquaredFit) = (_warn_if_unusable(fit; what = "repeatability");
    _fit_result(fit, :repeatability, "repeatability estimates"))
permanent_effects(fit::HSquaredFit) = _fit_result(fit, :permanent_effects, "permanent-environment effects")
common_env_effects(fit::HSquaredFit) = _fit_result(fit, :common_env_effects, "common-environment effects")
maternal_effects(fit::HSquaredFit) = _fit_result(fit, :maternal_effects, "maternal genetic effects")

function _two_effect_fence(kind::Symbol)
    label = kind === :common_env ? "common-environment" : "maternal (dam) genetic"
    string("This is a variance ratio: the proportion of phenotypic variance attributable to the ", label,
        " effect (c2/m2), NOT a heritability. In the same fit heritability() reports narrow-sense ",
        "h2 = sigma_a2 / (sigma_a2 + sigma_2 + sigma_e2) WITHIN this two-effect model. At a ",
        "variance-component boundary (sigma -> 0) the ratio is flagged and its interval is NA, ",
        "not a spuriously tight CI.")
end

function _with_attr(t::HSTable, k::Symbol, v)
    attrs = copy(t.attrs)
    attrs[k] = v
    HSTable(t.columns; rownames = t.rownames, attrs)
end

common_env_proportion(fit::HSquaredFit) = _with_attr(
    _fit_result(fit, :common_env_proportion, "a common-environment variance ratio (c2)"),
    :interpretation, _two_effect_fence(:common_env))
maternal_proportion(fit::HSquaredFit) = _with_attr(
    _fit_result(fit, :maternal_proportion, "a maternal variance ratio (m2)"),
    :interpretation, _two_effect_fence(:maternal))

# ---------------------------------------------------------------------------
# Multivariate covariance, G-matrix geometry
# ---------------------------------------------------------------------------

genetic_covariance(fit::HSquaredFit) = _fit_result(fit, :genetic_covariance, "genetic covariance matrix")
G_matrix(fit::HSquaredFit) = genetic_covariance(fit)
residual_covariance(fit::HSquaredFit) = _fit_result(fit, :residual_covariance, "residual covariance matrix")
R_matrix(fit::HSquaredFit) = residual_covariance(fit)
residual_correlation(fit::HSquaredFit) = _fit_result(fit, :residual_correlation, "residual correlation matrix")

function genetic_correlation(fit::HSquaredFit)
    out = _fit_result(fit, :genetic_correlation, "genetic correlation matrix")
    if _is_direct_maternal(fit) && out isa HSTable
        r = first(out.estimate)
        if r !== missing && abs(r) >= 0.99
            _warn("The direct-maternal genetic correlation (r_am = ", _r_signif(r, 4),
                ") is at or near the boundary |r_am| = 1. This may indicate a poorly identified G_dm ",
                "(shallow pedigree, few offspring per dam, or collinear Zd/Zm columns). Inspect ",
                "`converged` via `fit_diagnostics()` and check the pedigree structure before ",
                "interpreting this estimate.")
        end
    end
    out
end
# R's `round(x, 4)` as pasted into a message.
_r_signif(x, d) = replace(string(round(Float64(x); digits = d)), r"\.0$" => "")

function gamma_matrix(fit::HSquaredFit)
    g = _fit_field(fit.payload, :Gamma)
    g === nothing && _fit_stop("This `hsquared_fit` object does not contain a supplied metafounder `Gamma` matrix. Use it only for opt-in metafounder or `H^Gamma` fits.")
    m = Matrix{Float64}(g)
    labels = _fit_field(fit.payload, :gamma_labels)
    if labels !== nothing
        labels = labels isa AbstractString ? [labels] : collect(labels)
        length(labels) == size(m, 1) == size(m, 2) && return HSMatrix(m, labels, labels)
    end
    g isa HSMatrix ? HSMatrix(m, g.rownames, g.colnames) : HSMatrix(m, nothing, nothing)
end

function metafounder_groups(fit::HSquaredFit)
    group_of = _fit_field(fit.payload, :group_of)
    group_of === nothing && _fit_stop("This `hsquared_fit` object does not contain supplied metafounder group assignments. Use it only for opt-in metafounder or `H^Gamma` fits.")
    ids = _fit_field(fit.payload, :ids)
    ids === nothing && group_of isa HSNamed && (ids = group_of.names)
    g = String.(group_of isa HSNamed ? group_of.values : group_of isa AbstractString ? [group_of] : collect(group_of))
    ids === nothing || length(ids isa AbstractString ? [ids] : ids) == length(g) ||
        _fit_stop("This `hsquared_fit` object has malformed metafounder group metadata; the ID and group vectors do not align.")
    ids === nothing && _fit_stop("This `hsquared_fit` object has malformed metafounder group metadata; the ID and group vectors do not align.")
    ids = ids isa AbstractString ? [ids] : collect(ids)
    HSTable(:id => String.(ids),
        :metafounder_group => Union{Missing,String}[isempty(x) ? missing : x for x in g],
        :is_metafounder => [!isempty(x) for x in g])
end

metafounder_effects(fit::HSquaredFit) = _fit_stop("`metafounder_effects()` is reserved but not implemented. Current ",
    "experimental metafounder and `H^Gamma` fits expose supplied provenance through `gamma_matrix()` and ",
    "`metafounder_groups()` only; the engine does not yet return explicit metafounder solutions for this extractor.")

function _factor_g_planned(name, quantity, effect, rotate = nothing)
    effect == "animal" || _fit_stop("`", name, "()` currently reserves only `effect = \"animal\"`; other effects are planned, not implemented.")
    rotate === nothing || _fit_stop("`", name, "()` rotation controls are planned, not implemented. Loading axes need a validated rotation or constraint policy before interpretation.")
    name == "specific_variance" && _fit_stop("`", name, "()` for ", quantity,
        " requires a fitted rank-one `factor_analytic` G object with reported `Psi`; it is unavailable for this fit. Loadings remain unreported.")
    _fit_stop("`", name, "()` for ", quantity, " is planned, not implemented for `hsquared_fit` objects. Current ",
        "multivariate fits report invariant `genetic_covariance()` and `genetic_correlation()`; loading axes ",
        "remain rotation-nonunique until validated.")
end

genetic_loadings(fit::HSquaredFit; effect = "animal", rotate = nothing) =
    _factor_g_planned("genetic_loadings", "factor-analytic G-matrix loadings", effect, rotate)
latent_breeding_values(fit::HSquaredFit; effect = "animal") =
    _factor_g_planned("latent_breeding_values", "latent breeding values from a factor-analytic G matrix", effect)
function specific_variance(fit::HSquaredFit; effect = "animal")
    effect == "animal" || _fit_stop("`specific_variance()` currently supports only `effect = \"animal\"`.")
    if get(fit.result, :genetic_structure, nothing) == "factor_analytic" &&
       get(fit.result, :genetic_uniqueness, nothing) !== nothing
        return fit.result[:genetic_uniqueness]
    end
    _factor_g_planned("specific_variance", "factor-analytic G-matrix uniqueness / specific variance", effect)
end

# R's all.equal() for numbers: the mean difference over the unequal entries, relative to their mean size.
function _r_all_equal(a, b, tolerance)
    unequal = a .!= b
    any(unequal) || return true
    difference = sum(abs, (a .- b)[unequal]) / count(unequal)
    scale = sum(abs, a[unequal]) / count(unequal)
    return (scale > tolerance ? difference / scale : difference) <= tolerance
end

# G of a multivariate fit, checked symmetric and positive semidefinite (or definite).
function _fit_genetic_G(fit::HSquaredFit; require_pd = false)
    G0 = get(fit.result, :genetic_covariance, nothing)
    G0 === nothing && _fit_stop("G-matrix geometry requires a multivariate fit that reports a `genetic_covariance()` ",
        "matrix -- a `cbind(trait1, trait2, ...)` response with `animal(1 | id, pedigree = ped)`.")
    size(G0, 1) == size(G0, 2) || _fit_stop("The genetic covariance matrix must be square.")
    all(x -> !ismissing(x) && isfinite(x), G0) || _fit_stop("The genetic covariance matrix must be finite.")
    G = Matrix{Float64}(G0)
    gscale = max(1.0, maximum(abs, G))
    _r_all_equal(G, G', 1e-8 * gscale) || _fit_stop("The genetic covariance matrix must be symmetric.")
    G = (G .+ G') ./ 2
    ev = eigvals(Symmetric(G))
    escale = max(1.0, maximum(abs, ev))
    minimum(ev) < -1e-8 * escale && _fit_stop("The genetic covariance matrix must be positive semidefinite.")
    require_pd && minimum(ev) <= 1e-10 * escale && _fit_stop("This metric requires a positive-definite genetic covariance matrix ",
        "(it inverts G); a singular / reduced-rank G has no conditional evolvability or autonomy.")
    G
end

# R's is.numeric(): numbers (missing allowed), but not logical values.
_is_numeric_direction(d) = d isa AbstractVector && nonmissingtype(eltype(d)) <: Real && !(nonmissingtype(eltype(d)) <: Bool)
_all_finite(d) = all(x -> !ismissing(x) && isfinite(x), d)

function _normalize_direction(direction, t)
    direction isa HSNamed && (direction = direction.values)
    (_is_numeric_direction(direction) && length(direction) == t) ||
        _fit_stop("`direction` must be a numeric vector with one entry per trait (length ", t, ").")
    _all_finite(direction) || _fit_stop("`direction` must contain only finite values.")
    scale = maximum(abs, direction)
    scale <= 0 && _fit_stop("`direction` must be a nonzero direction.")
    s = Float64.(direction) ./ scale
    s ./ sqrt(sum(abs2, s))
end

# Eigenvalues descending; each eigenvector's largest-magnitude entry made positive.
function _g_eigen(G)
    e = eigen(Symmetric(G))
    ord = sortperm(e.values; rev = true)
    values = e.values[ord]
    vectors = e.vectors[:, ord]
    for j in axes(vectors, 2)
        k = argmax(abs.(vectors[:, j]))
        vectors[k, j] < 0 && (vectors[:, j] .*= -1)
    end
    (; values, vectors)
end

eigen_G(fit::HSquaredFit) = (e = _g_eigen(_fit_genetic_G(fit)); HSList(:values => e.values, :vectors => e.vectors))

function evolvability(fit::HSquaredFit, direction)
    G = _fit_genetic_G(fit)
    b = _normalize_direction(direction, size(G, 1))
    max(0.0, b' * G * b)
end
function respondability(fit::HSquaredFit, direction)
    G = _fit_genetic_G(fit)
    b = _normalize_direction(direction, size(G, 1))
    sqrt(sum(abs2, G * b))
end
function conditional_evolvability(fit::HSquaredFit, direction)
    G = _fit_genetic_G(fit; require_pd = true)
    b = _normalize_direction(direction, size(G, 1))
    1 / (b' * (G \ b))
end
function autonomy(fit::HSquaredFit, direction)
    G = _fit_genetic_G(fit; require_pd = true)
    b = _normalize_direction(direction, size(G, 1))
    (1 / (b' * (G \ b))) / (b' * G * b)
end
function mean_evolvability(fit::HSquaredFit)
    G = _fit_genetic_G(fit)
    sum(diag(G)) / size(G, 1)
end
function g_max(fit::HSquaredFit)
    e = _g_eigen(_fit_genetic_G(fit))
    HSList(:eigenvalue => e.values[1], :eigenvector => e.vectors[:, 1])
end
function variance_along_gradient(fit::HSquaredFit, direction; normalize = true)
    G = _fit_genetic_G(fit)
    t = size(G, 1)
    if normalize === true                 # R: isTRUE(normalize)
        b = _normalize_direction(direction, t)
    else
        direction isa HSNamed && (direction = direction.values)
        (_is_numeric_direction(direction) && length(direction) == t && _all_finite(direction)) ||
            _fit_stop("`direction` must be a finite numeric vector with one entry per trait (length ", t, ").")
        b = Float64.(direction)
    end
    max(0.0, b' * G * b)
end

# ---------------------------------------------------------------------------
# Uncertainty extractors
# ---------------------------------------------------------------------------

function _stop_if_genomic_boundary(fit::HSquaredFit, what)
    status = _fit_field(fit.result, :genomic_boundary, :status)
    status isa AbstractString && status in ("boundary_lower", "boundary_upper") &&
        _fit_stop("`", what, "()` is not available for this genomic fit: the ratio is at a variance-component ",
            "boundary (", status, "), where the Wald standard error and logit-delta interval do not apply. ",
            "See `fit_diagnostics()` and `summary()` for the boundary classification.")
    nothing
end

# Add term / component / relationship_scale from the first heritability row.
function _label_genomic_ratio(fit::HSquaredFit, out::HSTable)
    h2 = get(fit.result, :heritability, nothing)
    (h2 isa HSTable && size(h2, 1) >= 1) || return out
    cols = copy(out.columns)
    for nm in (:term, :component, :relationship_scale)
        if haskey(h2, nm) && !any(c -> first(c) === nm, cols)
            push!(cols, nm => String[string(first(h2[nm]))])
        end
    end
    HSTable(cols; rownames = out.rownames, attrs = out.attrs)
end

function heritability_interval(fit::HSquaredFit; kwargs...)
    _reject_dots(kwargs, "`heritability_interval()`")
    _warn_if_unusable(fit; what = "heritability-interval")
    genomic = _is_genomic(fit)
    genomic && _stop_if_genomic_boundary(fit, "heritability_interval")
    out = _fit_result(fit, :heritability_interval, "an experimental heritability confidence interval")
    genomic ? _label_genomic_ratio(fit, out) : out
end

function variance_component_standard_errors(fit::HSquaredFit)
    _warn_if_unusable(fit; what = "variance-component standard-error")
    _fit_result(fit, :variance_component_se, "experimental variance-component standard errors")
end

function _heritability_se_frame(fit::HSquaredFit, se)
    if se isa HSTable
        (haskey(se, :term) && haskey(se, :se)) || _fit_stop("`heritability_se` on the fit must be a numeric or a data frame with columns `term` and `se`.")
        return HSTable(:term => String.(se.term), :se => Float64.(se.se))
    end
    term = "animal"
    h2 = get(fit.result, :heritability, nothing)
    if h2 isa HSTable && haskey(h2, :term) && size(h2, 1) >= 1
        term = size(h2, 1) == 1 ? string(h2.term[1]) : "animal" in h2.term ? "animal" : string(h2.term[1])
    end
    HSTable(:term => [term], :se => [Float64(se isa AbstractVector ? first(se) : se isa HSNamed ? first(se.values) : se)])
end

function heritability_standard_error(fit::HSquaredFit)
    _warn_if_unusable(fit; what = "heritability standard-error")
    genomic = _is_genomic(fit)
    genomic && _stop_if_genomic_boundary(fit, "heritability_standard_error")
    se = _fit_result(fit, :heritability_se, "an experimental heritability standard error")
    out = _heritability_se_frame(fit, se)
    genomic ? _label_genomic_ratio(fit, out) : out
end

function repeatability_interval(fit::HSquaredFit; kwargs...)
    _reject_dots(kwargs, "`repeatability_interval()`")
    _warn_if_unusable(fit; what = "repeatability-interval")
    _fit_result(fit, :repeatability_interval, "an experimental repeatability confidence interval")
end

function common_env_proportion_interval(fit::HSquaredFit; kwargs...)
    _reject_dots(kwargs, "`common_env_proportion_interval()`")
    _with_attr(_fit_result(fit, :common_env_proportion_interval, "an experimental common-environment variance-ratio interval"),
        :interpretation, _two_effect_fence(:common_env))
end
function maternal_proportion_interval(fit::HSquaredFit; kwargs...)
    _reject_dots(kwargs, "`maternal_proportion_interval()`")
    _with_attr(_fit_result(fit, :maternal_proportion_interval, "an experimental maternal variance-ratio interval"),
        :interpretation, _two_effect_fence(:maternal))
end

covariance_standard_errors(fit::HSquaredFit) =
    _fit_result(fit, :covariance_standard_errors, "experimental multivariate covariance standard errors")

"""
    covariance_structure_lrt(constrained::HSquaredFit, full::HSquaredFit)

Likelihood-ratio test of a constrained genetic covariance structure against the
unstructured one, on the same data. Refuses fits that did not converge, are not both
REML, or differ in data, fixed effects, pedigree or family.

    covariance_structure_lrt(fit_diagonal, fit_unstructured)
"""
function covariance_structure_lrt(constrained::HSquaredFit, full::HSquaredFit)
    (get(constrained.result, :converged, nothing) === true && get(full.result, :converged, nothing) === true) ||
        _fit_stop("`constrained` and `full` must both have converged before a covariance-structure LRT can be computed.")
    field(fit, nm) = (v = get(fit.result, nm, nothing);
        v === nothing && _fit_stop("This `hsquared_fit` does not carry `", nm, "`. The covariance-structure LRT needs ",
            "converged multivariate fits that report `loglik` and `n_genetic_params`."); v)
    (_fit_field(constrained.spec, :method) == "REML" && _fit_field(full.spec, :method) == "REML") ||
        _fit_stop("The covariance-structure LRT requires two REML fits.")
    Int(field(constrained, :nobs)) == Int(field(full, :nobs)) ||
        _fit_stop("`constrained` and `full` must use the same number of observations.")
    cp, fp = constrained.payload, full.payload
    (isequal(_fit_field(cp, :Y), _fit_field(fp, :Y)) &&
     isequal(_fit_field(cp, :metadata, :trait_names), _fit_field(fp, :metadata, :trait_names))) ||
        _fit_stop("`constrained` and `full` must use the same response data and traits.")
    (isequal(_fit_field(cp, :X), _fit_field(fp, :X)) &&
     isequal(_fit_field(cp, :metadata, :fixed_colnames), _fit_field(fp, :metadata, :fixed_colnames))) ||
        _fit_stop("`constrained` and `full` must use the same fixed-effect design.")
    isequal(_fit_field(cp, :pedigree), _fit_field(fp, :pedigree)) || _fit_stop("`constrained` and `full` must use the same pedigree.")
    isequal(_fit_field(constrained.spec, :family), _fit_field(full.spec, :family)) ||
        _fit_stop("`constrained` and `full` must use the same response family.")
    llc, llf = Float64(field(constrained, :loglik)), Float64(field(full, :loglik))
    npc, npf = Int(field(constrained, :n_genetic_params)), Int(field(full, :n_genetic_params))
    df = npf - npc
    df <= 0 && _fit_stop("`full` must have more genetic covariance parameters than `constrained` (df = ", df,
        "); call as `covariance_structure_lrt(constrained, full)`.")
    sc = get(constrained.result, :genetic_structure, missing)
    sf = get(full.result, :genetic_structure, missing)
    stat = 2 * (llf - llc)
    boundary = !(isequal(sc, "diagonal") && isequal(sf, "unstructured"))
    invalid = false
    if boundary
        _warn("The chi-square reference is not valid for this covariance-structure comparison because the ",
            "null is on a boundary; `pvalue` is `NA`.")
        invalid = true
    end
    if stat < 0
        _warn("The full fit has a lower log-likelihood than the constrained fit, giving a negative ",
            "likelihood-ratio statistic. Check convergence and model comparability; `pvalue` is `NA`.")
        invalid = true
    end
    HSTable(:statistic => [stat], :df => [df],
        :pvalue => Union{Missing,Float64}[invalid ? missing : _chisq_sf(stat, df)],
        :boundary => [boundary], :constrained => [sc], :full => [sf])
end

# ---------------------------------------------------------------------------
# Diagnostics
# ---------------------------------------------------------------------------

# One diagnostics cell as text (R's hs_diagnostic_value).
function _diagnostic_value(x)
    x === nothing && return missing
    x isa HSNamed && (x = x.values)
    x isa AbstractVector && isempty(x) && return missing
    x isa Bool && return x ? "TRUE" : "FALSE"
    x isa Missing && return "NA"
    if x isa AbstractVector{<:Union{Missing,Bool}}
        return join((v === missing ? "NA" : v ? "TRUE" : "FALSE" for v in x), ", ")
    elseif x isa Integer
        return string(x)
    elseif x isa AbstractVector{<:Union{Missing,Integer}}
        return join((v === missing ? "NA" : string(v) for v in x), ", ")
    elseif x isa Real
        return strip(only(r_format([x]; digits = 8)))
    elseif x isa AbstractVector{<:Union{Missing,Real}}
        return join(strip.(r_format(x; digits = 8)), ", ")
    elseif x isa AbstractString
        return String(x)
    elseif x isa AbstractVector{<:Union{Missing,AbstractString}}
        return join((v === missing ? "NA" : v for v in x), ", ")
    end
    "<list>"
end

"""
    fit_diagnostics(fit::HSquaredFit)

Diagnostics table (`metric`, `value`) built from the result, as R's
`fit_diagnostics()` does. It does not refit.

    fit_diagnostics(fit)
"""
function fit_diagnostics(fit::HSquaredFit)
    diag = get(fit.result, :diagnostics, nothing)
    diag === nothing && (diag = HSList())
    diag isa HSList || (diag = HSList(:diagnostics => diag))
    y = _fit_field(fit.payload, :y)
    nobs_v = get(fit.result, :nobs, nothing)
    nobs_v === nothing && y !== nothing && (nobs_v = length(y))
    flag = _boundary_flag(fit)
    sflag = _search_boundary_flag(fit)
    base = Pair{Symbol,Any}[
        :engine => fit.engine,
        :method => _or(_fit_field(fit.spec, :method), diag.method),
        :family => _fit_field(fit.spec, :family, :family),
        :target => _or(_or(_fit_field(fit.spec, :target), diag.target), "variance_components"),
        :converged => _or(get(fit.result, :converged, nothing), diag.converged),
        :optimizer_status => diag.optimizer_status,
        :iterations => diag.iterations,
        :loglik => get(fit.result, :loglik, nothing),
        :df => get(fit.result, :df, nothing),
        :nobs => nobs_v,
        :dense_validation_path => diag.dense_validation_path,
        :variance_components_source => diag.variance_components,
        :at_boundary => flag,
        :at_boundary_condition => _boundary_condition_label(_boundary_class(fit)),
        :search_boundary => sflag,
        :search_boundary_condition => _search_boundary_condition_label(sflag),
    ]
    reported = (:method, :target, :converged, :optimizer_status, :iterations, :dense_validation_path,
        :variance_components, :search_boundary, :search_boundary_condition)
    extras = Pair{Symbol,Any}[k => v for (k, v) in diag if !(k in reported)]
    for (i, (k, v)) in pairs(extras)
        if k === :fa_start_starts && v isa HSTable
            extras[i] = k => (size(v, 1) == 0 ? missing : join((string(v.name[j], "{valid=", _diagnostic_value(v.valid[j]),
                ", converged=", _diagnostic_value(v.converged[j]), ", iterations=", _diagnostic_value(v.iterations[j]),
                ", loglik=", _diagnostic_value(v.loglik[j]), ", minimum_uniqueness=", _diagnostic_value(v.minimum_uniqueness[j]),
                ", floor_distance=", _diagnostic_value(v.uniqueness_floor_distance[j]), "}") for j in 1:size(v, 1)), "; "))
        end
    end
    rows = filter(p -> last(p) !== nothing, vcat(base, extras))
    HSTable(:metric => String[string(first(p)) for p in rows],
        :value => Union{Missing,String}[_diagnostic_value(last(p)) for p in rows];
        rownames = String[string(first(p)) for p in rows],
        attrs = Dict{Symbol,Any}(:class => "hs_fit_diagnostics"))
end

# ---------------------------------------------------------------------------
# Marker extractors
# ---------------------------------------------------------------------------

marker_effects(fit::HSquaredFit) = _fit_result(fit, :marker_effects, "marker effects")
qtl_table(fit::HSquaredFit) = _fit_result(fit, :qtl_table, "QTL table")
gwas_table(fit::HSquaredFit) = _fit_result(fit, :gwas_table, "GWAS table")
eqtl_table(fit::HSquaredFit) = _fit_result(fit, :eqtl_table, "eQTL table")
lod_scores(fit::HSquaredFit) = _fit_result(fit, :lod_scores, "LOD scores")

function marker_variance_explained(fit::HSquaredFit)
    mve = get(fit.result, :marker_variance_explained, nothing)
    mve === nothing || return mve
    if _target(fit) == "snp_blup" && get(fit.result, :marker_effects, nothing) !== nothing &&
       _fit_field(fit.payload, :markers) !== nothing
        M = Matrix{Float64}(_fit_field(fit.payload, :markers))
        Z = _fit_field(fit.payload, :Z)
        Z === nothing || (M = Matrix{Float64}(Z * M))
        me = fit.result[:marker_effects]
        af = get(fit.result, :marker_allele_frequencies, nothing)
        (af isa AbstractVector && isempty(af)) && (af = nothing)
        return _fit_marker_variance_explained(me.effect, M, me.marker, af)
    end
    _fit_result(fit, :marker_variance_explained, "marker variance explained")
end

function _fit_marker_variance_explained(effects, markers::Matrix{Float64}, labels, af)
    effects = Float64.(effects isa Real ? [effects] : collect(effects))
    size(markers, 2) == length(effects) ||
        _fit_stop("Internal bridge error: marker effects and marker matrix columns are not aligned.")
    isempty(markers) && _fit_stop("Internal bridge error: marker matrix is empty.")
    (all(isfinite, effects) && all(isfinite, markers)) ||
        _fit_stop("Internal bridge error: marker variance explained requires finite marker effects and marker dosages.")
    if af !== nothing
        af = Float64.(af isa Real ? [af] : collect(af))
        (length(af) == size(markers, 2) && all(isfinite, af)) ||
            _fit_stop("Internal bridge error: allele frequencies must align with marker columns.")
        any(x -> x < 0 || x > 1, af) && _fit_stop("Internal bridge error: allele frequencies must lie in [0, 1].")
    end
    labels = labels isa AbstractString ? [labels] : collect(labels)
    length(labels) == length(effects) || (labels = string.(1:length(effects)))
    center = af === nothing ? vec(sum(markers; dims = 1)) ./ size(markers, 1) : 2 .* af
    centered = markers .- center'
    cmv = vec(sum(abs2, centered; dims = 1)) ./ size(markers, 1)
    contribution = cmv .* effects .^ 2
    total = sum(contribution)
    proportion = total > 0 ? contribution ./ total : fill(missing, length(contribution))
    HSTable(:marker => String.(labels), :effect => effects, :centered_marker_variance => cmv,
        :contribution => contribution, :proportion => proportion)
end

# ---------------------------------------------------------------------------
# Coefficients, likelihood, comparison
# ---------------------------------------------------------------------------

fixef(fit::HSquaredFit) = _fit_result(fit, :fixed_effects, "fixed-effect estimates")
coef(fit::HSquaredFit) = fixef(fit)
ranef(fit::HSquaredFit) = _fit_result(fit, :random_effects, "random-effect estimates")

# The log-likelihood as R's `logLik()` returns it, or R's refusal.
function _loglik_value(fit::HSquaredFit)
    _target(fit) == "genetic_gllvm" && _fit_stop("The genetic GLLVM Laplace objective integrates fixed effects under flat measure and is not ordinary non-Gaussian ML. Inspect fit_diagnostics(); logLik() and AIC() are unavailable.")
    get(fit.result, :converged, nothing) === false && _fit_stop("Log-likelihood is unavailable because this `hsquared_fit` object did not converge.")
    _fit_field(fit.result, :diagnostics, :loglik_stochastic) === true && _fit_stop("Log-likelihood is a stochastic approximation for this fit. Inspect fit_diagnostics(); logLik() and AIC() are unavailable.")
    Float64(_fit_result(fit, :loglik, "log-likelihood"))
end

"""
    loglikelihood(fit::HSquaredFit)

Log-likelihood (R's `logLik`). Stops for a fit that did not converge, a stochastic
likelihood, or the genetic GLLVM route. Use `dof(fit)` and `nobs(fit)` for R's
`df` and `nobs` attributes.

    loglikelihood(fit)
"""
loglikelihood(fit::HSquaredFit) = _loglik_value(fit)
const logLik = loglikelihood

"""
    dof(fit::HSquaredFit)

Number of estimated parameters (R's `attr(logLik(fit), "df")`); `missing` when the
result has none. Same refusals as `loglikelihood`.

    dof(fit)
"""
function dof(fit::HSquaredFit)
    _loglik_value(fit)
    _or(get(fit.result, :df, nothing), missing)
end

function dof_residual(fit::HSquaredFit)
    k = dof(fit)
    k === missing ? missing : nobs(fit) - k
end

deviance(fit::HSquaredFit) = -2.0 * loglikelihood(fit)

function nobs(fit::HSquaredFit)
    n = get(fit.result, :nobs, nothing)
    if n === nothing
        y = _fit_field(fit.payload, :y)
        y === nothing || (n = length(y))
    end
    n === nothing && _fit_stop("This `hsquared_fit` object does not contain number-of-observations metadata.")
    Int(n)
end

function _ic_table(fits, k_of, name)
    lls = [_loglik_value(f) for f in fits]
    for f in fits
        _fit_field(f.result, :diagnostics, :loglik_comparable_across_routes) === false &&
            _fit_stop(name, " is unavailable for this fit: its log-likelihood convention is not comparable across routes. ",
                "Inspect fit_diagnostics() for the constant and method.")
    end
    ref = fits[1]
    for f in fits[2:end]
        same = isequal(_fit_field(f.result, :diagnostics, :method), _fit_field(ref.result, :diagnostics, :method)) &&
               isequal(get(f.result, :marginal_method, nothing), get(ref.result, :marginal_method, nothing)) &&
               isequal(_fit_field(f.result, :diagnostics, :loglik_convention), _fit_field(ref.result, :diagnostics, :loglik_convention)) &&
               isequal(_fit_field(f.spec, :family), _fit_field(ref.spec, :family)) &&
               isequal(_fit_field(f.payload, :y), _fit_field(ref.payload, :y)) &&
               isequal(_fit_field(f.payload, :Y), _fit_field(ref.payload, :Y)) &&
               isequal(_fit_field(f.payload, :X), _fit_field(ref.payload, :X))
        same || _fit_stop(name, " comparison requires matching data, fixed-effect design, family, method, ",
            "marginal method, and likelihood convention.")
    end
    df = Union{Missing,Float64}[(d = get(f.result, :df, nothing); d === nothing ? missing : Float64(d)) for f in fits]
    value = [df[i] === missing ? missing : -2 * lls[i] + k_of(fits[i]) * df[i] for i in eachindex(fits)]
    (; lls, df, value)
end

"""
    AIC(fit, others...; k = 2)

Akaike criterion. One fit gives a number; several fits give a table (`df`, `AIC`)
with row names `model1`, `model2`, ... after the same comparability checks as R:
matching data, fixed-effect design, family, method, marginal method and
likelihood convention. `aic(fit)` is the single-fit form.

    AIC(fit_a, fit_b)
"""
function AIC(fit::HSquaredFit, others::HSquaredFit...; k::Real = 2)
    fits = HSquaredFit[fit, others...]
    r = _ic_table(fits, _ -> k, "AIC")
    length(fits) == 1 && return r.value[1]
    HSTable(:df => r.df, :AIC => r.value; rownames = ["model$i" for i in eachindex(fits)])
end
AIC(fit::HSquaredFit, others...; k = 2) = _fit_stop("AIC comparison through `hsquared_fit` requires every model to be an ",
    "`hsquared_fit` object with a checked likelihood convention.")
aic(fit::HSquaredFit; k::Real = 2) = AIC(fit; k)

"""Small-sample corrected AIC. Returns `Inf` when the correction has no positive denominator."""
function aicc(fit::HSquaredFit)
    k = dof(fit)
    k === missing && return missing
    a = aic(fit)
    n = nobs(fit)
    n <= k + 1 ? Inf : a + 2 * k * (k + 1) / (n - k - 1)
end

"""
    BIC(fit, others...)

Bayesian information criterion, `-2 logLik + log(nobs) df`. It applies the same
comparability checks as `AIC`. This is a recorded difference from R, whose `BIC()`
does not run them and lets some mismatched comparisons through; row names of the
multi-fit table are `model1`, `model2`, ... rather than the call's argument names.

    BIC(fit_a, fit_b)
"""
function BIC(fit::HSquaredFit, others::HSquaredFit...)
    fits = HSquaredFit[fit, others...]
    r = _ic_table(fits, f -> log(nobs(f)), "BIC")
    length(fits) == 1 && return r.value[1]
    HSTable(:df => r.df, :BIC => r.value; rownames = ["model$i" for i in eachindex(fits)])
end
bic(fit::HSquaredFit) = BIC(fit)

# ---------------------------------------------------------------------------
# Refused inference helpers
# ---------------------------------------------------------------------------

function _interval_sibling_hint(fit::HSquaredFit)
    r = fit.result
    if _is_genomic(fit)
        return get(r, :heritability_interval, nothing) !== nothing ?
               "Use the experimental `heritability_interval()` extractor for the genomic variance ratio on the `K_lambda` scale (not coverage-calibrated)." :
               "`heritability_interval()` is not available for genomic fits without an engine-returned ratio interval (for example at a genomic boundary). `variance_component_standard_errors()` is experimental and only present when the engine returned it."
    end
    _is_random_regression(fit) && return "On random-regression fits use `rr_heritability()` for the h2(t) trajectory; there is no scalar `heritability_interval()`."
    hi = get(r, :heritability_interval, nothing) !== nothing
    se = get(r, :variance_component_se, nothing) !== nothing
    hi && se && return "Use the experimental `heritability_interval()` and `variance_component_standard_errors()` extractors (not coverage-calibrated)."
    hi && return "Use the experimental `heritability_interval()` extractor (not coverage-calibrated)."
    se && return "Use the experimental `variance_component_standard_errors()` extractor (not coverage-calibrated)."
    "Experimental `heritability_interval()` and `variance_component_standard_errors()` exist when the engine returned those fields; they are not coverage-calibrated."
end

# Any further arguments get the same refusal, as in R.
confint(fit::HSquaredFit, args...; kwargs...) = _fit_stop("Validated confidence intervals for `hsquared_fit` quantities are not implemented. ",
    _interval_sibling_hint(fit), " Point estimates remain `variance_components()`, `heritability()`, and `fit_diagnostics()`.")
vcov(fit::HSquaredFit, args...; kwargs...) = _fit_stop("A validated estimator variance-covariance matrix is not implemented for `hsquared_fit` objects. ",
    _interval_sibling_hint(fit))
profile(fit::HSquaredFit, args...; kwargs...) = _fit_stop("Profile-likelihood intervals for `hsquared_fit` objects are planned, not implemented. ",
    "v0.1 reports point estimates and convergence diagnostics only.")
anova(fit::HSquaredFit, others...; kwargs...) = _fit_stop("Likelihood-ratio / ANOVA comparison for `hsquared_fit` objects is planned, not implemented. ",
    "v0.1 exposes `logLik()` and `AIC()` for converged fits, but does not yet validate LRT guidance.")

# ---------------------------------------------------------------------------
# Response-scale helpers: predict, fitted, residuals
# ---------------------------------------------------------------------------

struct _NoArg end
const _NOARG = _NoArg()

function _response_scale_checks(fit::HSquaredFit, newdata, kwargs, fn, what)
    (newdata === _NOARG && !haskey(kwargs, :newdata)) || _fit_stop("`newdata` is not supported; ", what, " are in-sample only.")
    _reject_dots(kwargs, string("`", fn, "()`"))
    _is_multivariate(fit) && _fit_stop("`", fn, "()` on the response scale is univariate-only in v0.1 and is not defined for ",
        "the multivariate model (a `cbind()` response), which fits multiple traits jointly. Use ",
        "`breeding_values()`, `genetic_covariance()`, and `residual_covariance()` for multivariate results.")
end

"""
    predict(fit::HSquaredFit)

In-sample predictions (a table with `.fitted`). `newdata` is refused, as in R, and
so is the multivariate model. `fitted` returns the fitted values and `residuals`
the response minus fitted.

    predict(fit)
"""
function predict(fit::HSquaredFit, newdata = _NOARG; kwargs...)
    _response_scale_checks(fit, newdata, kwargs, "predict", "predictions")
    _fit_result(fit, :predictions, "predictions")
end
function fitted(fit::HSquaredFit, newdata = _NOARG; kwargs...)
    _response_scale_checks(fit, newdata, kwargs, "fitted", "fitted values")
    p = predict(fit)
    p isa HSTable && haskey(p, Symbol(".fitted")) ? p[Symbol(".fitted")] : p
end
function residuals(fit::HSquaredFit, newdata = _NOARG; kwargs...)
    _response_scale_checks(fit, newdata, kwargs, "residuals", "residuals")
    y = _fit_field(fit.payload, :y)
    y === nothing && _fit_stop("This `hsquared_fit` object does not contain response values.")
    f = Float64.(fitted(fit))
    length(y) == length(f) || _fit_stop("Response and fitted values must have the same length to compute residuals.")
    Float64.(y) .- f
end

# ---------------------------------------------------------------------------
# Random regression (reaction norm)
# ---------------------------------------------------------------------------

function _require_random_regression(fit::HSquaredFit, name)
    _is_random_regression(fit) || _fit_stop("`", name, "()` requires a fit from the opt-in random-regression model ",
        "(`target = \"random_regression\"`), fitted with an `animal(rr(covariate, order = k) | id, pedigree = ped)` term.")
    nothing
end

function _rr_eval_points(fit::HSquaredFit, at, n)
    rr = get(fit.result, :random_regression, nothing)
    rr === nothing && _fit_stop("This random-regression `hsquared_fit` is missing its covariate standardization metadata.")
    lo, hi = Float64(rr.lower), Float64(rr.upper)
    std(a) = 2 .* (a .- lo) ./ (hi - lo) .- 1
    if at === nothing
        a = n == 1 ? [lo] : collect(range(lo, hi; length = n))
        return (; at = a, t = std(a), covariate = rr.covariate, order = Int(rr[:order]))
    end
    a = Float64.(at isa Real ? [at] : collect(at))
    (isempty(a) || any(!isfinite, a)) && _fit_stop("`at` must be finite covariate values.")
    t = std(a)
    bad = (t .< -1 - 1e-10) .| (t .> 1 + 1e-10)
    any(bad) && throw(HSquaredError(:hsquared_out_of_range,
        string("`at` must lie inside the fitted covariate range [", _r_num(lo), ", ", _r_num(hi),
            "] (covariate `", rr.covariate, "`); got ", join(_r_num.(a[bad]), ", "), ".")))
    (; at = a, t, covariate = rr.covariate, order = Int(rr[:order]))
end

function _rr_variance_values(K, t, order)
    phi = legendre_design(t, order)
    [max(0.0, (phi[i:i, :]*K*phi[i:i, :]')[1]) for i in eachindex(t)]
end

function rr_covariance(fit::HSquaredFit)
    _require_random_regression(fit, "rr_covariance")
    _fit_result(fit, :coefficient_covariance, "the random-regression coefficient genetic covariance matrix")
end
function random_coefficients(fit::HSquaredFit)
    _require_random_regression(fit, "random_coefficients")
    _fit_result(fit, :random_coefficients, "the predicted random-regression coefficients")
end
function rr_genetic_variance(fit::HSquaredFit; at = nothing, n::Integer = 25)
    _require_random_regression(fit, "rr_genetic_variance")
    K = Matrix{Float64}(rr_covariance(fit))
    p = _rr_eval_points(fit, at, n)
    HSTable(:covariate => p.at, :value => _rr_variance_values(K, p.t, p.order))
end
function rr_heritability(fit::HSquaredFit; at = nothing, n::Integer = 25)
    _require_random_regression(fit, "rr_heritability")
    K = Matrix{Float64}(rr_covariance(fit))
    se2 = _fit_result(fit, :residual_variance, "the random-regression residual variance")
    p = _rr_eval_points(fit, at, n)
    vg = _rr_variance_values(K, p.t, p.order)
    HSTable(:covariate => p.at, :value => vg ./ (vg .+ Float64(se2 isa AbstractVector ? first(se2) : se2)))
end
function rr_correlation(fit::HSquaredFit; at = nothing, n::Integer = 25)
    _require_random_regression(fit, "rr_correlation")
    K = Matrix{Float64}(rr_covariance(fit))
    p = _rr_eval_points(fit, at, n)
    phi = legendre_design(p.t, p.order)
    G = phi * K * phi'
    G = 0.5 .* (G .+ G')
    d = diag(G)
    any(<=(0), d) && _fit_stop("`rr_correlation()` is undefined: at least one covariate point has non-positive genetic ",
        "variance. Evaluate at points inside the genetic variance support, or inspect `rr_genetic_variance()`.")
    corr = G ./ sqrt.(d * d')
    nm = strip.(r_format(p.at))
    HSMatrix(corr, nm, nm)
end
function rr_eigenfunctions(fit::HSquaredFit; at = nothing, n::Integer = 25)
    _require_random_regression(fit, "rr_eigenfunctions")
    K = Matrix{Float64}(rr_covariance(fit))
    e = _g_eigen(K)
    p = _rr_eval_points(fit, at, n)
    phi = legendre_design(p.t, p.order)
    psi = phi * e.vectors
    total = sum(e.values)
    prop = total > 0 ? e.values ./ total : zeros(length(e.values))
    k = length(e.values)
    HSList(:covariate => p.at, :eigenvalues => e.values, :variance_explained => prop,
        :eigen_coefficients => e.vectors,
        :eigenfunctions => HSTable(:covariate => repeat(p.at, k), :axis => repeat(1:k; inner = length(p.at)),
            :value => vec(psi)))
end

# ---------------------------------------------------------------------------
# Direct-maternal extractors
# ---------------------------------------------------------------------------

function _require_direct_maternal(fit::HSquaredFit, name)
    _is_direct_maternal(fit) || _fit_stop("`", name, "()` requires a fit from the opt-in direct-maternal correlated model ",
        "(`target = \"direct_maternal\"`), fitted with `animal(1 | id, pedigree = ped) + maternal_genetic(1 | dam)`.")
    nothing
end
_as_numeric(x) = x === nothing ? Float64[] : x isa Real ? Float64(x) : Float64.(collect(x isa HSNamed ? x.values : x))

function direct_heritability(fit::HSquaredFit)
    _require_direct_maternal(fit, "direct_heritability")
    _with_attr(_fit_result(fit, :heritability, "direct heritability estimate"), :interpretation,
        join(["Direct narrow-sense heritability from the direct-maternal correlated",
            "model: h2_d = sigma_ad / sigma^2_P, where",
            "sigma^2_P = sigma_ad + sigma_am + sigma_dm + sigma_e2 = Var(y_i)",
            "(Willham 1963, 1972; coefficient 1 on sigma_dm because",
            "2*A[i,dam] = 2*(1/2) = 1 for a non-inbred base).",
            "h2 is denominator-dependent under maternal effects; hsquared defines",
            "sigma^2_P to include sigma_dm (Willham 1972). Compare (co)variance",
            "components rather than h2 values across software.",
            "A negative genetic correlation r_am is real and expected in many",
            "livestock traits. Use total_heritability() for Willham's selection-",
            "response h2_T, genetic_correlation() for r_am, and",
            "partner_variance() for sigma_am."], " "))
end
direct_variance(fit::HSquaredFit) = (_require_direct_maternal(fit, "direct_variance"); _as_numeric(get(fit.result, :direct_variance, nothing)))
partner_variance(fit::HSquaredFit) = (_require_direct_maternal(fit, "partner_variance"); _as_numeric(get(fit.result, :partner_variance, nothing)))
direct_maternal_covariance(fit::HSquaredFit) = (_require_direct_maternal(fit, "direct_maternal_covariance"); _as_numeric(get(fit.result, :covariance, nothing)))
function total_heritability(fit::HSquaredFit)
    _require_direct_maternal(fit, "total_heritability")
    h2T = _h2_total_willham(_willham(fit))
    HSTable(:term => ["total_willham"], :estimate => Union{Missing,Float64}[isnan(h2T) ? missing : h2T];
        attrs = Dict{Symbol,Any}(:interpretation => join(["Willham total (selection-response) heritability:",
            "h2_T = (sigma_ad + 1.5*sigma_dm + 0.5*sigma_am) / sigma^2_P",
            "(Willham 1963, 1972; coefficients 1, 1.5, 0.5 for direct,",
            "covariance, maternal terms). PREDICTS RESPONSE TO MASS SELECTION.",
            "h2_T CAN BE LOWER than direct h2_d when r_am < 0 (antagonistic",
            "direct-maternal covariance) - this is real and expected.",
            "sigma^2_P = sigma_ad + sigma_am + sigma_dm + sigma_e2 = Var(y_i).",
            "Do NOT confuse with 'total heritable variance' (coefficients 1, 2, 1)",
            "which is a different quantity. Use direct_heritability() for h2_d",
            "and genetic_correlation() for r_am."], " ")))
end
