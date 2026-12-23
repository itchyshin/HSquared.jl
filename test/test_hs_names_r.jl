# model_spec(), summary(model_spec()) and autoplot_data() against R's saved answers.
# Every expected value is an answer R gave, saved in test/fixtures/r_oracle/names.json by
# tools/r_oracle/names.R (header: R commit SHA, engine commit SHA). Nothing here runs R. A missing fixture is a failure.
# The data, the pedigree and the p-values are in the file too, so Julia sees the numbers R saw.
# Drawing needs Makie, which is not a test dependency; autoplot_data() holds what is drawn.
#
# Deliberate differences from R, each stated where it is tested:
#   1. model_spec() of a cbind() response: R prints "observations: 0" (it counts the rows of `payload$y`, which is NULL
#      there); Julia counts the rows.
#   2. model_spec() with relmat(): R prints an empty animal term and group (it reads the pedigree-model fields), and its
#      summary has an animal table with no columns; Julia prints the real term and group and fills the table.
#   3. R's plot labels written as plotmath expressions, such as `expression(-log[10](p))` and `expression(psi[j](t))`,
#      are plain text in Julia, "-log10(p)" and "psi_j(t)" (the table NM_PLOTMATH lists every one R gave).
using HSquared
using HSquared: HSquaredError, HSMatrix, HSGwas, HSModelSpec, HSModelSpecSummary
using Test, JSON3, Logging, LinearAlgebra

const NM_FIXTURE = joinpath(@__DIR__, "fixtures", "r_oracle", "names.json")
@test isfile(NM_FIXTURE)
const NM = JSON3.read(read(NM_FIXTURE, String))
const NM_RTOL = 4e-6

nm_quiet(f) = with_logger(f, NullLogger())

# ---- the inputs, rebuilt from the file ---------------------------------------------------------------------------
function nm_column(c)
    t = String(c.type)
    vs = collect(c.values)
    t == "character" && return any(isnothing, vs) ? Union{Missing,String}[v === nothing ? missing : String(v) for v in vs] : String[String(v) for v in vs]
    t == "double" && return Float64[Float64(v) for v in vs]
    error("unexpected column type $t")
end
nm_frame(j) = NamedTuple{Tuple(Symbol(String(c.name)) for c in j.columns)}(Tuple(nm_column(c) for c in j.columns))
const ped = nm_frame(NM.inputs.ped)
const dat = nm_frame(NM.inputs.dat)
const rrd = nm_frame(NM.inputs.rr)
const K = let k = NM.inputs.relmat_K, ids = dat.id
    HSMatrix(Matrix(Float64(k.off_diagonal) * ones(Int(k.n), Int(k.n)) + Float64(k.diagonal_extra) * I), ids, ids)
end

# the same formulas as R's, by case name
const NM_FORMULAS = Dict(
    "univariate" => @hs(y ~ sex + animal(1 | id, pedigree = ped)),
    "factor" => @hs(y ~ herd + animal(1 | id, pedigree = ped)),
    "interaction" => @hs(y ~ sex * herd + animal(1 | id, pedigree = ped)),
    "no_intercept" => @hs(y ~ 0 + sex + animal(1 | id, pedigree = ped)),
    "cbind" => @hs(cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped)),
    "permanent" => @hs(y ~ sex + animal(1 | id, pedigree = ped) + permanent(1 | id)),
    "common_env" => @hs(y ~ sex + animal(1 | id, pedigree = ped) + common_env(1 | herd)),
    "relmat" => @hs(y ~ sex + relmat(1 | id, K = K)),
    "ml" => @hs(y ~ sex + animal(1 | id, pedigree = ped)))

# ---- print(model_spec()), print(summary(model_spec())) and the summary's tables ------------------------------------
nm_lines(v) = String[String(x) for x in v]
nm_text(f, x) = sprint(f, MIME("text/plain"), x)
nm_r_column(c) = String(c.type) == "character" ? String[String(v) for v in c.values] :
    String(c.type) == "integer" ? Int[Int(v) for v in c.values] : error("unexpected type $(c.type)")

@testset "model_spec() and summary(model_spec()) print what R prints" begin
    @test length(NM.specs) >= 8
    @test sort([String(s.name) for s in NM.specs]) == sort(collect(keys(NM_FORMULAS)))
    for s in NM.specs
        name = String(s.name)
        @testset "$name" begin
            spec = model_spec(NM_FORMULAS[name], dat; REML = Bool(s.REML))
            sm = summary(spec)
            @test sm isa HSModelSpecSummary
            r_print = nm_lines(s.print)
            r_summary = nm_lines(s.summary_print)
            j_print = split(nm_text(show, spec), '\n')
            j_summary = split(rstrip(nm_text(show, sm), '\n'), '\n')
            if name == "cbind"
                # deliberate difference 1: R counts 0 observations for a cbind() response, Julia counts the rows
                @test r_print[5] == "  observations: 0; fixed columns: 2; animal IDs: 300"
                @test j_print[5] == "  observations: 300; fixed columns: 2; animal IDs: 300"
                @test j_print[[1:4; 6:end]] == r_print[[1:4; 6:end]]
                @test occursin(r"^ +cbind\(t1, t2\) +gaussian +identity +REML +0 +2 +300$", r_summary[3])
                @test length(j_summary[3]) == length(r_summary[3])                        # the column is as wide
                @test split(j_summary[3]) == replace(split(r_summary[3]), "0" => "300")
                @test j_summary[[1:2; 4:end]] == r_summary[[1:2; 4:end]]
            elseif name == "relmat"
                # deliberate difference 2: R leaves the animal term and group empty; the Ainv status is empty in both
                @test r_print[6] == "  animal term: ; group: " && r_print[8] == "  Ainv: "
                @test j_print[6] == "  animal term: relmat(1 | id, K = K); group: id"
                @test j_print[[1:5; 7:end]] == r_print[[1:5; 7:end]]
                @test j_summary == r_summary                       # the printed summary is the model table only
            else
                @test j_print == r_print
                @test j_summary == r_summary
            end
            # the four tables
            model, fixed, animal, julia = sm.model, sm.fixed, sm.animal, sm.julia
            for (tab, rtab, skip) in ((model, s.model, name == "cbind" ? (:observations,) : ()), (fixed, s.fixed, ()),
                                      (julia, s.julia, ()))
                @test String[string(k) for k in keys(tab)] == String[String(c.name) for c in rtab]
                for c in rtab
                    k = Symbol(String(c.name))
                    k in skip && continue
                    @test collect(tab[k]) == nm_r_column(c)
                end
            end
            if name == "cbind"
                @test model.observations == [300] && Int(only(c for c in s.model if String(c.name) == "observations").values[1]) == 0
            end
            if name == "relmat"
                @test isempty(s.animal)                             # R's animal table has no columns here
                @test animal.term == ["relmat(1 | id, K = K)"] && animal.group == ["id"] && animal.relationship == ["relmat"]
            else
                @test String[string(k) for k in keys(animal)] == String[String(c.name) for c in s.animal]
                for c in s.animal
                    @test collect(animal[Symbol(String(c.name))]) == nm_r_column(c)
                end
            end
        end
    end
end

# ---- autoplot_data() against R's autoplot() ------------------------------------------------------------------------
nm_fit(f, d; kw...) = nm_quiet(() -> hsquared(f, d; kw...))
const NM_FITS = Dict{String,Any}()
NM_FITS["uni"] = nm_fit(@hs(y ~ sex + animal(1 | id, pedigree = ped)), dat)
NM_FITS["mv"] = nm_fit(@hs(cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped)), dat)
NM_FITS["rr"] = nm_fit(@hs(y ~ animal(rr(age, order = 2) | id, pedigree = ped)), rrd;
    control = hs_control(engine_control = (target = "random_regression",)))
# the same fit without the engine's plot payloads: the figure is rebuilt from the extractors (R: strip())
function nm_strip(fit)
    bare = deepcopy(fit)
    for k in collect(keys(bare.result))
        endswith(string(k), "_plot_data") && delete!(bare.result.data, k)
    end
    return bare
end
for k in ("uni", "mv", "rr")
    NM_FITS[k * "_rebuilt"] = nm_strip(NM_FITS[k])
end
for j in NM.inputs.gwas
    p = Float64[v isa AbstractString ? (v == "NaN" ? NaN : error("unexpected $v")) : Float64(v) for v in j.p_value]
    NM_FITS["gwas_" * String(j.name)] = HSGwas((marker = string.("m", eachindex(p)), p_value = p), String(j.scan_method), nothing)
end

nm_num(v) = v === nothing ? NaN : v isa AbstractString ? (v == "NaN" ? NaN : v == "Inf" ? Inf : v == "-Inf" ? -Inf : error(v)) : Float64(v)
function nm_close(a::Real, b::Real)
    (isnan(a) || isnan(b)) && return isnan(a) && isnan(b)
    return isapprox(a, b; rtol = NM_RTOL, atol = 1e-12)
end
nm_options(o) = Dict{Symbol,Any}(Symbol(String(k)) => (v isa AbstractVector ? Float64.(collect(v)) : v) for (k, v) in pairs(o))
# R's plotmath labels are plain text in Julia (deliberate difference 3)
const NM_PLOTMATH = Dict("expression(-log[10](p))" => "-log10(p)", "expression(psi[j](t))" => "psi_j(t)",
    "expression(expected ~ -log[10](p))" => "expected -log10(p)", "expression(observed ~ -log[10](p))" => "observed -log10(p)")
nm_label(r) = r === nothing ? nothing : get(NM_PLOTMATH, String(r), String(r))

function nm_compare(c)
    name = String(c.name)
    obj = NM_FITS[String(c.fit)]
    opts = nm_options(c.options)
    ty = String(c.type)
    seen_warnings = String[]
    call() = autoplot_data(obj; type = ty, opts...)
    if !c.ok
        e = try; call(); nothing catch err; err end
        @test e isa HSquaredError
        e isa HSquaredError || return
        # the same words, apart from R's curly quotes and the engine call written in Julia syntax
        norm(t) = replace(replace(String(t), "\u201c" => "", "\u201d" => ""), "\"" => "")
        @test norm(e.message) == norm(c.error) || (@info "refusal differs" name Julia = e.message R = c.error; false)
        return
    end
    d = with_logger(NullLogger()) do
        call()
    end
    @test String[string(k) for k in keys(d.data)] == String[String(x) for x in c.columns]           # names and order
    for col in c.columns
        k = Symbol(String(col))
        rv, jv = collect(c.data[k]), d.data[k]
        @test length(rv) == length(jv)
        length(rv) == length(jv) || continue
        if all(x -> x === nothing || x isa Number || (x isa AbstractString && x in ("NaN", "Inf", "-Inf")), rv) && eltype(jv) <: Real && !(eltype(jv) <: Bool)
            @test all(nm_close(nm_num(a), Float64(b)) for (a, b) in zip(rv, jv))
        elseif eltype(jv) <: Bool
            @test Bool[x for x in rv] == collect(jv)
        else
            @test String[string(x) for x in rv] == String[string(x) for x in jv]
        end
    end
    @test d.title == String(c.title)
    @test (c.subtitle === nothing ? nothing : String(c.subtitle)) == (isempty(string(d.subtitle)) ? nothing : d.subtitle)
    @test nm_label(c.xlabel) == (d.xlabel === nothing || isempty(d.xlabel) ? nothing : d.xlabel)
    @test nm_label(c.ylabel) == (d.ylabel === nothing || isempty(d.ylabel) ? nothing : d.ylabel)
    for k in (:type, :source, :interval_status, :rotation_status)
        @test String(only(c.meta[k])) == String(d.meta[k])
    end
    @test (c.meta.notes === nothing ? nothing : String(only(c.meta.notes))) == (d.meta.notes === nothing ? nothing : String(d.meta.notes))
end

@testset "the two-trait fit has a genetic correlation far from 1" begin
    rg = autoplot_data(NM_FITS["mv"]; type = "g_matrix").data
    off = only(rg.value[(rg.row .!= rg.col)][1:1])
    @test 0.3 < off < 0.7
end

@testset "autoplot_data() draws what R's autoplot() draws" begin
    plots = collect(NM.plots)
    @test length(plots) >= 50 && count(c -> c.ok, plots) >= 30
    for c in plots
        @testset "$(String(c.name))" begin
            nm_compare(c)
        end
    end
end
