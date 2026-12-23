using JSON3
# What a user meets at the door: which families each target takes, the checks on settings,
# and messages whose code runs in Julia. R's own answers are in the other test_hs_* files.
using Test, HSquared, Logging
using HSquared: HSquaredError, HSFormulaError, _julia_text, _HONOURED_KEYS

quietly(f) = with_logger(f, NullLogger())
failure(f) = try (quietly(f); nothing) catch e; e end

ids = string.("a", 1:12)
ped = (id = ids, sire = [missing, missing, missing, missing, "a1", "a1", "a2", "a2", "a5", "a5", "a7", "a7"],
    dam = [missing, missing, missing, missing, "a3", "a4", "a3", "a4", "a8", "a8", "a6", "a6"])
dat = (id = ids, sex = repeat(["f", "m"], 6), y = [3, 1, 2, 4, 0, 2, 5, 1, 3, 2, 1, 4],
    t1 = [3, 1, 2, 4, 0, 2, 5, 1, 3, 2, 1, 4], t2 = [1, 1, 2, 3, 0, 1, 4, 1, 2, 2, 0, 3])
F = @hs(y ~ 1 + animal(1 | id, pedigree = ped))
refusal = "is not fitted on this path"

@testset "count families only where a target fits them" begin
    for family in (:poisson, :binomial)
        gaussian_targets = filter(t -> !(t in (:nongaussian, :genetic_gllvm)), collect(keys(_HONOURED_KEYS)))
        @test length(gaussian_targets) == 19
        for target in gaussian_targets
            e = failure(() -> hsquared(F, dat; family, control = hs_control(engine_control = (target = String(target),))))
            @test e isa HSquaredError && occursin(refusal, e.message)
        end
        e = failure(() -> hsquared(F, dat; family, control = hs_control(engine = "fit")))
        @test e isa HSquaredError && occursin(refusal, e.message)
        e = failure(() -> hsquared(F, dat; family,
            control = hs_control(engine_control = (variance_components = (sigma_a2 = 1.0, sigma_e2 = 1.0),))))
        @test e isa HSquaredError && occursin(refusal, e.message)
    end
    # Several counts: never the Gaussian multivariate fit; the message names the GLLVM settings.
    e = failure(() -> hsquared(@hs(cbind(t1, t2) ~ 1 + animal(1 | id, pedigree = ped)), dat; family = :poisson))
    @test e isa HSquaredError && occursin("experimental_gllvm = true", e.message)
end

@testset "settings are checked with a readable message" begin
    @test occursin("no argument `foo`", failure(() -> hs_control(foo = 1)).message)
    for bad in (nothing, 1, ["fit", "julia"], "Julia")
        e = failure(() -> hs_control(engine = bad))
        @test e isa HSquaredError && occursin("`engine` must be one of", e.message)
    end
    @test failure(() -> hs_control(se_method = "AI")) isa HSquaredError
    @test failure(() -> hs_control(backend = nothing)) isa HSquaredError
    for bad in ("a", nothing, missing)
        e = failure(() -> hsquared(F, dat; control = hs_control(engine_control = (target = "ai_reml", initial = (sigma_a2 = bad, sigma_e2 = 1.0)))))
        @test e isa HSquaredError && occursin("must be positive and finite", e.message)
    end
    @test_throws HSFormulaError HSquared.eval(:(@macroexpand1 @hs()))
    @test_throws HSFormulaError HSquared.eval(:(@macroexpand1 @hs(a, b)))
end

@testset "code inside messages is Julia code" begin
    @test _julia_text("Set `engine_control = list(target = \"x\")`.") == "Set `engine_control = (target = \"x\",)`."
    @test _julia_text("list(target = \"g\", rank = 2L, a = TRUE)") == "(target = \"g\", rank = 2, a = true)"
    @test _julia_text("a list(b = c(1, 2)) z") == "a (b = c(1, 2),) z"
    @test _julia_text("`engine_control\$target` and `initial\$sigma_a2`") == "`engine_control.target` and `initial.sigma_a2`"
    @test _julia_text("a plain sentence with a list (of things)") == "a plain sentence with a list (of things)"
    @test _julia_text("unbalanced list(a = 1") == "unbalanced list(a = 1"
    # A pasted "closest working call" parses and names the formula the user wrote.
    e = failure(() -> hsquared(@hs(y ~ 1 + animal(1 | id, pedigree = ped) + common_env(1 | sex)), dat; control = hs_control(engine = "fit")))
    call = match(r"hsquared\(.*\n  \)"s, e.message).match
    parsed = Meta.parse(replace(call, "<data>" => "dat"))
    @test parsed.head === :call && occursin("common_env(1 | sex)", call)
    @test !occursin("list(", e.message)
end

@testset "failed post-fit steps keep their full text" begin
    fit = quietly(() -> hsquared(F, (; dat..., y = Float64.(dat.y))))
    @test fit.bridge_errors isa Dict{String,String}
    @test isempty(fit.bridge_errors) == !any(w -> occursin("fit.bridge_errors", w), fit.warnings)
end

@testset "every spelling formula_status() calls parsed is accepted" begin
    text = [row.term for row in formula_status() if row.syntax_status == "parsed"]
    d = (; dat..., group = repeat(["g1", "g2", "g3"], 4), dam = repeat(["a3", "a4", "a8"], 4), y = Float64.(dat.y))
    K = HSMatrix([i == j ? 1.0 : 0.0 for i in 1:12, j in 1:12]; rownames = ids, colnames = ids)
    Q = Ginv = Hinv = K
    parse_term(t) = HSquared.eval(Meta.parse("(ped, K, Q, Ginv, Hinv) -> hs" * repr("y ~ 1 + " * t)))
    needs_animal(t) = any(startswith(t, p) for p in ("permanent", "common_env", "maternal_genetic"))
    for t in text
        full = needs_animal(t) ? "animal(1 | id, pedigree = ped) + " * t : t
        f = Base.invokelatest(parse_term(full), ped, K, Q, Ginv, Hinv)
        spec = quietly(() -> hsquared(f, d; control = hs_control(engine = "validate")))
        @test spec isa HSquared.HSModelSpec
    end
    @test length(text) == 8
end

@testset "messages a new user meets" begin
    f = @hs(y ~ sex + animal(1 | id, pedigree = ped))
    msg(g) = try g(); "" catch e; e isa HSquaredError ? e.message : string("not an HSquaredError: ", e) end
    @test occursin("second argument", msg(() -> hsquared(f, data = dat)))
    @test occursin("inside the formula", msg(() -> hsquared(f, dat; pedigree = ped)))
    @test occursin("backend must be", msg(() -> hs_control(backend = "gpu")))
end

@testset "maximum likelihood is refused, also when only checking (as in R)" begin
    f = @hs(y ~ sex + animal(1 | id, pedigree = ped))
    for engine in ("validate", "fit", "auto")
        e = try quietly(() -> hsquared(f, dat; REML = false, control = hs_control(; engine))) catch err; err end
        @test e isa HSquaredError && occursin("ML estimation", e.message)
    end
end

@testset "numeric ids are never merged by rounding (R: format(x, scientific = FALSE))" begin
    @test HSquared._id_character([12345678.0, 12345679.0, 20261234567.0, 32345678.5, 9999999.9, 1234567.25, 1.123456789, 3.0]) ==
        ["12345678", "12345679", "20261234567", "32345678", "10000000", "1234567", "1.123457", "3"]
    @test HSquared._as_character([1234567890123401.0, 1234567890123402.0, 12345678901234567.0, 100000.0, 0.1 + 0.2, 1 / 3]) ==
        ["1234567890123401", "1234567890123402", "12345678901234568", "1e+05", "0.3", "0.333333333333333"]   # as.character()
    # numbers that would still share a label are refused, not merged
    @test_throws HSquaredError HSquared._id_character([12345678.25, 12345678.5])
    @test_throws HSquaredError HSquared._as_character([1.0e15, 1.0e15 + 1])
    # ids of 16 digits against the row names of a relationship matrix, and a missing id
    n16 = [1234567890123400 + i for i in 1:6]
    K = HSMatrix([i == j ? 1.0 : 0.1 for i in 1:6, j in 1:6]; rownames = string.(n16), colnames = string.(n16))
    only = hs_control(; engine = "validate")
    r = hsquared(@hs(y ~ relmat(1 | id, K = K)), (; id = Float64.(n16), y = 1.0:6.0); control = only).random
    @test r[first(keys(r))].values == string.(n16)
    @test HSMatrix([1.0 0.0; 0.0 1.0]; rownames = [1.0, 1234567890123401.0]).rownames == ["1", "1234567890123401"]
    @test_throws HSquaredError HSquared._as_character(Any[1.0e15, 1.0e15 + 1])
    e = try hsquared(@hs(y ~ relmat(1 | id, K = K)), (; id = [missing; string.(n16[2:6])], y = 1.0:6.0); control = only) catch err; err end
    @test e isa HSquaredError && occursin("cannot contain missing", e.message)
    # an integer id column with decimal parent columns, as other software writes them when parents are missing
    for off in (20190000, 20261230000)
        ids = collect(off .+ (1:6))
        parent(v) = [i <= 2 ? missing : off + v[i] for i in 1:6]
        s, d = parent([0, 0, 1, 1, 3, 3]), parent([0, 0, 2, 2, 4, 4])
        dec(v) = [ismissing(x) ? missing : Float64(x) for x in v]
        whole = (id = ids, sire = s, dam = d)
        decimal = (id = Float64.(ids), sire = dec(s), dam = dec(d))
        y = [1.0, 3.0, 2.0, 5.0, 4.0, 6.0]
        only_check = hs_control(; engine = "validate")
        a = hsquared(@hs(y ~ animal(1 | id, pedigree = whole)), (; id = ids, y); control = only_check).random.animal
        b = hsquared(@hs(y ~ animal(1 | id, pedigree = decimal)), (; id = Float64.(ids), y); control = only_check).random.animal
        @test isequal(a.values, b.values) && length(unique(b.values)) == 6
        @test isequal(a.pedigree.ids, b.pedigree.ids) && isequal(a.pedigree.data, b.pedigree.data)
    end
end

@testset "a column the model does not use may have any type" begin
    p6 = (id = string.(1:6), sire = [missing, missing, "1", "1", "3", "3"], dam = [missing, missing, "2", "2", "4", "4"])
    d6 = (id = string.(1:6), y = [1.0, 3.0, 2.0, 5.0, 4.0, 6.0], z = Any[1, 2, 3, 4, 5, 7], when = fill(HSquared, 6), big = fill(typemax(UInt64), 6))
    only_check = hs_control(; engine = "validate")
    @test hsquared(@hs(y ~ z + animal(1 | id, pedigree = p6)), d6; control = only_check).fixed.colnames == ["(Intercept)", "z"]
    e = try hsquared(@hs(y ~ when + animal(1 | id, pedigree = p6)), d6; control = only_check) catch err; err end
    @test e isa HSquaredError && occursin("`when`", e.message)
    # as R's model.matrix(): the response is not a predictor of itself
    s = @test_logs (:warn, r"response appeared on the right-hand side") match_mode = :any hsquared(
        @hs(y ~ y + z + animal(1 | id, pedigree = p6)), d6; control = only_check)
    @test s.fixed.colnames == ["(Intercept)", "z"]
end

@testset "a target whose term is missing is refused, with R's text" begin
    saved = JSON3.read(read(joinpath(@__DIR__, "fixtures", "r_oracle", "target_terms.json"), String))
    p4 = (id = ["a", "b", "c", "d"], sire = [missing, missing, "a", "a"], dam = [missing, missing, "b", "b"])
    d4 = (id = p4.id, y = [1.0, 3.0, 2.0, 5.0])
    @test length(saved.answers) == 15
    for (target, text) in saved.answers
        control = hs_control(; engine = "julia", engine_control = (target = String(target),))
        e = try quietly(() -> hsquared(@hs(y ~ animal(1 | id, pedigree = p4)), d4; control)) catch err; err end
        @test e isa HSquaredError && e.message == text
    end
end

@testset "zeros and factor levels that print alike (as R)" begin
    @test HSquared._as_character([0.0, -0.0, 1.5]) == ["0", "0", "1.5"]
    f = HSquared._eval_factor([0.1 + 0.2, 0.3, 1.0, -0.0, 0.0])
    @test f.levels == ["0", "0.3", "1"] && f.codes == [2, 2, 3, 1, 1]
end
