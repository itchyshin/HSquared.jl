# The R-formula reader: `hs"..."` (R's rules on text) and `@hs(...)` (Julia's parse, converted
# only when R would read the same thing).  Runnable alone:
#   julia --project=<env with HSquared, JSON3> test/test_hs_formula.jl
# The oracle is test/fixtures/r_oracle/formula_ast.json, written by tools/r_oracle/formula_ast.R:
# every formula in the R package repo plus operator stress formulas, each with R's own parse tree.
using HSquared
using HSquared: HSFormulaError
using Test
using JSON3

# a stand-in for a DataFrame: columns are properties
struct HSFrameLike; ped::String; end
Base.getproperty(::HSFrameLike, s::Symbol) = s === :ped ? "from a frame" : throw(ArgumentError("no column $s"))

const FORMULA_ORACLE = joinpath(@__DIR__, "fixtures", "r_oracle", "formula_ast.json")

# ---- helpers ---------------------------------------------------------------------------------

# R's tree (from JSON) in the contract's normal form
function r_node(n)
    haskey(n, :s) && return Symbol(n[:s])
    haskey(n, :i) && return parse(Int, n[:i])
    haskey(n, :n) && return n[:n] == "Inf" ? Inf : n[:n] == "NaN" ? NaN : parse(Float64, n[:n])
    haskey(n, :str) && return String(n[:str])
    haskey(n, :l) && return Bool(n[:l])
    haskey(n, :na) && return missing
    haskey(n, :null) && return nothing
    args = Any[haskey(a, :n) ? Expr(:kw, Symbol(a[:n]), r_node(a[:v])) : r_node(a[:v]) for a in n[:a]]
    Expr(:call, Symbol(n[:c]), args...)
end

same(a, b) = HSquared._hs_same(a, b)
# parentheses that change nothing R's grouping already gives are not recoverable from Julia's
# parse, so @hs results are compared with R's tree after both drop `(` nodes
function nop(x)
    x isa Expr || return x
    x.head === :call && x.args[1] === Symbol("(") && return nop(x.args[2])
    Expr(x.head, (nop(a) for a in x.args)...)
end
same_mod_parens(a, b) = same(nop(a), nop(b))
tree(text) = HSquared._hs_root(HSquared.parse_r_formula(text))
unwrap(e) = e isa LoadError ? unwrap(e.error) : e
function thrown(f)
    try
        f()
    catch e
        return unwrap(e)
    end
    return nothing
end
# the hs"..." text a refusal prints
function replacement(err)
    m = match(r"hs\"\"\"(.*?)\"\"\"|hs\"(.*)\"\s*$"s, err.msg)
    m === nothing ? nothing : something(m.captures[1], m.captures[2])
end
# what @hs does with formula text, as the macro would see it: Julia's parse, then the converter
function via_macro(text)
    ex = try
        Meta.parse(text)
    catch e
        e isa Meta.ParseError || rethrow()
        return (:julia_parse_error, nothing)
    end
    try
        (:converted, HSquared._hs_from_expr(ex))
    catch e
        e isa HSFormulaError || rethrow()
        (:refused, e)
    end
end

@testset "hs formula reader" begin
    @test isfile(FORMULA_ORACLE)          # a missing fixture fails; it never skips
    oracle = JSON3.read(read(FORMULA_ORACLE, String))
    @test length(oracle[:r_commit]) == 40
    sets = (repo = oracle[:formulas], stress = oracle[:stress])
    @test oracle[:count] == length(sets.repo) >= 300
    @test oracle[:stress_count] == length(sets.stress) >= 1000

    @testset "hs\"...\" reads every R formula as R does ($name)" for name in (:repo, :stress)
        for f in sets[name]
            text = String(f[:source]); expected = r_node(f[:tree])
            got = tree(text)
            same(got, expected) || @info "text form differs" text got expected
            @test same(got, expected)
            @test same(HSquared._hs_parse(HSquared.r_deparse(expected)), expected)   # printing and reading agree
        end
    end

    @testset "@hs never gives a different model than R ($name)" for name in (:repo, :stress)
        n_exact = n_strict = n_refused = n_justified = n_julia = 0
        for f in sets[name]
            text = String(f[:source]); expected = r_node(f[:tree])
            how, got = via_macro(text)
            if how === :converted
                n_exact += 1
                n_strict += same(got, expected)
                same_mod_parens(got, expected) || @info "SILENT DIFFERENCE" text got expected
                @test same_mod_parens(got, expected)
            elseif how === :julia_parse_error
                n_julia += 1          # Julia stops at its own parser; nothing is converted
            else
                n_refused += 1
                rep = replacement(got)
                @test rep !== nothing && occursin("part", got.msg)
                rep === nothing && continue
                rt = try tree(rep) catch; nothing end
                if rt !== nothing && same_mod_parens(rt, expected)
                    continue          # the printed hs"..." text is the R formula
                end
                # Otherwise the original had parentheses Julia drops.  The refusal is right only if
                # Julia cannot tell the two texts apart while R reads them differently.
                justified = rt !== nothing && Meta.parse(rep) == Meta.parse(text) && !same_mod_parens(rt, expected)
                n_justified += justified
                justified || @info "unexplained refusal" text rep
                @test justified
            end
        end
        println("  @hs on $(length(sets[name])) $name formulas: converted $n_exact ($n_strict with R's exact parentheses), ",
                "refused $n_refused (of which $n_justified hide parentheses Julia drops), ",
                "stopped by Julia's own parser $n_julia")
        @test n_exact + n_refused + n_julia == length(sets[name])
        @test n_exact > 0
    end

    @testset "hand-written traps" begin
        macroexpand_err(ex) = thrown(() -> macroexpand(@__MODULE__, ex))

        # `:` groups differently in Julia
        err = macroexpand_err(:(@hs(y ~ sex + age:sex + animal(1 | id, pedigree = ped))))
        @test err isa HSFormulaError
        @test occursin("(sex + age):(sex + animal(1 | id, pedigree = ped))", err.msg)     # quotes Julia's reading
        @test occursin("ranks `:`", err.msg)                                                 # one plain sentence
        @test replacement(err) == "y ~ sex + age:sex + animal(1 | id, pedigree = ped)"
        @test same(tree(replacement(err)),
                   Expr(:call, :~, :y, Expr(:call, :+, Expr(:call, :+, :sex, Expr(:call, Symbol(":"), :age, :sex)),
                                            Expr(:call, :animal, Expr(:call, :|, 1, :id), Expr(:kw, :pedigree, :ped)))))
        @test @hs(y ~ age:sex).rhs == Expr(:call, Symbol(":"), :age, :sex)      # two names: certain
        @test macroexpand_err(:(@hs(y ~ x + a:b))) isa HSFormulaError
        @test macroexpand_err(:(@hs(y ~ a:b + x))) isa HSFormulaError
        @test macroexpand_err(:(@hs(y ~ a*b:c))) isa HSFormulaError
        @test same(@hs(y ~ a:b:c).rhs, Expr(:call, Symbol(":"), Expr(:call, Symbol(":"), :a, :b), :c))

        # %in%, dotted names, backticks
        @test same(@hs(y ~ a %in% b).rhs, tree("y ~ a %in% b").args[3])
        @test same(@hs(y ~ a %in% b %in% c).rhs, tree("y ~ a %in% b %in% c").args[3])
        @test same(@hs(y ~ a + b %in% c).rhs, tree("y ~ a + b %in% c").args[3])
        @test macroexpand_err(:(@hs(y ~ a * b %in% c))) isa HSFormulaError            # R: a * (b %in% c)
        @test macroexpand_err(:(@hs(y ~ a % b))) isa HSFormulaError
        @test @hs(y ~ body.mass).rhs === Symbol("body.mass")
        @test @hs(y ~ body.mass + x.y.z).rhs == tree("y ~ body.mass + x.y.z").args[3]
        @test @hs(y ~ my.fun(x)).rhs == Expr(:call, Symbol("my.fun"), :x)
        @test @hs(y ~ `a b` + c).rhs == tree("y ~ `a b` + c").args[3]
        @test @hs(`log y` ~ x).lhs === Symbol("log y")

        # `$`
        @test same(@hs(y ~ animal(1 | id, pedigree = fx$ped) + z).rhs, tree("y ~ animal(1 | id, pedigree = fx\$ped) + z").args[3])
        @test same(@hs(y ~ fx$ped + z).rhs, tree("y ~ fx\$ped + z").args[3])
        @test same(@hs(y ~ fx$ped$x).rhs, tree("y ~ fx\$ped\$x").args[3])
        err = macroexpand_err(:(@hs(y ~ z + fx$ped)))
        @test err isa HSFormulaError && replacement(err) == "y ~ z + fx\$ped" && occursin("(z + fx)\$ped", err.msg)
        @test tree("y ~ fx\$ped + z") == Expr(:call, :~, :y, Expr(:call, :+, Expr(:call, Symbol("\$"), :fx, :ped), :z))   # raw `\$` arrives intact

        # `|` and `||`
        for t in ("y ~ 0 + x | id", "y ~ 1 + x | id", "y ~ x || id", "y ~ x + (1 | id)", "y ~ x + z | id", "y ~ a & b | c", "y ~ a && b || c")
            @test same_mod_parens(via_macro(t)[2], tree(t))
        end
        @test macroexpand_err(:(@hs(y ~ x | id + z))) isa HSFormulaError             # R: x | (id + z)
        @test macroexpand_err(:(@hs(y ~ a || b | c))) isa HSFormulaError
        @test macroexpand_err(:(@hs(y ~ a & b + c))) isa HSFormulaError

        # chained comparisons, `!`, `~`
        err = macroexpand_err(:(@hs(y ~ a < b < c)))
        @test err isa HSFormulaError && occursin("chained", err.msg) && replacement(err) == "y ~ a < b & b < c"
        @test same_mod_parens(via_macro("y ~ a < b")[2], tree("y ~ a < b"))
        @test macroexpand_err(:(@hs(y ~ !a == b))) isa HSFormulaError
        @test macroexpand_err(:(@hs(~ a + b))) isa HSFormulaError
        @test macroexpand_err(:(@hs(y ~ a ~ b))) isa HSFormulaError
        @test @hs(~ a).lhs === nothing

        # TRUE / FALSE / NULL / NA are bare names in Julia
        f = @hs(y ~ f(TRUE, FALSE, NULL, NA, Inf, NaN, 2.5, "s", 'c', 3))
        @test f.rhs.args[2:end] == Any[true, false, nothing, missing, Inf, NaN, 2.5, "s", "c", 3] || isequal(f.rhs.args[2:end], Any[true, false, nothing, missing, Inf, NaN, 2.5, "s", "c", 3])
        err = macroexpand_err(:(@hs(y ~ f(true))))
        @test err isa HSFormulaError && occursin("TRUE", err.msg) && replacement(err) == "y ~ f(TRUE)"
        err = macroexpand_err(:(@hs(y ~ f(1L))))
        @test err isa HSFormulaError && replacement(err) == "y ~ f(1L)"

        # numbers, signs, powers
        for t in ("y ~ -1 + x", "y ~ 0 + x", "y ~ x - 1", "y ~ 2^-1", "y ~ -2^2", "y ~ (-2)^2", "y ~ -(a + b)", "y ~ (a + b) * c", "y ~ a - (b - c)", "y ~ a ^ b ^ c", "y ~ 1.5 + 1e3 + 7")
            got = via_macro(t)[2]
            @test same_mod_parens(got, tree(t))
        end
        @test macroexpand_err(:(@hs(y ~ f(a; b = 1)))) isa HSFormulaError
        @test macroexpand_err(:(@hs(y ~ x[1]))) isa HSFormulaError
        @test macroexpand_err(:(@hs(y ~ a // b))) isa HSFormulaError
        @test macroexpand_err(:(@hs(y ~ a ≤ b))) isa HSFormulaError
        @test macroexpand_err(:(@hs(sex + age))) isa HSFormulaError                     # no `~`

        # a converter without the check would give a different model; the comparison above catches it
        ex = :(y ~ sex + age:sex + animal(1 | id))
        naive = HSquared._hs_conv(ex, HSquared._Ctx(Tuple{String,String}[]))
        @test !same_mod_parens(naive, tree("y ~ sex + age:sex + animal(1 | id)"))
        @test same_mod_parens(HSquared._hs_conv(:(y ~ sex + animal(1 | id)), HSquared._Ctx(Tuple{String,String}[])),
                              tree("y ~ sex + animal(1 | id)"))
    end

    @testset "the text form" begin
        f = hs"y ~ ."
        @test f.lhs === :y && f.rhs === :.
        @test hs"y ~ 0 + x".rhs == Expr(:call, :+, 0, :x)
        @test hs"y ~ -1 + x".rhs == Expr(:call, :+, Expr(:call, :-, 1), :x)
        @test hs"y ~ x # note\n".rhs === :x
        @test hs"""y ~ a +
                    b""".rhs == Expr(:call, :+, :a, :b)
        @test hs"y ~ 'q' + \"r\"".rhs == Expr(:call, :+, "q", "r")
        @test hs"y ~ f(1L, 2, 2.0, .5)".rhs == Expr(:call, :f, 1, 2, 2.0, 0.5)
        @test typeof(hs"y ~ f(2.0)".rhs.args[2]) === Float64 && typeof(hs"y ~ f(2)".rhs.args[2]) === Int
        @test hs"y ~ x**2".rhs == Expr(:call, :^, :x, 2)
        @test hs"~ x".lhs === nothing
        @test string(hs"y ~ a:b + animal(1 | id)") == "hs\"y ~ a:b + animal(1 | id)\""
        @test HSquared.r_deparse(HSquared._hs_root(hs"y ~ f(a, b = TRUE) + `a b`")) == "y ~ f(a, b = TRUE) + `a b`"

        msg(t) = (e = thrown(() -> HSquared.parse_r_formula(t)); e isa HSFormulaError ? e.msg : "")
        @test occursin("column 9", msg("y ~ x + )")) && occursin("y ~ x + )", msg("y ~ x + )"))
        @test occursin("never closed", msg("y ~ f('a)"))
        @test occursin("end of the formula", msg("y ~ x +"))
        @test occursin("line break", msg("y ~ x\n + z"))
        @test occursin("chained comparisons", msg("y ~ a < b < c"))
        @test occursin("`<-`", msg("y ~ a <- b"))
        @test occursin("needs `~`", msg("a + b"))
        @test occursin("Unexpected character", msg("y ~ x ¬ z")) || occursin("Unexpected", msg("y ~ x ¬ z"))
        @test occursin("Missing argument", msg("y ~ f(a,)"))
        @test occursin("never closed", msg("y ~ `a"))
        @test occursin("line 2", msg("y ~ x +\n  )"))
    end

    @testset "helpers" begin
        f = hs"y ~ sex + (age + animal(1 | id, pedigree = ped)) + z"
        @test HSquared.rhs_terms(f) == Any[:sex, :age, :(animal(1 | id, pedigree = ped)), :z]
        @test HSquared.rhs_terms(hs"y ~ x") == Any[:x]
        @test HSquared.rhs_terms(hs"y ~ ((x))") == Any[:x]
        @test HSquared.rhs_terms(hs"y ~ a:b") == Any[Expr(:call, Symbol(":"), :a, :b)]
    end

    @testset "lookup closes over the caller's scope" begin
        # top level
        ped = "top-level pedigree"
        f = hs"y ~ sex + animal(1 | id, pedigree = ped)"
        @test f.lookup[:ped]() == "top-level pedigree"
        @test haskey(f.lookup, :id) && !haskey(f.lookup, :sex)
        @test thrown(f.lookup[:id]) isa UndefVarError                 # a data column, not a variable
        g = @hs(y ~ sex + animal(1 | id, pedigree = ped))
        @test g.lookup[:ped]() == "top-level pedigree" && g.source == "y ~ sex + animal(1 | id, pedigree = ped)"

        # inside functions, with locals, several scopes
        function local_scope(p)
            kk = 3
            f1 = hs"y ~ animal(1 | id, pedigree = p, k = kk)"
            f2 = @hs(y ~ rr(x, order = kk) | id)
            (f1, f2)
        end
        f1, f2 = local_scope("local ped")
        @test f1.lookup[:p]() == "local ped" && f1.lookup[:kk]() == 3
        @test f2.lookup[:kk]() == 3
        @test local_scope("other")[1].lookup[:p]() == "other"          # a new closure each call
        function make_pair()
            a = 1; f = @hs(y ~ f(z = a)); a = 2          # sees the variable, not a copy
            f
        end
        @test make_pair().lookup[:a]() == 2

        # fx$ped for NamedTuple, Dict (Symbol and String keys), and any object with properties
        function dollar(fx)
            f = @hs(y ~ animal(1 | id, pedigree = fx$ped))
            g = hs"y ~ animal(1 | id, pedigree = fx$ped)"
            (f, g)
        end
        key = Expr(:call, Symbol("\$"), :fx, :ped)
        for (fx, want) in [((; ped = "nt"), "nt"), (Dict(:ped => "sym"), "sym"), (Dict("ped" => "str"), "str"), (HSFrameLike("x"), "from a frame")]
            for f in dollar(fx)
                @test f.lookup[key]() == want
                @test f.lookup[:fx]() === fx
            end
        end
        @test thrown(dollar(Dict(:other => 1))[1].lookup[key]) isa KeyError
        @test thrown(dollar(HSFrameLike("x"))[1].lookup[Expr(:call, Symbol("\$"), :fx, :ped)]) === nothing
        @test length(dollar((; ped = 1))[1].lookup) == length(dollar((; ped = 1))[2].lookup) == 3   # :fx, :id, the `fx\$ped` value
    end
end
