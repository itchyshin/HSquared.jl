using Test, LinearAlgebra, SparseArrays, HSquared

const P1 = HSquared

@testset "Arc1 profile v1 controls" begin
    @testset "exact design determinant, paired designs N=$n" for n in (160, 320)
        # The one-intercept, two-record-per-animal design of the repeatability
        # model with unrelated animals.
        records = 2n
        Z = sparse(1:records, repeat(1:n, inner=2), ones(records), records, n)
        y = [0.4 + 0.15sin(0.17i) + 0.08cos(0.031i) +
             0.2 * (isodd(i) ? 1.0 : -1.0) for i in 1:records]
        context = P1._arc1_profile_context(y, ones(records, 1), Z, Matrix{Float64}(I, n, n))
        H = context.transformed_design
        determinant = P1._arc1_profile_design_determinant(H)
        @test determinant isa Rational{BigInt}
        @test determinant == sum(Rational{BigInt}(h)^2 for h in H)
        @test context.design_logabsdet == setprecision(BigFloat, 256) do
            Float64(log(BigFloat(determinant)) / 2)
        end
    end

    @testset "exact determinant and its refusals" begin
        exact(M) = P1._arc1_profile_exact_det(M)
        @test exact(Matrix{Rational{BigInt}}(undef, 0, 0)) == 1
        @test exact([2.0 1.0; 1.0 3.0]) == 5
        @test exact([0.0 1.0; 1.0 0.0]) == -1  # needs a row exchange
        @test exact([1.0 2.0; 2.0 4.0]) == 0
        @test exact(ones(2, 3)) === nothing
        @test exact([1.0 Inf; 0.0 1.0]) === nothing

        H = hcat(fill(1.75, 8), collect(-1.0:6.0))
        design(M) = P1._arc1_profile_design_determinant(M)
        @test log(Float64(design(H))) ≈ logdet(H' * H) atol = 1e-12
        @test design(hcat(ones(8), ones(8))) === nothing          # rank deficient
        @test design(ones(2, 2)) === nothing                      # no residual rows
        @test design(ones(10, 9)) === nothing                     # too many columns
        @test design(ones(4097, 1)) === nothing                   # too many rows
        @test design([1.0 Inf; 2.0 3.0; 1.0 4.0]) === nothing     # not finite
    end

    @testset "a likelihood mismatch at a failed start is not resolved" begin
        n = 8
        records_count = 2n
        Z = sparse(1:records_count, repeat(1:n, inner=2), ones(records_count),
            records_count, n)
        X = ones(records_count, 1)
        y = [0.4 + 0.15sin(0.17i) + 0.08cos(0.031i) for i in 1:records_count]
        context = P1._arc1_profile_context(y, X, Z, Matrix{Float64}(I, n, n))
        ve = 0.5
        shared_winner_score = P1._arc1_profile_centered_loglik_at(context,
            [0.0, 0.0, ve], ve).loglik
        contact_value = 2.0^-40
        bfgs_calls = Ref(0)

        function candidate_record(base, free, components; converged, hit_bound)
            contacts = hit_bound ? [(component = 1, side = :lower,
                value = contact_value, log_value = log(contact_value))] : Any[]
            return (loglik = -10.0, max_valid_loglik = -10.0,
                centered_loglik = -10.0, max_valid_centered_loglik = -10.0,
                centering_ve = ve, components, converged,
                optimizer_converged = true, optimizer_status = "converged",
                termination_code = P1.Optim.TerminationCode.NoObjectiveChange,
                analytic_gradient_valid = true, line_search_failed = false,
                gradient_norm = 0.0, iterations = 5, free_indices = copy(free),
                finite_difference_errors = hit_bound ? Dict(1 => Inf, 2 => 0.0) :
                    Dict(1 => 0.0, 2 => 0.0), hit_bound,
                hit_bound_components = contacts)
        end
        function controlled_bfgs(ctx, base, free, start, scale)
            bfgs_calls[] += 1
            if bfgs_calls[] <= 2
                return candidate_record(base, free,
                    [contact_value, 0.75, ve]; converged = false, hit_bound = true)
            end
            return candidate_record(base, free, [0.5, 0.5, ve];
                converged = true, hit_bound = false)
        end
        function controlled_scalar(ctx, make_components, scale; held_zero_component,
                kwargs...)
            value = held_zero_component == 1 ? 0.75 : 0.5
            components = make_components(value)
            face_score = held_zero_component == 1 ? -9.0 : -10.5
            return (status = :ok, value, loglik = -10.0,
                max_valid_loglik = -10.0, components, centered_loglik = face_score,
                max_valid_centered_loglik = face_score, centering_ve = ve,
                converged = true, gradient_norm = 0.0, optimizer_status = "converged",
                hit_bound = false, candidates = Any[])
        end
        function initial_certificate(args...; kwargs...)
            if haskey(kwargs, :centered_loglik_at) &&
               kwargs[:centered_loglik_at] !== nothing
                kwargs[:centered_loglik_at]([contact_value, 0.75, ve])
                kwargs[:centered_loglik_at]([2contact_value, 0.7, ve])
            end
            (status = :face_likelihood_mismatch, zero_indices = [1],
             likelihood_spread_centered = 1.0, centered_active = true,
             centering_ve = ve,
             observations = Any[(kind = :centered, value = -10.1,
                 status = :returned, evaluation_valid = true, centering_ve = ve)])
        end
        result = P1._arc1_raw_nuisance(context, :residual_variance, ve, 1.0;
            bfgs_runner = controlled_bfgs,
            scalar_profile_runner = controlled_scalar,
            certificate_runner = initial_certificate,
            loglik_runner = (ctx, components) -> (-10.0, :ok),
            gradient_runner = (ctx, components; free_indices = 1:3) ->
                (loglik = -10.0, component_gradient = [1e-5, 1e-5, 0.0],
                 log_gradient = zeros(length(free_indices))))
        summary = only(result.nuisance_statuses)
        @test bfgs_calls[] == length(P1._ARC1_START_MULTIPLIERS)^2
        @test result.method_version == :arc1_profile_v1
        @test summary.method_version == :arc1_profile_v1
        # Both failed starts keep the refusal of the certificate, and neither
        # counts as resolved.
        @test length(summary.lower_bound_resolutions) == 2
        @test all(x -> x.status == :face_likelihood_mismatch, summary.lower_bound_resolutions)
        @test summary.resolved_lower_bound_by_zero_face == 0
        @test summary.resolved_by_projected_face_polish == 0
        # The winner is the exact Va = Vpe = 0 point, with its own likelihood,
        # and the record names where it came from.
        @test result.centered_loglik == shared_winner_score
        @test summary.best_certified.components == [0.0, 0.0, ve]
        @test summary.best_certified.producer_source_id ==
            (:exact_zero_intersection, :residual_variance, ve)
    end

    @testset "raw nuisance exact-zero-face winner retains producer identity" begin
        n = 8
        records_count = 2n
        Z = sparse(1:records_count, repeat(1:n, inner=2), ones(records_count),
            records_count, n)
        X = ones(records_count, 1)
        y = [0.4 + 0.15sin(0.17i) + 0.08cos(0.031i) +
             0.2 * (isodd(i) ? 1.0 : -1.0) for i in 1:records_count]
        context = P1._arc1_profile_context(y, X, Z, Matrix{Float64}(I, n, n))
        ve = 0.5
        zero_intersection = [0.0, 0.0, ve]
        base_score = P1._arc1_profile_centered_loglik_at(context,
            zero_intersection, ve).loglik

        controlled_bfgs(ctx, base, free, start, scale) = begin
            values = copy(base)
            values[free] .= start
            score = base_score - 1.0
            (loglik = 1.0e8, max_valid_loglik = 1.0e8,
             centered_loglik = score, max_valid_centered_loglik = score,
             centering_ve = ve, components = values, converged = true,
             gradient_norm = 0.0, optimizer_status = "controlled",
             hit_bound = false)
        end
        controlled_scalar(ctx, make_components, scale; held_zero_component,
                kwargs...) = begin
            values = make_components(0.75)
            score = held_zero_component == 1 ? base_score + 1.0 : base_score - 0.5
            (loglik = 1.0e8, max_valid_loglik = 1.0e8, status = :ok,
             value = 0.75, centered_active = true, centered_loglik = score,
             max_valid_centered_loglik = score, centering_ve = ve,
             candidates = Any[],
             physical_zero_endpoint_certificate = (status = :not_attempted,))
        end
        controlled_gradient(ctx, values; free_indices = collect(1:3)) =
            (component_gradient = zeros(3), log_gradient = zeros(length(free_indices)),
             loglik = 1.0e8)
        raw = P1._arc1_raw_nuisance(context, :residual_variance, ve, 1.0;
            bfgs_runner = controlled_bfgs,
            scalar_profile_runner = controlled_scalar,
            loglik_runner = (ctx, values) -> (1.0e8, :ok),
            gradient_runner = controlled_gradient)
        summary = only(raw.nuisance_statuses)
        @test raw.status == :ok
        @test summary.best_certified.components == [0.0, 0.75, ve]
        @test summary.best_certified.producer_source_id ==
            (:exact_zero_face, 1, :residual_variance, ve)
        @test raw.centered_loglik == base_score + 1.0

        intersection_scalar(ctx, make_components, scale; kwargs...) = begin
            values = make_components(0.75)
            score = base_score - 0.5
            (loglik = 1.0e8, max_valid_loglik = 1.0e8, status = :ok,
             value = 0.75, centered_active = true, centered_loglik = score,
             max_valid_centered_loglik = score, centering_ve = ve,
             candidates = Any[],
             physical_zero_endpoint_certificate = (status = :not_attempted,))
        end
        intersection_raw = P1._arc1_raw_nuisance(context, :residual_variance, ve, 1.0;
            bfgs_runner = controlled_bfgs,
            scalar_profile_runner = intersection_scalar,
            loglik_runner = (ctx, values) -> (1.0e8, :ok),
            gradient_runner = controlled_gradient)
        intersection_summary = only(intersection_raw.nuisance_statuses)
        @test intersection_raw.status == :ok
        @test intersection_summary.best_certified.components == zero_intersection
        @test intersection_raw.centered_loglik == base_score
        @test intersection_summary.best_certified.producer_source_id ==
            (:exact_zero_intersection, :residual_variance, ve)
    end

    @testset "one bad record is enough to refuse a residual-variance point" begin
        # Every start, face and score is controlled. The unchanged inputs give
        # :ok, and each case below changes one thing.
        n = 8
        records_count = 2n
        Z = sparse(1:records_count, repeat(1:n, inner=2), ones(records_count),
            records_count, n)
        y = [0.4 + 0.15sin(0.17i) + 0.08cos(0.031i) +
             0.2 * (isodd(i) ? 1.0 : -1.0) for i in 1:records_count]
        context = P1._arc1_profile_context(y, ones(records_count, 1), Z,
            Matrix{Float64}(I, n, n))
        ve = 0.5
        base_score = P1._arc1_profile_centered_loglik_at(context, [0.0, 0.0, ve], ve).loglik
        winner_score = base_score + 1.0  # the face Va = 0
        contact_value = 2.0^-40

        function run_case(; start = identity, losing_face = identity,
                face_gradient = zeros(3), polish_maximum = nothing)
            calls = Ref(0)
            function controlled_bfgs(ctx, base, free, start_values, scale)
                calls[] += 1
                values = copy(base)
                values[free] .= start_values
                score = base_score - 1.0
                record = (loglik = 1.0e8, max_valid_loglik = 1.0e8,
                    centered_loglik = score, max_valid_centered_loglik = score,
                    centering_ve = ve, components = values, converged = true,
                    gradient_norm = 0.0, optimizer_status = "controlled",
                    hit_bound = false)
                return calls[] == 1 ? start(record) : record
            end
            function controlled_scalar(ctx, make_components, scale; held_zero_component,
                    kwargs...)
                score = held_zero_component == 1 ? winner_score : base_score - 0.5
                record = (loglik = 1.0e8, max_valid_loglik = 1.0e8, status = :ok,
                    value = 0.75, centered_loglik = score,
                    max_valid_centered_loglik = score, centering_ve = ve,
                    candidates = Any[],
                    physical_zero_endpoint_certificate = (status = :not_attempted,))
                return held_zero_component == 1 ? record : losing_face(record)
            end
            # Used only by the case with a start on its lower bound: the first
            # certificate leaves it open and the polish resolves it.
            polished = [0.0, 0.75, ve]
            function controlled_polish(args...; kwargs...)
                certificate = (status = :resolved_lower_bound_by_zero_face,
                    zero_indices = [1], components = polished,
                    projected_components = polished, loglik = 1.0e8,
                    original_loglik = 1.0e8, projected_loglik = 1.0e8,
                    face_loglik = 1.0e8, likelihood_spread = 0.0,
                    centered_active = true, projected_log_gradient_norm = 0.0,
                    analytic_active_derivatives = Dict(1 => 0.1),
                    forward_derivatives = Dict(1 => (0.1, 0.1)),
                    candidate_centered_loglik = base_score,
                    projected_centered_loglik = base_score,
                    face_centered_loglik = base_score,
                    candidate_max_valid_centered_loglik = base_score,
                    likelihood_spread_centered = 0.0)
                return (status = :resolved_projected_face_polish, loglik = 1.0e8,
                    components = polished, boundary_certificate = certificate,
                    continuation = (status = :resolved_projected_face_polish,
                        continuation_gradient_norm = 0.0,
                        max_valid_centered_loglik = polish_maximum, centering_ve = ve))
            end
            result = P1._arc1_raw_nuisance(context, :residual_variance, ve, 1.0;
                bfgs_runner = controlled_bfgs,
                scalar_profile_runner = controlled_scalar,
                certificate_runner = (args...; kwargs...) ->
                    (status = :projected_gradient_unresolved, projected_loglik = 1.0e8,
                     projected_centered_loglik = base_score),
                polish_runner = controlled_polish,
                loglik_runner = (ctx, values) -> (1.0e8, :ok),
                gradient_runner = (ctx, values; free_indices = collect(1:3)) ->
                    (component_gradient = face_gradient,
                     log_gradient = zeros(length(free_indices)), loglik = 1.0e8))
            return result, only(result.nuisance_statuses)
        end
        on_bound(record) = merge(record, (converged = false, hit_bound = true,
            components = [contact_value, 0.75, ve],
            hit_bound_components = [(component = 1, side = :lower,
                value = contact_value, log_value = log(contact_value))]))

        clean, summary = run_case()
        @test clean.status == :ok
        @test clean.centered_loglik == winner_score
        @test isempty(summary.invalid_centering_tag_indices)
        @test isempty(summary.invalid_bfgs_record_indices)

        # A start whose centred score belongs to another Ve.
        result, summary = run_case(start = r -> merge(r, (; centering_ve = 0.6)))
        @test result.status == :nuisance_unresolved
        @test summary.invalid_centering_tag_indices == [1]
        @test !summary.unresolved_competitor

        # The same on a zero face that does not win.
        result, summary = run_case(losing_face = r -> merge(r, (; centering_ve = 0.6)))
        @test result.status == :nuisance_unresolved
        @test [f.centering_tag_valid for f in summary.exact_zero_faces] == [true, false]
        @test !summary.unresolved_competitor

        # A start record that cannot be read.
        result, summary = run_case(start = r -> merge(r, (; gradient_norm = missing)))
        @test result.status == :nuisance_unresolved
        @test summary.invalid_bfgs_record_indices == [1]
        @test isempty(summary.invalid_centering_tag_indices)
        @test !summary.unresolved_competitor

        # The likelihood rises off the winning face, and the probe misses it.
        result, summary = run_case(face_gradient = [-1.0, 0.0, 0.0])
        @test result.status == :nuisance_unresolved
        @test summary.winner_zero_face_not_stationary
        @test !summary.winner_probe_found_higher

        # A start on its bound is resolved by the polish, so it is no longer a
        # competitor. A higher value seen on the way must still refuse.
        result, summary = run_case(start = on_bound, polish_maximum = winner_score)
        @test result.status == :ok
        @test summary.resolved_by_projected_face_polish == 1
        result, summary = run_case(start = on_bound, polish_maximum = winner_score + 1e-3)
        @test result.status == :nuisance_unresolved
        @test summary.resolved_by_projected_face_polish == 1
        @test !summary.unresolved_competitor
        @test result.max_valid_centered_loglik == winner_score + 1e-3
    end

    @testset "a start that was higher than its zero face is not resolved by it" begin
        n = 8
        records_count = 2n
        Z = sparse(1:records_count, repeat(1:n, inner=2), ones(records_count),
            records_count, n)
        y = [0.4 + 0.15sin(0.17i) + 0.08cos(0.031i) for i in 1:records_count]
        context = P1._arc1_profile_context(y, ones(records_count, 1), Z,
            Matrix{Float64}(I, n, n))
        fixed = 0.3
        contact_value = 2.0^-40
        function run_case(start_maximum)
            calls = Ref(0)
            function controlled_bfgs(ctx, base, free, start_values, scale)
                calls[] += 1
                values = copy(base)
                values[free] .= start_values
                calls[] == 1 || return (loglik = -12.0, max_valid_loglik = -12.0,
                    components = values, converged = true, gradient_norm = 0.0,
                    optimizer_status = "controlled", hit_bound = false)
                return (loglik = -9.0, max_valid_loglik = start_maximum,
                    components = [fixed, contact_value, 0.5], converged = false,
                    gradient_norm = 0.0, optimizer_status = "controlled",
                    hit_bound = true, hit_bound_components = [(component = 2,
                        side = :lower, value = contact_value,
                        log_value = log(contact_value))])
            end
            function controlled_scalar(ctx, make_components, scale; held_zero_component,
                    kwargs...)
                score = held_zero_component == 2 ? -9.0 : -11.0
                return (loglik = score, max_valid_loglik = score, status = :ok,
                    value = 0.5, candidates = Any[],
                    physical_zero_endpoint_certificate = (status = :not_attempted,))
            end
            face = [fixed, 0.0, 0.5]
            certificate = (status = :resolved_lower_bound_by_zero_face,
                zero_indices = [2], components = face, projected_components = face,
                loglik = -9.0, original_loglik = -9.0, projected_loglik = -9.0,
                face_loglik = -9.0, likelihood_spread = 0.0, centered_active = false,
                projected_log_gradient_norm = 0.0,
                analytic_active_derivatives = Dict(2 => 0.1),
                forward_derivatives = Dict(2 => (0.1, 0.1)))
            result = P1._arc1_raw_nuisance(context, :additive_variance, fixed, 1.0;
                bfgs_runner = controlled_bfgs,
                scalar_profile_runner = controlled_scalar,
                certificate_runner = (args...; kwargs...) -> certificate,
                loglik_runner = (ctx, values) -> (-10.0, :ok),
                gradient_runner = (ctx, values; free_indices = collect(1:3)) ->
                    (component_gradient = zeros(3),
                     log_gradient = zeros(length(free_indices)), loglik = -10.0))
            return result, only(result.nuisance_statuses)
        end
        result, summary = run_case(-9.0)
        @test result.status == :ok
        @test only(summary.lower_bound_resolutions).status ==
            :resolved_lower_bound_by_zero_face
        result, summary = run_case(-9.0 + 1e-3)
        @test result.status == :nuisance_unresolved
        @test only(summary.lower_bound_resolutions).status == :candidate_maximum_mismatch
        @test summary.resolved_lower_bound_by_zero_face == 0
        @test summary.unresolved_competitor
    end

    @testset "zero-target reduced models preserve Va and Vpe boundaries" begin
        n = 8
        records_count = 2n
        Z = sparse(1:records_count, repeat(1:n, inner=2), ones(records_count),
            records_count, n)
        X = ones(records_count, 1)
        y = [0.2 + 0.11sin(0.13i) + 0.09cos(0.037i) for i in 1:records_count]
        context = P1._arc1_profile_context(y, X, Z, Matrix{Float64}(I, n, n))
        candidate_bases = Vector{Vector{Float64}}()
        reduced_models = Any[]
        objective_calls = Any[]
        reduced_boundary = P1._arc1_profile_reml(context, 0.0, 0.0, 0.4)
        singular_corner = P1._arc1_profile_reml(context, 0.0, 0.0, 0.0)
        @test reduced_boundary.status == :ok
        @test isfinite(reduced_boundary.loglik)
        @test singular_corner.status == :singular_proposal
        @test singular_corner.loglik == -Inf

        synthetic_loglik(ctx, components) = begin
            values = Float64.(components)
            status = values[3] == 0.0 ? :singular_proposal : :ok
            push!(objective_calls, (components = copy(values), status))
            status == :ok ? (-10.0 - sum(values), status) : (-Inf, status)
        end
        controlled_bfgs(ctx, base, free, start, scale) = begin
            push!(candidate_bases, copy(base))
            components = copy(base)
            components[free] .= start
            (loglik = -9.0, max_valid_loglik = -9.0,
             components, converged = true, gradient_norm = 0.0,
             optimizer_status = "controlled", hit_bound = false)
        end
        controlled_scalar(ctx, make_components, scale; target_component,
                held_zero_component, physical_zero_component, kwargs...) = begin
            values = make_components(0.4)
            intersection = make_components(0.0)
            ll, ll_status = synthetic_loglik(ctx, values)
            face_status = ll_status == :singular_proposal ?
                :singular_proposal : :nuisance_unresolved
            push!(reduced_models, (target_component, held_zero_component,
                physical_zero_component, values, intersection, ll_status, face_status))
            (loglik = ll, max_valid_loglik = ll, status = face_status,
             value = 0.4, candidates = Any[],
             physical_zero_endpoint_certificate = (status = :not_attempted,))
        end
        controlled_gradient(ctx, values; free_indices = collect(1:3)) =
            (component_gradient = zeros(3),
             log_gradient = zeros(length(free_indices)), loglik = -10.0)

        for (target, target_index) in ((:additive_variance, 1),
                                       (:permanent_environment_variance, 2))
            empty!(candidate_bases)
            empty!(reduced_models)
            empty!(objective_calls)
            raw = P1._arc1_raw_nuisance(context, target, 0.0, 1.0;
                bfgs_runner = controlled_bfgs,
                scalar_profile_runner = controlled_scalar,
                loglik_runner = synthetic_loglik,
                gradient_runner = controlled_gradient)

            @test !isempty(raw.nuisance_statuses)
            @test !isempty(candidate_bases)
            @test all(base -> base[target_index] == 0.0, candidate_bases)
            @test length(reduced_models) == 2
            for (target_component, held_zero, physical_zero, values,
                    intersection, likelihood_status, face_status) in reduced_models
                @test target_component == target_index
                @test target_component != held_zero
                @test target_component != physical_zero
                @test values[target_component] == 0.0
                @test values[held_zero] == 0.0
                @test values[physical_zero] == 0.4
                @test intersection == zeros(3)
                @test intersection[target_component] == 0.0
                @test likelihood_status in (:ok, :singular_proposal)
                @test face_status in (:nuisance_unresolved, :singular_proposal)
            end
            @test any(call -> call.components == zeros(3) &&
                call.status == :singular_proposal, objective_calls)
        end
    end

    @testset "an unresolved profile point blocks the interval" begin
        cutoff = P1._ARC1_PROFILE_CUTOFF_95
        point_loglik = -10.0
        function run_case(profile)
            state = P1._Arc1ProfileState((;), 1.0, point_loglik,
                Dict{Symbol,Dict{Float64,Any}}(), Dict{Symbol,Int}(), point_loglik, Any[])
            P1._arc1_target_search(state, :heritability, 0.5; profile_evaluator = profile)
        end
        value(x) = point_loglik - (cutoff + (x - 0.5)^2 - 0.01) / 2
        resolved = run_case(x -> (; status = :ok, loglik = value(x), nuisance_statuses = Any[]))
        @test resolved.search_status == :finite_grid_resolved
        @test resolved.formed
        @test length(resolved.segments) == 1
        unresolved = run_case(x -> (; status = :nuisance_unresolved, loglik = value(x),
            nuisance_statuses = Any[:unresolved]))
        @test unresolved.search_status == :nuisance_unresolved
        @test !unresolved.formed
        one_bad = run_case(x -> (; status = abs(x - 0.3) < 0.01 ? :nuisance_unresolved : :ok,
            loglik = value(x), nuisance_statuses = Any[]))
        @test one_bad.search_status == :nuisance_unresolved
        @test !one_bad.formed
        @test_throws InterruptException run_case(_ -> throw(InterruptException()))
    end

    @testset "scan keeps unresolved scores and separate regions" begin
        # A bound endpoint does not erase an unresolved interior comparison.
        endpoint = [0.0, 1.0, 2.0]
        unresolved_scan = P1._arc1_segments_from_scores(endpoint,
            [-1.0, NaN, Inf], x -> error("interior unresolved score is retained");
            tolerance = 1e-6)
        @test unresolved_scan.status == :unresolved_search
        @test isempty(unresolved_scan.segments)
        # Two resolved interior regions remain separate when a bound supplies
        # only the final outside endpoint.
        resolved_scan = P1._arc1_segments_from_scores([0.0, 1.0, 2.0, 3.0, 4.0],
            [-1.0, 1.0, -1.0, 1.0, Inf], x -> 1.0; tolerance = 1e-6)
        @test resolved_scan.status == :ok
        @test length(resolved_scan.segments) == 2
        @test P1._ARC1_PROFILE_METHOD_VERSION == :arc1_profile_v1
    end
end
