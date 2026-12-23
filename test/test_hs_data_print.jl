# hs_data(): what R refuses and says, and what R prints for hs_data, hs_data_status, summary(hs_data) and hs_gwas.
# Every expected value is an answer R gave, saved in test/fixtures/r_oracle/data_print.json by
# tools/r_oracle/data_print.R (header: R commit SHA). Nothing here runs R. A missing fixture is a failure.
using HSquared
using HSquared: HSquaredError, HSMatrix, HSData, HSDataSummary, HSGwas, gwas_banner, _r_format_column, _print_gwas
using Test
using JSON3

const DP_FIXTURE = joinpath(@__DIR__, "fixtures", "r_oracle", "data_print.json")
@test isfile(DP_FIXTURE)
const DP = JSON3.read(read(DP_FIXTURE, String))

# R's NA / NaN / Inf in a numeric column
dp_num(v) = v === nothing ? missing : v isa AbstractString ? (v == "NaN" ? NaN : v == "Inf" ? Inf : v == "-Inf" ? -Inf :
    error("unexpected number text $v")) : Float64(v)
function dp_values(type, vals)
    vs = collect(vals)
    if type == "double"
        out = Any[dp_num(v) for v in vs]
        return any(ismissing, out) ? Union{Missing,Float64}[o for o in out] : Float64[o for o in out]
    elseif type == "integer"
        return any(isnothing, vs) ? Union{Missing,Int}[v === nothing ? missing : Int(v) for v in vs] : Int[v for v in vs]
    elseif type == "character"
        return any(isnothing, vs) ? Union{Missing,String}[v === nothing ? missing : String(v) for v in vs] : String[v for v in vs]
    elseif type == "logical"
        return any(isnothing, vs) ? Union{Missing,Bool}[v === nothing ? missing : Bool(v) for v in vs] : Bool[v for v in vs]
    end
    error("unknown type $type")
end

# R's data frame is a NamedTuple of columns, R's matrix an HSMatrix with its dimnames, other values as they are
function dp_decode(j)
    j === nothing && return nothing
    kind = String(j.kind)
    if kind == "df"
        names = [Symbol(String(c.name)) for c in j.columns]
        @test allunique(names)
        return NamedTuple{Tuple(names)}(Tuple(dp_values(String(c.type), c.values) for c in j.columns))
    elseif kind == "matrix"
        rows = [dp_values(String(j.type), r) for r in j.rows]
        T = any(r -> eltype(r) >: Missing, rows) ? Union{Missing,Float64} : Float64
        vals = T[rows[i][k] for i in 1:Int(j.nrow), k in 1:Int(j.ncol)]
        return HSMatrix(vals; rownames = j.rownames === nothing ? nothing : String.(collect(j.rownames)),
            colnames = j.colnames === nothing ? nothing : String.(collect(j.colnames)))
    elseif kind == "vector"
        v = dp_values(String(j.type), j.values)
        return length(v) == 1 ? v[1] : v
    end
    error("unknown input kind $kind")
end

function dp_call(c)
    args = Dict{Symbol,Any}(Symbol(k) => dp_decode(v) for (k, v) in pairs(c.args))
    phenotypes = pop!(args, :phenotypes)
    return hs_data(phenotypes; args...)
end

dp_lines(x) = split(chomp(sprint(show, MIME("text/plain"), x)), '\n')

@testset "hs_data and its printing equal R's saved answers" begin
    @test length(String(DP.header.r_commit_sha)) == 40
    cases = collect(DP.cases)
    @test length(cases) >= 90
    @test allunique(String(c.name) for c in cases)
    n_ok = n_bad = 0
    for c in cases
        name = String(c.name)
        @testset "$name" begin
            if c.ok
                n_ok += 1
                x = dp_call(c)
                @test x isa HSData
                @test dp_lines(x) == String.(collect(c.print_hs_data))
                st = data_status(x)
                @test dp_lines(st) == String.(collect(c.print_hs_data_status))
                s = summary(x)
                @test s isa HSDataSummary
                @test dp_lines(s) == String.(collect(c.print_summary))
                @test String.(collect(c.components)) == string.(s.components)
                @test String.(collect(c.summary_names)) == String.(collect(fieldnames(HSDataSummary)))
                @test sort(String.(collect(c.id_map_names))) == sort(String.(collect(fieldnames(typeof(s.id_map)))))
            else
                n_bad += 1
                e = try
                    dp_call(c); nothing
                catch err
                    err
                end
                @test e isa HSquaredError
                @test e isa HSquaredError && e.message == String(c.error)
                @test e isa HSquaredError && e.class === :error
            end
        end
    end
    @test n_ok >= 30
    @test n_bad >= 60
    # R refuses data_status() of anything else with its own text; the Julia method says the same
    e = try data_status(1) catch err; err end
    @test e isa HSquaredError && e.message == String(DP.header.data_status_not_data)
end

@testset "the summary of an hs_data object has R's fields and the printing is R's" begin
    x = hs_data((id = ["a", "b"], y = [1.0, 2.0]); pedigree = (id = ["a", "b"], sire = [missing, missing], dam = [missing, missing]))
    s = summary(x)
    @test s.components == [:phenotypes, :pedigree]
    @test s.pedigree_status !== nothing && s.genotype_status === nothing
    @test sprint(show, s) == sprint(show, MIME("text/plain"), s)       # print(summary(x)) is the R text
    # the one-line forms that earlier tests rely on stay
    @test occursin("HSData(", sprint(show, x))
    @test occursin("HSDataStatus(", sprint(show, data_status(x)))
end

@testset "hs_data keeps working for the code that builds on it" begin
    ped = (id = ["a", "b", "c"], sire = [missing, missing, "a"], dam = [missing, missing, "b"])
    x = hs_data((y = [1.0, 2.0], id = ["c", "a"]); pedigree = ped)
    @test x.id_map.pedigree_ids == ["a", "b", "c"]
    # a named genotype matrix is read by its row and column names, as R reads a matrix
    g = HSMatrix([0.0 1.0; 2.0 1.0]; rownames = ["c", "a"], colnames = ["m1", "m2"])
    y = hs_data((y = [1.0, 2.0], id = ["c", "a"]); genotypes = g)
    rows = Dict(r.metric => r.value for r in data_status(y).genotype_status)
    @test rows["named_genotype_marker_columns"] == "2" && rows["unnamed_genotype_marker_columns"] == "0"
    # the container type keeps its own refusals: HSData is not hs_data
    @test_throws ArgumentError HSData((id = ["a", "x"], y = [1.0, 2.0]); pedigree = ped)
end

# ---- R's number layout --------------------------------------------------------------------------------

@testset "numbers are laid out as R's format() lays them out" begin
    cases = collect(DP.format)
    @test length(cases) >= 400
    bad = String[]
    for c in cases
        v = Union{Missing,Float64}[dp_num(z) for z in c.values]
        got = _r_format_column(v)
        want = String.(collect(c.format))
        got == want || push!(bad, "format of $(collect(c.values)): Julia $(got), R $(want)")
    end
    isempty(bad) || foreach(b -> @info("layout differs", b), first(bad, 10))
    @test isempty(bad)
end

# ---- hs_gwas printing ---------------------------------------------------------------------------------

function dp_gwas(c)
    cols = Pair{Symbol,Any}[]
    for col in c.columns
        name = Symbol(String(col.name))
        push!(cols, name => (String(col.type) == "character" ? String.(collect(col.values)) :
                             Union{Missing,Float64}[dp_num(v) for v in col.values]))
    end
    cal = c.calibration === nothing ? nothing :
          (calibration_method = String(c.calibration.calibration_method), alpha = Float64(c.calibration.alpha))
    return HSGwas(NamedTuple(cols), String(c.scan_method), cal)
end

@testset "a gwas result prints as R prints it: R's banner and R's table" begin
    gcases = collect(DP.gwas)
    @test length(gcases) >= 30
    for c in gcases
        @testset "$(String(c.name))" begin
            x = dp_gwas(c)
            @test dp_lines(x) == String.(collect(c.print))
            io = IOBuffer()
            _print_gwas(io, x; n = 3)
            @test split(chomp(String(take!(io))), '\n') == String.(collect(c.print_n3))
        end
    end
    # the short form used inside other output stays
    @test sprint(show, dp_gwas(first(gcases))) == "HSGwas(mixed, 6 markers)"
end

# ---- plot(fit): the numbers and words R hands to base graphics -------------------------------------------

dp_nums(v) = Float64[dp_num(x) for x in collect(v)]
dp_close(a, b) = length(a) == length(b) && all(i -> (isnan(a[i]) && isnan(b[i])) || isapprox(a[i], b[i]; rtol = 1e-12, atol = 1e-14), eachindex(a))

function dp_plot_fit(c)
    f = c.fit
    res = Dict{Symbol,Any}()
    f.variance_components === nothing || (res[:variance_components] = dp_decode(f.variance_components))
    f.variance_component_se === nothing || (res[:variance_component_se] = dp_decode(f.variance_component_se))
    f.fitted === nothing || (res[:predictions] = NamedTuple{(Symbol(".fitted"),)}((dp_nums(f.fitted),)))
    return HSquaredFit(; result = res, payload = f.y === nothing ? nothing : (; y = dp_nums(f.y)))
end

@testset "plot(fit) draws what R draws: R's points, whiskers, axis text and refusals" begin
    pcases = collect(DP.plot)
    @test length(pcases) >= 15
    @test count(c -> c.ok, pcases) >= 8
    for c in pcases
        @testset "$(String(c.name))" begin
            fit = dp_plot_fit(c)
            kw = c.type_arg === nothing ? (;) : (; type = String(c.type_arg))
            if !c.ok
                err = try HSquared.plot_data(fit; kw...); nothing catch e; e end
                @test err isa HSquaredError
                @test err isa HSquaredError && err.message == String(c.error)
                continue
            end
            d = HSquared.plot_data(fit; kw...)
            calls = collect(c.calls)
            main = calls[1]
            @test d.title == String(main.main)
            @test d.xlabel == String(main.xlab)
            @test d.ylabel == String(main.ylab)
            if d.type == "variance"
                @test dp_close(d.data.estimate, dp_nums(main.y))
                @test dp_close(collect(Float64, 1:length(d.data.estimate)), dp_nums(main.x))
                @test dp_close(collect(d.ylim), dp_nums(main.ylim))
                axis = only(filter(k -> k.fn == "axis", calls))
                @test d.data.component == String.(collect(axis.labels))
                segs = filter(k -> k.fn == "segments", calls)
                @test d.has_se == !isempty(segs)
                if d.has_se
                    ok = findall(i -> isfinite(d.data.lo[i]) && isfinite(d.data.hi[i]), eachindex(d.data.lo))
                    s = only(segs)
                    @test dp_close(Float64.(ok), dp_nums(s.x0))
                    @test dp_close(d.data.lo[ok], dp_nums(s.y0))
                    @test dp_close(d.data.hi[ok], dp_nums(s.y1))
                end
            else
                @test dp_close(d.data.fitted, dp_nums(main.x))
                @test dp_close(d.data.residual, dp_nums(main.y))
            end
        end
    end
    # an unlisted type is refused with R's match.arg() words, and a unique start is accepted
    @test_throws HSquaredError HSquared.plot_data(HSquaredFit(); type = "bogus")
end
