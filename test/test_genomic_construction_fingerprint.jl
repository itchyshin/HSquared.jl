# The portable fingerprint of a marker-built relationship, and the tolerance check that goes with it.
# The K and Q digests hash every bit of computed matrices, so they can differ between processors.
using Test, HSquared, LinearAlgebra, Random, SparseArrays

@testset "genomic construction fingerprint" begin
    construct = HSquared._genomic_activation_construction
    rebuilds = HSquared._genomic_matches_markers
    ids = ["a", "b", "c", "d"]
    names = ["m1", "m2", "m3"]
    M = [0.0 1.0 2.0; 2.0 1.0 0.0; 1.0 0.0 1.0; 0.0 2.0 1.0]
    tiny = construct(M, ids; marker_names = names)
    digest = tiny.provenance.construction_fingerprint

    @testset "it depends on the inputs and on nothing else" begin
        # Computed outside Julia (Python hashlib) from the byte layout in the docstring, so every
        # machine and Julia version must give this value.
        @test digest == "dfe388be068e6f5014a3f0343147a41cbf61f648b5413505a56afd1df7b818b0"
        value = copy(M); value[1, 1] = 0.25
        others = [
            construct(value, ids; marker_names = names),
            construct(M, ["b", "a", "c", "d"]; marker_names = names),
            construct(M, ids; marker_names = ["m1", "m2", "x"]),
            construct(M, ids),
            construct(M, ids; marker_names = names, ridge = 0.02),
        ]
        @test all(c -> c.provenance.construction_fingerprint != digest, others)
        pv = tiny.provenance
        parts = (pv.id_order_fingerprint, pv.marker_content_fingerprint)
        construction_digest = HSquared._genomic_construction_fingerprint
        @test construction_digest(parts..., "vanraden1", "sample", 0.01) == digest
        @test construction_digest(parts..., "vanraden2", "sample", 0.01) != digest
        @test construction_digest(parts..., "vanraden1", "supplied", 0.01) != digest
        # A supplied precision is an input itself, and its own digest is already portable.
        @test HSquared._genomic_precision_provenance(tiny.Q, ids).construction_fingerprint === nothing
    end

    rng = MersenneTwister(20261223)
    n = 60
    big_M = Float64.(rand(rng, 0:2, n, 200))
    big_ids = ["id$(i)" for i in 1:n]
    big = construct(big_M, big_ids)
    pv = big.provenance

    @testset "another BLAS kernel gives the same fingerprint and passes the check" begin
        kernel = Sys.ARCH === :aarch64 ? "ARMV8" : "Nehalem"
        mktempdir() do dir
            inputs, output = joinpath(dir, "in"), joinpath(dir, "out")
            write(inputs, big_M)
            # Raw numbers and plain lines, so the test needs no serialization library.
            code = """
                using HSquared
                M = read!($(repr(inputs)), Matrix{Float64}(undef, $n, 200))
                c = HSquared._genomic_activation_construction(M, ["id\$(i)" for i in 1:$n])
                write($(repr(output)), c.K, c.Q)
                println(c.provenance.construction_fingerprint)
                println(c.provenance.kernel_fingerprint)
                println(c.provenance.precision_fingerprint)
            """
            lines = readlines(addenv(
                `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code`,
                "OPENBLAS_CORETYPE" => kernel))
            other = merge(pv, (construction_fingerprint = lines[1], kernel_fingerprint = lines[2],
                               precision_fingerprint = lines[3]))
            K, Q = Matrix{Float64}(undef, n, n), Matrix{Float64}(undef, n, n)
            open(io -> (read!(io, K); read!(io, Q)), output)
            @test other.construction_fingerprint == pv.construction_fingerprint
            other.precision_fingerprint == pv.precision_fingerprint &&
                @info "this machine gives the same bits under both BLAS kernels"
            @test rebuilds(pv, K, Q, big_M, big_ids, nothing)
            @test rebuilds(other, big.K, big.Q, big_M, big_ids, nothing)
        end
    end

    @testset "tolerance check" begin
        K, Q = big.K, big.Q
        @test rebuilds(pv, K, Q, big_M, big_ids, nothing)
        @test rebuilds(pv, K .* (1 + 1e-14), Q .* (1 + 1e-14), big_M, big_ids, nothing)
        @test !rebuilds(pv, K, Q .* (1 + 1e-4), big_M, big_ids, nothing)
        @test !rebuilds(pv, K .* (1 + 1e-4), Q, big_M, big_ids, nothing)
        one_entry = copy(Q); one_entry[1, 1] *= 1 + 1e-4
        @test !rebuilds(pv, K, one_entry, big_M, big_ids, nothing)
        swap = [2; 1; 3:n]
        @test !rebuilds(pv, K, Q, big_M, big_ids[swap], nothing)
        @test !rebuilds(pv, K[swap, swap], Q[swap, swap], big_M, big_ids, nothing)
        @test !rebuilds(pv, K, Q, big_M, big_ids, ["m$(j)" for j in 1:200])
        value = copy(big_M); value[1, 1] = value[1, 1] == 0 ? 1 : 0
        @test !rebuilds(pv, K, Q, value, big_ids, nothing)
        # Anything incomplete or unusable is a "no", never an error.
        @test !rebuilds(pv, nothing, Q, big_M, big_ids, nothing)
        @test !rebuilds(pv, fill("text", n, n), Q, big_M, big_ids, nothing)
        @test !rebuilds(pv, K[1:2, 1:2], Q, big_M, big_ids, nothing)
        @test !rebuilds(pv, K, fill(NaN, n, n), big_M, big_ids, nothing)
        @test !rebuilds(pv, K, Q, fill(3.0, n, 200), big_ids, nothing)
        @test !rebuilds(pv, K, Q, "not markers", big_ids, nothing)
        @test !rebuilds(merge(pv, (construction_fingerprint = "0"^64,)), K, Q, big_M, big_ids, nothing)
        @test !rebuilds(merge(pv, (relationship_method = "vanraden2",)), K, Q, big_M, big_ids, nothing)
        @test !rebuilds(Base.structdiff(pv, (construction_fingerprint = 0,)), K, Q, big_M, big_ids, nothing)
        @test !rebuilds(HSquared._genomic_precision_provenance(Q, big_ids), K, Q, big_M, big_ids, nothing)
    end

    @testset "the boundary check stays closed without the markers" begin
        y = randn(rng, n)
        spec_for(Q; ids = big_ids) = animal_model_spec(y, ones(n, 1), sparse(1.0I, n, n), Q; ids = ids, method = :REML)
        spec = spec_for(big.Q)
        check = HSquared._genomic_boundary_precheck
        old_q = merge(pv, (precision_fingerprint = "0"^64,))
        old_k = merge(pv, (kernel_fingerprint = "0"^64,))
        @test check(spec, pv, big.K).ok
        @test check(spec, old_q, big.K).reason == "precision_fingerprint_mismatch"
        @test check(spec, old_k, big.K).reason == "kernel_fingerprint_mismatch"
        for old in (old_q, old_k, merge(old_q, old_k, (precision_fingerprint = "0"^64,)))
            @test check(spec, old, big.K; markers = big_M).ok
        end
        wrong = spec_for(big.Q .* (1 + 1e-4))
        @test check(wrong, pv, big.K; markers = big_M).reason == "precision_fingerprint_mismatch"
        @test check(spec, pv, big.K .* (1 + 1e-4); markers = big_M).reason == "kernel_fingerprint_mismatch"
        @test check(spec, old_q, big.K; markers = big_M[[2; 1; 3:n], :]).reason == "precision_fingerprint_mismatch"
        @test check(spec, old_q, big.K; markers = big_M, marker_names = ["m$(j)" for j in 1:200]).reason ==
              "precision_fingerprint_mismatch"
        @test check(spec_for(big.Q; ids = big_ids[[2; 1; 3:n]]), old_q, big.K; markers = big_M).reason ==
              "id_fingerprint_mismatch"
        # A supplied precision has no markers behind it, so markers cannot rescue it.
        supplied = merge(HSquared._genomic_precision_provenance(big.Q, big_ids), (precision_fingerprint = "0"^64,))
        @test check(spec, supplied, big.K; markers = big_M).reason == "precision_fingerprint_mismatch"

        fit(provenance; kwargs...) =
            HSquared._fit_ai_reml_genomic_boundary(spec; provenance = provenance, kernel = big.K, kwargs...)
        @test fit(old_q).fit === nothing
        direct, rescued = fit(pv), fit(old_q; markers = big_M)
        @test rescued.boundary.status == direct.boundary.status != "boundary_unresolved"
        @test rescued.fit.variance_components == direct.fit.variance_components
    end

    @testset "the R-like front end carries the field as R does" begin
        normalize = HSquared._normalize_provenance
        without(x) = Base.structdiff(x, (construction_fingerprint = 0,))
        @test normalize(pv).construction_fingerprint == pv.construction_fingerprint
        @test normalize(without(pv)).construction_fingerprint === missing
        for bad in ("not-a-sha", uppercase(pv.construction_fingerprint))
            @test_throws "construction fingerprint" normalize(merge(pv, (construction_fingerprint = bad,)))
        end
        supplied = HSquared._genomic_precision_provenance(big.Q, big_ids)
        @test normalize(supplied).construction_fingerprint === missing
        @test normalize(without(supplied)).construction_fingerprint === missing
        @test_throws "must leave its construction" normalize(
            merge(supplied, (construction_fingerprint = pv.construction_fingerprint,)))
    end
end
