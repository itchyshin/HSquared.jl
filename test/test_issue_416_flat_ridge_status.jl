# HSquared.jl #416 — flat-ridge identifiability and status (refs #416, refs #412).
# Registered by inclusion from test/test_issue_416_weak_identifiability_warning.jl
# (test/runtests.jl is intentionally not edited).

using HSquared
using LinearAlgebra
using SparseArrays
using Test
using DelimitedFiles

function _i416_btdata()
    dir = joinpath(@__DIR__, "fixtures", "issue_416")
    bt = readdlm(joinpath(dir, "bt_unbal.csv"), ',', Any; header = true)[1]
    pd = readdlm(joinpath(dir, "bt_ped.csv"), ',', Any; header = true)[1]
    s(x) = string(x); par(x) = (s(x) == "NA" || s(x) == "") ? "0" : s(x)
    ped = normalize_pedigree(s.(pd[:, 1]), par.(pd[:, 2]), par.(pd[:, 3]))
    Ainv = pedigree_inverse(ped)
    idx = Dict(k => i for (i, k) in enumerate(ped.ids))
    y = Float64.(bt[:, 3]); sex = s.(bt[:, 2]); n = length(y)
    X = hcat(ones(n), Float64.(sex .== "Male"), Float64.(sex .== "UNK"))
    Z = sparse(1:n, [idx[s(a)] for a in bt[:, 1]], 1.0, n, length(ped.ids))
    env(col) = begin
        lv = unique(s.(bt[:, col])); m = Dict(l => i for (i, l) in enumerate(lv)); q = length(lv)
        (sparse(1:n, [m[s(v)] for v in bt[:, col]], 1.0, n, q), sparse(1.0I, q, q), lv)
    end
    return (; y, X, Z, Ainv, ped, dam = env(4), nest = env(5))
end

@testset "#416 BTdata animal + dam flat ridge: pre-fit Gram check and status" begin
    d = _i416_btdata()
    Zd, Id, lvd = d.dam
    # pre-fit exact check: A = 0.5 I + 0.5 D, null c = (1, -1/2, -1/2) on (V_A, V_dam, V_e)
    A = Matrix(d.Z) * inv(Matrix(d.Ainv)) * Matrix(d.Z)'
    Dm = Matrix(Zd) * Matrix(Zd)'
    chk = HSquared._flat_ridge_gram_check((A, Dm))
    @test chk.ratio < 1e-10
    @test chk.non_identifiable
    c = chk.null_vector ./ chk.null_vector[1]
    @test c ≈ [1.0, -0.5, -0.5] atol = 1e-6

    for ini in ((0.1, 0.1, 1.0), (1.0, 0.1, 0.1), (0.5, 0.5, 0.5))
        fit = fit_two_effect_reml(d.y, d.X, d.Z, d.Ainv, Zd, Id;
            initial = (sigma1 = ini[1], sigma2 = ini[2], sigma_e2 = ini[3]),
            iterations = 200, ids1 = d.ped.ids, ids2 = lvd)
        @test fit.converged isa Bool   # optimizer verdict kept (runtests pins it)
        @test fit.status == "non_identifiable"
        @test fit.identifiability.status === :non_identifiable
        @test fit.identifiability.non_identifiable_components == ["effect 1", "effect 2", "residual"]
        vc = fit.variance_components
        @test 0.5 * vc.sigma1 + vc.sigma2 ≈ 0.2345 atol = 2e-3
        @test 0.5 * vc.sigma1 + vc.sigma_e2 ≈ 0.6168 atol = 2e-3
        r = fit.heritability_range
        @test r[1] ≈ 0.0 atol = 1e-3
        @test r[2] ≈ 0.551 atol = 2e-3
        se = HSquared.two_effect_variance_component_standard_errors(fit, d.y, d.X, d.Z, d.Ainv, Zd, Id)
        @test all(isnan, (se.sigma1, se.sigma2, se.sigma_e2))
        ci = two_effect_ratio_interval(fit, d.y, d.X, d.Z, d.Ainv, Zd, Id)
        @test isnan(ci.ratio1.lower) && isnan(ci.ratio1.upper) && isnan(ci.ratio1.se)
    end

    fm = fit_multi_effect_reml(d.y, d.X, [(d.Z, d.Ainv), (Zd, Id)]; iterations = 200)
    @test fm.status == "non_identifiable"
    @test fm.status == "non_identifiable"
    @test fm.heritability_range[2] ≈ 0.551 atol = 2e-3

    fs = fit_multi_effect(d.y, d.X, [(d.Z, d.Ainv), (Zd, Id)]; method = :exact)
    @test fs.status == "non_identifiable"
    @test fs.status == "non_identifiable"
    @test fs.heritability_range[1] ≈ 0.0 atol = 1e-3
    @test fs.heritability_range[2] ≈ 0.551 atol = 2e-3
    seu = multi_effect_uncertainty(d.y, d.X, [(d.Z, d.Ainv), (Zd, Id)],
        fs.variance_components.sigmas, fs.variance_components.sigma_e2)
    @test all(isnan, seu.variance_component_se.sigmas) && isnan(seu.variance_component_se.sigma_e2)
    ses = multi_effect_variance_component_standard_errors(d.y, d.X, [(d.Z, d.Ainv), (Zd, Id)],
        fs.variance_components.sigmas, fs.variance_components.sigma_e2)
    @test all(isnan, ses.sigmas) && isnan(ses.sigma_e2)
end

@testset "#416 control: animal + fosternest is identified" begin
    d = _i416_btdata()
    Zn, In, lvn = d.nest
    fit = fit_two_effect_reml(d.y, d.X, d.Z, d.Ainv, Zn, In; iterations = 200, ids1 = d.ped.ids, ids2 = lvn)
    @test fit.converged == true
    @test fit.identifiability.status !== :non_identifiable
    @test fit.heritability_range === nothing
    @test fit.variance_components.sigma1 ≈ 0.43539 atol = 1e-3
end
