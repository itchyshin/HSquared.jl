# Experimental engine interface. Keep the known error covariance separate
# from the residual variance estimated by the ordinary animal model.
struct _MetaSampling{T<:AbstractMatrix}
    V::T
end

function _meta_numeric(x, name)
    # Matrix(I, n, n) and incidence matrices commonly have Bool entries.
    all(v -> v isa Real && (x isa AbstractMatrix || !(v isa Bool)) && isfinite(Float64(v)), x) ||
        throw(ArgumentError("$name must contain finite real numbers"))
    return Float64.(x)
end

function _meta_symmetric(M, name)
    size(M, 1) == size(M, 2) > 0 ||
        throw(ArgumentError("$name must be square and nonempty"))
    M = _meta_numeric(M, name)
    all(>=(0), diag(M)) || throw(ArgumentError("$name cannot have a negative diagonal"))
    s = sqrt.(diag(M))
    for i in findall(iszero, s)
        iszero(view(M, i, :)) && iszero(view(M, :, i)) ||
            throw(ArgumentError("$name must have zero covariances for a zero variance"))
    end
    if !issymmetric(M)
        for j in axes(M, 2), i in 1:(j - 1)
            abs(M[i, j] - M[j, i]) <= 1e-12 * s[i] * s[j] ||
                throw(ArgumentError("$name must be symmetric"))
        end
    end
    return Symmetric(M)
end

"""
    HSquared.meta_V(v)
    HSquared.meta_V(V = V)

Mark the known sampling variances for `HSquared.fit_meta`. Supply a vector of
positive variances (squared standard errors) or a positive definite sampling
covariance matrix. Rows must be in response order.
"""
function meta_V(v::AbstractVector)
    v = _meta_numeric(v, "sampling variances")
    !isempty(v) && all(>(0), v) || throw(ArgumentError("sampling variances must be positive"))
    return _MetaSampling(Diagonal(v))
end

function meta_V(V::AbstractMatrix)
    V = _meta_symmetric(V, "sampling covariance")
    isposdef(V) || throw(ArgumentError("sampling covariance must be positive definite"))
    return _MetaSampling(V)
end

meta_V(; V) = meta_V(V)

# Return both the observation kernel K and the cross-covariance A*Z' for
# predicting group effects. Solve against the incidence matrix when given
# a precision, including the sparse pedigree precision in AnimalModelSpec.
function _meta_relationship(n, Z, A, Ainv, max_dense_cells)
    A === nothing || Ainv === nothing || throw(ArgumentError("provide only one of A and Ainv"))
    q = Z === nothing ? n : size(Z, 2)
    q > 0 && (Z === nothing || size(Z, 1) == n) ||
        throw(ArgumentError("Z must have one row per response and at least one column"))
    _check_dense_validation_size(n, q, max_dense_cells)
    Z = Z === nothing ? Diagonal(ones(n)) : _meta_numeric(Z, "Z")
    R = A === nothing ? Ainv : A
    if R === nothing
        return Matrix(Z * Z'), Z', Z
    end
    size(R) == (q, q) || throw(ArgumentError("relationship dimensions must match Z columns"))
    R = _meta_symmetric(R, A === nothing ? "Ainv" : "A")
    if A === nothing
        F = cholesky(R; check = false)
        issuccess(F) || throw(ArgumentError("Ainv must be positive definite"))
        cross = F \ Matrix(Z')
    else
        s = sqrt.(diag(R))
        s[iszero.(s)] .= 1
        eigmin(Symmetric(Matrix(R) ./ s ./ s')) >= -q * eps() ||
            throw(ArgumentError("A must be positive semidefinite"))
        cross = R * Z'
    end
    return Matrix(Z * cross), cross, Z
end

# Determine nullity before whitening. Comparing eigenvalues after scaling by
# sampling precision can erase a real direction when one study is precise.
function _meta_spectrum(K, L)
    scale = sqrt.(max.(0.0, diag(K)))
    scale[iszero.(scale)] .= 1
    E = eigen(Symmetric(K ./ scale ./ scale'))
    keep = E.values .> size(K, 1) * eps() * maximum(E.values)
    R = scale .* E.vectors[:, keep] .* sqrt.(E.values[keep])'
    U, s, _ = svd(L \ R; full = true)
    return vcat(s.^2, zeros(size(K, 1) - length(s))), U
end

# In orthonormal error contrasts the REML determinant already contains
# metafor's +log|X'X|/2 normalization. ML uses the same residual quadratic
# but the determinant of the full covariance. Diagonalize only once.
function _meta_structured(y, X, V, K, reml)
    n, p = size(X)
    C = qr(X).Q[:, (p + 1):n]
    L = cholesky(Symmetric(C' * V * C)).L
    Kc = C' * K * C
    norm(Kc) > n * eps() * norm(K) ||
        throw(ArgumentError("heterogeneity is not identifiable after fitting X"))
    λ, U = _meta_spectrum(Kc, L)
    u2 = abs2.(U' * (L \ (C' * y)))
    if reml
        d, logdet0, df = λ, 2sum(log, diag(L)), n - p
    else
        B = cholesky(Symmetric(Matrix(V))).L
        d, _ = _meta_spectrum(K, B)
        logdet0, df = 2sum(log, diag(B)), n
    end
    function profile(t)
        w = 1 ./ (1 .+ t .* λ)
        gain = dot(λ, u2 .* w.^2)
        cost = sum(x -> x / (1 + t*x), d)
        loglik = -0.5 * (df * log(2π) + logdet0 + sum(x -> log1p(t*x), d) + dot(w, u2))
        return (; gain, cost, loglik)
    end
    # Beyond this point every residual coordinate has nonpositive score.
    # The ML determinant penalty is at least as large as the REML penalty.
    upper = maximum(λ[i] > 0 ? max(0, u2[i] - 1) / λ[i] : 0.0 for i in eachindex(λ))
    se(t) = sqrt(2) / norm(d ./ (1 .+ t .* d))
    return (; profile, upper, unit = inv(maximum(λ)), se, QE = sum(u2), trace = sum(λ))
end

# Compute tr(P) and, on request, the REML SE from tr(P²). Subtracting
# nearly equal traces fails when a single study dominates. Project just
# the high leverage rows explicitly (there can be at most 2p of them).
function _meta_traces(f, w; information = false)
    Q = Matrix(f.Q)
    h = vec(sum(abs2, Q; dims = 2))
    low = h .<= 0.5
    # Scale squared terms by the residual trace. The largest raw weight
    # may have essentially no influence once X is projected out.
    scale = information ? _meta_traces(f, w) : maximum(w)
    w = w ./ scale
    trace = dot(w[low], 1 .- h[low])
    sq = 0.0
    if information
        # Low-by-low block of P, with nonnegative summands.
        WQ = w[low] .* Q[low, :]
        sq = dot(w[low].^2, 1 .- 2 .* h[low]) + sum(abs2, Q[low, :]' * WQ)
    end
    for i in findall(!, low)
        e = zeros(length(w))
        e[i] = 1
        r = f.Q' * e
        r[1:size(Q, 2)] .= 0
        trace += w[i] * sum(abs2, r)
        if information
            # Count both symmetric copies of the high-by-low block.
            col = sqrt.(w) .* (f.Q * r) .* sqrt(w[i])
            sq += sum(abs2, col) + sum(abs2, col[low])
        end
    end
    return information ? sqrt(2) / sqrt(sq) / scale : trace * scale
end

# Independent studies need only a thin weighted QR, even with moderators.
# P = W^1/2 (I - QQ') W^1/2, so neither P nor a study-by-study K is needed.
function _meta_independent(y, X, v, reml)
    n, p = size(X)
    F = qr(X)
    constant = reml ? (n - p)*log(2π) - 2sum(log ∘ abs, diag(F.R)) : n*log(2π)
    function profile(t)
        w = 1 ./ (v .+ t)
        s = sqrt.(w)
        f = qr(s .* X)
        r = f.Q' * (s .* y)
        r[1:p] .= 0
        r = f.Q * r
        gain = dot(w, abs2.(r))
        cost = sum(w)
        ld = constant - sum(log, w)
        if reml
            cost = _meta_traces(f, w)
            ld += 2sum(log ∘ abs, diag(f.R))
        end
        return (; gain, cost, loglik = -0.5 * (ld + sum(abs2, r)))
    end
    function se(t)
        w = 1 ./ (v .+ t)
        if !reml
            return sqrt(2) / norm(w)
        end
        return _meta_traces(qr(sqrt.(w) .* X), w; information = true)
    end
    # For t >= OLS RSS all whitened residual coordinates have squared
    # magnitude <= 1, hence even the REML score cannot be positive.
    upper = sum(abs2, (F.Q' * y)[(p + 1):end])
    s = 1 ./ sqrt.(v)
    f = qr(s .* X)
    QE = sum(abs2, (f.Q' * (s .* y))[(p + 1):end])
    trace = _meta_traces(f, 1 ./ v)
    return (; profile, upper, unit = minimum(v), se, QE, trace)
end

# Twice the profile score is gain(t) - cost(t). Both terms decrease, so
# endpoints bound the score throughout each subinterval. Discard only
# intervals that cannot contain a maximum. The likelihood need not be
# unimodal, and even a negative score at zero can hide a higher peak.
function _meta_maximum(m)
    t, best = 0.0, m.profile(0.0)
    isfinite(2m.upper) && isfinite(best.loglik) && isfinite(m.trace) ||
        throw(ArgumentError("nonfinite likelihood scale, rescale the data"))
    m.upper == 0 && return t, best.loglik
    hi = 2m.upper
    intervals = [(0.0, hi, best, m.profile(hi))]
    evaluations = 2
    while !isempty(intervals)
        a, b, left, right = pop!(intervals)
        slope_min, slope_max = right.gain - left.cost, left.gain - right.cost
        (slope_max < 0 || slope_min > 0) && continue
        # Integrate the score bounds from both ends. A stationary inflection
        # below the best peak can otherwise demand arbitrarily many splits.
        ceiling = min(left.loglik + (b - a)*slope_max/2, right.loglik - (b - a)*slope_min/2)
        tol = 64eps(max(1.0, abs(best.loglik)))
        bracket = left.gain > left.cost && right.gain <= right.cost
        ceiling < best.loglik - tol && continue
        # At a flat boundary both the score and curvature can vanish.
        # Split a live bracket to convergence, but skip unbracketed ties.
        !bracket && ceiling <= best.loglik + tol && continue
        mid = a + (b - a)/2
        evaluations += 1
        evaluations <= 16384 || error("could not isolate the heterogeneity maximum")
        center = m.profile(mid)
        if b - a <= 1e-11 * max(m.unit, mid)
            if bracket && center.loglik > best.loglik + tol
                t, best = mid, center
            end
            continue
        end
        push!(intervals, (a, mid, left, center), (mid, b, center, right))
    end
    return t, best.loglik
end

"""
    HSquared.fit_meta(y, sampling; X = ones(length(y), 1), Z = nothing,
                      A = nothing, Ainv = nothing, method = :REML, level = 0.95,
                      max_dense_cells = 1_000_000)
    HSquared.fit_meta(spec::AnimalModelSpec, sampling; level, max_dense_cells)

Experimental Gaussian meta-regression with mean Xβ and covariance
V + τ² Z A Z'. Supply sampling = HSquared.meta_V(v) with known sampling
variances or a full covariance. X is the entire fixed design, including
any intercept. Z and A default to identity. Supply A or its positive
definite inverse in Z column order. The spec form uses its Z, Ainv and
method. Only τ² is estimated as a variance component.

Reports the full metafor REML likelihood, normal coefficient intervals,
group BLUPs in Z column order, and a Fisher information SE for τ². The
approximate Wald interval for τ² is clipped at zero and omitted at the
boundary. QE is the weighted residual sum of squares at τ² = 0. I2 is a
percentage. H2 - 1 = τ² tr(P₀ Z A Z') / (n-p), where P₀ is the residual
precision at zero. For independent studies this gives metafor's I².
For related studies it measures excess expected QE on residual contrasts.

The independent variance-vector path uses thin QR. Structured models and
full sampling covariance use dense observation matrices for small studies.

    v = HSquared.meta_V([0.04, 0.02, 0.05, 0.03])
    HSquared.fit_meta([0.1, 0.6, 0.3, 1.2], v; X = [1 0; 1 0; 1 1; 1 1])
"""
function fit_meta(y::AbstractVector, sampling::_MetaSampling;
                  X::AbstractMatrix = ones(length(y), 1), Z = nothing,
                  A = nothing, Ainv = nothing, method = :REML,
                  level = 0.95, max_dense_cells = 1_000_000)
    n, p = size(X)
    length(y) == n == size(sampling.V, 1) ||
        throw(ArgumentError("y, X and sampling variances must have the same row count"))
    0 < p < n || throw(ArgumentError("X needs at least one column and fewer columns than rows"))
    method = _coerce_method(method)
    method in (:REML, :ML) || throw(ArgumentError("method must be :REML or :ML"))
    level isa Real && 0 < Float64(level) < 1 ||
        throw(ArgumentError("level must be between zero and one"))
    max_dense_cells isa Integer && !(max_dense_cells isa Bool) && max_dense_cells > 0 ||
        throw(ArgumentError("max_dense_cells must be a positive integer"))
    for M in (Z, A, Ainv)
        M === nothing || M isa AbstractMatrix || throw(ArgumentError("Z, A and Ainv must be matrices"))
    end
    n <= max_dense_cells ÷ p || throw(ArgumentError("X exceeds max_dense_cells"))
    y = Vector(_meta_numeric(y, "y"))
    X = Matrix(_meta_numeric(X, "X"))
    scales = [norm(x) for x in eachcol(X)]
    all(>(0), scales) || throw(ArgumentError("X must have full column rank"))
    X ./= scales'
    rank(X) == p || throw(ArgumentError("X must have full column rank"))
    V = sampling.V
    independent = V isa Diagonal && Z === nothing && A === nothing && Ainv === nothing
    if independent
        K, cross = I, I
        m = _meta_independent(y, X, diag(V), method == :REML)
    else
        K, cross, Z = _meta_relationship(n, Z, A, Ainv, max_dense_cells)
        m = _meta_structured(y, X, V, K, method == :REML)
    end
    tau2, loglik = _meta_maximum(m)
    L = independent ? Diagonal(sqrt.(diag(V) .+ tau2)) : cholesky(Symmetric(V + tau2*K)).L
    F = qr(L \ X)
    b = F \ (L \ y)
    beta = b ./ scales
    B = inv(UpperTriangular(F.R)) ./ scales
    vcov = B * B'
    se = sqrt.(diag(vcov))
    z = beta ./ se
    pvalue = [_chisq_sf(zi^2, 1.0) for zi in z]
    critical = -_standard_normal_quantile((1 - Float64(level))/2)
    ci_lower, ci_upper = beta .- critical .* se, beta .+ critical .* se
    tau2_se = m.se(tau2)
    boundary = iszero(tau2)
    tau2_ci = boundary ? nothing :
        (lower = max(0.0, tau2 - critical * tau2_se), upper = tau2 + critical * tau2_se)
    mean = X*b
    blup = tau2 .* (cross * (L' \ (L \ (y - mean))))
    fitted = mean + (independent ? blup : Z*blup)
    QE, df = m.QE, n - p
    QEp = _chisq_sf(QE, Float64(df))
    excess = tau2 * m.trace / df
    H2, I2 = 1 + excess, 100 * (excess / (1 + excess))
    all(isfinite, (tau2_se, H2, QE)) && all(isfinite, vcov) && all(isfinite, beta) &&
        all(isfinite, blup) && all(isfinite, fitted) ||
        throw(ArgumentError("nonfinite meta-analysis result, rescale the inputs"))
    return (; method, converged = true, boundary, loglik, beta, vcov, se, z, pvalue,
            level, ci_lower, ci_upper, tau2, tau = sqrt(tau2), tau2_se, tau2_ci,
            QE, QEp, df, H2, I2, blup, fitted, residuals = y - fitted)
end

function fit_meta(spec::AnimalModelSpec, sampling::_MetaSampling;
                  level = 0.95, max_dense_cells = 1_000_000)
    return fit_meta(spec.y, sampling; spec.X, spec.Z, spec.Ainv, spec.method, level, max_dense_cells)
end
