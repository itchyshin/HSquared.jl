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
    # with markers too
    @test_throws HSquaredError gwas(1, [0 1; 1 2])
end
