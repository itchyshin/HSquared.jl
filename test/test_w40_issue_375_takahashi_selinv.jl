# Standalone: OPENBLAS_NUM_THREADS=1 JULIA_NUM_THREADS=1 julia --project=. test/test_w40_issue_375_takahashi_selinv.jl
# The Wave 40 base commit must be present locally for the same-process comparison.
module TestW40Takahashi

using HSquared, LinearAlgebra, Printf, Random, SparseArrays, Test

module Reference
using LinearAlgebra, SparseArrays
import HSquared
using HSquared: LOGLIK_CONVENTION_FULL, loglik_convention_fields,
    _ai_newton_step_nd, _ai_reml_stationary, _assemble_lhs_rhs!, _factorize!,
    _finite_positive_float64, _finite_positive_variance_float64,
    _finite_positive_variance_update, _likelihood_block_ids, _multi_reml_loglik!,
    _multi_reml_scores, _multi_reml_workspace, _reml_project, _warn_weak_identifiability_sparse

const BASE = "19ffdc3727e43852d1a5e077b82f6f76f18d9598"
const ROOT = dirname(dirname(pathof(HSquared)))
include_string(@__MODULE__, read(`git -C $ROOT show $BASE:src/takahashi_selinv.jl`, String),
    "wave40-base/src/takahashi_selinv.jl")

# Run the same optimizer with the baseline trace functions in this module.
# The single-animal fitter already has a test seam; the multi-effect fitter does not.
likelihood = read(joinpath(ROOT, "src", "likelihood.jl"), String)
start = first(findfirst("function fit_sparse_multi_effect_aireml(", likelihood))
Core.eval(@__MODULE__, first(Meta.parse(likelihood, start)))
end

function pedigree_data(q; seed=375)
    rng = MersenneTwister(seed)
    nf = clamp(q ÷ 4, 12, 240)
    ndam = nf ÷ 2
    sire, dam = zeros(Int, q), zeros(Int, q)
    breeding = randn(rng, q)
    for i in (nf + 1):q
        sire[i] = rand(rng, (ndam + 1):nf)
        dam[i] = rand(rng, 1:ndam)
        breeding[i] = (breeding[sire[i]] + breeding[dam[i]]) / 2 + breeding[i] / sqrt(2)
    end
    Ainv = HSquared.pedigree_inverse(collect(1:q), sire, dam)

    # Only offspring are phenotyped. Each has four repeated records.
    animal = repeat((nf + 1):q, 4)
    n = length(animal)
    X = hcat(ones(n), repeat([-1.0, -0.5, 0.5, 1.0]; inner=q - nf))
    Z = sparse(1:n, animal, 1.0, n, q)
    D = sparse(1:n, dam[animal], 1.0, n, ndam)
    pe, maternal = randn(rng, q), randn(rng, ndam)
    y = 2.0 .+ 0.2 .* X[:, 2] .+ breeding[animal] .+ 0.7 .* pe[animal] .+
        0.6 .* maternal[dam[animal]] .+ 0.8 .* randn(rng, n)
    effects = [(Z, Ainv), (Z, spdiagm(0 => ones(q))), (D, spdiagm(0 => ones(ndam)))]
    return (; y, X, effects)
end

function mme_factor(data, effects, variances, residual)
    ws = HSquared._multi_reml_workspace(data.y, data.X, effects)
    C, _ = HSquared._assemble_lhs_rhs!(ws, variances, residual)
    return C, HSquared._factorize!(ws), ws.Ainvs, ws.offsets
end

function random_spd(rng, n, density)
    edges = tril(sprand(rng, n, n, density), -1)
    W = edges + transpose(edges)
    return spdiagm(0 => 1.0 .+ vec(sum(W; dims=2))) - W
end

function check_error(actual, expected; entrywise=true)
    error = abs.(actual .- expected)
    @test maximum(error; init=0.0) <= 1e-12
    if entrywise
        @test maximum(error ./ max.(abs.(expected), eps(Float64)); init=0.0) <= 1e-12
    else
        @test maximum(error) / maximum(abs, expected) <= 1e-12
    end
end

function dense_traces(Cinv, Ainvs, offsets)
    return map(Ainvs, offsets) do A, offset
        rows = offset .+ axes(A, 1)
        sum(A .* view(Cinv, rows, rows))
    end
end

function check_selected(Cinv, factor, Ainvs, offsets; entrywise=true)
    S = HSquared.takahashi_selinv(factor)
    baseline = Reference.takahashi_selinv(factor)
    i, j, z = findnz(S)
    bi, bj, bz = findnz(baseline)
    @test i == bi && j == bj
    @test isequal(z, bz)
    check_error(z, Cinv[CartesianIndex.(i, j)]; entrywise)

    d = HSquared.takahashi_diag(factor)
    @test isequal(d, Reference.takahashi_diag(factor))
    check_error(d, diag(Cinv))

    strict = HSquared._selinv_zvals(factor; strict_order=true)
    per_pair = Reference._selinv_zvals(factor; per_pair=true)
    @test isequal(strict, per_pair)

    traces = HSquared.selinv_block_traces(factor, Ainvs, offsets)
    @test traces isa Vector{Float64}
    @test isequal(traces, Reference.selinv_block_traces(factor, Ainvs, offsets))
    check_error(traces, dense_traces(Cinv, Ainvs, offsets))
end

function warm_benchmark(factor, Ainvs, offsets; repeats=31)
    old() = Reference.selinv_block_traces(factor, Ainvs, offsets)
    new() = HSquared.selinv_block_traces(factor, Ainvs, offsets)
    @test isequal(old(), new())
    old_times, new_times = Float64[], Float64[]
    for _ in 1:repeats
        push!(old_times, @elapsed old())
        push!(new_times, @elapsed new())
    end
    before_ms = 1000 * sort!(old_times)[(repeats + 1) ÷ 2]
    after_ms = 1000 * sort!(new_times)[(repeats + 1) ÷ 2]
    before_bytes, after_bytes = @allocated(old()), @allocated(new())
    @test after_bytes < before_bytes
    @printf("MME n=%d nnz(L)=%d, warm median of %d calls: %.4f -> %.4f ms (%.2fx), %d -> %d bytes (%.1f%% fewer)\n",
        size(factor, 1), nnz(sparse(factor.L)), repeats, before_ms, after_ms,
        before_ms / after_ms, before_bytes, after_bytes, 100 * (1 - after_bytes / before_bytes))
end

@testset "Wave 40 selected inverse (#375)" begin
    @testset "Sparse SPD patterns and permutations" begin
        rng = MersenneTwister(375)
        band = spdiagm(-2 => fill(-0.2, 61), 0 => fill(2.0, 63), 2 => fill(-0.2, 61))
        disconnected = blockdiag(band, spdiagm(0 => [1.0, 2.5]), random_spd(rng, 20, 0.35))
        for C in (spdiagm(0 => [2.0]), disconnected, random_spd(rng, 73, 0.07),
                    random_spd(rng, 91, 0.20), random_spd(rng, 45, 0.85))
            n = size(C, 1)
            Ci = inv(Matrix(C))
            for perm in (Int[], collect(1:n), randperm(rng, n))
                factor = cholesky(Symmetric(C); perm)
                isempty(perm) || @test factor.p == perm
                check_selected(Ci, factor, [C, spdiagm(0 => [2.0])], [0, n - 1])
                @test isequal(HSquared.selinv_trace_against(factor, C, 0),
                              Reference.selinv_trace_against(factor, C, 0))
            end
        end
    end

    @testset "Pedigree MME, including near-boundary ratios" begin
        data = pedigree_data(56)
        for variances in ([1.0], [2e-8], [1.0, 0.49, 0.36], [1.0, 2e-8, 0.36])
            effects = data.effects[1:length(variances)]
            C, factor, Ainvs, offsets = mme_factor(data, effects, variances, 0.64)
            Ci = inv(Matrix(C))
            # Selected covariances include almost exact cancellations. Compare
            # them at the scale of the inverse, with bitwise baseline equality.
            # Diagonals and traces still use entrywise relative error.
            check_selected(Ci, factor, Ainvs, offsets; entrywise=false)
            check_selected(Ci, cholesky(Symmetric(C); perm=collect(size(C, 1):-1:1)),
                Ainvs, offsets; entrywise=false)
        end

        # Two full-sib families. This small MME also allows an entrywise
        # relative check of every selected covariance near the PE boundary.
        sire = [0, 0, 0, 0, 1, 1, 2, 2]
        dam = [0, 0, 0, 0, 3, 3, 4, 4]
        animal = repeat(5:8, 3)
        n = length(animal)
        Z = sparse(1:n, animal, 1.0, n, 8)
        D = sparse(1:n, dam[animal] .- 2, 1.0, n, 2)
        Ainv = HSquared.pedigree_inverse(collect(1:8), sire, dam)
        effects = [(Z, Ainv), (Z, spdiagm(0 => ones(8))), (D, spdiagm(0 => ones(2)))]
        small = (; y=collect(1.0:n), X=ones(n, 1), effects)
        C, factor, Ainvs, offsets = mme_factor(small, effects, [1.0, 2e-8, 0.36], 0.64)
        check_selected(inv(Matrix(C)), factor, Ainvs, offsets)
    end

    @testset "Trace weights, offsets and factor reuse" begin
        C = spdiagm(0 => [2.0, 4.0, 8.0])
        factor = cholesky(Symmetric(C))
        original_L = sparse(factor.L)
        weights = [spdiagm(0 => [2]), spdiagm(0 => Float32[3]), spdiagm(0 => [big"4.0"])]
        offsets = [0, 1, 2]
        @test isequal(HSquared.selinv_block_traces(factor, weights, offsets),
                      Reference.selinv_block_traces(factor, weights, offsets))
        @test isequal(HSquared.selinv_block_traces(factor, SparseMatrixCSC[], Int[]), Float64[])
        @test HSquared.selinv_block_traces(factor, [spzeros(0, 0)], [3]) == [0.0]
        zero_outside = sparse([1, 2], [1, 3], [2.0, -0.0], 3, 3)
        @test isequal(HSquared.selinv_block_traces(factor, [zero_outside], [0]),
                      Reference.selinv_block_traces(factor, [zero_outside], [0]))
        outside = sparse([2], [3], [1.0], 3, 3)
        @test_throws ArgumentError HSquared.selinv_block_traces(factor, [outside], [0])
        @test_throws ArgumentError HSquared.selinv_block_traces(factor, weights, [1, 2])
        @test_throws ArgumentError HSquared.selinv_block_traces(factor, [spzeros(2, 1)], [0])
        @test_throws ArgumentError HSquared.selinv_block_traces(factor, [spzeros(1, 1)], [3])
        @test_throws ArgumentError HSquared.selinv_block_traces(factor, [spzeros(1, 1)], [0.0])
        @test_throws ArgumentError HSquared.selinv_block_traces(factor, [ones(1, 1)], [0])
        tasks = [Threads.@spawn HSquared.selinv_block_traces(factor, weights, offsets) for _ in 1:4]
        @test all(task -> isequal(fetch(task), Reference.selinv_block_traces(factor, weights, offsets)), tasks)
        @test isequal(sparse(factor.L), original_L)
    end

    @testset "AI-REML log likelihood, components and SEs" begin
        data = pedigree_data(240)
        opts = (; initial=[1.0, 0.49, 0.36, 0.64], em_warmup=3, iterations=100)
        old = Reference.fit_sparse_multi_effect_aireml(data.y, data.X, data.effects; opts...)
        new = HSquared.fit_sparse_multi_effect_aireml(data.y, data.X, data.effects; opts...)
        @test old.converged && new.converged
        @test isequal(old.iterations, new.iterations)
        @test isequal(old.loglik, new.loglik)
        @test isequal(old.variance_components, new.variance_components)
        multi_se(vc) = HSquared.multi_effect_variance_component_standard_errors(
            data.y, data.X, data.effects, vc.sigmas, vc.sigma_e2)
        old_se = multi_se(old.variance_components)
        new_se = multi_se(new.variance_components)
        @test isequal(old_se, new_se)
        @test all(isfinite, new_se.sigmas) && isfinite(new_se.sigma_e2)

        Z, Ainv = first(data.effects)
        spec = HSquared.animal_model_spec(data.y, data.X, Z, Ainv)
        old_animal = HSquared._fit_ai_reml_diagnostics(spec; em_warmup=3,
            trace_evaluator=Reference.selinv_trace_against).fit
        new_animal = HSquared.fit_ai_reml(spec; em_warmup=3)
        @test old_animal.converged && new_animal.converged
        @test isequal(old_animal.likelihood.loglik, new_animal.likelihood.loglik)
        @test isequal(old_animal.variance_components, new_animal.variance_components)
        old_animal_se = HSquared.variance_component_standard_errors(old_animal)
        new_animal_se = HSquared.variance_component_standard_errors(new_animal)
        @test isequal(old_animal_se, new_animal_se)
        @test all(isfinite, new_animal_se)
    end

    @testset "Warm pedigree MME benchmark" begin
        @printf("Julia %s, Julia threads=%d, BLAS threads=%d\n", VERSION, Threads.nthreads(), BLAS.get_num_threads())
        for (q, covariates) in ((765, 0), (765, 10), (5250, 0))
            data = pedigree_data(q)
            if covariates > 0
                X = hcat(data.X, randn(MersenneTwister(375), length(data.y), covariates))
                data = merge(data, (; X))
            end
            _, factor, Ainvs, offsets = mme_factor(data, data.effects, [1.0, 0.49, 0.36], 0.64)
            warm_benchmark(factor, Ainvs, offsets)
        end
    end
end

end
