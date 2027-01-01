using Test, HSquared, JSON3

@testset "result functions refuse an object that is not a fit, with R's text" begin
    answers = JSON3.read(read(joinpath(@__DIR__, "fixtures", "r_oracle", "not_a_fit.json"), String))
    @test length(answers) == 63
    for (name, text) in answers
        f = getfield(HSquared, name)
        for object in (1, "x", [1.0, 2.0], nothing)
            e = try f(object); nothing catch err; err end
            @test e isa HSquaredError
            @test e isa HSquaredError && e.message == replace(String(text), "`hsquared_fit`" => "`HSquaredFit`", "`hs_gwas`" => "`HSGwas`")
        end
    end
    # things a user might pass by mistake; tables are left to the engine, which reads its own named results
    formula = @hs(y ~ x + animal(1 | id, pedigree = ped))
    for f in (gwas_table, qtl_table, eqtl_table, marker_effects, marker_variance_explained, heritability, breeding_values,
              variance_components, g_max, mean_evolvability)
        @test_throws HSquaredError f(formula)
    end
    @test_throws HSquaredError gwas_table([0.0 1.0; 1.0 2.0])
    # these methods must not make another call ambiguous
    @test isempty(Test.detect_ambiguities(HSquared))
    # with markers too
    @test_throws HSquaredError gwas(1, [0 1; 1 2])
end
