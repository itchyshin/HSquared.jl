# Regression tests for the Arc 1 profile-likelihood review findings
# (likelihood context, history bookkeeping, certificates).
using Test, LinearAlgebra, SparseArrays, Random, HSquared

module Arc1FixesProf
using LinearAlgebra, SparseArrays, Random, HSquared
const P = HSquared

# Two records per animal, a small two-generation pedigree.
function data(; m = 20, va = 0.4, vpe = 0.2, ve = 0.4, seed = 1, X = :int, ns = 4, nd = 4)
    rng = MersenneTwister(seed)
    ids = string.(1:m); sire = fill("0", m); dam = fill("0", m)
    for i in (ns + nd + 1):m
        sire[i] = string(rand(rng, 1:ns)); dam[i] = string(ns + rand(rng, 1:nd))
    end
    Ainv = pedigree_inverse(normalize_pedigree(ids, sire, dam))
    A = Matrix(Symmetric(inv(Matrix(Ainv))))
    Z = kron(Matrix(1.0I, m, m), ones(2, 1))
    u = cholesky(Symmetric(A)).L * randn(rng, m) * sqrt(va) + randn(rng, m) * sqrt(vpe)
    y = Z * u + randn(rng, 2m) * sqrt(ve)
    Xm = X === :int ? ones(2m, 1) :
         X === :between ? hcat(ones(2m), Z * randn(rng, m)) : hcat(ones(2m), randn(rng, 2m))
    return (; y, X = Xm, Z, Ainv, A, m)
end

context(d) = P._arc1_profile_context(d.y, d.X, d.Z, d.Ainv)
s0_of(c) = (r = c.y - c.X * (qr(c.X) \ c.y); dot(r, r) / c.residual_df)

# Independent REML log-likelihood (2 pi omitted): dense V, no transform, in
# BigFloat so an ill-conditioned X is not a limit of the reference.
function dense_reml(y, X, Z, A, components)
    big_matrix(M) = BigFloat.(Matrix(M))
    yb, Xb, Zb, Ab = BigFloat.(y), big_matrix(X), big_matrix(Z), big_matrix(A)
    V = components[1] * Zb * Ab * Zb' + components[2] * Zb * Zb' +
        components[3] * Matrix{BigFloat}(I, length(yb), length(yb))
    C = cholesky(Symmetric(V))
    W = C.L \ Xb; u = C.L \ yb
    M = cholesky(Symmetric(W' * W))
    r = u - W * (M \ (W' * u))
    return Float64(-(2sum(log, diag(C.L)) + 2sum(log, diag(M.L)) + dot(r, r)) / 2)
end

function search(c0, version, target)
    c = merge(c0, (; method_version = version)); s0 = s0_of(c)
    point = P._arc1_point_fit(c, s0)
    point.status === :ok || return (; status = point.status, set = nothing, s0, point)
    state = P._Arc1ProfileState(c, s0, point.fit.loglik, Dict{Symbol,Dict{Float64,Any}}(),
        Dict{Symbol,Int}(), point.fit.loglik, Any[], version)
    found = P._arc1_target_search(state, target,
        P._arc1_target_estimate(point.fit.components, target))
    return (; status = found.status, set = found.confidence_set, s0, point)
end

# The reported profile value must be the likelihood at the reported optimum and
# must not lie below the likelihood anywhere on a coarse nuisance grid.
function oracle_gap(d, s0, fixed_ve, result)
    best = result.nuisance_statuses[1].best_certified.components
    at_best = dense_reml(d.y, d.X, d.Z, d.A, best) - result.loglik
    grid = (0.0, 1e-6, 1e-3, 0.01, 0.05, 0.1, 0.2, 0.4, 0.8, 1.5, 3.0, 10.0)
    above = maximum(dense_reml(d.y, d.X, d.Z, d.A, [a * s0, b * s0, fixed_ve])
        for a in grid, b in grid) - result.loglik
    return (; at_best, above)
end
end # module

const AFP = Arc1FixesProf

@testset "Arc1 profile fixes: likelihood context and certificates" begin
    @testset "A. a covariate constant within animal keeps fixed-Ve centring" begin
        d = AFP.data(; m = 12, seed = 3)
        animal = repeat(1:d.m, inner = 2)
        rng = MersenneTwister(11)
        codings = (("0/1", Float64.(animal .% 2)), ("0.1*id", 0.1 .* animal),
            ("3.7/9.3", ifelse.(isodd.(animal), 3.7, 9.3)),
            ("birth year", 2000.0 .+ animal), ("random", randn(rng, d.m)[animal]))
        for (name, covariate) in codings
            c = HSquared._arc1_profile_context(d.y, hcat(ones(2d.m), covariate), d.Z, d.Ainv)
            lower = c.transformed_design[(d.m + 1):(2d.m), :]
            @testset "$name" begin
                @test all(iszero, lower)
                @test HSquared._arc1_profile_fixed_ve_centering_eligible(c, 3, 0.4)
                @test all(iszero, c.orthonormal_design[(d.m + 1):(2d.m), :])
                # full = centred + the constant that depends on Ve only
                full = HSquared._arc1_profile_reml(c, 0.5, 0.2, 0.4).loglik
                centred = HSquared._arc1_profile_centered_loglik(c, [0.5, 0.2, 0.4]).loglik
                @test full ≈ centred + HSquared._arc1_profile_centering_constant(c, 0.4) atol = 1e-10
                @test full ≈ AFP.dense_reml(d.y, c.X, d.Z, d.A, (0.5, 0.2, 0.4)) atol = 1e-8
            end
        end
        # a covariate that varies within animal must still switch centring off
        within = HSquared._arc1_profile_context(d.y,
            hcat(ones(2d.m), randn(rng, 2d.m)), d.Z, d.Ainv)
        @test !HSquared._arc1_profile_fixed_ve_centering_eligible(within, 3, 0.4)
        @test HSquared._arc1_profile_reml(within, 0.5, 0.2, 0.4).loglik ≈
              AFP.dense_reml(d.y, within.X, d.Z, d.A, (0.5, 0.2, 0.4)) atol = 1e-8
        # record order is not part of the contract
        perm = randperm(rng, 2d.m)
        Xb = hcat(ones(2d.m), 2000.0 .+ animal)
        shuffled = HSquared._arc1_profile_context(d.y[perm], Xb[perm, :], d.Z[perm, :], d.Ainv)
        @test HSquared._arc1_profile_fixed_ve_centering_eligible(shuffled, 3, 0.4)
    end

    @testset "A. recoding a two-level factor does not change the Ve profile" begin
        d = AFP.data(; m = 12, seed = 3)
        sex = Float64.(repeat(1:d.m, inner = 2) .% 2)
        reference = HSquared._arc1_profile_context(d.y, hcat(ones(2d.m), sex), d.Z, d.Ainv)
        # X * T with T = [1 0.1; 0 0.6]: the profile moves by the constant -log|det T|,
        # so every likelihood-ratio statistic, and with it the interval, is unchanged.
        recoded = HSquared._arc1_profile_context(d.y, hcat(ones(2d.m), 0.1 .+ 0.6 .* sex),
            d.Z, d.Ainv)
        s0 = AFP.s0_of(reference)
        for multiple in (0.3, 2.5)
            a = HSquared._arc1_raw_nuisance(reference, :residual_variance, multiple * s0, s0)
            b = HSquared._arc1_raw_nuisance(recoded, :residual_variance, multiple * s0, s0)
            @test a.status === :ok
            @test b.status === :ok
            @test b.loglik - a.loglik ≈ -log(0.6) atol = 1e-8
            @test b.nuisance_statuses[1].best_certified.components ≈
                  a.nuisance_statuses[1].best_certified.components rtol = 1e-4 atol = 1e-6 * s0
        end
    end

    @testset "QR. an uncentred polynomial covariate does not break the fit" begin
        d = AFP.data(; m = 20, seed = 5)
        year = 2000.0 .+ repeat(1:10, inner = 4)
        raw = hcat(ones(2d.m), year, year .^ 2)
        centred_year = year .- 2005.5
        centred = hcat(ones(2d.m), centred_year, centred_year .^ 2)
        c_raw = HSquared._arc1_profile_context(d.y, raw, d.Z, d.Ainv)
        c_centred = HSquared._arc1_profile_context(d.y, centred, d.Z, d.Ainv)
        components = (0.5, 0.2, 0.4)
        fit_raw = HSquared._arc1_profile_reml(c_raw, components...)
        fit_centred = HSquared._arc1_profile_reml(c_centred, components...)
        @test fit_raw.status === :ok
        @test fit_raw.loglik ≈ AFP.dense_reml(d.y, raw, d.Z, d.A, components) atol = 1e-6
        @test fit_centred.loglik ≈ AFP.dense_reml(d.y, centred, d.Z, d.A, components) atol = 1e-8
        # raw = centred * T with T unit upper triangular, so |det T| = 1 and the
        # restricted likelihood is the same number for both codings
        @test fit_raw.loglik ≈ fit_centred.loglik atol = 1e-6
        @test raw * fit_raw.beta ≈ centred * fit_centred.beta rtol = 1e-6
        # a rescaled column changes the likelihood by exactly -log(scale)
        scaled = HSquared._arc1_profile_context(d.y,
            hcat(ones(2d.m), 1000.0 .* centred_year, centred_year .^ 2), d.Z, d.Ainv)
        @test HSquared._arc1_profile_reml(scaled, components...).loglik ≈
              fit_centred.loglik - log(1000.0) atol = 1e-9
        # analytic gradient against central differences of the same kernel
        gradient = HSquared._arc1_profile_objective_gradient(c_raw, collect(components))
        for i in 1:3
            h = 1e-6
            up = collect(components); up[i] += h
            down = collect(components); down[i] -= h
            numeric = -(HSquared._arc1_profile_reml(c_raw, up...).loglik -
                        HSquared._arc1_profile_reml(c_raw, down...).loglik) /
                      (2h * c_raw.residual_df)
            @test gradient.component_gradient[i] ≈ numeric atol = 1e-6
        end
        s0 = AFP.s0_of(c_raw)
        point_raw = HSquared._arc1_point_fit(c_raw, s0)
        point_centred = HSquared._arc1_point_fit(c_centred, AFP.s0_of(c_centred))
        @test point_centred.status === :ok
        @test point_raw.status === :ok
        @test point_raw.fit.loglik ≈ point_centred.fit.loglik atol = 1e-6
        @test point_raw.fit.components ≈ point_centred.fit.components rtol = 1e-4 atol = 1e-6 * s0
        @test sum(point_raw.fit.components[1:2]) > 0
        # a hand-replaced design is not served from the stale orthonormal basis
        replaced = merge(c_centred, (; transformed_design = copy(c_centred.transformed_design)))
        @test HSquared._arc1_profile_kernel_design(replaced).triangular === nothing
        @test HSquared._arc1_profile_reml(replaced, components...).loglik ≈
              fit_centred.loglik atol = 1e-9
    end

    @testset "C. only a better start can veto a certified optimum" begin
        best = -17.25
        failed(max_valid; terminal = max_valid) = (loglik = terminal, max_valid_loglik = max_valid,
            converged = false, hit_bound = true)
        competitive(c; kwargs...) = HSquared._arc1_raw_competitor_is_competitive(c, best; kwargs...)
        # the reviewed case: 1.443e-8 below at its end, 0.978e-8 below at its best
        @test !competitive(failed(best - 9.78e-9; terminal = best - 1.443e-8))
        @test !competitive(failed(best))
        @test !competitive(failed(best - 1.0))
        @test !competitive(failed(best + 5e-9))
        # genuinely better by more than the tolerance still blocks
        @test competitive(failed(best + 2e-8))
        @test competitive(failed(best + 1e-3; terminal = best - 1.0))
        centred(max_valid) = merge(failed(-1.0), (centered_loglik = max_valid,
            max_valid_centered_loglik = max_valid, centering_ve = 0.7))
        @test !competitive(centred(best - 5e-9); centering_ve = 0.7)
        @test !competitive(centred(best); centering_ve = 0.7)
        @test competitive(centred(best + 2e-8); centering_ve = 0.7)
        @test !competitive(centred(best + 2e-8); centering_ve = 0.8)  # wrong tag is not evidence

        # End to end through the nuisance search, with one start replaced by a
        # failed bound-hit record whose best evaluation is set by the test.
        d = AFP.data(; m = 14, seed = 2)
        c = AFP.context(d); s0 = AFP.s0_of(c); fixed = 0.3 * s0
        clean = HSquared._arc1_raw_nuisance(c, :additive_variance, fixed, s0)
        @test clean.status === :ok
        records = Any[]
        HSquared._arc1_raw_nuisance(c, :additive_variance, fixed, s0;
            bfgs_runner = (args...) -> (push!(records,
                HSquared._arc1_bfgs_candidate(args...)); records[end]))
        worst = argmin([r.loglik for r in records])
        @test records[worst].loglik < clean.loglik - 1e-6 ||
              count(r -> r.loglik >= clean.loglik - 1e-9, records) >= 2
        function with_failed_start(offset)
            calls = Ref(0)
            runner = (args...) -> begin
                calls[] += 1
                record = HSquared._arc1_bfgs_candidate(args...)
                calls[] == worst || return record
                merge(record, (converged = false, hit_bound = true,
                    loglik = min(record.loglik, clean.loglik - 1.0),
                    max_valid_loglik = clean.loglik + offset,
                    hit_bound_components = [(component = 3, side = :lower,
                        value = record.components[3], log_value = log(record.components[3]))]))
            end
            HSquared._arc1_raw_nuisance(c, :additive_variance, fixed, s0; bfgs_runner = runner)
        end
        below = with_failed_start(-5e-9)
        @test below.status === :ok
        @test below.loglik ≈ clean.loglik atol = 1e-9
        @test with_failed_start(-1e-3).status === :ok
        above = with_failed_start(1e-6)
        @test above.status === :nuisance_unresolved
        @test above.nuisance_statuses[1].unresolved_competitor
    end

    @testset "C. a zero face that wins must not have the likelihood rising off it" begin
        # Every start is replaced by a failed bound-hit record on the face
        # V_pe = 0, tied with that exact face. The true optimum is interior.
        d = AFP.data(; m = 20, seed = 2)
        c = AFP.context(d); s0 = AFP.s0_of(c); fixed = 0.05 * s0
        clean = HSquared._arc1_raw_nuisance(c, :additive_variance, fixed, s0)
        clean_best = clean.nuisance_statuses[1].best_certified.components
        @test clean.status === :ok
        @test clean_best[2] > 0.1 * s0
        @test AFP.dense_reml(d.y, d.X, d.Z, d.A, clean_best) ≈ clean.loglik atol = 1e-8
        function on_wrong_face(cc, base, free, start, s)
            record = HSquared._arc1_bfgs_candidate(cc, base, [3], [start[2]], s)
            w = copy(record.components); w[2] = s0 * 2.0^-40
            ll = HSquared._arc1_profile_reml(cc, w...).loglik
            merge(record, (components = w, free_indices = [2, 3], loglik = ll,
                max_valid_loglik = ll, converged = false, hit_bound = true,
                finite_difference_errors = Dict(2 => 0.0, 3 => 0.0),
                hit_bound_components = [(component = 2, side = :lower, value = w[2],
                    log_value = log(w[2]))]))
        end
        doctored = HSquared._arc1_raw_nuisance(c, :additive_variance, fixed, s0;
            bfgs_runner = on_wrong_face)
        # the face value is far below the profile value, so it must not be "ok"
        @test doctored.loglik < clean.loglik - 1.0
        @test doctored.status === :nuisance_unresolved
        @test doctored.nuisance_statuses[1].winner_zero_face_not_stationary
        @test !clean.nuisance_statuses[1].winner_zero_face_not_stationary
    end

    @testset "C. the first-order check on a winning zero face" begin
        rises = HSquared._arc1_winning_zero_face_rises
        face(i, g) = (kind = :exact_zero_face, zero_index = i,
            one_sided_objective_gradient = g)
        corner(g) = (kind = :exact_zero_intersection, one_sided_objective_gradient = g)
        on_face(i) = (producer_zero_index = i, optimizer_status = "ok")
        at_corner = (optimizer_status = "exact_zero_intersection",)
        s0 = 2.0; flat = corner([0.0, 0.0, 0.0])
        # derivative of -loglik/df off the face: positive means the face is a maximum
        @test !rises(on_face(1), [face(1, 0.3), face(2, -1e-3)], flat, [1, 2], s0)
        @test rises(on_face(2), [face(1, 0.3), face(2, -1e-3)], flat, [1, 2], s0)
        # the undecidable band keeps the face; just outside it does not
        @test !rises(on_face(2), [face(2, -4e-6 / s0)], flat, [1, 2], s0)
        @test !rises(on_face(2), [face(2, 0.0)], flat, [1, 2], s0)
        @test rises(on_face(2), [face(2, -6e-6 / s0)], flat, [1, 2], s0)
        # a derivative that cannot be checked, or a missing face record, refuses
        @test rises(on_face(2), [face(2, NaN)], flat, [1, 2], s0)
        @test rises(on_face(2), [face(1, 0.3)], flat, [1, 2], s0)
        # an interior or separately certified winner is not this check's business
        @test !rises((optimizer_status = "converged",), [face(2, -1.0)], flat, [1, 2], s0)
        # the corner: only the nuisance components count, not the fixed target
        @test !rises(at_corner, Any[], corner([0.1, 0.2, -9.0]), [1, 2], s0)
        @test rises(at_corner, Any[], corner([0.1, -1e-3, 0.0]), [1, 2], s0)
        @test rises(at_corner, Any[], corner([NaN, 0.2, 0.0]), [1, 2], s0)
    end

    @testset "C. a start that stops on the flat shoulder beside a zero face must not win" begin
        # The optimizer works in log(theta), where the gradient is
        # theta * dq/dtheta. Next to theta = 0 that is tiny however steeply the
        # likelihood rises, so a real optimizer run begun at theta = t * s0
        # reports "converged" where it started. Here one such start beats the
        # wrong face by a hair and every other start is put on that face.
        d = AFP.data(; m = 20, seed = 2)
        c = AFP.context(d); s0 = AFP.s0_of(c); fixed = 0.05 * s0
        clean = HSquared._arc1_raw_nuisance(c, :additive_variance, fixed, s0)
        @test clean.status === :ok
        @test !clean.nuisance_statuses[1].winner_probe_found_higher
        for t in (1e-8, 1e-10)
            calls = Ref(0); shoulder = Ref{Any}(nothing)
            function runner(cc, base, free, start, s)
                calls[] += 1
                record = HSquared._arc1_bfgs_candidate(cc, base, [3], [start[2]], s)
                w = copy(record.components)
                if calls[] == 1
                    shoulder[] = HSquared._arc1_bfgs_candidate(cc, base, free, [t * s, w[3]], s)
                    return shoulder[]
                end
                w[2] = s0 * 2.0^-40
                ll = HSquared._arc1_profile_reml(cc, w...).loglik
                merge(record, (components = w, free_indices = [2, 3], loglik = ll,
                    max_valid_loglik = ll, converged = false, hit_bound = true,
                    finite_difference_errors = Dict(2 => 0.0, 3 => 0.0),
                    hit_bound_components = [(component = 2, side = :lower, value = w[2],
                        log_value = log(w[2]))]))
            end
            doctored = HSquared._arc1_raw_nuisance(c, :additive_variance, fixed, s0;
                bfgs_runner = runner)
            @test shoulder[].converged
            @test 0 < shoulder[].components[2] < 1e-7 * s0
            @test doctored.nuisance_statuses[1].best_certified.components[2] ==
                  shoulder[].components[2]
            @test doctored.loglik < clean.loglik - 1.0
            @test doctored.status === :nuisance_unresolved
            @test doctored.nuisance_statuses[1].winner_probe_found_higher
        end
    end

    @testset "C. the probe off the winning optimum" begin
        probe = HSquared._arc1_winner_probe_finds_higher
        s0 = 2.0
        # a concave score with its maximum at (0.5, 0.3) * s0 in the nuisance
        score(w) = -((w[1] / s0 - 0.5)^2 + (w[2] / s0 - 0.3)^2)
        at(a, b) = [a * s0, b * s0, 7.0]
        @test !probe(at(0.5, 0.3), score(at(0.5, 0.3)), [1, 2], s0, score)
        # a winner beside the face theta_2 = 0, and one on it, are both below
        @test probe(at(0.5, 1e-10), score(at(0.5, 1e-10)), [1, 2], s0, score)
        @test probe(at(0.5, 0.0), score(at(0.5, 0.0)), [1, 2], s0, score)
        # only the nuisance components are moved, never the fixed target
        @test !probe(at(0.5, 0.3), score(at(0.5, 0.3)), [1, 2], s0,
            w -> w[3] == 7.0 ? score(w) : 1e9)
        # a gain within the 1e-8 comparison tolerance is not evidence
        shallow(w) = 1e-9 * score(w)
        @test !probe(at(0.5, 0.0), shallow(at(0.5, 0.0)), [1, 2], s0, shallow)
        # an evaluation that is not valid is ignored; a winner that cannot be
        # read refuses
        @test !probe(at(0.5, 0.0), score(at(0.5, 0.0)), [1, 2], s0, w -> NaN)
        @test probe([0.5, NaN, 7.0], 0.0, [1, 2], s0, score)
        @test probe(at(0.5, 0.3), NaN, [1, 2], s0, score)
    end

    @testset "B. the units of y do not change whether a nuisance point resolves" begin
        d = AFP.data(; m = 16, va = 0.4, vpe = 0.0, seed = 13)
        for multiple in (0.0030121305183748847, 0.005154327776456619)
            results = map((1.0, 1e-3, 1e3)) do k
                c = HSquared._arc1_profile_context(k .* d.y, d.X, d.Z, d.Ainv)
                s0 = AFP.s0_of(c)
                r = HSquared._arc1_raw_nuisance(c, :additive_variance, multiple * s0, s0)
                # y -> k y and theta -> k^2 theta shift the likelihood by -df log(k)
                (; status = r.status, loglik = r.loglik + c.residual_df * log(k),
                   best = r.nuisance_statuses[1].best_certified.components ./ s0)
            end
            @test all(r -> r.status === :ok, results)
            @test results[2].loglik ≈ results[1].loglik atol = 1e-9
            @test results[3].loglik ≈ results[1].loglik atol = 1e-9
            @test results[2].best ≈ results[1].best rtol = 1e-5
            @test results[3].best ≈ results[1].best rtol = 1e-5
        end
    end

    @testset "D. v2 and v3 resolve residual-variance points that v1 resolves" begin
        d = AFP.data(; m = 20, seed = 1)
        c = AFP.context(d); s0 = AFP.s0_of(c)
        @test HSquared._arc1_profile_fixed_ve_centering_eligible(c, 3, s0)
        cases = ((:arc1_profile_v2, 3.0), (:arc1_profile_v2, 30.0),
            (:arc1_profile_v3, 1.4142135623730951))
        for (version, multiple) in cases
            @testset "$version at Ve = $multiple s0" begin
                fixed = multiple * s0
                reference = HSquared._arc1_raw_nuisance(c, :residual_variance, fixed, s0;
                    method_version = :arc1_profile_v1)
                result = HSquared._arc1_raw_nuisance(c, :residual_variance, fixed, s0;
                    method_version = version)
                @test reference.status === :ok
                @test result.status === :ok
                @test result.loglik ≈ reference.loglik atol = 1e-8
                gap = AFP.oracle_gap(d, s0, fixed, result)
                @test abs(gap.at_best) <= 1e-8
                @test gap.above <= 1e-8
            end
        end
    end

    @testset "D. the v3 corner certificate keeps shared faces out of the candidate maximum" begin
        full, centred = Ref(-5.0), Ref(-6.0)
        shared_face = (zero_index = 1, status = :ok, components = [0.0, 0.2, 1.0],
            loglik = -1.0, centered_loglik = -2.0, max_valid_loglik = -1.0,
            max_valid_centered_loglik = -2.0, centering_ve = 1.0)
        refused = HSquared._arc1_profile_v3_double_zero_corner_certificate(
            (loglik = -5.0,), (loglik = -5.0,), 3, 1.0, 10, [shared_face],
            (status = :ok, components = [0.0, 0.0, 1.0], loglik = -1.5,
                centered_loglik = -2.5, centering_ve = 1.0),
            (status = :face_likelihood_mismatch,), identity, identity, identity, 1.0;
            maximum_seen = full, centered_maximum_seen = centred)
        @test refused.status !== :resolved_double_zero_corner
        @test full[] == -5.0
        @test centred[] == -6.0
        @test refused.max_valid_loglik == -5.0
        @test refused.max_valid_centered_loglik == -6.0
    end

    @testset "E. points that failed starts used to refuse, with a dense reference" begin
        # (1) A covariate that varies within animal and a very small Ve: the
        # likelihood is about -4e6, where one floating-point step is 1e-9, so
        # failed starts sit at or just below the certified best.
        d = AFP.data(; m = 20, seed = 2, X = :within)
        c = AFP.context(d); s0 = AFP.s0_of(c); fixed = 9.5367431640625e-7 * s0
        tiny = HSquared._arc1_raw_nuisance(c, :residual_variance, fixed, s0)
        @test tiny.status === :ok
        gap = AFP.oracle_gap(d, s0, fixed, tiny)
        @test abs(gap.at_best) <= 1e-12 * abs(tiny.loglik)
        @test gap.above <= 1e-12 * abs(tiny.loglik)

        # (2) Ve next to the value where the derivative off the Va = Vpe = 0
        # corner in the Va direction crosses zero (found by bisection, about
        # 1.8607626 s0 for this dataset). The certificate cannot decide the sign
        # there; the reported value must still be the supremum to within 1e-8.
        d = AFP.data(; m = 24, va = 0.3, vpe = 0.3, seed = 1, X = :within)
        c = AFP.context(d); s0 = AFP.s0_of(c)
        for multiple in (1.860760772588466,)
            fixed = multiple * s0
            derivative = s0 * HSquared._arc1_profile_objective_gradient(c,
                [0.0, 0.0, fixed]).component_gradient[1]
            @test abs(derivative) < 5e-6
            for version in (:arc1_profile_v1, :arc1_profile_v2)
                near = HSquared._arc1_raw_nuisance(c, :residual_variance, fixed, s0;
                    method_version = version)
                @test near.status === :ok
                gap = AFP.oracle_gap(d, s0, fixed, near)
                @test abs(gap.at_best) <= 1e-8
                @test gap.above <= 1e-8
            end
        end
    end

    @testset "E. the stored design determinant is still checked in full" begin
        d = AFP.data(; m = 10, seed = 4, X = :between)
        c = AFP.context(d)
        @test HSquared._arc1_profile_v4_design_data_matches(c.transformed_design,
            c.profile_v4_design_data)
        forged = merge(c.profile_v4_design_data, (; determinant = big(1) // big(1)))
        @test !HSquared._arc1_profile_v4_design_data_matches(c.transformed_design, forged)
        # the likelihood constant and the tail bound share the exact determinant
        @test c.design_logabsdet ≈ logdet(c.transformed_design' * c.transformed_design) / 2 atol = 1e-10
    end
end
