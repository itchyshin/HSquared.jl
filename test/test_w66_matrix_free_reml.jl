# julia --project=. test/test_w66_matrix_free_reml.jl
# Rscript --vanilla comparator/test-w66-matrix-free-reml.R verifies the R targets.
using Test, HSquared, LinearAlgebra, SparseArrays, Random

@testset "Wave 66: fixed effects in matrix-free REML (#51, #5)" begin
    rows = readlines(joinpath(@__DIR__, "fixtures", "w66_matrix_free_reml.csv"))[2:end]
    target = Dict(k => parse(Float64, v) for (k, v) in split.(rows, ','))
    entries(key, n) = [target["$key$i"] for i in 1:n]
    x = repeat([-1., 0., 1.], 4)
    X = sparse(hcat(ones(12), x))
    Z = sparse(1:12, repeat(1:4, inner = 3), 1.0)
    H = sparse(1:12, [1, 2, 1, 1, 3, 3, 2, 1, 3, 1, 2, 2], 1.0)
    Q = spdiagm(0 => [2., 2., 2., 1.], 1 => fill(-0.5, 3), -1 => fill(-0.5, 3))
    effects = [(Z, Q), (H, sparse(1.0I, 3, 3))]
    y = [3., 1., -1., -3., 4., 2., -1., -3., 1., 4., 5., -1.]
    s, e = [1.5, 0.9], 0.7
    llopts = (slq_steps = 10, slq_probes = 12, seed = 66)
    ll0, mc0 = matrix_free_reml_loglik(zeros(12), X, effects, s, e; llopts...)
    @testset "crossed effects against dense R, scale $scale and shift $b" for
        (scale, b) in [(1., 0.), (1., 2.0^39), (1e10, 0.), (-1e-10, 0.), (2.0^-50, 2.0^35)]
        D = Diagonal([1., scale])
        Xs = X * D
        shift = [b, -b/2]
        ys = y + X * shift
        saved = copy(Xs)
        info = matrix_free_reml_information(ys, Xs, effects, s, e)
        @test info isa Symmetric
        @test vec(Matrix(info)) ≈ entries("crossed.AI", 9) rtol = 2e-10
        ci = matrix_free_ratio_intervals(ys, Xs, effects, s, e)
        @test getproperty.(ci, :se) ≈ entries("crossed.se", 2) rtol = 2e-10
        @test getproperty.(ci, :estimate) ≈ s / (sum(s) + e)
        # Paired probes cancel determinant noise. The full REML convention
        # retains -log|det(D)|, unlike a normalized contrast likelihood.
        ll, mc = matrix_free_reml_loglik(ys, Xs, effects, s, e; llopts...)
        @test ll - ll0 + log(abs(scale)) ≈ -target["crossed.quad"]/2 atol = 2e-9
        @test mc ≈ mc0 atol = 2e-11
        @test Xs == saved
    end

    @testset "individual probes against dense mixed-model equations" begin
        # Full MME inverse for the trace checks, independent of the QR route.
        J = Matrix(hcat(X, Z, H))
        Ginv = zeros(7, 7)
        Ginv[1:4, 1:4] = Q / s[1]
        Ginv[5:7, 5:7] = Matrix(1.0I, 3, 3) / s[2]
        C = J' * J / e
        C[3:end, 3:end] += Ginv
        Cuu = inv(Symmetric(C))[3:end, 3:end]
        rhs = J' * y / e
        truth = C \ rhs
        @test truth[1:2] ≈ [target["crossed.beta1"], target["crossed.beta.x"]] atol = 1e-12
        @test truth[3:end] ≈ entries("crossed.u", 7) atol = 1e-12
        @test dot(y, y) / e - dot(rhs, truth) ≈ target["crossed.quad"] atol = 1e-12
        ranges = [1:4, 5:7]
        ids = [["u4", "u2", "u3", "u1"], ["c", "a", "b"]]
        for shared in (false, true)
            rng = MersenneTwister(66)
            samples = zeros(8, 2)
            for b in 1:(shared ? 1 : 2), k in 1:8
                z = zeros(7)
                cols = shared ? (1:7) : ranges[b]
                z[cols] = rand(rng, (-1., 1.), length(cols))
                for i in (shared ? (1:2) : (b:b))
                    r = ranges[i]
                    samples[k, i] = dot(z[r], effects[i][2] * (Cuu * z)[r])
                end
            end
            means = vec(sum(samples; dims = 1)) / 8
            ses = sqrt.(vec(sum(abs2, samples .- means'; dims = 1)) / (8 * 7))
            traces, mcse = mc_reml_block_traces(X, effects, s, e; nprobe = 8,
                                                 shared_probes = shared, seed = 66)
            @test traces ≈ means atol = 2e-10
            @test mcse ≈ ses atol = 2e-10

            # One complete variance update from the R solution and dense traces.
            u = entries("crossed.u", 7)
            beta = [target["crossed.beta1"], target["crossed.beta.x"]]
            residual = y - J * [beta; u]
            expected = [(dot(u[r], effects[i][2] * u[r]) + means[i]) / length(r)
                        for (i, r) in enumerate(ranges)]
            expected_e = dot(residual, residual) / (12 - 2 - 7 + sum(means ./ s))
            fit = fit_multi_effect_mc_reml(y, X, effects; initial = [s; e], iterations = 1,
                                           nprobe = 8, shared_probes = shared, seed = 66, ids)
            @test fit.variance_components.sigmas ≈ expected atol = 2e-10
            @test fit.variance_components.sigma_e2 ≈ expected_e atol = 2e-10
            @test getproperty.(fit.effects, :ids) == ids
            Cnew = J' * J / expected_e
            for (i, r) in enumerate(ranges)
                Cnew[r .+ 2, r .+ 2] += effects[i][2] / expected[i]
            end
            @test vcat(fit.beta, fit.effects[1].values, fit.effects[2].values) ≈
                  Cnew \ (J' * y / expected_e) atol = 2e-9
        end

        # With at least q steps, each Lanczos quadrature recovers its dense
        # log(S) quadratic. Only probe noise separates this estimate from R.
        logS = -log(Symmetric(Cuu))
        rng = MersenneTwister(llopts.seed)
        draws = [let z = rand(rng, (-1., 1.), 7)
                     dot(z, logS * z)
                 end for _ in 1:llopts.slq_probes]
        avg = sum(draws) / length(draws)
        se = norm(draws .- avg) / sqrt(length(draws) * (length(draws) - 1))
        ll, mc = matrix_free_reml_loglik(y, X, effects, s, e; llopts...)
        @test ll + (avg - tr(logS)) / 2 ≈ target["crossed.loglik"] atol = 2e-10
        @test mc ≈ se / 2 atol = 2e-10
    end

    @testset "a random column in the fixed span contributes no REML information" begin
        yf = collect(1.:7.)
        xf = ones(7, 1)
        for z in (0., 1., 1e9)
            ef = [(z .* xf, ones(1, 1))]
            tr, se = mc_reml_block_traces(xf, ef, [1.], 1.; nprobe = 3)
            @test only(tr) ≈ 1.0 atol = 1e-11
            @test only(se) ≈ 0.0 atol = 1e-12
            ai = matrix_free_reml_information(yf, xf, ef, [1.], 1.)
            @test Matrix(ai) ≈ [0. 0.; 0. 14.] atol = 1e-10
            ll, _ = matrix_free_reml_loglik(yf, xf, ef, [1.], 1.; llopts...)
            @test ll ≈ -0.5 * (6log(2π) + log(7) + 28) atol = 1e-11
        end
    end

    @testset "a non-binary column norm and a large slope" begin
        xx = sparse(hcat(ones(7), -3.:3.))
        ef = [(sparse(1.0I, 7, 7), spdiagm(0 => collect(1.:7.)))]
        yy = y[1:7]
        shifted = yy + xx * [2.0^37, 2.0^39]
        info(v) = matrix_free_reml_information(v, xx, ef, [1.], 1.)
        @test info(shifted) ≈ info(yy) rtol = 1e-10
    end

    @testset "unbalanced MC iterations and trace probes" for shared in (false, true)
        args = (initial = [s; e], nprobe = 8, seed = 29, shared_probes = shared,
                iterations = 4, compute_loglik = true, slq_steps = 8, slq_probes = 4)
        base = fit_multi_effect_mc_reml(y, X, effects; args...)
        shift = [2.0^36, -2.0^34]
        D = Diagonal([1., -1e9])
        alt = fit_multi_effect(y + X * shift, X * D, effects; method = :matrix_free,
                               verbose = false, args...)
        @test alt.dispatch == :matrix_free
        @test alt.variance_components.sigmas ≈ base.variance_components.sigmas rtol = 1e-9
        @test alt.variance_components.sigma_e2 ≈ base.variance_components.sigma_e2 rtol = 1e-9
        @test D * alt.beta - shift ≈ base.beta atol = 3e-5
        for i in 1:2
            @test alt.effects[i].values ≈ base.effects[i].values atol = 1e-9
        end
        @test alt.loglik + log(abs(det(D))) ≈ base.loglik atol = 1e-8
        @test alt.loglik_mcse ≈ base.loglik_mcse atol = 1e-9
        @test alt.trace_mcse ≈ base.trace_mcse atol = 1e-9
        @test alt.trace_evaluation_variance_components == alt.variance_components
        @test alt.optimizer_status == base.optimizer_status
    end

    @testset "independent residual contrasts and input guards" begin
        # Non-orthogonal covariates and two unequal random blocks. Changing
        # the fixed basis affects the likelihood only through its determinant.
        X3 = Matrix(hcat(X, [2., 0., 1., 1., -3., 1., 0., 2., 1., 2., -1., 4.]))
        B = [2. 1. -3.; 0. -4. 1.; 0. 1. 2.]
        D = Diagonal([2.0^20, 2.0^-35, 2.0^4])
        Xalt = sparse(X3 * B * D)
        shift = X3 * [2.0^30, 2.0^32, -2.0^35]
        kernels = [Matrix(Z) * (Matrix(Q) \ Matrix(Z)'), Matrix(H * H'), Matrix(1.0I, 12, 12)]
        V = sum(t * K for (t, K) in zip([s; e], kernels))
        N = nullspace(X3')
        P = N * ((N' * V * N) \ N')
        W = hcat([K * (P * y) for K in kernels]...)
        ai = 0.5 * W' * P * W
        @test matrix_free_reml_information(y + shift, Xalt, effects, s, e) ≈ ai rtol = 1e-9
        ll, mc = matrix_free_reml_loglik(y, X3, effects, s, e; llopts...)
        alt, err = matrix_free_reml_loglik(y + shift, Xalt, effects, s, e; llopts...)
        @test alt + log(abs(det(B * D))) ≈ ll atol = 1e-9
        @test err ≈ mc atol = 1e-10
        @test_throws ArgumentError matrix_free_reml_information(y, hcat(X, 1e-28 .* x), effects, s, e)
        @test_throws ArgumentError fit_multi_effect_mc_reml(y, X, effects; ids = [1:3, 1:3])
        @test_throws ArgumentError fit_multi_effect_mc_reml(y, X, effects; pcg_maxiter = 1, pcg_tol = 1e-14)
        @test_throws ArgumentError fit_multi_effect_mc_reml(y, X, effects; compute_loglik = true, slq_steps = 1)
        one = fit_multi_effect_mc_reml(y, X, effects; nprobe = 1, iterations = 1,
                                       compute_loglik = true, slq_probes = 1)
        @test !one.converged && one.optimizer_status == "not_converged"
        @test all(isnan, one.trace_mcse) && isnan(one.loglik_mcse)
    end

    @testset "nlme random intercept with exact trace and log determinant" begin
        # Z*T drops the group mean, a direction in X. The three remaining
        # group contrasts have equal precision, so every probe is exact.
        T = [1. 1. 1.; 1. -1. -1.; -1. 1. -1.; -1. -1. 1.] / 2
        eff = [(sparse(Z * T), sparse(1.0I, 3, 3))]
        yy = [2., 4., 3., 8., 7., 10., -3., -4., 1., 4., 5., 7.]
        opts = (nprobe = 3, seed = 66, tol = 1e-11, iterations = 100,
                compute_loglik = true, slq_steps = 5, slq_probes = 3)
        for scale in (1., 2.0^32, 2.0^-32)
            D = Diagonal([1., scale])
            fit = fit_multi_effect_mc_reml(yy, X * D, eff; opts...)
            vc = fit.variance_components
            @test fit.converged
            @test fit.optimizer_status == "fixed_point_relchange"
            @test [vc.sigmas; vc.sigma_e2] ≈ entries("balanced.theta", 2) rtol = 2e-7
            @test D * fit.beta ≈ [target["balanced.beta1"], target["balanced.beta.x"]] atol = 1e-9
            @test T * only(fit.effects).values ≈ entries("balanced.u", 4) rtol = 1e-7
            @test fit.loglik + log(scale) ≈ target["balanced.loglik"] atol = 1e-9
            r = yy - X * (D * fit.beta) - Z * (T * only(fit.effects).values)
            quad = sum(abs2, r) / vc.sigma_e2 + sum(abs2, only(fit.effects).values) / only(vc.sigmas)
            @test quad ≈ target["balanced.quad"] atol = 1e-8
            @test fit.loglik_mcse < 1e-10
            @test only(fit.trace_mcse) < 1e-10
            info = matrix_free_reml_information(yy, X * D, eff, vc.sigmas, vc.sigma_e2)
            @test vec(Matrix(info)) ≈ entries("balanced.AI", 4) rtol = 2e-7
            ci = only(matrix_free_ratio_intervals(yy, X * D, eff, vc.sigmas, vc.sigma_e2))
            @test ci.se ≈ target["balanced.se"] rtol = 2e-7
        end
        for want_ll in (true, false)
            D = Diagonal([1., 2.0^-50])
            shift = [2.0^39, -2.0^38]
            spec = animal_model_spec(yy + X * shift, X * D, only(eff)...; ids = ["a", "b", "c"])
            am = fit_matrix_free_reml(spec; nprobe = 3, seed = 66, tol = 1e-11,
                                      iterations = 100, compute_loglik = want_ll)
            @test am.spec.X == spec.X && am.spec.y == spec.y && am.spec.ids == spec.ids
            @test D * am.likelihood.beta - shift ≈ [target["balanced.beta1"], target["balanced.beta.x"]] atol = 2e-4
            @test am.variance_components.sigma_a2 ≈ target["balanced.theta1"] rtol = 2e-7
            @test am.variance_components.sigma_e2 ≈ target["balanced.theta2"] rtol = 2e-7
            if want_ll
                @test am.likelihood.loglik + log(det(D)) ≈ target["balanced.loglik"] atol = 1e-9
            else
                @test isnan(am.likelihood.loglik)
            end
        end
    end
end
