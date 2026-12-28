"""
    calibrated_confset(y, X, A; grid=range(0., 1.; length=41),
                       level=.95, nsim=399, seed=1, draws=nothing)

Experimental bootstrap-calibrated confidence set for heritability in a
univariate Gaussian pedigree model with one record per animal, fitted by
REML. The covariance is `Va*A + Ve*I` and heritability is `Va/(Va+Ve)`.
Supply the additive relationship covariance in animal order. This dense
option is intended for small designs.

Each candidate uses simulations from the fit with heritability fixed.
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
                            A::AbstractMatrix; grid=range(0., 1.; length=41),
                            level=.95, nsim=399, seed=1, draws=nothing)
    g = _ph2_grid(grid)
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
        result = pedigree_h2_invert(g, fill(:unresolved, length(g)))
        tests = nothing
    else
        innovations = isnothing(draws) ? _ph2_normals(length(y), nsim, seed, nothing) : nothing
        tests = map(eachindex(g)) do i
            null = _ph2_parameters(d, r, _ph2_null(d, r, g[i]))
            responses = nothing
            if isfinite(_ph2_lrt(null, fit))
                responses = if isnothing(draws)
                    try
                        _ph2_draws(d, null, innovations)
                    catch err
                        err isa PosDefException || rethrow()
                        nothing
                    end
                else
                    draws[i]
                end
                isnothing(responses) && (null = merge(null, (; status=:simulation_failed)))
            end
            _ph2_bootstrap(d, null, fit, responses, 1 - level)
        end
        result = pedigree_h2_invert(g, getproperty.(tests, :decision))
    end
    return (; result..., experimental=true, target=:heritability, level,
            estimate=fit.status == :ok ? fit.h2 : NaN, fit_status=fit.status, fit, tests)
end
