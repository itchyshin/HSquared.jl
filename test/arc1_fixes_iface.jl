using Test
using HSquared
using LinearAlgebra

# Regression tests for the Arc 1 profile-search review findings:
#   A. a failed point fit must not return numbers;
#   B. Va and Vpe that cannot be separated must be named, not estimated;
#   C. an accepted variance endpoint must solve the cutoff equation;
#   D. arc1_confint must be able to detect intervals from another point fit.
# All data are deterministic (no random number generator), N <= 40 records.

module Arc1FixesIfaceData
using HSquared, LinearAlgebra

# Independent dense REML log-likelihood without the 2 pi term.
function dense_reml(y, X, Z, A, c)
    V = Symmetric(c[1] * Z * A * Z' + c[2] * Z * Z' + c[3] * I(length(y)))
    F = cholesky(V; check = false)
    issuccess(F) || return -Inf
    M = cholesky(Symmetric(X' * (F \ X)); check = false)
    issuccess(M) || return -Inf
    r = y - X * (M \ (X' * (F \ y)))
    return -0.5 * (logdet(F) + logdet(M) + dot(r, F \ r))
end

pair_incidence(n) = kron(Matrix(1.0I, n, n), ones(2))

# Six founders and fourteen offspring in several full- and half-sib families.
function related_pedigree()
    ids = ["a$i" for i in 1:20]
    sire, dam = fill("0", 20), fill("0", 20)
    for i in 7:20
        sire[i] = "a$(1 + i % 3)"
        dam[i] = "a$(4 + (i ÷ 3) % 3)"
    end
    return normalize_pedigree(ids, sire, dam)
end

function related_data(; shift = 0.0)
    ped = related_pedigree()
    n = length(ped.ids)
    A = inv(Matrix(pedigree_inverse(ped)))
    g1 = [1.3 * sin(2.1i + 0.3 + shift) for i in 1:n]
    g2 = [0.7 * cos(3.7i + shift) for i in 1:n]
    Z = pair_incidence(n)
    e = [0.8 * sin(5.3k + 1.1 + 2shift) for k in 1:2n]
    y = Z * (cholesky(Symmetric(A)).L * g1 + g2) + e .+ 3
    return (; ped, y, X = ones(2n, 1), Z, A)
end

function unrelated_data()
    n = 15
    ped = normalize_pedigree(["u$i" for i in 1:n], fill("0", n), fill("0", n))
    Z = pair_incidence(n)
    u = [1.5 * sin(1.7i) for i in 1:n]
    e = [0.6 * cos(2.3k + 0.4) for k in 1:2n]
    return (; ped, y = Z * u + e .+ 2, X = ones(2n, 1), Z, A = Matrix(1.0I, n, n))
end

# One full-sib family; the two parents have no records.
function fullsib_data()
    n = 12
    ids = vcat("s", "d", ["o$i" for i in 1:n])
    ped = normalize_pedigree(ids, vcat("0", "0", fill("s", n)), vcat("0", "0", fill("d", n)))
    Z = hcat(zeros(2n, 2), pair_incidence(n))
    u = [1.2 * sin(1.3i + 0.2) for i in 1:n]
    e = [0.7 * cos(2.9k) for k in 1:2n]
    A = inv(Matrix(pedigree_inverse(ped)))
    return (; ped, y = Z[:, 3:end] * u + e, X = ones(2n, 1), Z, A)
end
end # module

@testset "Arc1 interface fixes" begin
    D = Arc1FixesIfaceData
    H = HSquared
    targets = (:additive_variance, :permanent_environment_variance,
               :residual_variance, :heritability, :repeatability)
    rowof(rows, name) = only(filter(r -> r.estimand == name && r.segment == 1, rows))

    related = D.related_data()
    # A complete five-target profile takes over a minute, so the fully
    # identified end-to-end fit runs only on request. The default tests use
    # the two partially identified designs, which profile one or two targets.
    full = get(ENV, "HSQUARED_ARC1_FIXES_FULL", "") == "1"
    unrelated = D.unrelated_data()
    unrelated_result = arc1_profile_repeatability(unrelated.y, unrelated.X,
        unrelated.Z, unrelated.ped)
    fullsib = D.fullsib_data()
    fullsib_result = arc1_profile_repeatability(fullsib.y, fullsib.X, fullsib.Z, fullsib.ped)

    @testset "A. failed point fit returns no numbers" begin
        # Exactly duplicated paired records: the residual variance estimate is
        # zero, outside the model's positive floor, so no start is certified.
        n = length(related.ped.ids)
        y = related.Z * (cholesky(Symmetric(related.A)).L * [sin(1.9i) for i in 1:n])
        result = arc1_profile_repeatability(y, related.X, related.Z, related.ped)
        @test result.point_fit_status == :point_fit_unconverged
        @test result.point_fit === nothing
        @test result.point_estimates === nothing
        @test result.point_identity === nothing
        @test result.point_fit_candidate !== nothing
        @test hasproperty(result.point_fit_candidate, :components)
        rows = arc1_confint(result)
        @test length(rows) == 5
        @test all(r -> ismissing(r.estimate), rows)
        @test all(r -> !r.formed && ismissing(r.lower) && ismissing(r.upper), rows)
        @test all(r -> r.status == "point_fit_unconverged", rows)
        @test all(t -> isnan(result.targets[t].estimate), targets)

        # The residual-only corner is a maximiser only when the likelihood does
        # not increase into the interior (first-order condition). Here the
        # animal signal is strong, so the corner must not be marked converged.
        context = H._arc1_profile_context(related.y, related.X, related.Z,
            pedigree_inverse(related.ped))
        beta = related.X \ related.y
        s0 = sum(abs2, related.y - related.X * beta) / (length(related.y) - 1)
        fit = H._arc1_point_fit(context, s0)
        corner = only(filter(c -> c.optimizer_status == "analytic_residual_only", fit.candidates))
        @test !corner.converged
        @test fit.status == :ok
        @test fit.fit !== nothing && fit.fit.loglik > corner.loglik
    end

    @testset "B. Va and Vpe that cannot be separated" begin
        # Unrelated animals: A = I, so Va and Vpe enter only through their sum.
        d = unrelated
        context = H._arc1_profile_context(d.y, d.X, d.Z, pedigree_inverse(d.ped))
        ident = H._arc1_profile_identifiability(context)
        @test ident.status == :va_vpe_not_identified
        @test ident.rank == 2
        null = vec(ident.null_space)
        @test abs(dot(null, [1, -1, 0])) / sqrt(2) ≈ 1 atol = 1e-10
        @test !ident.identified[:additive_variance]
        @test !ident.identified[:permanent_environment_variance]
        @test !ident.identified[:heritability]
        @test ident.identified[:residual_variance]
        @test ident.identified[:repeatability]
        # The derivation, checked against an independent dense likelihood.
        base = [0.4, 0.9, 0.5]
        @test D.dense_reml(d.y, d.X, d.Z, d.A, base) ≈
              D.dense_reml(d.y, d.X, d.Z, d.A, base + 0.7 * [1, -1, 0]) rtol = 1e-12

        result = unrelated_result
        @test result.point_fit_status == :va_vpe_not_identified
        @test result.identifiability.status == :va_vpe_not_identified
        @test result.point_fit === nothing
        @test result.point_fit_candidate !== nothing
        est = result.point_estimates
        @test ismissing(est.additive_variance)
        @test ismissing(est.permanent_environment_variance)
        @test ismissing(est.heritability)
        # Balanced one-way analysis of variance gives the identified parts in
        # closed form: Ve = within mean square, Va + Vpe = (MSB - MSW) / 2.
        m = length(d.ped.ids)
        pairs_y = reshape(d.y, 2, m)
        msw = sum(abs2, pairs_y[1, :] - pairs_y[2, :]) / 2 / m
        means = vec(sum(pairs_y; dims = 1)) / 2
        msb = 2 * sum(abs2, means .- sum(means) / m) / (m - 1)
        @test msb > msw
        @test est.residual_variance ≈ msw rtol = 1e-5
        @test est.repeatability ≈ ((msb - msw) / 2) / ((msb - msw) / 2 + msw) rtol = 1e-5
        rows = arc1_confint(result)
        for name in ("additive_variance", "permanent_environment_variance", "heritability")
            row = rowof(rows, name)
            @test ismissing(row.estimate) && ismissing(row.lower) && ismissing(row.upper)
            @test !row.formed
            @test row.status == "va_vpe_not_identified"
        end
        for name in ("residual_variance", "repeatability")
            row = rowof(rows, name)
            @test row.estimate isa Float64 && isfinite(row.estimate)
            @test row.status != "va_vpe_not_identified"
            row.formed && @test row.lower <= row.estimate <= row.upper
        end
        println("arc1 fixes B unrelated rows: ",
            [(r.estimand, r.estimate, r.lower, r.upper, r.status) for r in rows])

        # One full-sib family with an intercept: A = I/2 + J/2 on the records'
        # animals and the intercept absorbs J, so only Va/2 + Vpe is
        # identified. Va + Vpe is not, hence repeatability is withheld too.
        f = fullsib
        fcontext = H._arc1_profile_context(f.y, f.X, f.Z, pedigree_inverse(f.ped))
        fident = H._arc1_profile_identifiability(fcontext)
        @test fident.status == :va_vpe_not_identified
        fnull = vec(fident.null_space)
        @test abs(dot(fnull, [1, -0.5, 0])) / norm([1, -0.5, 0]) ≈ 1 atol = 1e-10
        @test fident.identified[:residual_variance]
        @test !fident.identified[:repeatability]
        @test !fident.identified[:heritability]
        @test D.dense_reml(f.y, f.X, f.Z, f.A, base) ≈
              D.dense_reml(f.y, f.X, f.Z, f.A, base + 0.6 * [1, -0.5, 0]) rtol = 1e-12
        fresult = fullsib_result
        @test fresult.point_fit_status == :va_vpe_not_identified
        @test fresult.point_fit === nothing
        @test ismissing(fresult.point_estimates.repeatability)
        @test ismissing(fresult.point_estimates.heritability)
        @test isfinite(fresult.point_estimates.residual_variance)
        frows = arc1_confint(fresult)
        @test rowof(frows, "repeatability").status == "va_vpe_not_identified"
        @test ismissing(rowof(frows, "heritability").estimate)
        println("arc1 fixes B full-sib rows: ",
            [(r.estimand, r.estimate, r.lower, r.upper, r.status) for r in frows])

        # A within-pair contrast for every animal absorbs all within-animal
        # information: only Va and 2 Vpe + Ve remain, so the residual is not
        # identified and nothing is estimated.
        n = length(related.ped.ids)
        contrast = kron(Matrix(1.0I, n, n), [1.0, -1.0])
        ccontext = H._arc1_profile_context(related.y, contrast, related.Z,
            pedigree_inverse(related.ped))
        cident = H._arc1_profile_identifiability(ccontext)
        @test cident.status == :residual_not_identified
        @test abs(dot(vec(cident.null_space), [0, 1, -2])) / sqrt(5) ≈ 1 atol = 1e-10
        cresult = arc1_profile_repeatability(related.y, contrast, related.Z, related.ped)
        @test cresult.point_fit_status == :residual_not_identified
        @test cresult.point_fit === nothing && cresult.point_estimates === nothing
        crows = arc1_confint(cresult)
        @test all(r -> ismissing(r.estimate) && !r.formed &&
                       r.status == "residual_not_identified", crows)

        # A pedigree with several families is identified and is not changed.
        rident = H._arc1_profile_identifiability(H._arc1_profile_context(
            related.y, related.X, related.Z, pedigree_inverse(related.ped)))
        @test rident.status == :identified && rident.rank == 3
        @test all(values(rident.identified))
    end

    @testset "C. variance endpoints solve the cutoff equation" begin
        cutoff = 3.841458820694124
        state() = H._Arc1ProfileState((; method_version = :arc1_profile_v1), 1.0, 0.0,
            Dict{Symbol,Dict{Float64,Any}}(), Dict{Symbol,Int}(), 0.0, Any[],
            :arc1_profile_v1)
        evaluator(score) = x -> (loglik = -(score(x) + cutoff) / 2, status = :ok,
            nuisance_statuses = Any[], max_valid_loglik = -Inf)
        # Log-quadratic profile with true interval [e, 9e] and estimate 3e, on
        # a unit residual scale: the small endpoints are far below 1e-6 * s0.
        for e in (1e-7, 1e-6, 1e-4, 1e-1)
            score = x -> x == 0 ? Inf : cutoff * ((log(x / 3e) / log(3))^2 - 1)
            found = H._arc1_target_search(state(), :residual_variance, 3e;
                profile_evaluator = evaluator(score))
            @test found.formed
            lower, upper = only(found.confidence_set)
            @test lower ≈ e rtol = 2e-6
            @test upper ≈ 9e rtol = 2e-6
            @test abs(score(lower)) <= 1e-4
            @test abs(score(upper)) <= 1e-4
        end

        # A root is accepted only when the score there is close to zero.
        steep = x -> 1e6 * (x - 0.3)
        scan = H._arc1_segments_from_scores([0.0, 1.0], [steep(0.0), steep(1.0)], steep;
            tolerance = 1e-3, score_tolerance = 1e-4)
        @test scan.status == :ok
        @test abs(steep(only(scan.roots))) <= 1e-4
        # A jump across zero is not a solution of the cutoff equation.
        jump = x -> x < 0.3 ? -1.0 : 1.0
        jump_scan = H._arc1_segments_from_scores([0.0, 1.0], [-1.0, 1.0], jump;
            tolerance = 1e-3, score_tolerance = 1e-4)
        @test jump_scan.status == :unresolved_search
        @test isempty(jump_scan.segments)
        # Relative width: the bracket must be narrow relative to the root.
        rel = x -> log(x / 2.5e-9)
        rel_scan = H._arc1_segments_from_scores([1e-9, 1e-8], [rel(1e-9), rel(1e-8)], rel;
            tolerance = 1e-30, relative_tolerance = 1e-6)
        @test only(rel_scan.roots) ≈ 2.5e-9 rtol = 1e-6
        # Without the new keywords the scan behaves as before.
        old = H._arc1_segments_from_scores([0.0, 1.0], [-1.0, 1.0], jump; tolerance = 1e-3)
        @test old.status == :ok

        # Formed variance endpoints of a real fit satisfy the score bound.
        residual = unrelated_result.targets[:residual_variance]
        @test residual.formed
        @test length(residual.root_scores) == 2
        @test all(score -> abs(score) <= 1e-4, residual.root_scores)
    end

    @testset "D. intervals carry the identity of their point fit" begin
        result, rows = unrelated_result, arc1_confint(unrelated_result)
        searched = (:residual_variance, :repeatability)
        @test result.point_identity isa String
        @test result.point_identity == result.reference_point_identity
        @test all(t -> result.targets[t].point_identity == result.point_identity, searched)
        formed = filter(r -> r.formed, rows)
        @test !isempty(formed)
        @test all(r -> r.lower <= r.estimate <= r.upper, formed)

        # A confidence set that does not contain its own estimate is rejected.
        spliced = merge(result, (; targets = Dict(k =>
            merge(v, (; confidence_set = [(0.9, 0.95)])) for (k, v) in result.targets)))
        @test_throws ArgumentError arc1_confint(spliced)

        # A point and its estimates from another analysis are rejected.
        other = fullsib_result
        @test other.point_identity isa String
        @test other.point_identity != result.point_identity
        swapped_point = merge(result, (; point_fit_candidate = other.point_fit_candidate,
            point_estimates = other.point_estimates,
            point_identity = other.point_identity,
            reference_point_identity = other.reference_point_identity))
        @test_throws ArgumentError arc1_confint(swapped_point)
        # Intervals from another analysis under this result's point.
        swapped_targets = merge(result, (; targets = other.targets))
        @test_throws ArgumentError arc1_confint(swapped_targets)
        @test isequal(arc1_confint(result), rows)
    end

    @testset "E. a point that cannot be re-evaluated gives refused rows" begin
        # The interface re-evaluates the optimizer's point to get beta and the
        # named components. If that fails, nothing computed against the point
        # may be reported: every row is refused, with no estimate and no
        # stored identity left behind for arc1_confint to trip over.
        result = unrelated_result
        @test any(v -> v.formed, values(result.targets))
        failure = (; fit = nothing, candidate = result.point_fit_candidate,
            status = :reevaluation_failed, reason = "forced by the test")
        failed = H._arc1_interface_profile_result(result, failure, result.method_version)
        @test failed.point_fit_status == :point_fit_unconverged
        @test failed.point_fit === nothing
        @test failed.point_estimates === nothing
        @test failed.point_identity === nothing
        @test failed.point_fit_materialization_status == :reevaluation_failed
        @test all(v -> !v.formed && v.confidence_set === nothing &&
            v.status == :point_fit_unconverged && v.point_identity === nothing &&
            isnan(v.estimate), values(failed.targets))
        rows = arc1_confint(failed)
        @test length(rows) == 5
        @test all(r -> !r.formed && ismissing(r.estimate) && ismissing(r.lower) &&
            ismissing(r.upper) && r.status == "point_fit_unconverged", rows)

        # A failure status together with a formed interval is not a state the
        # engine produces. arc1_confint refuses it; it does not release the
        # interval of a fit that failed.
        inconsistent = merge(result, (; point_fit_status = :point_fit_unconverged))
        @test_throws ArgumentError arc1_confint(inconsistent)
        @test_throws ArgumentError arc1_confint(
            merge(result, (; point_fit_status = :residual_not_identified)))
    end

    full && @testset "fully identified end-to-end fit" begin
        result = arc1_profile_repeatability(related.y, related.X, related.Z, related.ped)
        rows = arc1_confint(result)
        @test result.point_fit_status == :ok
        @test result.identifiability.status == :identified
        @test result.point_fit !== nothing
        @test all(t -> isfinite(getproperty(result.point_estimates, t)), targets)
        @test result.point_identity == result.reference_point_identity
        @test all(t -> result.targets[t].point_identity == result.point_identity, targets)
        @test all(r -> r.formed && r.lower <= r.estimate <= r.upper, rows)
        for target in (:additive_variance, :permanent_environment_variance, :residual_variance)
            @test all(score -> abs(score) <= 1e-4, result.targets[target].root_scores)
        end
        println("arc1 fixes full rows: ",
            [(r.estimand, r.estimate, r.lower, r.upper, r.status) for r in rows])
        spliced = merge(result, (; targets = Dict(k =>
            merge(v, (; confidence_set = [(0.9, 0.95)])) for (k, v) in result.targets)))
        @test_throws ArgumentError arc1_confint(spliced)
    end
end
