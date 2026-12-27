using HSquared, LinearAlgebra, SparseArrays, Test

# m pairs per zygosity, with a separate fixed mean for each group. In the
# orthonormal MZ sum/difference and DZ sum/difference coordinates REML is four
# independent sums of squares. This reference needs neither an MME nor a fit.
function _twins426(m, truth, tilt)
    n = 4m
    X = [ones(2m) zeros(2m); zeros(2m) ones(2m)]
    a = 1 + 1e-6
    block(r) = sparse([a -r; -r a] / (a^2 - r^2))
    Q = kron(sparse(1.0I, m, m), block(1.0))
    Q = blockdiag(Q, kron(sparse(1.0I, m, m), block(0.5)))
    Z = sparse(1:n, repeat(1:2m, inner = 2), 1.0, n, 2m)
    effects = [(sparse(1.0I, n, n), Q), (Z, sparse(1.0I, 2m, 2m))]
    # Optional third effect is shared only by MZ pairs.
    if length(truth) == 4
        push!(effects, (Z[:, 1:m], sparse(1.0I, m, m)))
    end
    kernels = [a+1 2 2 1; a-1 0 0 1; a+0.5 2 0 1; a-0.5 0 0 1]
    B = length(truth) == 4 ? kernels : kernels[:, [1, 2, 4]]
    v = B * truth
    df = [m-1, m, m-1, m]
    # The score at truth is B' * tilt * m / 2. Choose zero on free
    # coordinates and nonpositive on each constrained coordinate.
    ss = df .* v .+ (m .* tilt) .* v.^2
    y = zeros(n)
    for (g, j) in enumerate((1, 3)), i in 1:m
        s = (-1)^i * sqrt(ss[j] / m)
        d = sqrt(ss[j+1] / m)
        k = 2m * (g-1) + 2i
        y[k-1] = (s + d) / sqrt(2)
        y[k] = (s - d) / sqrt(2)
    end
    ll = -0.5 * (sum(df) * log(2pi) + 2log(2m) + sum(df .* log.(v) .+ ss ./ v))
    return y, X, effects, ll
end

@testset "Sparse multi-effect REML at a variance boundary (#426)" begin
    function checkfit(data, truth; scale = 1.0, initial = nothing)
        y, X, effects, ll = data
        fit = fit_multi_effect(scale .* y, X, effects; initial = initial, method = :auto)
        vc = fit.variance_components
        est = [vc.sigmas; vc.sigma_e2] ./ scale^2
        @test fit.converged && fit.status == "converged"
        @test fit.boundary == iszero.(truth[1:end-1])
        @test all(>(0), est)
        @test all(isapprox.(est, truth; rtol = 2e-6, atol = 1e-10))
        @test fit.loglik + (length(y)-2) * log(scale) ≈ ll atol = 2e-6
        return fit
    end

    ae = [0.012, 0.0, 0.006]
    data = _twins426(16, ae, [2, -2, -4, 4])
    @testset "ACE, scale $scale" for scale in (1.0, 100.0, 0.01)
        checkfit(data, ae; scale = scale)
    end
    @testset "Likelihood along the path to C = 0" begin
        y, X, effects, ll = data
        initial = [0.005, 0.0001, 0.01]
        best = first(sparse_multi_reml_loglik(y, X, effects, initial[1:2], initial[3]))
        final = checkfit(data, ae; initial = initial)
        for j in 1:final.iterations
            fit = fit_sparse_multi_effect_aireml(y, X, effects; initial = initial, iterations = j)
            @test fit.loglik >= best - 1e-8
            @test fit.converged == (j == final.iterations)
            best = max(best, fit.loglik)
        end
        @test best ≈ ll atol = 2e-6
    end
    @testset "C exceeds the streamed trace budget" begin
        large = _twins426(258, ae, [2, -2, -4, 4])
        checkfit(large, ae)
        checkfit(large, ae; initial = [0.5, 1e-16, 0.25])
        checkfit(_twins426(258, ae, zeros(4)), ae)
    end
    @testset "Interior and release from a tiny start" begin
        for truth in ([0.012, 0.004, 0.006], [0.012, 0.004, 0.002, 0.006])
            checkfit(_twins426(16, truth, zeros(4)), truth; initial = :auto)
        end
        ace = [0.012, 0.004, 0.006]
        checkfit(_twins426(258, ace, zeros(4)), ace; initial = [0.012, 1e-16, 0.006])
    end
    @testset "Two pinned components" begin
        truth = [0.012, 0.0, 0.0, 0.006]
        checkfit(_twins426(16, truth, [-1, -5, -1, 7]), truth)
    end
end
