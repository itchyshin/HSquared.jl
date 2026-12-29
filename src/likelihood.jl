const DEFAULT_MAX_DENSE_CELLS = 1_000_000

# Likelihood ingress shares the sparse QR and precision contracts with the
# iterative engine. Validation happens once before optimization, including p=0.
function _likelihood_check_finite(name::AbstractString, value)
    finite = value isa Number ? isfinite(value) :
             all(isfinite, issparse(value) ? nonzeros(value) : value)
    finite || throw(ArgumentError("likelihood numerical range: $name must be finite"))
    return value
end

function _likelihood_positive(name::AbstractString, value::Real; precision::Bool = false)
    (isfinite(value) && value > 0) ||
        throw(ArgumentError("$name must be finite and positive"))
    return precision ? _finite_positive_variance_float64(name, value) :
                       _finite_positive_float64(name, value)
end

function _likelihood_design(y::AbstractVector, X::AbstractMatrix; method::Symbol = :REML)
    method in (:ML, :REML) || throw(ArgumentError("method must be :ML or :REML"))
    n = length(y)
    n > 0 || throw(ArgumentError("at least one response record is required"))
    size(X, 1) == n || throw(ArgumentError("X must have one row per response value"))
    yv = _likelihood_check_finite("converted y", Float64.(y))
    Xs = _likelihood_check_finite("converted X", sparse(Float64.(X)))
    method == :REML && size(Xs, 2) >= n &&
        throw(ArgumentError("REML requires fewer fixed-effect columns than observations"))
    _require_full_fixed_effect_rank(Xs)
    return yv, Xs
end

function _likelihood_random_inputs(Z::AbstractMatrix, Q::AbstractMatrix, n::Integer, i::Int)
    size(Z, 1) == n || throw(ArgumentError("Z[$i] must have one row per record"))
    size(Q, 1) == size(Q, 2) || throw(ArgumentError("Ainv[$i] must be square"))
    size(Z, 2) == size(Q, 1) || throw(ArgumentError("Z[$i] columns must match Ainv[$i] dimensions"))
    Zs = _likelihood_check_finite("converted Z[$i]", sparse(Float64.(Z)))
    Qs, factor = _validate_matrix_free_precision(sparse(Float64.(Q)), i)
    return Zs, Qs, factor
end

function _likelihood_effect_ids(ids, q::Integer, name::AbstractString)
    values = ids === nothing ? collect(1:q) : collect(ids)
    length(values) == q || throw(ArgumentError("$name length must match relationship dimensions"))
    length(unique(values)) == q || throw(ArgumentError("$name must contain unique IDs"))
    return values
end

function _likelihood_block_ids(ids, qs)
    ids === nothing || length(ids) == length(qs) ||
        throw(ArgumentError("ids must contain one ID vector per random effect"))
    return [_likelihood_effect_ids(ids === nothing ? nothing : ids[i], qs[i], "ids[$i]")
            for i in eachindex(qs)]
end

# Counts validations so tests can assert hoisting (e.g. profile intervals).
const _VALIDATED_SPEC_CALLS = Ref(0)
# Counts MME factorisations in the sparse REML evaluator, for the same purpose.
const _SPARSE_REML_EVALS = Ref(0)
# Counts full sparse MME assemblies (`_sparse_mme_system`) and dense inverses of a
# relationship precision (#409, #411), for the same purpose.
const _SPARSE_MME_ASSEMBLIES = Ref(0)
const _DENSE_RELATIONSHIP_INVERSES = Ref(0)

function _likelihood_validated_spec(spec::AnimalModelSpec; method = spec.method, supplied::Bool = false)
    _VALIDATED_SPEC_CALLS[] += 1
    spec.family isa GaussianFamily || throw(ArgumentError("family must be GaussianFamily()"))
    normalized_method = _coerce_method(method)
    normalized_method in (:ML, :REML) || throw(ArgumentError("method must be :ML or :REML"))
    yv, Xs = _likelihood_design(spec.y, spec.X; method = supplied ? :ML : normalized_method)
    Zs, Q, factor = _likelihood_random_inputs(spec.Z, spec.Ainv, length(yv), 1)
    ids = _likelihood_effect_ids(spec.ids, size(Q, 1), "ids")
    rdiag = Q == sparse(Float64.(spec.Ainv)) ? spec.relationship_diag : nothing
    validated = animal_model_spec(yv, Xs, Zs, Q; ids = ids, family = spec.family,
                                  method = normalized_method, relationship_diag = rdiag)
    return validated, factor
end

# Keep the caller's specification when its computational method and precision
# are unchanged. Computation still uses the separately validated Float64 buffers.
function _likelihood_result_spec(original::AnimalModelSpec, validated::AnimalModelSpec)
    original.method == validated.method &&
        sparse(Float64.(original.Ainv)) == validated.Ainv && return original
    return validated
end

function _likelihood_result_finite(loglik, beta, effects...)
    _likelihood_check_finite("log-likelihood", loglik)
    _likelihood_check_finite("fixed effects", beta)
    for effect in effects
        _likelihood_check_finite("random effects", effect)
    end
    return nothing
end

# Only expected numerical range/factorization failures become rejected proposals.
_likelihood_proposal_failure(err) = err isa PosDefException || err isa SingularException ||
    err isa LinearAlgebra.LAPACKException || err isa LinearAlgebra.ZeroPivotException ||
    (err isa ArgumentError && startswith(err.msg, "likelihood numerical range:"))

"""
    GaussianLikelihoodResult

Result from evaluating the Gaussian animal-model log-likelihood at supplied
variance components.
"""
struct GaussianLikelihoodResult
    loglik::Float64
    beta::Vector{Float64}
    sigma_a2::Float64
    sigma_e2::Float64
    method::Symbol
    nobs::Int
    nfixed::Int
end

"""
    AnimalModelFit

Experimental low-level Gaussian animal-model fit object.

This is returned only for validated [`AnimalModelSpec`](@ref) inputs. It uses
the current dense likelihood evaluator or sparse REML validation objective and
a conservative optimizer path. The caller's original specification is retained
when its method and converted relationship precision are unchanged. A method
override or precision canonicalization is recorded in a validated specification.
"""
struct AnimalModelFit{TS<:AnimalModelSpec}
    spec::TS
    likelihood::GaussianLikelihoodResult
    variance_components::NamedTuple{(:sigma_a2, :sigma_e2),Tuple{Float64,Float64}}
    converged::Bool
    optimizer_status::String
    iterations::Int
    target::Symbol
    dense_validation_path::Bool
    sparse_mme_path::Bool
    variance_components_source::Symbol
end

function AnimalModelFit(
    spec::AnimalModelSpec,
    likelihood::GaussianLikelihoodResult,
    variance_components::NamedTuple{(:sigma_a2, :sigma_e2),Tuple{Float64,Float64}},
    converged::Bool,
    optimizer_status::AbstractString,
    iterations::Integer,
)
    return AnimalModelFit(
        spec,
        likelihood,
        variance_components,
        converged,
        String(optimizer_status),
        Int(iterations),
        :variance_components,
        true,
        false,
        :estimated_dense_validation,
    )
end

"""
    BreedingValues

Experimental low-level container for animal-effect BLUPs/EBVs.
"""
struct BreedingValues{TID<:AbstractVector}
    ids::TID
    values::Vector{Float64}
end

"""
    HendersonMMEResult

Result from solving Henderson's mixed-model equations at supplied variance
components.

This is a Phase 1 engine utility. It uses sparse design and relationship
precision matrices, but it does not estimate variance components and is not a
production sparse fitting claim by itself.
"""
struct HendersonMMEResult{TS<:AnimalModelSpec,TID<:AbstractVector}
    spec::TS
    beta::Vector{Float64}
    animal_effects::BreedingValues{TID}
    sigma_a2::Float64
    sigma_e2::Float64
end

"""
    gaussian_loglik(spec, sigma_a2, sigma_e2; method = spec.method,
                    max_dense_cells = 1_000_000)

Evaluate the Gaussian ML or REML log-likelihood at supplied variance
components.

This Phase 1 evaluator is deliberately conservative: it forms dense matrices
from the validated `AnimalModelSpec` so the likelihood can be tested before the
production sparse solver lands. It does not optimize variance components and
does not return a fitted model. `max_dense_cells` is a safety guard for this
temporary dense path: if `nobs^2 + nanimals^2` exceeds it, this throws an
`ArgumentError` naming the observed cell count and the effective cap
(hsquared#214) before any dense object is formed.
"""
function gaussian_loglik(
    spec::AnimalModelSpec,
    sigma_a2::Real,
    sigma_e2::Real;
    method = spec.method,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    sigma_a2 = _likelihood_positive("sigma_a2", sigma_a2)
    sigma_e2 = _likelihood_positive("sigma_e2", sigma_e2)

    normalized_method = _coerce_method(method)
    normalized_method in (:ML, :REML) ||
        throw(ArgumentError("method must be :ML or :REML"))
    spec, _ = _likelihood_validated_spec(spec; method = normalized_method)
    _check_dense_validation_size(spec, max_dense_cells)

    A = _dense_relationship_covariance(spec.Ainv)
    return _gaussian_loglik_with_covariance(spec, sigma_a2, sigma_e2, A, normalized_method)
end

function _dense_relationship_covariance(Ainv_input::AbstractMatrix)
    canonical, _ = _validate_matrix_free_precision(sparse(Float64.(Ainv_input)), 1)
    A = _dense_relationship_inverse(canonical)
    return _likelihood_check_finite("relationship covariance", A)
end

# Dense `A = inv(Ainv)` with no validation (the interval paths' historical form).
function _dense_relationship_inverse(Ainv::AbstractMatrix)
    _DENSE_RELATIONSHIP_INVERSES[] += 1
    return inv(Symmetric(Matrix{Float64}(Ainv)))
end

function _gaussian_loglik_with_covariance(
    spec::AnimalModelSpec,
    sigma_a2::Real,
    sigma_e2::Real,
    A::AbstractMatrix,
    normalized_method::Symbol,
)
    sigma_a2 = _likelihood_positive("sigma_a2", sigma_a2)
    sigma_e2 = _likelihood_positive("sigma_e2", sigma_e2)

    y = Float64.(spec.y)
    X = Matrix{Float64}(spec.X)
    Z = Matrix{Float64}(spec.Z)

    n = length(y)
    p = size(X, 2)
    normalized_method == :REML && p >= n &&
        throw(ArgumentError("REML requires fewer fixed-effect columns than observations"))

    V = _dense_marginal_covariance(Z, A, sigma_a2, sigma_e2)
    _likelihood_check_finite("marginal covariance", V)
    cholV = cholesky(V; check = true)

    Vinv_y = cholV \ y
    Vinv_X = cholV \ X
    XtVinvX = Symmetric(transpose(X) * Vinv_X)
    cholXtVinvX = cholesky(XtVinvX; check = true)
    beta = cholXtVinvX \ (transpose(X) * Vinv_y)

    residual = y - X * beta
    quad = dot(residual, cholV \ residual)
    logdetV = logdet(cholV)

    loglik = if normalized_method == :ML
        -0.5 * (n * log(2 * pi) + logdetV + quad)
    else
        logdetXtVinvX = logdet(cholXtVinvX)
        -0.5 * ((n - p) * log(2 * pi) + logdetV + logdetXtVinvX + quad)
    end

    _likelihood_result_finite(loglik, beta)
    return GaussianLikelihoodResult(
        loglik,
        beta,
        Float64(sigma_a2),
        Float64(sigma_e2),
        normalized_method,
        n,
        p,
    )
end

"""
    sparse_reml_loglik(spec, sigma_a2, sigma_e2)

Evaluate the Gaussian REML log-likelihood at supplied positive variance
components using the sparse Henderson mixed-model-equation identity.

This is a Phase 1 validation bridge toward the production sparse optimizer. It
does not estimate variance components and it only evaluates REML.
"""
function sparse_reml_loglik(spec::AnimalModelSpec, sigma_a2::Real, sigma_e2::Real)
    sigma_a2 = _likelihood_positive("sigma_a2", sigma_a2; precision = true)
    sigma_e2 = _likelihood_positive("sigma_e2", sigma_e2; precision = true)

    n = length(spec.y)
    p = size(spec.X, 2)
    p < n ||
        throw(ArgumentError("REML requires fewer fixed-effect columns than observations"))

    spec, Ainv_factor = _likelihood_validated_spec(spec)
    Ainv = sparse(Float64.(spec.Ainv))

    return _sparse_reml_loglik(spec, sigma_a2, sigma_e2, Ainv, logdet(Ainv_factor))
end

# Preserve the legacy validator's caller-reference result. Computational routes
# use _likelihood_validated_spec directly for canonical Float64 working buffers.
function _validated_sparse_relationship_spec(spec::AnimalModelSpec)
    validated, factor = _likelihood_validated_spec(spec)
    return _likelihood_result_spec(spec, validated), factor
end

function _sparse_reml_loglik(
    spec::AnimalModelSpec,
    sigma_a2::Real,
    sigma_e2::Real,
    Ainv::SparseMatrixCSC{Float64,Ti},
    logdet_Ainv::Real,
) where {Ti<:Integer}
    return _sparse_reml_loglik_parts(spec, sigma_a2, sigma_e2, Ainv, logdet_Ainv).result
end

# The REML evaluation plus the generalised residual sum of squares
# `quad` = y'Py, which the total-variance profile needs.
function _sparse_reml_loglik_parts(
    spec::AnimalModelSpec,
    sigma_a2::Real,
    sigma_e2::Real,
    Ainv::SparseMatrixCSC{Float64,Ti},
    logdet_Ainv::Real,
) where {Ti<:Integer}
    (isfinite(sigma_a2) && sigma_a2 > 0) ||
        throw(ArgumentError("sigma_a2 must be positive and finite"))
    (isfinite(sigma_e2) && sigma_e2 > 0) ||
        throw(ArgumentError("sigma_e2 must be positive and finite"))

    n = length(spec.y)
    p = size(spec.X, 2)
    p < n || throw(ArgumentError("REML requires fewer fixed-effect columns than observations"))
    _SPARSE_REML_EVALS[] += 1
    lhs, rhs, _ = _sparse_mme_system(spec, sigma_a2, sigma_e2)
    lhs_factor = cholesky(Symmetric(lhs); check = true)
    return _sparse_reml_loglik_from_factor(
        spec, sigma_a2, sigma_e2, Ainv, logdet_Ainv, lhs_factor, rhs)
end

# The REML evaluation from a factorised MME coefficient matrix and its right-hand side.
function _sparse_reml_loglik_from_factor(
    spec::AnimalModelSpec, sigma_a2::Real, sigma_e2::Real,
    Ainv::SparseMatrixCSC{Float64,Ti}, logdet_Ainv::Real, lhs_factor, rhs,
) where {Ti<:Integer}
    n = length(spec.y)
    p = size(spec.X, 2)
    solution = lhs_factor \ rhs

    logdetR = n * log(Float64(sigma_e2))
    q = size(Ainv, 1)
    logdetG = q * log(Float64(sigma_a2)) - Float64(logdet_Ainv)
    logdetC = logdet(lhs_factor)
    # The MME difference y'R⁻¹y - rhs'C⁻¹rhs loses the residual signal when
    # a large fixed intercept makes both terms nearly equal.
    beta = solution[1:p]
    u = solution[(p + 1):end]
    residual = Float64.(spec.y) - spec.X * beta - spec.Z * u
    quad = dot(residual, residual) / Float64(sigma_e2) +
           dot(u, Ainv * u) / Float64(sigma_a2)
    loglik = -0.5 * ((n - p) * log(2 * pi) + logdetR + logdetG + logdetC + quad)

    _likelihood_result_finite(loglik, beta, u)
    result = GaussianLikelihoodResult(
        loglik,
        Vector{Float64}(solution[1:p]),
        Float64(sigma_a2),
        Float64(sigma_e2),
        :REML,
        n,
        p,
    )
    return (result = result, quad = quad)
end

# HSquared.jl #429: on log-variances the objective goes flat as a variance goes
# to zero, even when the linear-scale score points back into the interior. The
# NelderMead simplex spread then falls below g_tol and Optim reports
# convergence at a false boundary, many log-likelihood units below the interior
# optimum. When a fit ends with a variance share at or below this, refit once
# from a start on the scale of y and keep the better objective.
const _NELDER_MEAD_BOUNDARY_SHARE = 1e-6

# Log of (v / 2, v / 2), with v the residual variance of y after the fixed
# effects; `nothing` when no positive finite v exists.
function _residual_scale_log_start(spec::AnimalModelSpec)
    df = length(spec.y) - size(spec.X, 2)
    df > 0 || return nothing
    residual = spec.y - spec.X * (spec.X \ spec.y)
    v = dot(residual, residual) / df
    (isfinite(v) && v > 0) || return nothing
    return log.([v / 2, v / 2])
end

function _optimize_two_variances(objective, logstart, spec::AnimalModelSpec, iterations::Integer)
    options = Optim.Options(iterations = iterations)
    result = optimize(objective, logstart, NelderMead(), options)
    theta = exp.(Optim.minimizer(result))
    minimum(theta) / sum(theta) <= _NELDER_MEAD_BOUNDARY_SHARE ||
        return result, Optim.iterations(result)
    rescue_start = _residual_scale_log_start(spec)
    rescue_start === nothing && return result, Optim.iterations(result)
    rescue = optimize(objective, rescue_start, NelderMead(), options)
    total_iterations = Optim.iterations(result) + Optim.iterations(rescue)
    Optim.minimum(rescue) < Optim.minimum(result) && return rescue, total_iterations
    return result, total_iterations
end

# HSquared.jl #424: one convergence check shared by every NelderMead fitter.
# `Optim.converged` for NelderMead only says that the spread of the objective
# values over the simplex fell below `g_tol`. A flat REML ridge, or a simplex
# that contracted onto a non-stationary point, passes that rule, so on its own
# it is not a convergence certificate. The NelderMead fitters report
# `converged = true` only when Optim's rule holds AND a central
# finite-difference gradient `g` and Hessian `H` of the objective (minus the
# log-likelihood) at the returned minimizer show:
#   * curvature along every coordinate: each `H[i, i]` is positive and above
#     `_NM_FLAT_CURVATURE_TOL` times the largest one;
#   * no ridge and no saddle: the smallest eigenvalue of the scaled Hessian
#     `S = D^(-1/2) H D^(-1/2)`, `D = Diagonal(H)`, exceeds `_NM_RIDGE_TOL`.
#     `S` is the information matrix in correlation form, so the check does not
#     change when a parameter is rescaled (a log-variance and the variance give
#     the same answer). A near-zero eigenvalue means some combination of the
#     parameters is not determined by the data (a ridge, such as `Va + Ve`
#     when only the sum is estimable); a negative one is a saddle; and
#   * a gradient that is numerically zero: the Newton decrement
#     `g' H⁻¹ g / 2`, the gradient norm in the inverse-Hessian metric and the
#     objective decrease a Newton step still predicts (log-likelihood units),
#     is at most `_NM_STATIONARY_GAIN_TOL`.
# `free` picks the coordinates that are checked. A fitter passes `false` for a
# coordinate it already treats as a boundary (a variance driven toward zero on
# the log scale, a covariance that lost rank, or a parameter on a safety
# rail), where the objective is flat or penalized by construction. `null_dims`
# sets aside that many eigenvalues of `S` of smallest magnitude for a known
# exact invariance of the objective (the `r(r-1)/2` rotations of rank-`r` free
# loadings).
const _NM_FD_STEP = 1e-3
const _NM_STATIONARY_GAIN_TOL = 1e-3
const _NM_RIDGE_TOL = 1e-3
const _NM_FLAT_CURVATURE_TOL = 1e-8

function _nelder_mead_stationarity(objective, x::AbstractVector;
                                   free = trues(length(x)), null_dims::Integer = 0)
    base = Vector{Float64}(x)
    idx = findall(collect(Bool, free))
    d = length(idx)
    0 <= null_dims <= d ||
        throw(ArgumentError("null_dims must be between 0 and the number of free coordinates"))
    d == 0 && return (stationary = true, gain = 0.0, ridge = Inf, gradient_norm = 0.0)
    function f(z)
        trial = copy(base)
        trial[idx] = z
        return objective(trial)
    end
    z = base[idx]
    h = _NM_FD_STEP .* max.(1.0, abs.(z))
    g = zeros(d)
    for i in 1:d
        e = zeros(d)
        e[i] = h[i]
        g[i] = (f(z + e) - f(z - e)) / (2 * h[i])
    end
    H = _direct_maternal_fd_hessian(f, z, h)
    gradient_norm = maximum(abs, g)
    flat = (stationary = false, gain = Inf, ridge = NaN, gradient_norm = gradient_norm)
    (all(isfinite, g) && all(isfinite, H)) || return flat
    curvature = diag(H)
    minimum(curvature) > _NM_FLAT_CURVATURE_TOL * max(1.0, maximum(curvature)) || return flat
    scale = 1 ./ sqrt.(curvature)
    E = eigen(Symmetric(scale .* H .* transpose(scale)))
    kept = sort(sortperm(abs.(E.values))[(null_dims + 1):end])
    isempty(kept) && return (stationary = true, gain = 0.0, ridge = Inf, gradient_norm = gradient_norm)
    ridge = minimum(E.values[kept])
    ridge > 0 || return (stationary = false, gain = Inf, ridge = ridge, gradient_norm = gradient_norm)
    gs = transpose(E.vectors[:, kept]) * (scale .* g)
    gain = 0.5 * sum(gs .^ 2 ./ E.values[kept])
    stationary = ridge > _NM_RIDGE_TOL && gain <= _NM_STATIONARY_GAIN_TOL
    return (stationary = stationary, gain = gain, ridge = ridge, gradient_norm = gradient_norm)
end

# `converged` for a NelderMead `result` of `objective`: Optim's simplex rule AND
# the gradient and curvature check above at `Optim.minimizer(result)`.
function _nelder_mead_converged(objective, result; kwargs...)
    Optim.converged(result) || return false
    return _nelder_mead_stationarity(objective, Optim.minimizer(result); kwargs...).stationary
end

# HSquared.jl #497: a NelderMead run that drifts down a flat log-variance
# boundary never shrinks its simplex below `g_tol`, so it runs to the iteration
# cap and Optim reports `converged = false` at a point that is the optimum.
# A run that hit the cap with a variance share at or below this is treated as
# settled on the boundary when, with the boundary variances set to the
# `_NELDER_MEAD_BOUNDARY_SHARE` scale, (a) the interior coordinates pass the
# shared stationarity check and (b) raising each boundary variance tenfold makes
# the objective worse (the boundary optimality condition). Both are evaluated at
# that share, not at the collapsed point: the sparse objective forms `1 / sigma_e2`,
# and at a share near 1e-14 its rounding error (about 1e-2 on the #497 data) is
# larger than the differences being tested. Otherwise `converged` stays false.
const _NELDER_MEAD_COLLAPSED_SHARE = 1e-12

function _two_variance_converged(objective, result)
    x = Vector{Float64}(Optim.minimizer(result))
    v = exp.(x)
    free = _nelder_mead_interior(v)
    if _nelder_mead_converged(objective, result; free = free)
        # Optim's own verdict does not look at a boundary variance: it still has to pass the
        # tenfold-worse check, or a run stuck on the wrong boundary is certified.
        all(free) && return true
        return _boundary_tenfold_worse(objective, x, v, free)
    end
    (Optim.converged(result) || all(free)) && return false
    minimum(v) / sum(v) <= _NELDER_MEAD_COLLAPSED_SHARE || return false
    boundary = log(_NELDER_MEAD_BOUNDARY_SHARE * sum(v))
    x[.!free] .= boundary
    _nelder_mead_stationarity(objective, x; free = free).stationary || return false
    return _boundary_tenfold_worse(objective, x, v, free)
end

# Boundary optimality: with each boundary variance set to the `_NELDER_MEAD_BOUNDARY_SHARE` scale,
# raising it tenfold makes the objective worse.
function _boundary_tenfold_worse(objective, x, v, free)
    x = copy(x)
    boundary = log(_NELDER_MEAD_BOUNDARY_SHARE * sum(v))
    x[.!free] .= boundary
    base = objective(x)
    for i in findall(.!free)
        trial = copy(x)
        trial[i] = boundary + log(10)
        objective(trial) > base || return false
    end
    return true
end

# Coordinates of a log-variance vector that are not at the zero-variance
# boundary, the `free` mask for `_nelder_mead_converged`.
_nelder_mead_interior(variances) =
    [v / sum(variances) > _NELDER_MEAD_BOUNDARY_SHARE for v in variances]

# The same mask for a log-Cholesky vector in `_chol_params_to_cov` order. Column
# `j` is at the boundary when its squared diagonal factor is at most
# `_NELDER_MEAD_BOUNDARY_SHARE` of row `j`'s variance (the covariance lost rank, a
# correlation at +-1) or row `j`'s variance is at most that share of `scale` (a
# variance driven to zero; by default the largest variance in the block). The
# entries below that diagonal are then not identified separately from the later
# columns, so the whole column is left out of the check.
function _log_cholesky_interior(v, t::Integer; scale = nothing)
    L = zeros(t, t)
    idx = 1
    for j in 1:t, i in j:t
        L[i, j] = i == j ? exp(v[idx]) : v[idx]
        idx += 1
    end
    rowvar = [sum(abs2, @view L[i, 1:i]) for i in 1:t]
    reference = scale === nothing ? maximum(rowvar) : scale
    edge = [L[j, j]^2 <= _NELDER_MEAD_BOUNDARY_SHARE * rowvar[j] ||
            rowvar[j] <= _NELDER_MEAD_BOUNDARY_SHARE * reference for j in 1:t]
    free = trues(length(v))
    idx = 1
    for j in 1:t, i in j:t
        free[idx] = !edge[j]
        idx += 1
    end
    return free
end

# Largest variance in the covariance that a log-Cholesky vector encodes, the
# common `scale` of `_log_cholesky_interior` across the blocks of one model.
_log_cholesky_scale(v, t::Integer) = maximum(diag(_chol_params_to_cov(v, t)))

"""
    fit_variance_components(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
                            method = spec.method, iterations = 1_000,
                            max_dense_cells = 1_000_000)

Optimize the dense Gaussian ML/REML objective over positive variance
components.

The optimizer works on log-variance parameters and uses `Optim.NelderMead()`.
This is an experimental Phase 1 path for tiny validation examples. It is not
AI-REML and is not the production sparse solver. `max_dense_cells` guards this
dense path (hsquared#214): if `nobs^2 + nanimals^2` exceeds it, this throws an
`ArgumentError` naming the observed cell count and the effective cap. This is
also the path the R default `animal()` route reaches, via
`fit_animal_model(...; kwargs...)` forwarding `max_dense_cells` here.

If the fit ends with a variance share at or below `1e-6`, it refits once from
`(v/2, v/2)`, with `v` the residual variance of `y` after the fixed effects,
and keeps the higher log-likelihood. From the unit-scale default start, a
response with variance far below 1 can otherwise stop at a false `σ²e → 0`
boundary with `converged = true` (HSquared.jl #429). `iterations` caps each
run; the reported count is the sum over both runs.

`converged = true` needs both the NelderMead simplex rule and the shared
gradient and curvature check at the optimum (HSquared.jl #424): a numerically
zero REML score and no flat or negative direction of the REML surface. A
variance share at or below `1e-6` is a boundary and is left out of that check.
"""
function fit_variance_components(
    spec::AnimalModelSpec;
    initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    method = spec.method,
    iterations::Integer = 1_000,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    sigma_a2_start, sigma_e2_start = _coerce_initial_variances(initial)
    iterations >= 1 || throw(ArgumentError("iterations must be at least 1"))

    normalized_method = _coerce_method(method)
    normalized_method in (:ML, :REML) ||
        throw(ArgumentError("method must be :ML or :REML"))
    original_spec = spec
    spec, _ = _likelihood_validated_spec(spec; method = normalized_method)
    result_spec = _likelihood_result_spec(original_spec, spec)
    _check_dense_validation_size(spec, max_dense_cells)
    A = _dense_relationship_covariance(spec.Ainv)
    function objective(logtheta)
        variances = _try_positive_exp(logtheta)
        variances === nothing && return Inf
        try
            value = -_gaussian_loglik_with_covariance(spec, variances..., A, normalized_method).loglik
            return isfinite(value) ? value : Inf
        catch err
            _likelihood_proposal_failure(err) || rethrow()
            return Inf
        end
    end

    result, optimizer_iterations = _optimize_two_variances(
        objective,
        log.([sigma_a2_start, sigma_e2_start]),
        spec,
        iterations,
    )

    isfinite(Optim.minimum(result)) || throw(ArgumentError("dense optimizer did not find a finite objective"))
    # Checked before any local that `objective` also assigns is read again (#424).
    converged = _two_variance_converged(objective, result)
    variances = _try_positive_exp(Optim.minimizer(result))
    variances === nothing && throw(ArgumentError("dense optimizer did not return finite positive variances"))
    sigma_a2, sigma_e2 = variances
    likelihood = _gaussian_loglik_with_covariance(
        spec,
        sigma_a2,
        sigma_e2,
        A,
        normalized_method,
    )
    status = converged ? "converged" : "not_converged"

    return AnimalModelFit(
        result_spec,
        likelihood,
        (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
        converged,
        status,
        optimizer_iterations,
    )
end

"""
    fit_sparse_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
                    iterations = 1_000)

Optimize the sparse Gaussian REML validation objective over positive variance
components.

The optimizer works on log-variance parameters and uses
[`sparse_reml_loglik`](@ref) as the objective. This is a Phase 1 validation
path toward sparse fitting. It is REML-only, not AI-REML, not the default
fitting path, and not a production sparse solver.

`converged` is the optimizer stopping flag combined with the shared gradient and
curvature check at the optimum (HSquared.jl #424). A variance share at or below
`1e-6` is a boundary and is left out of that check, so `converged` does not
certify a closed-boundary optimum. A run that reaches the iteration cap while
drifting onto the boundary (share at or below `1e-12`) is reported as converged
only if, at the `1e-6` share, the interior check passes and a larger boundary
variance makes the objective worse (HSquared.jl #497). Exact zero
components are unavailable in this positive log-variance parameterization;
nonfinite proposals are rejected and nonfinite final results raise an error.

If the fit ends with a variance share at or below `1e-6`, it refits once from
`(v/2, v/2)`, with `v` the residual variance of `y` after the fixed effects,
and keeps the higher REML log-likelihood (HSquared.jl #429). `iterations` caps
each run; the reported count is the sum over both runs.
"""
function fit_sparse_reml(
    spec::AnimalModelSpec;
    initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    iterations::Integer = 1_000,
)
    spec.method == :REML ||
        throw(ArgumentError("fit_sparse_reml requires spec.method == :REML"))
    iterations >= 1 || throw(ArgumentError("iterations must be at least 1"))
    sigma_a2_start, sigma_e2_start = _coerce_initial_variances(initial)
    sigma_a2_start = _finite_positive_variance_float64("initial sigma_a2", sigma_a2_start)
    sigma_e2_start = _finite_positive_variance_float64("initial sigma_e2", sigma_e2_start)

    original_spec = spec
    spec, Ainv_factor = _likelihood_validated_spec(spec)
    result_spec = _likelihood_result_spec(original_spec, spec)
    Ainv = sparse(Float64.(spec.Ainv))
    logdet_Ainv = logdet(Ainv_factor)

    function objective(logtheta)
        sigma_a2 = exp(logtheta[1])
        sigma_e2 = exp(logtheta[2])
        _finite_positive_variance_update((sigma_a2,), sigma_e2) ||
            return Inf
        try
            value = -_sparse_reml_loglik(
                spec,
                sigma_a2,
                sigma_e2,
                Ainv,
                logdet_Ainv,
            ).loglik
            return isfinite(value) ? value : Inf
        catch err
            _likelihood_proposal_failure(err) && return Inf
            rethrow()
        end
    end

    result, optimizer_iterations = _optimize_two_variances(
        objective,
        log.([sigma_a2_start, sigma_e2_start]),
        spec,
        iterations,
    )

    isfinite(Optim.minimum(result)) || throw(ArgumentError("sparse optimizer did not find a finite objective"))
    # Checked before any local that `objective` also assigns is read again (#424).
    converged = _two_variance_converged(objective, result)
    variances = _try_positive_exp(Optim.minimizer(result))
    variances === nothing && throw(ArgumentError("sparse optimizer did not return finite positive variances"))
    sigma_a2, sigma_e2 = variances
    _finite_positive_variance_update((sigma_a2,), sigma_e2) ||
        throw(ArgumentError("sparse optimizer returned variances outside the finite precision range"))
    likelihood = _sparse_reml_loglik(spec, sigma_a2, sigma_e2, Ainv, logdet_Ainv)
    status = converged ? "converged" : "not_converged"

    return AnimalModelFit(
        result_spec,
        likelihood,
        (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
        converged,
        status,
        optimizer_iterations,
        :sparse_reml,
        false,
        true,
        :estimated_sparse_reml_validation,
    )
end

"""
    fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
                iterations = 100, tol = 1e-8)

Estimate the Phase 1 Gaussian animal-model variance components by
average-information (AI) REML.

Each iteration solves the sparse Henderson mixed-model equations, reads the
variance-component score from the BLUP solution and the Takahashi selected
inverse (the `tr(Ainv * C^uu)` term), forms the average-information matrix from
two working-variate re-solves that reuse the same Cholesky factor, and takes an
AI/Newton step with step-halving to keep the variance components positive.

REML-only and experimental: it is validated to recover the same optimum as the
dense and sparse NelderMead optimizers, but is not yet checked against external
comparators or hardened for boundary/large-pedigree cases. For a Gaussian linear
mixed model whose covariance is linear in the variance components, average
information is the arithmetic average of observed and expected REML information.
Its working-variate quadratic need not equal the observed information. This
Gaussian identity does not directly extend to Laplace-approximated non-Gaussian
models.

An optional **EM-REML warm-start** (`em_warmup`, default `0`) runs that many
EM-REML iterations before the AI/Newton loop. The EM update is the closed form
that zeroes the REML score, so it is monotone and stays strictly inside the
parameter space — a few iterations hand the AI step a good, in-bounds start. On
an *identified* problem this is **optimum-invariant** (the converged estimates are
unchanged) and improves robustness to poor starting values; `em_warmup = 0` is
byte-identical to the pre-warm-start path. It does NOT change the σ²→0 /
non-identified boundary behaviour (there the fit still returns `converged = false`),
and on a non-identified surface the warm-start can shift the non-converged estimate.
If a warm-start update makes the next mixed-model system non-positive-definite,
the fitter returns the last factorable variances with `converged = false` and
`optimizer_status = "non_positive_definite"` — read the flag, not the value.

When the selected-inverse score is cancellation-dominated and the pedigree has
more than 512 animals (`_AI_REML_BOUNDARY_TRACE_MAX_COLUMNS`), AI-REML stops
with `optimizer_status = "boundary_score_unresolved"` and returns the iterate.
That iterate is not a certified REML optimum. Use [`fit_sparse_reml`](@ref) or
raise `em_warmup` on the same spec when the optimum is at or near `σ²a = 0`
(HSquared.jl #407).

Each AI/Newton step is checked against the REML objective: a step that lowers
the log-likelihood is halved, then replaced by a step in `σ²a` alone with `σ²e`
held (the residual boundary face), then by the monotone EM-REML update. The REML
log-likelihood therefore does not decrease with more iterations, and a residual-
boundary optimum is reached from different starts (HSquared.jl #412). If the
step cannot be made to ascend, the fit stops at the current point with
`termination_reason = "no_ascent_step"`.

When the REML optimum is on the residual boundary (`σ²e → 0`), the `σ²e` score
never vanishes, so AI-REML still returns `converged = false`. If the returned
residual share is at or near zero, the fitter warns and still returns the
iterate. Use [`fit_sparse_reml`](@ref) on the same spec for a certified
optimum. This is a different failure from the q > 512
`boundary_score_unresolved` abort (#407).

A founders-only pedigree (`A = I`) with one record per animal does not identify
`σ²a` separately from `σ²e`. The REML surface is then a ridge in `σ²a + σ²e`,
and the reported `h²` follows the start ratio. The fitter warns and returns the
iterate with `converged = false` and `optimizer_status = "unidentified_ridge"`.
[`heritability`](@ref) is then `NaN`, and so are the heritability standard error
and interval (the interval carries a `reason`). The total `σ²a + σ²e` is
identified and stays in `variance_components` (HSquared.jl #422).
"""
function fit_ai_reml(
    spec::AnimalModelSpec;
    initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    iterations::Integer = 100,
    tol::Real = 1e-8,
    em_warmup::Integer = 0,
)
    return _fit_ai_reml_diagnostics(
        spec;
        initial = initial,
        iterations = iterations,
        tol = tol,
        em_warmup = em_warmup,
    ).fit
end

# Instrumented implementation used by the preregistered v0.7 optimizer-
# localization study.  This is deliberately internal: optimizer controls and
# the diagnostics payload are not part of the public R/Julia contract.  The
# public `fit_ai_reml` wrapper above returns only `.fit`, preserving its result
# type and every fitted value while the study can consume counters recorded at
# the point where the corresponding event actually occurs.
const _AI_REML_BOUNDARY_TRACE_MAX_COLUMNS = 512

function _is_identity_precision(Ainv)
    A = sparse(Float64.(Ainv))
    n = size(A, 1)
    size(A, 2) == n || return false
    n == 0 && return false
    return A == sparse(1.0I, n, n)
end

function _single_record_incidence(Z)
    Zs = sparse(Z)
    n, q = size(Zs)
    row_nz = zeros(Int, n)
    col_nz = zeros(Int, q)
    rows = rowvals(Zs)
    vals = nonzeros(Zs)
    for col in 1:q
        for idx in nzrange(Zs, col)
            iszero(vals[idx]) && continue
            row_nz[rows[idx]] += 1
            col_nz[col] += 1
        end
    end
    return all(==(1), row_nz) && all(c -> c == 0 || c == 1, col_nz)
end

function _animal_residual_split_unidentifiable(Z, Ainv)
    return _is_identity_precision(Ainv) && _single_record_incidence(Z)
end

const _ANIMAL_RESIDUAL_UNIDENTIFIABLE_MSG =
    "animal and residual variances are not separately identifiable when the " *
    "relationship is the identity (founders-only pedigree, A = I) and each " *
    "animal has one record. The REML log-likelihood depends only on Va + Ve, " *
    "so h2 follows the start ratio rescaled to the phenotypic total. Read " *
    "converged as a stationary point on that ridge, not as an identified " *
    "heritability."

const _UNIDENTIFIED_RIDGE_STATUS = "unidentified_ridge"

# The ridge fit is not certified: heritability, its standard error and its
# interval are NaN (HSquared.jl #422).
_is_unidentified_ridge(fit::AnimalModelFit) =
    fit.optimizer_status == _UNIDENTIFIED_RIDGE_STATUS

const _BOUNDARY_SCORE_UNRESOLVED_MSG =
    "AI-REML stopped with boundary_score_unresolved: the selected-inverse " *
    "score became cancellation-dominated and the pedigree has more than " *
    string(_AI_REML_BOUNDARY_TRACE_MAX_COLUMNS) *
    " animals, so the fallback boundary score was not run. The returned " *
    "variances and log-likelihood are the iterate at abort, not a certified " *
    "REML optimum. Use fit_sparse_reml on the same spec when the optimum " *
    "is at or near Va = 0."

const _AI_REML_RESIDUAL_BOUNDARY_SHARE = 1e-6

const _RESIDUAL_BOUNDARY_UNRESOLVED_MSG =
    "AI-REML did not converge with residual variance at or near zero. The " *
    "returned variances and log-likelihood are the last iterate, not a " *
    "certified REML optimum. Use fit_sparse_reml on the same spec when the REML optimum is " *
    "on the residual boundary (Ve -> 0)."

const _AI_REML_OBJECTIVE_TOL = 1e-12
const _AI_REML_OBJECTIVE_MAX_HALVINGS = 30

# REML objective used for step control; a variance pair whose mixed-model system
# cannot be factored scores -Inf so the step is halved rather than thrown.
function _ai_reml_objective(spec, sigma_a2, sigma_e2, Ainv, logdet_Ainv)
    try
        return _sparse_reml_loglik(spec, sigma_a2, sigma_e2, Ainv, logdet_Ainv).loglik
    catch err
        (err isa LinearAlgebra.PosDefException || err isa ArgumentError) && return -Inf
        rethrow(err)
    end
end

# Halve a proposed variance move (from the current point) until the REML
# objective is at least `floor_loglik` or the halving budget is spent. Returns the
# last candidate, its objective, and the number of halvings used.
function _ai_reml_ascent_step(spec, Ainv, logdet_Ainv, a0, e0, target, floor_loglik)
    a_try, e_try = target
    da, de = a_try - a0, e_try - e0
    halvings = 0
    ll = (a_try > 0 && e_try > 0) ? _ai_reml_objective(spec, a_try, e_try, Ainv, logdet_Ainv) : -Inf
    while !(ll >= floor_loglik) && halvings < _AI_REML_OBJECTIVE_MAX_HALVINGS
        da /= 2
        de /= 2
        a_try = a0 + da
        e_try = e0 + de
        halvings += 1
        ll = (a_try > 0 && e_try > 0) ? _ai_reml_objective(spec, a_try, e_try, Ainv, logdet_Ainv) : -Inf
    end
    return a_try, e_try, ll, halvings
end

function _fit_ai_reml_diagnostics(
    spec::AnimalModelSpec;
    initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    iterations::Integer = 100,
    tol::Real = 1e-8,
    em_warmup::Integer = 0,
    trace_evaluator = selinv_trace_against,
)
    spec.method == :REML ||
        throw(ArgumentError("fit_ai_reml requires spec.method == :REML"))
    iterations >= 1 || throw(ArgumentError("iterations must be at least 1"))
    em_warmup >= 0 || throw(ArgumentError("em_warmup must be nonnegative"))
    tol = _finite_positive_float64("tol", tol)
    sigma_a2, sigma_e2 = _coerce_initial_variances(initial)
    sigma_a2 = _finite_positive_variance_float64("initial sigma_a2", sigma_a2)
    sigma_e2 = _finite_positive_variance_float64("initial sigma_e2", sigma_e2)
    original_spec = spec
    spec, Ainv_factor = _likelihood_validated_spec(spec)
    result_spec = _likelihood_result_spec(original_spec, spec)

    X = Float64.(spec.X)
    Z = sparse(Float64.(spec.Z))
    Ainv = sparse(Float64.(spec.Ainv))
    y = Float64.(spec.y)
    nfixed = size(X, 2)
    nrandom = size(Z, 2)
    nobs = length(y)
    logdet_Ainv = logdet(Ainv_factor)
    ridge = _animal_residual_split_unidentifiable(Z, Ainv)
    if ridge
        @warn _ANIMAL_RESIDUAL_UNIDENTIFIABLE_MSG
    end
    cp = _sparse_mme_cross_products(sparse(X), Z, Ainv, y)
    factorizations = 0
    em_steps = 0
    step_halvings = 0
    last_relative_change = NaN
    current_loglik = NaN
    fallback_em_steps = 0
    boundary_face_steps = 0
    ai_score_a = NaN
    ai_score_e = NaN
    ai_score_norm = NaN
    last_newton_step = (NaN, NaN)
    boundary_score_fallbacks = 0
    termination_reason = "iteration_limit"
    last_factorable_sigma_a2 = sigma_a2
    last_factorable_sigma_e2 = sigma_e2

    # EM-REML warm-start (Wave F scout lead). The EM update is the closed form that ZEROES the
    # REML score: σ²a = (u'A⁻¹u + tr(A⁻¹C^uu))/q and σ²e = e'e/(n − p − q + tr(A⁻¹C^uu)/σ²a).
    # Both are positive and the step is monotone (it never overshoots), so a few iterations from
    # any start walk safely toward the optimum and hand the AI/Newton loop a good, IN-BOUNDS
    # start — the robustness the AI step alone lacks near the σ²→0 boundary (cf. #182). Each EM
    # iteration reuses the same sparse MME solve the AI loop uses. Opt-in (`em_warmup`, default 0
    # → byte-identical to the pre-warm-start path); the step is taken only while it stays finite
    # and positive, otherwise we stop warming up and let the AI step run.
    for _ in 1:max(0, em_warmup)
        lhs, rhs, _ = _sparse_mme_from_cross_products(cp, sigma_a2, sigma_e2)
        factorizations += 1
        factor = try
            cholesky(Symmetric(lhs); check = true)
        catch err
            err isa LinearAlgebra.PosDefException && break
            rethrow(err)
        end
        last_factorable_sigma_a2 = sigma_a2
        last_factorable_sigma_e2 = sigma_e2
        solution = factor \ rhs
        u = solution[(nfixed + 1):end]
        e = y .- X * solution[1:nfixed] .- Z * u
        trace_AC = trace_evaluator(factor, Ainv, nfixed)
        uAu = dot(u, Ainv * u)
        a_em = (uAu + trace_AC) / nrandom
        e_em = dot(e, e) / (nobs - nfixed - nrandom + trace_AC / sigma_a2)
        (isfinite(a_em) && isfinite(e_em) && a_em > 0 && e_em > 0) || break
        rel = max(abs(a_em - sigma_a2) / sigma_a2, abs(e_em - sigma_e2) / sigma_e2)
        sigma_a2, sigma_e2 = a_em, e_em
        em_steps += 1
        rel < tol && break
    end

    converged = false
    iters = 0
    for it in 1:iterations
        iters = it
        lhs, rhs, _ = _sparse_mme_from_cross_products(cp, sigma_a2, sigma_e2)
        factorizations += 1
        factor = try
            cholesky(Symmetric(lhs); check = true)
        catch err
            if err isa LinearAlgebra.PosDefException && em_steps > 0
                sigma_a2 = last_factorable_sigma_a2
                sigma_e2 = last_factorable_sigma_e2
                termination_reason = "non_positive_definite"
                break
            end
            rethrow(err)
        end
        last_factorable_sigma_a2 = sigma_a2
        last_factorable_sigma_e2 = sigma_e2
        solution = factor \ rhs
        beta = solution[1:nfixed]
        u = solution[(nfixed + 1):end]
        e = y .- X * beta .- Z * u
        trace_AC = trace_evaluator(factor, Ainv, nfixed)
        uAu = dot(u, Ainv * u)

        # The selected-inverse trace approaches q*a as a → 0. Subtracting
        # these O(a) terms then dividing by a² amplifies roundoff as eps/a.
        # Detect cancellation relatively, so the switch respects response units
        # and rescaling the relationship matrix. Keep interior arithmetic intact.
        if abs(nrandom * sigma_a2 - trace_AC) <=
           cbrt(eps(Float64)) * max(nrandom * sigma_a2, abs(trace_AC))
            # The stable fallback is exact but requires q additional MME
            # solves. Bound that work; never certify a large boundary fit
            # using a cancellation-dominated score or launch unbounded work.
            if nrandom > _AI_REML_BOUNDARY_TRACE_MAX_COLUMNS
                ai_score_a = ai_score_e = ai_score_norm = NaN
                termination_reason = "boundary_score_unresolved"
                @warn _BOUNDARY_SCORE_UNRESOLVED_MSG
                break
            end
            boundary_score_fallbacks += 1
            score_a, score_e = _ai_reml_boundary_scores(
                factor, X, Z, Ainv, e, sigma_a2, sigma_e2)
        else
            score_a = -0.5 / sigma_a2^2 * (nrandom * sigma_a2 - trace_AC - uAu)
            score_e =
                -0.5 / sigma_e2^2 *
                (sigma_e2 * (nobs - nfixed - nrandom + trace_AC / sigma_a2) - dot(e, e))
        end
        ai_score_a = score_a
        ai_score_e = score_e
        ai_score_norm = hypot(score_a, score_e)
        # Retain the relative-update precision as well as checking the score:
        # a per-df score alone can stop earlier on larger samples.
        if last_relative_change < tol &&
           _ai_reml_stationary(ai_score_norm, max(sigma_a2, sigma_e2), nobs - nfixed, tol)
            converged = true
            termination_reason = "score_tolerance"
            break
        end

        wa = (Z * u) ./ sigma_a2
        we = e ./ sigma_e2
        Pwa = _reml_project(factor, X, Z, wa, sigma_e2, nfixed)
        Pwe = _reml_project(factor, X, Z, we, sigma_e2, nfixed)
        information = 0.5 .* [dot(wa, Pwa) dot(wa, Pwe); dot(we, Pwa) dot(we, Pwe)]
        step = _ai_newton_step(information, [score_a, score_e])
        last_newton_step = (step[1], step[2])

        # Newton-decrement stationarity (HSquared.jl #504). The score is a
        # difference of O(n) terms and, with an ill-conditioned relationship
        # precision (e.g. singular MZ blocks stabilised by a ridge), carries
        # roundoff far above `tol` at a point that is already the REML optimum.
        # The Newton decrement s' I^-1 s / 2 is the REML log-likelihood the next
        # step could still gain; log-likelihood differences are unit-free, so it
        # is compared with `tol` directly. This certifies an interior optimum
        # only: it needs a positive-definite information, a tiny last update,
        # and both variance shares above the boundary share.
        newton_decrement = 0.5 * (score_a * step[1] + score_e * step[2])
        if last_relative_change < tol &&
           isfinite(newton_decrement) && 0 <= newton_decrement < tol &&
           information[1, 1] > 0 && det(information) > 0 &&
           min(sigma_a2, sigma_e2) / (sigma_a2 + sigma_e2) > _AI_REML_RESIDUAL_BOUNDARY_SHARE
            converged = true
            termination_reason = "newton_decrement"
            break
        end

        # Defense-in-depth for a genuinely NON-FINITE Newton step (NaN/Inf) from a degenerate
        # AI information matrix: stop at the current finite, positive variance components with
        # `converged = false` — the V1-REML boundary contract ("finite positive ... never
        # NaN") — rather than letting a non-finite step propagate. The SEPARATE case of a
        # *finite* step at the σ²→0 boundary (a step large relative to a tiny σ²a that even 60
        # halvings cannot bring back positive) is NOT handled here — it is caught by the
        # halving-exhaustion `break` just below.
        if !all(isfinite, step)
            termination_reason = "nonfinite_ai_step"
            break
        end

        a_new = sigma_a2 + step[1]
        e_new = sigma_e2 + step[2]
        halvings = 0
        while (a_new <= 0 || e_new <= 0) && halvings < 60
            step = step ./ 2
            a_new = sigma_a2 + step[1]
            e_new = sigma_e2 + step[2]
            halvings += 1
        end
        step_halvings += halvings
        # Step-halving cannot keep the variance components positive: σ has been driven to
        # the σ²→0 boundary on a weakly-identified spec (the finite Newton step is large
        # relative to a tiny σ²a, so even 60 halvings cannot recover a positive a_new). Stop
        # at the current finite, positive σ with converged=false — the V1-REML boundary
        # contract ("finite positive ... never NaN") — rather than throwing, which was an
        # intermittent CI failure on degenerate single-step fixtures.
        positivity_exhausted = a_new <= 0 || e_new <= 0
        if !positivity_exhausted && !_finite_positive_variance_update((a_new,), e_new)
            termination_reason = "nonrepresentable_variance_update"
            break
        end
        # Monotone REML objective (HSquared.jl #412): a Newton step that keeps the
        # variances positive can still lower the REML log-likelihood, most visibly
        # when the optimum sits on the residual boundary. Try, in order, the halved
        # AI/Newton step, a halved step in sigma_a2 alone with sigma_e2 held (the
        # boundary-face step), and the EM-REML update (monotone and interior). The
        # first that does not lower the objective is taken. The current objective is
        # computed once and then carried forward from the accepted candidate.
        if isnan(current_loglik)
            current_loglik = _ai_reml_objective(spec, sigma_a2, sigma_e2, Ainv, logdet_Ainv)
        end
        floor_loglik = current_loglik - _AI_REML_OBJECTIVE_TOL * max(1.0, abs(current_loglik))
        # When positivity halving was exhausted the Newton direction is unusable
        # (a huge step against a tiny variance); go straight to the fallbacks.
        candidate_loglik = -Inf
        objective_halvings = 0
        if !positivity_exhausted
            a_new, e_new, candidate_loglik, objective_halvings = _ai_reml_ascent_step(
                spec, Ainv, logdet_Ainv, sigma_a2, sigma_e2, (a_new, e_new), floor_loglik)
        end
        if !(candidate_loglik >= floor_loglik) && information[1, 1] > 0
            face_step = score_a / information[1, 1]
            if isfinite(face_step)
                a_new, e_new, candidate_loglik, face_halvings = _ai_reml_ascent_step(
                    spec, Ainv, logdet_Ainv, sigma_a2, sigma_e2,
                    (sigma_a2 + face_step, sigma_e2), floor_loglik)
                objective_halvings += face_halvings
                boundary_face_steps += candidate_loglik >= floor_loglik
            end
        end
        if !(candidate_loglik >= floor_loglik)
            a_em = (uAu + trace_AC) / nrandom
            e_em = dot(e, e) / (nobs - nfixed - nrandom + trace_AC / sigma_a2)
            candidate_loglik = (isfinite(a_em) && isfinite(e_em) && a_em > 0 && e_em > 0) ?
                               _ai_reml_objective(spec, a_em, e_em, Ainv, logdet_Ainv) : -Inf
            if candidate_loglik >= floor_loglik
                a_new, e_new = a_em, e_em
                fallback_em_steps += 1
            end
        end
        step_halvings += objective_halvings
        if !(candidate_loglik >= floor_loglik)
            # No candidate raises the REML objective: stop at the current point
            # rather than return an iterate with a lower log-likelihood.
            termination_reason = positivity_exhausted ? "step_halving_exhausted" : "no_ascent_step"
            break
        end
        # Carry the running maximum, not the latest value: the floor allows a
        # relative drop of _AI_REML_OBJECTIVE_TOL per step, and tracking the latest
        # value let those drops accumulate (about 1e-9 over 400 iterations on the
        # residual boundary, failing the #412 test on Julia 1.10 and Windows).
        current_loglik = max(current_loglik, candidate_loglik)
        # A small step can reflect damping or regularization, not stationarity.
        # Record its size, then evaluate the score at the new point on the next
        # iteration. Only that evaluated point can be returned as converged.
        rel_change = max(abs(a_new - sigma_a2) / sigma_a2, abs(e_new - sigma_e2) / sigma_e2)
        last_relative_change = rel_change
        sigma_a2, sigma_e2 = a_new, e_new
    end

    residual_share = sigma_e2 / (sigma_a2 + sigma_e2)
    if !converged &&
       termination_reason != "boundary_score_unresolved" &&
       isfinite(residual_share) &&
       residual_share <= _AI_REML_RESIDUAL_BOUNDARY_SHARE
        @warn _RESIDUAL_BOUNDARY_UNRESOLVED_MSG
    end

    likelihood = sparse_reml_loglik(spec, sigma_a2, sigma_e2)
    status = termination_reason in ("boundary_score_unresolved", "non_positive_definite") ? termination_reason :
             (converged ? "converged" : "not_converged")
    if ridge
        # A = I with one record per animal: the REML surface is flat in the
        # split, so a stationary point is not an identified optimum.
        converged = false
        status = _UNIDENTIFIED_RIDGE_STATUS
    end
    fit = AnimalModelFit(
        result_spec,
        likelihood,
        (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
        converged,
        status,
        iters,
        :ai_reml,
        false,
        true,
        :estimated_ai_reml,
    )
    return (
        fit = fit,
        diagnostics = (
            termination_reason = termination_reason,
            em_steps = em_steps,
            factorizations = factorizations,
            step_halvings = step_halvings,
            boundary_face_steps = boundary_face_steps,
            fallback_em_steps = fallback_em_steps,
            last_relative_change = last_relative_change,
            ai_score_a = ai_score_a,
            ai_score_e = ai_score_e,
            ai_score_norm = ai_score_norm,
            last_newton_step = last_newton_step,
            boundary_score_fallbacks = boundary_score_fallbacks,
        ),
    )
end

const _GENOMIC_BOUNDARY_EPSILON = 1e-7
const _GENOMIC_BOUNDARY_GRID_STEP = 0.0025
const _GENOMIC_BOUNDARY_DELTA = 1e-6
const _GENOMIC_BOUNDARY_KKT_TOL = 1e-8
const _GENOMIC_BOUNDARY_MAX_DENSE_N = 2_000
const _GENOMIC_BOUNDARY_DOC46_COMMIT = "fe96a147"
const _GENOMIC_BOUNDARY_DOC46_SHA256 = "283ab00bab3da925f0ac2916959efacaa7fb711c5da4dce09dd49ea568eef030"

function _genomic_boundary_unresolved(ai, reason::AbstractString)
    fit = if ai === nothing
        nothing
    else
        old = ai.fit
        AnimalModelFit(old.spec, old.likelihood, old.variance_components, false,
                       "boundary_unresolved", old.iterations, old.target,
                       old.dense_validation_path, old.sparse_mme_path,
                       old.variance_components_source)
    end
    return (
        fit = fit,
        boundary = (
            status = "boundary_unresolved",
            reason = String(reason),
            profile_ratio = nothing,
            numerical_ratio = nothing,
            boundary_epsilon = _GENOMIC_BOUNDARY_EPSILON,
            profile_loglik = nothing,
            lower_derivative_per_observation = nothing,
            upper_derivative_per_observation = nothing,
        ),
        ai_diagnostics = ai === nothing ? nothing : ai.diagnostics,
    )
end

function _genomic_boundary_variances_representable(sigma_a2, sigma_e2)
    variances = try
        (Float64(sigma_a2), Float64(sigma_e2))
    catch
        return false
    end
    all(isfinite, variances) && all(>(0), variances) || return false
    all(isfinite, (inv(variances[1]), inv(variances[2])))
end

function _genomic_endpoint_adjacent_improves(ratio, interior_ll, lower_ll, upper_ll)
    all(isfinite, (ratio, interior_ll, lower_ll, upper_ll)) || return true
    0.0 <= ratio <= 1.0 || return true
    epsilon = _GENOMIC_BOUNDARY_EPSILON
    ratio <= epsilon && return interior_ll > lower_ll
    ratio >= 1.0 - epsilon && return interior_ll > upper_ll
    return false
end


# Resolve cancellation in an adjacent-candidate comparison without broadening the
# scientific tie tolerance. A genuine positive gain, however small, still blocks
# endpoint acceptance. The high-precision calculation uses the same eigen context.
function _genomic_endpoint_adjacent_improves(context, ratio, interior_ll, lower_ll, upper_ll)
    all(isfinite, (ratio, interior_ll, lower_ll, upper_ll)) || return true
    0.0 <= ratio <= 1.0 || return true
    epsilon = _GENOMIC_BOUNDARY_EPSILON
    endpoint = ratio <= epsilon ? 0.0 : ratio >= 1.0 - epsilon ? 1.0 : nothing
    endpoint === nothing && return false
    endpoint_ll = endpoint == 0.0 ? lower_ll : upper_ll
    gain = interior_ll - endpoint_ll
    cancellation_scale = 32eps(Float64) * max(1.0, abs(interior_ll), abs(endpoint_ll))
    abs(gain) > cancellation_scale && return gain > 0
    # Do not change MPFR's process-wide precision in a fitting routine. A caller
    # choosing less than 128 bits gets an unresolved result, not a guessed sign.
    Base.precision(BigFloat) >= 128 || return nothing
    precise_context = (eigenvalues = BigFloat.(context.eigenvalues),
        y = BigFloat.(context.y), X = BigFloat.(context.X), n = context.n, p = context.p)
    candidate = _genomic_profile_reml(precise_context, BigFloat(ratio))
    boundary = _genomic_profile_reml(precise_context, BigFloat(endpoint))
    (candidate === nothing || boundary === nothing) && return nothing
    return candidate.loglik > boundary.loglik
end

# The digests of `Q` and `K` must match exactly. For a marker-built relationship they may instead
# differ by rounding, for example when the digest was saved on another machine, but only if the
# caller supplies the `markers` and `_genomic_matches_markers` passes. Without them it refuses.
function _genomic_boundary_precheck(spec::AnimalModelSpec, provenance, kernel;
                                    markers = nothing, marker_names = nothing)
    n = length(spec.y)
    p = size(spec.X, 2)
    spec.method == :REML || return (ok = false, reason = "non_reml_method")
    n <= _GENOMIC_BOUNDARY_MAX_DENSE_N || return (ok = false, reason = "dense_limit")
    n > p || return (ok = false, reason = "nonpositive_reml_df")
    size(spec.Ainv) == (n, n) || return (ok = false, reason = "precision_dimension")
    size(spec.Z) == (n, n) || return (ok = false, reason = "nonidentity_Z")
    y = try Vector{Float64}(spec.y) catch; return (ok = false, reason = "nonnumeric_y") end
    X = try Matrix{Float64}(spec.X) catch; return (ok = false, reason = "nonnumeric_X") end
    Q = try Matrix{Float64}(spec.Ainv) catch; return (ok = false, reason = "nonnumeric_precision") end
    all(isfinite, y) || return (ok = false, reason = "nonfinite_y")
    all(isfinite, X) || return (ok = false, reason = "nonfinite_X")
    all(isfinite, Q) || return (ok = false, reason = "nonfinite_precision")
    isapprox(Q, transpose(Q); atol = 1e-12, rtol = 0) ||
        return (ok = false, reason = "asymmetric_precision")
    Z = try Matrix{Float64}(spec.Z) catch; return (ok = false, reason = "nonnumeric_Z") end
    all(isfinite, Z) || return (ok = false, reason = "nonfinite_Z")
    maximum(abs, Z .- Matrix{Float64}(I, n, n)) <= 1e-12 ||
        return (ok = false, reason = "nonidentity_Z")
    # Use an explicit, conservative tolerance so fail-closed rank validation is
    # stable across LAPACK versions. The default tolerance classified an exact
    # duplicate fixed-effect column as full rank on Julia 1.10/Linux CI.
    xrank = try
        rank(X; rtol = sqrt(eps(Float64)))
    catch
        return (ok = false, reason = "fixed_effect_rank_failure")
    end
    xrank == p || return (ok = false, reason = "rank_deficient_X")
    qfactor = try
        cholesky(Symmetric(Q); check = true)
    catch
        return (ok = false, reason = "nonpositive_precision")
    end
    provenance isa NamedTuple || return (ok = false, reason = "missing_genomic_provenance")
    required = (:relationship_source, :id_order_fingerprint, :precision_fingerprint)
    all(hasproperty(provenance, key) for key in required) ||
        return (ok = false, reason = "missing_genomic_provenance")
    source = provenance.relationship_source
    source isa AbstractString || return (ok = false, reason = "non_genomic_provenance")
    source in ("markers", "supplied_Ginv") ||
        return (ok = false, reason = "non_genomic_provenance")
    id_fingerprint = provenance.id_order_fingerprint
    precision_fingerprint = provenance.precision_fingerprint
    id_fingerprint isa AbstractString && precision_fingerprint isa AbstractString ||
        return (ok = false, reason = "invalid_genomic_provenance")
    ids = try
        _canonical_genomic_ids(spec.ids, n)
    catch
        return (ok = false, reason = "invalid_genomic_ids")
    end
    _genomic_id_order_fingerprint(ids) == id_fingerprint ||
        return (ok = false, reason = "id_fingerprint_mismatch")
    matches_markers() = source == "markers" && markers !== nothing &&
        _genomic_matches_markers(provenance, kernel, Q, markers, ids, marker_names)
    rebuilt = false # true once K and Q have both passed the tolerance check
    _genomic_matrix_fingerprint("Q_lambda", Q, ids) == precision_fingerprint ||
        (rebuilt = matches_markers()) ||
        return (ok = false, reason = "precision_fingerprint_mismatch")
    K = nothing
    if source == "markers"
        kernel === nothing && return (ok = false, reason = "missing_marker_kernel")
        K = try Matrix{Float64}(kernel) catch
            return (ok = false, reason = "nonnumeric_marker_kernel")
        end
        size(K) == (n, n) || return (ok = false, reason = "kernel_dimension")
        all(isfinite, K) || return (ok = false, reason = "nonfinite_kernel")
        isapprox(K, transpose(K); atol = 1e-12, rtol = 0) ||
            return (ok = false, reason = "asymmetric_kernel")
        hasproperty(provenance, :kernel_fingerprint) ||
            return (ok = false, reason = "missing_kernel_fingerprint")
        kernel_fingerprint = provenance.kernel_fingerprint
        kernel_fingerprint isa AbstractString ||
            return (ok = false, reason = "invalid_genomic_provenance")
        rebuilt || _genomic_matrix_fingerprint("K_lambda", K, ids) == kernel_fingerprint ||
            matches_markers() ||
            return (ok = false, reason = "kernel_fingerprint_mismatch")
        maximum(abs, Q * K - Matrix{Float64}(I, n, n)) <= 1e-8 ||
            return (ok = false, reason = "kernel_precision_mismatch")
    end
    return (ok = true, reason = "ok", y = y, X = X, Q = Q, qfactor = qfactor,
            ids = ids, provenance = provenance, K = K)
end

function _genomic_refinement_accepted(converged, minimizer, minimum_value,
                                      lower, upper, incumbent_loglik, n)
    all(isfinite, (minimizer, minimum_value, lower, upper, incumbent_loglik)) || return false
    Bool(converged) || return false
    lower <= minimizer <= upper || return false
    -minimum_value + n * 1e-10 >= incumbent_loglik
end

function _genomic_fd_log_gradient_norm(spec::AnimalModelSpec, sigma_a2, sigma_e2)
    eta = log.([Float64(sigma_a2), Float64(sigma_e2)])
    gradient = zeros(2)
    h = 1e-5
    for j in eachindex(gradient)
        plus = copy(eta); minus = copy(eta)
        plus[j] += h; minus[j] -= h
        lp = sparse_reml_loglik(spec, exp(plus[1]), exp(plus[2])).loglik
        lm = sparse_reml_loglik(spec, exp(minus[1]), exp(minus[2])).loglik
        all(isfinite, (lp, lm)) || return Inf
        gradient[j] = (lp - lm) / (2h)
    end
    norm(gradient) / length(spec.y)
end

function _genomic_profile_context(precheck)
    n = length(precheck.y)
    # Canonicalize both marker and supplied-Q routes through the exact same Q→K
    # numerical path. The marker K was already fingerprinted and checked against
    # Q in precheck; using it here would make the two public routes differ by
    # inversion roundoff on flat profile likelihoods.
    K = Matrix(precheck.qfactor \ Matrix{Float64}(I, n, n))
    K = (K + transpose(K)) / 2
    decomposition = try
        eigen(Symmetric(K))
    catch
        return nothing
    end
    all(isfinite, decomposition.values) && all(>(0), decomposition.values) || return nothing
    vectors_t = transpose(decomposition.vectors)
    return (eigenvalues = decomposition.values, y = vectors_t * precheck.y,
            X = vectors_t * precheck.X, n = n, p = size(precheck.X, 2))
end

function _genomic_boundary_classify_candidates(lower_ll, interior_ll, upper_ll,
                                                distinct_interior, d0, d1, n)
    tie_tol = n * 1e-10
    endpoint_pair_tie = abs(lower_ll - upper_ll) <= tie_tol &&
                        max(lower_ll, upper_ll) + tie_tol >= interior_ll
    lower_interior_tie = distinct_interior && abs(lower_ll - interior_ll) <= tie_tol
    upper_interior_tie = distinct_interior && abs(upper_ll - interior_ll) <= tie_tol
    if !endpoint_pair_tie && !lower_interior_tie &&
       lower_ll + tie_tol >= max(interior_ll, upper_ll) && d0 <= _GENOMIC_BOUNDARY_KKT_TOL
        return (status = "boundary_lower", reason = "likelihood_and_kkt")
    elseif !endpoint_pair_tie && !upper_interior_tie &&
           upper_ll + tie_tol >= max(lower_ll, interior_ll) && d1 >= -_GENOMIC_BOUNDARY_KKT_TOL
        return (status = "boundary_upper", reason = "likelihood_and_kkt")
    elseif distinct_interior && interior_ll - max(lower_ll, upper_ll) > tie_tol &&
           d0 > _GENOMIC_BOUNDARY_KKT_TOL && d1 < -_GENOMIC_BOUNDARY_KKT_TOL
        return (status = "interior_profile", reason = "profile_interior")
    end
    reason = endpoint_pair_tie ? "endpoint_pair_tie" :
             (lower_interior_tie || upper_interior_tie) ? "endpoint_interior_tie" :
             "classification_disagreement"
    return (status = "boundary_unresolved", reason = reason)
end

function _genomic_profile_reml(context, ratio::Real)
    r = eltype(context.eigenvalues) === BigFloat ? BigFloat(ratio) : Float64(ratio)
    0.0 <= r <= 1.0 || return nothing
    h = r .* context.eigenvalues .+ (1.0 - r)
    all(isfinite, h) && all(>(0), h) || return nothing
    weights = 1.0 ./ h
    hi_x = weights .* context.X
    hi_y = weights .* context.y
    xt_hi_x = Symmetric(transpose(context.X) * hi_x)
    fixed_factor = try
        cholesky(xt_hi_x; check = true)
    catch
        return nothing
    end
    rhs = transpose(context.X) * hi_y
    residual = context.y - context.X * (fixed_factor \ rhs)
    quad = dot(residual, weights .* residual)
    df = context.n - context.p
    isfinite(quad) && quad > 0 && df > 0 || return nothing
    t_hat = quad / df
    logdet_h = sum(log, h)
    logdet_fixed = 2sum(log, diag(fixed_factor.U))
    loglik = -0.5 * (df * (1 + log(2pi * t_hat)) + logdet_h + logdet_fixed)
    isfinite(loglik) || return nothing
    return (loglik = loglik, t_hat = t_hat)
end

function _genomic_profile_derivative(context, ratio::Real)
    r = Float64(ratio)
    0.0 <= r <= 1.0 || return nothing
    h = r .* context.eigenvalues .+ (1.0 - r)
    all(isfinite, h) && all(>(0), h) || return nothing
    weights = 1.0 ./ h
    direction = context.eigenvalues .- 1.0
    hi_x = weights .* context.X
    xt_hi_x = Symmetric(transpose(context.X) * hi_x)
    fixed_factor = try
        cholesky(xt_hi_x; check = true)
    catch
        return nothing
    end
    beta = fixed_factor \ (transpose(context.X) * (weights .* context.y))
    residual = context.y - context.X * beta
    weighted_residual = weights .* residual
    quad = dot(residual, weighted_residual)
    df = context.n - context.p
    isfinite(quad) && quad > 0 && df > 0 || return nothing
    t_hat = quad / df
    weighted_direction = weights .^ 2 .* direction
    fixed_direction = transpose(context.X) * (weighted_direction .* context.X)
    restricted_trace = dot(weights, direction) - tr(fixed_factor \ fixed_direction)
    profiled_quad_score = dot(weighted_residual, direction .* weighted_residual) / t_hat
    score = -0.5 * (restricted_trace - profiled_quad_score) / context.n
    return isfinite(score) ? score : nothing
end

function _genomic_boundary_profile(spec::AnimalModelSpec, precheck)
    n = length(spec.y)
    context = _genomic_profile_context(precheck)
    context === nothing && return (status = "boundary_unresolved", reason = "kernel_provenance_or_eigendecomposition")
    grid = collect(0.0:_GENOMIC_BOUNDARY_GRID_STEP:1.0)
    parts = [_genomic_profile_reml(context, r) for r in grid]
    any(isnothing, parts) && return (status = "boundary_unresolved", reason = "nonfinite_profile")
    values = [part.loglik for part in parts]
    interior_index = argmax(view(values, 2:(length(values) - 1))) + 1
    lower_r, upper_r = grid[interior_index - 1], grid[interior_index + 1]
    refined = try
        optimize(r -> -something(_genomic_profile_reml(context, r), (loglik = -Inf,)).loglik,
                 lower_r, upper_r; abs_tol = 1e-12)
    catch
        return (status = "boundary_unresolved", reason = "refinement_failed")
    end
    refinement = try
        (converged = Optim.converged(refined), minimizer = Optim.minimizer(refined),
         minimum = Optim.minimum(refined))
    catch
        return (status = "boundary_unresolved", reason = "refinement_failed")
    end
    _genomic_refinement_accepted(refinement.converged, refinement.minimizer,
        refinement.minimum, lower_r, upper_r, values[interior_index], n) ||
        return (status = "boundary_unresolved", reason = "refinement_failed")
    interior_r = refinement.minimizer
    interior_part = _genomic_profile_reml(context, interior_r)
    interior_part === nothing && return (status = "boundary_unresolved", reason = "refinement_failed")
    distinct_interior = _GENOMIC_BOUNDARY_EPSILON < interior_r < 1 - _GENOMIC_BOUNDARY_EPSILON
    lower_part = first(parts)
    upper_part = last(parts)
    d0 = _genomic_profile_derivative(context, 0.0)
    d1 = _genomic_profile_derivative(context, 1.0)
    (d0 === nothing || d1 === nothing) &&
        return (status = "boundary_unresolved", reason = "endpoint_derivative_failed")
    if !distinct_interior
        improves = _genomic_endpoint_adjacent_improves(
            context, interior_r, interior_part.loglik, lower_part.loglik, upper_part.loglik)
        improves === nothing &&
            return (status = "boundary_unresolved", reason = "endpoint_comparison_failed")
        improves && return (status = "boundary_unresolved", reason = "endpoint_adjacent_candidate_beats_endpoint")
    end
    classification = _genomic_boundary_classify_candidates(
        lower_part.loglik, interior_part.loglik, upper_part.loglik,
        distinct_interior, d0, d1, n)
    if classification.status == "boundary_lower"
        return (status = "boundary_lower", reason = "likelihood_and_kkt", profile_ratio = 0.0,
                exact = lower_part, d0 = d0, d1 = d1)
    elseif classification.status == "boundary_upper"
        return (status = "boundary_upper", reason = "likelihood_and_kkt", profile_ratio = 1.0,
                exact = upper_part, d0 = d0, d1 = d1)
    elseif classification.status == "interior_profile"
        return (status = "interior_profile", reason = "profile_interior", profile_ratio = interior_r,
                exact = interior_part, d0 = d0, d1 = d1)
    end
    return (status = "boundary_unresolved", reason = classification.reason)
end

function _fit_ai_reml_genomic_boundary_impl(
    spec::AnimalModelSpec;
    provenance,
    kernel = nothing,
    markers = nothing,
    marker_names = nothing,
    initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    iterations::Integer = 100,
    tol::Real = 1e-8,
    em_warmup::Integer = 0,
)
    precheck = _genomic_boundary_precheck(spec, provenance, kernel;
                                          markers = markers, marker_names = marker_names)
    precheck.ok || return _genomic_boundary_unresolved(nothing, precheck.reason)
    ai = _fit_ai_reml_diagnostics(spec; initial = initial, iterations = iterations,
                                  tol = tol, em_warmup = em_warmup)
    profile = _genomic_boundary_profile(spec, precheck)
    profile.status == "boundary_unresolved" &&
        return _genomic_boundary_unresolved(ai, profile.reason)
    if profile.status == "interior_profile"
        ratio_ai = ai.fit.variance_components.sigma_a2 /
                   (ai.fit.variance_components.sigma_a2 + ai.fit.variance_components.sigma_e2)
        oracle_components = (profile.profile_ratio * profile.exact.t_hat,
                             (1 - profile.profile_ratio) * profile.exact.t_hat)
        _genomic_boundary_variances_representable(oracle_components...) ||
            return _genomic_boundary_unresolved(ai, "interior_profile_variance_unrepresentable")
        ai_components = (ai.fit.variance_components.sigma_a2, ai.fit.variance_components.sigma_e2)
        component_ok = all(abs(a - b) <= 1e-8 + 1e-5 * abs(b) for (a, b) in zip(ai_components, oracle_components))
        ratio_ok = abs(ratio_ai - profile.profile_ratio) <= 1e-8 + 1e-5 * abs(profile.profile_ratio)
        objective_ok = abs(ai.fit.likelihood.loglik - profile.exact.loglik) / length(spec.y) <= 1e-8
        gradient_ok = _genomic_fd_log_gradient_norm(spec, ai_components...) <= 1e-8
        if ai.fit.converged && component_ok && ratio_ok && objective_ok && gradient_ok
            return (
                fit = ai.fit,
                boundary = (status = "interior", reason = "ai_interior",
                    profile_ratio = profile.profile_ratio, numerical_ratio = ratio_ai,
                    boundary_epsilon = _GENOMIC_BOUNDARY_EPSILON,
                    profile_loglik = profile.exact.loglik,
                    lower_derivative_per_observation = profile.d0,
                    upper_derivative_per_observation = profile.d1),
                ai_diagnostics = ai.diagnostics,
            )
        end
        sigma_a2, sigma_e2 = oracle_components
        _genomic_fd_log_gradient_norm(spec, sigma_a2, sigma_e2) <= 1e-8 ||
            return _genomic_boundary_unresolved(ai, "interior_profile_gradient")
        likelihood = sparse_reml_loglik(spec, sigma_a2, sigma_e2)
        all(isfinite, (likelihood.loglik, sigma_a2, sigma_e2)) ||
            return _genomic_boundary_unresolved(ai, "interior_profile_nonfinite")
        abs(likelihood.loglik - profile.exact.loglik) / length(spec.y) <= 1e-8 ||
            return _genomic_boundary_unresolved(ai, "interior_profile_objective")
        fit = AnimalModelFit(spec, likelihood, (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
                             true, "interior_rescued", ai.fit.iterations, :variance_components,
                             false, true, :estimated_ai_reml)
        return (
            fit = fit,
            boundary = (status = "interior_rescued", reason = "profile_interior",
                profile_ratio = profile.profile_ratio, numerical_ratio = profile.profile_ratio,
                boundary_epsilon = _GENOMIC_BOUNDARY_EPSILON,
                profile_loglik = profile.exact.loglik,
                lower_derivative_per_observation = profile.d0,
                upper_derivative_per_observation = profile.d1),
            ai_diagnostics = ai.diagnostics,
        )
    end
    ratio = profile.profile_ratio
    numerical_ratio = profile.status == "boundary_lower" ? _GENOMIC_BOUNDARY_EPSILON :
                      profile.status == "boundary_upper" ? 1 - _GENOMIC_BOUNDARY_EPSILON : ratio
    sigma_a2 = numerical_ratio * profile.exact.t_hat
    sigma_e2 = (1 - numerical_ratio) * profile.exact.t_hat
    _genomic_boundary_variances_representable(sigma_a2, sigma_e2) ||
        return _genomic_boundary_unresolved(ai, "boundary_variance_unrepresentable")
    likelihood = sparse_reml_loglik(spec, sigma_a2, sigma_e2)
    all(isfinite, (likelihood.loglik, sigma_a2, sigma_e2)) ||
        return _genomic_boundary_unresolved(ai, "boundary_representation_nonfinite")
    fit = AnimalModelFit(spec, likelihood, (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
                         true, profile.status, ai.fit.iterations, :variance_components,
                         false, true, :estimated_ai_reml)
    return (
        fit = fit,
        boundary = (status = profile.status, reason = profile.status,
                    profile_ratio = ratio, numerical_ratio = numerical_ratio,
                    boundary_epsilon = _GENOMIC_BOUNDARY_EPSILON,
                    profile_loglik = profile.exact.loglik,
                    lower_derivative_per_observation = profile.d0,
                    upper_derivative_per_observation = profile.d1),
        ai_diagnostics = ai.diagnostics,
    )
end

function _genomic_boundary_numerical_guard(f, ai, reason::AbstractString)
    try
        return (ok = true, result = f())
    catch err
        numerical_failure = err isa PosDefException || err isa SingularException ||
            err isa LAPACKException || err isa SparseArrays.ZeroPivotException
        numerical_failure || rethrow()
        return (ok = false, result = _genomic_boundary_unresolved(ai, reason))
    end
end

function _fit_ai_reml_genomic_boundary(
    spec::AnimalModelSpec;
    provenance,
    kernel = nothing,
    markers = nothing,
    marker_names = nothing,
    initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    iterations::Integer = 100,
    tol::Real = 1e-8,
    em_warmup::Integer = 0,
)
    guarded = _genomic_boundary_numerical_guard(
        () -> _fit_ai_reml_genomic_boundary_impl(spec; provenance = provenance,
            kernel = kernel, markers = markers, marker_names = marker_names,
            initial = initial, iterations = iterations,
            tol = tol, em_warmup = em_warmup),
        nothing, "numerical_factorization_failure")
    return guarded.result
end

# Apply the REML projection P to a vector via an MME re-solve that reuses
# `factor`: P w = (w - X b_w - Z u_w) / sigma_e2, where [b_w; u_w] solves the
# mixed-model equations with `w` in place of `y`.
function _reml_project(factor, X, Z, w, sigma_e2, nfixed)
    solution =
        factor \ vcat(transpose(X) * w ./ sigma_e2, transpose(Z) * w ./ sigma_e2)
    return (w .- X * solution[1:nfixed] .- Z * solution[(nfixed + 1):end]) ./ sigma_e2
end

# Stable additive-boundary score: K = Z*Q⁻¹*Z', Py = residual/e,
# s_a = (g'Q⁻¹g - tr(PK))/2, g = Z'Py. Stream the q columns of
# tr(Q⁻¹Z'PZ); only vectors and sparse factors are retained, never dense A,
# K, or P. This costs q MME solves and q+1 precision solves, so it is used
# only when the usual selected-inverse trace subtraction loses precision.
function _ai_reml_boundary_scores(factor, X, Z, Q, residual, a, e)
    n = size(Z, 1)
    p = size(X, 2)
    py = residual ./ e
    quadratic_a, trace_PK = _reml_streamed_component(factor, X, Z, Z, Q, py, e)
    # tr(PV) = n-p and V = a*K + e*I. Near a=0 this identity
    # computes tr(P) without the q - tr(Q*Cuu)/a cancellation.
    trace_P = ((n - p) - a * trace_PK) / e
    return 0.5 * (quadratic_a - trace_PK), 0.5 * (dot(py, py) - trace_P)
end

# Z is this component's incidence; Zfull contains EVERY random effect in
# the factor. In multi-effect fits projecting through Z alone is incorrect.
function _reml_streamed_component(factor, X, Zfull, Z, Q, py, e)
    q = size(Z, 2)
    p = size(X, 2)
    Qfactor = cholesky(Symmetric(Q); check = true)
    g = transpose(Z) * py
    quadratic_a = dot(g, Qfactor \ g)
    basis = zeros(q)
    trace_PK = 0.0
    for j in 1:q
        basis[j] = 1.0
        column = Z * (Qfactor \ basis)
        projected = _reml_project(factor, X, Zfull, column, e, p)
        trace_PK += dot(Z[:, j], projected)
        basis[j] = 0.0
    end
    return quadratic_a, trace_PK
end

# The raw variance score changes with response units and grows with sample size.
# Use a common variance scale per residual degree of freedom. A common scale,
# unlike componentwise log-variance scores, does not hide a nonzero boundary
# score merely because that component approaches zero. This certifies interior
# stationarity only; it does not introduce a closed-boundary/KKT fit path.
function _ai_reml_stationary(score_norm::Real, variance_scale::Real, df::Integer, tol::Real)
    return isfinite(score_norm) && isfinite(variance_scale) && df > 0 &&
           score_norm * (variance_scale / df) < tol
end

# AI/Newton step for the 2x2 average-information matrix (symmetric PSD); ridge
# slightly if it is near-singular so the solve stays stable near a boundary.
function _ai_newton_step(information, score)
    # Normalize before testing conditioning or adding a ridge: an absolute
    # information floor makes the step depend on the units of the response.
    information_scale = maximum(abs, information)
    isfinite(information_scale) && information_scale > 0 || return fill(NaN, length(score))
    normalized = information ./ information_scale
    detinfo = normalized[1, 1] * normalized[2, 2] - normalized[1, 2]^2
    scale = abs(normalized[1, 1]) * abs(normalized[2, 2]) + 1.0
    matrix = if detinfo <= 1e-12 * scale
        Symmetric(normalized + 1e-8 * (tr(normalized) / 2 + 1) * Matrix{Float64}(I, 2, 2))
    else
        Symmetric(normalized)
    end
    return matrix \ (score ./ information_scale)
end

"""
    henderson_mme(spec, sigma_a2, sigma_e2)

Solve Henderson's mixed-model equations for fixed effects and animal-effect
BLUPs/EBVs at supplied positive variance components.

This forms the sparse equation system
`[X'R^-1X  X'R^-1Z; Z'R^-1X  Z'R^-1Z + Ainv / sigma_a2]` with
`R = sigma_e2 I`. The coefficient matrix is symmetric positive definite by
construction, so the solve uses `cholesky(Symmetric(lhs))`, the same factor
[`sparse_reml_loglik`](@ref) and [`fit_ai_reml`](@ref) already use. A
non-positive-definite coefficient matrix throws `PosDefException`. It is a
supplied-variance solver and does not optimize variance components.
"""
function henderson_mme(spec::AnimalModelSpec, sigma_a2::Real, sigma_e2::Real)
    sigma_a2 = _likelihood_positive("sigma_a2", sigma_a2; precision = true)
    sigma_e2 = _likelihood_positive("sigma_e2", sigma_e2; precision = true)
    original_spec = spec
    spec, _ = _likelihood_validated_spec(spec; supplied = true)
    result_spec = _likelihood_result_spec(original_spec, spec)

    lhs, rhs, _ = _sparse_mme_system(spec, sigma_a2, sigma_e2)
    solution = cholesky(Symmetric(lhs); check = true) \ rhs
    _likelihood_check_finite("MME solution", solution)
    nfixed = size(spec.X, 2)
    beta = Vector{Float64}(solution[1:nfixed])
    animal_effects = BreedingValues(
        collect(spec.ids),
        Vector{Float64}(solution[(nfixed + 1):end]),
    )

    return HendersonMMEResult(
        result_spec,
        beta,
        animal_effects,
        Float64(sigma_a2),
        Float64(sigma_e2),
    )
end

"""
    metafounder_animal_model(y, X, Z, pedigree, group_of, Gamma, sigma_a2, sigma_e2;
                             ids = pedigree.ids)

Supplied-variance Gaussian animal-model BLUP under a metafounder-augmented
relationship `A^Γ` (#53, Legarra et al. 2015). Builds the descriptive animal-only
metafounder precision `inv(A^Γ)` via [`metafounder_relationship_inverse`](@ref) and
solves the standard Henderson MME ([`henderson_mme`](@ref)) at supplied variance
components, returning the `HendersonMMEResult`. At `Γ = 0` this reduces EXACTLY to
the classical animal model (`metafounder_relationship_inverse → pedigree_inverse`),
so the fixed effects and EBVs match `henderson_mme` with `pedigree_inverse`.

SUPPLIED-variance and SUPPLIED-`Γ` only — neither `Γ` nor the variance components is
estimated. This is the animal-only BLUP under `A^Γ`; the combined system with
explicit metafounder effects ([`metafounder_inverse`](@ref)) is a separate path, and
there is no R-facing model-spec or bridge payload.
"""
function metafounder_animal_model(y::AbstractVector, X::AbstractMatrix, Z::AbstractMatrix,
        pedigree::Pedigree, group_of, Gamma::AbstractMatrix,
        sigma_a2::Real, sigma_e2::Real; ids = pedigree.ids)
    Ainv = metafounder_relationship_inverse(pedigree, group_of, Gamma)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ids)
    return henderson_mme(spec, sigma_a2, sigma_e2)
end

"""
    two_effect_mme(y, X, Z1, Ainv1, Z2, Ainv2, sigma1, sigma2, sigma_e2;
                   ids1 = nothing, ids2 = nothing)

Supplied-variance Henderson solve of a Gaussian model with **two independent
random effects**:

    y = X·β + Z1·u1 + Z2·u2 + e,
    u1 ~ N(0, sigma1·A1),  u2 ~ N(0, sigma2·A2),  e ~ N(0, sigma_e2·I),

with relationship inverses `Ainv1 = A1⁻¹`, `Ainv2 = A2⁻¹`. The mixed-model
equations carry the block-diagonal precision `blockdiag(Ainv1/sigma1,
Ainv2/sigma2)` for the stacked random effect `[u1; u2]`.

This is the general engine kernel for the standard two-random-effect
quantitative-genetic models: repeatability / permanent environment (`Z2 = Z1`,
`A2 = I`; see [`repeatability_mme`](@ref)), common environment (`Z2` = group
incidence, `A2 = I`), and maternal-environment (`Z2` = dam incidence, `A2 = I`).
Experimental, supplied-variance, engine-internal — it does not estimate variances
and does not cover correlated direct–maternal genetic effects (which need a 2×2
genetic covariance). Returns `(beta, effect1, effect2, variance_components)`.
"""
function two_effect_mme(
    y::AbstractVector,
    X::AbstractMatrix,
    Z1::AbstractMatrix,
    Ainv1::AbstractMatrix,
    Z2::AbstractMatrix,
    Ainv2::AbstractMatrix,
    sigma1::Real,
    sigma2::Real,
    sigma_e2::Real;
    ids1 = nothing,
    ids2 = nothing,
)
    sigma1 = _likelihood_positive("sigma1", sigma1; precision = true)
    sigma2 = _likelihood_positive("sigma2", sigma2; precision = true)
    sigma_e2 = _likelihood_positive("sigma_e2", sigma_e2; precision = true)
    n = length(y)
    size(X, 1) == n || throw(ArgumentError("X must have one row per record"))
    size(Z1, 1) == n || throw(ArgumentError("Z1 must have one row per record"))
    size(Z2, 1) == n || throw(ArgumentError("Z2 must have one row per record"))
    n1 = size(Ainv1, 1)
    n2 = size(Ainv2, 1)
    size(Ainv1, 2) == n1 || throw(ArgumentError("Ainv1 must be square"))
    size(Ainv2, 2) == n2 || throw(ArgumentError("Ainv2 must be square"))
    size(Z1, 2) == n1 || throw(ArgumentError("Z1 columns must match Ainv1 dimensions"))
    size(Z2, 2) == n2 || throw(ArgumentError("Z2 columns must match Ainv2 dimensions"))
    e1ids = ids1 === nothing ? collect(1:n1) : collect(ids1)
    e2ids = ids2 === nothing ? collect(1:n2) : collect(ids2)
    length(e1ids) == n1 || throw(ArgumentError("ids1 length must match Ainv1 dimensions"))
    length(e2ids) == n2 || throw(ArgumentError("ids2 length must match Ainv2 dimensions"))

    yv, Xs = _likelihood_design(y, X; method = :ML)
    Z1s, A1, _ = _likelihood_random_inputs(Z1, Ainv1, n, 1)
    Z2s, A2, _ = _likelihood_random_inputs(Z2, Ainv2, n, 2)
    e1ids = _likelihood_effect_ids(e1ids, n1, "ids1")
    e2ids = _likelihood_effect_ids(e2ids, n2, "ids2")
    rp = inv(Float64(sigma_e2))
    Zf = hcat(Z1s, Z2s)
    Ginv = blockdiag(A1 .* inv(Float64(sigma1)), A2 .* inv(Float64(sigma2)))
    Xt = transpose(Xs)
    Zft = transpose(Zf)
    nfixed = size(Xs, 2)
    lhs = [
        rp * (Xt * Xs) rp * (Xt * Zf)
        rp * (Zft * Xs) rp * (Zft * Zf) + Ginv
    ]
    rhs = vcat(rp * (Xt * yv), rp * (Zft * yv))
    _likelihood_check_finite("MME coefficient matrix", lhs)
    _likelihood_check_finite("MME right-hand side", rhs)
    solution = lhs \ rhs
    _likelihood_check_finite("MME solution", solution)
    beta = Vector{Float64}(solution[1:nfixed])
    u1 = Vector{Float64}(solution[(nfixed + 1):(nfixed + n1)])
    u2 = Vector{Float64}(solution[(nfixed + n1 + 1):(nfixed + n1 + n2)])
    return (
        beta = beta,
        effect1 = (ids = e1ids, values = u1),
        effect2 = (ids = e2ids, values = u2),
        variance_components = (
            sigma1 = Float64(sigma1),
            sigma2 = Float64(sigma2),
            sigma_e2 = Float64(sigma_e2),
        ),
    )
end

"""
    repeatability_mme(y, X, Z, Ainv, sigma_a2, sigma_pe2, sigma_e2; ids = nothing)

Supplied-variance Henderson solve of the repeatability / permanent-environment
animal model with repeated records:

    y = X·β + Z·a + Z·pe + e,
    a ~ N(0, sigma_a2·A),  pe ~ N(0, sigma_pe2·I),  e ~ N(0, sigma_e2·I),

where `Z` is the record→animal incidence (shared by the additive genetic effect
`a` and the permanent-environment effect `pe`), and `Ainv` is the relationship
inverse. The mixed-model equations carry a block-diagonal relationship precision
`blockdiag(Ainv/sigma_a2, I/sigma_pe2)` for the stacked random effect `[a; pe]`.

This is the first Phase-3 (standard quantitative-genetic) engine slice: a
supplied-variance MME solve (it does **not** estimate the variance components),
the analogue of [`henderson_mme`](@ref) for two random effects. Experimental and
engine-internal; the R `permanent()` / repeatability model-spec mapping and REML
estimation of the three variance components are coordinated separately and not
part of this function. Returns a `NamedTuple`
`(beta, animal_effects, permanent_effects, variance_components)`. Identifiability
of `a` vs `pe` requires repeated records (animals with more than one record).
"""
function repeatability_mme(
    y::AbstractVector,
    X::AbstractMatrix,
    Z::AbstractMatrix,
    Ainv::AbstractMatrix,
    sigma_a2::Real,
    sigma_pe2::Real,
    sigma_e2::Real;
    ids = nothing,
)
    na = size(Ainv, 1)
    # repeatability = the two-effect model with the permanent-environment effect
    # sharing Z and carrying an identity relationship (A2 = I).
    result = two_effect_mme(
        y, X, Z, Ainv, Z, sparse(1.0I, na, na),
        sigma_a2, sigma_pe2, sigma_e2; ids1 = ids, ids2 = ids,
    )
    return (
        beta = result.beta,
        animal_effects = result.effect1,
        permanent_effects = result.effect2,
        variance_components = (
            sigma_a2 = Float64(sigma_a2),
            sigma_pe2 = Float64(sigma_pe2),
            sigma_e2 = Float64(sigma_e2),
        ),
    )
end

# ---------------------------------------------------------------------------
# REML log-likelihood conventions (#365)
#
# Dense multi-effect / two-effect / repeatability objectives omit the Gaussian
# normalising term −½(n−p)log(2π). Sparse Henderson paths
# (`sparse_reml_loglik`, `fit_ai_reml`, `sparse_multi_reml_loglik`,
# `fit_sparse_multi_effect_aireml`) and `gaussian_loglik` include it. Absolute
# loglik values therefore differ by exactly ½(n−p)log(2π); variance-component
# optima are unaffected. AIC / LRT across estimators is only valid after both
# sides are placed on the same convention via `comparable_loglik`.
# ---------------------------------------------------------------------------

"""Package-wide full-constant REML loglik (`−½[(n−p)log(2π) + …]`). See #365."""
const LOGLIK_CONVENTION_FULL = :reml_full_constant

"""Dense multi-effect / two-effect / repeatability REML loglik (omits `(n−p)log(2π)`). See #365."""
const LOGLIK_CONVENTION_OMIT_2PI = :reml_omit_2pi

"""
    reml_full_constant_offset(n, p) -> Float64

Additive term that converts an `:reml_omit_2pi` log-likelihood into the
`:reml_full_constant` scale: `−½(n−p)log(2π)`. Zero when `n == p` (degenerate
REML). Exact identity behind HSquared.jl #365.
"""
reml_full_constant_offset(n::Integer, p::Integer) = -0.5 * (n - p) * log(2 * pi)

"""
    loglik_convention_fields(convention, n, p) -> NamedTuple

Self-describing loglik metadata for fit results. `loglik_full_constant_offset`
is the number to **add** to the returned `loglik` to reach
`LOGLIK_CONVENTION_FULL` (already `0.0` when `convention` is full).
`loglik_comparable_across_routes` is `true` only for the full-constant
convention — dense omit-2π results are explicitly non-comparable to sparse /
`gaussian_loglik` without conversion.
"""
function loglik_convention_fields(convention::Symbol, n::Integer, p::Integer)
    convention === LOGLIK_CONVENTION_FULL || convention === LOGLIK_CONVENTION_OMIT_2PI ||
        throw(ArgumentError(
            "loglik convention must be :reml_full_constant or :reml_omit_2pi, got $(repr(convention))",
        ))
    offset = convention === LOGLIK_CONVENTION_OMIT_2PI ?
        reml_full_constant_offset(n, p) : 0.0
    return (
        loglik_convention = convention,
        loglik_full_constant_offset = offset,
        loglik_comparable_across_routes = convention === LOGLIK_CONVENTION_FULL,
    )
end

"""
    comparable_loglik(fit) -> Float64

Return `fit.loglik` on the package-wide `LOGLIK_CONVENTION_FULL` scale,
using `fit.loglik_full_constant_offset` when present. Use this (not raw
`loglik`) for AIC / BIC / LRT that span dense and sparse multi-effect /
repeatability routes (#365). Throws if the fit does not carry convention
metadata.
"""
function comparable_loglik(fit)
    hasproperty(fit, :loglik) ||
        throw(ArgumentError("comparable_loglik requires a fit with a `loglik` field"))
    hasproperty(fit, :loglik_full_constant_offset) ||
        throw(ArgumentError(
            "comparable_loglik requires `loglik_full_constant_offset` on the fit " *
            "(HSquared.jl #365 convention metadata); raw `loglik` may omit −½(n−p)log(2π)",
        ))
    return Float64(fit.loglik) + Float64(fit.loglik_full_constant_offset)
end

# Dense REML log-likelihood and BLUPs for a general two-independent-random-effect
# model: V = sigma1·(Z1 A1 Z1') + sigma2·(Z2 A2 Z2') + sigma_e2·I (validation-scale,
# forms the n×n marginal covariance). `A1`, `A2` are dense relationship matrices.
# Absolute value uses `LOGLIK_CONVENTION_OMIT_2PI` (no `(n−p)log(2π)` term).
function _try_positive_exp(values)
    transformed = exp.(values)
    return all(isfinite, transformed) && all(>(0), transformed) ? transformed : nothing
end

function _two_effect_dense(y, X, Z1, A1, Z2, A2, sigma1, sigma2, sigma_e2)
    return _two_effect_dense_pre(y, X, Z1, A1, Z1 * A1 * transpose(Z1),
                                 Z2, A2, Z2 * A2 * transpose(Z2), sigma1, sigma2, sigma_e2)
end

# Same as `_two_effect_dense` with `G1 = Z1*A1*Z1'`, `G2 = Z2*A2*Z2'` supplied: they do not
# depend on the variances, so the REML optimiser builds them once (#415).
function _two_effect_dense_pre(y, X, Z1, A1, G1, Z2, A2, G2, sigma1, sigma2, sigma_e2)
    n = length(y)
    V = Symmetric(
        sigma1 .* G1 .+
        sigma2 .* G2 .+
        sigma_e2 .* Matrix(1.0I, n, n),
    )
    _likelihood_check_finite("marginal covariance", V)
    Vf = cholesky(V)
    ViX = Vf \ Matrix(X)
    XtViX = cholesky(Symmetric(transpose(X) * ViX))
    beta = XtViX \ (transpose(X) * (Vf \ y))
    r = y .- X * beta
    Vir = Vf \ r
    loglik = -0.5 * (logdet(Vf) + logdet(XtViX) + dot(r, Vir))
    u1 = sigma1 .* (A1 * (transpose(Z1) * Vir))
    u2 = sigma2 .* (A2 * (transpose(Z2) * Vir))
    _likelihood_result_finite(loglik, beta, u1, u2)
    return loglik, Vector{Float64}(beta), u1, u2
end

const _TWO_EFFECT_UNIT_START_OFF_SCALE_MSG =
    "two-effect starts are (sigma1, sigma2, sigma_e2) = (1, 1, 1) (passed explicitly; " *
    "the default start is scale-aware). " *
    "NelderMead from that unit-scale start can stop at a wrong near-zero-h2 " *
    "point when the response variance is far from 1, still with converged = true. " *
    "Pass initial on the scale of y, or rescale y. REML itself is " *
    "scale-equivariant; the green flag is not."

function _two_effect_unit_start_off_scale(y, sigma1, sigma2, sigma_e2)
    sigma1 == 1.0 && sigma2 == 1.0 && sigma_e2 == 1.0 || return false
    n = length(y)
    n < 2 && return false
    μ = 0.0
    for yi in y
        μ += Float64(yi)
    end
    μ /= n
    ss = 0.0
    for yi in y
        d = Float64(yi) - μ
        ss += d * d
    end
    v = ss / (n - 1)
    return isfinite(v) && (v >= 100.0 || (v > 0 && v <= 1e-4))
end

# Scale-aware default start for the dense two-effect and repeatability fitters
# (HSquared.jl #413): half of the response variance to the residual, the other half
# split evenly over the `K` random effects, the same rule as
# `fit_sparse_multi_effect_aireml(...; initial = :auto)`. REML is scale-equivariant,
# so a start that scales with `var(y)` makes the whole NelderMead path scale
# equivariant (the start moves by exactly `log(c^2)` when `y` is multiplied by `c`).
# A constant, non-finite or single-record response has no usable variance and falls
# back to the unit start, so the fitter's own validation reports the real problem.
function _scale_aware_start(y, K::Integer)
    n = length(y)
    n >= 2 || return ones(Float64, K + 1)
    μ = 0.0
    for yi in y
        μ += Float64(yi)
    end
    μ /= n
    ss = 0.0
    for yi in y
        d = Float64(yi) - μ
        ss += d * d
    end
    v = ss / (n - 1)
    (isfinite(v) && v > 0) || return ones(Float64, K + 1)
    return vcat(fill(0.5 * v / K, K), 0.5 * v)
end

"""
    fit_two_effect_reml(y, X, Z1, Ainv1, Z2, Ainv2; initial, iterations = 200,
                        ids1 = nothing, ids2 = nothing)

REML estimation of the variance components `(sigma1, sigma2, sigma_e2)` of the
general two-independent-random-effect model (see [`two_effect_mme`](@ref)), by
maximizing the dense two-effect REML log-likelihood (NelderMead). Covers
common-environment (`c² = ratio2`) and maternal-environment variance estimation.

Returns a `NamedTuple` with `variance_components`, `ratio1 = sigma1/total`,
`ratio2 = sigma2/total`, `beta`, the two BLUPs, `loglik`, and `converged`,
plus #365 convention fields (`loglik_convention = :reml_omit_2pi`,
`loglik_full_constant_offset`, `loglik_comparable_across_routes = false`).
Raw `loglik` omits `−½(n−p)log(2π)`; use `comparable_loglik` before
AIC / LRT against sparse / `gaussian_loglik` routes.

Experimental, dense/validation-scale, REML-only; uncertainty intervals and the R
model-spec mapping are not part of this function. On small data the optimum can
sit on a boundary (a variance → 0).

`converged` needs the NelderMead simplex rule (the objective spread fell below
`g_tol`) and the shared gradient and curvature check at the optimum
(HSquared.jl #424): a flat or negative direction of the REML surface reports
`converged = false`. It is not a multi-start check.
When the two random effects are linearly dependent on the residual (the usual
animal + dam case where each dam has one sire, so A = 0.5 I + 0.5 D among
phenotyped animals), only two combinations of (Va, Vdam, Ve) are identified.
Different starts can then return different h2 values at the same log-likelihood,
and the curvature check reports `converged = false` on that exact ridge.
Read `ratio1` as one point on that ridge, not a unique heritability
(HSquared.jl #416).

Default start (`initial = nothing`) is scale-aware: `sigma_e2 = var(y) / 2` and
`sigma1 = sigma2 = var(y) / 4`. REML is scale-equivariant, but NelderMead from a
fixed unit-scale start `(1, 1, 1)` can stop at a wrong near-zero-h2 point when
`var(y)` is far from 1, still with `converged = true` (HSquared.jl #413); the
scale-aware start removes that. A constant response falls back to `(1, 1, 1)`.
An explicit `initial` is used as given, and the fitter still warns when
`(1, 1, 1)` is passed with `var(y)` far from 1. Recorded recovery evidence used
the unit-scale start; the `sim/` harnesses pass it explicitly.
"""
function fit_two_effect_reml(
    y::AbstractVector,
    X::AbstractMatrix,
    Z1::AbstractMatrix,
    Ainv1::AbstractMatrix,
    Z2::AbstractMatrix,
    Ainv2::AbstractMatrix;
    initial = nothing,
    iterations::Integer = 200,
    ids1 = nothing,
    ids2 = nothing,
)
    return _fit_two_effect_reml_dense(y, X, Z1, Ainv1, Z2, Ainv2; initial = initial,
        iterations = iterations, ids1 = ids1, ids2 = ids2).fit
end

# The fit plus the dense inputs it built, so a refitting interval reuses `A1`/`A2`
# instead of inverting `Ainv1`/`Ainv2` again (#411).
function _fit_two_effect_reml_dense(
    y::AbstractVector,
    X::AbstractMatrix,
    Z1::AbstractMatrix,
    Ainv1::AbstractMatrix,
    Z2::AbstractMatrix,
    Ainv2::AbstractMatrix;
    initial = nothing,
    iterations::Integer = 200,
    ids1 = nothing,
    ids2 = nothing,
)
    if initial === nothing
        s0 = _scale_aware_start(y, 2)
        initial = (sigma1 = s0[1], sigma2 = s0[2], sigma_e2 = s0[3])
    end
    starts = [_likelihood_positive("initial sigma1", initial.sigma1), _likelihood_positive("initial sigma2", initial.sigma2), _likelihood_positive("initial sigma_e2", initial.sigma_e2)]
    iterations >= 1 || throw(ArgumentError("iterations must be at least 1"))
    if _two_effect_unit_start_off_scale(y, starts[1], starts[2], starts[3])
        @warn _TWO_EFFECT_UNIT_START_OFF_SCALE_MSG
    end
    n = length(y)
    size(X, 1) == n || throw(ArgumentError("X must have one row per record"))
    size(Z1, 1) == n || throw(ArgumentError("Z1 must have one row per record"))
    size(Z2, 1) == n || throw(ArgumentError("Z2 must have one row per record"))
    n1 = size(Ainv1, 1)
    n2 = size(Ainv2, 1)
    size(Ainv1, 2) == n1 || throw(ArgumentError("Ainv1 must be square"))
    size(Ainv2, 2) == n2 || throw(ArgumentError("Ainv2 must be square"))
    size(Z1, 2) == n1 || throw(ArgumentError("Z1 columns must match Ainv1 dimensions"))
    size(Z2, 2) == n2 || throw(ArgumentError("Z2 columns must match Ainv2 dimensions"))
    e1ids = ids1 === nothing ? collect(1:n1) : collect(ids1)
    e2ids = ids2 === nothing ? collect(1:n2) : collect(ids2)
    length(e1ids) == n1 || throw(ArgumentError("ids1 length must match Ainv1 dimensions"))
    length(e2ids) == n2 || throw(ArgumentError("ids2 length must match Ainv2 dimensions"))

    yv, Xs = _likelihood_design(y, X)
    Z1s, Q1, _ = _likelihood_random_inputs(Z1, Ainv1, n, 1)
    Z2s, Q2, _ = _likelihood_random_inputs(Z2, Ainv2, n, 2)
    A1 = _dense_relationship_covariance(Q1)
    A2 = _dense_relationship_covariance(Q2)
    Xd = Matrix{Float64}(Xs)
    Z1d = Matrix{Float64}(Z1s)
    Z2d = Matrix{Float64}(Z2s)
    e1ids = _likelihood_effect_ids(e1ids, n1, "ids1")
    e2ids = _likelihood_effect_ids(e2ids, n2, "ids2")
    _warn_weak_identifiability((Z1d, Z2d), (A1, A2), n, ("effect 1", "effect 2"))
    G1 = Z1d * A1 * transpose(Z1d)
    G2 = Z2d * A2 * transpose(Z2d)
    function objective(p)
        variances = _try_positive_exp(p)
        variances === nothing && return Inf
        try
            value = -_two_effect_dense_pre(yv, Xd, Z1d, A1, G1, Z2d, A2, G2, variances...)[1]
            return isfinite(value) ? value : Inf
        catch err
            _likelihood_proposal_failure(err) && return Inf
            rethrow()
        end
    end
    p0 = log.(starts)
    result = optimize(objective, p0, NelderMead(), Optim.Options(iterations = iterations))
    isfinite(Optim.minimum(result)) || throw(ArgumentError("two-effect optimizer did not find a finite objective"))
    converged = _nelder_mead_converged(objective, result;
                                       free = _nelder_mead_interior(exp.(Optim.minimizer(result))))
    variances = _try_positive_exp(Optim.minimizer(result))
    variances === nothing && throw(ArgumentError("two-effect optimizer did not return finite positive variances"))
    sigma1, sigma2, sigma_e2 = variances
    loglik, beta, u1, u2 = _two_effect_dense(yv, Xd, Z1d, A1, Z2d, A2, sigma1, sigma2, sigma_e2)
    total = sigma1 + sigma2 + sigma_e2
    isfinite(total) && total > 0 || throw(ArgumentError("two-effect optimizer returned a nonfinite total variance"))
    p = size(Xd, 2)
    fit = merge((
        variance_components = (sigma1 = sigma1, sigma2 = sigma2, sigma_e2 = sigma_e2),
        ratio1 = sigma1 / total,
        ratio2 = sigma2 / total,
        beta = beta,
        effect1 = (ids = e1ids, values = u1),
        effect2 = (ids = e2ids, values = u2),
        loglik = loglik,
        converged = converged,
    ), loglik_convention_fields(LOGLIK_CONVENTION_OMIT_2PI, n, p))
    fit = _flat_ridge_annotate(fit, _flat_ridge_gram_check((G1, G2)),
        [sigma1, sigma2, sigma_e2], ("effect 1", "effect 2", "residual"))
    return (fit = fit, dense = (yv = yv, Xd = Xd, Z1d = Z1d, A1 = A1, Z2d = Z2d, A2 = A2))
end

# One variance ratio `theta[keep_num] / total` and its logit-delta CI from the
# supplied REML observed-information matrix `info` (the central FD Hessian of the
# REML loglik at the optimum, negated). `theta` is the full length-`d` variance
# vector `[σ_1², …, σ_{d-1}², σ_e²]` (`d = 3` for the two-effect model, `d = K+1`
# for the K-effect model) and `keep_num` is the numerator component. Components
# whose variance is a negligible fraction of the total are BOUNDARY components:
# they are dropped from `info` while held fixed at their supplied values. The
# reported ratio retains the full denominator; only its active coordinates vary.
# At an exact zero component this is conditional information at zero, so a ratio built on
# a non-boundary numerator (e.g. `ratio1` when only σ2²→0) still gets a valid
# interval — this is what makes the σ2²=0 reduction match `heritability_interval`.
# A ratio whose OWN numerator or whose total-defining denominator is degenerate is
# flagged and returns a NaN CI (never a spuriously tight interval).
function _validate_boundary_tol(boundary_tol::Real)
    (isfinite(boundary_tol) && boundary_tol >= 0) ||
        throw(ArgumentError("boundary_tol must be finite and nonnegative"))
    return boundary_tol
end

# Invalid user controls are errors, distinct from unavailable boundary information.
function _validate_uncertainty_fd_step(fd_step::Real)
    (isfinite(fd_step) && fd_step > 0) ||
        throw(ArgumentError("fd_step must be finite and positive"))
    step = Float64(fd_step)
    (isfinite(step) && step > 0) ||
        throw(ArgumentError("fd_step must remain finite and positive after Float64 conversion"))
    return step
end

function _uncertainty_component_steps(theta::AbstractVector, fd_step::Real)
    step = _validate_uncertainty_fd_step(fd_step)
    component_scale = maximum(abs, theta)
    (isfinite(component_scale) && component_scale > 0) ||
        throw(ArgumentError("variance components must have a finite positive scale"))
    h = step .* max.(abs.(theta), 1e-3 * component_scale)
    all(x -> isfinite(x) && x > 0, h) ||
        throw(ArgumentError("fd_step must produce finite positive component steps"))
    return h
end

# Covariance parameters use `_COV_STEP_FACTOR * fd_step` on the own-trait scale,
# so the default `fd_step = 1e-4` gives a relative step of 1e-3. Variances keep
# the plain relative step.
const _COV_STEP_FACTOR = 10.0

# Direct-maternal steps. Variances and the residual use the shared rule. The
# covariance sigma_dm (index 3) takes `_COV_STEP_FACTOR * fd_step` times the
# own-trait scale sqrt(sigma_ad * sigma_am), so a covariance near zero is not
# stepped by about 1e-7.
function _direct_maternal_component_steps(theta::AbstractVector, fd_step::Real)
    h = _uncertainty_component_steps(theta, fd_step)
    scale = sqrt(theta[1] * theta[2])
    h[3] = _COV_STEP_FACTOR * Float64(fd_step) * scale
    all(x -> isfinite(x) && x > 0, h) ||
        throw(ArgumentError("fd_step must produce finite positive component steps"))
    return h
end

function _uncertainty_variance_vector(sigmas::AbstractVector, sigma_e2::Real, K::Integer)
    length(sigmas) == K || throw(ArgumentError("sigmas length must match number of effects"))
    all(s -> s isa Real && isfinite(s) && s > 0, sigmas) ||
        throw(ArgumentError("all sigmas must be finite and positive"))
    (isfinite(sigma_e2) && sigma_e2 > 0) ||
        throw(ArgumentError("sigma_e2 must be finite and positive"))
    ss = Float64.(collect(sigmas))
    all(s -> isfinite(s) && s > 0, ss) ||
        throw(ArgumentError("all sigmas must remain finite and positive after Float64 conversion"))
    se = Float64(sigma_e2)
    (isfinite(se) && se > 0) ||
        throw(ArgumentError("sigma_e2 must remain finite and positive after Float64 conversion"))
    theta = vcat(ss, se)
    isfinite(sum(theta)) || throw(ArgumentError("total variance must be finite after Float64 conversion"))
    return theta
end

function _validate_uncertainty_selection(which, K::Integer)
    applicable(iterate, which) ||
        throw(ArgumentError("which must be a nonempty collection of unique integer component indices"))
    idx = collect(which)
    isempty(idx) && throw(ArgumentError("which must select at least one component"))
    all(i -> i isa Integer && !(i isa Bool) && 1 <= i <= K, idx) ||
        throw(ArgumentError("which must contain integer component indices 1..$K; Boolean values are invalid"))
    allunique(idx) || throw(ArgumentError("which must contain unique component indices"))
    return Int.(idx)
end

function _ratio_delta_ci(info::AbstractMatrix, theta::AbstractVector,
                         keep_num::Integer, level::Real, boundary_tol::Real)
    boundary_tol = _validate_boundary_tol(boundary_tol)
    d = length(theta)
    total = sum(theta)
    ratio = theta[keep_num] / total
    # which of the d components sit on the boundary (σ_i / total ≈ 0)
    on_boundary = [theta[i] / total <= boundary_tol for i in 1:d]
    # the numerator itself at the boundary → the ratio is ≈ 0, no informative CI
    if on_boundary[keep_num]
        return (estimate = ratio, lower = NaN, upper = NaN, se = NaN,
                lower_clamped = false, upper_clamped = false, boundary = true)
    end
    keep = [i for i in 1:d if !on_boundary[i]]
    # need at least the numerator + one other component to define a ratio interval
    if length(keep) < 2
        return (estimate = ratio, lower = NaN, upper = NaN, se = NaN,
                lower_clamped = false, upper_clamped = false, boundary = true)
    end
    sub = Symmetric(Matrix(info)[keep, keep])
    isposdef(sub) ||
        return (estimate = ratio, lower = NaN, upper = NaN, se = NaN,
                lower_clamped = false, upper_clamped = false, boundary = true)
    covar = inv(sub)
    # delta-method gradient of ratio = θ[keep_num]/Σθ wrt the KEPT components only
    # Inactive components stay in total and are held fixed at their supplied values.
    g = [k == keep_num ? (total - theta[keep_num]) / total^2 :
                         -theta[keep_num] / total^2 for k in keep]
    se = sqrt(max(dot(g, covar * g), 0.0))
    (0 < ratio < 1 && isfinite(se) && se > 0) ||
        return (estimate = ratio, lower = NaN, upper = NaN, se = se,
                lower_clamped = false, upper_clamped = false, boundary = true)
    z = _standard_normal_quantile((1 + level) / 2)
    eta = log(ratio / (1 - ratio))
    se_eta = se / (ratio * (1 - ratio))
    lower = 1 / (1 + exp(-(eta - z * se_eta)))
    upper = 1 / (1 + exp(-(eta + z * se_eta)))
    # logit keeps endpoints in (0, 1); flag if they reach the numerical rails
    return (estimate = ratio, lower = lower, upper = upper, se = se,
            lower_clamped = lower <= 1e-6, upper_clamped = upper >= 1 - 1e-6,
            boundary = false)
end

# Observed REML information = −Hessian of the REML loglik `f` at the variance
# vector `theta` (length `d`), by central finite differences with a
# component-relative step `fd_step · max(|θ_i|, 1e-3 max_j |θ_j|)`. Shared by
# the two-effect and K-effect ratio-interval paths.
#
# PERFORMANCE. The loop runs the UPPER TRIANGLE only (`j in i:d`) and mirrors
# each cell, cutting `4·d²` evaluations of `f` to `4·d·(d+1)/2` — at `d = K+1 = 3`
# (the animal + permanent-environment fit), 36 evaluations to 24. The result is
# BITWISE UNCHANGED, for two reasons that are worth stating because neither is
# obvious:
#   * the return is `Symmetric(-H)`, which reads the upper triangle, so the
#     `i > j` cells were computed and then DISCARDED;
#   * for `i ≠ j` the `(j, i)` cell perturbs the same two coordinates as `(i, j)`,
#     and because `ei` and `ej` touch disjoint components, `theta + ei + ej` is
#     bitwise equal whichever order the two vectors are added in. So mirroring
#     reproduces the discarded cell exactly rather than approximating it.
# The DIAGONAL is deliberately left alone. Its four points are `(θ±h)±h`, not
# `θ` and `θ±2h`: collapsing the two middle points to `θ` would be one fewer
# evaluation per diagonal cell but is NOT value-preserving — measured, it moves
# the covariance by ~6e-5 relative, because the `4·h_i·h_j ≈ 1.4e-8` divisor
# amplifies the ~1e-11 absolute noise in a REML log-likelihood of order 2e4.
# That noise floor is a property of this estimand (see the `fd_step` caveat on
# `multi_effect_variance_component_covariance`), not of the loop.
function _reml_fd_information(f, theta::AbstractVector, fd_step::Real)
    fd_step = _validate_uncertainty_fd_step(fd_step)
    d = length(theta)
    d >= 1 || throw(ArgumentError("variance vector must be nonempty"))
    theta = _uncertainty_variance_vector(theta[1:end-1], theta[end], d - 1)
    h = _uncertainty_component_steps(theta, fd_step)
    H = zeros(d, d)
    for i in 1:d, j in i:d
        ei = zeros(d); ei[i] = h[i]
        ej = zeros(d); ej[j] = h[j]
        H[i, j] = (f(theta + ei + ej) - f(theta + ei - ej) -
                   f(theta - ei + ej) + f(theta - ei - ej)) / (4 * h[i] * h[j])
        H[j, i] = H[i, j]
    end
    return Symmetric(-H)
end

"""
    two_effect_ratio_interval(y, X, Z1, Ainv1, Z2, Ainv2; level = 0.95,
                              which = :both, initial = ..., iterations = 200,
                              ids1 = nothing, ids2 = nothing, fd_step = 1e-4,
                              boundary_tol = 1e-6)
    two_effect_ratio_interval(fit, y, X, Z1, Ainv1, Z2, Ainv2; level = 0.95,
                              which = :both, fd_step = 1e-4, boundary_tol = 1e-6)

Asymptotic delta-method confidence interval(s) for the variance ratios of the
general two-effect REML model ([`fit_two_effect_reml`](@ref)):

    ratio1 = σ1² / (σ1² + σ2² + σe²),   ratio2 = σ2² / (σ1² + σ2² + σe²)

(e.g. `h²` and `c²` / `m²` for a common-environment / maternal model). Fits by
REML, forms the observed information as the central finite-difference Hessian of
the two-effect REML log-likelihood (`_two_effect_dense`) at the optimum, and
applies the delta method on the logit scale (so each interval lies in
`(0, 1)`) — the same machinery as [`repeatability_interval`](@ref) and
[`heritability_interval`](@ref) `method = :delta`.

`which` selects which ratio(s) to build an interval for (`:both`, `:ratio1`, or
`:ratio2`); the unrequested ratio still reports its point `estimate` with a `NaN`
interval. Returns a `NamedTuple` `(ratio1, ratio2, level, converged)` where each
of `ratio1`/`ratio2` is `(estimate, lower, upper, se, lower_clamped,
upper_clamped, boundary)`.

Boundary honesty: when a component sits on the variance boundary (σ → 0, i.e.
`σ_i / total ≤ boundary_tol`) the ratio built on it is flagged `boundary = true`
with a `NaN` interval — never a spuriously tight CI. A ratio built on a
non-boundary numerator drops the degenerate component and uses the corresponding
information sub-block conditional on that component held at its supplied value.
The reported ratio and its gradient retain the full denominator, so e.g. `ratio1` remains well-defined when only
`σ2² → 0`; in that reduction it recovers [`heritability_interval`](@ref) on the
underlying animal model. `converged` is carried from the REML fit.

The second form takes an ALREADY-FITTED [`fit_two_effect_reml`](@ref) result
(`fit`) with the same `y, X, Z1, Ainv1, Z2, Ainv2` it was fitted on and does NOT
refit; only the finite-difference information at `fit.variance_components` is
computed. The first form repeats the whole dense Nelder-Mead fit (#411), so a
caller that has just fitted should use the second. The fit must come from these
inputs; this is not checked.

Experimental, asymptotic, delta-method, REML only; the interval is a large-sample
approximation and is NOT coverage-calibrated — on small samples the REML surface
is flat and the interval is unreliable (the parametric bootstrap,
`bootstrap_variance_component_interval`, is the only finite-sample-aware path). No
calibrated coverage is claimed.
"""
function two_effect_ratio_interval(
    y::AbstractVector, X::AbstractMatrix, Z1::AbstractMatrix, Ainv1::AbstractMatrix,
    Z2::AbstractMatrix, Ainv2::AbstractMatrix;
    level::Real = 0.95, which::Symbol = :both,
    initial = nothing,
    iterations::Integer = 200, ids1 = nothing, ids2 = nothing,
    fd_step::Real = 1e-4, boundary_tol::Real = 1e-6,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    boundary_tol = _validate_boundary_tol(boundary_tol)
    fd_step = _validate_uncertainty_fd_step(fd_step)
    which in (:both, :ratio1, :ratio2) ||
        throw(ArgumentError("which must be :both, :ratio1, or :ratio2"))
    fit, dense = _fit_two_effect_reml_dense(y, X, Z1, Ainv1, Z2, Ainv2;
                                            initial = initial, iterations = iterations,
                                            ids1 = ids1, ids2 = ids2)
    return _two_effect_ratio_interval_from_fit(fit, y, X, Z1, Ainv1, Z2, Ainv2;
        level = level, which = which, fd_step = fd_step, boundary_tol = boundary_tol,
        dense = dense)
end

function two_effect_ratio_interval(
    fit::NamedTuple,
    y::AbstractVector, X::AbstractMatrix, Z1::AbstractMatrix, Ainv1::AbstractMatrix,
    Z2::AbstractMatrix, Ainv2::AbstractMatrix;
    level::Real = 0.95, which::Symbol = :both,
    fd_step::Real = 1e-4, boundary_tol::Real = 1e-6,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    boundary_tol = _validate_boundary_tol(boundary_tol)
    fd_step = _validate_uncertainty_fd_step(fd_step)
    which in (:both, :ratio1, :ratio2) ||
        throw(ArgumentError("which must be :both, :ratio1, or :ratio2"))
    return _two_effect_ratio_interval_from_fit(fit, y, X, Z1, Ainv1, Z2, Ainv2;
        level = level, which = which, fd_step = fd_step, boundary_tol = boundary_tol)
end

# Interval from an already-fitted two-effect REML result (no refit); arguments are
# validated by the two public methods.
function _two_effect_ratio_interval_from_fit(
    fit, y, X, Z1, Ainv1, Z2, Ainv2; level, which, fd_step, boundary_tol, dense = nothing,
)
    vc = fit.variance_components
    theta = [vc.sigma1, vc.sigma2, vc.sigma_e2]

    yv, Xd, Z1d, A1, Z2d, A2 = dense === nothing ?
        (Float64.(y), Matrix{Float64}(X), Matrix{Float64}(Z1), _dense_relationship_inverse(Ainv1),
         Matrix{Float64}(Z2), _dense_relationship_inverse(Ainv2)) :
        (dense.yv, dense.Xd, dense.Z1d, dense.A1, dense.Z2d, dense.A2)
    G1 = Z1d * A1 * transpose(Z1d)
    G2 = Z2d * A2 * transpose(Z2d)
    loglik(t) = _two_effect_dense_pre(yv, Xd, Z1d, A1, G1, Z2d, A2, G2, t[1], t[2], t[3])[1]

    # observed information = −Hessian of the REML loglik (central finite differences)
    info = _reml_fd_information(loglik, theta, fd_step)

    na_ci = (estimate = NaN, lower = NaN, upper = NaN, se = NaN,
             lower_clamped = false, upper_clamped = false, boundary = false)
    if _fit_non_identifiable(fit)
        # flat ridge (#416): no Wald interval
        nan_ci = merge(na_ci, (reason = "non_identifiable",))
        r1 = which === :ratio2 ? merge(nan_ci, (estimate = fit.ratio1,)) :
             merge(nan_ci, (estimate = fit.ratio1,))
        r2 = which === :ratio1 ? merge(nan_ci, (estimate = fit.ratio2,)) :
             merge(nan_ci, (estimate = fit.ratio2,))
        return (ratio1 = r1, ratio2 = r2, level = level, converged = fit.converged)
    end
    r1 = which === :ratio2 ? merge(na_ci, (estimate = fit.ratio1,)) :
         _ratio_delta_ci(info, theta, 1, level, boundary_tol)
    r2 = which === :ratio1 ? merge(na_ci, (estimate = fit.ratio2,)) :
         _ratio_delta_ci(info, theta, 2, level, boundary_tol)
    return (ratio1 = r1, ratio2 = r2, level = level, converged = fit.converged)
end

"""
    multi_effect_mme(y, X, effects, sigmas, sigma_e2; ids = nothing)

Supplied-variance Henderson solve of the general model with an ARBITRARY number
`K` of independent random effects — the `K`-block generalization of
[`two_effect_mme`](@ref):

    y = X·β + Σ_{i=1}^{K} Z_i·u_i + e,
    u_i ~ N(0, sigma_i·A_i),  e ~ N(0, sigma_e2·I),

where `effects` is a vector of `(Z_i, Ainv_i)` pairs (`Z_i` the `n×q_i`
record→level incidence, `Ainv_i` the `q_i×q_i` relationship precision — pass
`I` for a plain i.i.d. `(1|group)` effect), `sigmas[i]` the variance of effect
`i`, and `sigma_e2 > 0`. The stacked random precision is
`blockdiag(Ainv_1/σ_1, …, Ainv_K/σ_K)` over `[u_1; …; u_K]` and the random design is
`hcat(Z_1, …, Z_K)`, exactly as the two-effect kernel. `ids` may be `nothing`
or a length-`K` vector of per-effect id vectors.

Returns `(beta, effects = [(ids, values), …], variance_components =
(sigmas, sigma_e2))`. The `K=2` case is byte-identical to [`two_effect_mme`](@ref).
Experimental, supplied-variance, engine-internal — it does not estimate variances
and does not cover correlated effects (a 2×2 direct–maternal `G` needs
`kron(inv(G), Ainv)`, a different structure).
"""
function multi_effect_mme(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector,
    sigmas::AbstractVector,
    sigma_e2::Real;
    ids = nothing,
)
    K = length(effects)
    K >= 1 || throw(ArgumentError("at least one random effect is required"))
    length(sigmas) == K || throw(ArgumentError("sigmas length must match number of effects"))
    sigmas = [_likelihood_positive("sigma[$i]", s; precision = true) for (i, s) in enumerate(sigmas)]
    sigma_e2 = _likelihood_positive("sigma_e2", sigma_e2; precision = true)
    n = length(y)
    size(X, 1) == n || throw(ArgumentError("X must have one row per record"))
    Zs = SparseMatrixCSC{Float64,Int}[]
    Ainvs = SparseMatrixCSC{Float64,Int}[]
    qs = Int[]
    for (i, pair) in enumerate(effects)
        Zi, Ainvi = pair
        size(Zi, 1) == n || throw(ArgumentError("Z[$i] must have one row per record"))
        qi = size(Ainvi, 1)
        size(Ainvi, 2) == qi || throw(ArgumentError("Ainv[$i] must be square"))
        size(Zi, 2) == qi || throw(ArgumentError("Z[$i] columns must match Ainv[$i] dimensions"))
        Zif, Qif, _ = _likelihood_random_inputs(Zi, Ainvi, n, i)
        push!(Zs, Zif)
        push!(Ainvs, Qif)
        push!(qs, qi)
    end
    if ids === nothing
        eids = [collect(1:qi) for qi in qs]
    else
        length(ids) == K || throw(ArgumentError("ids must be a length-$K vector of per-effect id vectors"))
        eids = [collect(ids[i]) for i in 1:K]
        for i in 1:K
            length(eids[i]) == qs[i] || throw(ArgumentError("ids[$i] length must match Ainv[$i] dimensions"))
        end
    end
    yv, Xs = _likelihood_design(y, X; method = :ML)
    eids = _likelihood_block_ids(eids, qs)
    rp = inv(Float64(sigma_e2))
    Zf = reduce(hcat, Zs)
    Ginv = blockdiag((Ainvs[i] .* inv(Float64(sigmas[i])) for i in 1:K)...)
    Xt = transpose(Xs)
    Zft = transpose(Zf)
    nfixed = size(Xs, 2)
    lhs = [
        rp * (Xt * Xs) rp * (Xt * Zf)
        rp * (Zft * Xs) rp * (Zft * Zf) + Ginv
    ]
    rhs = vcat(rp * (Xt * yv), rp * (Zft * yv))
    _likelihood_check_finite("MME coefficient matrix", lhs)
    _likelihood_check_finite("MME right-hand side", rhs)
    solution = lhs \ rhs
    _likelihood_check_finite("MME solution", solution)
    beta = Vector{Float64}(solution[1:nfixed])
    effects_out = Vector{NamedTuple{(:ids, :values)}}(undef, K)
    off = nfixed
    for i in 1:K
        u = Vector{Float64}(solution[(off + 1):(off + qs[i])])
        effects_out[i] = (ids = eids[i], values = u)
        off += qs[i]
    end
    return (
        beta = beta,
        effects = effects_out,
        variance_components = (sigmas = Float64.(collect(sigmas)), sigma_e2 = Float64(sigma_e2)),
    )
end

# Dense REML log-likelihood and BLUPs for a general K-independent-random-effect
# model: V = Σ_i sigma_i·(Z_i A_i Z_i') + sigma_e2·I (validation-scale, forms the
# n×n marginal covariance). The genetic terms accumulate first, then the residual
# is added last, matching `_two_effect_dense`'s associativity so the K=2 case is
# byte-identical. `ZAs` is a vector of dense `(Z_i, A_i)` pairs.
function _multi_effect_dense(y, X, ZAs, sigmas, sigma_e2)
    n = length(y)
    K = length(ZAs)
    Vacc = zeros(n, n)
    for i in 1:K
        Zi, Ai = ZAs[i]
        Vacc = Vacc .+ sigmas[i] .* (Zi * Ai * transpose(Zi))
    end
    V = Symmetric(Vacc .+ sigma_e2 .* Matrix(1.0I, n, n))
    _likelihood_check_finite("marginal covariance", V)
    Vf = cholesky(V)
    ViX = Vf \ Matrix(X)
    XtViX = cholesky(Symmetric(transpose(X) * ViX))
    beta = XtViX \ (transpose(X) * (Vf \ y))
    r = y .- X * beta
    Vir = Vf \ r
    loglik = -0.5 * (logdet(Vf) + logdet(XtViX) + dot(r, Vir))
    us = [sigmas[i] .* (ZAs[i][2] * (transpose(ZAs[i][1]) * Vir)) for i in 1:K]
    _likelihood_result_finite(loglik, beta, us...)
    return loglik, Vector{Float64}(beta), us
end

"""
    fit_multi_effect_reml(y, X, effects; initial = nothing, iterations = 200,
                          ids = nothing, max_dense_cells = 1_000_000)

REML estimation of the `K+1` variance components `(sigmas..., sigma_e2)` of the
general `K`-independent-random-effect model (see [`multi_effect_mme`](@ref)), by
maximizing the dense REML log-likelihood (`NelderMead` over `K+1` log-variances).
`effects` is a vector of `(Z_i, Ainv_i)` pairs; `initial`, if supplied, is a
length-`K+1` vector of positive starting variances (`[σ_1, …, σ_K, σ_e2]`),
otherwise all start at 1.

Returns a `NamedTuple` with `variance_components = (sigmas, sigma_e2)`, per-effect
`ratios`, `beta`, the `K` BLUPs (`effects = [(ids, values), …]`), `loglik`,
`converged`, and per-component `boundary` flags (`σ_i / total < 1e-6`), plus
#365 convention fields (`loglik_convention = :reml_omit_2pi`,
`loglik_full_constant_offset`, `loglik_comparable_across_routes = false`).
Raw `loglik` omits `−½(n−p)log(2π)` and is **not** comparable to
[`fit_sparse_multi_effect_aireml`](@ref) / [`fit_multi_effect`](@ref) without
`comparable_loglik`. Variance components are unaffected.

Reductions: the `K=1` fit recovers the univariate animal-model REML optimum, and
the `K=2` fit is byte-identical to [`fit_two_effect_reml`](@ref) on identified
data. EXPERIMENTAL, dense/validation-scale, REML-only, Gaussian, INDEPENDENT
effects only (no correlated / direct–maternal covariance). The dense path forms
an `n×n` `V` (guarded by `max_dense_cells`); it is an oracle for small `K`
(≲4) and `n` (≲2000), NOT a production sparse estimator — that is the owed sparse
AI-REML `K`-component path. On small/uninformative data the optimum can sit on a
boundary (a variance → 0), reported via `converged` / `boundary`, never hidden.
Non-identifiability (e.g. two `A=I` effects on the same grouping) produces a
flat ridge, which the shared curvature check reports as `converged = false`
(HSquared.jl #424); a nearly flat direction can still pass that check. Optimizer
convergence and boundary flags do not certify identifiability.
"""
function fit_multi_effect_reml(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector;
    initial = nothing,
    iterations::Integer = 200,
    ids = nothing,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    return _fit_multi_effect_reml_dense(y, X, effects; initial = initial,
        iterations = iterations, ids = ids, max_dense_cells = max_dense_cells).fit
end

# The fit plus the dense inputs it built (`yv`, `Xd`, `ZAs`), so the refitting
# `multi_effect_ratio_interval` reuses each `A_i` instead of inverting again (#411).
function _fit_multi_effect_reml_dense(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector;
    initial = nothing,
    iterations::Integer = 200,
    ids = nothing,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    K = length(effects)
    K >= 1 || throw(ArgumentError("at least one random effect is required"))
    iterations >= 1 || throw(ArgumentError("iterations must be at least 1"))
    n = length(y)
    size(X, 1) == n || throw(ArgumentError("X must have one row per record"))
    n * n <= max_dense_cells ||
        throw(ArgumentError("dense N-effect REML would form an $(n)×$(n) covariance " *
            "($(n * n) cells) exceeding max_dense_cells=$(max_dense_cells)"))
    As = Matrix{Float64}[]
    Zds = Matrix{Float64}[]
    qs = Int[]
    for (i, pair) in enumerate(effects)
        Zi, Ainvi = pair
        size(Zi, 1) == n || throw(ArgumentError("Z[$i] must have one row per record"))
        qi = size(Ainvi, 1)
        size(Ainvi, 2) == qi || throw(ArgumentError("Ainv[$i] must be square"))
        size(Zi, 2) == qi || throw(ArgumentError("Z[$i] columns must match Ainv[$i] dimensions"))
        Zif, Qif, _ = _likelihood_random_inputs(Zi, Ainvi, n, i)
        push!(As, _dense_relationship_covariance(Qif))
        push!(Zds, Matrix{Float64}(Zif))
        push!(qs, qi)
    end
    eids = _likelihood_block_ids(ids, qs)
    if initial === nothing
        p0 = zeros(K + 1)
    else
        length(initial) == K + 1 ||
            throw(ArgumentError("initial must have length K+1 = $(K + 1) (one per effect plus residual)"))
        all(s -> isfinite(s) && s > 0, initial) || throw(ArgumentError("initial variance components must be finite and positive"))
        p0 = log.([_likelihood_positive("initial variance component $i", s) for (i, s) in enumerate(initial)])
    end
    yv, Xs = _likelihood_design(y, X)
    Xd = Matrix{Float64}(Xs)
    ZAs = [(Zds[i], As[i]) for i in 1:K]
    _warn_weak_identifiability(Zds, As, n, ["effect $i" for i in 1:K])
    function objective(p)
        variances = _try_positive_exp(p)
        variances === nothing && return Inf
        try
            val = -_multi_effect_dense(yv, Xd, ZAs, variances[1:K], variances[K + 1])[1]
            return isfinite(val) ? val : Inf
        catch err
            _likelihood_proposal_failure(err) && return Inf
            rethrow()
        end
    end
    result = optimize(objective, p0, NelderMead(), Optim.Options(iterations = iterations))
    isfinite(Optim.minimum(result)) || throw(ArgumentError("multi-effect optimizer did not find a finite objective"))
    converged = _nelder_mead_converged(objective, result;
                                       free = _nelder_mead_interior(exp.(Optim.minimizer(result))))
    popt = _try_positive_exp(Optim.minimizer(result))
    popt === nothing && throw(ArgumentError("multi-effect optimizer did not return finite positive variances"))
    sigmas = popt[1:K]
    se2 = popt[K + 1]
    loglik, beta, us = _multi_effect_dense(yv, Xd, ZAs, sigmas, se2)
    total = sum(sigmas) + se2
    isfinite(total) && total > 0 || throw(ArgumentError("multi-effect optimizer returned a nonfinite total variance"))
    effects_out = [(ids = eids[i], values = us[i]) for i in 1:K]
    p = size(Xd, 2)
    fit = merge((
        variance_components = (sigmas = sigmas, sigma_e2 = se2),
        ratios = sigmas ./ total,
        beta = beta,
        effects = effects_out,
        loglik = loglik,
        converged = converged,
        iterations = Optim.iterations(result),
        f_calls = Optim.f_calls(result),
        boundary = [s / total < 1e-6 for s in sigmas],
    ), loglik_convention_fields(LOGLIK_CONVENTION_OMIT_2PI, n, p))
    fit = _flat_ridge_annotate(fit,
        n^2 * (K + 1) > _WEAK_IDENTIFIABILITY_MAX_CELLS ? nothing :
            _flat_ridge_gram_check([Z * A * transpose(Z) for (Z, A) in ZAs]),
        vcat(sigmas, se2), vcat(["effect $i" for i in 1:K], ["residual"]))
    return (fit = fit, dense = (yv = yv, Xd = Xd, ZAs = ZAs))
end

"""
    multi_effect_ratio_interval(y, X, effects; level = 0.95, which = :all,
                                initial = nothing, iterations = 200,
                                ids = nothing, fd_step = 1e-4,
                                boundary_tol = 1e-6)

Asymptotic delta-method confidence interval(s) for the per-component variance
ratios of the general `K`-independent-random-effect REML model
([`fit_multi_effect_reml`](@ref)) — the `K`-component generalization of
[`two_effect_ratio_interval`](@ref):

    ratio_i = σ_i² / (Σ_{j=1}^{K} σ_j² + σ_e²),   i = 1, …, K.

Fits by REML, forms the observed information as the central finite-difference
Hessian of the `K`-effect REML log-likelihood (`_multi_effect_dense`) over the
`K+1` variances at the optimum, and applies the delta method on the logit scale
(so each interval lies in `(0, 1)`) — the SAME machinery as
[`two_effect_ratio_interval`](@ref) / [`heritability_interval`](@ref)
`method = :delta`, sharing the finite-difference information and per-ratio
logit-delta helper.

`which` selects which component(s) to build an interval for: `:all` (default,
all `K`) or an integer `1 ≤ i ≤ K` (only component `i`; the others report their
point `estimate` with a `NaN` interval). Returns a `NamedTuple`
`(ratios, level, converged)` where `ratios` is a length-`K` vector of
`(estimate, lower, upper, se, lower_clamped, upper_clamped, boundary)`.

Boundary honesty (identical to the two-effect path): a component on the variance
boundary (σ_i / total ≤ `boundary_tol`) is flagged `boundary = true` with a `NaN`
interval — never a spuriously tight CI. A ratio built on a non-boundary numerator
drops the degenerate component(s) and uses the corresponding information sub-block
conditional on those components held at their supplied values. The reported
ratio and its gradient retain the full denominator. At exact zero this gives
the corresponding zero-component reduction; the approximation is not a
near-boundary coverage guarantee.

Reductions: at `K = 2` this matches [`two_effect_ratio_interval`](@ref) (same
finite-difference information, same estimand); at `K = 1` it matches
[`heritability_interval`](@ref) `method = :delta` up to the finite-difference vs
analytic-AI information difference (same estimand, different information
estimator — a few-percent endpoint difference, not machine precision).

Experimental, asymptotic, delta-method, dense/validation-scale, REML only,
Gaussian, INDEPENDENT effects only (no correlated / direct–maternal covariance);
the dense path forms an `n×n` `V`. The interval is a large-sample approximation
and is NOT coverage-calibrated — on small samples the REML surface is flat and the
interval is unreliable (the parametric bootstrap,
`bootstrap_variance_component_interval`, is the only finite-sample-aware path). No
calibrated coverage is claimed.
"""
function multi_effect_ratio_interval(
    y::AbstractVector, X::AbstractMatrix, effects::AbstractVector;
    level::Real = 0.95, which::Union{Symbol,Integer} = :all,
    initial = nothing, iterations::Integer = 200, ids = nothing,
    fd_step::Real = 1e-4, boundary_tol::Real = 1e-6,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    boundary_tol = _validate_boundary_tol(boundary_tol)
    fd_step = _validate_uncertainty_fd_step(fd_step)
    K = length(effects)
    K >= 1 || throw(ArgumentError("at least one random effect is required"))
    if which isa Symbol
        which === :all ||
            throw(ArgumentError("which must be :all or an integer component index 1..$K"))
    else
        1 <= which <= K ||
            throw(ArgumentError("which must be :all or an integer component index 1..$K"))
    end

    # The fit's own dense `A_i`, `Z_i`, `X`, `y` are reused for the information (#411).
    fit, dense = _fit_multi_effect_reml_dense(y, X, effects; initial = initial,
                                              iterations = iterations, ids = ids)
    sigmas = fit.variance_components.sigmas
    se2 = fit.variance_components.sigma_e2
    theta = vcat(collect(sigmas), se2)        # [σ_1², …, σ_K², σ_e²], length K+1

    ZAs = dense.ZAs; Xd = dense.Xd; yv = dense.yv
    loglik(t) = _multi_effect_dense(yv, Xd, ZAs, t[1:K], t[K + 1])[1]

    # observed information = −Hessian of the K-effect REML loglik (central FD),
    # shared with the two-effect path
    info = _reml_fd_information(loglik, theta, fd_step)

    na_ci = (estimate = NaN, lower = NaN, upper = NaN, se = NaN,
             lower_clamped = false, upper_clamped = false, boundary = false)
    ratios = Vector{typeof(na_ci)}(undef, K)
    for i in 1:K
        if which isa Integer && which != i
            ratios[i] = merge(na_ci, (estimate = fit.ratios[i],))
        else
            ratios[i] = _ratio_delta_ci(info, theta, i, level, boundary_tol)
        end
    end
    return (ratios = ratios, level = level, converged = fit.converged)
end

# INTERNAL. The public `multi_effect_variance_component_covariance` is the thin
# wrapper below and carries the docstring; this one adds `unavailable`, which lets
# `multi_effect_uncertainty` ask for the covariance without committing to a throw.
function _multi_effect_variance_component_covariance(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector,
    sigmas::AbstractVector,
    sigma_e2::Real;
    fd_step::Real = 1e-4,
    unavailable::Symbol = :throw,
    information = :observed,
)
    unavailable in (:throw, :nothing) ||
        throw(ArgumentError("unavailable must be :throw or :nothing"))
    _validate_information(information)
    K = length(effects)
    K >= 1 || throw(ArgumentError("at least one random effect is required"))
    fd_step = _validate_uncertainty_fd_step(fd_step)
    theta = _uncertainty_variance_vector(sigmas, sigma_e2, K)

    if information === :ai
        ws = _multi_reml_workspace(y, X, effects)
        info = _multi_reml_ai_information!(ws, theta[1:K], theta[K + 1])
        if !(all(isfinite, info) && isposdef(info))
            unavailable === :nothing && return nothing
            throw(ArgumentError(
                "average information is not finite positive-definite at the " *
                "estimate (flat/boundary optimum); standard errors are unavailable",
            ))
        end
        return inv(info)
    end

    # `_reml_fd_information` perturbs coordinate i by at most 2·h[i] (the i == j
    # diagonal term). A component near the boundary would be pushed non-positive
    # there, and `sparse_multi_reml_loglik` would throw "all sigmas must be
    # positive" from inside the difference quotient — an opaque failure that
    # looks like a bug rather than a boundary. Refuse up front instead.
    h = _uncertainty_component_steps(theta, fd_step)
    if !all(theta .- 2 .* h .> 0)
        unavailable === :nothing && return nothing
        throw(ArgumentError(
            "a variance component is too close to zero for a finite-difference " *
            "information matrix (boundary optimum); standard errors are unavailable",
        ))
    end

    # ONE workspace across every finite-difference point. Those points differ only
    # in σ, so the conversions, cross-products, `log|Aᵢ⁻¹|` and the symbolic
    # factorization are shared rather than rebuilt 24 times (`_MultiREMLWorkspace`).
    ws = _multi_reml_workspace(y, X, effects)
    loglik(t) = _multi_reml_loglik!(ws, t[1:K], t[K + 1])[1]
    info = _reml_fd_information(loglik, theta, fd_step)
    if !(all(isfinite, info) && isposdef(info))
        unavailable === :nothing && return nothing
        throw(ArgumentError(
            "observed information is not finite positive-definite at the estimate " *
            "(flat/boundary optimum); standard errors are unavailable",
        ))
    end
    return inv(info)
end

"""
    multi_effect_variance_component_covariance(y, X, effects, sigmas, sigma_e2;
                                               fd_step = 1e-4,
                                               information = :observed)

Asymptotic covariance of the estimated `[σ_1², …, σ_K², σ_e²]` for a K-effect
REML fit. `information = :ai` inverts the average-information matrix
(`1/2 wᵢ'P wⱼ`, one factorisation; what ASReml/WOMBAT/BLUPF90 report).
`information = :observed` (default, unchanged) inverts the observed
information, formed as the central
finite-difference Hessian of the REML log-likelihood at the estimate — the same
machinery as [`multi_effect_ratio_interval`](@ref) and
[`two_effect_ratio_interval`](@ref), and the K-block analogue of
[`variance_component_covariance`](@ref).

Unlike `multi_effect_ratio_interval`, this differentiates the SPARSE
[`sparse_multi_reml_loglik`](@ref) rather than the dense `_multi_effect_dense`,
so it is usable on the same large problems `fit_multi_effect(:auto)` fits; it
never densifies `Aᵢ⁻¹`.

Large-sample approximation, unreliable where the REML surface is flat. Throws
rather than returning `NaN` when the information is not finite positive-definite
(a flat or boundary optimum), or when a component sits so close to zero that the
finite-difference step would take it non-positive. Experimental; REML only.
"""
function multi_effect_variance_component_covariance(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector,
    sigmas::AbstractVector,
    sigma_e2::Real;
    fd_step::Real = 1e-4,
    information = :observed,
)
    return _multi_effect_variance_component_covariance(
        y, X, effects, sigmas, sigma_e2; fd_step = fd_step, unavailable = :throw,
        information = information,
    )
end

"""
    multi_effect_variance_component_standard_errors(y, X, effects, sigmas, sigma_e2;
                                                    fd_step = 1e-4)

Asymptotic standard errors of `[σ_1², …, σ_K²]` and `σ_e²` for a K-effect REML
fit, as a `NamedTuple` `(sigmas, sigma_e2)`. See
[`multi_effect_variance_component_covariance`](@ref) for the caveats.
"""
function multi_effect_variance_component_standard_errors(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector,
    sigmas::AbstractVector,
    sigma_e2::Real;
    fd_step::Real = 1e-4,
    information = :observed,
)
    K = length(effects)
    _validate_uncertainty_fd_step(fd_step)
    _uncertainty_component_steps(vcat(Float64.(collect(sigmas)), Float64(sigma_e2)), fd_step)
    ridge = _flat_ridge_nan_components_sparse(effects, length(y))
    if ridge !== nothing
        return _nan_loaded_vc_se((sigmas = fill(NaN, K), sigma_e2 = NaN), ridge)
    end
    cov = multi_effect_variance_component_covariance(
        y, X, effects, sigmas, sigma_e2; fd_step = fd_step,
        information = information,
    )
    return _vc_se_from_cov(cov, K)
end

# --- derivations from an already-computed variance-component covariance ---
#
# Each of these was inline in the function below it. They are split out so that
# `multi_effect_uncertainty` can produce all three products from ONE covariance
# instead of three identical ones, WITHOUT restating a single formula: the
# standalone functions and the combined one now run the same code on the same
# matrix. The arithmetic is byte-for-byte what it was inline.

_vc_se_from_cov(cov, K::Integer) =
    (sigmas = [sqrt(cov[i, i]) for i in 1:K], sigma_e2 = sqrt(cov[K + 1, K + 1]))

function _ratio_se_from_cov(cov, theta::AbstractVector, K::Integer)
    total = sum(theta)
    ses = Vector{Float64}(undef, K)
    for i in 1:K
        # ratio_i = θ_i / Σθ  =>  ∂ratio_i/∂θ_j = (δ_ij·Σθ − θ_i) / (Σθ)²
        g = [((j == i ? total : 0.0) - theta[i]) / total^2 for j in 1:(K + 1)]
        ses[i] = sqrt(max(0.0, dot(g, cov * g)))
    end
    return ses
end

function _sum_ratio_ci_from_cov(cov, theta::AbstractVector, idx, K::Integer,
                                level::Real, na)
    idx = _validate_uncertainty_selection(idx, K)
    total = sum(theta)
    numer = sum(theta[i] for i in idx)
    ratio = numer / total
    # r = S/T with S = Σ_{i∈idx} θ_i, T = Σθ  =>  ∂r/∂θ_j = (1{j∈idx}·T − S)/T²
    g = [((j in idx) ? total : 0.0) - numer for j in 1:(K + 1)] ./ total^2
    se = sqrt(max(dot(g, cov * g), 0.0))
    (isfinite(se) && se > 0) || return merge(na, (se = se,))

    z = _standard_normal_quantile((1 + level) / 2)
    eta = log(ratio / (1 - ratio))
    se_eta = se / (ratio * (1 - ratio))
    lower = 1 / (1 + exp(-(eta - z * se_eta)))
    upper = 1 / (1 + exp(-(eta + z * se_eta)))
    return (estimate = ratio, lower = lower, upper = upper, se = se,
            lower_clamped = lower <= 1e-6, upper_clamped = upper >= 1 - 1e-6,
            boundary = false)
end

"""
    multi_effect_sum_ratio_interval(y, X, effects, sigmas, sigma_e2;
                                    which = 1:length(effects), level = 0.95,
                                    fd_step = 1e-4, boundary_tol = 1e-6)

Delta-method confidence interval for a SUMMED variance ratio

    r = (Σ_{i ∈ which} σᵢ²) / (Σⱼ σⱼ² + σ_e²)

of a K-effect REML fit, on the logit scale so the interval lies in `(0, 1)` —
the same construction as `_ratio_delta_ci`'s single-component case and
as [`repeatability_interval`](@ref), generalised to a sum of components.

With `which = 1:2` on an animal + permanent-environment fit this is the
REPEATABILITY coefficient `t = (σ²_a + σ²_pe) / σ²_P`. Unlike
`repeatability_interval`, it takes the components from an already-computed fit
and differentiates the SPARSE [`sparse_multi_reml_loglik`](@ref), so it does not
refit densely and carries no dense ceiling.

Returns a `NamedTuple` matching the single-ratio shape: `estimate`, `lower`,
`upper`, `se`, `lower_clamped`, `upper_clamped`, `boundary`. Returns `NaN`
endpoints with `boundary = true` rather than throwing when the ratio sits on a
rail or the information is not positive definite. `which` must be a nonempty
collection of unique integer component indices (Boolean values are invalid).
Variances and `fd_step` must remain finite and positive after Float64 conversion;
invalid inputs throw even when the ratio would lie on a rail. Asymptotic; REML only.
"""
function multi_effect_sum_ratio_interval(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector,
    sigmas::AbstractVector,
    sigma_e2::Real;
    which = 1:length(effects),
    level::Real = 0.95,
    fd_step::Real = 1e-4,
    boundary_tol::Real = 1e-6,
    information = :observed,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    boundary_tol = _validate_boundary_tol(boundary_tol)
    _validate_information(information)
    K = length(effects)
    idx = _validate_uncertainty_selection(which, K)
    fd_step = _validate_uncertainty_fd_step(fd_step)
    theta = _uncertainty_variance_vector(sigmas, sigma_e2, K)
    _uncertainty_component_steps(theta, fd_step)
    total = sum(theta)
    numer = sum(theta[i] for i in idx)
    ratio = numer / total
    na = (estimate = ratio, lower = NaN, upper = NaN, se = NaN,
          lower_clamped = false, upper_clamped = false, boundary = true)
    # On a rail the logit transform is undefined and the delta SE meaningless.
    (ratio > boundary_tol && ratio < 1 - boundary_tol) || return na

    cov = _multi_effect_variance_component_covariance(
        y, X, effects, sigmas, sigma_e2; fd_step = fd_step, unavailable = :nothing,
        information = information,
    )
    cov === nothing && return na

    return _sum_ratio_ci_from_cov(cov, theta, idx, K, level, na)
end

"""
    multi_effect_ratio_standard_errors(y, X, effects, sigmas, sigma_e2;
                                       fd_step = 1e-4)

Delta-method asymptotic standard errors of each variance RATIO
`ratioᵢ = σᵢ² / (Σⱼ σⱼ² + σ_e²)` for a K-effect REML fit. For an animal block
this is the standard error of narrow-sense `h²`; for any other block it is the
standard error of that block's variance-explained proportion, which is NOT a
heritability.

Uses [`multi_effect_variance_component_covariance`](@ref) and inherits its
caveats and its refusals.
"""
function multi_effect_ratio_standard_errors(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector,
    sigmas::AbstractVector,
    sigma_e2::Real;
    fd_step::Real = 1e-4,
    information = :observed,
)
    K = length(effects)
    cov = multi_effect_variance_component_covariance(
        y, X, effects, sigmas, sigma_e2; fd_step = fd_step,
        information = information,
    )
    theta = vcat(Float64.(collect(sigmas)), Float64(sigma_e2))
    return _ratio_se_from_cov(cov, theta, K)
end

"""
    multi_effect_uncertainty(y, X, effects, sigmas, sigma_e2;
                             which = 1:length(effects), level = 0.95,
                             fd_step = 1e-4, boundary_tol = 1e-6)

Every asymptotic uncertainty product of a `K`-effect REML fit, from ONE
information matrix (`information = :observed` by default, or `:ai`; see
[`multi_effect_variance_component_covariance`](@ref)). Returns a `NamedTuple` with

  * `covariance` — the `(K+1)×(K+1)` asymptotic covariance of
    `[σ₁²,…,σ_K², σ_e²]` ([`multi_effect_variance_component_covariance`](@ref));
  * `variance_component_se` — `(sigmas, sigma_e2)`, as
    [`multi_effect_variance_component_standard_errors`](@ref);
  * `ratio_se` — the length-`K` vector of
    [`multi_effect_ratio_standard_errors`](@ref);
  * `sum_ratio_interval` — the summed-ratio CI of
    [`multi_effect_sum_ratio_interval`](@ref) over `which`;
  * `level`.

WHY IT EXISTS. Those three functions each build the covariance, and the
covariance is a finite-difference Hessian of the REML log-likelihood — the
single most expensive post-fit quantity in this package. A caller that wants
all three (the R twin's `target = "repeatability"` sparse route wants exactly
these three) was paying for three IDENTICAL information matrices. Measured on
the great tit animal + permanent-environment fit: 4.40 s for the three separate
calls, against 1.47 s for one covariance — and that 1.47 s is itself down from
the pre-workspace cost (see `_MultiREMLWorkspace`).

The returned values are identical to calling the three functions separately;
this only stops paying three times for one matrix. `which` has the same nonempty,
unique integer selection contract as `multi_effect_sum_ratio_interval`. Invalid
variances or finite-difference controls throw before information is computed.

Failure behaviour follows the individual functions. The covariance THROWS at a
flat or boundary optimum, so this throws too, once, rather than reporting three
separate failures for one cause. A summed ratio sitting on a `0`/`1` rail is
different — the covariance is fine and only the logit interval is undefined, so
`sum_ratio_interval` carries `boundary = true` with `NaN` endpoints while the
standard errors are returned normally.

Experimental, REML only, asymptotic and NOT coverage-calibrated (the same fence
as every component of it).
"""
function multi_effect_uncertainty(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector,
    sigmas::AbstractVector,
    sigma_e2::Real;
    which = 1:length(effects),
    level::Real = 0.95,
    fd_step::Real = 1e-4,
    boundary_tol::Real = 1e-6,
    information = :observed,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    boundary_tol = _validate_boundary_tol(boundary_tol)
    _validate_information(information)
    K = length(effects)
    idx = _validate_uncertainty_selection(which, K)
    fd_step = _validate_uncertainty_fd_step(fd_step)
    theta = _uncertainty_variance_vector(sigmas, sigma_e2, K)

    # flat ridge (#416) checked first: at a ridge estimate the information can be
    # non-positive-definite or a component can sit at a boundary, and the
    # covariance then throws. The ridge answer is NaN SEs, not that refusal.
    # Argument checks (fd_step, component steps) still run first.
    _uncertainty_component_steps(theta, fd_step)
    ridge = _flat_ridge_nan_components_sparse(effects, length(y))
    if ridge !== nothing
        total0 = sum(theta)
        ratio0 = sum(theta[i] for i in idx) / total0
        nanK = fill(NaN, K + 1)
        return (
            covariance = fill(NaN, K + 1, K + 1),
            variance_component_se = _nan_loaded_vc_se((sigmas = nanK[1:K], sigma_e2 = NaN), ridge),
            ratio_se = nanK[1:K],
            sum_ratio_interval = (estimate = ratio0, lower = NaN, upper = NaN, se = NaN,
                                  lower_clamped = false, upper_clamped = false, boundary = true),
            level = level,
        )
    end
    cov = multi_effect_variance_component_covariance(
        y, X, effects, sigmas, sigma_e2; fd_step = fd_step, information = information,
    )
    total = sum(theta)
    ratio = sum(theta[i] for i in idx) / total
    na = (estimate = ratio, lower = NaN, upper = NaN, se = NaN,
          lower_clamped = false, upper_clamped = false, boundary = true)
    # Same rail guard as `multi_effect_sum_ratio_interval`: on a rail the logit
    # transform is undefined and the delta SE meaningless.
    sum_ratio = (ratio > boundary_tol && ratio < 1 - boundary_tol) ?
        _sum_ratio_ci_from_cov(cov, theta, idx, K, level, na) : na

    ridge = _flat_ridge_nan_components_sparse(effects, length(y))
    if ridge !== nothing
        # flat ridge (#416): keep point estimates, SE = NaN, no Wald interval (#412 rule)
        return (
            covariance = cov,
            variance_component_se = _nan_loaded_vc_se(_vc_se_from_cov(cov, K), ridge),
            ratio_se = [isnan(x) ? NaN : x for x in _ratio_se_from_cov(cov, theta, K)],
            sum_ratio_interval = merge(na, (se = NaN,)),
            level = level,
        )
    end
    return (
        covariance = cov,
        variance_component_se = _vc_se_from_cov(cov, K),
        ratio_se = _ratio_se_from_cov(cov, theta, K),
        sum_ratio_interval = sum_ratio,
        level = level,
    )
end

# Assemble the SPARSE Henderson mixed-model-equation coefficient matrix `C` and
# right-hand side for the general K-independent-random-effect model at the given
# variance components, from the iteration-invariant cross-products. `C` is the
# UNSCALED (1/σ_e²) Henderson form, so `C⁻¹`'s random-block diagonal is directly
# the PEV in σ² units — the same convention as `_sparse_mme_system` (K=1) — and the
# random block is ordered `[u_1; …; u_K]` (`hcat(Z_i)` design, `blockdiag(A_i⁻¹/σ_i²)`
# precision), matching `multi_effect_mme`. All blocks are `SparseMatrixCSC`, so the
# hvcat result is sparse (type-stable).
function _sparse_multi_lhs_rhs(XtX, XtZ, ZtX, ZtZ, Xty, Zty, Ainvs, sigmas, sigma_e2)
    K = length(Ainvs)
    rp = inv(sigma_e2)
    Ginv = blockdiag((Ainvs[i] .* inv(sigmas[i]) for i in 1:K)...)
    lhs = [
        rp .* XtX  rp .* XtZ
        rp .* ZtX  rp .* ZtZ .+ Ginv
    ]
    rhs = vcat(rp .* Xty, rp .* Zty)
    return lhs, rhs
end

# Reusable workspace for repeated `sparse_multi_reml_loglik` evaluations at DIFFERENT
# variance components on the SAME data.
#
# WHY THIS EXISTS. `multi_effect_variance_component_covariance` differentiates the
# REML log-likelihood by finite differences, so it evaluates it `4·d·(d+1)/2` times
# (24 at `K = 2`) at points that differ ONLY in `(σ₁²,…,σ_K², σ_e²)`. Everything
# else is identical at every one of those points, and was being rebuilt at every
# one of them: the `Float64`/`sparse` conversions of `y`, `X`, each `Zᵢ` and each
# `Aᵢ⁻¹`; the four cross-products `X'X, X'Z, Z'X, Z'Z` and `X'y, Z'y`; `y'y`; each
# `log|Aᵢ⁻¹|`; and — the largest single item — the SYMBOLIC analysis (AMD ordering,
# elimination tree, supernode structure) inside `cholesky`, even though the
# sparsity pattern of the Henderson coefficient matrix `C` never changes across
# those points. Only `C`'s VALUES do.
#
# Measured on the great tit animal + permanent-environment fit (n = 11,856,
# q = 10,937, `C` 21,937 × 21,937, one thread): one evaluation 43.2 ms → 9.08 ms
# (4.8x), of which `cholesky` → `cholesky!` is 26.3 ms → 7.7 ms and the hoisted
# `log|Aᵢ⁻¹|` is a further 5.7 ms. The loglik is BITWISE unchanged (`test/`
# pins it), because the arithmetic and its order are untouched — only the point
# at which each σ-independent term is computed moved.
mutable struct _MultiREMLWorkspace
    yv::Vector{Float64}
    Xs::SparseMatrixCSC{Float64,Int}
    Zs::Vector{SparseMatrixCSC{Float64,Int}}
    Zf::SparseMatrixCSC{Float64,Int}          # hcat(Zᵢ), the stacked random design
    Ainvs::Vector{SparseMatrixCSC{Float64,Int}}
    qs::Vector{Int}
    offsets::Vector{Int}                      # global offset of each random block
    XtX::SparseMatrixCSC{Float64,Int}
    XtZ::SparseMatrixCSC{Float64,Int}
    ZtX::SparseMatrixCSC{Float64,Int}
    ZtZ::SparseMatrixCSC{Float64,Int}
    Xty::Vector{Float64}
    Zty::Vector{Float64}
    logdet_ainv::Vector{Float64}     # log|Aᵢ⁻¹|, constant in σ
    yty::Float64                     # y'y, constant in σ
    n::Int
    nfixed::Int
    factor::Union{Nothing,SparseArrays.CHOLMOD.Factor{Float64}}   # symbolic reused
    # In-place assembly: `lhs` keeps the FIXED sparsity pattern of `C` and only its
    # `nzval` is rewritten per σ. `base_map`/`ginv_map` point each nonzero of
    # `[X'X X'Z; Z'X Z'Z]` and of `blockdiag(Aᵢ⁻¹)` at its slot in that pattern.
    lhs::SparseMatrixCSC{Float64,Int}
    rhs::Vector{Float64}
    base_nz::Vector{Float64}
    base_map::Vector{Int}
    ginv_nz::Vector{Float64}
    ginv_map::Vector{Int}
    ginv_block::Vector{Int}
end

# Index of each nonzero of `src` within `target`'s `nzval`. Both are CSC with
# ascending row indices per column, and `src`'s pattern is a SUBSET of
# `target`'s by construction here, so one merge walk per column suffices.
function _nz_index_map(target::SparseMatrixCSC, src::SparseMatrixCSC)
    size(target) == size(src) ||
        throw(ArgumentError("pattern map needs matrices of the same size"))
    m = Vector{Int}(undef, nnz(src))
    trow = rowvals(target); srow = rowvals(src)
    @inbounds for j in 1:size(src, 2)
        k = first(nzrange(target, j)); klast = last(nzrange(target, j))
        for pidx in nzrange(src, j)
            r = srow[pidx]
            while k <= klast && trow[k] != r
                k += 1
            end
            k <= klast || throw(ArgumentError(
                "assembly pattern is missing entry ($r, $j); the Henderson " *
                "coefficient pattern is not σ-invariant as assumed"))
            m[pidx] = k
        end
    end
    return m
end

# Rewrite `ws.lhs`'s values (and `ws.rhs`) for these variance components, reusing
# the pattern. Identical arithmetic, in the same order, as `_sparse_multi_lhs_rhs`:
# `rp·base` for the fixed/cross blocks, `rp·Z'Z + Aᵢ⁻¹/σᵢ²` where the two overlap.
function _assemble_lhs_rhs!(ws::_MultiREMLWorkspace, ss::AbstractVector, se2::Real)
    rp = inv(se2)
    pv = nonzeros(ws.lhs)
    fill!(pv, 0.0)
    bm = ws.base_map; bn = ws.base_nz
    @inbounds for idx in eachindex(bn)
        pv[bm[idx]] = rp * bn[idx]
    end
    gm = ws.ginv_map; gn = ws.ginv_nz; gb = ws.ginv_block
    @inbounds for idx in eachindex(gn)
        pv[gm[idx]] += gn[idx] * inv(ss[gb[idx]])
    end
    nfixed = ws.nfixed
    @inbounds for i in eachindex(ws.Xty)
        ws.rhs[i] = rp * ws.Xty[i]
    end
    @inbounds for i in eachindex(ws.Zty)
        ws.rhs[nfixed + i] = rp * ws.Zty[i]
    end
    _likelihood_check_finite("MME coefficient matrix", ws.lhs)
    _likelihood_check_finite("MME right-hand side", ws.rhs)
    return ws.lhs, ws.rhs
end

# Factorize `ws.lhs` into `ws.factor`, reusing the symbolic analysis after the
# first call. `cholesky!` can only fail here if `C` is not positive definite at
# these components, which a fresh `cholesky` would reject too — but it is also
# the one call that depends on cached state, so a failure falls back to a fresh
# factorization rather than propagating a cache artefact as a property of the data.
function _factorize!(ws::_MultiREMLWorkspace)
    sym = Symmetric(ws.lhs)
    if ws.factor === nothing
        ws.factor = cholesky(sym; check = true)
    else
        try
            cholesky!(ws.factor, sym; check = true)
        catch err
            err isa LinearAlgebra.PosDefException || rethrow(err)
            ws.factor = cholesky(sym; check = true)
        end
    end
    return ws.factor
end

# Validate `(y, X, effects)` and precompute every σ-independent quantity. Carries
# the SAME argument checks, in the same order, that `sparse_multi_reml_loglik`
# applied inline before the split, so malformed input still throws identically.
function _multi_reml_workspace(y::AbstractVector, X::AbstractMatrix,
                               effects::AbstractVector)
    K = length(effects)
    K >= 1 || throw(ArgumentError("at least one random effect is required"))
    n = length(y)
    size(X, 1) == n || throw(ArgumentError("X must have one row per record"))
    yv, Xs = _likelihood_design(y, X)
    nfixed = size(Xs, 2)
    nfixed < n || throw(ArgumentError("REML requires fewer fixed-effect columns than observations"))

    Zs = SparseMatrixCSC{Float64,Int}[]
    Ainvs = SparseMatrixCSC{Float64,Int}[]
    qs = Int[]
    for (i, pair) in enumerate(effects)
        Zi, Ainvi = pair
        size(Zi, 1) == n || throw(ArgumentError("Z[$i] must have one row per record"))
        qi = size(Ainvi, 1)
        size(Ainvi, 2) == qi || throw(ArgumentError("Ainv[$i] must be square"))
        size(Zi, 2) == qi || throw(ArgumentError("Z[$i] columns must match Ainv[$i] dimensions"))
        Zif = sparse(Float64.(Zi))
        Ainvf = sparse(Float64.(Ainvi))
        all(isfinite, nonzeros(Zif)) ||
            throw(ArgumentError("Z[$i] must be finite after conversion to Float64"))
        all(isfinite, nonzeros(Ainvf)) ||
            throw(ArgumentError("Ainv[$i] must be finite after conversion to Float64"))
        Ainvf, _ = _validate_matrix_free_precision(Ainvf, i)
        push!(Zs, Zif)
        push!(Ainvs, Ainvf)
        push!(qs, qi)
    end

    Zf = reduce(hcat, Zs)
    Xt = transpose(Xs); Zft = transpose(Zf)
    XtX = sparse(Xt * Xs); XtZ = sparse(Xt * Zf)
    ZtX = sparse(Zft * Xs); ZtZ = sparse(Zft * Zf)

    offsets = Vector{Int}(undef, length(qs))
    acc = nfixed
    for i in eachindex(qs)
        offsets[i] = acc
        acc += qs[i]
    end

    # Build the union of STORED supports, independently of numerical values.
    # Unit-variance assembly can drop stored zeros or cancel Z'Z against Ainv;
    # those positions must remain available when the variances change.
    Xty = Vector(Xt * yv); Zty = Vector(Zft * yv)
    base = [XtX XtZ; ZtX ZtZ]
    gblk = blockdiag(Ainvs...)
    nrand = size(gblk, 1)
    ginv_full = [spzeros(nfixed, nfixed)  spzeros(nfixed, nrand)
                 spzeros(nrand, nfixed)   gblk]
    base_pattern = copy(base)
    ginv_pattern = copy(ginv_full)
    fill!(nonzeros(base_pattern), 1.0)
    fill!(nonzeros(ginv_pattern), 1.0)
    lhs0 = base_pattern + ginv_pattern
    rhs0 = vcat(Xty, Zty)
    ginv_block = Vector{Int}(undef, nnz(gblk))
    pos = 0
    for i in eachindex(Ainvs)
        for _ in 1:nnz(Ainvs[i])
            pos += 1
            ginv_block[pos] = i
        end
    end

    ws = _MultiREMLWorkspace(
        yv, Xs, Zs, Zf, Ainvs, qs, offsets,
        XtX, XtZ, ZtX, ZtZ, Xty, Zty,
        [logdet(cholesky(Symmetric(A); check = true)) for A in Ainvs],
        dot(yv, yv), n, nfixed, nothing,
        lhs0, rhs0,
        copy(nonzeros(base)), _nz_index_map(lhs0, base),
        copy(nonzeros(ginv_full)), _nz_index_map(lhs0, ginv_full), ginv_block,
    )
    _assemble_lhs_rhs!(ws, ones(Float64, length(qs)), 1.0)
    return ws
end

# σ-dependent half of `sparse_multi_reml_loglik`. Reuses `ws.factor`'s symbolic
# analysis through `cholesky!` once it exists. `cholesky!` can only fail here if
# `C` is not positive definite at these components, which a fresh `cholesky`
# would reject too — but it is also the one call that depends on cached state,
# so a failure falls back to a fresh factorization rather than propagating a
# cache artefact as if it were a property of the data.
function _multi_reml_loglik!(ws::_MultiREMLWorkspace, sigmas::AbstractVector,
                             sigma_e2::Real)
    ll, beta, us, _ = _multi_reml_evaluate!(ws, sigmas, sigma_e2)
    return ll, beta, us
end

function _multi_reml_evaluate!(ws::_MultiREMLWorkspace, sigmas, sigma_e2)
    K = length(ws.Ainvs)
    length(sigmas) == K || throw(ArgumentError("sigmas length must match number of effects"))
    ss = [_likelihood_positive("sigma[$i]", s; precision = true) for (i, s) in enumerate(sigmas)]
    se2 = _likelihood_positive("sigma_e2", sigma_e2; precision = true)
    n = ws.n; nfixed = ws.nfixed

    lhs, rhs = _assemble_lhs_rhs!(ws, ss, se2)
    _likelihood_check_finite("MME coefficient matrix", lhs)
    _likelihood_check_finite("MME right-hand side", rhs)
    factor = _factorize!(ws)
    solution = factor \ rhs

    beta = Vector{Float64}(solution[1:nfixed])
    us = Vector{Vector{Float64}}(undef, K)
    off = nfixed
    for i in 1:K
        us[i] = Vector{Float64}(solution[(off + 1):(off + ws.qs[i])])
        off += ws.qs[i]
    end

    logdetR = n * log(se2)
    logdetG = 0.0
    for i in 1:K
        logdetG += ws.qs[i] * log(ss[i]) - ws.logdet_ainv[i]
    end
    logdetC = logdet(factor)
    residual = copy(ws.yv)
    residual .-= ws.Xs * beta
    quad = 0.0
    for i in 1:K
        residual .-= ws.Zs[i] * us[i]
        quad += dot(us[i], ws.Ainvs[i] * us[i]) / ss[i]
    end
    quad += dot(residual, residual) / se2
    loglik = -0.5 * ((n - nfixed) * log(2 * pi) + logdetR + logdetG + logdetC + quad)
    _likelihood_result_finite(loglik, beta, us...)
    return loglik, beta, us, quad
end

# Average-information matrix of the K-effect REML objective at (sigmas, sigma_e2):
# AI[i,j] = 1/2 wᵢ'P wⱼ with working variates wᵢ = Zᵢuᵢ/σᵢ² and w_e = e/σ_e², P
# applied by MME re-solves that reuse the workspace factor. The same construction
# as the `fit_sparse_multi_effect_aireml` iteration, evaluated once at the
# estimate: one factorisation and K + 1 solves, against 24 factorisations for
# the finite-difference observed information at K = 2.
function _multi_reml_ai_information!(ws::_MultiREMLWorkspace, sigmas::AbstractVector,
                                     sigma_e2::Real)
    _, beta, us = _multi_reml_loglik!(ws, sigmas, sigma_e2)
    _, W = _multi_reml_working_variates(ws, beta, us, sigmas, sigma_e2)
    return Symmetric(_multi_reml_information(ws, W, sigma_e2))
end

function _multi_reml_working_variates(ws, beta, us, sigmas, sigma_e2)
    K = length(us)
    e = copy(ws.yv)
    e .-= ws.Xs * beta
    W = Matrix{Float64}(undef, ws.n, K + 1)
    for i in 1:K
        zu = ws.Zs[i] * us[i]
        e .-= zu
        W[:, i] = zu ./ sigmas[i]
    end
    W[:, K + 1] = e ./ sigma_e2
    return e, W
end

function _multi_reml_information(ws, W, sigma_e2)
    PW = similar(W)
    for j in axes(W, 2)
        PW[:, j] = _reml_project(ws.factor, ws.Xs, ws.Zf, W[:, j], sigma_e2, ws.nfixed)
    end
    return 0.5 .* (transpose(W) * PW)
end

"""
    sparse_multi_reml_loglik(y, X, effects, sigmas, sigma_e2) -> (loglik, beta, us)

Evaluate the Gaussian REML log-likelihood, fixed effects, and per-block BLUPs of
the general `K`-independent-random-effect model
`y = X·β + Σᵢ Zᵢ·uᵢ + e`, `uᵢ ~ N(0, σᵢ²·Aᵢ)`, `e ~ N(0, σ_e²·I)`,
at supplied positive variance components, using the sparse Henderson MME
determinant identity — the `K`-block generalization of [`sparse_reml_loglik`](@ref).
`effects` is a vector of `(Zᵢ, Ainvᵢ)` pairs (same contract as
[`multi_effect_mme`](@ref)).

The log-likelihood uses the package-wide `LOGLIK_CONVENTION_FULL`
`−0.5·[(n−p)·log(2π) + log|R| + log|G| + log|C| + y'Py]` (identical to
`sparse_reml_loglik` / `fit_ai_reml`). It therefore equals the dense
`fit_multi_effect_reml` REML objective (`_multi_effect_dense`,
`LOGLIK_CONVENTION_OMIT_2PI`) PLUS `−0.5·(n−p)·log(2π)`; this offset is
the only difference and is exact (#365). Fit results that call this path expose
`loglik_convention = :reml_full_constant` and
`loglik_full_constant_offset = 0.0`. Engine-internal, supplied-variance; it does
not estimate.
"""
function sparse_multi_reml_loglik(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector,
    sigmas::AbstractVector,
    sigma_e2::Real,
)
    # Argument checks stay in this order, and ahead of the workspace build, so a
    # malformed call throws exactly what it threw before the workspace split.
    K = length(effects)
    K >= 1 || throw(ArgumentError("at least one random effect is required"))
    length(sigmas) == K || throw(ArgumentError("sigmas length must match number of effects"))
    sigmas = [_likelihood_positive("sigma[$i]", value; precision = true) for (i, value) in enumerate(sigmas)]
    sigma_e2 = _likelihood_positive("sigma_e2", sigma_e2; precision = true)
    return _multi_reml_loglik!(_multi_reml_workspace(y, X, effects), sigmas, sigma_e2)
end

# AI/Newton step for the (K+1)×(K+1) average-information matrix (symmetric PSD).
# General-size analogue of `_ai_newton_step`: try a Cholesky solve, and if the AI
# matrix is not positive definite (near a boundary) or gives a non-finite step,
# ridge it by a small multiple of its mean diagonal and solve the symmetric system.
# Reduces to `_ai_newton_step` behaviour for a well-conditioned 2×2 (K=1).
function _ai_newton_step_nd(information::AbstractMatrix, score::AbstractVector)
    m = size(information, 1)
    A = Matrix{Float64}(information)
    A = (A .+ transpose(A)) ./ 2                       # symmetrize roundoff
    information_scale = maximum(abs, A)
    isfinite(information_scale) && information_scale > 0 || return fill(NaN, length(score))
    fac = cholesky(Symmetric(A); check = false)
    if issuccess(fac)
        step = fac \ score
        all(isfinite, step) && return step
    end
    # Preserve the established unregularized solve above; normalize only when
    # adding a ridge, whose magnitude must follow the information's units.
    A ./= information_scale
    scaled_score = score ./ information_scale
    ridge = 1e-8 * (tr(A) / m + 1)
    return Symmetric(A .+ ridge .* Matrix{Float64}(I, m, m)) \ scaled_score
end

"""
    fit_sparse_multi_effect_aireml(y, X, effects; initial = nothing,
                                   iterations = 100, tol = 1e-8, em_warmup = 0,
                                   ids = nothing)

Sparse average-information (AI) REML for the general `K`-independent-random-effect
Gaussian animal model
`y = X·β + Σᵢ Zᵢ·uᵢ + e`, `uᵢ ~ N(0, σᵢ²·Aᵢ)`, `e ~ N(0, σ_e²·I)`,
estimating the `K+1` variance components `(σ₁²,…,σ_K², σ_e²)`. This is the sparse,
scale-path generalization of the single-component [`fit_ai_reml`](@ref); it is the
production-shaped estimator behind the dense oracle [`fit_multi_effect_reml`](@ref)
(which forms an `n×n` `V` and is guarded by `max_dense_cells`).

`effects` is a vector of `(Zᵢ, Ainvᵢ)` pairs (`Zᵢ` the `n×qᵢ` record→level sparse
incidence, `Ainvᵢ` the `qᵢ×qᵢ` supplied relationship PRECISION — pass a sparse
identity for a plain i.i.d. `(1|group)` effect), the same contract as
[`multi_effect_mme`](@ref). `initial`, if supplied, is a length-`K+1` vector of
positive starting variances `[σ₁²,…,σ_K²,σ_e²]` (default all `1`), or `:auto` for a
data-scaled start — half the response variance to the residual, the other half
split evenly across the `K` effects. `:auto` uses the same objective from a
different starting point; convergence and the endpoint must be checked for
each fit. It pays off when the response is far from unit scale
(measured 10 → 8 iterations, 0.67 s → 0.52 s, on an 11,856-record animal +
permanent-environment fit with `var(y) = 3.0`) and costs iterations when it is
not (12 against 10 on a unit-variance simulated fixture, `test/`). It is opt-in
for a second reason: moving the optimizer path perturbs a converged estimate in
its last bits and changes the reported `iterations`, and this package's recorded
evidence — recovery checkpoints, pre-declared bias/MCSE gates — was run from
`(1,…,1)`.

Each iteration assembles the sparse Henderson MME coefficient matrix
`C = [X'R⁻¹X X'R⁻¹Z; Z'R⁻¹X Z'R⁻¹Z + blockdiag(Aᵢ⁻¹/σᵢ²)]` (`R = σ_e²·I`),
uses sparse Cholesky factorization, reads each block's REML score
`∂ℓ/∂σᵢ² = −0.5·(qᵢ − tr(Aᵢ⁻¹C^{uᵢuᵢ})/σᵢ² − uᵢ'Aᵢ⁻¹uᵢ/σᵢ²)/σᵢ²`
from the BLUP solution and the **Takahashi selected inverse**
(`selinv_block_traces`, the `tr(Aᵢ⁻¹C^{uᵢuᵢ})` terms — no dense inverse is
formed), assembles the `(K+1)×(K+1)` average-information matrix from working-variate
re-solves that reuse the same Cholesky factor, and backtracks to preserve the
REML objective up to numerical precision. For `K > 1`, the fit first profiles
the common scale at the starting ratios. At a numerical zero a nonpositive
score pins the random variance for the current step. A positive score releases
it. Convergence requires both a small relative update and a small projected
score scaled by the largest variance and residual degrees of freedom. The
residual stays strictly positive. An optional EM warm-start (`em_warmup`,
default `0`) precedes AI updates.

REDUCTIONS: selected converged small-data `K = 2` and `K = 3` fixtures agree
with dense [`fit_multi_effect_reml`](@ref) after aligning the REML likelihood
constant; the `K = 1` test reduces to [`fit_ai_reml`](@ref) (`test/runtests.jl`).
These checks do not establish accuracy near a variance boundary. Returns a
`NamedTuple` with `variance_components = (sigmas, sigma_e2)`, per-effect `ratios`,
`beta`, the `K` BLUPs (`effects = [(ids, values), …]`), `loglik`
(`LOGLIK_CONVENTION_FULL`, identical to `fit_ai_reml`),
`loglik_convention = :reml_full_constant`, `loglik_full_constant_offset = 0.0`,
`loglik_comparable_across_routes = true`, `converged`, `iterations`, `status`,
per-component `boundary` flags (`σᵢ²/total < 1e-6`), and
`estimator = :sparse_multi_effect_aireml`. A successful fit has `status`
`"boundary"` if the final step pins any component and `"converged"` otherwise.
Both have `converged = true`. Raw dense
[`fit_multi_effect_reml`](@ref) / [`fit_repeatability_reml`](@ref) `loglik`
uses `LOGLIK_CONVENTION_OMIT_2PI` — convert with
`comparable_loglik` before AIC / LRT across routes (#365).

EXPERIMENTAL, REML-only, Gaussian, INDEPENDENT effects only (no correlated /
direct–maternal 2×2 `G`). The sparse machinery has selected dense reduction
checks, but its scale/performance is NOT yet benchmarked (measure-first;
`sim/phase5_sparse_aireml_benchmark.jl` is the opt-in scaffold) and it is NOT the
public default fit path. On uninformative/non-identified data a component can
approach zero. When exact streamed traces would exceed the column budget,
`K > 1` fits approximate the affected traces by extrapolation from two nearby
positive variances for search steps only. The final KKT check uses exact
traces even above the budget. An EM step backs up unsuccessful AI proposals. If the
score is unavailable and EM fails, `status` is `boundary_score_unresolved`
and `boundary` is missing.
Inspect `converged` before using a returned estimate. Before fitting, a fit-free
rank check warns when the stacked `vec(Zᵢ Kᵢ Zᵢ')` and identity have rank below
`K + 1` at a numerical tolerance (for example animal + dam with one sire per dam,
#416). Nonzero covariance columns are normalized before the rank check; the
result depends on the tolerance and is not proof of structural non-identifiability.
Covariances are formed before normalization and may overflow or underflow; a
nonfinite column skips the check. It only logs and is skipped above `1e7` stacked
cells. No warning is not evidence of identification or practical precision.
Boundary reporting (refs #426, refs #412): when the fit ends with
`status == "boundary"` (the #524 active set pinned at least one component) and is
not a flat ridge (#416), two fields are added. `standard_errors` is
`(sigmas, sigma_e2)`: `NaN` for each component at zero, and for the free
components the standard errors from the AI information of the face model with the
boundary components dropped. `boundary_lrt` is
`(statistic, pvalue, df = :mixture_0_1, n_boundary, loglik_unconstrained, loglik_face)`,
the likelihood-ratio test of the boundary components against the unconstrained
fit, with p from the 50:50 mixture of chi-squared on 0 and `n_boundary` degrees of
freedom. Estimates, `converged` and `boundary` are unchanged. The keyword
`boundary_report = false` skips this reporting.

"""
function fit_sparse_multi_effect_aireml(
    y::AbstractVector,
    X::AbstractMatrix,
    effects::AbstractVector;
    initial = nothing,
    iterations::Integer = 100,
    tol::Real = 1e-8,
    em_warmup::Integer = 0,
    ids = nothing,
    boundary_report::Bool = true,
)
    iterations >= 1 || throw(ArgumentError("iterations must be at least 1"))
    em_warmup >= 0 || throw(ArgumentError("em_warmup must be nonnegative"))
    tol = _finite_positive_float64("tol", tol)
    # ONE workspace for the whole fit: the EM warm-start, every AI iteration, and
    # the closing log-likelihood all evaluate the SAME model at different σ, so
    # the conversions, cross-products, `log|Aᵢ⁻¹|`, the Henderson sparsity pattern
    # and the symbolic factorization are built once here rather than per iteration
    # (and, for the closing loglik, rebuilt a second time from scratch). Measured
    # on the great tit animal + permanent-environment fit: assemble + factorize
    # 31.7 ms → 5.9 ms per iteration. See `_MultiREMLWorkspace`.
    ws = _multi_reml_workspace(y, X, effects)
    K = length(effects)
    Zs = ws.Zs; Ainvs = ws.Ainvs; qs = ws.qs
    n = ws.n; nfixed = ws.nfixed
    _warn_weak_identifiability_sparse(Zs, Ainvs, n, ["effect $i" for i in 1:K])

    if ids === nothing
        eids = [collect(1:qs[i]) for i in 1:K]
    else
        length(ids) == K || throw(ArgumentError("ids must be a length-$K vector of per-effect id vectors"))
        eids = [collect(ids[i]) for i in 1:K]
        for i in 1:K
            length(eids[i]) == qs[i] ||
                throw(ArgumentError("ids[$i] length must match Ainv[$i] dimensions"))
        end
    end

    eids = _likelihood_block_ids(eids, qs)
    if initial === nothing
        sigmas = ones(Float64, K)
        sigma_e2 = 1.0
    elseif initial === :auto
        # Data-scaled start: half of the response variance to the residual, the
        # other half split evenly across the K effects. `(1,…,1)` is scale-blind —
        # on the great tit fit the optimum is (0.60, 0.53, 1.37) against
        # `var(y) = 3.0`, and the default start spends iterations just finding the
        # magnitude. Measured there: 10 iterations → 8, converging to variance
        # components identical to 7 significant figures. It is NOT uniformly
        # better: on a fixture simulated at unit variance `(1,…,1)` is already
        # near the answer and this start costs 12 iterations against 10.
        #
        # OPT-IN, NOT the default. Changing where the optimizer starts changes the
        # path it takes, so it can perturb a converged estimate in its last bits
        # and it changes the reported `iterations`. This package's recorded
        # evidence — recovery checkpoints, pre-declared bias/MCSE gates — was run
        # from the `(1,…,1)` start, so flipping the default is an evidence
        # decision, not a performance one.
        ybar = sum(ws.yv) / n
        vy = sum(abs2, ws.yv .- ybar) / max(n - 1, 1)
        vy > 0 || throw(ArgumentError(
            "initial = :auto requires a response with positive variance"))
        sigmas = fill(0.5 * vy / K, K)
        sigma_e2 = 0.5 * vy
    elseif initial isa Symbol
        throw(ArgumentError("initial must be nothing, :auto, or a length-$(K + 1) vector of positive variances; got :$initial"))
    else
        length(initial) == K + 1 ||
            throw(ArgumentError("initial must have length K+1 = $(K + 1) (one per effect plus residual)"))
        all(s -> s > 0, initial) || throw(ArgumentError("initial variance components must be positive"))
        sigmas = Float64.(collect(initial[1:K]))
        sigma_e2 = Float64(initial[K + 1])
    end
    sigmas = [_finite_positive_variance_float64("initial variance component $i", s)
              for (i, s) in enumerate(sigmas)]
    sigma_e2 = _finite_positive_variance_float64("initial residual variance", sigma_e2)

    # Profile the common multiplier at the supplied ratios. For V -> cV
    # the optimum is c = y'Py/(n-p). Keep the K=1 reduction intact.
    loglik, beta, us, quad = _multi_reml_evaluate!(ws, sigmas, sigma_e2)
    scale = quad / (n - nfixed)
    theta = [sigmas; sigma_e2]
    if K > 1 && isfinite(scale) && scale > 0
        scaled = _multi_reml_ascent!(ws, theta, theta .* scale, loglik)
        if scaled === nothing
            # Restore the original factor if rounding rejected the scale step.
            loglik, beta, us = _multi_reml_loglik!(ws, sigmas, sigma_e2)
        else
            sigmas, sigma_e2, loglik, beta, us = scaled
        end
    end

    converged = false
    iters = 0
    last_relative_change = Inf
    status = "not_converged"
    best = loglik
    for it in (1-em_warmup):iterations
        iters = max(it, 0)
        # The accepted likelihood evaluation left this point's factor in ws.
        factor = ws.factor
        e, W = _multi_reml_working_variates(ws, beta, us, sigmas, sigma_e2)
        traces = selinv_block_traces(factor, Ainvs, ws.offsets)
        theta = [sigmas; sigma_e2]
        # Near a singular relationship matrix, logdet roundoff can exceed
        # the remaining gain. Bound the total drift per residual df, independent
        # of the additive likelihood constant or response units.
        floor_ll = best - eps(Float64)^(2/3) * (n - nfixed)
        accepted = nothing
        if it > 0
            information = _multi_reml_information(ws, W, sigma_e2)
            # Over-budget trace probes reuse (and overwrite) the factor, so
            # finish all projections at the current point before scoring.
            # Use exact traces for both the active set and the projected score
            # whenever the step is small enough to terminate.
            check_kkt = last_relative_change < tol
            score = _multi_reml_scores(ws, factor, sigmas, sigma_e2, e, traces, us;
                                       probe = K > 1, exact = K > 1 && check_kkt)
            if score !== nothing && all(isfinite, score)
                # At a lower bound only a positive score violates KKT. Never
                # suppress a positive score, even for a tiny starting variance.
                pinned = [K > 1 && sigmas[i] <= eps(Float64)^(3/4) * sigma_e2 &&
                          score[i] <= 0 for i in 1:K]
                free = [findall(.!pinned); K + 1]
                if check_kkt &&
                   _ai_reml_stationary(norm(score[free]), maximum(theta), n - nfixed, tol)
                    converged = true
                    status = any(pinned) ? "boundary" : "converged"
                    break
                end

                target = _multi_reml_ai_target(information, score, theta, free)
                if dot(score, target - theta) > 0
                    accepted = _multi_reml_ascent!(ws, theta, target, floor_ll)
                end
            end
        end

        if accepted === nothing
            # EM warmup and fallback for a singular or non-ascent AI step.
            target = [(dot(us[i], Ainvs[i] * us[i]) + traces[i]) / qs[i] for i in 1:K]
            dfe = n - nfixed - sum(qs) + sum(traces ./ sigmas)
            push!(target, dot(e, e) / dfe)
            accepted = _multi_reml_ascent!(ws, theta, target, floor_ll)
            if accepted === nothing
                if it > 0 && score === nothing
                    status = "boundary_score_unresolved"
                end
                break
            end
        end
        sigmas, sigma_e2, loglik, beta, us = accepted
        best = max(best, loglik)
        last_relative_change = maximum(abs.([sigmas; sigma_e2] - theta) ./ theta)
    end

    total = sum(sigmas) + sigma_e2
    isfinite(total) && total > 0 ||
        throw(ArgumentError("multi-effect AI-REML returned a nonfinite total variance"))
    effects_out = [(ids = eids[i], values = us[i]) for i in 1:K]
    fit = merge((
        variance_components = (sigmas = sigmas, sigma_e2 = sigma_e2),
        ratios = sigmas ./ total,
        beta = beta,
        effects = effects_out,
        loglik = loglik,
        converged = converged,
        iterations = iters,
        boundary = status == "boundary_score_unresolved" ?
            Union{Missing, Bool}[missing for _ in 1:K] :
            [s / total < 1e-6 for s in sigmas],
        status = status,
        estimator = :sparse_multi_effect_aireml,
    ), loglik_convention_fields(LOGLIK_CONVENTION_FULL, n, nfixed))
    info_ai = try
        _multi_reml_ai_information!(ws, sigmas, sigma_e2)
    catch err
        _likelihood_proposal_failure(err) || rethrow()
        nothing
    end
    fit = _flat_ridge_annotate(fit, _flat_ridge_check_sparse(Zs, Ainvs, n),
        vcat(sigmas, sigma_e2), vcat(["effect $i" for i in 1:K], ["residual"]);
        info = info_ai)
    boundary_report || return fit
    return _boundary_report_multi_effect(y, X, effects, fit; iterations = iterations)
end

# If an AI proposal crosses a bound, fix the first blocking variance there
# and re-solve for the others, including the fixed move in their RHS. Merely
# clipping the proposal can turn it downhill when the kernels are correlated.
function _multi_reml_ai_target(information, score, theta, free)
    target = copy(theta)
    lower = eps(Float64) * theta[end]  # the sparse MME requires positive variances
    while true
        rhs = score[free] - information[free, :] * (target - theta)
        step = _ai_newton_step_nd(information[free, free], rhs)
        alpha, blocking = 1.0, 0
        for (j, i) in enumerate(free)
            i == length(theta) && continue  # backtrack for residual positivity
            if step[j] < 0
                fraction = max(0.0, theta[i] - lower) / -step[j]
                if fraction < alpha
                    alpha, blocking = fraction, i
                end
            end
        end
        if blocking == 0
            target[free] += step
            return target
        end
        target[blocking] = min(theta[blocking], lower)
        free = filter(!=(blocking), free)
    end
end

# Carry the accepted solve into the next iteration. Rejected trials can
# overwrite ws.factor but never the current variances, BLUPs or likelihood.
function _multi_reml_ascent!(ws, theta, target, floor_ll)
    all(isfinite, target) || return nothing
    for _ in 0:_AI_REML_OBJECTIVE_MAX_HALVINGS
        s, e = target[1:end-1], target[end]
        if _finite_positive_variance_update(s, e)
            try
                ll, beta, us = _multi_reml_loglik!(ws, s, e)
                ll >= floor_ll && return s, e, ll, beta, us
            catch err
                (err isa LinearAlgebra.PosDefException || err isa ArgumentError) || rethrow()
            end
        end
        target = 0.5 .* (theta + target)
    end
    return nothing
end

# When column streaming is too expensive, estimate tr(P K_i) without
# subtracting nearly equal quantities at a vanishing variance. Displace all
# affected blocks together and extrapolate linearly back to zero displacement.
# The O(h^2) bias balances O(eps/h) cancellation at h ~ cbrt(eps).
function _multi_trace_probe!(ws, sigmas, sigma_e2, cancellation, h)
    s = sigmas .+ h .* cancellation
    _assemble_lhs_rhs!(ws, s, sigma_e2)
    t = selinv_block_traces(_factorize!(ws), ws.Ainvs, ws.offsets)
    return (ws.qs .- t ./ s) ./ s
end

function _multi_reml_scores(ws, factor, sigmas, sigma_e2, e, traces, us;
                            probe = false, exact = false)
    K = length(sigmas)
    cancellation = [abs(ws.qs[i] * sigmas[i] - traces[i]) <=
                    cbrt(eps(Float64)) * max(ws.qs[i] * sigmas[i], abs(traces[i]))
                    for i in 1:K]
    # Bound the combined work across triggered components. Other components
    # retain their ordinary selected-inverse calculation, irrespective of q.
    columns = sum(ws.qs[i] for i in 1:K if cancellation[i]; init = 0)
    extrapolate = !exact && columns > _AI_REML_BOUNDARY_TRACE_MAX_COLUMNS
    if extrapolate
        probe || return nothing
        h = cbrt(eps(Float64)) * sigma_e2
        estimate = 2 .* _multi_trace_probe!(ws, sigmas, sigma_e2, cancellation, h) .-
                   _multi_trace_probe!(ws, sigmas, sigma_e2, cancellation, 2h)
    end
    score = Vector{Float64}(undef, K + 1)
    py = e ./ sigma_e2
    covariance_trace = 0.0
    for i in 1:K
        if cancellation[i]
            if extrapolate
                u = us[i] ./ sigmas[i]
                quadratic, trace_PK = dot(u, ws.Ainvs[i] * u), estimate[i]
            else
                quadratic, trace_PK = _reml_streamed_component(
                    factor, ws.Xs, ws.Zf, ws.Zs[i], ws.Ainvs[i], py, sigma_e2)
            end
            score[i] = 0.5 * (quadratic - trace_PK)
            covariance_trace += sigmas[i] * trace_PK
        else
            uAu = dot(us[i], ws.Ainvs[i] * us[i])
            score[i] = -0.5 / sigmas[i]^2 * (ws.qs[i] * sigmas[i] - traces[i] - uAu)
            covariance_trace += ws.qs[i] - traces[i] / sigmas[i]
        end
    end
    if any(cancellation)
        # tr(PV)=n-p with V=sum_i sigma_i*K_i + sigma_e2*I.
        trace_P = (ws.n - ws.nfixed - covariance_trace) / sigma_e2
        score[K + 1] = 0.5 * (dot(py, py) - trace_P)
    else
        # Preserve the historical interior arithmetic (and frozen fixtures).
        dfe = ws.n - ws.nfixed - sum(ws.qs) + sum(traces[i] / sigmas[i] for i in 1:K)
        score[K + 1] = -0.5 / sigma_e2^2 * (sigma_e2 * dfe - dot(e, e))
    end
    return score
end

# Dense REML log-likelihood + BLUPs for the direct–maternal model: one trait, one
# relationship A, two incidences (Z_d = record→animal, Z_m = record→dam), a 2×2
# genetic covariance G_dm over [a_d; a_m] (effect-outer, Var = kron(G_dm, A)):
#   V = W·kron(G_dm, A)·Wᵀ + σ²e·I,  W = [Z_d  Z_m].
function _direct_maternal_dense(y, X, Zd, Zm, A, G_dm, sigma_e2)
    n = length(y)
    q = size(A, 1)
    Sigma_u = kron(G_dm, A)                  # 2q×2q, effect-outer
    W = hcat(Zd, Zm)                         # n×2q
    V = Symmetric(W * Sigma_u * transpose(W) .+ sigma_e2 .* Matrix(1.0I, n, n))
    _likelihood_check_finite("marginal covariance", V)
    Vf = cholesky(V)
    ViX = Vf \ Matrix(X)
    XtViX = cholesky(Symmetric(transpose(X) * ViX))
    beta = XtViX \ (transpose(X) * (Vf \ y))
    r = y .- X * beta
    Vir = Vf \ r
    loglik = -0.5 * (logdet(Vf) + logdet(XtViX) + dot(r, Vir))
    u = Sigma_u * (transpose(W) * Vir)
    _likelihood_result_finite(loglik, beta, u)
    return loglik, Vector{Float64}(beta), Vector{Float64}(u[1:q]), Vector{Float64}(u[(q + 1):(2q)])
end

"""
    fit_direct_maternal_reml(y, X, Zd, Zm, Ainv; initial = nothing,
                             iterations = 200, ids = nothing,
                             max_dense_cells = 1_000_000)

REML estimation of the direct–maternal genetic model — one trait, one relationship
`A = Ainv⁻¹`, a DIRECT additive effect (incidence `Zd`, record→animal) and a
MATERNAL additive effect (incidence `Zm`, record→dam) with a `2×2` genetic
covariance `G_dm` over `[a_d; a_m]` (`Var = kron(G_dm, A)`), plus residual `σ²e`.
The `2×2` `G_dm` is estimated by dense REML over a log-Cholesky parameterization
(so `G_dm` stays positive definite), reusing the multivariate `_chol_params_to_cov`
machinery; the direct/maternal BLUPs come from the marginal GLS form.

Returns a `NamedTuple` with `variance_components = (G_dm, sigma_ad, sigma_am,
sigma_dm, sigma_e2)`, the direct–maternal `genetic_correlation` `r_am`, `beta`,
`direct_effects`/`maternal_effects` `(ids, values)`, `loglik`, and `converged`.

Reduction: with a diagonal `G_dm` (`σ_dm = 0`) `_direct_maternal_dense` equals the
two-independent-effect dense model `[(Zd, A), (Zm, A)]`. COVERED at validation
scale (opt-in, NOT the public default), dense (n ≤ ~1000), REML-only, Gaussian.
This is the FIRST correlated random-effect structure (`σ_dm ≠ 0`), distinct from
independent multi-effect and from multivariate G0-over-traits. Evidence: an R
surface (`target="direct_maternal"` / `maternal_genetic()`), a `sommer` 4.4.5
`covm()` same-estimand REML comparator (AGREE, all entries ≤ 1.1e-2 rel.diff),
and a PRE-DECLARED 48-seed bias/MCSE recovery gate (48/48 converged, all four
`|bias| ≤ 2·MCSE`; see
`docs/dev-log/recovery-checkpoints/2026-07-01-direct-maternal-covered-evidence.md`).
INTERPRETATION FENCE (Willham): a negative `r_am` is real and expected; the
direct heritability `σ²_ad/σ²_P` is NOT "the heritability" (the selection-relevant
total additive variance involves `σ_dm`); callers must label direct-vs-total,
never emit a bare h². On small/uninformative data or `|r_am| → 1` the optimum
can sit on a boundary (`converged = false`); identifiability generally needs
designed data (the direct–maternal/PE/cytoplasmic confound). Before fitting, a
fit-free rank check of `vec(Zd A Zd')`, `vec(Zd A Zm' + Zm A Zd')`, `vec(Zm A Zm')`
and the identity warns when the numerical rank is deficient (for example only
offspring phenotyped, one sire per dam; #416). Nonzero columns are normalized;
the tolerance-dependent warning is not proof of structural non-identifiability.
Covariances are formed before normalization and may overflow or underflow; a
nonfinite column skips the check. It only logs. No warning is not evidence of
identification or practical precision.
"""
function fit_direct_maternal_reml(
    y::AbstractVector,
    X::AbstractMatrix,
    Zd::AbstractMatrix,
    Zm::AbstractMatrix,
    Ainv::AbstractMatrix;
    initial = nothing,
    iterations::Integer = 200,
    ids = nothing,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    return _fit_direct_maternal_reml_dense(y, X, Zd, Zm, Ainv; initial = initial,
        iterations = iterations, ids = ids, max_dense_cells = max_dense_cells).fit
end

# The fit plus the dense inputs it built, so a refitting interval reuses `A`
# instead of inverting `Ainv` again (#411).
function _fit_direct_maternal_reml_dense(
    y::AbstractVector,
    X::AbstractMatrix,
    Zd::AbstractMatrix,
    Zm::AbstractMatrix,
    Ainv::AbstractMatrix;
    initial = nothing,
    iterations::Integer = 200,
    ids = nothing,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    initial === nothing || hasproperty(initial, :G_dm) || hasproperty(initial, :sigma_e2) ||
        throw(ArgumentError("initial must supply G_dm or sigma_e2"))
    iterations >= 1 || throw(ArgumentError("iterations must be at least 1"))
    n = length(y)
    q = size(Ainv, 1)
    size(X, 1) == n || throw(ArgumentError("X must have one row per record"))
    size(Zd, 1) == n || throw(ArgumentError("Zd must have one row per record"))
    size(Zm, 1) == n || throw(ArgumentError("Zm must have one row per record"))
    size(Ainv, 2) == q || throw(ArgumentError("Ainv must be square"))
    size(Zd, 2) == q || throw(ArgumentError("Zd columns must match Ainv dimensions"))
    size(Zm, 2) == q || throw(ArgumentError("Zm columns must match Ainv dimensions"))
    n * n <= max_dense_cells ||
        throw(ArgumentError("dense direct–maternal REML would form an $(n)×$(n) covariance " *
            "($(n * n) cells) exceeding max_dense_cells=$(max_dense_cells)"))
    yv, Xs = _likelihood_design(y, X)
    Zds, Q, _ = _likelihood_random_inputs(Zd, Ainv, n, 1)
    Zms, _, _ = _likelihood_random_inputs(Zm, Q, n, 2)
    aids = _likelihood_effect_ids(ids, q, "ids")
    A = _dense_relationship_covariance(Q)
    Xd = Matrix{Float64}(Xs)
    Zdd = Matrix{Float64}(Zds)
    Zmd = Matrix{Float64}(Zms)
    _warn_weak_identifiability_rank(
        _weak_identifiability_stacked_rank(
            [() -> Zdd * A * transpose(Zdd),
             () -> Zdd * A * transpose(Zmd) + Zmd * A * transpose(Zdd),
             () -> Zmd * A * transpose(Zmd)], n),
        4, ("direct genetic", "direct-maternal covariance", "maternal genetic");
        hint = "the check does not identify which combinations are affected",
        remedy = "Phenotyping dams or sampling more generations may help, depending on the design")
    mu = sum(yv) / n
    vp = n > 1 ? sum(abs2, yv .- mu) / (n - 1) : 1.0
    vp > 0 || (vp = 1.0)
    if initial !== nothing && hasproperty(initial, :G_dm)
        G0 = Matrix(Float64.(Matrix(initial.G_dm)))
        size(G0) == (2, 2) || throw(ArgumentError("initial.G_dm must be 2×2"))
        Gcanonical, _ = _validate_matrix_free_precision(sparse(G0), 1)
        G0 = Matrix(Gcanonical)
    else
        G0 = Matrix(Diagonal(fill(0.33 * vp, 2)))
    end
    se0 = if initial !== nothing && hasproperty(initial, :sigma_e2)
        s = _likelihood_positive("initial.sigma_e2", initial.sigma_e2)
        s
    else
        0.33 * vp
    end
    se0 = _likelihood_positive("initial residual variance", se0)
    _likelihood_check_finite("initial genetic covariance", G0)
    function negloglik(p)
        G = _try_chol_params_to_cov(@view(p[1:3]), 2)
        G === nothing && return Inf
        se2 = exp(p[4])
        isfinite(se2) && se2 > 0 || return Inf
        try
            val = -_direct_maternal_dense(yv, Xd, Zdd, Zmd, A, G, se2)[1]
            return isfinite(val) ? val : Inf
        catch err
            _likelihood_proposal_failure(err) && return Inf
            rethrow()
        end
    end
    p0 = vcat(_cov_to_chol_params(G0, 2), log(se0))
    result = optimize(negloglik, p0, NelderMead(), Optim.Options(iterations = iterations))
    popt = Optim.minimizer(result)
    isfinite(Optim.minimum(result)) || throw(ArgumentError("direct-maternal optimizer did not find a finite objective"))
    # Checked before `se2`, which `negloglik` also assigns, is set below (#424).
    dm_scale = max(_log_cholesky_scale(popt[1:3], 2), exp(popt[4]))
    converged = _nelder_mead_converged(negloglik, result;
        free = vcat(_log_cholesky_interior(popt[1:3], 2; scale = dm_scale),
                    exp(popt[4]) > _NELDER_MEAD_BOUNDARY_SHARE * dm_scale))
    Graw = _try_chol_params_to_cov(popt[1:3], 2)
    Graw === nothing && throw(ArgumentError("direct-maternal optimizer did not return a finite positive-definite genetic covariance"))
    G_dm = Matrix(Symmetric(Graw))
    se2 = exp(popt[4])
    isfinite(se2) && se2 > 0 || throw(ArgumentError("direct-maternal optimizer did not return a finite positive residual variance"))
    loglik, beta, ad, am = _direct_maternal_dense(yv, Xd, Zdd, Zmd, A, G_dm, se2)
    r_am = G_dm[1, 2] / sqrt(G_dm[1, 1] * G_dm[2, 2])
    fit = (
        variance_components = (
            G_dm = G_dm,
            sigma_ad = G_dm[1, 1],
            sigma_am = G_dm[2, 2],
            sigma_dm = G_dm[1, 2],
            sigma_e2 = se2,
        ),
        genetic_correlation = r_am,
        beta = beta,
        direct_effects = (ids = aids, values = ad),
        maternal_effects = (ids = aids, values = am),
        loglik = loglik,
        converged = converged,
    )
    return (fit = fit, dense = (yv = yv, Xd = Xd, Zdd = Zdd, Zmd = Zmd, A = A))
end

# Central-difference Hessian of `f` at `theta` with per-coordinate steps `h`. Fills the upper
# triangle only and mirrors it (10 cells x 4 evaluations = 40 for d = 4, not 64; #411).
function _direct_maternal_fd_hessian(f, theta::AbstractVector, h::AbstractVector)
    d = length(theta)
    H = zeros(d, d)
    for i in 1:d, j in i:d
        ei = zeros(d); ei[i] = h[i]
        ej = zeros(d); ej[j] = h[j]
        H[i, j] = (f(theta + ei + ej) - f(theta + ei - ej) -
                   f(theta - ei + ej) + f(theta - ei - ej)) / (4 * h[i] * h[j])
        H[j, i] = H[i, j]
    end
    return H
end

"""
    direct_maternal_interval(y, X, Zd, Zm, Ainv; level = 0.95, initial = nothing,
                             iterations = 200, ids = nothing, fd_step = 1e-4,
                             max_dense_cells = 1_000_000)
    direct_maternal_interval(fit, y, X, Zd, Zm, Ainv; level = 0.95, fd_step = 1e-4,
                             max_dense_cells = 1_000_000)

Asymptotic delta-method standard errors and confidence intervals for the
direct–maternal REML model ([`fit_direct_maternal_reml`](@ref)). Fits the model,
forms the observed information as the central finite-difference Hessian of the
dense REML log-likelihood over the four natural variance components
`θ = (σ²_ad, σ²_am, σ_dm, σ²e)` at the optimum, inverts it for `cov(θ̂)`, and
delta-transforms to each reported quantity — the SAME finite-difference-Hessian +
delta machinery as [`repeatability_interval`](@ref).

Returns a `NamedTuple` with per-component `(estimate, se, lower, upper)` records
for the variance components (`sigma_ad`, `sigma_am`, `sigma_dm`, `sigma_e2`), the
direct–maternal genetic correlation `r_am` (Fisher-`z` interval, so it stays in
`(-1, 1)`), and the Willham labelled triple `direct_heritability` (`σ²_ad/σ²_P`),
`maternal_ratio` (`σ²_am/σ²_P`), and `total_heritability`
(`h²_T = (σ²_ad + 1.5·σ_dm + 0.5·σ²_am)/σ²_P`, Willham (1972), with
`σ²_P = σ²_ad + σ²_am + σ_dm + σ²e` — the SAME convention as the R
`total_heritability()` surface).

The second form takes an ALREADY-FITTED [`fit_direct_maternal_reml`](@ref) result
(`fit`) with the same `y, X, Zd, Zm, Ainv` it was fitted on and does NOT refit;
only the finite-difference Hessian at `fit.variance_components` is computed. The
first form repeats the whole dense fit (#411), which is the dominant cost. The fit
must come from these inputs; this is not checked beyond the dense-size guard.

`fd_step` is the relative step for the three variances. The covariance `σ_dm` uses
ten times `fd_step` times `sqrt(σ²_ad σ²_am)` (the default `1e-4` gives `1e-3`), so
a covariance near zero still gets a usable step. A fit with `|r_am|` very close to 1
can fail at this larger step and is reported as undefined, as at a boundary.
Warning: an `fd_step` above about 1e-3 makes the covariance standard error worse,
because the covariance uses ten times it.

INTERVALS ARE ASYMPTOTIC / UNCALIBRATED (normal-`z` Wald / delta on the observed
REML information; Fisher-`z` for `r_am`), NOT coverage-calibrated — the same house
convention as every other interval helper. Variance-component Wald bounds are NOT
clamped (a lower bound may fall below 0 on a flat surface; that is honest and
flagged by `information_posdef`). If the observed information is not positive
definite (flat surface / boundary optimum, e.g. `|r_am| → 1`) the interval is
undefined and an error is thrown, mirroring [`repeatability_interval`](@ref).
Internal / opt-in; this does NOT change the fitted result or any R-facing surface.
"""
function direct_maternal_interval(
    y::AbstractVector, X::AbstractMatrix, Zd::AbstractMatrix, Zm::AbstractMatrix,
    Ainv::AbstractMatrix;
    level::Real = 0.95,
    initial = nothing,
    iterations::Integer = 200,
    ids = nothing,
    fd_step::Real = 1e-4,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    fit, dense = _fit_direct_maternal_reml_dense(y, X, Zd, Zm, Ainv; initial = initial,
                                                 iterations = iterations, ids = ids,
                                                 max_dense_cells = max_dense_cells)
    return _direct_maternal_interval_from_fit(fit, y, X, Zd, Zm, Ainv;
        level = level, fd_step = fd_step, dense = dense)
end

function direct_maternal_interval(
    fit::NamedTuple,
    y::AbstractVector, X::AbstractMatrix, Zd::AbstractMatrix, Zm::AbstractMatrix,
    Ainv::AbstractMatrix;
    level::Real = 0.95,
    fd_step::Real = 1e-4,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    n = length(y)
    max_dense_cells > 0 ||
        throw(ArgumentError("max_dense_cells must be a positive integer"))
    n * n <= max_dense_cells ||
        throw(ArgumentError("dense direct-maternal REML would form an $(n)×$(n) covariance " *
            "($(n * n) cells) exceeding max_dense_cells=$(max_dense_cells)"))
    return _direct_maternal_interval_from_fit(fit, y, X, Zd, Zm, Ainv;
        level = level, fd_step = fd_step)
end

# Interval from an already-fitted direct-maternal REML result (no refit).
function _direct_maternal_interval_from_fit(fit, y, X, Zd, Zm, Ainv; level, fd_step,
                                            dense = nothing)
    vc = fit.variance_components
    theta = [vc.sigma_ad, vc.sigma_am, vc.sigma_dm, vc.sigma_e2]

    yv, Xd, Zdd, Zmd, A = dense === nothing ?
        (Float64.(y), Matrix{Float64}(X), Matrix{Float64}(Zd), Matrix{Float64}(Zm),
         _dense_relationship_inverse(Ainv)) :
        (dense.yv, dense.Xd, dense.Zdd, dense.Zmd, dense.A)
    # REML loglik as a function of the natural VCs (G = [σ²_ad σ_dm; σ_dm σ²_am]).
    function loglik(t)
        G = [t[1] t[3]; t[3] t[2]]
        se2 = t[4]
        se2 > 0 || return NaN
        try
            return _direct_maternal_dense(yv, Xd, Zdd, Zmd, A, G, se2)[1]
        catch err
            (err isa PosDefException || err isa SingularException) && return NaN
            rethrow()
        end
    end

    # observed information = −Hessian of the REML loglik (central finite differences)
    h = _direct_maternal_component_steps(theta, fd_step)
    H = _direct_maternal_fd_hessian(loglik, theta, h)
    all(isfinite, H) ||
        throw(ArgumentError("direct–maternal interval undefined: the REML surface is not " *
            "finite under perturbation (boundary optimum / non-PD G_dm; e.g. |r_am| → 1)"))
    info = Symmetric(-H)
    isposdef(info) ||
        throw(ArgumentError("direct–maternal interval undefined: REML information is not " *
            "positive definite (flat surface / boundary optimum)"))
    covar = inv(info)

    zq = _standard_normal_quantile((1 + level) / 2)
    seof(g) = sqrt(max(dot(g, covar * g), 0.0))
    function wald(est, g)
        s = seof(g)
        return (estimate = est, se = s, lower = est - zq * s, upper = est + zq * s)
    end

    sad, sam, sdm, se2 = theta
    sP = sad + sam + sdm + se2

    # variance components: gradients are the standard basis vectors
    vc_out = (
        sigma_ad = wald(sad, [1.0, 0.0, 0.0, 0.0]),
        sigma_am = wald(sam, [0.0, 1.0, 0.0, 0.0]),
        sigma_dm = wald(sdm, [0.0, 0.0, 1.0, 0.0]),
        sigma_e2 = wald(se2, [0.0, 0.0, 0.0, 1.0]),
    )

    # genetic correlation r_am = σ_dm / sqrt(σ²_ad σ²_am); Fisher-z interval
    r = fit.genetic_correlation
    abs(r) < 1 || throw(ArgumentError("direct–maternal r_am is on the ±1 boundary; interval undefined"))
    denom = sqrt(sad * sam)
    gr = [-0.5 * r / sad, -0.5 * r / sam, 1.0 / denom, 0.0]
    se_r = seof(gr)
    zr = atanh(r); se_zr = se_r / (1 - r^2)
    r_ci = (estimate = r, se = se_r, method = :fisher_z,
            lower = tanh(zr - zq * se_zr), upper = tanh(zr + zq * se_zr))

    # Willham labelled triple over σ²_P = σ²_ad + σ²_am + σ_dm + σ²e
    sP2 = sP^2
    direct_h2 = wald(sad / sP, [(sP - sad) / sP2, -sad / sP2, -sad / sP2, -sad / sP2])
    m2 = wald(sam / sP, [-sam / sP2, (sP - sam) / sP2, -sam / sP2, -sam / sP2])
    N = sad + 1.5 * sdm + 0.5 * sam
    total_h2 = wald(N / sP,
        [(sP - N) / sP2, (0.5 * sP - N) / sP2, (1.5 * sP - N) / sP2, -N / sP2])

    return (
        level = level,
        converged = fit.converged,
        variance_components = vc_out,
        genetic_correlation = r_ci,
        direct_heritability = direct_h2,
        maternal_ratio = m2,
        total_heritability = merge(total_h2,
            (convention = "Willham (1972): (σ²_ad + 1.5σ_dm + 0.5σ²_am)/σ²_P, σ²_P = σ²_ad+σ²_am+σ_dm+σ²e",)),
        interval_method = "asymptotic_delta_uncalibrated",
        information_posdef = true,
    )
end

# Repeatability dense loglik = the two-effect dense loglik with the
# permanent-environment effect sharing Z and carrying an identity relationship.
function _repeatability_dense(y, X, Z, A, sigma_a2, sigma_pe2, sigma_e2)
    na = size(A, 1)
    return _two_effect_dense(y, X, Z, A, Z, Matrix(1.0I, na, na), sigma_a2, sigma_pe2, sigma_e2)
end

"""
    fit_repeatability_reml(y, X, Z, Ainv; initial, iterations = 200, ids = nothing,
                           max_dense_cells = $(DEFAULT_MAX_DENSE_CELLS))

Estimate the three variance components `(sigma_a2, sigma_pe2, sigma_e2)` of the
repeatability / permanent-environment animal model by REML, by maximizing the
dense two-random-effect REML log-likelihood over the log-variances (NelderMead).

Returns a `NamedTuple` with `variance_components`, the repeatability
`t = (sigma_a2 + sigma_pe2) / total`, the heritability `h² = sigma_a2 / total`,
`beta`, the `a` / `pe` BLUPs at the estimate, `loglik`, and `converged`, plus
#365 convention fields (`loglik_convention = :reml_omit_2pi`,
`loglik_full_constant_offset = −½(n−p)log(2π)`,
`loglik_comparable_across_routes = false`). Raw `loglik` is **not** comparable
to the sparse repeatability route (`fit_multi_effect` /
`fit_sparse_multi_effect_aireml` under `scale_method = "auto"`) without
`comparable_loglik` — AIC / LRT across those routes is silently wrong
by exactly that offset.

Experimental and validation-scale: it forms the dense `n×n` marginal covariance,
so it is for small problems, not production. REML-only. Uncertainty intervals for
`t` / `h²` and the R model-spec mapping are not part of this function. Separating
`sigma_a2` from `sigma_pe2` needs relationship contrast and replication; on small
data the optimum can sit on a boundary (one variance → 0). With one record per
animal `Z Z' = I`, so `sigma_pe2` and `sigma_e2` are not separable; a fit-free rank
check warns before fitting (#416) and does not change the fit. Covariances are
formed before normalization and may overflow or underflow; nonfinite columns
skip the check. No warning is not evidence of identification or practical precision.

Unlike [`fit_variance_components`](@ref)/[`gaussian_loglik`](@ref), this function
takes raw `y`/`X`/`Z`/`Ainv` (no `AnimalModelSpec`) and previously formed the dense
`n×n` marginal via `inv(Symmetric(Matrix{Float64}(Ainv)))` with no size guard at
all (hsquared#217). `max_dense_cells` (default `$(DEFAULT_MAX_DENSE_CELLS)`) now
guards this path the same way the spec-based fitters are guarded, checked BEFORE
the dense inverse is formed.
"""
function fit_repeatability_reml(
    y::AbstractVector,
    X::AbstractMatrix,
    Z::AbstractMatrix,
    Ainv::AbstractMatrix;
    initial = nothing,
    iterations::Integer = 200,
    ids = nothing,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    return _fit_repeatability_reml_dense(y, X, Z, Ainv; initial = initial,
        iterations = iterations, ids = ids, max_dense_cells = max_dense_cells).fit
end

# The fit plus the dense inputs it built (`yv`, `Xd`, `Zd`, `A`), so a refitting
# interval reuses `A` instead of inverting `Ainv` again (#411).
function _fit_repeatability_reml_dense(
    y::AbstractVector,
    X::AbstractMatrix,
    Z::AbstractMatrix,
    Ainv::AbstractMatrix;
    initial = nothing,
    iterations::Integer = 200,
    ids = nothing,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    if initial === nothing
        s0 = _scale_aware_start(y, 2)
        initial = (sigma_a2 = s0[1], sigma_pe2 = s0[2], sigma_e2 = s0[3])
    end
    starts = [_likelihood_positive("initial sigma_a2", initial.sigma_a2), _likelihood_positive("initial sigma_pe2", initial.sigma_pe2), _likelihood_positive("initial sigma_e2", initial.sigma_e2)]
    iterations >= 1 || throw(ArgumentError("iterations must be at least 1"))
    n = length(y)
    size(X, 1) == n || throw(ArgumentError("X must have one row per record"))
    size(Z, 1) == n || throw(ArgumentError("Z must have one row per record"))
    na = size(Ainv, 1)
    size(Ainv, 2) == na || throw(ArgumentError("Ainv must be square"))
    size(Z, 2) == na || throw(ArgumentError("Z columns must match Ainv dimensions"))
    encoded_ids = ids === nothing ? collect(1:na) : collect(ids)
    length(encoded_ids) == na ||
        throw(ArgumentError("ids length must match Ainv dimensions"))
    _check_dense_validation_size(n, na, max_dense_cells)

    yv, Xs = _likelihood_design(y, X)
    Zs, Q, _ = _likelihood_random_inputs(Z, Ainv, n, 1)
    encoded_ids = _likelihood_effect_ids(encoded_ids, na, "ids")
    A = _dense_relationship_covariance(Q)
    Xd = Matrix{Float64}(Xs)
    Zd = Matrix{Float64}(Zs)
    _warn_weak_identifiability_repeatability(Zd, A, n)
    Ipe = Matrix(1.0I, size(A, 1), size(A, 1))
    GA = Zd * A * transpose(Zd)
    GI = Zd * Ipe * transpose(Zd)
    function objective(p)
        variances = _try_positive_exp(p)
        variances === nothing && return Inf
        try
            value = -_two_effect_dense_pre(yv, Xd, Zd, A, GA, Zd, Ipe, GI, variances...)[1]
            return isfinite(value) ? value : Inf
        catch err
            _likelihood_proposal_failure(err) && return Inf
            rethrow()
        end
    end
    p0 = log.(starts)
    result = optimize(objective, p0, NelderMead(), Optim.Options(iterations = iterations))
    isfinite(Optim.minimum(result)) || throw(ArgumentError("repeatability optimizer did not find a finite objective"))
    converged = _nelder_mead_converged(objective, result;
                                       free = _nelder_mead_interior(exp.(Optim.minimizer(result))))
    variances = _try_positive_exp(Optim.minimizer(result))
    variances === nothing && throw(ArgumentError("repeatability optimizer did not return finite positive variances"))
    sigma_a2, sigma_pe2, sigma_e2 = variances
    loglik, beta, ahat, pehat =
        _repeatability_dense(yv, Xd, Zd, A, sigma_a2, sigma_pe2, sigma_e2)
    total = sigma_a2 + sigma_pe2 + sigma_e2
    isfinite(total) && total > 0 || throw(ArgumentError("repeatability optimizer returned a nonfinite total variance"))
    p = size(Xd, 2)
    fit = merge((
        variance_components = (sigma_a2 = sigma_a2, sigma_pe2 = sigma_pe2, sigma_e2 = sigma_e2),
        repeatability = (sigma_a2 + sigma_pe2) / total,
        heritability = sigma_a2 / total,
        beta = beta,
        animal_effects = (ids = encoded_ids, values = ahat),
        permanent_effects = (ids = encoded_ids, values = pehat),
        loglik = loglik,
        converged = converged,
    ), loglik_convention_fields(LOGLIK_CONVENTION_OMIT_2PI, n, p))
    return (fit = fit, dense = (yv = yv, Xd = Xd, Zd = Zd, A = A))
end

function _repeatability_boundary_interval(t, level, converged)
    return (
        repeatability = t,
        lower = NaN,
        upper = NaN,
        level = level,
        se = NaN,
        converged = converged,
        boundary = true,
        lower_clamped = false,
        upper_clamped = false,
    )
end

# Interval from an already-fitted repeatability REML result. The public
# function refits, then lands here so a constructed near-boundary or
# non-converged fit can be checked without relying on NelderMead.
function _repeatability_interval_from_fit(
    fit,
    y::AbstractVector,
    X::AbstractMatrix,
    Z::AbstractMatrix,
    Ainv::AbstractMatrix;
    level::Real,
    fd_step::Real,
    boundary_tol::Real,
    dense = nothing,
)
    vc = fit.variance_components
    theta = Float64[vc.sigma_a2, vc.sigma_pe2, vc.sigma_e2]
    total = sum(theta)
    t = (theta[1] + theta[2]) / total
    converged = fit.converged === true
    converged || return _repeatability_boundary_interval(t, level, false)
    (all(isfinite, theta) && isfinite(total) && total > 0) ||
        return _repeatability_boundary_interval(t, level, true)
    h = _uncertainty_component_steps(theta, fd_step)
    on_boundary = any(theta[i] / total <= boundary_tol for i in eachindex(theta)) ||
                  !all(theta .- 2 .* h .> 0) ||
                  !(boundary_tol < t < 1 - boundary_tol)
    on_boundary && return _repeatability_boundary_interval(t, level, true)

    yv, Xd, Zd, A = dense === nothing ?
        (Float64.(y), Matrix{Float64}(X), Matrix{Float64}(Z), _dense_relationship_inverse(Ainv)) :
        (dense.yv, dense.Xd, dense.Zd, dense.A)
    Ipe = Matrix(1.0I, size(A, 1), size(A, 1))
    GA = Zd * A * transpose(Zd)
    GI = Zd * Ipe * transpose(Zd)
    loglik(p) = _two_effect_dense_pre(yv, Xd, Zd, A, GA, Zd, Ipe, GI, p[1], p[2], p[3])[1]
    info = _reml_fd_information(loglik, theta, fd_step)
    if !(all(isfinite, info) && isposdef(info))
        return _repeatability_boundary_interval(t, level, true)
    end
    covar = inv(info)
    g = [theta[3] / total^2, theta[3] / total^2, -(theta[1] + theta[2]) / total^2]
    se = sqrt(max(dot(g, covar * g), 0.0))
    (isfinite(se) && se > 0) || return _repeatability_boundary_interval(t, level, true)

    z = _standard_normal_quantile((1 + level) / 2)
    eta = log(t / (1 - t))
    se_eta = se / (t * (1 - t))
    lower = 1 / (1 + exp(-(eta - z * se_eta)))
    upper = 1 / (1 + exp(-(eta + z * se_eta)))
    return (
        repeatability = t,
        lower = lower,
        upper = upper,
        level = level,
        se = se,
        converged = true,
        boundary = false,
        lower_clamped = lower <= 1e-6,
        upper_clamped = upper >= 1 - 1e-6,
    )
end

"""
    repeatability_interval(y, X, Z, Ainv; level = 0.95, initial = ..., iterations = 200,
                           ids = nothing, fd_step = 1e-4, boundary_tol = 1e-6,
                           max_dense_cells = $(DEFAULT_MAX_DENSE_CELLS))
    repeatability_interval(fit, y, X, Z, Ainv; level = 0.95, fd_step = 1e-4,
                           boundary_tol = 1e-6, max_dense_cells = $(DEFAULT_MAX_DENSE_CELLS))

Asymptotic delta-method confidence interval for the repeatability
`t = (σ²a + σ²pe) / (σ²a + σ²pe + σ²e)` of the repeatability / permanent-environment
animal model. Fits by REML ([`fit_repeatability_reml`](@ref)), forms the observed
information as the central finite-difference Hessian of the REML log-likelihood at
the optimum, and applies the delta method to `t` on the logit scale (so the
interval lies in `(0, 1)`). Returns
`(repeatability, lower, upper, level, se, converged, boundary, lower_clamped, upper_clamped)`.

The second form takes an ALREADY-FITTED [`fit_repeatability_reml`](@ref) result
(`fit`) together with the same `y, X, Z, Ainv` it was fitted on, and does NOT
refit: only the finite-difference information at `fit.variance_components` is
computed. A caller that has just fitted (for example the R bridge) should use it,
because the first form repeats the whole dense Nelder-Mead fit (#411). The fit
must come from these inputs; this is not checked beyond the dense-size guard.

`max_dense_cells` is the same dense validation-size guard as
[`fit_repeatability_reml`](@ref). Both forms form a dense `A = inv(Ainv)` and
refuse, before doing so, a model with `nobs² + nanimals² > max_dense_cells`; the
refitting form forwards the cap to its fit, so a cap raised for the fit is honoured
by the interval too.

Experimental, asymptotic. `t` is the well-identified summary of this model (the
`σ²a`/`σ²pe` split is weakly identified, so a per-component SE is unreliable, but
`t` is stable). A non-converged fit, a component too close to zero for a
finite-difference step that stays positive, or a repeatability on the `(0, 1)`
rail returns `NaN` limits with `boundary = true` rather than a number from
outside the parameter space.
"""
function repeatability_interval(
    y::AbstractVector, X::AbstractMatrix, Z::AbstractMatrix, Ainv::AbstractMatrix;
    level::Real = 0.95,
    initial = nothing,
    iterations::Integer = 200, ids = nothing, fd_step::Real = 1e-4,
    boundary_tol::Real = 1e-6,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    fd_step = _validate_uncertainty_fd_step(fd_step)
    boundary_tol = _validate_boundary_tol(boundary_tol)
    fit, dense = _fit_repeatability_reml_dense(y, X, Z, Ainv; initial = initial,
        iterations = iterations, ids = ids, max_dense_cells = max_dense_cells)
    return _repeatability_interval_from_fit(
        fit, y, X, Z, Ainv;
        level = level, fd_step = fd_step, boundary_tol = boundary_tol, dense = dense,
    )
end

function repeatability_interval(
    fit::NamedTuple,
    y::AbstractVector, X::AbstractMatrix, Z::AbstractMatrix, Ainv::AbstractMatrix;
    level::Real = 0.95, fd_step::Real = 1e-4, boundary_tol::Real = 1e-6,
    max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    fd_step = _validate_uncertainty_fd_step(fd_step)
    boundary_tol = _validate_boundary_tol(boundary_tol)
    _check_dense_validation_size(length(y), size(Ainv, 1), max_dense_cells)
    return _repeatability_interval_from_fit(
        fit, y, X, Z, Ainv;
        level = level, fd_step = fd_step, boundary_tol = boundary_tol,
    )
end

"""
    fit_animal_model(spec; target = :variance_components, ...)

Fit or solve the Phase 1 Gaussian animal-model engine target for a validated
[`AnimalModelSpec`](@ref).

The default `target = :variance_components` dispatches to
[`fit_variance_components`](@ref), the experimental dense validation optimizer.
`target = :sparse_reml` dispatches to [`fit_sparse_reml`](@ref), the
experimental sparse REML validation optimizer.
`target = :ai_reml` dispatches to [`fit_ai_reml`](@ref), the experimental
sparse average-information REML validation optimizer.
`target = :henderson_mme` requires supplied `variance_components` and returns a
[`HendersonMMEResult`](@ref). The Henderson target solves mixed-model equations
at supplied variance components; it does not estimate them and does not return
log-likelihood, AIC, `df`, or optimizer diagnostics.
"""
function fit_animal_model(
    spec::AnimalModelSpec;
    target = :variance_components,
    variance_components = nothing,
    kwargs...,
)
    normalized_target = _coerce_fit_target(target)

    if normalized_target == :variance_components
        variance_components === nothing ||
            throw(ArgumentError("variance_components is only used when target = :henderson_mme"))
        return fit_variance_components(spec; kwargs...)
    end

    if normalized_target == :sparse_reml
        variance_components === nothing ||
            throw(ArgumentError("variance_components is not used when target = :sparse_reml"))
        return fit_sparse_reml(spec; kwargs...)
    end

    if normalized_target == :ai_reml
        variance_components === nothing ||
            throw(ArgumentError("variance_components is not used when target = :ai_reml"))
        return fit_ai_reml(spec; kwargs...)
    end

    isempty(kwargs) ||
        throw(ArgumentError("target = :henderson_mme does not accept optimizer keyword arguments"))
    sigma_a2, sigma_e2 = _coerce_supplied_variance_components(variance_components)
    return henderson_mme(spec, sigma_a2, sigma_e2)
end

function fit_animal_model(
    y::AbstractVector,
    X::AbstractMatrix,
    Z::AbstractMatrix,
    Ainv::AbstractMatrix;
    ids = nothing,
    family = GaussianFamily(),
    method = :REML,
    target = :variance_components,
    variance_components = nothing,
    relationship_diag = nothing,
    kwargs...,
)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ids, family = family, method = method,
                             relationship_diag = relationship_diag)
    return fit_animal_model(
        spec;
        target = target,
        variance_components = variance_components,
        kwargs...,
    )
end

"""
    variance_components(fit)

Return the additive and residual variance components from an experimental
low-level [`AnimalModelFit`](@ref).
"""
function variance_components(fit::AnimalModelFit)
    return fit.variance_components
end

function variance_components(result::HendersonMMEResult)
    return (sigma_a2 = result.sigma_a2, sigma_e2 = result.sigma_e2)
end

"""
    fixed_effects(fit)

Return the fixed-effect estimates from an experimental low-level
[`AnimalModelFit`](@ref).
"""
function fixed_effects(fit::AnimalModelFit)
    return copy(fit.likelihood.beta)
end

function fixed_effects(result::HendersonMMEResult)
    return copy(result.beta)
end

"""
    fit_diagnostics(fit)

Return compact status metadata for an experimental low-level fit result.

This is an extractor over fields already stored on the result object. It does
not refit a model, run an optimizer, compute PEV/reliability, or change the
bridge-facing [`result_payload`](@ref) contract.
"""
function fit_diagnostics(fit::AnimalModelFit)
    vc = variance_components(fit)

    return (
        engine = :julia,
        result_type = :animal_model_fit,
        target = fit.target,
        method = fit.likelihood.method,
        family = :gaussian,
        converged = fit.converged,
        optimizer_status = fit.optimizer_status,
        iterations = fit.iterations,
        loglik = fit.likelihood.loglik,
        df = fit.likelihood.nfixed + length(vc),
        nobs = fit.likelihood.nobs,
        dense_validation_path = fit.dense_validation_path,
        sparse_mme_path = fit.sparse_mme_path,
        variance_components_source = fit.variance_components_source,
    )
end

function fit_diagnostics(result::HendersonMMEResult)
    return (
        engine = :julia,
        result_type = :henderson_mme,
        target = :henderson_mme,
        method = result.spec.method,
        family = :gaussian,
        converged = true,
        optimizer_status = "not_applicable",
        iterations = 0,
        loglik = nothing,
        df = nothing,
        nobs = length(result.spec.y),
        dense_validation_path = false,
        sparse_mme_path = true,
        variance_components_source = :supplied,
    )
end

"""
    breeding_values(fit)

Return animal-effect BLUPs/EBVs for an experimental low-level
[`AnimalModelFit`](@ref).

The current implementation solves Henderson's mixed-model equations at the
fit's variance components and returns the animal-effect block. Variance
component estimation is still the experimental dense path; this only changes
the EBV/BLUP extraction equation solve.
"""
function breeding_values(fit::AnimalModelFit)
    vc = fit.variance_components
    return breeding_values(henderson_mme(fit.spec, vc.sigma_a2, vc.sigma_e2))
end

function breeding_values(result::HendersonMMEResult)
    return BreedingValues(result.animal_effects.ids, copy(result.animal_effects.values))
end

"""
    EBV(fit)

Alias for [`breeding_values`](@ref), matching the R twin's applied
quantitative-genetic extractor vocabulary.
"""
EBV(fit) = breeding_values(fit)

"""
    BLUP(fit)

Alias for [`breeding_values`](@ref). For the Phase 1 animal-effect block, the
returned values are the same animal BLUPs/EBVs as [`breeding_values`](@ref).
"""
BLUP(fit) = breeding_values(fit)

"""
    fitted_values(fit; include_random = true)

Return fitted values for an experimental low-level [`AnimalModelFit`](@ref).

The current implementation solves Henderson's mixed-model equations at the
fit's variance components, then computes `X * beta + Z * u` from that supplied
variance solution. Variance-component estimation is still the experimental
dense path.
"""
function fitted_values(fit::AnimalModelFit; include_random::Bool = true)
    vc = fit.variance_components
    mme = henderson_mme(fit.spec, vc.sigma_a2, vc.sigma_e2)
    return fitted_values(mme; include_random = include_random)
end

function fitted_values(result::HendersonMMEResult; include_random::Bool = true)
    spec = result.spec
    fitted = Matrix{Float64}(spec.X) * result.beta

    if include_random
        fitted = fitted + spec.Z * result.animal_effects.values
    end

    return Vector{Float64}(fitted)
end

"""
    heritability(fit)

Return narrow-sense heritability for the univariate Gaussian animal model:
`sigma_a2 / (sigma_a2 + sigma_e2)`. Fixed-effect variance is not included in
the denominator. For fit types that estimate permanent-environment,
common-environment, or maternal variance, those fitted components are included
in the corresponding heritability denominator.
Components must be finite and nonnegative, with at least one positive. The
ratio is scaled before summation to avoid overflow in the total variance.
"""
function heritability(fit::AnimalModelFit)
    _is_unidentified_ridge(fit) && return NaN
    vc = fit.variance_components
    return _gaussian_variance_fraction(vc.sigma_a2, vc.sigma_e2)
end

function heritability(result::HendersonMMEResult)
    vc = variance_components(result)
    return _gaussian_variance_fraction(vc.sigma_a2, vc.sigma_e2)
end

# Scale before summing: finite components can have an unrepresentable total.
function _gaussian_variance_fraction(sigma_a2::Real, sigma_e2::Real)
    sa, se = Float64(sigma_a2), Float64(sigma_e2)
    isfinite(sa) && sa >= 0 && isfinite(se) && se >= 0 ||
        throw(ArgumentError("Gaussian variance components must be finite and nonnegative after Float64 conversion"))
    scale = max(sa, se)
    scale > 0 || throw(ArgumentError("at least one Gaussian variance component must be positive"))
    a, e = sa / scale, se / scale
    return a / (a + e)
end

"""
    prediction_error_variance(fit; method = :auto)

Return prediction error variances for animal-effect BLUPs/EBVs from an
experimental low-level [`AnimalModelFit`](@ref).

`method = :auto` (the default since #350) picks `:selinv` when `Ainv` is sparse
(a pedigree precision) and `:dense` when it is dense (a genomic `Ginv`), because
the Takahashi recursion over a dense factor is slower than a dense inverse.
`:selinv` reads the random-effect diagonal of the mixed-model-equation
coefficient-matrix inverse through the Takahashi selected inverse of the sparse
coefficient matrix, whose cost is `Θ(Σⱼ|L[:,j]|²)`: it tracks the fill-in of the
factor, not `nnz(L)`, so `:selinv` is always memory-safe at pedigree scale but not
uniformly faster than `:dense` at moderate size on a high-fill pedigree. `:dense`
forms and inverts the dense coefficient matrix; it is the validation oracle and
agrees with `:selinv` to machine precision.
"""
function prediction_error_variance(fit::AnimalModelFit; method::Symbol = :auto)
    values = _pev_values(
        fit.spec,
        fit.variance_components.sigma_a2,
        fit.variance_components.sigma_e2,
        method,
    )
    return (ids = collect(fit.spec.ids), values = values)
end

"""
    prediction_error_variance(result::HendersonMMEResult; method = :auto)

Return prediction error variances for a supplied-variance Henderson MME
result.

Same `method` choices as [`prediction_error_variance(::AnimalModelFit)`](@ref):
`:auto` (default: `:selinv` for a sparse `Ainv`, `:dense` for a dense one),
`:selinv` (sparse Takahashi selected inverse) or `:dense` (the dense
coefficient-matrix inverse, validation oracle).
"""
function prediction_error_variance(result::HendersonMMEResult; method::Symbol = :auto)
    values = _pev_values(result.spec, result.sigma_a2, result.sigma_e2, method)
    return (ids = collect(result.spec.ids), values = values)
end

"""
    reliability(fit; method = :auto, pev = nothing)

Return animal-level reliability values for the Phase 1 univariate animal
model.

Reliability is computed as `1 - PEV_i / (sigma_a2 * A_ii)` with `A_ii` the
diagonal of the relationship matrix `A = inv(Ainv)` implied by the supplied
precision. For a pedigree `Ainv` this is `1 + F_i` (`F_i` the inbreeding
coefficient); for a genomic spec (`Ainv = Ginv`) it is
`diag(inv(Ginv)) = diag(G) + ridge` (the regularized genomic self-relationship,
often ≠ 1), so the ridge perturbs the reported reliability/accuracy and the same
extractor yields genomic reliabilities. `method` selects both the PEV path and
the `A_ii` path: `:auto` (default since #350) resolves to `:selinv` for a sparse
`Ainv` and `:dense` for a dense one; `:selinv` reads `diag(inv(Ainv))` through
the sparse Takahashi selected inverse of `Ainv` (no dense `A` is formed);
`:dense` forms `inv(Ainv)` densely (validation oracle). Values are not clipped;
small examples can expose weakly informed animals directly.

A supplied `pev` must contain finite nonnegative values and each model animal ID
exactly once. Values and relationship diagonals are aligned by ID; the returned
order follows `pev.ids`. Ratios are evaluated without requiring the intermediate
product `sigma_a2 * A_ii` to fit in `Float64`; a nonfinite ratio is rejected.
"""
function reliability(fit::AnimalModelFit; method::Symbol = :auto, pev = nothing)
    pev_res = pev === nothing ? prediction_error_variance(fit; method = method) : pev
    return _reliability_from_pev(fit.spec, fit.variance_components.sigma_a2, pev_res, method)
end

function reliability(result::HendersonMMEResult; method::Symbol = :auto)
    pev = prediction_error_variance(result; method = method)
    return _reliability_from_pev(result.spec, result.sigma_a2, pev, method)
end

function _reliability_from_pev(spec::AnimalModelSpec, sigma_a2::Real, pev, method::Symbol)
    ids, values = collect(pev.ids), Float64.(pev.values)
    n = length(spec.ids)
    length(ids) == length(values) == n ||
        throw(ArgumentError("PEV ids and values must have one entry per model animal"))
    all(v -> isfinite(v) && v >= 0, values) ||
        throw(ArgumentError("PEV values must be finite and nonnegative after Float64 conversion"))
    index = Dict(id => i for (i, id) in enumerate(spec.ids))
    length(index) == n && length(Set(ids)) == n && all(id -> haskey(index, id), ids) ||
        throw(ArgumentError("PEV ids must contain each unique model animal ID exactly once"))
    sa = Float64(sigma_a2)
    isfinite(sa) && sa > 0 ||
        throw(ArgumentError("sigma_a2 must be finite and positive after Float64 conversion"))
    diagonal = Float64.(_relationship_diag(spec, method))
    length(diagonal) == n && all(d -> isfinite(d) && d > 0, diagonal) ||
        throw(ArgumentError("relationship diagonal must be finite and positive for every animal"))
    # p/(sa*d) = (mp/(ma*md))*2^(ep-ea-ed). Mantissa products are bounded,
    # so neither an overflowing nor an underflowing denominator loses the ratio.
    ma, ea = frexp(sa)
    out = Vector{Float64}(undef, n)
    for i in eachindex(values)
        mp, ep = frexp(values[i])
        md, ed = frexp(diagonal[index[ids[i]]])
        ratio = values[i] == 0 ? 0.0 : ldexp(mp / (ma * md), ep - ea - ed)
        isfinite(ratio) || throw(ArgumentError("PEV divided by animal-level additive variance must be finite"))
        out[i] = 1 - ratio
    end
    return (ids = ids, values = out)
end

"""
    accuracy(fit; method = :dense)

Return animal-level accuracy values as `sqrt(reliability(fit; method))`.

This is a validation-scale extractor over the existing reliability method. It
does not add independent accuracy validation and it rejects non-finite or
out-of-range reliability values instead of silently clipping them. `method` is
forwarded to `reliability` unchanged (`:dense` is the tiny-validation reference;
`:selinv` avoids forming the dense `n×n` relationship matrix — see
[`reliability`](@ref)). The default stays `:dense` for byte-identical behavior;
callers at large pedigree scale should pass `method = :selinv` explicitly.
"""
function accuracy(fit; method::Symbol = :dense)
    return _accuracy_from_reliability(reliability(fit; method = method))
end

function _accuracy_from_reliability(reliability_result)
    ids = getproperty(reliability_result, :ids)
    values = Float64.(getproperty(reliability_result, :values))
    length(ids) == length(values) ||
        throw(ArgumentError("reliability ids and values must have the same length"))
    all(isfinite, values) ||
        throw(ArgumentError("reliability values must be finite to compute accuracy"))
    all(value -> 0 <= value <= 1, values) ||
        throw(ArgumentError("reliability values must be within [0, 1] to compute accuracy"))

    return (ids = collect(ids), values = sqrt.(values))
end

# Acklam (2003) rational approximation to the standard-normal quantile
# (|abs error| < 1.15e-9). Lets the heritability interval pick a two-sided z
# without a Distributions/SpecialFunctions dependency.
function _standard_normal_quantile(p::Real)
    0 < p < 1 || throw(ArgumentError("p must be in (0, 1)"))
    a = (-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02,
         1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00)
    b = (-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02,
         6.680131188771972e+01, -1.328068155288572e+01)
    c = (-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00,
         -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00)
    d = (7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00,
         3.754408661907416e+00)
    plow = 0.02425
    phigh = 1 - plow
    if p < plow
        q = sqrt(-2 * log(p))
        return (((((c[1] * q + c[2]) * q + c[3]) * q + c[4]) * q + c[5]) * q + c[6]) /
               ((((d[1] * q + d[2]) * q + d[3]) * q + d[4]) * q + 1)
    elseif p <= phigh
        q = p - 0.5
        r = q * q
        return (((((a[1] * r + a[2]) * r + a[3]) * r + a[4]) * r + a[5]) * r + a[6]) * q /
               (((((b[1] * r + b[2]) * r + b[3]) * r + b[4]) * r + b[5]) * r + 1)
    else
        q = sqrt(-2 * log(1 - p))
        return -(((((c[1] * q + c[2]) * q + c[3]) * q + c[4]) * q + c[5]) * q + c[6]) /
                ((((d[1] * q + d[2]) * q + d[3]) * q + d[4]) * q + 1)
    end
end

# 2x2 average-information (AI) matrix for (sigma_a2, sigma_e2) of the REML
# objective at the given variance components — the same AI metric fit_ai_reml
# uses. Its inverse is the asymptotic variance-component covariance. (Recomputed
# here rather than shared with the fit_ai_reml hot loop, which also needs the
# score and reuses its factor.)
function _reml_information_matrix(spec::AnimalModelSpec, sigma_a2::Real, sigma_e2::Real)
    X = Float64.(spec.X)
    Z = sparse(Float64.(spec.Z))
    y = Float64.(spec.y)
    nfixed = size(X, 2)
    lhs, rhs, _ = _sparse_mme_system(spec, sigma_a2, sigma_e2)
    factor = cholesky(Symmetric(lhs); check = true)
    solution = factor \ rhs
    beta = solution[1:nfixed]
    u = solution[(nfixed + 1):end]
    e = y .- X * beta .- Z * u
    wa = (Z * u) ./ sigma_a2
    we = e ./ sigma_e2
    Pwa = _reml_project(factor, X, Z, wa, sigma_e2, nfixed)
    Pwe = _reml_project(factor, X, Z, we, sigma_e2, nfixed)
    return Symmetric(0.5 .* [dot(wa, Pwa) dot(wa, Pwe); dot(we, Pwa) dot(we, Pwe)])
end

# Which information matrix an asymptotic standard error is built from.
#   :ai       — average information, 1/2 y'P Vi P Vj P y: the matrix AI-REML
#               optimises with, and what ASReml, WOMBAT, BLUPF90 and DMU invert.
#   :observed — observed information, -Hessian of the REML log-likelihood by
#               central finite differences: what a large-sample posterior SD
#               tracks (Bernstein-von Mises).
# Both are consistent; on one dataset they differ (observed = 2 AI - expected for
# a covariance linear in the components). See hsquared
# dev-test/se-investigation/RESULTS.md for a measured comparison.
function _validate_information(information)
    if information isa AbstractString
        throw(ArgumentError(
            "information must be a Symbol (:ai or :observed), not a String; " *
            "got $(repr(information)) — use information = :$(lowercase(strip(information)))",
        ))
    end
    information isa Symbol ||
        throw(ArgumentError(
            "information must be :ai (average information) or :observed " *
            "(finite-difference observed information); got $(repr(information))",
        ))
    information in (:ai, :observed) || throw(ArgumentError(
        "information must be :ai (average information) or :observed " *
        "(finite-difference observed information); got :$information"))
    return information
end

# Observed REML information for (sigma_a2, sigma_e2) of a univariate animal model:
# -Hessian of `sparse_reml_loglik` by central finite differences, with the spec,
# Ainv and log|Ainv| validated once and reused across the 12 evaluations.
function _univariate_observed_information(spec::AnimalModelSpec, sigma_a2::Real,
                                          sigma_e2::Real, fd_step::Real)
    fd_step = _validate_uncertainty_fd_step(fd_step)
    theta = [Float64(sigma_a2), Float64(sigma_e2)]
    h = _uncertainty_component_steps(theta, fd_step)
    all(theta .- 2 .* h .> 0) || throw(ArgumentError(
        "a variance component is too close to zero for a finite-difference " *
        "observed information (boundary optimum); use information = :ai"))
    validated, factor = _likelihood_validated_spec(spec)
    Ainv = sparse(Float64.(validated.Ainv))
    ld = logdet(factor)
    f(t) = _sparse_reml_loglik(validated, t[1], t[2], Ainv, ld).loglik
    return _reml_fd_information(f, theta, fd_step)
end

function _require_converged_univariate_uncertainty(
    fit::AnimalModelFit,
    caller::AbstractString,
)
    fit.converged === true ||
        throw(ArgumentError(
            "$caller requires a fit with converged = true; " *
            "optimizer_status = $(repr(fit.optimizer_status))",
        ))
    return nothing
end

# A singular information matrix (founders-only ridge, HSquared.jl #422) gives an
# `inv` that throws, or a finite inverse of arbitrary sign: SE 0.0 or 1e7. Refuse
# it instead. The threshold is far above rounding (about 1e-16) and far below any
# identified fit.
function _require_identified_information(info, caller::AbstractString)
    ev = eigvals(Symmetric(Matrix(info)))
    (all(isfinite, ev) && first(ev) > 1e-10 * last(ev)) ||
        throw(ArgumentError(
            "$caller: the information matrix is singular, so the " *
            "variance components are not identified (for example a " *
            "founders-only pedigree, A = I); no standard error is reported",
        ))
    return nothing
end

"""
    variance_component_covariance(fit)

Asymptotic covariance of the estimated `(sigma_a2, sigma_e2)` for a REML
[`AnimalModelFit`](@ref): the inverse of an information matrix. With
`information = :ai` (default) that is the average-information matrix; with
`information = :observed` it is the observed information, the central
finite-difference Hessian of the REML log-likelihood (step `fd_step`, relative).
This is a large-sample approximation and is unreliable on small samples, where the
REML surface is flat and the matrix is ill-conditioned. Experimental; REML only.
"""
function variance_component_covariance(fit::AnimalModelFit;
                                       information = :ai,
                                       fd_step::Real = 1e-4)
    _require_converged_univariate_uncertainty(fit, "variance_component_covariance")
    fit.spec.method == :REML ||
        throw(ArgumentError("variance_component_covariance requires a REML fit"))
    _validate_information(information)
    sa = fit.variance_components.sigma_a2
    se = fit.variance_components.sigma_e2
    info = information === :ai ? _reml_information_matrix(fit.spec, sa, se) :
           _univariate_observed_information(fit.spec, sa, se, fd_step)
    _require_identified_information(info, "variance_component_covariance")
    return inv(info)
end

"""
    variance_component_standard_errors(fit)

Asymptotic standard errors of `(sigma_a2, sigma_e2)` for a REML fit, as a
`NamedTuple`. See [`variance_component_covariance`](@ref) for the caveats.
"""
function variance_component_standard_errors(fit::AnimalModelFit;
                                            information = :ai,
                                            fd_step::Real = 1e-4)
    _require_converged_univariate_uncertainty(fit, "variance_component_standard_errors")
    cov = variance_component_covariance(fit; information = information, fd_step = fd_step)
    return (sigma_a2 = sqrt(cov[1, 1]), sigma_e2 = sqrt(cov[2, 2]))
end

"""
    heritability_standard_error(fit)

Delta-method asymptotic standard error of `h² = sigma_a2 / (sigma_a2 + sigma_e2)`
for a REML fit, from [`variance_component_covariance`](@ref). Asymptotic; see the
caveats there.
"""
function heritability_standard_error(fit::AnimalModelFit;
                                            information = :ai,
                                     fd_step::Real = 1e-4)
    _is_unidentified_ridge(fit) && return NaN
    _require_converged_univariate_uncertainty(fit, "heritability_standard_error")
    return _heritability_se_from_cov(fit, variance_component_covariance(
        fit; information = information, fd_step = fd_step))
end

"""
    variance_component_uncertainty(fit; level = 0.95)

All four delta-method uncertainty products of a converged REML
[`AnimalModelFit`](@ref) from ONE average-information matrix, as a `NamedTuple`
`(covariance, standard_errors, heritability_standard_error, heritability_interval)`.
Each field is bit-identical to the standalone call
([`variance_component_covariance`](@ref), [`variance_component_standard_errors`](@ref),
[`heritability_standard_error`](@ref), [`heritability_interval`](@ref) with
`method = :delta`), which each build and factorise their own matrix; calling them in a
row costs three factorisations where this costs one. The guards are theirs as well: a
non-converged or non-REML fit, a singular information matrix, or an `h²` estimate on
the `(0, 1)` boundary throws an `ArgumentError`, so a caller that needs each product to
fail independently should keep the standalone calls. Experimental; asymptotic, see
[`variance_component_covariance`](@ref) for the caveats.
"""
function variance_component_uncertainty(fit::AnimalModelFit; level::Real = 0.95,
                                       information = :ai,
                                       fd_step::Real = 1e-4)
    _validate_information(information)
    return _variance_component_uncertainty(fit, level,
        f -> variance_component_covariance(f; information = information, fd_step = fd_step))
end

function _variance_component_uncertainty(fit::AnimalModelFit, level::Real, covariance_builder)
    _require_converged_univariate_uncertainty(fit, "variance_component_uncertainty")
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    # Let the interval helper reject boundary estimates before the information
    # matrix is built, while retaining the single covariance calculation.
    cov_ref = Ref{Any}()
    interval = _heritability_interval_delta(fit, level, () -> (cov_ref[] = covariance_builder(fit)))
    cov = cov_ref[]
    return (covariance = cov,
            standard_errors = (sigma_a2 = sqrt(cov[1, 1]), sigma_e2 = sqrt(cov[2, 2])),
            heritability_standard_error = _heritability_se_from_cov(fit, cov),
            heritability_interval = interval)
end

function _heritability_se_from_cov(fit::AnimalModelFit, cov)
    sigma_a2 = fit.variance_components.sigma_a2
    sigma_e2 = fit.variance_components.sigma_e2
    denom = (sigma_a2 + sigma_e2)^2
    g = [sigma_e2 / denom, -sigma_a2 / denom]
    return sqrt(max(0.0, dot(g, cov * g)))
end

# Profile REML log-likelihood at a fixed heritability `h2`: maximize the REML
# objective over the total variance `V` along the ray
# `(sigma_a2, sigma_e2) = (h2*V, (1-h2)*V)`. A 1-D maximization reusing
# `sparse_reml_loglik`; the search bracket is anchored on the phenotypic-variance
# scale of `y`. `h2` must be strictly interior to `(0, 1)`. Used by the
# profile-likelihood heritability interval.
# Validate the spec once per interval and reuse the validated spec, Ainv and
# log|Ainv| across every profile evaluation (mirrors the hoist in `fit_sparse_reml`).
function _profile_reml_context(spec::AnimalModelSpec)
    p = size(spec.X, 2)
    p < length(spec.y) ||
        throw(ArgumentError("REML requires fewer fixed-effect columns than observations"))
    validated, factor = _likelihood_validated_spec(spec)
    Ainv = sparse(Float64.(validated.Ainv))
    return (spec = validated, Ainv = Ainv, logdet_Ainv = logdet(factor),
            mme = _profile_mme_workspace(validated, Ainv))
end

# One MME workspace per profile interval (#409). The coefficient matrix is
# C = [X'X X'Z; Z'X Z'Z] / sigma_e2 + blockdiag(0, Ainv) / sigma_a2; the two
# variance-free parts are stored once on one shared sparsity pattern, so each
# evaluation fills `lhs` in place and refactors with the cached symbolic analysis
# (`cholesky!`) instead of re-forming cross products, concatenating blocks and
# reordering. The entries are the same products `_sparse_mme_system` forms.
# Not thread-safe: `lhs` and the cached factor are mutated on every evaluation,
# so one workspace (and the profile context that owns it) must not be shared
# across tasks or threads; build a separate context per thread instead.
mutable struct _ProfileMMEWorkspace
    C::SparseMatrixCSC{Float64,Int}
    G::SparseMatrixCSC{Float64,Int}
    lhs::SparseMatrixCSC{Float64,Int}
    b::Vector{Float64}
    factor::Any
end

function _profile_mme_workspace(spec::AnimalModelSpec, Ainv::SparseMatrixCSC)
    y = Float64.(spec.y)
    X = sparse(Float64.(spec.X))
    Z = sparse(Float64.(spec.Z))
    Xt = transpose(X)
    Zt = transpose(Z)
    p = size(X, 2)
    C0 = [(Xt * X) (Xt * Z); (Zt * X) (Zt * Z)]
    G0 = blockdiag(spzeros(Float64, p, p), SparseMatrixCSC{Float64,Int}(Ainv))
    N = size(C0, 1)
    Ic, Jc, Vc = findnz(C0)
    Ig, Jg, Vg = findnz(G0)
    rows = vcat(Ic, Ig)
    cols = vcat(Jc, Jg)
    # Building both from the same (row, col) list gives identical colptr/rowval.
    C = sparse(rows, cols, vcat(Vc, zeros(length(Vg))), N, N)
    G = sparse(rows, cols, vcat(zeros(length(Vc)), Vg), N, N)
    (C.colptr == G.colptr && C.rowval == G.rowval) ||
        error("internal: profile MME workspace patterns differ")
    b = vcat(Vector{Float64}(Xt * y), Vector{Float64}(Zt * y))
    return _ProfileMMEWorkspace(C, G, copy(C), b, nothing)
end

# Factorise the workspace MME at (sigma_a2, sigma_e2); returns (factor, rhs).
function _profile_mme_factor!(ws::_ProfileMMEWorkspace, sigma_a2::Real, sigma_e2::Real)
    residual_precision = inv(Float64(sigma_e2))
    relationship_precision = inv(Float64(sigma_a2))
    nonzeros(ws.lhs) .= residual_precision .* nonzeros(ws.C) .+
                        relationship_precision .* nonzeros(ws.G)
    rhs = residual_precision .* ws.b
    _likelihood_check_finite("MME coefficient matrix", ws.lhs)
    _likelihood_check_finite("MME right-hand side", rhs)
    sym = Symmetric(ws.lhs)
    if ws.factor === nothing
        ws.factor = cholesky(sym; check = true)
    else
        try
            cholesky!(ws.factor, sym; check = true)
        catch err
            err isa LinearAlgebra.PosDefException || rethrow(err)
            # As in `_factorize!`: a failed refactorisation is retried fresh, so a
            # cache artefact is never reported as a property of the data.
            ws.factor = cholesky(sym; check = true)
        end
    end
    return ws.factor, rhs
end

# `_sparse_reml_loglik_parts` on the context's workspace.
function _profile_reml_parts(ctx, sigma_a2::Real, sigma_e2::Real)
    _SPARSE_REML_EVALS[] += 1
    factor, rhs = _profile_mme_factor!(ctx.mme, sigma_a2, sigma_e2)
    return _sparse_reml_loglik_from_factor(
        ctx.spec, sigma_a2, sigma_e2, ctx.Ainv, ctx.logdet_Ainv, factor, rhs)
end

# Same numerics as the public `sparse_reml_loglik`, minus the per-call validation.
function _profile_reml_eval(ctx, sigma_a2::Real, sigma_e2::Real)
    sigma_a2 = _likelihood_positive("sigma_a2", sigma_a2; precision = true)
    sigma_e2 = _likelihood_positive("sigma_e2", sigma_e2; precision = true)
    return _profile_reml_parts(ctx, sigma_a2, sigma_e2).result
end

_profile_reml_loglik(spec::AnimalModelSpec, h2::Real) =
    _profile_reml_loglik(_profile_reml_context(spec), h2)

# With (sigma_a2, sigma_e2) = (h2*V, (1-h2)*V) the REML objective is a scale family
# in V: the MME matrix scales as 1/V, so
#   loglik(V) = loglik(1) - 0.5 * ((n - p) * log(V) + quad(1) / V - quad(1)),
# with quad(1) = y'Py at V = 1. It is maximised at V = quad(1) / (n - p), so one
# factorisation per h2 replaces a 1-D search. The maximiser is clamped to the
# bracket the search used (1e-4 to 1e4 times the phenotypic variance of y); the
# objective is unimodal in V, so the clamp is the bracket maximum. A system that
# is not positive definite gives -Inf, as before.
function _profile_reml_loglik(ctx::NamedTuple, h2::Real)
    spec = ctx.spec
    0 < h2 < 1 || throw(ArgumentError("h2 must be in (0, 1)"))
    y = Float64.(spec.y)
    n = length(y)
    df = n - size(spec.X, 2)
    ybar = sum(y) / n
    v0 = max(sum(abs2, y .- ybar) / max(1, n - 1), eps())
    sigma_a2 = _likelihood_positive("sigma_a2", h2; precision = true)
    sigma_e2 = _likelihood_positive("sigma_e2", 1 - h2; precision = true)
    parts = try
        _profile_reml_parts(ctx, sigma_a2, sigma_e2)
    catch err
        err isa PosDefException && return -Inf
        rethrow()
    end
    quad = parts.quad
    V = clamp(quad / df, v0 * 1e-4, v0 * 1e4)
    return parts.result.loglik - 0.5 * (df * log(V) + quad / V - quad)
end

# Profile REML log-likelihood at a fixed additive variance `sigma_a2`: maximize
# over the NUISANCE residual variance `sigma_e2`. The sigma_a2 companion of
# `_profile_reml_loglik` (which profiles total variance at fixed h²); a 1-D
# maximization reusing `sparse_reml_loglik`, bracketed on the phenotypic variance
# of `y`. Used by `variance_component_interval`.
_profile_reml_loglik_sigma_a2(spec::AnimalModelSpec, sigma_a2::Real) =
    _profile_reml_loglik_sigma_a2(_profile_reml_context(spec), sigma_a2)

function _profile_reml_loglik_sigma_a2(ctx::NamedTuple, sigma_a2::Real)
    spec = ctx.spec
    sigma_a2 > 0 || throw(ArgumentError("sigma_a2 must be positive"))
    y = Float64.(spec.y)
    n = length(y)
    ybar = sum(y) / n
    v0 = max(sum(abs2, y .- ybar) / max(1, n - 1), eps())
    function objective(logE)
        sigma_e2 = exp(logE)
        try
            return -_profile_reml_eval(ctx, sigma_a2, sigma_e2).loglik
        catch err
            err isa PosDefException && return Inf
            rethrow()
        end
    end
    result = optimize(objective, log(v0 * 1e-6), log(v0 * 1e4))
    return -Optim.minimum(result)
end

# Root of `target` on the heritability axis for the profile interval. `anchor`
# is the point-estimate side where `target(anchor) < 0`; `bound` is the search
# boundary. If `target(bound) <= 0` the interval reaches the search bound and the
# (clamped) bound is returned; otherwise bisect to the crossing.
# A nonfinite evaluation or invalid anchor is an error, never a clamped endpoint.
function _profile_root(target, bound::Real, anchor::Real)
    isfinite(bound) && isfinite(anchor) ||
        throw(ArgumentError("profile bound and anchor must be finite"))
    function evaluated_target(x)
        value = target(x)
        isfinite(value) || throw(ArgumentError("profile target must be finite at every evaluated point"))
        return value
    end
    evaluated_target(anchor) < 0 ||
        throw(ArgumentError("profile anchor must lie strictly inside the interval (target < 0)"))
    evaluated_target(bound) > 0 || return float(bound)
    a, b = float(anchor), float(bound)
    for _ in 1:200
        m = a / 2 + b / 2
        fm = evaluated_target(m)
        (abs(fm) < 1e-9 || abs(b - a) < 1e-13) && return m
        (m == a || m == b) && return m
        fm < 0 ? (a = m) : (b = m)
    end
    throw(ArgumentError("profile root did not resolve within the bisection budget"))
end

# Memoize a profile target so the bound/anchor values `_profile_root` already
# evaluated are not recomputed for the clamped flags.
function _memoized_profile_target(f)
    cache = Dict{Float64,Float64}()
    return x -> get!(() -> Float64(f(x)), cache, Float64(x))
end

function _heritability_interval_profile(fit::AnimalModelFit; level::Real)
    fit.spec.method == :REML ||
        throw(ArgumentError("profile heritability interval requires a REML fit"))
    h2 = heritability(fit)
    0 < h2 < 1 ||
        throw(ArgumentError("heritability estimate is on the (0, 1) boundary; interval undefined"))
    spec = fit.spec
    ctx = _profile_reml_context(spec)
    llmax = fit.likelihood.loglik
    z = _standard_normal_quantile((1 + level) / 2)
    q = z * z
    target = _memoized_profile_target(h -> 2 * (llmax - _profile_reml_loglik(ctx, h)) - q)
    lo_bound = 1e-6
    up_bound = 1 - 1e-6
    lower = _profile_root(target, lo_bound, h2)
    upper = _profile_root(target, up_bound, h2)
    lower_clamped = target(lo_bound) <= 0
    upper_clamped = target(up_bound) <= 0
    return (heritability = h2, lower = lower, upper = upper, level = level,
            lower_clamped = lower_clamped, upper_clamped = upper_clamped,
            method = :profile)
end

"""
    heritability_interval(fit; level = 0.95, method = :delta)

Experimental two-sided confidence interval for `h²` of a REML
[`AnimalModelFit`](@ref).

`method = :delta` (default) builds the interval on the logit scale (delta method)
and back-transforms, so it always lies in `(0, 1)`; it returns
`(heritability, lower, upper, level, se, lower_clamped, upper_clamped, method)`.

`method = :profile` inverts the REML likelihood-ratio statistic: it profiles the
REML log-likelihood over the total variance at each fixed `h²` and reports the
`h²` range where `2·(ℓmax − ℓprofile(h²)) ≤ χ²₁,level`. Endpoints that reach the
`(0, 1)` search bounds are clamped. It returns
`(heritability, lower, upper, level, lower_clamped, upper_clamped, method)` (no
`se`). The `*_clamped` flags report endpoints that reached the numerical search
rails rather than a likelihood-ratio crossing.
Nonfinite profile targets or an invalid point-estimate anchor throw an
`ArgumentError`; they are not reported as numeric endpoints.

Both are large-sample approximations: on small samples the REML surface is flat,
so the intervals are wide.
At a REML boundary (`h²` at 0 or 1, a variance share at or below 1e-6),
`method = :profile` returns a one-sided profile interval (refs #412): `[L, 1]`
when `h²` is at 1 and `[0, U]` when `h²` is at 0. It uses the 50:50 mixture
cutoff, the chi-squared quantile on 1 degree of freedom at `level` (2.7055 at
95%). The result adds `boundary = true` and `sided` (`:one_sided_upper` or
`:one_sided_lower`). This also applies when `converged == false` at a boundary.
The default `method = :delta` is unchanged at a boundary, and the other
non-converged uncertainty functions still throw `ArgumentError`.

"""
function heritability_interval(fit::AnimalModelFit; level::Real = 0.95, method::Symbol = :delta,
                                            information = :ai, fd_step::Real = 1e-4)
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    _validate_information(information)
    method in (:delta, :profile) ||
        throw(ArgumentError("method must be :delta or :profile"))
    if _is_unidentified_ridge(fit)
        base = (heritability = NaN, lower = NaN, upper = NaN, level = level)
        return method === :delta ?
               (; base..., se = NaN, lower_clamped = false, upper_clamped = false,
                  method = method, reason = _ANIMAL_RESIDUAL_UNIDENTIFIABLE_MSG) :
               (; base..., lower_clamped = false, upper_clamped = false,
                  method = method, reason = _ANIMAL_RESIDUAL_UNIDENTIFIABLE_MSG)
    end
    side = fit.spec.method == :REML ? _univariate_boundary_side(fit) : :none
    # #412: a non-converged fit at a boundary still has a likelihood-defined
    # one-sided profile CI; otherwise the existing #437 refusal applies.
    if side !== :none && method === :profile
        return _heritability_interval_boundary_profile(fit; level = level)
    end
    _require_converged_univariate_uncertainty(fit, "heritability_interval")
    if method === :profile
        return _heritability_interval_profile(fit; level = level)
    end
    method === :delta ||
        throw(ArgumentError("method must be :delta or :profile"))
    return _heritability_interval_delta(
        fit, level, () -> variance_component_covariance(
            fit; information = information, fd_step = fd_step))
end

# Delta-method interval with the covariance supplied lazily, so a caller that
# already holds it (variance_components_plot_data) does not rebuild the
# information matrix. The boundary check still runs before the covariance is read.
function _heritability_interval_delta(fit::AnimalModelFit, level::Real, covfun)
    h2 = heritability(fit)
    0 < h2 < 1 ||
        throw(ArgumentError("heritability estimate is on the (0, 1) boundary; interval undefined"))
    se = _heritability_se_from_cov(fit, covfun())
    z = _standard_normal_quantile((1 + level) / 2)
    eta = log(h2 / (1 - h2))
    se_eta = se / (h2 * (1 - h2))
    lower = 1 / (1 + exp(-(eta - z * se_eta)))
    upper = 1 / (1 + exp(-(eta + z * se_eta)))
    return (heritability = h2, lower = lower, upper = upper, level = level, se = se,
            lower_clamped = lower <= 1e-6, upper_clamped = upper >= 1 - 1e-6,
            method = :delta)
end

function _variance_component_interval_profile(fit::AnimalModelFit; level::Real)
    fit.spec.method == :REML ||
        throw(ArgumentError("profile variance-component interval requires a REML fit"))
    sigma_a2 = fit.variance_components.sigma_a2
    sigma_a2 > 0 ||
        throw(ArgumentError("sigma_a2 estimate is on the boundary; interval undefined"))
    spec = fit.spec
    ctx = _profile_reml_context(spec)
    llmax = fit.likelihood.loglik
    z = _standard_normal_quantile((1 + level) / 2)
    q = z * z
    target = _memoized_profile_target(v -> 2 * (llmax - _profile_reml_loglik_sigma_a2(ctx, v)) - q)
    lo_bound = sigma_a2 * 1e-4
    up_bound = sigma_a2 * 1e4
    lower = _profile_root(target, lo_bound, sigma_a2)
    upper = _profile_root(target, up_bound, sigma_a2)
    lower_clamped = target(lo_bound) <= 0
    upper_clamped = target(up_bound) <= 0
    return (sigma_a2 = sigma_a2, lower = lower, upper = upper, level = level,
            lower_clamped = lower_clamped, upper_clamped = upper_clamped,
            method = :profile)
end

"""
    variance_component_interval(fit; level = 0.95, method = :profile)

Profile likelihood-ratio confidence interval for the additive variance component
`sigma_a2` of a REML [`AnimalModelFit`](@ref). It inverts
`2·(ℓmax − ℓprofile(sigma_a2)) ≤ χ²₁,level` while profiling the residual variance
`sigma_e2` as a NUISANCE at each candidate `sigma_a2` — the variance-component
companion of [`heritability_interval`](@ref) `method = :profile` (which profiles
the total variance at fixed `h²`).

Returns `(sigma_a2, lower, upper, level, lower_clamped, upper_clamped, method)`.
The `*_clamped` flags report an endpoint that reached the `(sigma_a2·1e-4,
sigma_a2·1e4)` search bound (the profile did not cross the χ² threshold within
range), so a non-crossing endpoint is self-describing — on small samples the REML
surface is flat and the interval clamps.

Applies unchanged to a genomic GBLUP / supplied-`Ginv` REML fit (`fit_gblup_reml`,
or any `method = :REML` spec with `Ginv` in the `Ainv` slot): the profiler reads
only the spec's precision through `sparse_reml_loglik`. On a genomic spec `sigma_a2`
is the GENOMIC additive variance and the interval is CONDITIONAL on the supplied
`Ginv` (ridge + centering), so the implied `A_ii = diag(inv(Ginv)) ≠ 1` — not a
pedigree-scale `sigma_a2`. If a failed profile evaluation, including a non-PD
precision, yields a nonfinite likelihood-ratio target, the interval throws an
`ArgumentError`; this is not a clamped confidence endpoint.

Experimental, asymptotic, REML only; no coverage calibration.
"""
function variance_component_interval(fit::AnimalModelFit; level::Real = 0.95,
                                     method::Symbol = :profile)
    _require_converged_univariate_uncertainty(fit, "variance_component_interval")
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    method === :profile ||
        throw(ArgumentError("variance_component_interval supports method = :profile only"))
    return _variance_component_interval_profile(fit; level = level)
end

function _plot_interval_failure_reason(err)
    if err isa ArgumentError
        return "argument_error: $(sprint(showerror, err))"
    elseif err isa PosDefException
        return "non_positive_definite_information"
    elseif err isa SingularException
        return "singular_information"
    elseif err isa DomainError
        return "domain_error: $(sprint(showerror, err))"
    end
    rethrow(err)
end

"""
    variance_components_plot_data(fit::AnimalModelFit; level = 0.95,
                                  information = :ai, fd_step = 1e-4)

Plot-ready data for the variance-component + heritability forest figure (plotting
set B): tidy parallel vectors `(term, estimate, lo, hi, panel, level,
interval_method, interval_status, interval_reason, supplied = false)` shaped to
drop directly into the R `hs_gg_forest` contract. The variance-component rows (`sigma_a2`, `sigma_e2`)
carry asymptotic `estimate ± z·SE` — NOT clamped, since an asymptotic CI can cross
zero (surfaced, never hidden); the `h2` row carries the logit-delta
[`heritability_interval`](@ref) (always in `(0,1)`). `lo`/`hi` are `NaN` where the
interval is unavailable (no fabricated whiskers); `interval_reason` records `"ok"`
or the expected numerical/argument failure for each row. Unexpected exceptions,
including interrupts and programming errors, are rethrown. `interval_status` is
`"experimental_asymptotic"` (NOT coverage-calibrated) when any interval is present,
else `"none"`. `interval_method` is a coarse roll-up tag (`"asymptotic_reml"`):
the VC-row whiskers are normal-Wald on the raw variance scale, the `h2`-row whisker
is the logit-delta back-transform — both asymptotic, from the same information
matrix as [`variance_component_covariance`](@ref) (`information = :ai` by default,
or `:observed`; see [`variance_component_standard_errors`](@ref)).
`supplied = false` is the honest-status hinge — these are ESTIMATED, unlike the
descriptive supplied-`K_g`/`G` plot-data sets. Intervals are REML-only; a non-REML
fit degrades gracefully to points-only (`lo`/`hi` all `NaN`, `interval_status =
"none"`).
"""
function variance_components_plot_data(fit::AnimalModelFit; level::Real = 0.95,
                                     information = :ai, fd_step::Real = 1e-4)
    _validate_information(information)
    cov_builder = fit ->
        variance_component_covariance(fit; information = information, fd_step = fd_step)
    return _variance_components_plot_data(fit, level, cov_builder)
end

function _variance_components_plot_data(fit::AnimalModelFit, level, covariance_builder)
    _require_converged_univariate_uncertainty(fit, "variance_components_plot_data")
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    vc = variance_components(fit)
    h2 = heritability(fit)
    z = _standard_normal_quantile((1 + level) / 2)
    vc_lo = [NaN, NaN]
    vc_hi = [NaN, NaN]
    vc_reason = "ok"
    # One information matrix feeds both the variance-component and h2 intervals (#408);
    # a failure is kept and re-thrown at each use so the per-panel reasons are unchanged.
    cov_result = try covariance_builder(fit) catch err; err end
    cov_get() = cov_result isa Exception ? throw(cov_result) : cov_result
    try
        cov = cov_get()
        se = (sigma_a2 = sqrt(cov[1, 1]), sigma_e2 = sqrt(cov[2, 2]))
        vc_lo = [vc.sigma_a2 - z * se.sigma_a2, vc.sigma_e2 - z * se.sigma_e2]
        vc_hi = [vc.sigma_a2 + z * se.sigma_a2, vc.sigma_e2 + z * se.sigma_e2]
    catch err
        vc_reason = _plot_interval_failure_reason(err)
    end
    h2_lo = NaN
    h2_hi = NaN
    h2_reason = "ok"
    try
        ci = _heritability_interval_delta(fit, level, cov_get)
        h2_lo = ci.lower
        h2_hi = ci.upper
    catch err
        h2_reason = _plot_interval_failure_reason(err)
    end
    has_interval = any(isfinite, vc_lo) || isfinite(h2_lo)
    return (term = ["sigma_a2", "sigma_e2", "h2"],
            estimate = [vc.sigma_a2, vc.sigma_e2, h2],
            lo = [vc_lo[1], vc_lo[2], h2_lo],
            hi = [vc_hi[1], vc_hi[2], h2_hi],
            panel = ["variance components", "variance components", "heritability"],
            level = Float64(level),
            interval_method = has_interval ? "asymptotic_reml" : "none",
            interval_status = has_interval ? "experimental_asymptotic" : "none",
            interval_reason = [vc_reason, vc_reason, h2_reason],
            supplied = false)
end

"""
    breeding_values_plot_data(fit::AnimalModelFit; trait = 1)

Plot-ready data for the EBV "caterpillar" figure (plotting set B): tidy parallel
vectors `(id, trait, value, pev, pev_scale)` shaped to drop directly into the R
`autoplot.R` breeding-value plot (per the #93 R-twin alignment — this closes the last
live-parity gap R flagged). `value` is the EBV ([`breeding_values`](@ref)), `pev` the
prediction error variance ([`prediction_error_variance`](@ref), sparse `:selinv`
path since #350 for a sparse `Ainv`; a dense genomic `Ginv` keeps the dense path), and `pev_scale = "validation"`
is the honest-status flag: the PEV is validated against the dense oracle at
validation scale (`V1-SELINV-PEV`), NOT yet a production large-pedigree
reliability claim. The R column convention is followed exactly (EBV as `value`).
Univariate `AnimalModelFit`; `trait` is the (single) trait label. Plot-DATA only —
no drawing backend, no estimation.
"""
function breeding_values_plot_data(fit::AnimalModelFit; trait = 1)
    bv = breeding_values(fit)
    pev = prediction_error_variance(fit)
    n = length(bv.values)
    return (id = collect(bv.ids),
            trait = fill(trait, n),
            value = collect(bv.values),
            pev = collect(pev.values),
            pev_scale = "validation")
end

"""
    result_payload(fit; skip_pev_reliability = false)

Return a bridge-facing result payload with field names aligned to the R
`hsquared_fit` contract.

This is an experimental low-level payload. It is intended to make the R-Julia
result shape explicit before live bridge execution is widened beyond tiny
validation paths.

The payload includes `prediction_error_variance` and `reliability` as standard
fields (each a `(ids, values)` named tuple). The PEV is computed through the
sparse Takahashi selected inverse (`method = :selinv`, cost `Θ(Σⱼ|L[:,j]|²)`,
tracking fill-in; no dense matrix is formed),
which matches the dense MME inverse diagonal to machine precision for
well-conditioned validation-scale fits (`V1-SELINV-PEV`). The R twin unpacks
these top-level fields directly via `hs_julia_id_values()` (`hsquared#21`), so
the opportunistic per-extractor enrichment is no longer required. The Henderson
MME is solved once here and shared by `breeding_values` and `fitted_values`
(no second factorization). The PEV is computed once here and reused by
`reliability` (no second factorization). Since
#350 the `reliability` denominator also reads the animal self-relationships
`diag(inv(Ainv))` through the sparse selected inverse of `Ainv`, so for a sparse
(pedigree) `Ainv` no dense matrix is formed anywhere in this payload; a dense
genomic `Ginv` keeps its dense path (`:auto`). This remains a validation-scale
claim, not a production large-pedigree reliability claim.

`skip_pev_reliability = true` is an opt-in switch (hsquared#266) that skips the
PEV and reliability computation, which dominates the post-fit cost on large
pedigrees. The `prediction_error_variance` and `reliability` fields are then
absent from the payload; every other field is unchanged. The default (`false`)
returns the full payload above. Call [`prediction_error_variance`](@ref) or
[`reliability`](@ref) on the fit to compute them later.
"""
function result_payload(fit::AnimalModelFit; skip_pev_reliability::Bool = false)
    vc = variance_components(fit)
    beta = fixed_effects(fit)
    mme = henderson_mme(fit.spec, vc.sigma_a2, vc.sigma_e2)
    bv = breeding_values(mme)
    predictions = fitted_values(mme)
    pev_rel = if skip_pev_reliability
        NamedTuple()
    else
        pev = prediction_error_variance(fit; method = :auto)
        rel = reliability(fit; method = :auto, pev = pev)
        (prediction_error_variance = (ids = pev.ids, values = pev.values),
         reliability = (ids = rel.ids, values = rel.values))
    end

    return (
        variance_components = vc,
        heritability = heritability(fit),
        breeding_values = (ids = bv.ids, values = bv.values),
        fixed_effects = beta,
        random_effects = (animal = (ids = bv.ids, values = bv.values),),
        loglik = fit.likelihood.loglik,
        df = fit.likelihood.nfixed + length(vc),
        nobs = fit.likelihood.nobs,
        predictions = predictions,
        pev_rel...,
        diagnostics = (
            converged = fit.converged,
            optimizer_status = fit.optimizer_status,
            iterations = fit.iterations,
            method = fit.likelihood.method,
            dense_validation_path = fit.dense_validation_path,
        ),
        converged = fit.converged,
    )
end

function _coerce_initial_variances(initial::NamedTuple)
    haskey(initial, :sigma_a2) ||
        throw(ArgumentError("initial must include sigma_a2"))
    haskey(initial, :sigma_e2) ||
        throw(ArgumentError("initial must include sigma_e2"))
    return _likelihood_positive("initial variance", initial.sigma_a2), _likelihood_positive("initial variance", initial.sigma_e2)
end

function _coerce_initial_variances(initial::Tuple)
    length(initial) == 2 ||
        throw(ArgumentError("initial must contain two variance components"))
    return _likelihood_positive("initial variance", initial[1]), _likelihood_positive("initial variance", initial[2])
end

function _coerce_initial_variances(initial::AbstractVector)
    length(initial) == 2 ||
        throw(ArgumentError("initial must contain two variance components"))
    return _likelihood_positive("initial variance", initial[1]), _likelihood_positive("initial variance", initial[2])
end

function _coerce_initial_variances(initial)
    throw(ArgumentError("initial must be a NamedTuple, tuple, or vector"))
end

function _coerce_fit_target(target::Symbol)
    target in (:variance_components, :dense_validation) && return :variance_components
    target in (:sparse_reml, :sparse_reml_validation) && return :sparse_reml
    target in (:ai_reml, :ai_reml_validation) && return :ai_reml
    target == :henderson_mme && return :henderson_mme
    throw(ArgumentError("target must be :variance_components, :sparse_reml, :ai_reml, or :henderson_mme"))
end

function _coerce_fit_target(target::AbstractString)
    return _coerce_fit_target(Symbol(target))
end

function _coerce_fit_target(target)
    throw(ArgumentError("target must be a Symbol or string"))
end

function _coerce_supplied_variance_components(::Nothing)
    throw(ArgumentError("variance_components must be supplied when target = :henderson_mme"))
end

function _coerce_supplied_variance_components(variance_components::NamedTuple)
    haskey(variance_components, :sigma_a2) ||
        throw(ArgumentError("variance_components must include sigma_a2"))
    haskey(variance_components, :sigma_e2) ||
        throw(ArgumentError("variance_components must include sigma_e2"))
    return _likelihood_positive("supplied variance", variance_components.sigma_a2; precision = true), _likelihood_positive("supplied variance", variance_components.sigma_e2; precision = true)
end

function _coerce_supplied_variance_components(variance_components::Tuple)
    length(variance_components) == 2 ||
        throw(ArgumentError("variance_components must contain two values"))
    return _likelihood_positive("supplied variance", variance_components[1]; precision = true), _likelihood_positive("supplied variance", variance_components[2]; precision = true)
end

function _coerce_supplied_variance_components(variance_components::AbstractVector)
    length(variance_components) == 2 ||
        throw(ArgumentError("variance_components must contain two values"))
    return _likelihood_positive("supplied variance", variance_components[1]; precision = true), _likelihood_positive("supplied variance", variance_components[2]; precision = true)
end

function _coerce_supplied_variance_components(variance_components)
    throw(ArgumentError("variance_components must be a NamedTuple, tuple, or vector"))
end

function _dense_marginal_covariance(Z::AbstractMatrix, A::AbstractMatrix, sigma_a2, sigma_e2)
    n = size(Z, 1)
    return Symmetric(sigma_a2 * Z * A * transpose(Z) + sigma_e2 * I(n))
end

function _sparse_mme_system(spec::AnimalModelSpec, sigma_a2::Real, sigma_e2::Real)
    _SPARSE_MME_ASSEMBLIES[] += 1
    y = Float64.(spec.y)
    X = sparse(Float64.(spec.X))
    Z = sparse(Float64.(spec.Z))
    Ainv = sparse(Float64.(spec.Ainv))

    residual_precision = inv(Float64(sigma_e2))
    relationship_precision = inv(Float64(sigma_a2))

    Xt = transpose(X)
    Zt = transpose(Z)
    lhs = [
        residual_precision * (Xt * X) residual_precision * (Xt * Z)
        residual_precision * (Zt * X) residual_precision * (Zt * Z) + relationship_precision * Ainv
    ]
    rhs = [
        residual_precision * (Xt * y);
        residual_precision * (Zt * y)
    ]

    _likelihood_check_finite("MME coefficient matrix", lhs)
    _likelihood_check_finite("MME right-hand side", rhs)
    return lhs, rhs, residual_precision * dot(y, y)
end

# REML-iteration-invariant sparse cross products for the Henderson MME
# coefficient matrix. `XtX`/`XtZ`/`ZtZ`/`Xty`/`Zty`/`yty` do not depend on the
# variance components, only on `spec`, so an iterative fitter that revisits the
# same `spec` many times (`fit_ai_reml`'s EM-warmup + AI-Newton loops) should
# compute them ONCE rather than re-deriving them (and re-sparsifying X/Z/Ainv)
# from `_sparse_mme_system` on every iteration. `_sparse_mme_from_cross_products`
# then only rescales and re-sums already-built sparse matrices, which is far
# cheaper than the sparse matrix-matrix products this replaces. Algebraically
# identical to calling `_sparse_mme_system(spec, sigma_a2, sigma_e2)` fresh each
# time; NOT asserted bit-identical, since `ZtX` here is derived as
# `transpose(XtZ)` (a relabelling of `XtZ`'s existing values, no new arithmetic)
# rather than an independent `Zt * X` sparse matrix product, and sparse
# matrix-matrix multiplication's internal accumulation order is not guaranteed
# to reproduce the same floating-point rounding as its transpose's own
# multiplication (hsquared perf follow-up; no behavior change intended, and the
# full test suite's existing `fit_ai_reml` optimum/self-consistency assertions
# are unaffected by this order-of-operations distinction).
struct _SparseMMECrossProducts
    XtX::SparseMatrixCSC{Float64,Int}
    XtZ::SparseMatrixCSC{Float64,Int}
    ZtX::SparseMatrixCSC{Float64,Int}
    ZtZ::SparseMatrixCSC{Float64,Int}
    Xty::Vector{Float64}
    Zty::Vector{Float64}
    yty::Float64
    Ainv::SparseMatrixCSC{Float64,Int}
end

function _sparse_mme_cross_products(X::SparseMatrixCSC, Z::SparseMatrixCSC,
                                     Ainv::SparseMatrixCSC, y::AbstractVector)
    yv = Float64.(y)
    Xt = transpose(X)
    Zt = transpose(Z)
    XtZ = sparse(Xt * Z)
    return _SparseMMECrossProducts(
        sparse(Xt * X),
        XtZ,
        sparse(transpose(XtZ)),
        sparse(Zt * Z),
        Vector{Float64}(Xt * yv),
        Vector{Float64}(Zt * yv),
        dot(yv, yv),
        Ainv,
    )
end

function _sparse_mme_from_cross_products(cp::_SparseMMECrossProducts, sigma_a2::Real, sigma_e2::Real)
    residual_precision = inv(Float64(sigma_e2))
    relationship_precision = inv(Float64(sigma_a2))

    lhs = [
        residual_precision * cp.XtX residual_precision * cp.XtZ
        residual_precision * cp.ZtX residual_precision * cp.ZtZ + relationship_precision * cp.Ainv
    ]
    rhs = [
        residual_precision * cp.Xty;
        residual_precision * cp.Zty
    ]

    _likelihood_check_finite("MME coefficient matrix", lhs)
    _likelihood_check_finite("MME right-hand side", rhs)
    return lhs, rhs, residual_precision * cp.yty
end

# Shared dense-validation-size guard (hsquared#214, #217). Takes the raw
# `nobs`/`nanimals` counts so every dense-Gaussian fitter -- whether it
# already holds an `AnimalModelSpec` or, like `fit_repeatability_reml`, only
# raw `y`/`X`/`Z`/`Ainv` -- can call it before paying the O(n^3) dense
# inverse. The error text names the effective cap so a raw Julia trace that
# reaches an R user (hsquared#214) or an unguarded caller (hsquared#217)
# always states the exact `engine_control` value to raise.
function _check_dense_validation_size(nobs::Integer, nanimals::Integer, max_dense_cells::Integer)
    max_dense_cells > 0 ||
        throw(ArgumentError("max_dense_cells must be a positive integer"))

    dense_cells = nobs * nobs + nanimals * nanimals
    dense_cells <= max_dense_cells ||
        throw(
            ArgumentError(
                "dense validation size nobs^2+nanimals^2 = $(dense_cells) exceeds max_dense_cells = $(max_dense_cells); raise max_dense_cells (engine_control on the R side) or use a sparse route",
            ),
        )

    return dense_cells
end

function _check_dense_validation_size(spec::AnimalModelSpec, max_dense_cells::Integer)
    nobs = length(spec.y)
    nanimals = size(spec.Ainv, 1)
    return _check_dense_validation_size(nobs, nanimals, max_dense_cells)
end

function _dense_mme_random_inverse_block(
    spec::AnimalModelSpec,
    sigma_a2::Real,
    sigma_e2::Real,
)
    X = Matrix{Float64}(spec.X)
    Z = Matrix{Float64}(spec.Z)
    Ainv = Matrix{Float64}(spec.Ainv)

    residual_precision = inv(sigma_e2)
    relationship_precision = Ainv / sigma_a2

    lhs = [
        residual_precision * transpose(X) * X residual_precision * transpose(X) * Z
        residual_precision * transpose(Z) * X residual_precision * transpose(Z) * Z + relationship_precision
    ]
    inverse_lhs = inv(Symmetric(lhs))
    nfixed = size(X, 2)
    return inverse_lhs[(nfixed + 1):end, (nfixed + 1):end]
end

# Prediction error variances = diagonal of the random-effect block of the MME
# coefficient-matrix inverse. `:dense` forms and inverts the dense MME (the tiny
# validation reference); `:selinv` uses the Takahashi selected inverse of the
# sparse MME coefficient matrix (cost Θ(Σⱼ|L[:,j]|²), tracking fill-in, not
# O(nnz(L)); see src/takahashi_selinv.jl). Both paths use the identical
# coefficient matrix, so the diagonal agrees to machine precision.
# `:auto` resolves by the storage of `Ainv` (#350): the Takahashi recursion over a
# fully dense factor (a genomic `Ginv`) runs in scalar Julia and is far slower
# than a dense inverse, so sparse -> `:selinv`, dense -> `:dense`.
function _resolve_pev_method(Ainv::AbstractMatrix, method::Symbol)
    method === :auto || return method
    return issparse(Ainv) ? :selinv : :dense
end

function _pev_values(spec::AnimalModelSpec, sigma_a2::Real, sigma_e2::Real, method::Symbol)
    method = _resolve_pev_method(spec.Ainv, method)
    if method === :selinv
        return _selinv_mme_random_pev(spec, sigma_a2, sigma_e2)
    elseif method === :dense
        block = _dense_mme_random_inverse_block(spec, sigma_a2, sigma_e2)
        return Vector{Float64}(diag(block))
    else
        throw(ArgumentError("prediction-error-variance method must be :auto, :dense or :selinv"))
    end
end

# Sparse selected-inversion PEV: the diagonal of C^-1 at the random-effect rows,
# where C is the sparse Henderson MME coefficient matrix from
# `_sparse_mme_system`. The diagonal is always in the L+Lᵀ pattern, so
# `takahashi_diag` returns it exactly.
function _selinv_mme_random_pev(spec::AnimalModelSpec, sigma_a2::Real, sigma_e2::Real)
    lhs, _, _ = _sparse_mme_system(spec, sigma_a2, sigma_e2)
    factor = _selinv_cholesky(Symmetric(lhs), "mixed-model-equation coefficient matrix (rank-deficient X?)")
    diag_inv = takahashi_diag(factor)
    nfixed = size(spec.X, 2)
    return Vector{Float64}(diag_inv[(nfixed + 1):end])
end

# A sparse Cholesky with `check = true` accepts any positive pivot, so a numerically
# singular matrix (a rank-deficient X duplicates a column of the MME: measured
# min pivot 4e-8, cond 1e16) factors "successfully" and the Takahashi recursion
# then returns quietly wrong PEV/reliability. Refuse those cases loudly with a
# RELATIVE pivot test: `L_ii^2 / C_ii` (in the factor's permuted order) is `1 - R^2`
# of equation `i` on the equations eliminated before it, so it collapses to
# rounding level for a duplicated column and is invariant to rescaling any row and
# column of `C`. A min/max pivot ratio is not: a well-posed fit with one covariate
# stored at magnitude >= 1e6 (a date coded as YYYYMMDD) drove it below 1e-12 and
# refused a payload whose dense PEV was identical to 10 significant figures.
#
# The floor is `eps`-level, not a conditioning preference: below it the pivot has no
# significant digits left (`eps(Float64) ~ 2.2e-16`). Measured minimum relative pivots:
#   full-rank design, one covariate                      4.5e-2
#   near-collinear but legitimate (1e-6 relative noise)   5.7e-13
#   the 3-animal quickstart toy at its REML boundary      1.5e-13  (docs example)
#   duplicated column of X (the case this guard exists for) 7.4e-18
# A floor of 1e-12 refused the middle two: the quickstart `@example` block, whose fit
# collapses to sigma_a2 ~ 4e-31 on some platforms, stopped the docs build.
const _SELINV_REL_PIVOT_FLOOR = 1e-15

# One contract on every platform: CHOLMOD builds differ in whether a numerically
# singular matrix factors with a tiny pivot (Mac: accepted, 4e-8) or fails outright
# (`PosDefException` on the Linux and Windows CI runners). Both become the same
# named `ArgumentError`, so callers and tests see one failure mode.
function _selinv_cholesky(A::Symmetric, what::AbstractString)
    factor = try
        cholesky(A; check = true)
    catch err
        err isa LinearAlgebra.PosDefException || rethrow()
        throw(ArgumentError("selected inverse refused: the " * what *
                            " is not positive definite (Cholesky failed)"))
    end
    _check_selinv_factor(factor, A, what)
    return factor
end

function _check_selinv_factor(factor::SparseArrays.CHOLMOD.Factor{Float64}, A::Symmetric,
                              what::AbstractString)
    Ldiag = diag(factor)                 # L_ii, permuted order; no CSC copy of L
    Cdiag = diag(parent(A))
    perm = factor.p
    worst = Inf
    @inbounds for i in eachindex(Ldiag)
        r = Ldiag[i]^2 / Cdiag[perm[i]]
        r < worst && (worst = r)
    end
    (isfinite(worst) && worst >= _SELINV_REL_PIVOT_FLOOR) || throw(ArgumentError(
        "selected inverse refused: the " * what * " is numerically singular " *
        "(smallest relative pivot L_ii^2/C_ii = " * string(worst) * " < " *
        string(_SELINV_REL_PIVOT_FLOOR) * "); check for duplicated or collinear columns"))
    return nothing
end

# Animal self-relationships `diag(A) = diag(inv(Ainv))` for the reliability
# denominator (#350). `:selinv` reads the diagonal through the Takahashi selected
# inverse of the sparse `Ainv` (cost Θ(Σⱼ|L[:,j]|²) over the factor of `Ainv`,
# tracking pedigree fill-in) -- for a pedigree `Ainv` this equals
# `1 + F_i`, for a genomic `Ginv` it is `diag(G) + ridge`, exactly as the dense
# path; `:dense` forms `inv(Ainv)` (the tiny validation oracle).
function _relationship_diag(Ainv::AbstractMatrix, method::Symbol = :auto)
    method = _resolve_pev_method(Ainv, method)
    if method === :selinv
        # Int-indexed CSC: the Takahashi kernel is written for `Vector{Int}` index
        # arrays, and a caller may hand in an `Int32`-indexed `Ainv`.
        A = issparse(Ainv) ? SparseMatrixCSC{Float64, Int}(sparse(Ainv)) :
                             sparse(Matrix{Float64}(Ainv))
        factor = _selinv_cholesky(Symmetric(A), "relationship precision Ainv")
        return takahashi_diag(factor)
    elseif method === :dense
        return diag(inv(Symmetric(Matrix{Float64}(Ainv))))
    else
        throw(ArgumentError("prediction-error-variance method must be :auto, :dense or :selinv"))
    end
end

# Spec-level entry: under `:auto`, a precomputed `diag(inv(Ainv))` carried by the spec
# (`1 .+ F` of the pedigree that built `Ainv`, attached by the bridge) replaces the
# selected inverse of `Ainv` -- Meuwissen & Luo already paid for `F` inside
# `pedigree_inverse`, whereas the selected inverse costs Θ(Σⱼ|L[:,j]|²) over the factor
# of `Ainv`. Explicit `:selinv` / `:dense` keep their literal paths (the parity oracles).
function _relationship_diag(spec::AnimalModelSpec, method::Symbol = :auto)
    d = spec.relationship_diag
    (d !== nothing && method === :auto) && return d
    return _relationship_diag(spec.Ainv, method)
end

function _bootstrap_refit_status(fit)
    fit.converged || return :nonconverged
    sa = Float64(fit.variance_components.sigma_a2)
    se = Float64(fit.variance_components.sigma_e2)
    (isfinite(sa) && isfinite(se)) || return :invalid
    (sa > 0 && se > 0) || return :boundary
    return :usable
end

_bootstrap_usable_refit(fit) = _bootstrap_refit_status(fit) === :usable

# Only expected numerical failures are dropped. Anything else, including
# InterruptException, MethodError, and BoundsError, is rethrown.
function _bootstrap_handle_refit_error(err)
    _likelihood_proposal_failure(err) || rethrow(err)
    return nothing
end

function _bootstrap_require_enough_replicates(
    n_converged::Integer,
    n_boot::Integer;
    min_converged::Integer,
    min_converged_rate::Real,
)
    n_converged >= min_converged || throw(ArgumentError(
        "bootstrap interval requires at least min_converged = $min_converged " *
        "interior replicates; n_converged = $n_converged of n_boot = $n_boot",
    ))
    rate = n_boot == 0 ? 0.0 : n_converged / n_boot
    rate >= min_converged_rate || throw(ArgumentError(
        "bootstrap interval requires n_converged / n_boot >= min_converged_rate = " *
        "$min_converged_rate; n_converged = $n_converged of n_boot = $n_boot",
    ))
    return nothing
end

"""
    bootstrap_variance_component_interval(fit::AnimalModelFit; level = 0.95,
        n_boot = 1000, estimator = :sparse_reml,
        rng = Random.MersenneTwister(0x48324352), max_dense_cells = $(DEFAULT_MAX_DENSE_CELLS),
        min_converged = 2, min_converged_rate = 0.0)

Parametric (Gaussian) bootstrap percentile confidence intervals for `sigma_a2`,
`sigma_e2`, and `h² = σ²a/(σ²a+σ²e)` of a fitted univariate Gaussian REML animal
model — a cross-check on the asymptotic delta / profile-LRT intervals
([`heritability_interval`](@ref), [`variance_component_interval`](@ref)).

Mechanism: at the fitted `(β, σ²a, σ²e)`, simulate Gaussian responses over the
SUPPLIED relationship — `a* = chol(inv(Ainv)).L · randn · √σ²a`,
`e* = randn · √σ²e`, `y* = Xβ + Za* + e*` — refit each replicate with the SAME REML
estimator (`:sparse_reml` → [`fit_sparse_reml`](@ref); `:ai_reml` →
[`fit_ai_reml`](@ref)), and take percentile endpoints from the interior replicate
vectors via the in-package type-7 `_empirical_upper_quantile` (no `Statistics`
dependency). A replicate is dropped only for an expected numerical failure
(the same predicate as `_likelihood_proposal_failure`), a non-converged refit, or
a non-finite/boundary variance. Any other exception is rethrown. The returned
tuple reports `n_converged` plus `n_dropped_error`, `n_dropped_boundary`, and
`n_dropped_nonconverged`. The percentile interval is therefore conditional on
interior refits; the call throws when `n_converged < min_converged` (default 2)
or when `n_converged / n_boot < min_converged_rate` (default 0).

Returns a `NamedTuple`: `sigma_a2`, `sigma_e2`, `heritability` (the point estimates
from `fit`); `sigma_a2_ci`, `sigma_e2_ci`, `heritability_ci` (each `(lower, upper)`);
`level`, `n_boot`, `n_converged`, the three drop counts,
`method = :parametric_bootstrap_percentile`; and `replicates` (the per-component
interior-replicate vectors).

The interval FUNCTION is deterministic: `rng` defaults to a fixed-seed
`MersenneTwister`, so the result is reproducible at the call site (only opt-in sim
harnesses vary the seed).

EXPERIMENTAL, REML-only, univariate-Gaussian, dense/validation-scale (it forms
`inv(Ainv)` + `chol(A)`, guarded by `max_dense_cells`: if `nobs^2 + nanimals^2`
exceeds it, this throws an `ArgumentError` naming the observed cell count and
the effective cap, hsquared#214, before the dense inverse is formed). It is a
PERCENTILE bootstrap (BCa is out of scope); its OWN coverage is NOT calibrated
in CI (an opt-in coverage sim is deferred follow-up) — it is the cross-check
the delta/profile interval debt names, not evidence that those intervals are
correct. Rejects non-REML fits; multivariate / non-Gaussian bootstrap CIs are
separate slices.
"""
function bootstrap_variance_component_interval(fit::AnimalModelFit; level::Real = 0.95,
                                               n_boot::Integer = 1000,
                                               estimator::Symbol = :sparse_reml,
                                               rng::AbstractRNG = Random.MersenneTwister(0x48324352),
                                               max_dense_cells::Integer = DEFAULT_MAX_DENSE_CELLS,
                                               min_converged::Integer = 2,
                                               min_converged_rate::Real = 0.0)
    _require_converged_univariate_uncertainty(fit, "bootstrap_variance_component_interval")
    0 < level < 1 || throw(ArgumentError("level must be in (0, 1)"))
    n_boot > 0 || throw(ArgumentError("n_boot must be a positive integer"))
    min_converged > 0 || throw(ArgumentError("min_converged must be a positive integer"))
    0 <= min_converged_rate <= 1 ||
        throw(ArgumentError("min_converged_rate must be in [0, 1]"))
    min_converged <= n_boot || throw(ArgumentError(
        "min_converged = $min_converged cannot exceed n_boot = $n_boot",
    ))
    estimator in (:sparse_reml, :ai_reml) ||
        throw(ArgumentError("estimator must be :sparse_reml or :ai_reml"))
    spec = fit.spec
    spec.method == :REML ||
        throw(ArgumentError("bootstrap_variance_component_interval requires a REML fit (spec.method == :REML)"))
    _check_dense_validation_size(spec, max_dense_cells)

    X = Matrix{Float64}(spec.X)
    Z = Matrix{Float64}(spec.Z)
    A = inv(Symmetric(Matrix{Float64}(Matrix(spec.Ainv))))
    LA = cholesky(Symmetric(A)).L
    beta = Float64.(fit.likelihood.beta)
    s2a = fit.variance_components.sigma_a2
    s2e = fit.variance_components.sigma_e2
    h2 = _gaussian_variance_fraction(s2a, s2e)
    n = length(spec.y); q = size(Z, 2)
    mu = X * beta
    refit = estimator === :sparse_reml ? fit_sparse_reml : fit_ai_reml

    sa = Float64[]; se = Float64[]; hh = Float64[]
    n_dropped_error = 0
    n_dropped_boundary = 0
    n_dropped_nonconverged = 0
    for _ in 1:n_boot
        ystar = mu .+ Z * (LA * randn(rng, q) .* sqrt(s2a)) .+ randn(rng, n) .* sqrt(s2e)
        try
            spec_b = animal_model_spec(ystar, X, Z, spec.Ainv; ids = spec.ids, method = :REML,
                                       relationship_diag = spec.relationship_diag)
            fb = refit(spec_b)
            status = _bootstrap_refit_status(fb)
            if status === :usable
                sab = fb.variance_components.sigma_a2; seb = fb.variance_components.sigma_e2
                hhb = _gaussian_variance_fraction(sab, seb)
                push!(sa, sab); push!(se, seb); push!(hh, hhb)
            elseif status === :nonconverged
                n_dropped_nonconverged += 1
            elseif status === :boundary
                n_dropped_boundary += 1
            else
                n_dropped_error += 1
            end
        catch err
            _bootstrap_handle_refit_error(err)
            n_dropped_error += 1
        end
    end
    n_conv = length(sa)
    _bootstrap_require_enough_replicates(
        n_conv,
        Int(n_boot);
        min_converged = Int(min_converged),
        min_converged_rate = Float64(min_converged_rate),
    )
    plo = (1 - level) / 2; phi = (1 + level) / 2
    _ci(v) = (lower = _empirical_upper_quantile(v, plo), upper = _empirical_upper_quantile(v, phi))
    return (sigma_a2 = s2a, sigma_e2 = s2e, heritability = h2,
            sigma_a2_ci = _ci(sa), sigma_e2_ci = _ci(se), heritability_ci = _ci(hh),
            level = Float64(level), n_boot = Int(n_boot), n_converged = n_conv,
            n_dropped_error = n_dropped_error,
            n_dropped_boundary = n_dropped_boundary,
            n_dropped_nonconverged = n_dropped_nonconverged,
            method = :parametric_bootstrap_percentile,
            replicates = (sigma_a2 = sa, sigma_e2 = se, heritability = hh))
end

# --- #416 fit-free identifiability pre-check (warning only; no result fields) ---
#
# Stack vec(Z_i K_i Z_i') for each random effect plus the identity over the observed
# records. Normalize nonzero columns before SVD to make the numerical check
# invariant to nonzero rescaling of finite, nonzero computed columns. Overflow
# or underflow while forming a covariance can still lose information. Exact
# dependence can create a flat ridge; tolerance-based rank is not proof.
const _WEAK_IDENTIFIABILITY_RELTOL = 1e-8
const _WEAK_IDENTIFIABILITY_MAX_CELLS = 4e7

function _weak_identifiability_rank(Zs, Ks, n::Integer)
    K = length(Zs)
    n^2 * (K + 1) > _WEAK_IDENTIFIABILITY_MAX_CELLS && return nothing
    covs = Function[]
    for i in 1:K
        push!(covs, () -> begin
            Zi = Matrix{Float64}(Zs[i])
            Zi * Matrix{Float64}(Ks[i]) * transpose(Zi)
        end)
    end
    return _weak_identifiability_stacked_rank(covs, n)
end

# Rank of [vec(V_1) … vec(V_m) vec(I)], where each `covs[j]()` returns the n×n
# record covariance that multiplies the j-th variance parameter. Returns `nothing`
# when the stack would exceed the cell cap.
function _weak_identifiability_stacked_rank(covs, n::Integer)
    m = length(covs)
    n^2 * (m + 1) > _WEAK_IDENTIFIABILITY_MAX_CELLS && return nothing
    M = zeros(Float64, n^2, m + 1)
    for j in 1:m
        M[:, j] = vec(Matrix{Float64}(covs[j]()))
    end
    M[:, m + 1] = vec(Matrix{Float64}(I, n, n))
    # Scale by max(abs) before the Euclidean norm. This avoids overflow for
    # large finite columns and preserves nonzero subnormal columns. A zero
    # component remains zero, while nonfinite input skips the check.
    for col in eachcol(M)
        scale = maximum(abs, col; init = 0.0)
        isfinite(scale) || return nothing
        iszero(scale) && continue
        col ./= scale
        col ./= norm(col)
    end
    s = svdvals(M)
    isempty(s) && return nothing
    smax = first(s)
    (isfinite(smax) && smax > 0) || return nothing
    return count(>(_WEAK_IDENTIFIABILITY_RELTOL * smax), s)
end

# Sparse-precision variant for the sparse / matrix-free fitters: Z K Z' is formed
# as Z (Ainv \ Z') from a sparse Cholesky of Ainv, never a dense q×q inverse.
# These fitters never form an n×n matrix, so the cap is tighter: measured at the
# dense cap (n = 3600, K = 2) the check took ~1 s against a ~0.7 s sparse fit; at
# 1e7 cells (n ≈ 1800, K = 2) it is ~0.3 s. Skipped (no rank, no warning) past the
# cap or if Ainv will not factorize.
const _WEAK_IDENTIFIABILITY_SPARSE_MAX_CELLS = 1e7

function _weak_identifiability_rank_sparse(Zs, Ainvs, n::Integer)
    K = length(Zs)
    n^2 * (K + 1) > _WEAK_IDENTIFIABILITY_SPARSE_MAX_CELLS && return nothing
    all(i -> size(Ainvs[i], 1) * n <= _WEAK_IDENTIFIABILITY_SPARSE_MAX_CELLS, 1:K) || return nothing
    covs = Function[]
    for i in 1:K
        F = try
            cholesky(Symmetric(SparseMatrixCSC{Float64,Int}(Ainvs[i])))
        catch err
            err isa Union{PosDefException,LinearAlgebra.SingularException,ArgumentError} || rethrow()
            return nothing
        end
        Zi = SparseMatrixCSC{Float64,Int}(Zs[i])
        push!(covs, () -> Matrix(Zi * (F \ Matrix{Float64}(transpose(Zi)))))
    end
    return _weak_identifiability_stacked_rank(covs, n)
end

const _WEAK_IDENTIFIABILITY_DEFAULT_HINT =
    "the check does not identify which combinations are affected"
const _WEAK_IDENTIFIABILITY_DEFAULT_REMEDY =
    "Review the design and covariance scaling"

function _warn_weak_identifiability_repeatability(Z, A, n::Integer)
    r = _weak_identifiability_stacked_rank(
        [() -> Z * A * transpose(Z), () -> Z * transpose(Z)], n)
    return _warn_weak_identifiability_rank(r, 3, ("sigma_a2", "sigma_pe2"))
end

function _warn_weak_identifiability(Zs, Ks, n::Integer, names)
    r = _weak_identifiability_rank(Zs, Ks, n)
    return _warn_weak_identifiability_rank(r, length(Zs) + 1, names)
end

function _warn_weak_identifiability_sparse(Zs, Ainvs, n::Integer, names)
    r = _weak_identifiability_rank_sparse(Zs, Ainvs, n)
    return _warn_weak_identifiability_rank(r, length(Zs) + 1, names)
end

function _warn_weak_identifiability_rank(r, npar::Integer, names;
        hint = _WEAK_IDENTIFIABILITY_DEFAULT_HINT,
        remedy = _WEAK_IDENTIFIABILITY_DEFAULT_REMEDY)
    (r === nothing || r >= npar) && return nothing
    comps = join(names, ", ")
    @warn "variance components ($(comps), residual) may be weakly identifiable " *
          "(not all identifiable at this numerical tolerance): " *
          "the stacked vec(Z K Z') matrices have numerical rank " *
          "$(r) < $(npar). Rank is numerical and tolerance-dependent; this warning " *
          "does not prove structural non-identifiability. $(hint). A converged fit does not establish " *
          "a unique optimum. $(remedy) (HSquared.jl #416)."
    return nothing
end

# --- #416 flat-ridge identifiability: pre-fit exact Gram check and status ---
#
# V0 = I (residual), Vi = Zi Ki Zi'. Gram matrix M_ij = tr(Vi Vj) = <Vi, Vj>_F over
# the m = K + 1 covariance components. M is singular exactly when the vec(Vi) are
# linearly dependent, i.e. when the REML surface has a flat direction in the
# variance components. Flag :non_identifiable when
# lambda_min(M) / lambda_max(M) < _FLAT_RIDGE_RELATIVE_TOL (1e-10). Skipped
# (returns `nothing`) above the same cell cap as the #416 rank warning.
const _FLAT_RIDGE_RELATIVE_TOL = 1e-10
const _FLAT_RIDGE_LOADING_TOL = 1e-6
const _WEAKLY_IDENTIFIED_COND = 1e8

function _flat_ridge_gram_check(Vs; max_cells::Real = _WEAK_IDENTIFIABILITY_MAX_CELLS)
    K = length(Vs)
    n = size(Vs[1], 1)
    n^2 * (K + 1) > max_cells && return nothing
    m = K + 1
    cols = Matrix{Float64}(undef, n * n, m)
    for i in 1:K
        Vi = Matrix{Float64}(Vs[i])
        all(isfinite, Vi) || return nothing
        cols[:, i] = vec(Vi)
    end
    cols[:, m] = vec(Matrix{Float64}(I, n, n))
    # column-normalise so the eigenvalue ratio is scale-free
    colnorm = zeros(m)
    for j in 1:m
        nj = norm(view(cols, :, j))
        (isfinite(nj) && nj > 0) || return nothing
        colnorm[j] = nj
        cols[:, j] ./= nj
    end
    M = Symmetric(transpose(cols) * cols)
    F = eigen(M)
    ev = F.values
    (all(isfinite, ev) && last(ev) > 0) || return nothing
    ratio = max(first(ev), 0.0) / last(ev)
    v = F.vectors[:, 1]
    # undo the column normalisation: null direction in variance-component units
    d = [v[j] / colnorm[j] for j in 1:m]
    nrm = maximum(abs, d)
    d ./= nrm
    return (ratio = ratio, non_identifiable = ratio < _FLAT_RIDGE_RELATIVE_TOL,
            null_vector = d, gram = Matrix(M))
end

# Record-level covariances Vi = Zi Ki Zi' from dense relationship covariances.
function _flat_ridge_check_dense(Zs, Ks, n::Integer)
    Vs = [Matrix{Float64}(Zs[i]) * Matrix{Float64}(Ks[i]) * transpose(Matrix{Float64}(Zs[i]))
          for i in eachindex(Zs)]
    return _flat_ridge_gram_check(Vs)
end

function _flat_ridge_check_sparse(Zs, Ainvs, n::Integer)
    K = length(Zs)
    n^2 * (K + 1) > _WEAK_IDENTIFIABILITY_SPARSE_MAX_CELLS && return nothing
    Vs = Matrix{Float64}[]
    for i in 1:K
        F = try
            cholesky(Symmetric(SparseMatrixCSC{Float64,Int}(Ainvs[i])))
        catch err
            err isa Union{PosDefException,LinearAlgebra.SingularException,ArgumentError} || rethrow()
            return nothing
        end
        Zi = SparseMatrixCSC{Float64,Int}(Zs[i])
        push!(Vs, Matrix(Zi * (F \ Matrix{Float64}(transpose(Zi)))))
    end
    return _flat_ridge_gram_check(Vs; max_cells = _WEAK_IDENTIFIABILITY_SPARSE_MAX_CELLS)
end

# Endpoints of the feasible segment {s : theta + s d >= 0} along the null
# direction, and the range of the first-component share (h² for animal models)
# over them.
function _flat_ridge_h2_range(theta::AbstractVector, d::AbstractVector)
    smin, smax = -Inf, Inf
    for i in eachindex(theta)
        if d[i] > 0
            smin = max(smin, -theta[i] / d[i])
        elseif d[i] < 0
            smax = min(smax, -theta[i] / d[i])
        end
    end
    (isfinite(smin) && isfinite(smax) && smin <= smax) || return nothing
    hs = Float64[]
    for s in (smin, smax)
        t = max.(theta .+ s .* d, 0.0)
        tot = sum(t)
        push!(hs, tot > 0 ? t[1] / tot : NaN)
    end
    return (min(hs...), max(hs...))
end

# Post-fit scaled information I~ = D_theta I D_theta; weakly identified when
# cond(I~) > 1e8.
function _scaled_information_condition(info, theta::AbstractVector)
    info === nothing && return NaN
    A = Matrix{Float64}(info)
    all(isfinite, A) || return Inf
    Dt = Diagonal(Float64.(theta))
    ev = eigvals(Symmetric(Dt * ((A .+ A') ./ 2) * Dt))
    lo, hi = first(ev), last(ev)
    hi > 0 || return Inf
    lo <= 0 && return Inf
    return hi / lo
end

function _flat_ridge_annotate(fit::NamedTuple, chk, theta::AbstractVector, names;
                              info = nothing)
    cond_scaled = _scaled_information_condition(info, theta)
    if chk === nothing
        status_id = cond_scaled > _WEAKLY_IDENTIFIED_COND ? :weakly_identified : :unchecked
        return merge(fit, (identifiability = (status = status_id, gram_ratio = NaN,
            null_vector = nothing, non_identifiable_components = String[],
            scaled_information_condition = cond_scaled), heritability_range = nothing))
    end
    if chk.non_identifiable
        d = chk.null_vector
        loading = [abs(d[i]) > _FLAT_RIDGE_LOADING_TOL for i in eachindex(d)]
        comps = String[string(names[i]) for i in eachindex(d) if loading[i]]
        rng = _flat_ridge_h2_range(theta, d)
        id = (status = :non_identifiable, gram_ratio = chk.ratio, null_vector = d,
              non_identifiable_components = comps,
              scaled_information_condition = cond_scaled)
        # `converged` keeps the optimizer's own verdict: test/runtests.jl pins
        # `converged` on an exactly duplicated-effect fit, and runtests.jl may
        # not be edited here. The ridge is reported through `status` (when the
        # fit has one) and `identifiability.status === :non_identifiable`.
        out = merge(fit, (identifiability = id, heritability_range = rng))
        return merge(out, (status = "non_identifiable",))
    end
    status_id = cond_scaled > _WEAKLY_IDENTIFIED_COND ? :weakly_identified : :identifiable
    return merge(fit, (identifiability = (status = status_id, gram_ratio = chk.ratio,
        null_vector = chk.null_vector, non_identifiable_components = String[],
        scaled_information_condition = cond_scaled), heritability_range = nothing))
end

_fit_non_identifiable(fit) =
    hasproperty(fit, :identifiability) && fit.identifiability.status === :non_identifiable

# Components (in [effects..., residual] order) whose SE is not defined because
# they load on a flat-ridge null direction (#416). Recomputed from the inputs,
# since the multi-effect SE functions take `(y, X, effects, sigmas, sigma_e2)`.
function _flat_ridge_nan_components_sparse(effects, n::Integer)
    Zs = [pair[1] for pair in effects]
    Ainvs = [pair[2] for pair in effects]
    chk = try
        _flat_ridge_check_sparse(Zs, Ainvs, n)
    catch err
        err isa InterruptException && rethrow()
        nothing
    end
    (chk === nothing || !chk.non_identifiable) && return nothing
    d = chk.null_vector
    return [abs(d[i]) > _FLAT_RIDGE_LOADING_TOL for i in eachindex(d)]
end

function _nan_loaded_vc_se(se, mask)
    mask === nothing && return se
    K = length(se.sigmas)
    sig = [mask[i] ? NaN : se.sigmas[i] for i in 1:K]
    return (sigmas = sig, sigma_e2 = mask[K + 1] ? NaN : se.sigma_e2)
end

"""
    two_effect_variance_component_standard_errors(fit, y, X, Z1, Ainv1, Z2, Ainv2; fd_step = 1e-4)

Asymptotic standard errors `(sigma1, sigma2, sigma_e2)` of a two-effect REML
`fit` from [`fit_two_effect_reml`](@ref), from the observed (finite-difference)
information. When the fit is `:non_identifiable` (flat ridge, HSquared.jl #416)
the point estimate is kept but every standard error is
`NaN` (cross-package rule, HSquared.jl #412).
"""
function two_effect_variance_component_standard_errors(
    fit::NamedTuple,
    y::AbstractVector, X::AbstractMatrix, Z1::AbstractMatrix, Ainv1::AbstractMatrix,
    Z2::AbstractMatrix, Ainv2::AbstractMatrix;
    fd_step::Real = 1e-4,
)
    vc = fit.variance_components
    if _fit_non_identifiable(fit)
        return (sigma1 = NaN, sigma2 = NaN, sigma_e2 = NaN)
    end
    A1 = _dense_relationship_inverse(Ainv1)
    A2 = _dense_relationship_inverse(Ainv2)
    Z1d = Matrix{Float64}(Z1); Z2d = Matrix{Float64}(Z2)
    G1 = Z1d * A1 * transpose(Z1d); G2 = Z2d * A2 * transpose(Z2d)
    yv = Float64.(y); Xd = Matrix{Float64}(X)
    loglik(t) = _two_effect_dense_pre(yv, Xd, Z1d, A1, G1, Z2d, A2, G2, t[1], t[2], t[3])[1]
    info = _reml_fd_information(loglik, [vc.sigma1, vc.sigma2, vc.sigma_e2], fd_step)
    cov = inv(info)
    return (sigma1 = sqrt(cov[1, 1]), sigma2 = sqrt(cov[2, 2]), sigma_e2 = sqrt(cov[3, 3]))
end

# --- #426 reporting layer on top of the #524 active-set boundary fit ---
#
# #524 (fa9e79ce) finds the boundary inside the optimiser (active set: a
# component at a numerical zero with a nonpositive score is pinned) and, since
# fa9e79ce, returns `status = "boundary"` when the final step pins a component.
# This layer only reports: when the fit has `status == "boundary"`, it keeps
# that status and attaches `standard_errors` with NaN for the boundary
# components and the free-component SEs from the AI information of the face
# (boundary components dropped), and `boundary_lrt`, the 50:50 chi2_0/chi2_1
# mixture test of the boundary component(s) against the unconstrained fit.
# Estimates, `converged` and `boundary` are left as #524 returned them.
# refs #426, refs #412.

# Complementary error function (Numerical Recipes erfcc, fractional error < 1.2e-7);
# SpecialFunctions is not a dependency.
function _erfc_approx(x::Real)
    z = abs(Float64(x))
    t = 1 / (1 + 0.5 * z)
    ans = t * exp(-z * z - 1.26551223 + t * (1.00002368 + t * (0.37409196 +
          t * (0.09678418 + t * (-0.18628806 + t * (0.27886807 + t * (-1.13520398 +
          t * (1.48851587 + t * (-0.82215223 + t * 0.17087277)))))))))
    return x >= 0 ? ans : 2 - ans
end

# Upper tail P(chi2_d > x) by the regularized upper incomplete gamma
# (series for x < d + 1, continued fraction otherwise; Numerical Recipes).
function _chi2_sf_series(x::Real, d::Integer)
    a = d / 2; xx = x / 2
    if xx < a + 1
        ap = a; s = 1 / a; del = s
        for _ in 1:1000
            ap += 1; del *= xx / ap; s += del
            abs(del) < abs(s) * 1e-15 && break
        end
        return 1 - s * exp(-xx + a * log(xx) - lgamma(a))
    end
    b = xx + 1 - a; c = 1 / 1e-300; dd = 1 / b; h = dd
    for i in 1:1000
        an = -i * (i - a)
        b += 2
        dd = an * dd + b; abs(dd) < 1e-300 && (dd = 1e-300)
        c = b + an / c; abs(c) < 1e-300 && (c = 1e-300)
        dd = 1 / dd
        del = dd * c; h *= del
        abs(del - 1) < 1e-15 && break
    end
    return exp(-xx + a * log(xx) - lgamma(a)) * h
end

# Survival function of the 50:50 mixture of chi2_0 and chi2_d: for LRT > 0,
# 2^-d * P(chi2_d > LRT); chi2_1 survival is erfc(sqrt(x/2)), chi2_2 is exp(-x/2).
function _mixture_boundary_pvalue(lrt::Real, d::Integer)
    lrt <= 0 && return 1.0
    d == 1 && return 0.5 * _erfc_approx(sqrt(lrt / 2))
    d == 2 && return 0.25 * exp(-lrt / 2)
    return _chi2_sf_series(lrt, d) / 2.0^d
end

function _boundary_report_multi_effect(y, X, effects, fit::NamedTuple; iterations::Integer = 100)
    K = length(effects)
    (K >= 2 && fit.converged === true) || return fit
    _fit_non_identifiable(fit) && return fit
    fit.status == "boundary" || return fit
    b = fit.boundary
    (b isa AbstractVector && length(b) == K && !any(ismissing, b)) || return fit
    # Components at zero: #524's share flag, or a component pinned at a
    # numerical zero (sigmas[k] <= eps^(3/4) sigma_e2, the #524 pin threshold).
    onb = [bi === true || sig_k <= eps(Float64)^(3/4) * fit.variance_components.sigma_e2
           for (bi, sig_k) in zip(b, fit.variance_components.sigmas)]
    any(onb) || return fit
    keep = findall(.!onb)
    sig = Float64.(collect(fit.variance_components.sigmas))
    se2 = Float64(fit.variance_components.sigma_e2)
    # Face: boundary components held at exactly 0 (dropped from the model).
    face_sig = copy(sig); face_sig[onb] .= 0.0
    l_face = Float64(fit.loglik)
    if !isempty(keep)
        l_face = Float64(first(_multi_reml_loglik!(
            _multi_reml_workspace(y, X, [effects[i] for i in keep]), sig[keep], se2)))
    end
    # Unconstrained reference: the same optimiser started inside the parameter
    # space, so a component that is truly positive can leave the bound.
    Vp = sum(sig) + se2
    interior = copy(sig)
    for k in findall(onb)
        interior[k] = max(sig[k], 0.1 * Vp / (K + 1))
    end
    l_unc = Float64(fit.loglik)
    try
        fu = fit_sparse_multi_effect_aireml(y, X, effects; initial = [interior; se2],
                                            iterations = max(iterations, 100),
                                            boundary_report = false)
        l_unc = max(l_unc, Float64(fu.loglik))
    catch err
        err isa InterruptException && rethrow()
    end
    lrt = max(2 * (l_unc - l_face), 0.0)
    d = count(onb)
    # Free-component SEs from the AI information on the face.
    se = fill(NaN, K); se_e = NaN
    if !isempty(keep)
        try
            ws = _multi_reml_workspace(y, X, [effects[i] for i in keep])
            info = _multi_reml_ai_information!(ws, sig[keep], se2)
            cov = inv(Symmetric(Matrix(info)))
            for (j, i) in enumerate(keep)
                se[i] = cov[j, j] > 0 ? sqrt(cov[j, j]) : NaN
            end
            se_e = cov[end, end] > 0 ? sqrt(cov[end, end]) : NaN
        catch err
            err isa InterruptException && rethrow()
        end
    end
    return merge(fit, (
        status = "boundary",
        standard_errors = (sigmas = se, sigma_e2 = se_e),
        boundary_lrt = (statistic = lrt, pvalue = _mixture_boundary_pvalue(lrt, d),
                        df = :mixture_0_1, n_boundary = d,
                        loglik_unconstrained = l_unc, loglik_face = l_face),
    ))
end

# --- #412 (closed) SE / CI handling folded into the #426 boundary work ---
#
# * converged = false: keep the point estimate, SE = NaN, no Wald CI.
# * boundary (h² at 0 or 1): one-sided profile CI. At h² = 1 the interval is
#   [L, 1]; at h² = 0 it is [0, U]. The profile likelihood-ratio statistic for a
#   variance component on the boundary follows the 50:50 chi2_0/chi2_1 mixture,
#   so the level-`level` cutoff is the chi2_1 quantile at `level` (2.7055 at 95%),
#   i.e. the (2 level - 1) two-sided normal quantile squared.
const _BOUNDARY_H2_TOL = 1e-6

function _univariate_boundary_side(fit::AnimalModelFit)
    vc = fit.variance_components
    tot = vc.sigma_a2 + vc.sigma_e2
    (isfinite(tot) && tot > 0) || return :none
    vc.sigma_e2 / tot <= _BOUNDARY_H2_TOL && return :upper
    vc.sigma_a2 / tot <= _BOUNDARY_H2_TOL && return :lower
    return :none
end

function _heritability_interval_boundary_profile(fit::AnimalModelFit; level::Real)
    side = _univariate_boundary_side(fit)
    h2 = heritability(fit)
    ctx = _profile_reml_context(fit.spec)
    llmax = fit.likelihood.loglik
    z = _standard_normal_quantile(level)          # mixture cutoff
    q = z * z
    target = _memoized_profile_target(h -> 2 * (llmax - _profile_reml_loglik(ctx, h)) - q)
    if side === :upper
        anchor = 1 - 1e-6
        lower = target(anchor) < 0 ? _profile_root(target, 1e-6, anchor) : anchor
        return (heritability = h2, lower = lower, upper = 1.0, level = level,
                lower_clamped = lower <= 1e-6, upper_clamped = true,
                method = :profile, boundary = true, sided = :one_sided_upper)
    else
        anchor = 1e-6
        upper = target(anchor) < 0 ? _profile_root(target, 1 - 1e-6, anchor) : anchor
        return (heritability = h2, lower = 0.0, upper = upper, level = level,
                lower_clamped = true, upper_clamped = upper >= 1 - 1e-6,
                method = :profile, boundary = true, sided = :one_sided_lower)
    end
end
