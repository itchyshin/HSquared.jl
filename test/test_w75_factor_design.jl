using HSquared, LinearAlgebra, TOML, Test

@testset "Wave 75 categorical fixed effects against R" begin
    oracle = TOML.parsefile(joinpath(@__DIR__, "fixtures", "w75_factor_design.toml"))
    ids = oracle["animal_ids"]
    base_order = oracle["base_order"]
    group = oracle["group"]
    data = (; id = oracle["id"], y = oracle["y"], age = oracle["age"], group,
            code = oracle["code"],
            batch = HSFactor(group; levels = oracle["batch_levels"], ordered = true),
            ordered_batch = HSFactor(group; levels = base_order, ordered = true))
    pedigree = (; id = ids, sire = oracle["sire"], dam = oracle["dam"])
    bundle = hs_data(data; pedigree)

    for name in ("treatment", "ordered", "collapsed", "prefixed", "refactor", "unordered", "as_factor", "exclude", "partial", "ordered_ml")
        @testset "$name" begin
            REML = name != "ordered_ml"
            reference = oracle[name]
            parsed = HSquared.parse_r_formula("y ~ $(only(reference["rhs"])) + animal(1 | id)")
            formula = HSFormula(parsed.lhs, parsed.rhs, parsed.source,
                                Dict{Any,Function}(:base_order => () -> base_order))
            spec = model_spec(formula, bundle; REML)
            payload = HSquared.build_payload(spec)
            X = reshape(reference["design"], length(data.y), :)
            @test spec.fixed.colnames == reference["columns"]
            @test spec.fixed.design ≈ X atol = 1e-13
            @test collect(keys(spec.fixed.contrasts)) == Symbol.(reference["contrast_terms"])
            @test collect(values(spec.fixed.contrasts)) == reference["contrast_families"]
            @test payload.metadata.fixed_colnames == reference["columns"]
            @test payload.X == spec.fixed.design

            if haskey(reference, "loglik") && REML
                fit = hsquared(formula, bundle; REML)
                beta = fixef(fit)
                @test beta.names == reference["columns"]
                @test beta.values ≈ reference["beta"] atol = 2e-6
                vc = variance_components(fit)
                @test vc.component == ["animal", "residual"]
                @test vc.estimate ≈ [only(reference["va"]), only(reference["ve"])] rtol = 2e-5
                @test logLik(fit) ≈ only(reference["loglik"]) atol = 1e-8
                bv = breeding_values(fit)
                @test bv.id == ids
                @test bv.value ≈ reference["ebv"] atol = 2e-6
                by_animal = Dict(zip(ids, reference["ebv"]))
                @test fitted(fit) ≈ X * reference["beta"] + getindex.(Ref(by_animal), data.id) atol = 3e-6
            elseif !REML
                @test payload.method == "ML"
                @test_throws "ML estimation" hsquared(formula, bundle; REML)
                ped = normalize_pedigree(pedigree.id, pedigree.sire, pedigree.dam)
                fit = fit_animal_model(payload.y, payload.X, payload.Z, pedigree_inverse(ped);
                                       ids = payload.ids, method = :ML)
                @test fit.converged
                @test fit.likelihood.loglik ≈ only(reference["loglik"]) atol = 1e-8
                va, ve = only(reference["va"]), only(reference["ve"])
                @test gaussian_loglik(fit.spec, va, ve).loglik ≈ only(reference["loglik"]) atol = 1e-10
                # Compare conditional predictions at matched variances so optimizer stopping cannot mask a design error.
                equations = henderson_mme(fit.spec, va, ve)
                @test fixed_effects(equations) ≈ reference["beta"] atol = 1e-11
                bv = breeding_values(equations)
                @test bv.ids == ids
                @test bv.values ≈ reference["ebv"] atol = 1e-11
            end
        end
    end

    @testset "arguments, level order and fixed-frame errors" begin
        fit_spec(term) = model_spec(HSquared.parse_r_formula("y ~ $term + animal(1 | id)"), bundle)
        @test fit_spec("factor(group, lev = c(\"hi\", \"lo\", \"med\", \"top\"))").fixed.colnames ==
            ["(Intercept)", ["factor(group, lev = c(\"hi\", \"lo\", \"med\", \"top\"))$level" for level in ("lo", "med", "top")]...]
        @test fit_spec("factor(x = code)").fixed.design == fit_spec("factor(code)").fixed.design
        macro_spec = model_spec(@hs(y ~ ordered(group, levels = base_order) * age + animal(1 | id)), bundle)
        @test macro_spec.fixed.colnames == oracle["ordered"]["columns"]
        @test macro_spec.fixed.design ≈ reshape(oracle["ordered"]["design"], length(data.y), :) atol = 1e-13
        @test_throws "Missing values in fixed-effect variables" fit_spec("factor(group, exclude = \"med\")")
        @test_throws "Missing values in fixed-effect variables" fit_spec("factor(group, levels = c(\"hi\", \"med\"))")
        @test_throws "only one observed level" fit_spec("factor(group, labels = c(\"A\", \"A\", \"A\", \"A\"))")
        @test_throws "rank deficient" fit_spec("as.factor(batch)")
        @test_throws "invalid 'labels'" fit_spec("factor(group, labels = c(\"A\", \"B\"))")
        @test_throws "factor levels must be unique" fit_spec("factor(group, c(\"hi\", \"med\", \"lo\", \"top\", \"top\"))")
        @test_throws "matched more than once" fit_spec("factor(group, levels = \"hi\", levels = \"med\")")
        @test_throws "ambiguous" fit_spec("factor(group, l = \"G\")")
        @test_throws "ordered" fit_spec("ordered(group, ordered = FALSE)")
        @test_throws "not supported" fit_spec("as.factor(group, labels = \"A\")")
        @test_throws "Retaining NA" fit_spec("factor(group, c(NA, \"lo\", \"hi\"), exclude = NULL)")
    end
end
