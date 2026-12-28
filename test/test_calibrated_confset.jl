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
