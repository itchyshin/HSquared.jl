# Regression tests for the Arc 1 factor-analytic review findings (2026-12-23).
# Each testset names the defect it pins. The data are one fixed 40-animal
# four-trait dataset (25 offspring of 5 sires and 10 dams), embedded so the
# tests do not depend on a random-number stream.
using HSquared, Test, LinearAlgebra

const _ARC1_FIXFA_Y63 = [
    0.4455530614 1.0387581944 3.3328785471 3.8309455018
    -1.0830453334 1.3719178540 3.1504591453 4.2189295862
    1.6273404153 1.8826856121 2.5742997701 4.4394921578
    0.1054944488 1.7114563349 3.4833628967 4.1171809994
    1.0736641576 0.2444959056 2.7206929024 2.0376103303
    0.2661644785 2.6916361920 2.6129271784 3.9734634383
    1.7552857488 1.5474862405 3.3965011192 4.3910121076
    1.4473847293 2.2483758501 2.8026863054 4.6642228590
    0.9842723264 3.1251588619 2.5559714946 5.6482590837
    1.1773864919 1.2337489359 3.6032513103 4.0466726400
    2.2715131176 1.0998642586 3.2672373606 3.3041722528
    1.0568254790 0.3826349919 2.7573142946 4.3695662962
    2.2906756288 2.6714252649 3.5117164713 4.7953457096
    0.7145088963 1.0958552462 2.6851058077 2.9183118338
    0.3818468424 1.6270749514 2.7696098476 5.2259843606
    0.0396635814 1.4481218792 2.5321739623 3.5212832693
    0.8895742350 3.9737844313 2.4344506198 5.7861518446
    2.2474299910 1.5769721644 2.9228206413 5.0081321194
    0.9410174170 2.4952703709 2.4986656016 4.2295099545
    0.9709412488 1.6767813455 3.5436226145 3.9698187012
    1.5565014236 2.3198515201 2.4702224712 3.4454656666
    -0.2448439444 1.4623419921 2.0293089617 4.4954404357
    2.0886973162 2.7788540169 4.9657533847 5.0085665580
    -0.5078738336 2.7082563646 3.6318231733 4.7326205945
    1.0952835579 2.3581620135 3.3907752454 4.5750534514
    -0.4107981624 0.6285709754 1.4219517441 2.9484267115
    1.8444558577 0.8842571327 2.0920325078 4.2484628021
    -0.2581082530 0.2013249507 2.7272599550 2.6909461067
    0.3963899913 2.0039693002 3.1860044152 5.8318588144
    -0.0250240665 1.5434231153 3.1120134039 4.0357015946
    1.2373019585 1.5950062595 4.5325152610 4.3171442794
    0.5752199948 1.6060273597 2.3778303803 3.3969924868
    1.6291856524 2.9987749548 4.8763325931 6.0808719491
    -1.8032431563 -0.1950018667 1.1622108781 2.0585839570
    1.9900524525 2.0220187160 3.3255440696 3.0884589553
    0.5658566645 0.8989505126 3.0291727808 4.2163542347
    0.5098975765 1.0524349709 2.5077080251 3.8625726538
    0.9705693395 2.9478222448 3.2397389295 3.0257300093
    1.7413273422 3.2892867988 3.0965601078 3.7182535910
    -0.6558995009 0.5575828568 3.1399290097 3.7220080611]

function _arc1_fixfa_pedigree()
    ids = ["a$i" for i in 1:40]
    sire = fill("0", 15); dam = fill("0", 15)
    for o in 1:25
        push!(sire, "a$(mod1(o, 5))"); push!(dam, "a$(5 + mod1(o, 10))")
    end
    return HSquared.normalize_pedigree(ids, sire, dam)
end

function _arc1_fixfa_context(Y, ped)
    n = size(Y, 1)
    c = HSquared._fa_rank_context(Y, ones(n, 1), Matrix{Float64}(I, n, n), ped, nothing)
    spectral = HSquared._arc1_fa_spectral_context(c.Y, c.X, c.Z * c.A * transpose(c.Z)).context
    return merge(c, (; spectral))
end

_arc1_fixfa_select(Y, ped, policy; kwargs...) = HSquared._arc1_select_fa_rank(
    Y, ones(size(Y, 1), 1), Matrix{Float64}(I, size(Y, 1), size(Y, 1)), ped;
    optimizer_policy = policy, kwargs...)

@testset "Arc 1 FA review fixes" begin
    ped = _arc1_fixfa_pedigree()
    Y = _ARC1_FIXFA_Y63
    n = size(Y, 1)
    X = ones(n, 1)
    Z = Matrix{Float64}(I, n, n)
    ctx = _arc1_fixfa_context(Y, ped)
    p0, f0, f1 = HSquared._fa_rank_starts(ctx)
    schedule = HSquared._arc1_k0_start_schedule(ctx, p0)
    k0_fits = Dict(policy => [HSquared._arc1_fa_bfgs(ctx.spectral, s.params, 0;
        optimizer_policy = policy) for s in schedule] for policy in ("arc1_v1", "arc1_v2"))
    best_k0 = maximum(f.loglik for fits in values(k0_fits) for f in fits if f.accepted)
    reference = first(f for f in k0_fits["arc1_v1"] if f.accepted && f.loglik >= best_k0 - 1e-6)
    selected_v1 = _arc1_fixfa_select(Y, ped, "arc1_v1")
    selected_v2 = _arc1_fixfa_select(Y, ped, "arc1_v2")

    @testset "A: no fit is certified on the uniqueness floor while the likelihood still rises" begin
        for policy in ("arc1_v1", "arc1_v2")
            fits = k0_fits[policy]
            accepted = filter(f -> f.accepted, fits)
            @test !isempty(accepted)
            # Every certified K0 fit of this dataset is the same optimum.
            @test maximum(best_k0 - f.loglik for f in accepted) <= 1e-6
            @test all(f -> f.boundary_check.status == :ok &&
                minimum(f.boundary_check.uniqueness_scores) >= -HSquared._ARC1_FA_BOUNDARY_TOL, accepted)
        end
        # The phenotypic default start runs into the floor; it is restarted
        # from the interior and then reaches the optimum.
        default = k0_fits["arc1_v2"][4]
        @test schedule[4].start_id == :default
        @test default.boundary_restart.attempted
        @test !isempty(default.boundary_restart.uniqueness)
        @test default.accepted
        @test default.loglik ≈ best_k0 atol = 1e-6
        # A point that still violates the condition is rejected, not certified.
        stuck = copy(default.boundary_restart.origin) .* default.optimizer_coordinate_scale
        stuck_value = HSquared._arc1_fa_policy_objective_gradient(ctx.spectral, stuck, 0, "arc1_v2")
        check = HSquared._arc1_fa_boundary_check(ctx.spectral, stuck, 0, stuck_value)
        @test check.status == :failed
        @test occursin("floor", check.reason)
        assessed = HSquared._arc1_fa_assess_optimizer_result((; phat = stuck,
            optimizer_converged = true, line_search_success = true, iterations = 1,
            optimizer_status = "stuck point"), ctx.spectral, 0; optimizer_policy = "arc1_v2")
        @test !assessed.accepted
        @test assessed.optimizer_assessment_status == :boundary_optimality_failure
        @test assessed.final_gradient_inf_norm <= 1e-6
    end

    @testset "A: arc1_v2 does not select a rank from a false K0 optimum" begin
        @test selected_v1.selection_status == :selected
        @test selected_v1.selected_rank == 0
        @test selected_v1.candidate_summary[1].loglik ≈ best_k0 atol = 1e-6
        @test selected_v2.selection_status == :selected
        @test selected_v2.selected_rank == 0
        @test selected_v2.candidate_summary[1].loglik ≈ best_k0 atol = 1e-6
        @test selected_v2.criterion_difference > 0
    end

    @testset "A: zero loadings and a singular residual factor are not certified" begin
        for policy in ("arc1_v1", "arc1_v2")
            saddle = HSquared._arc1_fa_bfgs(ctx.spectral, vcat(zeros(4), reference.phat), 1;
                optimizer_policy = policy)
            @test !saddle.accepted
            @test saddle.optimizer_assessment_status == :boundary_optimality_failure
            @test saddle.boundary_check.zero_loadings
            @test saddle.boundary_check.genetic_score_min_eigenvalue < -HSquared._ARC1_FA_BOUNDARY_TOL
            start = copy(reference.phat)
            start[14] = -30.0 # last residual Cholesky diagonal: R starts singular
            singular = HSquared._arc1_fa_bfgs(ctx.spectral, start, 0; optimizer_policy = policy)
            @test !singular.accepted || singular.loglik >= best_k0 - 1e-6
            @test singular.accepted ||
                singular.boundary_check.residual_score_min_eigenvalue < -HSquared._ARC1_FA_BOUNDARY_TOL
        end
    end

    @testset "B: results do not hinge on trait units" begin
        h2 = selected_v2.selected_fit.heritability
        # Large units: same selection, heritabilities and (shifted) likelihoods.
        big = _arc1_fixfa_select(1e4 .* Y, ped, "arc1_v2")
        @test big.selection_status == :selected
        @test big.selected_rank == selected_v2.selected_rank
        @test big.selected_fit.heritability ≈ h2 atol = 2e-3
        shift = 4 * (n - 1) * log(1e4)
        @test big.candidate_summary[1].loglik + shift ≈ selected_v2.candidate_summary[1].loglik atol = 5e-3
        @test big.candidate_summary[2].loglik + shift ≈ selected_v2.candidate_summary[2].loglik atol = 5e-3
        @test count(a -> a.rank == 1 && a.eligible, big.attempts) >=
              count(a -> a.rank == 1 && a.eligible, selected_v2.attempts) - 2
        one = copy(Y); one[:, 1] .*= 1e3
        mixed = _arc1_fixfa_select(one, ped, "arc1_v1")
        @test mixed.selection_status == :selected
        @test mixed.selected_rank == selected_v1.selected_rank
        @test mixed.selected_fit.heritability ≈ selected_v1.selected_fit.heritability atol = 2e-3
        @test mixed.guard_results.better_unaccepted === false
        # The certificate does not depend on the units. Before the fix, units
        # 1000 times larger left 2 or 3 of the 6 K0 starts certified and they
        # disagreed by up to 1.5 loglik units.
        for scale in (8.0, 1000.0)
            scaled = _arc1_fixfa_context(scale .* Y, ped)
            scaled_p0 = HSquared._fa_rank_starts(scaled)[1]
            for policy in ("arc1_v1", "arc1_v2")
                fits = [HSquared._arc1_fa_bfgs(scaled.spectral, s.params, 0; optimizer_policy = policy)
                        for s in HSquared._arc1_k0_start_schedule(scaled, scaled_p0)]
                accepted = filter(f -> f.accepted, fits)
                @test length(accepted) >= count(f -> f.accepted, k0_fits[policy])
                @test maximum(f.loglik for f in accepted) - minimum(f.loglik for f in accepted) <= 1e-6
                @test all(f -> maximum(f.numerical_gradient_discrepancies) <= 5e-6, accepted)
                scale == 8.0 && @test all(f -> f.trait_scale == 8 .* k0_fits[policy][1].trait_scale, fits)
            end
        end
        # Small units: the floor would decide the genetic variance, so refuse.
        for policy in ("arc1_v1", "arc1_v2")
            tiny = _arc1_fixfa_select(1e-3 .* Y, ped, policy)
            @test tiny.selection_status == :unsupported_input
            @test tiny.selected_fit === nothing
            @test isempty(tiny.attempts)
            @test occursin("units", tiny.reason) && occursin("Rescale", tiny.reason)
            @test occursin("floor", tiny.reason)
            @test_throws ArgumentError fit_multivariate_reml(1e-3 .* Y, X, Z, ped;
                optimizer_policy = policy, genetic_structure = :factor_analytic, rank = 1)
        end
        @test HSquared._arc1_fa_unit_refusal(fill(0.1001, 4), 1:4) === nothing
        @test HSquared._arc1_fa_unit_refusal([1.0, 0.0999, 1.0, 1.0], ["a", "b", "c", "d"]) isa String
    end

    # Seams used below: real K0 fits; K1 starts return fixed points marked accepted.
    k1_fit = HSquared._fa_rank_optimizer_output(HSquared._arc1_fa_bfgs(ctx.spectral, f0, 1))
    @test k1_fit.optimizer_assessment_status == :accepted
    k0_output = Dict(s.params => HSquared._fa_rank_optimizer_output(fit)
        for (s, fit) in zip(schedule, k0_fits["arc1_v1"]))
    v1_value(params) = HSquared._arc1_fa_exact_objective_gradient(ctx.spectral, params, 1)
    accepted_output(params; objective = v1_value(params).raw_objective) =
        (; phat = copy(params), objective, converged = true, optimizer_converged = true,
           optimizer_assessment_status = :accepted, iterations = 1, optimizer_status = "seam")
    # A point part of the way to the optimum: clearly better than `lower`, and
    # its residual covariance is far from singular.
    partway = HSquared._arc1_fa_bfgs(ctx.spectral, f0, 1; iterations = 12).phat
    lower = vcat(0.9 .* partway[1:4], partway[5:end])
    @test isposdef(Symmetric(HSquared._chol_params_to_cov(partway[9:18], 4)))
    @test v1_value(partway).loglik > v1_value(lower).loglik + 1e-3
    seam(default_output, other_output) = function (spectral, x, k, name)
        k == 0 && return k0_output[x]
        return name === :default ? default_output : other_output
    end

    @testset "C: a better attempt is never dropped silently" begin
        # (1) The dense recheck misses the optimizer's value by 2e-8.
        missed = _arc1_fixfa_select(Y, ped, "arc1_v1"; attempt_runner = seam(
            accepted_output(partway; objective = v1_value(partway).raw_objective + 2e-8),
            accepted_output(lower)))
        row = only(filter(a -> a.rank == 1 && a.start_id == :default, missed.attempts))
        @test !row.eligible
        @test occursin("discrepancy", row.reason)
        @test missed.candidate_summary[2].eligible
        @test row.reevaluated_loglik > missed.candidate_summary[2].loglik + 1e-3
        @test missed.guard_results.better_unaccepted_k1 === true
        @test missed.selection_status == :unavailable
        @test occursin("better finite unaccepted K1", missed.reason)
        @test missed.start_sensitive

        # (2) The residual factor is valid but its rounded Gram matrix fails
        # isposdef. The certified K1 optimum of this dataset is such a point on
        # the reference platform; the loop keeps the test independent of that.
        singular = nothing
        for j in 0:40
            candidate = copy(k1_fit.phat)
            if j > 0
                candidate[18] = -40.0
                candidate[17] *= 1 + 1e-3 * j
            end
            if !isposdef(Symmetric(HSquared._chol_params_to_cov(candidate[9:18], 4)))
                singular = candidate
                break
            end
        end
        @test singular !== nothing
        singular_value = v1_value(singular)
        @test singular_value.status == :ok
        @test singular_value.loglik > v1_value(lower).loglik + 1e-3
        rounded = _arc1_fixfa_select(Y, ped, "arc1_v1"; attempt_runner = seam(
            accepted_output(singular), accepted_output(lower)))
        row = only(filter(a -> a.rank == 1 && a.start_id == :default, rounded.attempts))
        @test row.pd_residual === false
        @test !row.eligible
        @test row.reevaluated_loglik ≈ singular_value.loglik atol = 1e-6
        @test rounded.candidate_summary[2].eligible
        @test rounded.guard_results.better_unaccepted_k1 === true
        @test rounded.selection_status == :unavailable

        # (3) arc1_v2: an observation above the threshold whose certificate fails.
        B = ctx.Z * ctx.A * transpose(ctx.Z)
        better = Ref{Any}(nothing)
        v2_output(params, rank) = begin
            ev = HSquared._arc1_fa_v2_exact_objective_gradient(ctx.spectral, params, rank)
            (; phat = copy(params), objective = ev.raw_objective, converged = true,
               optimizer_converged = true, optimizer_assessment_status = :accepted,
               iterations = 1, optimizer_status = "seam")
        end
        runner = function (spectral, params, rank, name, observe)
            phat = rank == 0 ? reference.phat : lower
            base = HSquared._arc1_fa_v2_exact_objective_gradient(spectral, phat, rank)
            observe(phat, base)
            if rank == 1 && name === :default
                better[] = copy(partway)
                observe(better[], HSquared._arc1_fa_v2_exact_objective_gradient(spectral, better[], rank))
            end
            return v2_output(phat, rank)
        end
        certifier = function (observation)
            isequal(observation.coordinates, better[]) &&
                return (; status = :failed, independent_loglik = -Inf, discrepancy = Inf)
            ev = HSquared._arc1_fa_v2_exact_objective_gradient(ctx.spectral,
                observation.coordinates, observation.rank)
            HSquared._arc1_fa_v2_certify(ctx.Y, ctx.X, B, observation.coordinates,
                observation.rank, ev.loglik)
        end
        blocked = _arc1_fixfa_select(Y, ped, "arc1_v2"; attempt_runner = runner,
            observation_certifier = certifier)
        default = only(filter(a -> a.rank == 1 && a.start_id == :default, blocked.attempts))
        @test any(o -> isequal(o.coordinates, better[]) && o.certificate_status == :failed,
            default.optimizer_observations)
        @test blocked.guard_results.better_unaccepted_k1 === true
        @test blocked.selection_status == :unavailable
    end

    @testset "D: boundary and start flags are computed on the Arc 1 routes" begin
        for result in (selected_v1, selected_v2)
            @test result.boundary_sensitive ==
                  any(c -> c.near_floor === true, result.candidate_summary)
            ranges = [begin
                done = [a.loglik for a in result.attempts if a.rank == k &&
                        a.status == :completed && a.loglik !== nothing]
                isempty(done) ? 0.0 : maximum(done) - minimum(done)
            end for k in 0:1]
            @test result.start_sensitive == (maximum(ranges) > HSquared._FA_RANK_TAU / 2)
        end
        # A chosen fit with a uniqueness next to its floor raises the boundary
        # flag. In units 100 times larger an excess of 1e-4 is still next to the
        # floor: the threshold is relative to the trait variance.
        for (scale, excess) in ((1.0, 1e-8), (100.0, 1e-4))
            scaled = _arc1_fixfa_context(scale .* Y, ped)
            start = HSquared._fa_rank_starts(scaled)[1]
            k0 = HSquared._arc1_fa_bfgs(scaled.spectral, start, 0)
            near = copy(k0.phat); near[1] = log(excess)
            near_output = merge(HSquared._fa_rank_optimizer_output(k0), (; phat = near, objective =
                HSquared._arc1_fa_exact_objective_gradient(scaled.spectral, near, 0).raw_objective))
            flagged = _arc1_fixfa_select(scale .* Y, ped, "arc1_v1";
                attempt_runner = (spectral, x, k, name) -> k == 0 ? near_output :
                    HSquared._fa_rank_optimizer_output(HSquared._arc1_fa_bfgs(spectral, x, 1; iterations = 1)))
            @test flagged.candidate_summary[1].near_floor === true
            @test flagged.boundary_sensitive
        end
    end

    @testset "E: a descending step at a domain-imposed cap is accepted" begin
        NLS = HSquared.Optim.NLSolversBase
        # Steeper and steeper descent that ends at a domain wall at x = 1.
        f(x) = x[1] < 1 ? -x[1] - x[1]^2 : Inf
        g!(g, x) = (g[1] = x[1] < 1 ? -1 - 2x[1] : NaN; g)
        x = [0.0]
        df = NLS.OnceDifferentiable(f, g!, x)
        phi0, gradient0 = NLS.value_gradient!(df, x)
        events = Any[]
        stats = HSquared._Arc1LineSearchStats(; observation_events = events)
        xnew = copy(x)
        step, value = HSquared._Arc1DomainHagerZhang(stats)(df, x, [1.0], 1.0, xnew,
            phi0, gradient0[1])
        @test stats.domain_restarts >= 1
        @test 0 < step < 1
        @test value < phi0 + 0.1 * step * gradient0[1]
        @test xnew == [step]
        check = last(filter(e -> e.stage == :line_search_wolfe_check, events))
        @test check.outcome == :accepted
        @test !check.wolfe && !check.approximate_wolfe
        @test check.returned_step == check.step_cap
    end

    @testset "F: minor items" begin
        # arc1_v2 reports canonical loadings beside the raw-sign vector.
        flipped = copy(partway); flipped[1:4] .*= -sign(partway[argmax(abs.(partway[1:4]))])
        ev = HSquared._arc1_fa_v2_exact_objective_gradient(ctx.spectral, flipped, 1)
        row = HSquared._fa_rank_evaluate_attempt(ctx, 1, :test, 0, flipped,
            (; phat = flipped, objective = ev.raw_objective, converged = true,
               optimizer_converged = true, optimizer_assessment_status = :accepted,
               iterations = 1, optimizer_status = "seam"); optimizer_policy = "arc1_v2")
        @test row.genetic_loadings == flipped[1:4]
        @test row.genetic_loadings_canonical isa Matrix{Float64}
        @test size(row.genetic_loadings_canonical) == (4, 1)
        @test vec(row.genetic_loadings_canonical) == -flipped[1:4]
        @test row.genetic_loadings_canonical[argmax(abs.(flipped[1:4])), 1] > 0
        # The memory cap and the ledger are no longer ignored.
        @test_throws ArgumentError fit_multivariate_reml(Y, X, Z, ped;
            optimizer_policy = "arc1_v2", genetic_structure = :factor_analytic, rank = 1,
            max_dense_cells = 1)
        @test_throws ArgumentError fit_multivariate_reml(Y, X, Z, ped;
            genetic_structure = :factor_analytic, rank = 1, ledger_sink = Ref{Any}(nothing))
        # The v2 objective screens a near-collinear design as v1 does.
        collinear = hcat(X, X .+ 1e-7 .* sin.(1:n))
        cctx = HSquared._arc1_fa_spectral_context(Y, collinear, ctx.Z * ctx.A * transpose(ctx.Z)).context
        point = vcat(fill(0.1, 4), fill(-1.0, 4), zeros(10))
        v1 = HSquared._arc1_fa_exact_objective_gradient(cctx, point, 1)
        v2 = HSquared._arc1_fa_v2_exact_objective_gradient(cctx, point, 1)
        @test v1.status != :ok
        @test v2.status != :ok
        @test v2.reason == v1.reason
        # One set of acceptance limits decides and is tested.
        @test reference.final_gradient_tol == HSquared._ARC1_FA_FINAL_GRADIENT_TOL == 1e-6
        @test reference.numerical_gradient_tolerance == HSquared._ARC1_FA_NUMERICAL_GRADIENT_TOL == 5e-6
        @test HSquared._ARC1_FA_LIKELIHOOD_CERTIFICATE_TOL == 1e-8
        exact = HSquared._arc1_fa_v2_accuracy_check(-1.0, -1.0, zeros(3), zeros(3), zeros(3), true)
        above = HSquared._arc1_fa_v2_accuracy_check(-1.0, -1.0, zeros(3),
            fill(nextfloat(HSquared._ARC1_FA_NUMERICAL_GRADIENT_TOL), 3), zeros(3), true)
        @test exact.passed && !above.passed
    end
end
