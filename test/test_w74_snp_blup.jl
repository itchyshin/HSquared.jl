# Independent R marginal GLS and rrBLUP comparison. See comparator/test-w74-snp-blup.R.
module W74MarkerPayload
using Test, HSquared, SparseArrays, LinearAlgebra

const rows = split.(readlines(joinpath(@__DIR__, "fixtures", "w74_snp_blup.csv"))[2:end], ',')
labels(field) = String[r[2] for r in rows if r[1] == field]
numbers(field) = Float64[parse(Float64, r[3]) for r in rows if r[1] == field]
const snps = labels("p")
const ids = labels("M.Z")
const M = hcat([numbers("M." * s) for s in snps]...)
const y = numbers("y")
const x = numbers("x")
const X = hcat(ones(length(y)), x)
const record_ids = labels("y")
const record = Int.(indexin(record_ids, ids))
const Z = sparse(1:length(y), record, 1.0, length(y), length(ids))
const supplied = (variance_components = (sigma_g2 = 1.6, sigma_e2 = 0.64),)
const payload = (; y, X, Z, ids, markers = M, marker_names = snps,
                 relationship_source = "markers", relationship = "genomic", ridge = 0.01,
                 family = "gaussian", method = "REML", metadata = (fixed_colnames = ["(Intercept)", "x"],))
const animals = [3,8,4,2,6,9,5,1,7]
const loci = [4,1,6,3,5,2]
const shuffled = HSMatrix(M[animals, loci], ids[animals], snps[loci])
route(p, mode) = HSquared.fit_payload(p, mode == "genomic" ? :genomic : :snp_blup;
                                      engine_control = mode == "supplied" ? supplied : (;))

function compare_fit(r, mode)
    getref(field) = numbers(mode * "." * field)
    tol = mode == "supplied" ? 1e-10 : 1e-6
    @test r.converged
    @test r.nobs == length(y)
    @test r.variance_components.component == labels(mode * ".vc")
    @test r.variance_components.estimate ≈ getref("vc") atol = tol
    @test only(r.heritability.estimate) ≈ first(getref("vc")) / sum(getref("vc")) atol = tol
    @test r.fixed_effects.names == labels(mode * ".beta")
    @test r.fixed_effects.values ≈ getref("beta") atol = tol
    @test r.breeding_values.id == labels(mode * ".bv")
    @test r.breeding_values.value ≈ getref("bv") atol = tol
    @test r.random_effects.genomic == r.breeding_values
    pred = r.predictions[Symbol(".fitted")]
    @test pred ≈ getref("fitted") atol = tol
    @test pred ≈ X * r.fixed_effects.values + Z * r.breeding_values.value atol = 1e-10
    if mode == "supplied"
        @test r.loglik === nothing && !haskey(r, :df)
    else
        @test r.loglik ≈ only(getref("loglik")) atol = 1e-8
        @test r.df == size(X, 2) + 2
    end
    mode == "genomic" && return
    @test r.diagnostics.n_markers == size(M, 2)
    @test r.diagnostics.variance_components == (mode == "supplied" ? "supplied" : "estimated_snp_blup_reml")
    @test r.diagnostics.optimizer_status == (mode == "supplied" ? "not_run" : "converged")
    @test r.marker_effects.marker == labels(mode * ".effect")
    @test r.marker_effects.effect ≈ getref("effect") atol = tol
    @test r.marker_allele_frequencies ≈ numbers("p") atol = 1e-14
    shares = r.marker_variance_explained
    @test shares.marker == snps
    @test shares.effect == r.marker_effects.effect
    @test shares.centered_marker_variance ≈ numbers("cmv") atol = 1e-14
    @test shares.contribution ≈ getref("contribution") atol = tol
    @test shares.proportion ≈ getref("share") atol = tol
    @test sum(shares.proportion) ≈ 1
end

@testset "Named genotypes in the R payload (#6, #49)" begin
    @test length(unique(record_ids)) == length(ids) - 1
    @test ids[end] ∉ record_ids
    @test maximum(abs, numbers("p") - vec(sum(M; dims = 1)) / (2 * size(M, 1))) > 0.05
    @testset "$mode" for mode in ("supplied", "reml", "genomic")
        base = route(payload, mode)
        compare_fit(base.result, mode)
        byname = route(merge(payload, (markers = shuffled,)), mode)
        compare_fit(byname.result, mode)
        if mode == "genomic"
            @test isequal(byname.result.relationship_provenance, base.result.relationship_provenance)
        else
            @test byname.native.gebv ≈ Z * byname.result.breeding_values.value atol = 1e-11
            @test byname.native.k ≈ 2 * sum(numbers("p") .* (1 .- numbers("p")))
        end
        # Z has an independent column permutation. Its rows stay in response order.
        design = HSMatrix(Matrix(Z[:, end:-1:1]), nothing, reverse(ids))
        result = route(merge(payload, (markers = shuffled, Z = design)), mode).result
        compare_fit(result, mode)
        @test result.breeding_values.value ≈ base.result.breeding_values.value atol = 1e-10
    end
    @testset "Column labels and fallback" begin
        p = merge(payload, (markers = shuffled, marker_names = nothing))
        r = route(p, "supplied").result
        @test r.marker_effects.marker == snps[loci]
        @test r.marker_effects.effect ≈ numbers("supplied.effect")[loci] atol = 1e-10
        @test r.marker_variance_explained.marker == snps[loci]
        @test r.marker_variance_explained.proportion ≈ numbers("supplied.share")[loci] atol = 1e-10
        blank = route(merge(payload, (marker_names = nothing,)), "supplied").result
        @test blank.marker_effects.marker == string.(1:size(M, 2))
        shares = HSquared.snp_blup_variance_explained(zeros(length(snps)), shuffled)
        @test shares.marker == snps[loci]
        @test all(ismissing, shares.proportion)
    end
    @testset "Allele recoding and record order" begin
        flipped = copy(M)
        flipped[:, 3] .= 2 .- flipped[:, 3]
        a = numbers("supplied.effect")
        a[3] *= -1
        perm = reverse(eachindex(y))
        p = merge(payload, (markers = HSMatrix(flipped[animals, loci], ids[animals], snps[loci]),
                            Z = Z[perm, :], X = X[perm, :], y = y[perm]))
        r = route(p, "supplied").result
        @test r.marker_effects.effect ≈ a atol = 1e-10
        @test r.marker_allele_frequencies[3] ≈ 1 - numbers("p")[3]
        @test r.marker_variance_explained.proportion ≈ numbers("supplied.share") atol = 1e-10
        @test r.breeding_values.value ≈ numbers("supplied.bv") atol = 1e-10
        @test r.predictions[Symbol(".fitted")] ≈ numbers("supplied.fitted")[perm] atol = 1e-10
    end
    @testset "Formula and R-style extractors" begin
        # The formula takes both orders from the matrix itself.
        data = (; id = record_ids, x, y)
        for mode in ("supplied", "reml")
            ec = mode == "supplied" ? merge((target = "snp_blup",), supplied) : (target = "snp_blup",)
            fit = hsquared(@hs(y ~ x + genomic(1 | id, markers = shuffled)), data;
                            control = hs_control(engine = "julia", engine_control = ec))
            effects, shares = marker_effects(fit), marker_variance_explained(fit)
            @test effects.marker == shares.marker == snps[loci]
            @test effects.effect ≈ numbers(mode * ".effect")[loci] atol = 1e-6
            @test shares.proportion ≈ numbers(mode * ".share")[loci] atol = 1e-6
            @test fit.result.breeding_values.id == ids[animals]
            @test fit.result.breeding_values.value ≈ numbers(mode * ".bv")[animals] atol = 1e-6
            @test fit.result.predictions[Symbol(".fitted")] ≈ numbers(mode * ".fitted") atol = 1e-6
        end
    end
    @testset "Reject ambiguous coordinates before fitting" begin
        missing_dosage = Matrix{Union{Missing,Float64}}(M)
        missing_dosage[end, 1] = missing # even unrecorded animals receive predictions
        invalid = [
            (markers = missing_dosage,) => "markers",
            (markers = fill(Inf, size(M)),) => "markers",
            (markers = fill(2.1, size(M)),) => "markers",
            (ids = [ids[1:end-1]; ids[1]],) => "ids",
            (ids = ids[2:end],) => "ids",
            (ids = [ids[1:end-1]; missing],) => "ids",
            (marker_names = snps[2:end],) => "marker_names",
            (marker_names = [snps[1:end-1]; ""],) => "marker_names",
            (marker_names = fill("m", length(snps)),) => "marker_names",
            (markers = HSMatrix(M, [ids[1:end-1]; "new"], snps),) => "markers row names",
            (markers = HSMatrix(M, ids, [snps[1:end-1]; "new"]),) => "markers column names",
            (markers = HSMatrix(M, fill("a", length(ids)), snps),) => "markers row names",
            (markers = HSMatrix(M, ids, fill("m", length(snps))),) => "markers column names",
            (Z = HSMatrix(Matrix(Z), nothing, [ids[1:end-1]; "new"]),) => "Z column names",
            (Z = Z[:, 1:end-1],) => "Z",
            (Z = Z[2:end, :],) => "Z",
            (markers = nothing,) => "marker",
        ]
        for (change, field) in invalid, mode in ("supplied", "genomic")
            err = try
                route(merge(payload, change), mode)
                nothing
            catch ex
                ex
            end
            @test err isa HSquaredError && err.class == :error && occursin(field, err.message)
        end
    end
    @testset "One animal per record, sparse structural zeros allowed" begin
        extra = copy(Z)
        extra[1, end] = 1
        extra[1, end] = 0
        @test nnz(extra) > nnz(Z)
        @test route(merge(payload, (Z = extra,)), "supplied").result.breeding_values.value ≈
              numbers("supplied.bv") atol = 1e-10
        for mode in ("supplied", "genomic"), (col, v) in ((record[1], 0), (record[1], 0.5), (9, 1))
            bad = copy(Z)
            bad[1, col] = v
            @test_throws "one animal per record" route(merge(payload, (Z = bad,)), mode)
        end
    end
end
end
