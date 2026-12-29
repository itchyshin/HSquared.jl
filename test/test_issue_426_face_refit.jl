# HSquared.jl #426 — boundary reporting on top of the #524 active-set fit
# (refs #426, refs #412). Registered by inclusion from
# test/test_issue_426_ace_boundary_optimum.jl (test/runtests.jl is not edited).

using HSquared
using LinearAlgebra
using SparseArrays
using Test
using DelimitedFiles

function _i426_twins()
    d = readdlm(joinpath(@__DIR__, "fixtures", "issue_426", "twin_full.csv"), ',', Any; header = true)[1]
    s(x) = string(x)
    pair = s.(d[:, 1]); zyg = s.(d[:, 3]); y = Float64.(d[:, 4]); age = Float64.(d[:, 5]); sex = s.(d[:, 6])
    n = length(y)
    X = hcat(ones(n), age, Float64.(sex .== "male"))
    pidx = Dict{String,Vector{Int}}()
    for (i, p) in enumerate(pair)
        push!(get!(pidx, p, Int[]), i)
    end
    eps = 1e-6
    I_, J_, V_ = Int[], Int[], Float64[]
    for (_, ix) in pidx
        r = zyg[ix[1]] == "MZ" ? 1.0 : 0.5
        a = 1 + eps; dd = a^2 - r^2
        u, v = ix
        for (i, j, val) in ((u, u, a / dd), (v, v, a / dd), (u, v, -r / dd), (v, u, -r / dd))
            push!(I_, i); push!(J_, j); push!(V_, val)
        end
    end
    Ainv = sparse(I_, J_, V_, n, n)
    pairs = sort(collect(keys(pidx))); pm = Dict(p => i for (i, p) in enumerate(pairs)); np = length(pairs)
    Zp = sparse(1:n, [pm[p] for p in pair], 1.0, n, np)
    eff = [(sparse(1.0I, n, n), Ainv), (Zp, sparse(1.0I, np, np))]
    return y, X, eff
end

@testset "#426 ACE twin boundary C: reporting on the #524 boundary fit" begin
    y, X, eff = _i426_twins()
    for kw in (NamedTuple(), (initial = :auto,), (initial = [0.01, 0.01, 0.01],))
        f = fit_multi_effect(y, X, eff; method = :auto, kw...)
        raw = HSquared.fit_sparse_multi_effect_aireml(y, X, eff; boundary_report = false, kw...)
        # estimates and flags are exactly what #524 returned
        @test f.variance_components == raw.variance_components
        @test f.loglik == raw.loglik
        @test f.converged == raw.converged
        @test f.boundary == raw.boundary
        @test f.converged
        @test f.boundary == [false, true]
        @test f.status == "boundary"
        @test f.variance_components.sigmas[1] ≈ 0.0116421 atol = 1e-5
        @test f.loglik ≈ 5584.2592 atol = 1e-3
        @test isnan(f.standard_errors.sigmas[2])
        @test all(isfinite, (f.standard_errors.sigmas[1], f.standard_errors.sigma_e2))
        @test f.boundary_lrt.statistic >= 0
        @test 0 <= f.boundary_lrt.pvalue <= 1
        @test f.boundary_lrt.df === :mixture_0_1
    end
end
