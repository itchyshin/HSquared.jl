using Test, LinearAlgebra, HSquared

@testset "Exact constrained pedigree REML" begin
    f = HSquared.pedigree_h2_fixture()
    grid = [0., .55, 1.]
    ci = calibrated_confset(f.y, f.X, f.A; grid, nsim=9)
    @test ci.experimental
    @test ci.target == :heritability
    @test ci.fit_status == :ok
    @test ci.estimate ≈ .67897784 atol=1e-6
    @test ci.tests[1].null.va == 0
    @test ci.tests[3].null.ve == 0

    for (i, expected) in enumerate(grid)
        point = ci.tests[i].null
        covariance = Symmetric(point.va * f.A + point.ve * I)
        L = cholesky(covariance).L
        wx, wy = L \ f.X, L \ f.y
        decomp = qr(wx)
        residual = wy - wx * (decomp \ wy)
        df = length(wy) - size(wx, 2)
        direct = -sum(log, diag(L)) - sum(log ∘ abs, diag(decomp.R)) -
                 (sum(abs2, residual) + df * log(2pi))/2
        @test point.loglik ≈ direct atol=1e-9
        @test point.h2 == expected
    end

    panels = [copy(t.Y_boot) for t in ci.tests]
    panels[2][:, 1] .= NaN
    replay = calibrated_confset(f.y, f.X, f.A; grid, nsim=9, draws=panels)
    @test replay.tests[2].failures == 1
    @test replay.tests[2].p_upper - replay.tests[2].p_lower ≈ .1
    @test replay.tests[1].refits == ci.tests[1].refits
end

@testset "Unavailable pedigree heritability" begin
    f = HSquared.pedigree_h2_fixture()
    call(y, A) = calibrated_confset(y, f.X, A; grid=[0., 1.], nsim=3)
    flat = call(f.y, Matrix{Float64}(I, length(f.y), length(f.y)))
    @test flat.fit_status == :unidentified_ratio
    @test isnan(flat.estimate)
    @test all(==(:unresolved), flat.decisions)
    @test call(f.X * [3., 2.], f.A).fit_status == :zero_total_variance

    singular = copy(f.A)
    singular[:, 12] .= singular[:, 11]
    singular[12, :] .= singular[11, :]
    boundary = call(f.y, singular)
    @test boundary.fit_status == :ok
    @test boundary.tests[2].status == :singular_covariance
    @test boundary.decisions[2] == :unresolved
    @test boundary.tests[2].B == 0
    @test_throws ArgumentError calibrated_confset(f.y, f.X, f.A; grid=[0., 0.])
    @test_throws ArgumentError calibrated_confset(f.y, f.X, f.A; nsim=0)
    @test_throws ArgumentError calibrated_confset(f.y, f.X, f.A; draws=[])
end

@testset "Exact additive variance profile" begin
    f = HSquared.pedigree_h2_fixture()
    residual = f.y - f.X * (f.X \ f.y)
    outer = 2sum(abs2,residual)/eigmin(Symmetric(f.A))
    grid = [0., .3, outer]
    result = calibrated_confset(f.y, f.X, f.A; grid, target=:additive_variance, nsim=5)
    @test result.target == :additive_variance
    @test result.upper_tail_unresolved
    @test result.status == :unresolved_upper_tail
    @test result.estimate == result.fit.va
    @test result.tests[1].null.ve ≈ sum(abs2,residual)/(length(f.y)-size(f.X,2))
    @test result.tests[3].null.ve == 0
    @test [point.null.va for point in result.tests] == grid

    function direct(ve, va)
        L = cholesky(Symmetric(va*f.A + ve*I)).L
        wx, wy = L \ f.X, L \ f.y
        decomp = qr(wx)
        residual = wy - wx * (decomp \ wy)
        df = length(wy) - size(wx,2)
        sum(log, diag(L)) + sum(log ∘ abs, diag(decomp.R)) +
            (sum(abs2,residual) + df*log(2pi))/2
    end
    for (i, va) in enumerate(grid)
        null = result.tests[i].null
        oracle = HSquared.Optim.optimize(ve -> direct(ve, va), 1e-12, 2sum(abs2,residual),
                                        HSquared.Optim.Brent())
        reference = min(HSquared.Optim.minimum(oracle), va>0 ? direct(0.,va) : Inf)
        @test -null.loglik ≈ reference atol=1e-9
        @test -null.loglik ≈ direct(null.ve,va) atol=1e-9
    end
    @test_throws ArgumentError calibrated_confset(f.y,f.X,f.A;target=:additive_variance)
end

@testset "Calibrated correlation on four pairs with a known REML solution" begin
    # On the space orthogonal to the intercept, K has three eigenvalues
    # of 2 for pair means and four of 0 for pair differences.
    a = repeat([-1., -1., 1., 1.], inner=2)
    b = repeat([-1., 1., -1., 1.], inner=2)
    e = repeat([-.5, .5], 4)
    Y = hcat(a + e, .5 .* a + b + a .* e)
    X = ones(8, 1)
    K = kron(Matrix{Float64}(I, 4, 4), ones(2, 2))
    # Half the difference of the two empirical contrast covariances.
    P = [13. 8.; 8. 17.] / 12
    rho = P[1, 2] / sqrt(P[1, 1] * P[2, 2])
    grid = [-1., rho, 1.]
    draws = [hcat(vec(Y), vec(Y)) for _ in grid]
    result = calibrated_correlation_set(Y, X, K; grid, nsim=2, draws)
    @test result.experimental
    @test result.fit_status == :ok
    @test result.estimate ≈ rho atol=1e-6
    @test abs(result.tests[2].lr) < 1e-7
    @test result.tests[2].status == :retain
    @test result.tests[2].failed == 0

    # Zero structured variance in the first trait leaves no correlation.
    zero_fit = calibrated_correlation_set(hcat(e, b + a .* e), X, K; grid, nsim=2)
    @test zero_fit.fit_status == :undefined_target
    @test isnan(zero_fit.estimate)
    @test all(t -> t.skipped == 2, zero_fit.tests)
end
