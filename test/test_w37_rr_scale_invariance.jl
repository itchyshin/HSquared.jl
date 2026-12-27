# hsquared #299. Run with julia --project=. test/test_w37_rr_scale_invariance.jl
using HSquared
using LinearAlgebra
using Test

@testset "Random-regression REML in response units (#299)" begin
    grid = collect(range(-1.0, 1.0; length = 9))
    @testset "Balanced Legendre design, k = $k" for k in (2, 3)
        # Eight unrelated animals observed at the same four times. The three
        # contrasts have zero means and mutually orthogonal columns.
        a = repeat([-1, 1], 4)
        b = repeat([-1, -1, 1, 1], 2)
        c = repeat([-1, 1], inner = 4)
        B = hcat(a, 0.35a + 0.65b, 0.2b + 0.55c)[:, 1:k]
        q = size(B, 1)
        F = legendre_design([-1.0, -1/3, 1/3, 1.0], k)
        m = size(F, 1)
        beta = [3.0, -0.4, 0.2][1:k]
        e = 0.1 .* [1, -3, 3, -1]  # orthogonal to every column of F
        y = vec(F * (B' .+ beta) .+ e)
        X = repeat(F, q, 1)
        Ainv = Matrix{Float64}(I, q, q)
        Z = kron(Ainv, ones(m, 1))
        ids = string.(1:q)
        fit(y; kwargs...) = fit_random_regression_reml(y, X, X, Z, Ainv; ids, kwargs...)

        # Exact interior REML solution. Within-animal residual contrasts
        # estimate sigma_e2. The sample covariance of animal least-squares
        # coefficients includes sigma_e2 * inv(F'F) from measurement error.
        residual = dot(e, e) / (m - k)
        K = B' * B / (q - 1) - residual * inv(F' * F)
        @test isposdef(K)
        ref = fit(y)
        vc = ref.variance_components
        @test ref.converged
        @test vc.K_g ≈ K rtol = 5e-4
        @test vc.sigma_e2 ≈ residual rtol = 5e-4
        @test ref.beta ≈ beta atol = 1e-10
        # At the optimum the residual quadratic form equals n - p.
        V = F * K * F' + residual * I
        optimum = -0.5 * ((m * q - k) * (log(2π) + 1) +
                          q * logdet(V) + logdet(q * F' * (V \ F)))
        @test ref.loglik ≈ optimum atol = 1e-6

        @testset "Response multiplier $s" for s in (5000.0, 1e-4)
            raw = fit(y .* s)
            Kg, ve = raw.variance_components
            @test raw.converged
            @test raw.basis.ncoef == k
            @test raw.random_coefficients.ids == ids
            @test Kg[1, 2] / s^2 ≈ K[1, 2] rtol = 5e-4
            @test Kg / s^2 ≈ vc.K_g rtol = 1e-7
            @test ve / s^2 ≈ vc.sigma_e2 rtol = 1e-7
            @test raw.beta / s ≈ ref.beta rtol = 1e-9
            @test raw.random_coefficients.values / s ≈ ref.random_coefficients.values rtol = 1e-7
            @test raw.loglik + (length(y) - size(X, 2)) * log(s) ≈ ref.loglik atol = 1e-9
            @test rr_genetic_covariance_surface(Kg, grid).values / s^2 ≈
                  rr_genetic_covariance_surface(vc.K_g, grid).values rtol = 1e-7
            @test rr_genetic_correlation_surface(Kg, grid).values ≈
                  rr_genetic_correlation_surface(vc.K_g, grid).values rtol = 1e-7
            @test rr_heritability(Kg, ve, grid).values ≈
                  rr_heritability(vc.K_g, vc.sigma_e2, grid).values rtol = 1e-7
        end

        # Stop before optimization can hide a starting value in the wrong units.
        start = (K_g = K, sigma_e2 = 2residual)
        s = 5000.0
        scaled = (K_g = K .* s^2, sigma_e2 = start.sigma_e2 * s^2)
        early = fit(y; initial = start, iterations = 1)
        large = fit(y .* s; initial = scaled, iterations = 1)
        @test large.variance_components.K_g / s^2 ≈ early.variance_components.K_g
        @test large.variance_components.sigma_e2 / s^2 ≈ early.variance_components.sigma_e2
    end

    @testset "Zero spread and small samples" begin
        # With an intercept a constant response has no interior variance
        # optimum. Check only that the first step stays finite.
        X = ones(3, 1)
        Phi = legendre_design([-1.0, 0.0, 1.0], 2)
        Ainv = ones(1, 1)
        Z = ones(3, 1)
        # The rounded mean of three 0.1s can differ from 0.1.
        flat = fit_random_regression_reml(fill(0.1, 3), X, Phi, Z, Ainv; iterations = 1)
        zero_fit = fit_random_regression_reml(zeros(3), X, Phi, Z, Ainv; iterations = 1)
        @test isfinite(flat.loglik)
        @test flat.loglik ≈ zero_fit.loglik
        @test flat.beta ≈ [0.1]
        @test all(isfinite, flat.random_coefficients.values)
        single = fit_random_regression_reml(
            [1.0], zeros(1, 0), Phi[1:1, :], Z[1:1, :], Ainv; iterations = 1)
        @test isfinite(single.loglik)
        @test isempty(single.beta)
        @test_throws ArgumentError fit_random_regression_reml(
            [1.0], ones(1, 1), Phi[1:1, :], Z[1:1, :], Ainv)
    end
end
