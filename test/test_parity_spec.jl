# Parity of the Julia model-spec builder with R's hs_build_model_spec() and
# hs_build_bridge_payload(). The expected values are R's own output, written by
# tools/r_oracle/spec_cases.R to test/fixtures/r_oracle/spec_cases.json
# (R commit and digits are in the file header). A missing fixture fails.
#
# Run alone:  julia --project=. test/test_parity_spec.jl

using HSquared
using Test
using SparseArrays
using LinearAlgebra
using Logging

module SpecParity

using HSquared
using Test
using SparseArrays
using LinearAlgebra
using Logging

# ------------------------------------------------------------ tiny JSON reader

struct JObj
    pairs::Vector{Pair{String,Any}}
end
Base.haskey(o::JObj, k::AbstractString) = any(p -> p.first == k, o.pairs)
Base.getindex(o::JObj, k::AbstractString) = o.pairs[findfirst(p -> p.first == k, o.pairs)].second
Base.get(o::JObj, k::AbstractString, d) = haskey(o, k) ? o[k] : d
Base.keys(o::JObj) = [p.first for p in o.pairs]

function parse_json(s::String)
    pos = Ref(1)
    ws() = while pos[] <= ncodeunits(s) && s[pos[]] in (' ', '\n', '\r', '\t')
        pos[] += 1
    end
    function value()
        ws()
        c = s[pos[]]
        if c == '{'
            pos[] += 1
            ps = Pair{String,Any}[]
            ws()
            if s[pos[]] == '}'
                pos[] += 1
                return JObj(ps)
            end
            while true
                ws()
                k = str()
                ws()
                s[pos[]] == ':' || error("expected : at $(pos[])")
                pos[] += 1
                push!(ps, k => value())
                ws()
                if s[pos[]] == ','
                    pos[] += 1
                else
                    s[pos[]] == '}' || error("expected } at $(pos[])")
                    pos[] += 1
                    return JObj(ps)
                end
            end
        elseif c == '['
            pos[] += 1
            xs = Any[]
            ws()
            if s[pos[]] == ']'
                pos[] += 1
                return xs
            end
            while true
                push!(xs, value())
                ws()
                if s[pos[]] == ','
                    pos[] += 1
                else
                    s[pos[]] == ']' || error("expected ] at $(pos[])")
                    pos[] += 1
                    return xs
                end
            end
        elseif c == '"'
            return str()
        elseif startswith(SubString(s, pos[]), "true")
            pos[] += 4
            return true
        elseif startswith(SubString(s, pos[]), "false")
            pos[] += 5
            return false
        elseif startswith(SubString(s, pos[]), "null")
            pos[] += 4
            return nothing
        else
            m = match(r"^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?", SubString(s, pos[]))
            m === nothing && error("bad JSON at $(pos[])")
            pos[] += ncodeunits(m.match)
            return parse(Float64, m.match)
        end
    end
    function str()
        s[pos[]] == '"' || error("expected string at $(pos[])")
        pos[] += 1
        io = IOBuffer()
        while s[pos[]] != '"'
            c = s[pos[]]
            if c == '\\'
                pos[] += 1
                e = s[pos[]]
                if e == 'u'
                    write(io, Char(parse(UInt16, SubString(s, pos[] + 1, pos[] + 4); base = 16)))
                    pos[] += 4
                else
                    write(io, e == 'n' ? '\n' : e == 't' ? '\t' : e == 'r' ? '\r' : e)
                end
            else
                write(io, c)
            end
            pos[] = nextind(s, pos[])
            c == '\\' && (pos[] = pos[])
        end
        pos[] += 1
        return String(take!(io))
    end
    v = value()
    return v
end

# ------------------------------------------------------- fixture -> inputs

aslist(x) = x isa Vector ? x : Any[x]
num(x) = x === nothing ? missing : x isa String ? (x == "NaN" ? NaN : x == "Inf" ? Inf : -Inf) : Float64(x)

function column(c::JObj)
    vals = aslist(c["values"])
    t = c["type"]
    if t == "numeric"
        return Union{Missing,Float64}[num(v) for v in vals]
    elseif t == "integer"
        return Union{Missing,Int}[v === nothing ? missing : Int(v) for v in vals]
    elseif t == "character"
        return Union{Missing,String}[v === nothing ? missing : v for v in vals]
    elseif t == "logical"
        return Union{Missing,Bool}[v === nothing ? missing : v for v in vals]
    elseif t == "factor"
        return HSFactor(Union{Missing,String}[v === nothing ? missing : v for v in vals];
            levels = String.(aslist(c["levels"])), ordered = c["ordered"])
    end
    error("column type $t")
end

function table(o::JObj)
    cols = aslist(o["columns"])
    names = [Symbol(c["name"]) for c in cols]
    return NamedTuple{Tuple(names)}(Tuple(column(c) for c in cols))
end

function hsmatrix(o::JObj)
    nr, nc = Int(o["nrow"]), Int(o["ncol"])
    raw = aslist(o["data"])
    # A character matrix stays a plain String matrix (R: is.numeric() is FALSE).
    any(v -> v isa String && !(v in ("NaN", "Inf", "-Inf")), raw) && return reshape(String[v for v in raw], nr, nc)
    # An NA in a numeric matrix is not finite either; NaN stands for it.
    data = reshape(Float64[v === nothing ? NaN : num(v) for v in raw], nr, nc)
    rn = o["rownames"] === nothing ? nothing : String.(aslist(o["rownames"]))
    cn = o["colnames"] === nothing ? nothing : String.(aslist(o["colnames"]))
    return HSMatrix(data; rownames = rn, colnames = cn)
end

function value(o::JObj)
    t = o["\$t"]
    t == "table" && return table(o)
    t == "matrix" && return hsmatrix(o)
    t == "named_chr" && return Pair{String,Union{Missing,String}}[n => (v === nothing ? missing : v) for (n, v) in zip(String.(aslist(o["names"])), aslist(o["values"]))]
    if t == "vector"
        vs = aslist(o["values"])
        return all(v -> v isa Union{Real,Nothing,String}, vs) && any(v -> v isa String, vs) ? Union{Missing,String}[v === nothing ? missing : v for v in vs] : any(isnothing, vs) ? Union{Missing,Float64}[num(v) for v in vs] : Float64[num(v) for v in vs]
    end
    error("object kind $t")
end

function ast(n)
    n isa JObj || error("bad AST node")
    haskey(n, "s") && return Symbol(n["s"])
    haskey(n, "i") && return Int(n["i"])
    haskey(n, "f") && return Float64(n["f"])
    haskey(n, "str") && return n["str"]
    haskey(n, "b") && return n["b"]
    haskey(n, "null") && return nothing
    haskey(n, "na") && return missing
    args = Any[]
    for (a, nm) in zip(aslist(n["a"]), aslist(n["n"]))
        node = ast(a)
        push!(args, isempty(nm) ? node : Expr(:kw, Symbol(nm), node))
    end
    return Expr(:call, Symbol(n["c"]), args...)
end

# Stand-in with the HSFormula fields (formula branch: FORMULA-CONTRACT.md).
struct TestFormula
    lhs::Any
    rhs::Any
    source::String
    lookup::Dict{Any,Function}
end

# ----------------------------------------------------------- comparison

function close(a::Real, b::Real, tol)
    (isnan(a) && isnan(b)) && return true
    (isinf(a) || isinf(b)) && return a == b
    return abs(a - b) <= tol * max(1.0, abs(a))
end

fieldmap(x::NamedTuple) = Dict(String(k) => v for (k, v) in pairs(x))
fieldmap(x::HSSpecList) = Dict(String(k) => v for (k, v) in x)
fieldmap(x::HSPayload) = fieldmap(x.fields)
fieldmap(x) = Dict(String(f) => getfield(x, f) for f in fieldnames(typeof(x)))

function compare!(mm::Vector{String}, path::String, exp, got, tol)
    if exp isa JObj && haskey(exp, "\$t")
        t = exp["\$t"]
        if t == "matrix"
            got isa AbstractMatrix || return push!(mm, "$path: expected a matrix, got $(typeof(got))")
            nr, nc = Int(exp["nrow"]), Int(exp["ncol"])
            size(got) == (nr, nc) || return push!(mm, "$path: size $(size(got)) != $((nr, nc))")
            ev = aslist(exp["data"])
            for (k, e) in enumerate(ev)
                i, j = fldmod1(k, nr)[2], fldmod1(k, nr)[1]
                g = got[i, j]
                if e === nothing
                    ismissing(g) || push!(mm, "$path[$i,$j]: expected NA, got $g")
                elseif ismissing(g)
                    push!(mm, "$path[$i,$j]: expected $e, got NA")
                elseif e isa Bool
                    g === e || push!(mm, "$path[$i,$j]: expected $e, got $g")
                else
                    close(num(e), g, tol) || push!(mm, "$path[$i,$j]: expected $(num(e)), got $g")
                end
            end
            for (nm, label) in (("rownames", :rownames), ("colnames", :colnames))
                exp[nm] === nothing && continue
                got isa HSMatrix || continue
                getfield(got, label) == String.(aslist(exp[nm])) || push!(mm, "$path.$nm differ")
            end
        elseif t == "sparse"
            got isa SparseMatrixCSC || return push!(mm, "$path: expected sparse, got $(typeof(got))")
            size(got) == (Int(exp["nrow"]), Int(exp["ncol"])) || return push!(mm, "$path: sparse size $(size(got))")
            I, J, V = findnz(got)
            o = sortperm(collect(zip(J, I)))
            Int.(aslist(exp["i"])) == I[o] || push!(mm, "$path: sparse rows differ")
            Int.(aslist(exp["j"])) == J[o] || push!(mm, "$path: sparse cols differ")
            all(close(Float64(e), v, tol) for (e, v) in zip(aslist(exp["x"]), V[o])) || push!(mm, "$path: sparse values differ")
        else
            push!(mm, "$path: unknown tag $t")
        end
        return mm
    end
    if exp isa JObj
        if got === nothing || ismissing(got)
            isempty(exp.pairs) || push!(mm, "$path: expected an object, got $got")
            return mm
        end
        gm = fieldmap(got)
        for (k, ev) in exp.pairs
            haskey(gm, k) || (push!(mm, "$path.$k: missing in Julia"); continue)
            compare!(mm, "$path.$k", ev, gm[k], tol)
        end
        if got isa NamedTuple || got isa HSSpecList || got isa HSPayload
            for k in keys(gm)
                haskey(exp, k) || push!(mm, "$path.$k: in Julia but not in R")
            end
        end
        return mm
    end
    if exp === nothing
        (got === nothing || ismissing(got) || (got isa AbstractVector && isempty(got)) || (got isa HSSpecList && isempty(got))) ||
            push!(mm, "$path: expected NULL/NA, got $(repr(got))")
        return mm
    end
    if exp isa Vector
        gv = got isa AbstractVector ? got : (got === nothing ? Any[] : Any[got])
        length(gv) == length(exp) || return push!(mm, "$path: length $(length(gv)) != $(length(exp))")
        for (k, (e, g)) in enumerate(zip(exp, gv))
            if e === nothing
                (ismissing(g) || g === nothing) || push!(mm, "$path[$k]: expected NA, got $(repr(g))")
            else
                compare!(mm, "$path[$k]", e, g, tol)
            end
        end
        return mm
    end
    # scalar expectation
    g = got isa AbstractVector && !(got isa AbstractString) && length(got) == 1 ? got[1] : got
    if ismissing(g)
        push!(mm, "$path: expected $(repr(exp)), got NA")
    elseif exp isa String
        if g isa Symbol
            g = String(g)
        end
        if exp in ("NaN", "Inf", "-Inf") && g isa Real
            close(num(exp), g, tol) || push!(mm, "$path: expected $exp, got $g")
        else
            g == exp || push!(mm, "$path: expected $(repr(exp)), got $(repr(g))")
        end
    elseif exp isa Bool
        g === exp || push!(mm, "$path: expected $exp, got $(repr(g))")
    elseif exp isa Real
        (g isa Real && !(g isa Bool) && close(Float64(exp), Float64(g), tol)) || push!(mm, "$path: expected $exp, got $(repr(g))")
    else
        push!(mm, "$path: cannot compare $(typeof(exp))")
    end
    return mm
end

# ----------------------------------------------------------------- driver

function load_cases(path)
    isfile(path) || error("missing R oracle fixture $path (run tools/r_oracle/spec_cases.R)")
    top = parse_json(read(path, String))
    return top
end

function family_of(c)
    fam = Symbol(c["family"])
    lk = Symbol(c["link"])
    default = Dict(:gaussian => :identity, :poisson => :log, :binomial => :logit)
    return default[fam] == lk ? fam : (family = fam, link = lk)
end

function build_inputs(c, shared)
    objects = c["objects"]
    lookup = Dict{Any,Function}()
    for (k, key) in objects.pairs
        v = value(shared[key])
        lookup[Symbol(k)] = () -> v
    end
    f = TestFormula(ast(c["lhs"]), ast(c["rhs"]), c["formula"], lookup)
    if c["bundle"] !== nothing
        b = Dict(k => value(shared[key]) for (k, key) in c["bundle"].pairs)
        data = hs_data(b["phenotypes"]; pedigree = get(b, "pedigree", nothing), genotypes = get(b, "genotypes", nothing),
            markers = get(b, "markers", nothing))
    else
        data = c["data"] === nothing ? nothing : value(shared[c["data"]])
    end
    return f, data
end

struct Outcome
    spec::Any
    payload::Any
    error::Any
    warnings::Vector{Any}
end

function run_julia(c, shared)
    f, data = build_inputs(c, shared)
    allow = Tuple(Symbol.(aslist(c["allow"])))
    reml = c["REML"] === nothing ? missing : c["REML"]
    logger = Test.TestLogger()
    spec = nothing
    payload = nothing
    err = nothing
    Logging.with_logger(logger) do
        try
            spec = build_model_spec(f, data; family = family_of(c), REML = reml, allow_families = allow)
            payload = build_payload(spec)
        catch e
            err = e
        end
    end
    warns = Any[(string(get(r.kwargs, :_class, :warning)), r.message) for r in logger.logs if r.level == Logging.Warn]
    return Outcome(spec, payload, err, warns)
end

spec_view(s) = (fixed_formula_text = s.fixed_formula_text, family = s.family, method = s.method, response = s.response,
    fixed = s.fixed, random = s.random, target_text = s.target_text)

# Mismatches between R's expectation and what Julia returned; empty means parity.
function mismatches(c, out::Outcome)
    mm = String[]
    ex = c["expect"]
    tol = Float64(c["tol"])
    if ex["ok"]
        if out.error !== nothing
            push!(mm, "Julia refused where R built a spec: " * sprint(showerror, out.error))
            return mm
        end
        compare!(mm, "spec", ex["spec"], spec_view(out.spec), tol)
        compare!(mm, "payload", ex["payload"], out.payload, tol)
    else
        if !(out.error isa HSquaredError)
            push!(mm, "R refused ($(ex["class"])): " * (out.error === nothing ? "Julia built a spec" : sprint(showerror, out.error)))
        else
            Symbol(ex["class"]) == out.error.class || push!(mm, "class $(out.error.class) != $(ex["class"])")
            for k in aslist(c["keys"])
                occursin(k, out.error.message) || push!(mm, "message lacks key phrase `$k`: $(out.error.message)")
            end
        end
    end
    for w in aslist(ex["warnings"])
        w isa JObj || continue
        startswith(w["class"], "hsquared_") || continue
        any(x -> x[1] == w["class"], out.warnings) || push!(mm, "missing warning of class $(w["class"])")
    end
    return mm
end

with_field(p::HSPayload, k::Symbol, v) =
    HSPayload(HSSpecList(Symbol[n for n in keys(p)], Any[n == k ? v : p[n] for n in keys(p)]))

end # module SpecParity

const SP = SpecParity
const SPEC_FIXTURE = joinpath(@__DIR__, "fixtures", "r_oracle", "spec_cases.json")
const SPEC_STAGE = 2

@testset "R parity: model spec and payload" begin
    @test isfile(SPEC_FIXTURE)
    top = SP.load_cases(SPEC_FIXTURE)
    header = top["header"]
    @test length(header["r_commit"]) == 40
    @test header["digits"] == 17
    shared = Dict(k => v for (k, v) in top["shared"].pairs)
    cases = SP.aslist(top["cases"])
    @test length(cases) >= 60
    outcomes = Dict{String,Any}()
    for c in cases
        Int(c["stage"]) <= SPEC_STAGE || continue
        out = SP.run_julia(c, shared)
        outcomes[c["id"]] = (c, out)
        @testset "$(c["id"])" begin
            mm = SP.mismatches(c, out)
            isempty(mm) || @info "mismatches for $(c["id"])" mm = first(mm, 8)
            @test isempty(mm)
        end
    end

    @testset "the formula reader gives the AST the oracle used (end to end through HSFormula)" begin
        n_same = 0
        for c in cases
            Int(c["stage"]) <= SPEC_STAGE || continue
            parsed = HSquared.parse_r_formula(c["formula"])
            same = parsed.lhs == SP.ast(c["lhs"]) && parsed.rhs == SP.ast(c["rhs"])
            same || @info "AST differs for $(c["id"])" parsed = (parsed.lhs, parsed.rhs)
            n_same += same
            @test same
            # build through the real HSFormula, with this case's objects in its lookup
            f, data = SP.build_inputs(c, shared)
            real = HSquared.HSFormula(parsed.lhs, parsed.rhs, parsed.source, f.lookup)
            fam = SP.family_of(c)
            reml = c["REML"] === nothing ? missing : c["REML"]
            allow = Tuple(Symbol.(SP.aslist(c["allow"])))
            ok = Logging.with_logger(Logging.NullLogger()) do
                try
                    build_model_spec(real, data; family = fam, REML = reml, allow_families = allow)
                    true
                catch
                    false
                end
            end
            @test ok == c["expect"]["ok"]
        end
        @test n_same == count(c -> Int(c["stage"]) <= SPEC_STAGE, cases)
    end

    @testset "the comparison catches deliberate faults" begin
        # 1. swapped columns
        c, out = outcomes["fx_sex_age"]
        X = copy(out.payload.X)
        X[:, [2, 3]] = X[:, [3, 2]]
        bad = SP.with_field(out.payload, :X, X)
        mm = String[]
        SP.compare!(mm, "payload", c["expect"]["payload"], bad, 1e-14)
        @test !isempty(mm)
        # 2. sum contrasts instead of treatment contrasts
        sex = SP.column(first(x for x in SP.aslist(shared[c["data"]]["columns"]) if x["name"] == "sex"))
        Xs = copy(out.payload.X)
        Xs[:, 2] = [s == "m" ? -1.0 : 1.0 for s in sex]
        mm = String[]
        SP.compare!(mm, "payload", c["expect"]["payload"], SP.with_field(out.payload, :X, Xs), 1e-14)
        @test !isempty(mm)
        # 3. a pedigree left in input order instead of parents-first order
        c, out = outcomes["an_pedigree_shuffled"]
        p = out.payload
        rev = (id = reverse(p.pedigree.id), sire = reverse(p.pedigree.sire), dam = reverse(p.pedigree.dam),
            sire_index = reverse(p.pedigree.sire_index), dam_index = reverse(p.pedigree.dam_index),
            original_order = reverse(p.pedigree.original_order))
        mm = String[]
        SP.compare!(mm, "payload", c["expect"]["payload"], SP.with_field(p, :pedigree, rev), 1e-14)
        @test !isempty(mm)
        # and the unmodified results do pass
        @test isempty(SP.mismatches(outcomes["fx_sex_age"][1], outcomes["fx_sex_age"][2]))
    end
end

include("test_w75_factor_design.jl")
