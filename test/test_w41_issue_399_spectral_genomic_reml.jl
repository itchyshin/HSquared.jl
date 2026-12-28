# Opt-in Julia experiment for hsquared #399. Run directly with --project=.
using HSquared, LinearAlgebra, Random, SparseArrays, Test

# Full marginal V and P, built from scratch. Neither fitting nor inference
# below uses a projected spectrum or HSquared's mixed-model equations.
function _w41_dense(d, va, ve)
    (; y, X, Z, G) = d
    n, p = size(X)
    K = Matrix(Z * G * Z')
    V = cholesky(Symmetric(va * K + ve * I))
    VX = V \ X
    C = cholesky(Symmetric(X' * VX))
    β = C \ (VX' * y)
    P = inv(V) - VX * (C \ VX')
    py = P * y
    quad = dot(y, py)
    ll = -0.5 * ((n-p)*log(2π) + logdet(V) + logdet(C) + quad)
    W = hcat(K * py, py)
    PK = P * K
    score = (W' * py - [tr(PK), tr(P)]) / 2
    ai = W' * P * W / 2
    fisher = [tr(PK*PK) tr(PK*P); tr(P*PK) tr(P*P)] / 2
    return (; loglik = ll, beta = β, breeding_values = va * G * (Z' * py),
            quad, score, ai, fisher, hessian = fisher - 2ai)
end

# Independent two-parameter Newton iteration on well-conditioned interiors.
function _w41_dense_fit(d; information = :ai)
    θ = [0.5, 0.5]
    for _ in 1:50
        part = _w41_dense(d, θ...)
        if norm(part.score, Inf) < 1e-12
            vcov = inv(information == :ai ? part.ai : -part.hessian)
            g = [θ[2], -θ[1]] / sum(θ)^2
            se = (sigma_a2 = sqrt(vcov[1,1]), sigma_e2 = sqrt(vcov[2,2]),
                  h2 = sqrt(dot(g, vcov*g)))
            return (; part..., h2 = θ[1] / sum(θ), standard_errors = se,
                    variance_components = (sigma_a2 = θ[1], sigma_e2 = θ[2]))
        end
        # A positive-definite scoring step also works outside Newton's basin.
        metric = isposdef(Symmetric(-part.hessian)) ? -part.hessian : part.fisher
        step = metric \ part.score
        while any(θ + step .<= 0)
            step ./= 2
        end
        θ += step
    end
    error("dense reference did not converge")
end

function _w41_panel(n; q = n, m = 2q, ridge = 0.25, balanced = false, seed = 399 + n)
    rng = MersenneTwister(seed)
    markers = Float64.(rand(rng, 0:2, q, m))
    G = genomic_relationship_matrix(markers) + ridge * I
    ids = if q == n
        1:n
    elseif balanced
        repeat(1:q, n ÷ q)
    elseif q < n
        shuffle(rng, vcat(1:q, rand(rng, 1:q, n-q)))
    else
        randperm(rng, q)[1:n]
    end
    Z = sparse(1:n, ids, ones(n), n, q)
    X = hcat(ones(n), range(-1, 1; length = n), randn(rng, n))
    # Include a singular VanRaden case without taking its inverse.
    cm = centered_markers(markers)
    u = cm.W * randn(rng, m) / sqrt(cm.k) + sqrt(ridge) * randn(rng, q)
    y = X * [0.75, -0.3, 0.4] + sqrt(0.6) * (Z * u) + sqrt(0.4) * randn(rng, n)
    return (; y, X, Z, G)
end

function _w41_errors(a, b)
    av, bv = a.variance_components, b.variance_components
    ase, bse = a.standard_errors, b.standard_errors
    return (loglik = abs(a.loglik - b.loglik), Va = abs(av.sigma_a2 - bv.sigma_a2),
            Ve = abs(av.sigma_e2 - bv.sigma_e2), h2 = abs(a.h2 - b.h2),
            beta = norm(a.beta - b.beta, Inf), blup = norm(a.breeding_values - b.breeding_values, Inf),
            se_Va = abs(ase.sigma_a2 - bse.sigma_a2), se_Ve = abs(ase.sigma_e2 - bse.sigma_e2),
            se_h2 = abs(ase.h2 - bse.h2))
end

# Standalone parity and timing helper. Supply a positive definite G for
# AI-REML. Prepare the inverse once, outside both timed fitting paths.
function _w41_compare_ai(d; repeats = 0)
    (; y, X, Z, G) = d
    Q = inv(cholesky(Symmetric(G)))
    spec = animal_model_spec(y, X, Z, Q; method = :REML)
    spectral() = HSquared.fit_genomic_spectral_reml(y, X, Z, G)
    # Use tighter stopping for parity, but time the unmodified AI defaults.
    a = spectral()
    b = fit_ai_reml(spec; tol = 1e-12, iterations = 300)
    @test a.optimizer_status == "spectral_converged"
    @test a.converged && b.converged
    vc = b.variance_components
    se = variance_component_standard_errors(b)
    ref = (loglik = b.likelihood.loglik, variance_components = vc, h2 = heritability(b),
           beta = b.likelihood.beta, breeding_values = breeding_values(b).values,
           standard_errors = (; se..., h2 = heritability_standard_error(b)))
    errors = _w41_errors(a, ref)
    println("AI n=", length(y), " q=", size(G, 1), " ", errors)
    @test maximum(errors) < 1e-10
    repeats == 0 && return errors
    @test fit_ai_reml(spec).converged
    ts, ta = Float64[], Float64[]
    for _ in 1:repeats
        push!(ts, @elapsed spectral())
        push!(ta, @elapsed fit_ai_reml(spec))
    end
    s, t = HSquared._median_float(ts), HSquared._median_float(ta)
    println("Warm medians n=", length(y), " spectral=", s, " AI=", t, " speedup=", t/s)
    return (; errors, spectral = s, ai = t, speedup = t/s)
end

@testset "Projected genomic REML (#399)" begin
    @testset "Known optimum without fixed effects" begin
        # Each independent contrast has z² = Va * λ + Ve at the same point.
        λ = [0.0, 0.25, 1.0, 2.0, 4.0]
        y = sqrt.(0.6 .* λ .+ 0.4)
        fit = HSquared.fit_genomic_spectral_reml(y, zeros(5, 0), Diagonal(λ))
        @test fit.converged
        @test fit.h2 ≈ 0.6 atol = 1e-13
        @test fit.variance_components.sigma_a2 ≈ 0.6 atol = 1e-13
        @test fit.variance_components.sigma_e2 ≈ 0.4 atol = 1e-13
        @test isempty(fit.beta)
        @test norm(fit.score, Inf) < 1e-12
        @test fit.ai ≈ fit.fisher atol = 1e-13
    end

    @testset "Interior, $case" for (case, d) in (
        ("one per individual", _w41_panel(80)),
        ("unrecorded individuals", _w41_panel(72; q = 85)),
        ("balanced repeats", _w41_panel(96; q = 32, balanced = true)),
        ("unbalanced repeats", _w41_panel(90; q = 38)),
        ("singular VanRaden", _w41_panel(64; m = 12, ridge = 0.0)),
    )
        (; y, X, Z, G) = d
        fit = HSquared.fit_genomic_spectral_reml(y, X, Z, G)
        @test fit.converged && 0 < fit.h2 < 1
        ref = _w41_dense_fit(d)
        errors = _w41_errors(fit, ref)
        println("Dense ", case, " ", errors)
        @test maximum(errors) < 1e-10
        @test norm(fit.ai - ref.ai, Inf) < 1e-10
        @test norm(fit.fisher - ref.fisher, Inf) < 1e-10
        @test norm(fit.hessian - ref.hessian, Inf) < 1e-10
        observed = HSquared.fit_genomic_spectral_reml(y, X, Matrix(Z), G; information = :observed)
        obs_errors = _w41_errors(observed, _w41_dense_fit(d; information = :observed))
        println("Observed ", case, " ", obs_errors)
        @test maximum(obs_errors) < 1e-10
        @test observed.standard_errors.h2 != fit.standard_errors.h2
        if case == "singular VanRaden"
            @test rank(G) == 12
            c = HSquared._genomic_contrasts(y, X, Z, G)
            @test count(iszero, c.λ) == length(y) - size(X, 2) - 12
        else
            _w41_compare_ai(d)
        end
    end

    @testset "Closed $side endpoint" for side in (:lower, :upper)
        λ = repeat(collect(range(0.25, 4.0; length = 12)), inner = 2)
        n = length(λ)
        X, Z, G = ones(n, 1), sparse(1.0I, n, n), Diagonal(λ)
        y = 2 .+ repeat([1.0, -1.0], n ÷ 2) .* λ .^ (side == :lower ? -0.5 : 1.0)
        a = HSquared.fit_genomic_spectral_reml(y, X, G)
        total = sum(abs2.(y .- 2) ./ (side == :lower ? ones(n) : λ)) / (n-1)
        va, ve = side == :lower ? (0.0, total) : (total, 0.0)
        ref = _w41_dense((; y, X, Z, G), va, ve)
        @test a.converged && a.optimizer_status == "boundary_$side"
        @test a.h2 == (side == :lower ? 0.0 : 1.0)
        @test a.variance_components.sigma_a2 ≈ va atol = 1e-12
        @test a.variance_components.sigma_e2 ≈ ve atol = 1e-12
        @test a.loglik ≈ ref.loglik atol = 1e-10
        @test norm(a.beta - ref.beta, Inf) < 1e-10
        @test norm(a.breeding_values - ref.breeding_values, Inf) < 1e-10
        @test abs(a.score[side == :lower ? 2 : 1]) < 1e-10
        @test a.score[side == :lower ? 1 : 2] < 0
        @test all(isnan, a.standard_errors)
    end

    @testset "Stationary endpoints, narrow and competing maxima" begin
        λ = [0.5, 1.0, 2.0, 4.0]
        for h in (0.0, 1e-8, 1 - 1e-8, 1.0)
            y = sqrt.(h .* λ .+ (1 - h))
            a = HSquared.fit_genomic_spectral_reml(y, zeros(4, 0), Diagonal(λ))
            @test a.h2 ≈ h atol = 1e-13
            @test a.optimizer_status == (h == 0 ? "boundary_lower" :
                                         h == 1 ? "boundary_upper" : "spectral_converged")
            @test isfinite(a.standard_errors.h2) == (0 < h < 1)
        end
        # A local maximum at zero loses to a second peak near one.
        y = [sqrt(0.001), 1.0, 0.0]
        X, G = zeros(3, 0), Diagonal([0.0, 1.0, 10.0])
        c = HSquared._genomic_contrasts(y, X, I(3), G)
        zero = HSquared._genomic_contrast_profile(c, 0.0, false)
        a = HSquared.fit_genomic_spectral_reml(y, X, G)
        @test zero.score < 0
        @test a.loglik > zero.loglik
        @test 0.99 < a.h2 < 1.0
        # G is singular only in the direction removed by X.
        b = HSquared.fit_genomic_spectral_reml([3.0, 1.0, 10.0], [1.0; 0.0; 0.0;;], G)
        @test b.optimizer_status == "boundary_upper"
        @test b.beta ≈ [3.0]
        @test b.breeding_values ≈ [0.0, 1.0, 10.0]
    end

    @testset "Score and Hessian from independent finite differences" begin
        d = _w41_panel(14; q = 8, ridge = 0.0)
        (; y, X, Z, G) = d
        c = HSquared._genomic_contrasts(y, X, Z, G)
        θ = [0.37, 0.83]
        a = HSquared._genomic_spectral_reml_at(c, θ...)
        dense = _w41_dense(d, θ...)
        for key in (:loglik, :score, :hessian, :ai, :fisher)
            @test norm(getproperty(a, key) - getproperty(dense, key), Inf) < 1e-10
        end
        # High precision avoids subtractive cancellation in the mixed second derivative.
        K = BigFloat.(Z * G * Z')
        B, v = BigFloat.(X), BigFloat.(y)
        function f(t)
            V = cholesky(Symmetric(t[1] * K + t[2] * I))
            C = cholesky(Symmetric(B' * (V \ B)))
            residual = v - B * (C \ (B' * (V \ v)))
            return -(logdet(V) + logdet(C) + dot(residual, V \ residual)) / 2
        end
        t, h = BigFloat.(θ), big"1e-8"
        steps = (h .* [1, 0], h .* [0, 1])
        slope(x, u) = (f(x + u) - f(x - u)) / (2h)
        g = [slope(t, u) for u in steps]
        H = [(slope(t + w, u) - slope(t - w, u)) / (2h) for u in steps, w in steps]
        dg = Float64(norm(g - a.score, Inf))
        dH = Float64(norm(H - a.hessian, Inf))
        println("Finite differences score=", dg, " Hessian=", dH)
        @test dg < 1e-7
        @test dH < 1e-7
        # The profile slope is with respect to h² in both search halves.
        for h2 in (0.3, 0.7)
            upper = h2 > 0.5
            part = HSquared._genomic_contrast_profile(c, upper ? 1 - h2 : h2, upper)
            ref = _w41_dense(d, part.va, part.ve)
            @test abs(part.loglik - ref.loglik) < 1e-10
            @test abs(part.score - (part.va + part.ve) * (ref.score[1] - ref.score[2])) < 1e-10
        end
    end

    @testset "Response units" begin
        (; y, X, Z, G) = _w41_panel(90; q = 38)
        a = HSquared.fit_genomic_spectral_reml(y, X, Z, G)
        b = HSquared.fit_genomic_spectral_reml(1000y, X, Z, G)
        @test b.h2 ≈ a.h2 atol = 1e-12
        @test b.standard_errors.h2 ≈ a.standard_errors.h2 atol = 1e-12
        @test b.loglik ≈ a.loglik - (length(y) - size(X, 2)) * log(1000) atol = 1e-10
        @test norm(b.beta / 1000 - a.beta, Inf) < 1e-10
        @test norm(b.breeding_values / 1000 - a.breeding_values, Inf) < 1e-10
        for key in (:sigma_a2, :sigma_e2)
            @test b.variance_components[key] / 1e6 ≈ a.variance_components[key] atol = 1e-12
            @test b.standard_errors[key] / 1e6 ≈ a.standard_errors[key] atol = 1e-12
        end
    end

    @testset "Ill-posed models and invalid input" begin
        fit = HSquared.fit_genomic_spectral_reml
        y, X, G = [1.0, 2.0, 3.0, 4.0], ones(4, 1), Diagonal(0.0:3.0)
        ridge = fit(y, X, 2.0I(4))
        @test !ridge.converged && ridge.optimizer_status == "unidentified_ridge"
        @test isnan(ridge.h2) && all(isnan, ridge.standard_errors)
        @test_throws ArgumentError fit([0.0, 1.0, 2.0, 3.0], zeros(4, 0), G)
        @test_throws ArgumentError fit(ones(4), X, G)
        @test_throws ArgumentError fit(y, hcat(X, X), G)
        @test_throws ArgumentError fit(y, X, G; information = :unsupported)
        @test_throws ArgumentError fit(y, X, I(3), G)
        @test_throws ArgumentError fit(y, X, I(3))
        @test_throws ArgumentError fit(y, X, Diagonal([Inf, 1.0, 1.0, 1.0]), G)
        @test_throws ArgumentError fit(y, X, Diagonal([NaN, 1.0, 1.0, 1.0]))
        @test_throws ArgumentError fit(y, X, Diagonal([-1.0, 1.0, 1.0, 1.0]))
        asymmetric = Matrix(G)
        asymmetric[1, 2] = 0.2
        @test_throws ArgumentError fit(y, X, asymmetric)
    end

    @testset "Warm fit times" begin
        comparisons = [_w41_compare_ai(_w41_panel(n); repeats = 3) for n in (200, 350, 500)]
        # Judge aggregate warm time, not the jitter of an individual call.
        @test sum(c.spectral for c in comparisons) < sum(c.ai for c in comparisons)
    end
end
