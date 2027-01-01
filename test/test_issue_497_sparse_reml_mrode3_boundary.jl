# HSquared.jl #497 — fit_sparse_reml (and fit_variance_components) must certify
# the residual-boundary optimum on the #412 Mrode 3 data instead of running to
# the iteration cap with converged = false.
# Standalone:
# julia --project=. -e 'include("test/test_issue_497_sparse_reml_mrode3_boundary.jl")'

using HSquared
using SparseArrays
using Test

@testset "#497 Mrode 3 residual-boundary fit converges" begin
    ids = string.(1:8)
    ped = normalize_pedigree(
        ids,
        ["0", "0", "0", "1", "3", "1", "4", "3"],
        ["0", "0", "0", "0", "2", "2", "5", "6"],
    )
    idx = Dict(k => i for (i, k) in enumerate(ped.ids))
    y = [4.5, 2.9, 3.9, 3.5, 5.0]
    X = hcat(ones(5), [1.0, 0.0, 0.0, 1.0, 1.0])
    Z = sparse(1:5, [idx[a] for a in string.(4:8)], 1.0, 5, 8)
    spec = animal_model_spec(y, X, Z, pedigree_inverse(ped); ids = ped.ids, method = :REML)

    for fit in (fit_sparse_reml(spec), fit_variance_components(spec))
        vc = fit.variance_components
        @test fit.converged
        @test fit.optimizer_status == "converged"
        @test vc.sigma_e2 / (vc.sigma_a2 + vc.sigma_e2) <= 1e-6
    end
    sparse_fit = fit_sparse_reml(spec)
    @test isapprox(sparse_fit.variance_components.sigma_a2, 0.6765; atol = 1e-3)
    # The REML log-likelihood on the boundary is -3.9242286 (256-bit arithmetic).
    # It is checked at a 1e-6 share, where the sparse evaluation is accurate; at the
    # collapsed optimum (share about 1e-14) its rounding error is platform-dependent.
    @test isapprox(sparse_reml_loglik(spec, 0.6765, 1e-6).loglik, -3.9242286; atol = 1e-5)
    @test isapprox(sparse_fit.likelihood.loglik, -3.9242286; atol = 2e-2)

    # The boundary check must not certify a false boundary: with the iteration
    # cap far too small the run is still reported as not converged.
    @test !fit_sparse_reml(spec; iterations = 5).converged

    # A collapsed variance is not certified when the objective prefers a larger one,
    # and is certified when it does not. `g_tol = 0` forces the iteration cap.
    capped(f, x0) = HSquared.Optim.optimize(f, x0, HSquared.Optim.NelderMead(),
        HSquared.Optim.Options(iterations = 1, g_tol = 0.0))
    collapsed = [0.0, log(1e-14)]
    prefers_larger(x) = x[1]^2 + (x[2] - log(1e-3))^2
    prefers_zero(x) = x[1]^2 + exp(x[2])
    @test !HSquared._two_variance_converged(prefers_larger, capped(prefers_larger, collapsed))
    @test HSquared._two_variance_converged(prefers_zero, capped(prefers_zero, collapsed))
end

# When Optim itself reports convergence, a variance at the boundary must still pass the
# boundary check. Started at sigma_a2 = 1e-94 the simplex settles at (about 0, 0.556) with
# objective 4.271, although the optimum is 3.924 (sigma_a2 = 0.6765, sigma_e2 -> 0). Optim
# calls that converged; the check must not.
@testset "Optim-converged run stuck on the wrong boundary is not certified" begin
    using LinearAlgebra
    ids = string.(1:8)
    ped = normalize_pedigree(
        ids,
        ["0", "0", "0", "1", "3", "1", "4", "3"],
        ["0", "0", "0", "0", "2", "2", "5", "6"],
    )
    idx = Dict(k => i for (i, k) in enumerate(ped.ids))
    y = [4.5, 2.9, 3.9, 3.5, 5.0]
    X = hcat(ones(5), [1.0, 0.0, 0.0, 1.0, 1.0])
    Z = sparse(1:5, [idx[a] for a in string.(4:8)], 1.0, 5, 8)
    spec = animal_model_spec(y, X, Z, pedigree_inverse(ped); ids = ped.ids, method = :REML)
    _, Ainv_factor = HSquared._likelihood_validated_spec(spec)
    Ainv = sparse(Float64.(spec.Ainv))
    logdet_Ainv = logdet(Ainv_factor)
    function objective(logtheta)
        a, e = exp(logtheta[1]), exp(logtheta[2])
        HSquared._finite_positive_variance_update((a,), e) || return Inf
        try
            value = -HSquared._sparse_reml_loglik(spec, a, e, Ainv, logdet_Ainv).loglik
            return isfinite(value) ? value : Inf
        catch err
            HSquared._likelihood_proposal_failure(err) && return Inf
            rethrow()
        end
    end
    result = HSquared.Optim.optimize(objective, [log(1e-94), 0.0], HSquared.Optim.NelderMead(),
        HSquared.Optim.Options(iterations = 1_000))
    @test HSquared.Optim.converged(result)                       # Optim's own verdict
    @test isapprox(HSquared.Optim.minimum(result), 4.271; atol = 1e-3)   # not the 3.924 optimum
    @test !HSquared._two_variance_converged(objective, result)

    # the fitters still reach the optimum from this start
    for fit in (fit_sparse_reml(spec; initial = (sigma_a2 = 1e-94, sigma_e2 = 1.0)),
                fit_variance_components(spec; initial = (sigma_a2 = 1e-94, sigma_e2 = 1.0)))
        @test fit.converged
        @test isapprox(-fit.likelihood.loglik, 3.924; atol = 2e-2)
    end
end
