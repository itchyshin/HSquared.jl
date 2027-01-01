# Run standalone with julia --project=. test/test_w64_nbinom.jl.
# comparator/test-w64-nbinom.R generates and independently checks the targets.
module Wave64NB2
using Test, LinearAlgebra, SparseArrays
import HSquared as H

# Direct high-precision PMF via the rising factorial, independent of log-gamma
# differences. Only used for small integer counts.
function reference(y, η, θ)
    μ, t = exp(big(η)), big(θ)
    ll = -t * log1p(μ / t)
    for k in 1:y
        ll += log((t + (k - 1)) * μ / (k * (t + μ)))
    end
    return Float64.((ll, (y - μ) * t / (t + μ), t * μ * (t + y) / (t + μ)^2))
end

function panel()
    y = [0,2,1,0,1, 9,4,3,15,11,4,8, 3,0,2,9,4,11, 12,3,17,8,32,22,
         0,0,2,2,1, 9,15,1,4,7,14,8, 1,3,0,1,2,6, 4,6,8,17,5,20]
    id = reduce(vcat, [fill(i, n) for (i, n) in enumerate((5,7,6,6,5,7,6,6))])
    X = hcat(ones(length(y)), repeat([-1, 0, 1, -0.5, 0.5], 10)[1:length(y)])
    Z = sparse(1:length(y), id, 1.0, length(y), 8)
    return y, X, Z
end

function targets()
    rows = readlines(joinpath(@__DIR__, "fixtures", "w64_nbinom.csv"))
    @test first(rows) == "case,theta,sigma_a2,loglik,intercept,slope,u1,u2,u3,u4,u5,u6,u7,u8"
    return Dict(first(r) => parse.(Float64, r[2:end]) for r in split.(rows[2:end], ','))
end

@testset "Wave 64 NB2 log-link parity" begin
    @testset "log probability, score and observed curvature" begin
        for (y, η, θ) in ((0, 1.0, 1e308), (4, log(2.0), 1e18), (10, 0.0, 1e12),
                          (1, 800.0, 3.0), (0, 720.0, 1e-6), (7, -800.0, 0.4),
                          (2, 1000.0, exp(250.0)),
                          (2, 400.0, 1e100), (8, -410.0, 1e-200),
                          (3, 0.1, 0.25), (64, log(64.0), 64.0))
            f = H.NegativeBinomialResponse(θ)
            ll, s, w = reference(y, η, θ)
            @test H._fam_loglik(f, y, η) ≈ ll rtol=2e-13 atol=1e-13
            @test H._fam_score(f, y, η) ≈ s rtol=2e-13 atol=1e-13
            @test H._fam_weight(f, y, η) ≈ w rtol=2e-13
        end
        # Cross the Stirling and small-deviance switches from both sides.
        for y in (15, 16), θ in (0.125, 15.99, 16.0, 1e18), d in (-0.50001, -0.5, 0.0, 0.5, 0.50001)
            η = log(y) + d
            f = H.NegativeBinomialResponse(θ)
            ll, s, w = reference(y, η, θ)
            @test H._fam_loglik(f, y, η) ≈ ll atol=1e-12
            @test H._fam_score(f, y, η) ≈ s atol=1e-12
            @test H._fam_weight(f, y, η) ≈ w rtol=1e-12
        end
        # R 4.6.2 dnbinom(c(1e9, 1e9+12345), size=theta, mu=1e9, log=TRUE).
        # Even a large size can give strong overdispersion when the mean is larger.
        for (θ, at_mean, nearby) in ((1e8, -12.479519088917973, -12.486458046701985),
                                     (1e15, -11.28057195178590, -11.35677724695833))
            f = H.NegativeBinomialResponse(θ)
            @test H._fam_loglik(f, 1e9, log(1e9)) ≈ at_mean atol=1e-10
            @test H._fam_loglik(f, 1e9 + 12345, log(1e9)) ≈ nearby atol=1e-10
        end
    end

    y, X, Z = panel()
    expected = targets()
    I8 = sparse(1.0I, 8, 8)
    Ainv = kron(I8[1:4, 1:4], sparse(inv([1.0 0.5; 0.5 1.0])))
    @testset "joint Laplace integral with repeated records and full siblings" begin
        for label in ("siblings", "large_size")
            row = expected[label]
            f = H.NegativeBinomialResponse(row[1])
            result = H.laplace_marginal_loglik(y, X, Z, Ainv, row[2], f)
            @test result.converged
            @test result.loglik ≈ row[3] atol=1e-8
            @test result.beta ≈ row[4:5] atol=1e-8
            @test result.u ≈ row[6:end] atol=1e-8
            # Integrating over the fixed effects adds a change-of-units term.
            scaled = H.laplace_marginal_loglik(y, X * Diagonal([1, 3]), Matrix(Z),
                                               Matrix(Ainv), row[2], f)
            @test scaled.converged
            @test scaled.loglik ≈ result.loglik - log(3) atol=1e-9
            @test scaled.beta .* [1, 3] ≈ result.beta atol=1e-9
            @test scaled.u ≈ result.u atol=1e-9
        end
        row = expected["large_size"]
        poisson = H.laplace_marginal_loglik(y, X, Z, Ainv, row[2], H.PoissonResponse())
        @test poisson.converged
        @test poisson.loglik ≈ row[3] atol=1e-8
        @test poisson.beta ≈ row[4:5] atol=1e-8
        @test poisson.u ≈ row[6:end] atol=1e-8
    end

    @testset "glmmTMB REML fit and bridge payload" begin
        row = expected["glmmTMB"]
        ids = ["animal-$i" for i in 1:8]
        fit = H.fit_laplace_reml(y, X, Z, I8; family=:nbinom, marginal=:LA, ids=ids)
        @test fit.converged && !fit.boundary
        payload = H.nongaussian_result_payload(fit)
        @test payload.converged
        @test payload.family == "nbinom" && payload.method == "laplace"
        @test isnothing(payload.n_trials) && isnothing(payload.dispersion)
        @test !hasproperty(payload, :heritability)
        @test payload.variance_components.theta ≈ row[1] atol=3e-4
        @test payload.variance_components.sigma_a2 ≈ row[2] atol=3e-4
        @test payload.loglik ≈ row[3] atol=1e-7
        @test payload.fixed_effects ≈ row[4:5] atol=5e-5
        @test payload.breeding_values.ids == ids
        @test payload.breeding_values.values ≈ row[6:end] atol=1e-4
        @test_throws ArgumentError H.fit_laplace_reml(y, X, Z, I8; family=:nbinom, marginal=:VA)
        for bad in (Inf, NaN, 0.0, -1.0)
            @test_throws ArgumentError H.fit_laplace_reml(y, X, Z, I8; family=:nbinom, theta_init=bad)
            @test_throws ArgumentError H.fit_laplace_reml(y, X, Z, I8; family=:nbinom,
                                                         initial=(sigma_a2=bad,))
        end
    end

    @testset "a better point towards the Poisson limit rules out convergence" begin
        # Identical repeats within each animal give no evidence of overdispersion.
        counts = repeat([1, 4, 2, 8, 1, 3, 7, 15], inner=3)
        intercept = ones(length(counts), 1)
        design = kron(I8, ones(3, 1))
        start = 1e6
        fit = H.fit_laplace_reml(counts, intercept, design, I8; family=:nbinom, theta_init=start)
        endpoint = H.laplace_marginal_loglik(counts, intercept, design, I8,
            fit.variance_components.sigma_a2, H.NegativeBinomialResponse(start * exp(8)))
        @test endpoint.converged
        @test isfinite(fit.marginal_loglik)
        @test !fit.converged || fit.boundary
        @test !H.nongaussian_result_payload(fit).converged
        @test endpoint.loglik >= fit.marginal_loglik - 1e-10
    end
end
end
