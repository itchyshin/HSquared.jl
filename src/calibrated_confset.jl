"""
    calibrated_confset(y, X, A; grid=nothing,
                       level=.95, nsim=399, seed=1, draws=nothing, target=:heritability)

Experimental bootstrap-calibrated confidence sets for heritability and
additive variance in a
univariate Gaussian pedigree model with one record per animal, fitted by
REML. The covariance is `Va*A + Ve*I` and heritability is `Va/(Va+Ve)`.
Supply the additive relationship covariance in animal order. This dense
option is intended for small designs.

Each candidate uses simulations from the fit with the target fixed.
`target=:additive_variance` fixes `Va` directly and refits `Ve`.
For that target supply a finite increasing grid beginning at zero.
Larger additive variances remain untested.
`draws` may instead supply one animal-by-`nsim` response panel per candidate.
Failed refits widen the bootstrap p-value bounds. The result reports runs
on the tested grid. Heritability one remains unresolved if its covariance
is singular. A zero total variance or confounded components leave the point
estimate undefined.

Interval coverage, repeated records, permanent-environment effects,
known sampling variance, non-Gaussian traits and genetic correlations
require separate methods and validation.
"""
function calibrated_confset(y::AbstractVector{<:Real}, X::AbstractMatrix,
                            A::AbstractMatrix; grid=nothing,
                            level=.95, nsim=399, seed=1, draws=nothing, target=:heritability)
    target in (:heritability, :additive_variance) ||
        throw(ArgumentError("target must be :heritability or :additive_variance"))
    if target == :heritability
        g = _ph2_grid(isnothing(grid) ? range(0., 1.; length=41) : grid)
        constrain = (d,r,x) -> _ph2_parameters(d, r, _ph2_null(d, r, x))
        bootstrap = _ph2_bootstrap
        simulate = _ph2_draws
    else
        grid isa AbstractVector && length(grid) >= 2 &&
            all(x -> x isa Real && !(x isa Bool) && isfinite(x), grid) &&
            first(grid) == 0 && all(>(0), diff(grid)) ||
            throw(ArgumentError("Supply a finite increasing additive variance grid beginning at zero"))
        g = Float64.(grid)
        all(isfinite, g) && all(>(0), diff(g)) ||
            throw(ArgumentError("Additive variance candidates must be distinct finite Float64 values"))
        constrain = (d,r,x) -> _calibrated_additive_point(d,r,x; parameters=true)
        bootstrap = _calibrated_additive_bootstrap
        simulate = _calibrated_additive_draws
    end
    level isa Real && 0 < level < 1 || throw(ArgumentError("level must lie in (0, 1)"))
    nsim isa Integer && !(nsim isa Bool) && 1 <= nsim <= typemax(Int32) ||
        throw(ArgumentError("nsim must be a positive integer"))
    seed isa Integer && !(seed isa Bool) && 0 <= seed <= typemax(Int32) ||
        throw(ArgumentError("seed must be a nonnegative integer"))

    d = _ph2_design(X, A)
    r = _ph2_response(d, y)
    if !isnothing(draws)
        valid(panel) = panel isa AbstractMatrix{<:Real} && size(panel) == (length(y), nsim)
        (draws isa AbstractVector || draws isa Tuple) &&
            length(draws) == length(g) && all(valid, draws) ||
            throw(ArgumentError("Supply one numeric animal-by-nsim response matrix per candidate"))
    end

    fit = _ph2_parameters(d, r, _ph2_fit(d, r))
    if fit.status != :ok
        decisions = fill(:unresolved, length(g))
        tests = nothing
    else
        innovations = isnothing(draws) ? _ph2_normals(length(y), nsim, seed, nothing) : nothing
        tests = map(eachindex(g)) do i
            null = constrain(d, r, g[i])
            responses = nothing
            if isfinite(_ph2_lrt(null, fit))
                responses = if isnothing(draws)
                    try
                        simulate(d, null, innovations)
                    catch err
                        err isa PosDefException || rethrow()
                        nothing
                    end
                else
                    draws[i]
                end
                isnothing(responses) && (null = merge(null, (; status=:simulation_failed)))
            end
            bootstrap(d, null, fit, responses, 1 - level)
        end
        decisions = getproperty.(tests, :decision)
    end
    result = target == :heritability ? pedigree_h2_invert(g, decisions) :
             _calibrated_variance_invert(g, decisions)
    estimate = fit.status != :ok ? NaN : target == :heritability ? fit.h2 : fit.va
    return (; result..., experimental=true, target, level, estimate,
            upper_tail_unresolved=target == :additive_variance, fit_status=fit.status, fit, tests)
end

# Profile the nonnegative residual variance with Va held fixed in original units.
function _calibrated_additive_point(d, response, va; parameters=false)
    failure(status) = (;status, loglik=NaN, h2=NaN, va)
    response.status == :ok || return failure(response.status)
    scalar = sum(abs2, response.z)/length(response.z)
    spectrum = va .* d.λ
    constant_term = d.logdetX + length(spectrum)*log(2pi)
    function nll(ve)
        value = constant_term
        for i in eachindex(spectrum)
            v = spectrum[i] + ve
            if v == 0
                any(i -> spectrum[i] == 0 && response.z[i] != 0, eachindex(spectrum)) &&
                    return Inf
                return -Inf
            end
            value += log(v) + abs2(response.z[i])/v
        end
        value/2
    end
    if va == 0
        ve = scalar
    else
        # Beyond this bracket the derivative in Ve is positive.
        upper = scalar + sqrt(scalar)*sqrt(scalar + 4maximum(spectrum))
        isfinite(upper) && upper > 0 || return failure(:numerical_failure)
        edges = 2.0 .^ (-40:-1)
        mesh = sort!(unique!(vcat(range(0.,1.;length=65),edges,1 .- edges)))
        objective(t) = nll(t*upper)
        evaluated = objective.(mesh)
        any(isnan,evaluated) && return failure(:numerical_failure)
        first(evaluated) == -Inf && return failure(:singular_covariance)
        best = argmin(evaluated)
        best_value, fraction = evaluated[best], mesh[best]
        lastnode = length(mesh)
        local_minima = findall((evaluated .<= [Inf; evaluated[1:end-1]]) .&
                               (evaluated .<= [evaluated[2:end]; Inf]))
        for i in unique(vcat(1, local_minima, lastnode))
            lower, higher = mesh[max(1,i-1)], mesh[min(lastnode,i+1)]
            refined = Optim.optimize(objective, lower, higher, Optim.Brent();
                                     abs_tol=1e-12, rel_tol=1e-12)
            if Optim.minimum(refined) < best_value
                best_value, fraction = Optim.minimum(refined), Optim.minimizer(refined)
            end
        end
        ve = upper*fraction
        ve == 0 && d.singular && return failure(:singular_covariance)
    end
    loglik = -nll(ve)
    isfinite(loglik) || return failure(:numerical_failure)
    total = va + ve
    out = (;status=:ok, loglik, h2=va/total, va, ve, total)
    parameters || return out
    py = d.contrasts * (response.z ./ (spectrum .+ ve))
    beta = d.X \ (response.y - (va*d.A + ve*I)*py)
    return (;out..., beta)
end

function _calibrated_additive_draws(d, null, innovations)
    covariance = Symmetric(null.va*d.A + null.ve*I)
    return d.X * null.beta .+ cholesky(covariance).L * innovations
end

function _calibrated_additive_bootstrap(d, null, fit, Y, alpha)
    observed = _ph2_lrt(null, fit)
    isfinite(observed) || return _ph2_bootstrap(d, null, fit, Y, alpha)
    refits = map(eachcol(Y)) do y
        response = _ph2_response(d, y)
        fixed = _calibrated_additive_point(d, response, null.va)
        full = _ph2_fit(d, response)
        statistic = _ph2_lrt(fixed, full)
        status = fixed.status != :ok ? fixed.status : full.status
        status == :ok && !isfinite(statistic) && (status = :nesting_failure)
        (; null_loglik=fixed.loglik, full_loglik=full.loglik,
           null_status=fixed.status, full_status=full.status, status, statistic)
    end
    tail = _ph2_tail(observed, getproperty.(refits, :statistic), alpha)
    return (;status=:ok, null, fit, observed, tail..., Y_boot=Y, refits)
end

function _calibrated_variance_invert(grid, decisions)
    # Use the existing topology calculation on indices, then restore variance units.
    index = collect(range(0.,1.;length=length(grid)))
    result = pedigree_h2_invert(index, decisions)
    restore(runs) = [(grid[findfirst(==(lo),index)], grid[findfirst(==(hi),index)]) for (lo,hi) in runs]
    components, unresolved = restore(result.components), restore(result.unresolved)
    total_length = sum(hi-lo for (lo,hi) in components; init=0.)
    return (; status=:unresolved_upper_tail, grid, decisions, components, unresolved, total_length)
end
