# HSquared.jl #412 — SE = NaN when converged = false; one-sided profile CI at a
# boundary (Mrode 3: [L, 1]). refs #412, refs #426.
# Registered by inclusion from test/test_issue_426_ace_boundary_optimum.jl.

using HSquared
using LinearAlgebra
using SparseArrays
using Test

@testset "#412 Mrode3 residual boundary: SE NaN and one-sided profile CI" begin
    ped = normalize_pedigree(string.(1:8), ["0", "0", "0", "1", "3", "1", "4", "3"],
                             ["0", "0", "0", "0", "2", "2", "5", "6"])
    Ainv = pedigree_inverse(ped)
    idx = Dict(k => i for (i, k) in enumerate(ped.ids))
    y = [4.5, 2.9, 3.9, 3.5, 5.0]
    X = hcat(ones(5), [1.0, 0, 0, 1, 1])
    Z = sparse(1:5, [idx[a] for a in string.(4:8)], 1.0, 5, 8)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    fai = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0), iterations = 100, em_warmup = 0)
    @test fai.converged == false
    # SE / Wald refusals for converged = false stay the #437 ArgumentError
    # (the low-level contract); the point estimate itself is kept.
    @test_throws ArgumentError variance_component_standard_errors(fai)
    @test_throws ArgumentError heritability_standard_error(fai)
    @test_throws ArgumentError heritability_interval(fai)
    @test fai.variance_components.sigma_a2 > 0
    cp = heritability_interval(fai; method = :profile)
    @test cp.upper == 1.0
    @test 0 < cp.lower < 1

    fs = fit_sparse_reml(spec)
    @test fs.converged == true
    cp = heritability_interval(fs; method = :profile)
    @test cp.upper == 1.0
    @test 0 < cp.lower < 1
    # default delta method is unchanged at a converged boundary (R oracle parity)
    cd = heritability_interval(fs)
    @test cd.method === :delta && cd.lower == 0.0 && cd.upper == 1.0
end
