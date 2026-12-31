# Standalone: julia --project=. test/test_w39_issue_523_pedigree_h2_intervals.jl
using HSquared
using LinearAlgebra
using Random
using Test

# Independent GLS in observation space. Keep the two determinant terms separate
# from the residual contrast calculation in the package.
function _issue523_dense(y, X, A, h)
    R = cholesky(Symmetric(h * A + (1 - h) * I))
    M = cholesky(Symmetric(X' * (R \ X)))
    beta = M \ (X' * (R \ y))
    r = y - X * beta
    df = length(y) - size(X, 2)
    total = dot(r, R \ r) / df
    ll = -(logdet(R) + logdet(M) + df * (1 + log(2π * total))) / 2
    return (; loglik = ll, beta, total)
end

@testset "#523 pedigree REML" begin
    f = HSquared.pedigree_h2_fixture()
    y, X, A = f.y, f.X, f.A
    profile = HSquared.pedigree_h2_profile
    fit = profile(y, X, A)
    @test fit.status == :ok
    @test 0 < fit.h2 < 1
    ref = _issue523_dense(y, X, A, fit.h2)
    for h in (0.0, 0.5, fit.h2, 1.0)
        p = profile(y, X, A, h)
        d = _issue523_dense(y, X, A, h)
        @test p.status == :ok && p.h2 == h
        @test p.beta ≈ d.beta
        @test p.total ≈ d.total
        @test p.va == h * p.total && p.ve == (1 - h) * p.total
        @test p.loglik - fit.loglik ≈ d.loglik - ref.loglik atol=1e-6
        @test p.loglik <= fit.loglik + 1e-9
    end
    @test profile(1e-7 .* y, X, A).h2 ≈ fit.h2 atol=1e-8
    u = HSquared.pedigree_h2_fixture(; unrelated = true)
    @test u.A == I
    @test profile(u.y, u.X, u.A).status == :unidentified_ratio
    @test profile(y, X, 0.5I + 0.5ones(size(A)), 0.5).status == :unidentified_ratio
    @test profile(X * [2.1, -0.4], X, A).status == :zero_total_variance
    S = copy(A)
    S[end, :] .= S[1, :]
    S[:, end] .= S[:, 1]
    @test profile(y, X, S, 1).status == :singular_covariance
    @test profile(y, X, S, 0).status == :ok
    @test profile(y, X, S, 0.5).status == :ok
    @test_throws ArgumentError profile(y, X, A - 3I)
    @test_throws ArgumentError profile(y, X, A + triu(A, 1))
    @test_throws ArgumentError profile(y, X, A, 1.001)
    @test_throws ArgumentError profile(y, hcat(X, X), A)
    @test_throws DimensionMismatch profile(y[2:end], X, A)
end

@testset "#523 constrained bootstrap and paired refits" begin
    (; y, X, A) = HSquared.pedigree_h2_fixture()
    boot = HSquared.pedigree_h2_bootstrap
    h = 0.5
    p = boot(y, X, A, h; seed = 523, B = 19)
    @test p.status == :ok && p.failures == 0
    @test p.observed ≈ 2 * (p.fit.loglik - p.null.loglik)
    d = _issue523_dense(y, X, A, h)
    Z = randn(MersenneTwister(523), length(y), 19)
    @test p.Y_boot ≈ X * d.beta .+ sqrt(d.total) .* (cholesky(h * A + (1 - h) * I).L * Z)
    @test boot(y, X, A, h; rng = MersenneTwister(523), B = 19).Y_boot == p.Y_boot
    replay = boot(y, X, A, h; Y_boot = p.Y_boot)
    @test replay.refits == p.refits
    @test replay.p_value == p.p_value
    for (r, col) in zip(p.refits, eachcol(p.Y_boot))
        @test r.retries == 0 && r.null_status == r.full_status == :ok
        @test r.null_loglik ≈ _issue523_dense(col, X, A, h).loglik atol=1e-6
        @test r.full_loglik ≈ _issue523_dense(col, X, A, r.h2).loglik atol=1e-6
        @test r.statistic >= 0
    end
    bad = hcat(y, zeros(length(y)), fill(NaN, length(y)))
    failed = boot(y, X, A, h; Y_boot = bad, alpha = 0.5)
    @test failed.refits[2].status == :zero_total_variance
    @test failed.refits[3].status == :nonfinite_response
    @test failed.refits[2].retries == 0
    @test failed.failures == 2 && failed.exceedances == 1
    @test ismissing(failed.p_value) && failed.decision == :unresolved
    @test (failed.p_lower, failed.p_upper) == (0.5, 1.0)
    @test boot(y, X, A, h; Y_boot = bad).decision == :accept
    @test_throws DimensionMismatch boot(y, X, A, h; Y_boot = bad', B = 3)
    @test_throws ArgumentError boot(y, X, A, h; B = 0)
    @test_throws ArgumentError boot(y, X, A, h; seed = 1, Y_boot = bad)
    @test_throws ArgumentError boot(y, X, A, h; B = 2, seed = 1, rng = MersenneTwister(1))
    @test_throws DimensionMismatch boot(y, X, A, h; B = 2, Y_boot = bad)

    tail = HSquared._ph2_tail
    ties = tail(2.0, [2.0 - 1e-9, 2.0, 2.0 - 2e-8, 3.0], 0.05)
    @test ties.exceedances == 3 && ties.p_value == 4/5
    @test tail(1.0, zeros(19), 0.05).p_value == 1/20
    @test tail(1.0, zeros(19), 0.05).decision == :reject
    @test tail(1.0, [zeros(18); NaN], 0.05).decision == :unresolved
    @test tail(1.0, [zeros(18); NaN], 0.1).decision == :reject
    @test tail(1.0, fill(NaN, 19), 0.05).decision == :unresolved
end

@testset "#523 test inversion" begin
    invert = HSquared.pedigree_h2_invert
    states = [:accept, :accept, :reject, :accept, :unresolved, :unresolved,
              :accept, :reject, :unresolved]
    s = invert(0:0.125:1, states)
    @test s.components == [(0.0, 0.125), (0.375, 0.375), (0.75, 0.75)]
    @test s.unresolved == [(0.5, 0.625), (1.0, 1.0)]
    @test s.total_length == 0.125 && s.status == :unresolved
    @test isempty(invert([0, 1], [:reject, :reject]).components)
    @test_throws ArgumentError invert([0, 0], [:accept, :reject])
    @test_throws ArgumentError invert([1, 0], [:accept, :reject])
    @test_throws DimensionMismatch invert([0, 1], [:accept])
end

@testset "#523 four intervals" begin
    (; y, X, A) = HSquared.pedigree_h2_fixture()
    intervals = HSquared.pedigree_h2_intervals
    grid = 0:0.1:1
    ci = intervals(y, X, A; seed = 410, B = 41, grid)
    @test ci.status == :ok && ci.level == 0.95
    @test ci.fit.h2 ≈ 0.67897784 atol=1e-6
    for m in (ci.wald, ci.percentile)
        @test m.status == :ok && 0 <= m.lower <= m.upper <= 1
    end
    @test ci.wald.lower < ci.fit.h2 < ci.wald.upper
    @test ci.wald.se ≈ 0.54650345 atol=1e-6
    @test ci.percentile.failures == 0
    estimates = sort(ci.percentile.estimates)
    @test ci.percentile.lower ≈ estimates[2] atol=1e-14
    @test ci.percentile.upper ≈ estimates[40] atol=1e-14
    @test ci.ordinary.cutoffs[1] ≈ 2.70554345 atol=1e-6
    @test ci.ordinary.cutoffs[end] == ci.ordinary.cutoffs[1]
    @test ci.ordinary.cutoffs[2] ≈ 3.84145882 atol=1e-6
    for m in (ci.ordinary, ci.calibrated)
        @test m.status == :ok && isempty(m.unresolved)
        @test !isempty(m.components) && all(x -> 0 <= x[1] <= x[2] <= 1, m.components)
        @test m.grid == grid && 0 <= m.total_length <= 1
    end
    @test all(t -> t.failures == 0 && 0 < t.p_value <= 1, ci.calibrated.tests)
    @test ci.calibrated.tests[1].null.va == ci.calibrated.tests[end].null.ve == 0
    Y = (; percentile = copy(ci.percentile.Y_boot),
         calibrated = [copy(t.Y_boot) for t in ci.calibrated.tests])
    @test intervals(y, X, A; grid, Y_boot = Y) == ci
    Y.percentile[:, 1] .= 0
    Y.calibrated[3] .= 0
    partial = intervals(y, X, A; grid, Y_boot = Y)
    @test partial.status == :partial
    @test partial.percentile.failures == 1 && isnan(partial.percentile.lower)
    @test partial.percentile.statuses[1] == :zero_total_variance
    @test partial.calibrated.unresolved == [(0.2, 0.2)]
    @test partial.calibrated.tests[3].failures == 41
    @test partial.ordinary == ci.ordinary

    # Responses along the smallest/largest residual eigenvectors force exact faces.
    K = (qr(X).Q * Matrix{Float64}(I, 12, 12))[:, 3:end]
    U = K * eigen(Symmetric(K' * A * K)).vectors
    for (j, h) in ((1, 0.0), (10, 1.0))
        b = intervals(U[:, j], X, A; grid = [0, 1], B = 19, seed = 7)
        @test b.fit.h2 == h && b.wald.status == :boundary
        @test b.calibrated.tests[1 + Int(h)].p_value == 1
    end
    unknown = intervals(y, X, Matrix(I, 12, 12); B = 3)
    @test unknown.status == :unidentified_ratio
    @test isempty(unknown.ordinary.components) && unknown.calibrated.unresolved == [(0.0, 1.0)]
    @test unknown.wald.status == unknown.percentile.status == :unidentified_ratio
    S = copy(A)
    S[end, :] .= S[1, :]
    S[:, end] .= S[:, 1]
    s = intervals(y, X, S; grid = [0, 1], B = 19, seed = 2)
    @test s.calibrated.tests[end].status == :singular_covariance
    @test s.ordinary.unresolved == s.calibrated.unresolved == [(1.0, 1.0)]
end
