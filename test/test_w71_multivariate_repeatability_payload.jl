using DelimitedFiles: writedlm
using HSquared
using LinearAlgebra
using Random
using SparseArrays
using Test

@testset "Wave 71 multivariate repeatability payload" begin
    q, visits = 12, 3
    n = q * visits
    ids = ["animal-$i" for i in 1:q]
    sires = [fill("0", 4); repeat(ids[1:2], inner = 4)]
    dams = [fill("0", 4); repeat(ids[3:4], outer = 4)]
    animals = repeat(1:q, inner = visits)
    Z = sparse(1:n, animals, ones(n), n, q)
    X = hcat(ones(n), repeat([-1.0, 0, 1], q))
    Ainv = pedigree_inverse(ids, sires, dams)
    A = inv(Symmetric(Matrix(Ainv)))
    traits = ["adult mass", "wing length"]
    initial = (G0 = [1.2 0.35; 0.35 0.7], P0 = [0.38 -0.1; -0.1 0.6],
               R0 = [0.65 0.16; 0.16 0.9])
    rng = MersenneTwister(7181)
    draw(L, C) = L * randn(rng, size(L, 2), 2) * cholesky(Symmetric(C)).U
    Y = Matrix{Union{Missing,Float64}}(X * [4.0 -2.0; 0.3 1.2] +
        Z * (draw(cholesky(A).L, initial.G0) + draw(Matrix{Float64}(I, q, q), initial.P0)) +
        draw(Matrix{Float64}(I, n, n), initial.R0))
    Y[3, 1] = missing
    Y[7, 2] = NaN
    Y[12, :] .= missing
    Ywire = map(v -> ismissing(v) ? NaN : v, Y)
    ped = (name = "additive", type = "pedigree", relmat_status = "supplied",
           ids = ids, Z = Z, relmat_inverse = Ainv)
    pe = (name = "persistent", type = "iid", relmat_status = "identity", ids = ids, Z = Z)
    # Put the PE block first to test the documented result order.
    payload = (payload_version = 2, Y = Y, X = X, method = "REML",
               metadata = Dict("trait_names" => traits), random_effects = [pe, ped])
    N = 2n - 4
    cells = (2q)^2 + N^2

    @testset "missing trait cells and labels" begin
        parsed = parse_payload_v2(payload)
        fit = fit_payload_v2(payload)
        result = result_payload_v2(fit, parsed)
        @test result.nobs == N
        @test result.traits == traits
        @test result.fixed_effects ≈ fit.beta
        @test result.df == 13
        @test result.component_names == ["additive", "persistent", "residual"]
        @test result.diagnostics.loglik_convention === :reml_full_constant
        @test result.diagnostics.iterations == fit.iterations
        @test [r.ids for r in result.random_effects] == [ids, ids]
        @test result.random_effects[1].values ≈ fit.breeding_values.values
        @test result.random_effects[2].values ≈ fit.permanent_effects.values
    end

    @testset "R controls and dense budget" begin
        wire = merge(payload, (Y = Ywire,))
        bounded = fit_payload_v2(wire; initial = initial, iterations = 1, max_dense_cells = cells)
        direct = fit_multivariate_repeatability_reml(Y, X, Z, Ainv;
            initial = initial, iterations = 1, max_dense_cells = cells, ids = ids, traits = traits)
        @test bounded.iterations == direct.iterations == 1
        @test bounded.loglik ≈ direct.loglik atol = 1e-11
        @test bounded.genetic_covariance ≈ direct.genetic_covariance
        @test bounded.permanent_covariance ≈ direct.permanent_covariance
        @test bounded.residual_covariance ≈ direct.residual_covariance
        @test bounded.beta ≈ direct.beta
        @test bounded.breeding_values.values ≈ direct.breeding_values.values
        @test bounded.permanent_effects.values ≈ direct.permanent_effects.values
        @test bounded.traits == direct.traits
        alternate = fit_payload_v2(wire; iterations = 1,
            initial = Dict("G0" => 2 * initial.G0, "P0" => initial.P0, "R0" => initial.R0))
        @test abs(bounded.loglik - alternate.loglik) > 0.1
        @test_throws ArgumentError fit_payload_v2(wire; max_dense_cells = cells - 1)
        @test_throws ArgumentError fit_payload_v2(wire; max_dense_cells = true)
        @test_throws ArgumentError fit_payload_v2(wire; iterations = 0)
        @test_throws ArgumentError fit_payload_v2(wire; iterations = true)
        @test_throws ArgumentError fit_payload_v2(wire; initial = (G0 = initial.G0,))
        @test_throws ArgumentError fit_payload_v2(wire; initial = merge(initial, (P0 = zeros(2, 2),)))
        @test_throws ArgumentError fit_payload_v2(wire; scale_method = :auto)
        @test_throws ArgumentError fit_payload_v2(merge(wire, (method = "ML",)))
        # No metadata retains the standalone engine's positional labels.
        unnamed = merge(wire, (metadata = (;),))
        @test fit_payload_v2(unnamed; initial = initial, iterations = 1).traits == [1, 2]
        for bad in (traits[1:1], [traits[1], traits[1]], [traits[1], " "], [traits[1], missing])
            @test_throws ArgumentError parse_payload_v2(merge(wire, (metadata = (trait_names = bad,),)))
        end
        swapped = parse_payload_v2(merge(wire, (metadata = (trait_names = reverse(traits),),)))
        @test_throws ArgumentError result_payload_v2(bounded, swapped)
        wrong_ids = reverse(ids)
        wrong = parse_payload_v2(merge(wire, (random_effects = [merge(pe, (ids = wrong_ids,)),
                                                              merge(ped, (ids = wrong_ids,))],)))
        @test_throws ArgumentError result_payload_v2(bounded, wrong)
    end

    @testset "observed-cell REML and predictions" begin
        fit = fit_payload_v2(payload; initial = initial, iterations = 100,
                             max_dense_cells = cells)
        out = result_payload_v2(fit, parse_payload_v2(payload))
        G, P, R = out.genetic_covariance, out.permanent_covariance, out.residual_covariance
        # Stack traits by column, the opposite order from the engine's internal design.
        keep = findall(!isnan, vec(Ywire))
        Yobs = vec(Ywire)[keep]
        D = kron(Matrix{Float64}(I, 2, 2), X)[keep, :]
        U = kron(Matrix{Float64}(I, 2, 2), Matrix(Z))[keep, :]
        Kg, Kp = kron(G, A), kron(P, Matrix{Float64}(I, q, q))
        V = Symmetric((U * Kg * U') + (U * Kp * U') + kron(R, Matrix{Float64}(I, n, n))[keep, keep])
        W = cholesky(V).L
        Xwhite, ywhite = W \ D, W \ Yobs
        beta = Xwhite \ ywhite
        residual = ywhite - Xwhite * beta
        score = W' \ residual
        @test vec(out.fixed_effects) ≈ beta atol = 1e-10
        @test vec(out.breeding_values.values) ≈ Kg * (U' * score) atol = 1e-10
        @test vec(out.permanent_effects.values) ≈ Kp * (U' * score) atol = 1e-10
        @test out.loglik ≈ -0.5 * ((N - 4) * log(2π) + logdet(V) +
            logdet(Symmetric(Xwhite' * Xwhite)) + sum(abs2, residual)) atol = 1e-10
        total = diag(G + P + R)
        @test out.heritability ≈ diag(G) ./ total
        @test out.repeatability ≈ diag(G + P) ./ total

        if haskey(ENV, "HSQUARED_W71_RSCRIPT")
            mktempdir() do directory
                for (name, values) in pairs((; Y = Ywire, X, Z = Matrix(Z), A, G, P, R,
                        beta = out.fixed_effects, additive = out.breeding_values.values,
                        permanent = out.permanent_effects.values,
                        statistics = [out.loglik; out.heritability; out.repeatability]))
                    writedlm(joinpath(directory, "$name.csv"), values, ',')
                end
                rscript = ENV["HSQUARED_W71_RSCRIPT"]
                reference = joinpath(@__DIR__, "..", "comparator", "test-w71-multivariate-repeatability.R")
                @test success(run(`$rscript --vanilla $reference $directory`))
            end
        end
    end
end
