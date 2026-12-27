using Test, HSquared, LinearAlgebra, SparseArrays, Random

@testset "#408 post-fit average information" begin
    ped = Dict("id" => collect(1:6), "sire" => [0, 0, 1, 1, 3, 3],
               "dam" => [0, 0, 2, 2, 4, 4])
    y = [10.2, 9.8, 11.5, 12.0, 8.7, 9.4, 10.9, 11.3, 12.4, 11.8, 9.9, 10.6]
    X = ones(12, 1)
    Z = sparse(1:12, cld.(1:12, 2), 1.0, 12, 6)
    block = (name = "animal", type = "pedigree", relmat_status = "build_in_julia",
             pedigree = ped, ids = ped["id"], Z = Z)
    payload = (payload_version = 2, y = y, X = X, random_effects = [block])
    parsed = parse_payload_v2(payload)
    fit = fit_payload_v2(payload)
    @test fit.converged
    @test parsed.dispatch == :animal
    assemblies = HSquared._SPARSE_MME_ASSEMBLIES

    @testset "v2 base payload and guarded bridge slots" begin
        raw = result_payload_v2(fit, parsed)
        @test isequal(raw, result_payload(fit))
        @test !hasproperty(raw, :heritability_interval)
        # The bridge adds inference after building the flat payload. Count
        # assemblies separately from the fit, PEV and breeding-value solves.
        errors = HSquared._BridgeErrors()
        start = assemblies[]
        inferred = HSquared._merge_inference(raw, fit, :ai, errors)
        @test assemblies[] - start == 1
        plotted = HSquared._attach_plot_data(inferred, fit, errors; breeding_values = false)
        @test assemblies[] - start == 1
        @test isempty(errors.errors)
        # Each reference starts with an empty task-local cache.
        start = assemblies[]
        ci = fetch(@async heritability_interval(fit))
        se = fetch(@async variance_component_standard_errors(fit))
        hse = fetch(@async heritability_standard_error(fit))
        pd = fetch(@async variance_components_plot_data(fit))
        @test assemblies[] - start == 4
        @test isequal(plotted, merge(raw, (heritability_interval = ci,
            variance_component_se = se, heritability_se = hse,
            variance_components_plot_data = pd)))
        unc = variance_component_uncertainty(fit; level = 0.80)
        @test unc.standard_errors === se
        @test unc.heritability_standard_error === hse
        @test unc.heritability_interval === fetch(@async heritability_interval(fit; level = 0.80))
    end

    @testset "AI-REML, distinct inputs and mutable results" begin
        spec = animal_model_spec(copy(y), copy(X), copy(Z), copy(fit.spec.Ainv))
        ai = fit_ai_reml(spec)
        @test ai.converged
        sa, se = ai.variance_components
        info = HSquared._reml_information_matrix
        # The original Real-valued kernel bypasses reuse for the reference.
        fresh(a, e) = invoke(info, Tuple{AnimalModelSpec,Real,Real}, spec, a, e)
        reference = fresh(sa, se)
        info(spec, 2sa, se)
        start = assemblies[]
        reported = @inferred info(spec, sa, se)
        reported[1, 1] = -1
        @test info(spec, sa, se) == reference
        cov = variance_component_covariance(ai)
        cov[1, 1] = -1
        @test variance_component_covariance(ai) == inv(reference)
        @test assemblies[] - start == 1
        @test variance_component_uncertainty(ai).heritability_interval === heritability_interval(ai)
        observed = variance_component_uncertainty(ai; information = :observed)
        @test observed.covariance != inv(reference)
        @test observed.heritability_interval === heritability_interval(ai; information = :observed)
        @test info(spec, sa, se) == reference
        @test info(spec, 2sa, se) == fresh(2sa, se)
        @test info(spec, 2sa, 2se) == fresh(2sa, 2se)
        for a in (spec.y, spec.X, nonzeros(spec.Z), nonzeros(spec.Ainv))
            a[1] += 0.125
            start = assemblies[]
            got = info(spec, 2sa, 2se)
            @test info(spec, 2sa, 2se) == got
            @test assemblies[] - start == 1
            @test got == fresh(2sa, 2se)
        end
        # Swap two observations without changing the stored nonzero values.
        rowvals(spec.Z)[2] = 3
        rowvals(spec.Z)[3] = 2
        @test info(spec, 2sa, 2se) == fresh(2sa, 2se)
    end

    @testset "boundary, nearly singular and unidentified fits" begin
        function fixed_fit(q, a, e; status = "test", converged = true)
            spec = animal_model_spec(y, X, sparse(1.0I, 12, 12), q)
            ll = GaussianLikelihoodResult(-1.0, [0.0], a, e, :REML, 12, 1)
            AnimalModelFit(spec, ll, (sigma_a2 = a, sigma_e2 = e), converged, status, 0)
        end
        q = spdiagm(0 => 1.0 .+ (1:12) .* 1e-8)
        flat = fixed_fit(q, 1.0, 1.0)
        start = assemblies[]
        errors = HSquared._BridgeErrors()
        @test isempty(HSquared._merge_inference((;), flat, :ai, errors))
        @test assemblies[] - start == 1
        @test length(errors.errors) == 3
        for f in (heritability_interval, variance_component_standard_errors, heritability_standard_error)
            err = try
                f(flat)
            catch ex
                ex
            end
            @test err isa ArgumentError
            @test occursin("singular", sprint(showerror, err))
            @test errors.errors[string(nameof(f))] == sprint(showerror, err)
        end
        @test_throws ArgumentError variance_component_uncertainty(flat)
        @test all(isnan, variance_components_plot_data(flat).lo)
        boundary = fixed_fit(q, 0.0, 1.0)
        start = assemblies[]
        @test_throws ArgumentError heritability_interval(boundary)
        @test_throws ArgumentError variance_component_uncertainty(boundary)
        @test assemblies[] == start
        ridge = fixed_fit(sparse(1.0I, 12, 12), 1.0, 1.0;
                          status = HSquared._UNIDENTIFIED_RIDGE_STATUS, converged = false)
        errors = HSquared._BridgeErrors()
        slots = HSquared._merge_inference((;), ridge, :ai, errors)
        @test isequal(slots.heritability_interval, heritability_interval(ridge))
        @test isnan(slots.heritability_se)
        @test collect(keys(errors.errors)) == ["variance_component_standard_errors"]
        @test assemblies[] == start
    end

    @testset "multi-effect v2 fit, animal ratio and residual" begin
        rng = MersenneTwister(408)
        animal = repeat(1:6, 16)
        group = repeat(1:8, inner = 6, outer = 2)
        n = length(animal)
        response = [1.0, -1.5, 0.2, -0.1, 2.0, -1.0][animal] .+
                   randn(rng, 8)[group] .+ 0.6 .* randn(rng, n)
        blocks = [merge(block, (Z = sparse(1:n, animal, 1.0, n, 6),)),
                  (name = "group", type = "iid", relmat_status = "identity",
                   ids = 1:8, Z = sparse(1:n, group, 1.0, n, 8))]
        p = (payload_version = 2, y = response, X = ones(n, 1), random_effects = blocks)
        parsed2 = parse_payload_v2(p)
        fitted = fit_payload_v2(p; scale_method = :auto)
        @test fitted.converged
        raw = result_payload_v2(fitted, parsed2)
        effects = [(b.Z, b.relmat_inverse) for b in parsed2.blocks]
        vc = raw.variance_components
        args = (response, p.X, effects, [b.variance for b in vc.blocks], vc.residual)
        for method in (:ai, :observed)
            opts = (information = method, which = 1:1, level = 0.90)
            u = multi_effect_uncertainty(args...; opts...)
            @test isequal(u.variance_component_se,
                          multi_effect_variance_component_standard_errors(args...; information = method))
            @test isequal(u.ratio_se, multi_effect_ratio_standard_errors(args...; information = method))
            @test u.sum_ratio_interval === multi_effect_sum_ratio_interval(args...; opts...)
            @test u.sum_ratio_interval.se === u.ratio_se[1]
        end
        @test isequal(raw, result_payload_v2(fitted, parsed2))
    end
end
