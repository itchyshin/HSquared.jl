using Test
using LinearAlgebra
using SparseArrays
using HSquared

@testset "Known sampling variances (#263)" begin
    @testset "Equal variances have a closed-form solution" begin
        y = [2., 4., 6., 8., 10.]
        for method in (:ML, :REML)
            df = method == :ML ? 5 : 4
            fit = HSquared.fit_meta(y, HSquared.meta_V(fill(0.5, 5)); method)
            @test fit.method == method
            @test fit.converged && !fit.boundary
            @test fit.beta ≈ [6.0]
            @test fit.tau2 ≈ 40 / df - 0.5
            @test fit.tau2_se ≈ sqrt(2 / df) * 40 / df
            @test fit.vcov[1, 1] ≈ 40 / (5df)
            @test fit.loglik ≈ -df/2 * (log(2π * 40/df) + 1)
            @test fit.I2 ≈ 100 * (1 - 0.5df/40)
            @test fit.QE ≈ 80
            @test fit.blup ≈ (y .- 6) .* (1 - 0.5df/40)
        end
    end

    @testset "A local maximum at zero can lose to an interior maximum" begin
        y = [0., 0., -4., 4.]
        v = [0.01, 0.01, 1., 1.]
        for method in (:ML, :REML)
            fit = HSquared.fit_meta(y, HSquared.meta_V(v); method)
            function objective(t)
                w = 1 ./ (v .+ t)
                adj = method == :REML ? log(sum(w) / (4 * 2π)) : 0.0
                return -(4log(2π) - sum(log, w) + sum(w .* y.^2) + adj)/2
            end
            @test objective(1e-6) < objective(0) < objective(1) < fit.loglik
            @test fit.tau2 > 1
            @test fit.loglik ≈ objective(fit.tau2)
            @test abs(objective(fit.tau2 + 1e-4) - objective(fit.tau2 - 1e-4)) < 1e-10
        end
    end
end

@testset "metafor 5.2-1 reference fits (#263)" begin
    rows = split.(readlines(joinpath(@__DIR__, "fixtures", "w68_meta.csv"))[2:end], ',')
    function values_for(model, method, name)
        r = filter(x -> x[1:3] == [model, string(method), name], rows)
        @test !isempty(r) && parse.(Int, getindex.(r, 4)) == 1:length(r)
        return parse.(Float64, last.(r))
    end
    data(key) = values_for("data", "both", key)
    y, v = data("yi"), data("vi")
    X = hcat(ones(length(y)), data("x"))
    group = Int.(data("group"))
    q = maximum(group)
    Z = sparse(1:length(y), group, 1., length(y), q)
    A = only(data("rho")) .^ abs.((1:q) .- (1:q)')
    obs = eachindex(y)
    S = sqrt.(v * v') .* only(data("sampling_rho")) .^ abs.(obs .- obs')

    for method in (:REML, :ML), model in ("uni", "mv", "correlated")
        @testset "$model, $method" begin
            ref(key) = values_for(model, method, key)
            V = HSquared.meta_V(; V = model == "correlated" ? S : v)
            fit = model == "uni" ? HSquared.fit_meta(y, V; X, method) :
                                  HSquared.fit_meta(y, V; X, Z, A, method)
            @test fit.converged && !fit.boundary && fit.method == method
            @test fit.beta ≈ ref("beta") atol = 1e-8
            @test vec(fit.vcov) ≈ ref("vcov") atol = 1e-8
            @test fit.ci_lower ≈ ref("ci_lb") atol = 2e-8
            @test fit.ci_upper ≈ ref("ci_ub") atol = 2e-8
            @test fit.blup ≈ ref("blup") atol = 2e-8
            @test fit.loglik ≈ only(ref("loglik")) atol = 1e-10
            @test fit.tau2 ≈ only(ref("tau2")) atol = 1e-8
            @test fit.QE ≈ only(ref("QE")) atol = 1e-10
            @test fit.QEp ≈ only(ref("QEp")) rtol = 1e-10
            @test fit.pvalue ≈ ref("pvalue") atol = 2e-8
            @test fit.tau2_ci.lower < fit.tau2 < fit.tau2_ci.upper
            @test fit.fitted ≈ X * fit.beta + (model == "uni" ? fit.blup : Z * fit.blup)
            @test fit.residuals ≈ y - fit.fitted
            if model == "uni"
                @test fit.tau2_se ≈ only(ref("tau2_se")) atol = 1e-9
                @test fit.I2 ≈ only(ref("I2")) atol = 1e-8
            else
                spec = animal_model_spec(y, X, Z, sparse(inv(A)); method)
                via_spec = HSquared.fit_meta(spec, V)
                @test via_spec.method == method
                for field in (:beta, :vcov, :blup, :loglik, :tau2, :tau2_se, :QE, :I2)
                    @test getproperty(via_spec, field) ≈ getproperty(fit, field) rtol = 1e-9
                end
            end
        end
    end
end

@testset "Numerical regressions (#263)" begin
    @testset "A high precision study has near-unit leverage" begin
        V = HSquared.meta_V([1e-20, 1.0, 1.0])
        boundary = HSquared.fit_meta(zeros(3), V)
        @test boundary.tau2_se ≈ sqrt(2 / 10)
        extreme = HSquared.fit_meta(zeros(3), HSquared.meta_V([1e-200, 1., 1.]))
        @test extreme.tau2_se ≈ boundary.tau2_se
        @test boundary.boundary && boundary.tau2_ci === nothing
        @test boundary.QE == 0 && boundary.QEp == 1
        @test boundary.I2 == 0 && boundary.H2 == 1
        @test iszero(boundary.blup)
        interior = HSquared.fit_meta([0., 1., 2.], V)
        @test interior.tau2 > 0
        @test interior.H2 ≈ 1 + 2interior.tau2
        @test interior.I2 ≈ 100 * (1 - inv(interior.H2))
    end

    @testset "Distinct interior peaks and a stationary inflection" begin
        for method in (:ML, :REML)
            fit = HSquared.fit_meta([-0.032, 0.032, -4., 4.],
                                    HSquared.meta_V([0.001, 0.001, 1., 1.]); method)
            @test fit.tau2 ≈ (method == :ML ? 6.42351226648 : 9.12290383954) rtol = 1e-8
        end
        # The score touches zero at t=1 without changing sign.
        X = reshape([0., 0., 1.], :, 1)
        inflection = HSquared.fit_meta([sqrt(7/12), sqrt(92/3), 0.],
                                       HSquared.meta_V([1., 7., 1.]); X)
        @test inflection.tau2 > 1
        # Both the score and its derivative vanish at the global boundary.
        flat = HSquared.fit_meta([sqrt(1/6), sqrt(10.5), 0.],
                                 HSquared.meta_V([1., 3., 1.]); X)
        @test flat.boundary && flat.tau2 == 0
    end

    @testset "Whitening preserves small but positive eigenvalues" begin
        X = reshape([0., 0., 1.], :, 1)
        V = HSquared.meta_V([1e-18, 1., 1.])
        y = [0., 20., 0.]
        a = HSquared.fit_meta(y, V; X)
        b = HSquared.fit_meta(y, V; X, A = Diagonal(ones(3)))
        @test a.tau2 > 190
        @test b.tau2 ≈ a.tau2
        @test b.loglik ≈ a.loglik
        @test b.blup ≈ a.blup
        c = HSquared.fit_meta(y, HSquared.meta_V(ones(3)); X, A = Diagonal([1e18, 1., 1.]))
        @test c.tau2 ≈ a.tau2
        @test c.loglik ≈ a.loglik - log(1e9)
    end
end

@testset "Correlated sampling errors and related groups (#263)" begin
    # A separate dense oracle in the original observations. The production
    # optimizer works in error contrasts after whitening.
    y = [-1., 0.3, 1., -0.8, 0.8, 1.6, -1.3, 0.5, 2.1]
    n = length(y)
    X = hcat(ones(n), repeat([-1., 0., 1.]; inner = 3))
    Z = repeat(Matrix{Float64}(I, 3, 3), 3, 1)
    A = [1.2 0.35 0.1; 0.35 0.9 0.2; 0.1 0.2 1.1]
    K = Z * A * Z'
    V = Diagonal(collect(1:n) ./ 80) + 0.003 * ones(n, n)
    v = HSquared.meta_V(V)
    for method in (:REML, :ML)
        fit = HSquared.fit_meta(y, v; X, Z, A, method, level = 0.9)
        t = fit.tau2
        W = inv(V + t*K)
        B = inv(X' * W * X)
        P = W - W * X * B * X' * W
        D = method == :REML ? P : W
        correction = method == :REML ? -logdet(B) - logdet(X'X) - 2log(2π) : 0
        @test !fit.boundary && t > 0
        @test fit.beta ≈ B * X' * W * y
        @test fit.vcov ≈ B
        @test fit.loglik ≈ -(n*log(2π) - logdet(W) + dot(y, P*y) + correction)/2
        @test dot(P*y, K*P*y) ≈ tr(D*K) rtol = 1e-8
        @test fit.tau2_se ≈ sqrt(2 / tr((D*K)^2))
        @test fit.blup ≈ t * A * Z' * P * y
        @test fit.ci_upper ≈ fit.beta + 1.6448536269514722 * sqrt.(diag(B))
        @test fit.ci_lower ≈ fit.beta - 1.6448536269514722 * sqrt.(diag(B))
        @test fit.tau2_ci.upper ≈ t + 1.6448536269514722 * fit.tau2_se
        @test fit.tau ≈ sqrt(t)
        @test fit.z ≈ fit.beta ./ fit.se
        @test all(x -> 0 <= x <= 1, fit.pvalue)
        W0 = inv(V)
        P0 = W0 - W0 * X * inv(X' * W0 * X) * X' * W0
        @test fit.QE ≈ dot(y, P0*y)
        @test fit.H2 ≈ 1 + t * tr(P0*K) / (n-2)
        @test fit.df == n - 2

        # Reordering observations and groups and rescaling A leaves the
        # marginal model unchanged. Column scaling preserves full REML.
        i = [3, 2, 1, 4, 9, 5, 7, 8, 6]
        j = [3, 1, 2]
        perm = HSquared.fit_meta(y[i], HSquared.meta_V(V[i, i]);
                                 X = X[i, :] .* [2. 1e-5], Z = Z[i, j],
                                 A = 7A[j, j], method = lowercase(string(method)))
        @test perm.beta .* [2., 1e-5] ≈ fit.beta
        @test perm.loglik ≈ fit.loglik
        @test 7perm.tau2 ≈ fit.tau2
        @test 7perm.tau2_se ≈ fit.tau2_se
        @test perm.blup ≈ fit.blup[j]
        @test perm.I2 ≈ fit.I2
        @test perm.fitted ≈ fit.fitted[i]
    end

    # A rank-deficient genetic covariance still permits an identifiable
    # component. Collapsing Z and A to their kernel gives the same fit.
    a = [-1., 0., 1.]
    singular = HSquared.fit_meta(y, v; X, Z, A = a*a')
    combined = HSquared.fit_meta(y, v; X, Z = reshape(Z*a, :, 1))
    @test singular.tau2 ≈ combined.tau2
    @test singular.blup ≈ a * only(combined.blup)
    @test singular.fitted ≈ combined.fitted
end

@testset "Response units, known-error boundary and input guards (#263)" begin
    y = [-1., 0., 0.5, 1.5, 3.]
    v = [0.03, 0.08, 0.01, 0.12, 0.06]
    V = HSquared.meta_V(v)
    base = HSquared.fit_meta(y, V)
    for scale in (1e-90, 1e-6, 1e6, 1e90)
        fit = HSquared.fit_meta(y .* scale, HSquared.meta_V(v .* scale^2))
        @test fit.tau2 / scale^2 ≈ base.tau2
        @test fit.tau2_se / scale^2 ≈ base.tau2_se
        @test fit.beta / scale ≈ base.beta
        @test fit.vcov / scale^2 ≈ base.vcov
        @test fit.loglik + 4log(scale) ≈ base.loglik
        @test fit.I2 ≈ base.I2
    end
    for method in (:ML, :REML)
        small = 0.01y
        fit = HSquared.fit_meta(small, V; method)
        @test fit.boundary && fit.tau2 == 0 && fit.I2 == 0
        @test fit.tau2_ci === nothing
        @test only(fit.beta) ≈ sum(small ./ v) / sum(1 ./ v)
        @test only(fit.vcov) ≈ 1 / sum(1 ./ v)
        @test fit.blup == zeros(5)
        @test fit.residuals ≈ small .- only(fit.beta)
    end

    for bad in (Float64[], [1., 0.], [-1.], [NaN], [Inf], [1, missing],
                [true], [1 2; 2 1], [1 0; 1 1], ones(2, 2), ones(2, 3))
        @test_throws ArgumentError HSquared.meta_V(bad)
    end
    @test_throws ArgumentError HSquared.fit_meta(y[1:4], V)
    @test_throws ArgumentError HSquared.fit_meta([y[1:4]; NaN], V)
    @test_throws ArgumentError HSquared.fit_meta([y[1:4]; missing], V)
    Id = Matrix{Float64}(I, 5, 5)
    for kwargs in ((; X = ones(4, 1)), (; X = ones(5, 2)), (; X = fill(NaN, 5, 1)),
                   (; X = Id), (; X = ones(5, 0)), (; method = :DL), (; level = 1),
                   (; level = -0.1), (; level = NaN), (; Z = ones(4, 2)), (; Z = ones(5, 1)),
                   (; Z = ones(5, 0)), (; Z = fill(Inf, 5, 1)), (; A = Id, Ainv = Id),
                   (; A = 2Id .- 1), (; A = ones(5, 5)), (; A = Id[:, 1:4]),
                   (; A = Diagonal([1e12, 1., 1., 1., -1e-5])), (; Ainv = zeros(5, 5)),
                   (; Ainv = Id + triu(ones(5, 5))), (; Ainv = Id, max_dense_cells = 40),
                   (; Z = Id, A = ones(3, 3)), (; max_dense_cells = 0))
        @test_throws ArgumentError HSquared.fit_meta(y, V; kwargs...)
    end
    # Independent studies do not allocate the dense observation kernel.
    @test HSquared.fit_meta(y, V; max_dense_cells = 10).tau2 ≈ base.tau2
end

@testset "Pedigree precision and Boolean incidence (#263)" begin
    Q = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    animals = [1, 2, 3, 4, 3, 4, 2]
    Z = sparse(1:7, animals, true, 7, 4)
    y = [-0.2, 0.7, 1.3, -0.4, 1.1, -0.6, 0.4]
    V = HSquared.meta_V(fill(0.04, 7))
    spec = animal_model_spec(y, trues(7, 1), Z, Q)
    animal = HSquared.fit_meta(spec, V)
    A = inv(Matrix(Q))
    dense = HSquared.fit_meta(y, V; Z = Float64.(Z), A)
    @test animal.tau2 > 0
    @test animal.beta ≈ dense.beta
    @test animal.tau2 ≈ dense.tau2
    @test animal.blup ≈ dense.blup
    @test animal.fitted ≈ only(animal.beta) .+ animal.blup[animals]
    iid = HSquared.fit_meta(y, V)
    identity_fit = HSquared.fit_meta(y, V; A = Matrix(I, 7, 7))
    @test identity_fit.tau2 ≈ iid.tau2
    @test identity_fit.loglik ≈ iid.loglik
    @test identity_fit.tau2_se ≈ iid.tau2_se
end
