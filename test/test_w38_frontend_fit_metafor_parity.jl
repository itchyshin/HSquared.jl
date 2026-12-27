using Test
using HSquared
import StatsAPI

@testset "StatsAPI.fit and hsquared" begin
    ids = string.("a", 1:12)
    ped = (id = ids,
        sire = [missing, missing, missing, missing, "a1", "a1", "a2", "a2", "a5", "a5", "a7", "a7"],
        dam = [missing, missing, missing, missing, "a3", "a4", "a3", "a4", "a8", "a8", "a6", "a6"])
    dat = (id = ids, sex = repeat(["f", "m"], 6),
        y = [4.1, 5.3, 6.2, 5.8, 4.9, 6.9, 6.4, 6.1, 5.1, 6.5, 6.1, 6.4],
        z = [1.2, 2.9, 3.1, 2.1, 4.4, 3.8, 2.7, 3.3, 4.9, 4.1, 1.9, 2.2])
    f = @hs(y ~ sex + animal(1 | id, pedigree = ped))
    dense = hs_control(engine = "julia", engine_control = (target = "fit_animal_model",))

    function identical_estimates(actual, reference)
        @test actual.spec.method == reference.spec.method
        @test actual.result.converged === true
        @test reinterpret(UInt64, coef(actual).values) == reinterpret(UInt64, coef(reference).values)
        @test reinterpret(UInt64, actual.result.variance_components.estimate) ==
              reinterpret(UInt64, reference.result.variance_components.estimate)
        for stat in (loglikelihood, aic, bic)
            @test stat(actual) === stat(reference)
        end
    end

    default = hsquared(f, dat)
    @test default.spec.method == "REML"
    identical_estimates(StatsAPI.fit(HSquaredFit, f, dat), default)
    identical_estimates(hsquared(f, dat; REML = true), default)
    identical_estimates(hsquared(f, dat; method = :REML), default)

    @testset "method = $name" for (name, reml, spellings) in (
            ("ML", false, (:ML, :ml, "ML", "ml", "mL")),
            ("REML", true, (:REML, :reML, "REML", "reml", "Reml")))
        reference = hsquared(f, dat; REML = reml, control = dense)
        @test reference.native.likelihood.method == Symbol(name)
        @test reference.result.converged === true
        for method in spellings
            identical_estimates(hsquared(f, dat; method, control = dense), reference)
            identical_estimates(StatsAPI.fit(HSquaredFit, f, dat; method, control = dense), reference)
        end
        identical_estimates(StatsAPI.fit(HSquaredFit, f, dat; method = name, REML = reml,
            control = hs_control(engine = "julia")), reference)

        s = summary(reference)
        @test s isa HSquaredFitSummary
        @test s.method == name
        @test s.fixed_effects === reference.result.fixed_effects
        @test s.variance_components === reference.result.variance_components
        @test s.diagnostics === reference.result.diagnostics
        @test s.loglikelihood === loglikelihood(reference)
        @test s.aic === aic(reference)
        @test s.bic === bic(reference)
        @test s.deviance === -2 * loglikelihood(reference)
        @test s.nobs == nobs(reference) == length(ids)
        @test s.dof == dof(reference) == 4
        @test s.dof_residual == length(ids) - 4
        @test s.sdest === sqrt(reference.native.likelihood.sigma_e2)
        shown = sprint(show, s)
        @test occursin("<summary_hsquared_fit>", shown)
        @test occursin("method: $name", shown)
        @test occursin(r"logLik.*AIC.*BIC", shown)
    end

    @testset "argument checks and forwarding" begin
        for method in (:OLS, "REML ", "", 1, false, missing, [:ML])
            @test_throws HSquaredError hsquared(f, dat; method)
        end
        for REML in (1, 0, "true", missing), method in (nothing, :ML)
            @test_throws HSquaredError hsquared(f, dat; REML, method)
        end
        for (method, REML) in ((:ML, true), ("reml", false))
            err = try
                StatsAPI.fit(HSquaredFit, f, dat; method, REML)
            catch ex
                ex
            end
            @test err isa HSquaredError && err.class == :error
            @test occursin("conflicts", err.message)
        end
        @test_throws HSquaredError StatsAPI.fit(HSquaredFit, f, dat; bogus = true)
        @test_throws HSquaredError StatsAPI.fit(HSquaredFit, f, dat; family = :poisson, control = dense)
        @test_throws HSquaredError hsquared(f, dat; method = :ML,
            control = hs_control(engine_control = (target = "ai_reml",)))
        @test StatsAPI.fit(HSquaredFit, f, dat; control = hs_control(engine = "validate")) isa HSModelSpec
    end

    @testset "unavailable statistics" begin
        incomplete = HSquaredFit(result = HSList(:converged => false))
        @test ismissing(summary(incomplete).loglikelihood)
        @test ismissing(summary(incomplete).nobs)

        limited = hsquared(f, dat; control = hs_control(engine_control = (iterations = 1,)))
        @test limited.result.converged === false
        @test summary(limited).heritability_interval === nothing
        for reason in (:nonconverged, :stochastic, :genetic_gllvm)
            fit = reason == :nonconverged ? limited : deepcopy(default)
            if reason == :stochastic
                fit.result.diagnostics[:loglik_stochastic] = true
            elseif reason == :genetic_gllvm
                fit.spec = merge(fit.spec, (target = "genetic_gllvm",))
            end
            s = summary(fit)
            @test s.nobs == length(ids)
            @test all(ismissing, (s.loglikelihood, s.aic, s.bic, s.deviance, s.dof, s.dof_residual))
            @test ismissing(s.sdest)
            @test !occursin("NaN", sprint(show, s))
        end

        incomparable = deepcopy(default)
        incomparable.result.diagnostics[:loglik_comparable_across_routes] = false
        stats = summary(incomparable)
        @test stats.loglikelihood === loglikelihood(default)
        @test ismissing(stats.aic) && ismissing(stats.bic)

        mv = hsquared(@hs(cbind(y, z) ~ 1 + animal(1 | id, pedigree = ped)), dat)
        s = summary(mv)
        @test s.target == "multivariate"
        @test s.nobs == nobs(mv)
        @test ismissing(s.sdest)
        @test ismissing(s.dof_residual)
        @test s.converged ? s.loglikelihood === loglikelihood(mv) : ismissing(s.loglikelihood)
        @test occursin("method: REML", sprint(show, s))
    end
end
