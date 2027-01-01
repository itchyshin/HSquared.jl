using Test, HSquared, LinearAlgebra, SparseArrays

@testset "Joint metafounder and animal predictions (#53, #6)" begin
    ids = string.('a':'g')
    sire = ["0", "0", "a", "0", "c", "c", "e"]
    dam = ["0", "0", "b", "b", "d", "b", "f"]
    ped = normalize_pedigree(ids, sire, dam)
    groups = ["West", "East", "0", "West", "0", "0", "0"]
    labels = ["West", "East"]
    Γ = [0.52 -0.12; -0.12 0.34]
    rev = reverse(labels)
    named = HSMatrix(Γ[2:-1:1, 2:-1:1], rev, rev)
    y = [2.4, 0.3, 1.5, 1.7, 2.8, -0.6, 3.1, 0.8, 1.2]
    X = hcat(ones(9), [-2, 0, 1, -1, 3, 1, 2, 0, 2])
    Z = sparse(1:9, [7, 3, 2, 6, 3, 1, 7, 4, 6], ones(9), 9, 7)
    a, e = 1.7, 0.65

    @testset "Named Gamma and groups follow normalized IDs" begin
        perm = [7, 2, 4, 5, 1, 3, 6]
        by_id = HSNamed(ids[perm], groups[perm])
        for f in (metafounder_relationship, metafounder_relationship_inverse,
                  metafounder_inverse, metafounder_inbreeding)
            expected = f(ped, groups, Γ)
            @test f(ped, groups, named) ≈ expected
            @test f(ped, by_id, Γ) ≈ expected
            @test f(ped, by_id, named) ≈ expected
            @test f(ids[perm], sire[perm], dam[perm], HSNamed(ids, groups), named) ≈
                  f(ids[perm], sire[perm], dam[perm], groups[perm], named)
        end
        @test metafounder_inbreeding(ped, groups, named)[3:4] ≈ [-0.06, -0.06]
        @test named.rownames == named.colnames == rev
        @test Matrix(named) == Γ[2:-1:1, 2:-1:1]
        @test by_id.names == ids[perm]
    end

    @testset "The animal marginal agrees with the original supplied-variance solve" begin
        animal = metafounder_animal_model(y, X, Z, ped, groups, Γ, a, e)
        joint = HSquared.fit_metafounder(y, X, Z, ped, groups, Γ, a, e)
        @test fixed_effects(joint) ≈ fixed_effects(animal) atol = 1e-12
        @test fitted_values(joint) ≈ fitted_values(animal) atol = 1e-12
        for f in (breeding_values, prediction_error_variance, reliability, accuracy)
            @test f(joint).ids == f(animal).ids
            @test f(joint).values ≈ f(animal).values atol = 1e-12
        end
        # The lower-right block of the precision is conditional. Marginalize
        # the groups first to recover the animal-only precision.
        Q = Matrix(metafounder_inverse(ped, groups, Γ))
        Qaa = Q[3:end, 3:end]
        Qag = Q[3:end, 1:2]
        marginal = metafounder_relationship_inverse(ped, groups, Γ)
        @test !isapprox(Qaa, marginal)
        @test Qaa - Qag * (Q[1:2, 1:2] \ Qag') ≈ marginal atol = 1e-12

        # With a single base, every animal inherits the same group effect.
        # The fixed intercept absorbs it, so the data cannot reduce its PEV.
        one = HSquared.fit_metafounder(y, X, Z, ped, fill("base", 7), fill(0.35, 1, 1), a, e)
        group = result_payload(one)
        @test group.group_labels == ["base"]
        @test abs(only(group.metafounder_effects.values)) < 1e-12
        @test only(group.metafounder_prediction_error_variance.values) ≈ a * 0.35 atol = 1e-12
        @test abs(only(group.metafounder_reliability.values)) < 1e-12

        # The single-step correction vanishes when the supplied genomic
        # block equals the matching pedigree block, even in a different order.
        rows = [7, 2, 6, 4]
        genomic = metafounder_relationship(ped, groups, Γ)[rows, rows]
        step = fit_metafounder_single_step(y, X, Z, ped, HSNamed(reverse(ids), reverse(groups)),
                                            named, genomic, rows, a, e)
        @test breeding_values(step).values ≈ EBV(joint).values atol = 1e-12

        # Gamma = 0 is allowed for animal-only predictions. For the joint
        # system take the positive-definite limit and check both blocks.
        plain = henderson_mme(animal_model_spec(y, X, Z, pedigree_inverse(ped); ids), a, e)
        zero = metafounder_animal_model(y, X, Z, ped, groups, zeros(2, 2), a, e)
        @test EBV(zero).values ≈ EBV(plain).values atol = 1e-12
        for eps in (1e-5, 1e-9)
            small = HSquared.fit_metafounder(y, X, Z, ped, groups, eps * I(2), a, e)
            @test norm(metafounder_effects(small).values, Inf) < 4eps
            @test EBV(small).values ≈ EBV(plain).values atol = 5eps
            @test fitted_values(small) ≈ fitted_values(plain) atol = 5eps
            @test reliability(small).values ≈ reliability(plain).values atol = 5eps
        end
    end

    @testset "Ancestry traversal agrees with tabulation through repeated ancestors" begin
        # Three correlated groups, half-known parents, selfing and common ancestors.
        # Use the dense tabular recursion as an independent check on the sparse path.
        pedigree = normalize_pedigree(1:10, [0,0,0,1,0,2,4,5,7,9], [0,0,0,2,3,0,4,6,8,7];
                                       allow_selfing = true)
        assignment = ["C", "A", "B", "", "A", "C", "", "", "", ""]
        G = [0.32 0.08 -0.05; 0.08 0.71 0.2; -0.05 0.2 0.45]
        s, d, m, order = HSquared._metafounder_combined_indices(pedigree, assignment)
        @test order == ["C", "A", "B"]
        for covariance in (G, Diagonal(diag(G)), fill(0.4, 3, 3), zeros(3, 3))
            A = HSquared._metafounder_combined_A(m, covariance, s, d)
            F = metafounder_inbreeding(pedigree, assignment, covariance)
            @test F ≈ diag(A)[4:end] .- 1 atol = 1e-13
            if isposdef(covariance)
                Q = metafounder_inverse(pedigree, assignment, covariance)
                @test issparse(Q) && issymmetric(Q)
                @test Q * A ≈ I atol = 1e-12
            else
                @test_throws ArgumentError metafounder_inverse(pedigree, assignment, covariance)
            end
        end
        @test metafounder_inbreeding(pedigree, assignment, zeros(3, 3)) ≈
              inbreeding_coefficients(pedigree) atol = 1e-13

        # A chain long enough for a parent weight to underflow. Every animal
        # after the first has one known parent and one from the same base.
        n = 1100
        chain = normalize_pedigree(1:n, 0:(n - 1), zeros(Int, n))
        @test metafounder_inbreeding(chain, fill("g", n), fill(0.4, 1, 1)) ≈
              fill(0.2, n) atol = 1e-12
    end

    @testset "Independent permutations of observations, design, group vector and Gamma" begin
        r = [8, 4, 9, 2, 6, 3, 5, 1, 7]
        p = [3, 6, 4, 5, 2, 7, 1]
        permuted = HSMatrix(Matrix(Z[r, p]), nothing, ids[p])
        by_id = HSNamed(reverse(ids), reverse(groups))
        reference = HSquared.fit_metafounder(y, X, Z, ped, groups, Γ, a, e)
        # Reuse a group label for an animal. The two ID spaces must stay separate.
        renamed = ["West"; ids[2:end]]
        actual = HSquared.fit_metafounder(y[r], X[r, :], permuted, ped, by_id,
                                          Matrix(named), a, e; gamma_labels = rev, ids = renamed)
        @test fitted_values(actual) ≈ fitted_values(reference)[r] atol = 1e-12
        @test fixed_effects(actual) ≈ fixed_effects(reference) atol = 1e-12
        @test EBV(actual).ids == renamed
        @test metafounder_effects(actual).ids == labels
        for f in (EBV, metafounder_effects, prediction_error_variance, reliability)
            @test f(actual).values ≈ f(reference).values atol = 1e-12
        end
        payload = result_payload(actual)
        payload.breeding_values.values[1] = NaN
        payload.metafounder_effects.values[1] = NaN
        payload.Gamma[1, 1] = 0.0
        payload.group_labels[1] = "other"
        renamed[1] = "changed"
        @test EBV(actual).ids[1] == "West"
        @test metafounder_effects(actual).ids[1] == "West"
        @test isfinite(EBV(actual).values[1]) && isfinite(metafounder_effects(actual).values[1])
        @test gamma_matrix(actual) == Γ
    end

    @testset "Invalid names, assignments and variances fail before prediction" begin
        solve(g = groups, G = Γ; kw...) = HSquared.fit_metafounder(y, X, Z, ped, g, G, a, e; kw...)
        for bad in (["East", "other"], ["East", "East"], ["", "East"], ["West"])
            @test_throws ArgumentError solve(groups, HSMatrix(Γ, bad, bad))
            @test_throws ArgumentError solve(; gamma_labels = bad)
        end
        @test_throws ArgumentError solve(groups, HSMatrix(Γ, rev, labels))
        @test_throws ArgumentError solve(groups, HSMatrix(Γ, nothing, labels))
        @test_throws ArgumentError solve(groups, named; gamma_labels = labels)
        @test_throws ArgumentError solve(; max_relationship_cache = 6)
        for bad in (["extra"; ids[2:end]], ["b"; ids[2:end]])
            @test_throws ArgumentError solve(HSNamed(bad, groups))
            @test_throws ArgumentError HSquared.fit_metafounder(
                y, X, HSMatrix(Matrix(Z), nothing, bad), ped, groups, Γ, a, e)
        end
        for bad in ("abcdefg", reshape(ids, 1, :), [missing; ids[2:end]],
                    ["b"; ids[2:end]], [""; ids[2:end]], ids[2:end])
            @test_throws ArgumentError solve(; ids = bad)
        end
        for bad in (reshape(groups, :, 1), "ABCDEFG", [missing; groups[2:end]], groups[2:end])
            @test_throws ArgumentError solve(bad)
        end
        for G in (zeros(2, 2), fill(0.3, 2, 2), [0.5 0.1; -0.1 0.3],
                  [0.4 0.7; 0.7 0.3], [2.0 0; 0 0.3], [NaN 0; 0 0.4], [Inf 0; 0 0.4])
            @test_throws ArgumentError solve(groups, G)
        end
        for bad in (0.0, -1.0, Inf, NaN)
            @test_throws ArgumentError HSquared.fit_metafounder(y, X, Z, ped, groups, Γ, bad, e)
            @test_throws ArgumentError HSquared.fit_metafounder(y, X, Z, ped, groups, Γ, a, bad)
        end
        @test_throws ArgumentError HSquared.fit_metafounder(y, X, Z[:, 2:end], ped, groups, Γ, a, e)
    end

    @testset "Base R covariance projection with repeats and an unobserved animal" begin
        # Rscript --vanilla comparator/test-w76-metafounder-mme.R
        rows = readlines(joinpath(@__DIR__, "fixtures", "w76_metafounder_mme.csv"))
        @test popfirst!(rows) == "metric,id,value"
        ref = Dict{Tuple{String,String},Float64}()
        for line in rows
            key, id, v = split(line, ',')
            ref[key, id] = parse(Float64, v)
        end
        @test length(ref) == length(rows) == 47
        reference(key, names) = [ref[key, string(id)] for id in names]

        fit = HSquared.fit_metafounder(y, X, Z, ped, groups, named, a, e)
        @test fixed_effects(fit) ≈ reference("beta", ["intercept", "x"]) atol = 1e-12
        @test fitted_values(fit) ≈ reference("fitted", 1:9) atol = 1e-12
        @test gamma_matrix(fit) == Γ
        @test fit.group_labels == labels
        @test eltype(fit.group_labels) == String
        @test metafounder_effects(fit).ids == labels
        @test metafounder_effects(fit).values ≈ reference("effect", labels) atol = 1e-12
        @test breeding_values(fit).ids == ids
        @test EBV(fit).values == BLUP(fit).values
        @test EBV(fit).values ≈ reference("effect", ids) atol = 1e-12
        @test variance_components(fit) == (sigma_a2 = a, sigma_e2 = e)
        @test heritability(fit) ≈ a / (a + e)
        @test issparse(fit.mme.spec.Z) && issparse(fit.mme.spec.Ainv)
        @test fit.mme.spec.Z == hcat(spzeros(9, 2), Z)
        @test fit.mme.spec.relationship_diag ≈ reference("diagonal", [labels; ids])
        @test fit_diagnostics(fit).target == :metafounder
        @test fit_diagnostics(fit).variance_components_source == :supplied
        @test fit_diagnostics(fit).loglik === nothing
        @test fit_diagnostics(fit).iterations == 0

        for method in (:auto, :dense, :selinv)
            payload = result_payload(fit; method)
            @test payload.kind == :metafounder
            @test payload.group_labels == labels
            @test payload.n_metafounders == 2
            @test payload.row_kind == [fill(:metafounder, 2); fill(:animal, 7)]
            @test payload.breeding_values.ids == ids
            @test payload.breeding_values.values ≈ reference("effect", ids) atol = 1e-12
            @test payload.metafounder_effects.values ≈ reference("effect", labels) atol = 1e-12
            @test payload.predictions ≈ fitted_values(fit)
            @test payload.fixed_effects ≈ fixed_effects(fit)
            @test payload.Gamma == Γ
            @test payload.metafounder_prediction_error_variance.ids == labels
            @test payload.metafounder_prediction_error_variance.values ≈ reference("pev", labels) atol = 1e-12
            @test payload.metafounder_reliability.values ≈ reference("reliability", labels) atol = 1e-12
            @test payload.prediction_error_variance.ids == payload.reliability.ids == ids
            @test payload.prediction_error_variance.values ≈ reference("pev", ids) atol = 1e-12
            @test payload.reliability.values ≈ reference("reliability", ids) atol = 1e-12
            @test prediction_error_variance(fit; method).values ≈ payload.prediction_error_variance.values
            @test reliability(fit; method).values ≈ payload.reliability.values
            @test accuracy(fit; method).values ≈ sqrt.(payload.reliability.values)
        end
    end
end
