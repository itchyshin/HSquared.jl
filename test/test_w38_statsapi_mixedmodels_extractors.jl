module W38StatsAPIMixedModelsExtractors

using Test, HSquared
import StatsAPI

function check_likelihood(fit)
    n, k = nobs(fit), dof(fit)
    ll = loglikelihood(fit)
    @test StatsAPI.dof_residual(fit) == n - k
    @test StatsAPI.deviance(fit) == -2.0 * ll
    @test aic(fit) == StatsAPI.deviance(fit) + 2k
    @test StatsAPI.aicc(fit) == aic(fit) + 2k * (k + 1) / (n - k - 1)
end

function check_univariate(fit, components)
    @test StatsAPI.isfitted(fit) === true
    @test StatsAPI.islinear(fit) === true
    @test isconverged(fit) === true
    @test StatsAPI.response(fit) === fit.payload.y
    @test StatsAPI.modelmatrix(fit) === fit.payload.X
    @test varest(fit) == fit.native.variance_components.sigma_e2
    @test sdest(fit) == sqrt(varest(fit))
    @test sdest(fit)^2 ≈ varest(fit) rtol = 2eps(Float64)
    tab = VarCorr(fit)
    @test tab isa HSTable
    @test names(tab) == ["component", "variance", "sd"]
    @test tab.component == components
    @test tab.variance == variance_components(fit).estimate
    @test tab.sd == sqrt.(tab.variance)
    @test only(tab.sd[tab.component .== "residual"]) == sdest(fit)
end

@testset "StatsAPI and MixedModels extractors on HSquaredFit" begin
    # Eight full-sib families with four offspring each and balanced within-family contrasts.
    ids = string.("a", 1:48)
    ped = (id = ids, sire = [fill(missing, 16); repeat(ids[1:8], inner = 4)],
           dam = [fill(missing, 16); repeat(ids[9:16], inner = 4)])
    id = ids[17:end]
    x = repeat([-1., 1., -1., 1.], 8)
    y = repeat([-1.25, 1.25], inner = 4, outer = 4) + repeat([-2., 1., 2., -1.], 8)
    z = repeat([-1.25, 1.25], inner = 8, outer = 2) + repeat([1., 2., -1., -2.], 8)
    dat = (; id, x, y, z)
    f = @hs(y ~ x + animal(1 | id, pedigree = ped))
    r = @hs(y ~ 1 + animal(1 | id, pedigree = ped) + permanent(1 | id))
    repeated = (id = repeat(id, 2), y = [y .- 0.5; y .+ 0.5])
    m = @hs(cbind(y, z) ~ 1 + animal(1 | id, pedigree = ped))

    @testset "animal model, REML and ML" begin
        reml = hsquared(f, dat)
        @test isreml(reml) === true
        @test hs_formula(reml) === f
        @test StatsAPI.response(reml) == y
        @test StatsAPI.modelmatrix(reml) == hcat(ones(length(x)), x)

        # The public frontend refuses ML. The dense engine accepts an ML payload.
        @test_throws HSquaredError hsquared(f, dat; REML = false)
        spec = build_model_spec(f, dat; REML = false)
        payload = build_payload(spec)
        out = fit_payload(payload, :fit_animal_model)
        ml = HSquaredFit(; spec, payload, native = out.native, result = HSquared._wrap_result(out.result))
        @test ml.native.likelihood.method === :ML
        @test isreml(ml) === false
        @test hs_formula(ml) === spec.formula

        for fit in (reml, ml)
            check_univariate(fit, ["animal", "residual"])
            @test nobs(fit) == length(y)
            @test dof(fit) == 4
            check_likelihood(fit)
            for fn in (confint, vcov, profile, anova)
                @test_throws HSquaredError fn(fit)
            end
        end
    end

    @testset "repeatability with no parameter count" begin
        fit = hsquared(r, repeated)
        check_univariate(fit, ["animal", "permanent", "residual"])
        @test isreml(fit) === true
        @test hs_formula(fit) === r
        @test StatsAPI.response(fit) == repeated.y
        @test dof(fit) === missing
        @test StatsAPI.dof_residual(fit) === missing
        @test StatsAPI.aicc(fit) === missing
        @test StatsAPI.deviance(fit) == -2.0 * loglikelihood(fit)
    end

    @testset "two traits" begin
        fit = @test_logs (:warn, r"multivariate") match_mode = :any hsquared(m, dat)
        @test StatsAPI.islinear(fit)
        @test isreml(fit)
        @test StatsAPI.response(fit) === fit.payload.Y
        @test StatsAPI.response(fit) == hcat(y, z)
        @test StatsAPI.modelmatrix(fit) === fit.payload.X
        @test_throws HSquaredError sdest(fit)
        @test_throws HSquaredError varest(fit)
        tab = VarCorr(fit)
        @test names(tab) == ["component", "trait", "variance", "sd"]
        @test tab.trait == ["y", "z", "y", "z"]
        @test tab.component == ["genetic", "genetic", "residual", "residual"]
        @test tab.sd == sqrt.(variance_components(fit).estimate)
        check_likelihood(fit)
    end

    @testset "non-convergence and likelihood refusals" begin
        control = hs_control(engine_control = (iterations = 1,))
        failed = @test_logs (:warn, r"not_converged") match_mode = :any hsquared(f, dat; control)
        @test StatsAPI.isfitted(failed)
        @test isconverged(failed) === false
        @test_throws HSquaredError sdest(failed)
        @test_throws HSquaredError varest(failed)
        @test_logs (:warn, r"did not converge") VarCorr(failed)
        stochastic = HSquaredFit(; result = HSList(:loglik => -3.0, :df => 2, :nobs => 10,
            :diagnostics => (loglik_stochastic = true,)))
        gllvm = HSquaredFit(; spec = (target = "genetic_gllvm",),
            result = HSList(:loglik => -3.0, :df => 2, :nobs => 10))
        for fit in (failed, stochastic, gllvm, HSquaredFit())
            for fn in (loglikelihood, StatsAPI.dof_residual, StatsAPI.deviance, StatsAPI.aicc)
                @test_throws HSquaredError fn(fit)
            end
        end
    end

    @testset "finite-sample limits and AIC comparability" begin
        fit = HSquaredFit(; result = HSList(:loglik => -3.0, :df => 2, :nobs => 4))
        @test StatsAPI.aicc(fit) == 22.0
        for n in (3, 2)
            fit.result[:nobs] = n
            @test StatsAPI.aicc(fit) === Inf
        end
        fit.result[:diagnostics] = (loglik_comparable_across_routes = false,)
        @test_throws HSquaredError StatsAPI.aicc(fit)
        @test StatsAPI.deviance(fit) == 6.0
    end

    @testset "metadata, absent fields and unsupported scales" begin
        empty = HSquaredFit()
        @test !StatsAPI.isfitted(empty)
        @test !isconverged(empty)
        @test !isconverged(HSquaredFit(; result = HSList(:converged => 1)))
        @test_throws HSquaredError StatsAPI.response(empty)
        @test_throws HSquaredError StatsAPI.modelmatrix(empty)
        @test_throws HSquaredError varest(empty)
        @test isreml(HSquaredFit(; spec = (REML = true,)))
        @test !isreml(HSquaredFit(; spec = (REML = false,)))
        @test !isreml(HSquaredFit(; spec = (REML = true,), result = HSList(:diagnostics => (method = "ML",))))
        vc = HSTable(:component => ["residual", "animal"], :estimate => [2.25, 0.25])
        fit = HSquaredFit(; result = HSList(:variance_components => vc))
        @test_throws HSquaredError sdest(fit)
        fit.result[:converged] = true
        @test varest(fit) == 2.25
        @test sdest(fit) == 1.5
        poisson = HSquaredFit(; spec = (family = (family = "poisson", link = "log"),), result = fit.result)
        @test !StatsAPI.islinear(poisson)
        @test_throws HSquaredError varest(poisson)
        @test_throws HSquaredError sdest(poisson)
        fit.result[:variance_components] = HSTable(:component => ["residual"])
        @test_throws HSquaredError varest(fit)
        for ve in (missing, NaN, Inf, -1.0)
            fit.result[:variance_components] = HSTable(:component => ["residual"], :estimate => [ve])
            @test_throws HSquaredError varest(fit)
        end
        for components in (["animal"], ["residual", "residual"])
            fit.result[:variance_components] = HSTable(:component => components, :estimate => ones(length(components)))
            @test_throws HSquaredError sdest(fit)
        end
        fit.result[:variance_components] = HSTable(:component => ["direct", "maternal", "covariance", "residual"],
            :estimate => [0.5, -1e-15, -0.01, 0.0])
        @test sdest(fit) == 0.0
        tab = VarCorr(fit)
        @test tab.component == ["direct", "maternal", "residual"]
        @test tab.variance == [0.5, -1e-15, 0.0]
        @test tab.sd == [sqrt(0.5), 0.0, 0.0]
    end
end

end
