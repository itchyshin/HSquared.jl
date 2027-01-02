using Test, LinearAlgebra, SparseArrays, Random, HSquared

# hsquared issue 399: `solver = :spectral` on the genomic boundary wrapper accepts the
# profile optimum without dense AI-REML, and must never change a boundary decision.
@testset "genomic boundary wrapper: opt-in spectral solver (hsquared#399)" begin
    rng = MersenneTwister(399)
    n, m = 60, 300
    markers = Float64.(rand(rng, 0:2, n, m))
    ids = ["g$(i)" for i in 1:n]
    construction = HSquared._genomic_activation_construction(markers, ids)
    X = hcat(ones(n), Float64.(rand(rng, 0:1, n)))
    Z = sparse(1.0I, n, n)
    effects = randn(rng, m)
    genetic = markers * effects
    genetic = (genetic .- sum(genetic) / n) ./ sqrt(sum(abs2, genetic .- sum(genetic) / n) / (n - 1))

    run(y; kwargs...) = HSquared._fit_ai_reml_genomic_boundary(
        animal_model_spec(y, X, Z, sparse(construction.Q); ids = ids, method = :REML);
        provenance = construction.provenance, kernel = construction.K, kwargs...)

    statuses = String[]
    spectral_taken = 0
    for seed in 1:12
        noise = randn(MersenneTwister(seed), n)
        y = seed <= 6 ? genetic .+ noise : noise
        current = run(y)
        spectral = run(y; solver = :spectral)
        push!(statuses, current.boundary.status)
        @test spectral.boundary.status ==
              (current.boundary.status == "interior_rescued" ? "interior" : current.boundary.status)
        if spectral.boundary.reason == "spectral_profile_interior"
            spectral_taken += 1
            @test current.boundary.status in ("interior", "interior_rescued")
            @test spectral.fit.converged
            @test spectral.fit.optimizer_status == "interior_spectral"
            @test spectral.fit.variance_components_source == :estimated_spectral_reml
            @test spectral.ai_diagnostics === nothing
            @test spectral.boundary.numerical_ratio == spectral.boundary.profile_ratio
            @test spectral.boundary.profile_ratio == current.boundary.profile_ratio
            @test spectral.boundary.profile_loglik == current.boundary.profile_loglik
            @test spectral.boundary.lower_derivative_per_observation ==
                  current.boundary.lower_derivative_per_observation
            @test spectral.boundary.upper_derivative_per_observation ==
                  current.boundary.upper_derivative_per_observation
            @test spectral.fit.variance_components.sigma_a2 ≈
                  current.fit.variance_components.sigma_a2 rtol = 1e-5
            @test spectral.fit.variance_components.sigma_e2 ≈
                  current.fit.variance_components.sigma_e2 rtol = 1e-5
            @test spectral.fit.likelihood.loglik ≈ current.fit.likelihood.loglik atol = 1e-8 * n
            se_current = variance_component_standard_errors(current.fit)
            se_spectral = variance_component_standard_errors(spectral.fit)
            @test collect(se_spectral) ≈ collect(se_current) rtol = 1e-4
        else
            # Not an accepted interior profile: the AI-REML path decided, so the whole
            # record is the current one.
            @test spectral.boundary == current.boundary
            if current.fit !== nothing
                @test spectral.fit.variance_components == current.fit.variance_components
                @test spectral.fit.optimizer_status == current.fit.optimizer_status
            end
        end
    end
    # The draws must exercise both branches, or the loop proves nothing.
    @test spectral_taken >= 1
    @test any(in(("boundary_lower", "boundary_upper", "boundary_unresolved")), statuses)

    y = genetic .+ randn(MersenneTwister(1), n)
    @test run(y; solver = :ai_reml).boundary == run(y).boundary
    @test_throws ArgumentError run(y; solver = :dense)
    @test_throws Exception run(y; solver = :spectral, initial = (sigma_a2 = -1.0, sigma_e2 = 1.0))
end

# The route mirrors R's `hs_genomic_solver_choice`: spectral by default, AI-REML when
# the caller sets a control that only AI-REML uses, and an explicit name always wins.
@testset "genomic route: solver choice (hsquared#399)" begin
    choice(pairs...) = HSquared._genomic_solver_choice(Dict{Symbol,Any}(pairs...))
    @test choice() == :spectral
    @test choice(:iterations => 50) == :ai_reml
    @test choice(:initial => (sigma_a2 = 1.0, sigma_e2 = 1.0)) == :ai_reml
    @test choice(:iterations => nothing) == :spectral
    @test choice(:genomic_solver => "spectral", :iterations => 50) == :spectral
    @test choice(:genomic_solver => "ai_reml") == :ai_reml
    @test_throws Exception choice(:genomic_solver => "dense")
    @test_throws Exception choice(:genomic_solver => :spectral)
    @test :genomic_solver in HSquared._HONOURED_KEYS[:genomic]
    @test !(:genomic_solver in HSquared._HONOURED_KEYS[:relmat])
end
