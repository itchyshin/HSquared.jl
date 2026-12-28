module Wave62CovarianceLRT

using HSquared
using LinearAlgebra
using SparseArrays
using Test

# Independent pedigree REML targets from comparator/test-w62-covariance-lrt.R.
# No R installation or live sibling checkout is required to run these tests.
const fixtures = joinpath(@__DIR__, "fixtures")
rows(path) = [split(line, ',') for line in readlines(path)[2:end]]
function inputs()
    root = joinpath(fixtures, "structured_covariance_parity")
    ped = rows(joinpath(root, "pedigree.csv"))
    obs = rows(joinpath(root, "phenotypes.csv"))
    ids = first.(ped)
    Ainv = pedigree_inverse(ids, getindex.(ped, 2), getindex.(ped, 3))
    Z = Float64[row[2] == id for row in obs, id in ids]
    X = hcat(ones(length(obs)), parse.(Float64, getindex.(obs, 3)))
    Y = [parse(Float64, row[k]) for row in obs, k in 4:5]
    return (; Y, X, Z, Ainv, ids, traits = ["trait1", "trait2"])
end

function check_fit(fit, target, d)
    @test fit.converged
    payload = multivariate_result_payload(fit)
    key(s) = target[payload.genetic_structure * "_" * s]
    @test payload.n_genetic_params == (fit.genetic_structure == :diagonal ? 2 : 3)
    @test payload.loglik ≈ key("loglik") atol = 2e-6
    @test payload.breeding_values.ids == d.ids
    @test payload.traits == d.traits
    @test !hasproperty(payload, :reml_context)
    for (name, M) in (("G", payload.genetic_covariance), ("R", payload.residual_covariance))
        for j in 1:2, i in j:2
            @test M[i, j] ≈ key("$name$i$j") atol = 1e-4
        end
    end
    for j in 1:2
        @test payload.fixed_effects[1, j] ≈ key("intercept$j") atol = 1e-5
        @test payload.fixed_effects[2, j] ≈ key("slope$j") atol = 1e-5
        @test payload.heritability[j] ≈ key("h2_$j") atol = 1e-4
        for (i, id) in enumerate(d.ids)
            @test payload.breeding_values.values[i, j] ≈ key("ebv$(j)_$id") atol = 1e-4
        end
    end
end

function check_uncertainty(fit, Y, d, target, scale)
    # Change units after fitting to isolate the post-fit information calculation.
    D = Diagonal([1.0, scale])
    scaled = merge(fit, (genetic_covariance = D * fit.genetic_covariance * D,
                         residual_covariance = D * fit.residual_covariance * D))
    # Elementwise scaling avoids propagating NaN into an observed trait.
    Ys = Y .* transpose(diag(D))
    se = multivariate_covariance_standard_errors(scaled, Ys, d.X, d.Z, d.Ainv)
    for (name, M) in (("G", se.genetic_covariance), ("R", se.residual_covariance))
        for j in 1:2, i in j:2
            @test M[i, j] / D[i, i] / D[j, j] ≈ target["se_$name$i$j"] rtol = 3e-4
        end
    end
    @test se.heritability ≈ [target["se_h2_1"], target["se_h2_2"]] rtol = 3e-4
    @test se.genetic_correlation[2, 1] ≈ target["se_rg"] rtol = 3e-4
    ci = genetic_correlation_interval(scaled, Ys, d.X, d.Z, d.Ainv)
    r = fit.genetic_correlation[2, 1]
    half = 1.959963984540054 * target["se_rg"] / (1 - r^2)
    @test only(ci.lower) ≈ tanh(atanh(r) - half) atol = 2e-4
    @test only(ci.upper) ≈ tanh(atanh(r) + half) atol = 2e-4
end

@testset "Pedigree REML and covariance tests against nlme (#42, #49)" begin
    d = inputs()
    ref = rows(joinpath(fixtures, "w62_covariance_lrt.csv"))
    pairs = map((false, true)) do masked
        target = Dict(r[1] => parse(Float64, r[masked ? 3 : 2]) for r in ref)
        Y = copy(d.Y)
        masked && (Y[1:4:end, 2] .= NaN)
        # The two missing-value encodings and sparse/dense inputs describe the same data.
        Ym = replace(Y, NaN => missing)
        a = fit_multivariate_reml(Y, d.X, sparse(d.Z), d.Ainv;
            genetic_structure = :diagonal, ids = d.ids, traits = d.traits)
        b = fit_multivariate_reml(Ym, d.X, d.Z, Matrix(d.Ainv); ids = d.ids, traits = d.traits)
        check_fit(a, target, d)
        check_fit(b, target, d)
        for scale in (1.0, 1e-8, 1e8)
            check_uncertainty(b, Y, d, target, scale)
        end
        cmp = covariance_structure_lrt(a, b)
        @test cmp.df == target["df"]
        @test !cmp.boundary && cmp.reference == :chisq
        @test cmp.statistic ≈ target["statistic"] atol = 3e-6
        @test cmp.pvalue ≈ target["pvalue"] atol = 2e-6
        @test a.reml_context.nobs == b.reml_context.nobs == target["nobs"]
        (a, b)
    end
    a, b = pairs[1]
    @test_throws ArgumentError covariance_structure_lrt(a, pairs[2][2])
    @test_throws ArgumentError covariance_structure_lrt(a, merge(b, (traits = reverse(b.traits),)))
    changed = merge(b.breeding_values, (ids = reverse(b.breeding_values.ids),))
    @test_throws ArgumentError covariance_structure_lrt(a, merge(b, (breeding_values = changed,)))

    @testset "Same dimensions do not imply the same REML data" begin
        # Mutate a single entry, including the last partial digest buffer.
        # Testing the recorded inputs separately avoids confounding a refusal
        # with optimizer failure on the perturbed model.
        for (key, M) in ((:response, d.Y), (:fixed, d.X), (:incidence, d.Z),
                         (:precision, Matrix(d.Ainv)))
            changed = copy(M)
            changed[end] += 0.01
            signature = HSquared._mv_input_signature(changed)
            context = merge(b.reml_context, NamedTuple{(key,)}((signature,)))
            @test_throws ArgumentError covariance_structure_lrt(a, merge(b, (reml_context = context,)))
        end
        x = zeros(64, 32)
        sig = HSquared._mv_input_signature(x)
        @test sig == HSquared._mv_input_signature(sparse(-x))
        @test sig != HSquared._mv_input_signature(reshape(x, 32, 64))
        for k in (1, 1024, 1025, 2048)
            x[k] = 1
            @test sig != HSquared._mv_input_signature(x)
            x[k] = 0
        end
        legacy = (; b.genetic_covariance, b.genetic_structure, b.genetic_rank, b.loglik, b.converged)
        @test_throws ArgumentError covariance_structure_lrt(a, legacy)
        # An intercept shift leaves REML unchanged but changes the data.
        shifted = fit_multivariate_reml(d.Y .+ 1, d.X, d.Z, d.Ainv; ids = d.ids, traits = d.traits)
        @test shifted.converged
        @test shifted.loglik ≈ b.loglik atol = 1e-6
        @test_throws ArgumentError covariance_structure_lrt(a, shifted)
    end

    @testset "A worse full fit retains the signed statistic and has no p-value" begin
        for gap in (1e-4, 1e-9, eps(a.loglik))
            worse = merge(b, (loglik = a.loglik - gap,))
            cmp = @test_logs (:warn, r"negative likelihood-ratio statistic") covariance_structure_lrt(a, worse)
            @test cmp.statistic == 2 * (worse.loglik - a.loglik) < 0
            @test ismissing(cmp.pvalue)
            @test cmp.df == 1 && !cmp.boundary
            @test occursin("negative", cmp.note)
        end
        tie = @test_logs covariance_structure_lrt(a, merge(b, (loglik = a.loglik,)))
        @test tie.statistic == 0 && tie.pvalue == 1
        @test nested_lrt(0.0, -0.5; df = 1).pvalue == 1
    end

    @testset "Animal-only inference checks its inputs (#6)" begin
        pe = merge(b, (permanent_covariance = b.genetic_covariance,))
        @test_throws ArgumentError multivariate_result_payload(pe)
        @test_throws ArgumentError covariance_structure_lrt(a, pe)
        masked = copy(d.Y)
        masked[1, 1] = NaN
        for bad in ((masked, d.X, d.Z), (d.Y[2:end, :], d.X[2:end, :], d.Z[2:end, :]),
                    (d.Y[:, 1:1], d.X, d.Z), (hcat(d.Y, d.Y), d.X, d.Z),
                    (d.Y, d.X[:, 1:1], d.Z),
                    (d.Y, d.X[2:end, :], d.Z), (d.Y, vcat(d.X, d.X), d.Z),
                    (d.Y, d.X, d.Z[2:end, :]), (d.Y, d.X, vcat(d.Z, d.Z)),
                    (d.Y, d.X, d.Z[:, 2:end]), (d.Y, d.X, hcat(d.Z, d.Z)))
            @test_throws ArgumentError multivariate_covariance_standard_errors(b, bad..., d.Ainv)
            @test_throws ArgumentError genetic_correlation_interval(b, bad..., d.Ainv)
        end
        @test_throws ArgumentError multivariate_covariance_standard_errors(
            b, d.Y, d.X, d.Z[:, 2:end], d.Ainv[2:end, 2:end])
    end
end

end
