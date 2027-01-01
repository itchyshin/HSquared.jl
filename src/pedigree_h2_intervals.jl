# Internal comparison for #523. Small dense pedigrees, one record per animal.
# These functions do not dispatch on fits or populate public inference rows.

function _ph2_design(X::AbstractMatrix, A::AbstractMatrix)
    n, p = size(X)
    0 < p < n || throw(ArgumentError("need fixed effects and residual degrees of freedom"))
    size(A) == (n, n) || throw(DimensionMismatch("one relationship row per record required"))
    X, A = Matrix{Float64}(X), Matrix{Float64}(A)
    all(isfinite, X) && rank(X) == p || throw(ArgumentError("X must have full column rank"))
    all(isfinite, A) && issymmetric(A) || throw(ArgumentError("A must be finite and symmetric"))
    tol = 32n * eps() * max(1, opnorm(A, Inf))
    amin = eigmin(Symmetric(A))
    amin >= -tol || throw(ArgumentError("A must be positive semidefinite"))

    # Orthogonal error contrasts K remove X. In this basis every candidate
    # covariance is diagonal, so the same decomposition serves all refits.
    F = qr(X)
    K = (F.Q * Matrix{Float64}(I, n, n))[:, p+1:end]
    λ, U = eigen(Symmetric(K' * A * K))
    return (; X, A, contrasts = K * U, λ = max.(λ, 0.0),
            logdetX = 2sum(log ∘ abs, diag(F.R)),
            singular = amin <= tol, unidentified = last(λ) - first(λ) <= tol)
end

function _ph2_response(d, y::AbstractVector)
    length(y) == size(d.X, 1) || throw(DimensionMismatch("length(y) must equal nrow(X)"))
    y = Vector{Float64}(y)
    z = d.contrasts' * y
    status = if !all(isfinite, y)
        :nonfinite_response
    elseif maximum(abs, z) <= 16 * length(y) * eps() * maximum(abs, y)
        :zero_total_variance
    elseif d.unidentified
        :unidentified_ratio
    else
        :ok
    end
    return (; y, z, status)
end

function _ph2_candidate(h)
    h isa Real && !(h isa Bool) && 0 <= h <= 1 ||
        throw(ArgumentError("h2 must be in [0, 1]"))
    return Float64(h)
end

# log|H| + log|X'H^-1 X| = log|K'HK| + log|X'X| for orthonormal K.
# q/df profiles the total variance exactly. The score locates interior maxima.
function _ph2_eval(d, r, h)
    q = logdet = trace = dq = 0.0
    for i in eachindex(d.λ)
        v = (1 - h) + h * d.λ[i]
        w = (d.λ[i] - 1) / v
        u = abs2(r.z[i]) / v
        q += u
        logdet += log(v)
        trace += w
        dq += u * w
    end
    df = length(r.z)
    total = q / df
    loglik = -0.5 * (d.logdetX + logdet + df * (1 + log(2π) + log(total)))
    return (; h2 = h, loglik, total, score = (dq / total - trace) / 2)
end

_ph2_failed(status, h = NaN) =
    (; h2 = h, status, loglik = NaN, total = NaN, score = NaN)

function _ph2_null(d, r, h)
    h == 1 && d.singular && return _ph2_failed(:singular_covariance, h)
    r.status == :ok || return _ph2_failed(r.status, h)
    pt = _ph2_eval(d, r, h)
    isfinite(pt.loglik) || return _ph2_failed(:numerical_failure, h)
    return (; pt..., status = :ok)
end

# Bracket each positive-to-negative score crossing on a fixed mesh. Compare
# the refined maxima with both faces, without nudging a boundary estimate.
function _ph2_fit(d, r)
    r.status == :ok || return _ph2_failed(r.status)
    steps = 64
    best = left = _ph2_eval(d, r, 0.0)
    # Probe the left limit only to detect a maximum on an inadmissible face.
    upper = d.singular ? 1 - eps() : 1.0
    for j in 1:steps
        h = j == steps ? upper : j / steps
        right = _ph2_eval(d, r, h)
        if left.score > 0 && right.score < 0
            lo, hi = left.h2, right.h2
            for _ in 1:48
                mid = (lo + hi) / 2
                if _ph2_eval(d, r, mid).score > 0
                    lo = mid
                else
                    hi = mid
                end
            end
            pt = _ph2_eval(d, r, (lo + hi) / 2)
            pt.loglik > best.loglik && (best = pt)
        end
        right.loglik > best.loglik && (best = right)
        left = right
    end
    d.singular && best.h2 == upper && return _ph2_failed(:singular_covariance, 1.0)
    isfinite(best.loglik) || return _ph2_failed(:numerical_failure)
    return (; best..., status = :ok)
end

_ph2_shape(d, h) = Symmetric(h * d.A + (1 - h) * I)

function _ph2_parameters(d, r, pt)
    h = pt.h2
    beta = if pt.status == :ok
        # P*y in the contrast basis, then X*beta = y - H*P*y.
        py = d.contrasts * (r.z ./ ((1 - h) .+ h .* d.λ))
        d.X \ (r.y - _ph2_shape(d, h) * py)
    else
        fill(NaN, size(d.X, 2))
    end
    return (; pt..., beta, va = h * pt.total, ve = (1 - h) * pt.total)
end

"""
    HSquared.pedigree_h2_profile(y, X, A, h2 = nothing)

Profile Gaussian REML for VA/(VA+VE) at a fixed candidate, or maximize over
[0,1] when omitted. A is the unscaled numerator relationship matrix in record
order. The log likelihood includes the Gaussian constant and GLS determinant.
Only results with status :ok are usable. An identity covariance on the error
contrast space cannot distinguish the components, even if A differs from I.
"""
function pedigree_h2_profile(y, X, A, h2 = nothing)
    d = _ph2_design(X, A)
    r = _ph2_response(d, y)
    pt = isnothing(h2) ? _ph2_fit(d, r) : _ph2_null(d, r, _ph2_candidate(h2))
    return _ph2_parameters(d, r, pt)
end

"""Twelve records in hsquared #410 order. Unknown parents are coded as zero."""
function pedigree_h2_fixture(; unrelated::Bool = false)
    id = collect(1:12)
    sire = unrelated ? zeros(Int, 12) : repeat([0, 1, 3]; inner = 4)
    dam = unrelated ? zeros(Int, 12) : repeat([0, 2, 4]; inner = 4)
    A = additive_relationship(Pedigree(id, sire, dam, id))
    sex = repeat(["M", "F"], 6)
    X = hcat(ones(12), sex .== "M")
    y = [12.0, 10.6, 10.1, 9.5, 12.3, 9.6, 11.4, 10.2, 9.6, 10.4, 10.3, 10.1]
    return (; id, sire, dam, sex, X, y, A)
end

function _ph2_normals(n, B, seed, rng)
    B isa Integer && !(B isa Bool) && B > 0 || throw(ArgumentError("B must be positive"))
    if !isnothing(seed)
        isnothing(rng) || throw(ArgumentError("supply only one of seed and rng"))
        rng = MersenneTwister(seed)
    end
    return randn(isnothing(rng) ? Random.default_rng() : rng, n, B)
end

function _ph2_draws(d, pt, Z)
    L = cholesky(_ph2_shape(d, pt.h2)).L
    return d.X * pt.beta .+ sqrt(pt.total) .* (L * Z)
end

function _ph2_matrix(Y, n)
    Y isa AbstractMatrix && size(Y, 1) == n && size(Y, 2) > 0 ||
        throw(DimensionMismatch("expected a nonempty response matrix with one row per animal"))
    return Matrix{Float64}(Y)
end

function _ph2_lrt(null, fit)
    null.status == fit.status == :ok || return NaN
    lr = 2 * (fit.loglik - null.loglik)
    # A materially better null is an optimization failure, never a tie.
    return lr < -1e-8 ? NaN : max(0.0, lr)
end

function _ph2_refit(d, y, h)
    r = _ph2_response(d, y)
    null = _ph2_null(d, r, h)
    fit = _ph2_fit(d, r)
    statistic = _ph2_lrt(null, fit)
    status = null.status != :ok ? null.status : fit.status
    status == :ok && !isfinite(statistic) && (status = :nesting_failure)
    return (; null_loglik = null.loglik, full_loglik = fit.loglik, h2 = fit.h2,
            null_status = null.status, full_status = fit.status, status, retries = 0, statistic)
end

function _ph2_tail(observed, statistics, alpha)
    isfinite(observed) && observed >= 0 || throw(ArgumentError("invalid observed statistic"))
    0 < alpha < 1 || throw(ArgumentError("alpha must be in (0, 1)"))
    B = length(statistics)
    B > 0 || throw(ArgumentError("at least one refit required"))
    failures = count(!isfinite, statistics)
    exceedances = count(x -> isfinite(x) && x >= observed - 1e-8, statistics)
    p_lower = (1 + exceedances) / (B + 1)
    p_upper = (1 + exceedances + failures) / (B + 1)
    # Account for roundoff in alpha = 1 - level at equality.
    threshold = alpha + 2eps()
    decision = p_upper <= threshold ? :reject : p_lower > threshold ? :accept : :unresolved
    return (; B, failures, exceedances, p_lower, p_upper,
            p_value = failures == 0 ? p_lower : missing, decision)
end

function _ph2_bootstrap(d, null, fit, Y, alpha)
    observed = _ph2_lrt(null, fit)
    if !isfinite(observed)
        status = null.status != :ok ? null.status :
                 fit.status != :ok ? fit.status : :nesting_failure
        return (; status, null, fit, observed, decision = :unresolved, B = 0,
                failures = 0, exceedances = 0, p_lower = 0.0, p_upper = 1.0,
                p_value = missing, Y_boot = nothing, refits = NamedTuple[])
    end
    refits = [_ph2_refit(d, y, null.h2) for y in eachcol(Y)]
    tail = _ph2_tail(observed, getproperty.(refits, :statistic), alpha)
    return (; status = :ok, null, fit, observed, tail..., Y_boot = Y, refits)
end

"""
    HSquared.pedigree_h2_bootstrap(y, X, A, h2; B, seed, rng, Y_boot, alpha)

Test one admissible candidate by constrained parametric bootstrap. Supply
either B and an optional seed or RNG, or an n × B matrix of actual responses.
Columns are never dropped, replaced or retried. Each row of the refit trace
records both profiled likelihoods. Numerical ties (absolute tolerance 1e-8)
count in the upper tail. Failed refits yield bounds on the plus-one p-value.
"""
function pedigree_h2_bootstrap(y, X, A, h2; B = nothing, seed = nothing,
                               rng = nothing, Y_boot = nothing, alpha = 0.05)
    0 < alpha < 1 || throw(ArgumentError("alpha must be in (0, 1)"))
    d = _ph2_design(X, A)
    r = _ph2_response(d, y)
    fit = _ph2_parameters(d, r, _ph2_fit(d, r))
    null = _ph2_parameters(d, r, _ph2_null(d, r, _ph2_candidate(h2)))
    Y = if !isnothing(Y_boot)
        isnothing(seed) && isnothing(rng) || throw(ArgumentError("Y_boot replaces RNG draws"))
        Y = _ph2_matrix(Y_boot, length(y))
        isnothing(B) || B == size(Y, 2) || throw(DimensionMismatch("B differs from ncol(Y_boot)"))
        Y
    elseif isfinite(_ph2_lrt(null, fit))
        _ph2_draws(d, null, _ph2_normals(length(y), B, seed, rng))
    end
    return _ph2_bootstrap(d, null, fit, Y, alpha)
end

function _ph2_grid(grid)
    g = _ph2_candidate.(collect(grid))
    g isa AbstractVector || throw(ArgumentError("grid must be a vector"))
    !isempty(g) && all(>(0), diff(g)) || throw(ArgumentError("grid must be strictly increasing"))
    return g
end

"""Return all runs on the tested grid. No interpolation across gaps or unresolved points."""
function pedigree_h2_invert(grid, decisions)
    g = _ph2_grid(grid)
    length(g) == length(decisions) || throw(DimensionMismatch("one decision per candidate required"))
    components = Tuple{Float64,Float64}[]
    unresolved = similar(components, 0)
    i = 1
    while i <= length(g)
        state = decisions[i]
        state in (:accept, :reject, :unresolved) || throw(ArgumentError("unknown decision"))
        j = i
        while j < length(g) && decisions[j+1] == state
            j += 1
        end
        state == :accept && push!(components, (g[i], g[j]))
        state == :unresolved && push!(unresolved, (g[i], g[j]))
        i = j + 1
    end
    total_length = sum(x -> x[2] - x[1], components; init = 0.0)
    return (; grid = g, decisions, components, unresolved, total_length,
            status = isempty(unresolved) ? :ok : :unresolved)
end

function _ph2_wald(d, r, fit, z)
    h = fit.h2
    0 < h < 1 || return (; status = :boundary, lower = NaN, upper = NaN, se = NaN)
    # Average information for h after eliminating log(total) by Schur
    # complement. This is equivalent to propagating the VA, VE AI covariance.
    v = (1 - h) .+ h .* d.λ
    w = abs2.(r.z) ./ (fit.total .* v)
    slope = (d.λ .- 1) ./ v
    centered = slope .- dot(w, slope) / sum(w)
    info = dot(w, abs2.(centered)) / 2
    if !isfinite(info) || info <= eps() * sum(w)
        return (; status = :singular_information, lower = NaN, upper = NaN, se = NaN)
    end
    se = inv(sqrt(info))
    eta = log(h / (1 - h))
    margin = z * se / (h * (1 - h))
    return (; status = :ok, lower = 1 / (1 + exp(margin - eta)),
            upper = 1 / (1 + exp(-margin - eta)), se)
end

function _ph2_percentile(d, Y, alpha)
    fits = [_ph2_fit(d, _ph2_response(d, y)) for y in eachcol(Y)]
    failures = count(f -> f.status != :ok, fits)
    estimates = getproperty.(fits, :h2)
    bound(p) = failures == 0 ? _arc1_bootstrap_type7(estimates, p) : NaN
    return (; status = failures == 0 ? :ok : :failed_refits, failures, estimates,
            statuses = getproperty.(fits, :status),
            lower = bound(alpha / 2), upper = bound(1 - alpha / 2), Y_boot = Y)
end

"""
    HSquared.pedigree_h2_intervals(y, X, A; grid = 0:0.05:1, level = 0.95,
                                   B = nothing, seed = nothing, rng = nothing,
                                   Y_boot = nothing)

Internal four-method comparison on the same pedigree and REML fit. Supply
B for simulation. The fitted model and all candidate nulls transform the same
standard normal draws. To replay, supply Y_boot = (percentile = Y, calibrated =
[Y1, ..., Yk]) with an actual response matrix per grid point, in grid order.

The ordinary profile uses χ²₁ in the interior and the asymptotic one-sided
½δ₀ + ½χ²₁ reference at each admissible endpoint. Both profile methods return
runs on the specified grid only. Check decisions at 0 and 1 separately from
their neighbours. A singleton contributes zero to total_length. The Wald
method requires an interior estimate. Percentiles require all refits to succeed.
"""
function pedigree_h2_intervals(y, X, A; grid = 0:0.05:1, level = 0.95,
                               B = nothing, seed = nothing, rng = nothing, Y_boot = nothing)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    g = _ph2_grid(grid)
    d = _ph2_design(X, A)
    r = _ph2_response(d, y)
    fit = _ph2_parameters(d, r, _ph2_fit(d, r))
    if fit.status != :ok
        unknown = pedigree_h2_invert(g, fill(:unresolved, length(g)))
        unavailable = (; status = fit.status, lower = NaN, upper = NaN)
        return (; status = fit.status, fit, level, wald = (; unavailable..., se = NaN),
                ordinary = unknown, percentile = unavailable, calibrated = unknown)
    end
    n = length(y)
    alpha = 1 - level
    z = _standard_normal_quantile((1 + level) / 2)
    wald = _ph2_wald(d, r, fit, z)
    nulls = [_ph2_parameters(d, r, _ph2_null(d, r, h)) for h in g]
    statistics = [_ph2_lrt(pt, fit) for pt in nulls]
    endpoint = max(0.0, _standard_normal_quantile(level))^2
    cutoffs = [h == 0 || h == 1 ? endpoint : z^2 for h in g]
    decisions = [!isfinite(t) ? :unresolved : t <= c ? :accept : :reject
                 for (t, c) in zip(statistics, cutoffs)]
    ordinary = (; pedigree_h2_invert(g, decisions)..., statistics, cutoffs)

    if isnothing(Y_boot)
        Z = _ph2_normals(n, B, seed, rng)
        Y = _ph2_draws(d, fit, Z)
    else
        isnothing(seed) && isnothing(rng) || throw(ArgumentError("Y_boot replaces RNG draws"))
        length(Y_boot.calibrated) == length(g) ||
            throw(DimensionMismatch("one response matrix per grid candidate required"))
        Y = _ph2_matrix(Y_boot.percentile, n)
        isnothing(B) || B == size(Y, 2) || throw(DimensionMismatch("B differs from ncol(Y_boot)"))
    end
    percentile = _ph2_percentile(d, Y, alpha)
    tests = map(eachindex(g)) do i
        pt = nulls[i]
        draws = if pt.status != :ok
            nothing
        elseif isnothing(Y_boot)
            _ph2_draws(d, pt, Z)
        else
            matrix = _ph2_matrix(Y_boot.calibrated[i], n)
            size(matrix) == size(Y) || throw(DimensionMismatch("inconsistent bootstrap counts"))
            matrix
        end
        _ph2_bootstrap(d, pt, fit, draws, alpha)
    end
    calibrated = (; pedigree_h2_invert(g, getproperty.(tests, :decision))..., tests)
    status = all(m -> m.status == :ok, (wald, ordinary, percentile, calibrated)) ? :ok : :partial
    return (; status, fit, level, wald, ordinary, percentile, calibrated)
end
