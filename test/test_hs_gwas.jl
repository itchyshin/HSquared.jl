# Parity of src/hs_gwas.jl with R's marker/QTL surface. The expected values are R's own output,
# saved by tools/r_oracle/gwas_cases.R into test/fixtures/r_oracle/gwas_cases.json (header: R commit SHA).
# A missing fixture fails the test; it is never skipped.
using Test
using HSquared
using SparseArrays

# ---- a tiny JSON reader (JSON is not a dependency) ---------------------------------------------------
function _json(s::String)
    pos = Ref(1)
    ws() = while pos[] <= ncodeunits(s) && s[pos[]] in (' ', '\n', '\t', '\r'); pos[] += 1; end
    function value()
        ws()
        c = s[pos[]]
        if c == '{'
            pos[] += 1; d = Dict{String,Any}(); ws()
            if s[pos[]] == '}'; pos[] += 1; return d; end
            while true
                ws(); k = str(); ws(); pos[] += 1  # ':'
                d[k] = value(); ws()
                if s[pos[]] == ','; pos[] += 1; else pos[] += 1; return d; end
            end
        elseif c == '['
            pos[] += 1; a = Any[]; ws()
            if s[pos[]] == ']'; pos[] += 1; return a; end
            while true
                push!(a, value()); ws()
                if s[pos[]] == ','; pos[] += 1; else pos[] += 1; return a; end
            end
        elseif c == '"'
            return str()
        elseif startswith(SubString(s, pos[]), "true"); pos[] += 4; return true
        elseif startswith(SubString(s, pos[]), "false"); pos[] += 5; return false
        elseif startswith(SubString(s, pos[]), "null"); pos[] += 4; return nothing
        else
            m = match(r"^-?[0-9.]+([eE][-+]?[0-9]+)?", SubString(s, pos[]))
            pos[] += length(m.match)
            return parse(Float64, m.match)
        end
    end
    function str()
        pos[] += 1; io = IOBuffer()
        while s[pos[]] != '"'
            if s[pos[]] == '\\'
                pos[] += 1; e = s[pos[]]
                if e == 'u'; print(io, Char(parse(Int, s[pos[]+1:pos[]+4]; base = 16))); pos[] += 4
                else print(io, e == 'n' ? '\n' : e == 't' ? '\t' : e == 'r' ? '\r' : e); end
            else
                print(io, s[pos[]])
            end
            pos[] = nextind(s, pos[])
        end
        pos[] += 1
        return String(take!(io))
    end
    return value()
end

const ORACLE = joinpath(@__DIR__, "fixtures", "r_oracle", "gwas_cases.json")
isfile(ORACLE) || error("R oracle fixture missing: $ORACLE (run tools/r_oracle/gwas_cases.R)")
const O = _json(read(ORACLE, String))

# R's NA / NaN / Inf strings
_na(x) = x == "NA" ? missing : x == "NaN" ? NaN : x == "Inf" ? Inf : x == "-Inf" ? -Inf : x
_vec(x) = x isa AbstractVector ? Any[_na(v) for v in x] : Any[_na(x)]
_one(x) = (v = _vec(x); length(v) == 1 ? v[1] : v)
_num(x) = Union{Missing,Float64}[ismissing(v) ? missing : Float64(v) for v in _vec(x)]
_str(x) = x isa AbstractVector ? String[string(v) for v in x] : String[string(x)]
_matrix(rows, nr, nc) = nr == 0 || nc == 0 ? zeros(nr, nc) : permutedims(reduce(hcat, [_vec(r) for r in rows]))

function same_num(j, r; log = false, what = "")
    rv = _num(r)
    length(j) == length(rv) || return false
    for (a, b) in zip(j, rv)
        if ismissing(b) || ismissing(a)
            ismissing(a) && ismissing(b) || return false
        elseif isnan(b) || isnan(a)
            (isnan(a) && isnan(b)) || return false
        elseif log
            la, lb = log10(a), log10(b)
            (la == lb || abs(la - lb) <= 1e-10) || return false
        else
            isapprox(a, b; rtol = 1e-10, atol = 1e-12) || return false
        end
    end
    return true
end

# ---- fits and markers from the oracle inputs ------------------------------------------------------------
const I = O["inputs"]
const IDS = _str(I["ids"])
const SIRE = Any[_na(v) for v in I["sire"]]
const DAM = Any[_na(v) for v in I["dam"]]
const REC = Int.(I["rec_animal"])

# `genome_wide = true` needs one record per animal and unrelated animals. This is the "base" data as
# 12 unrelated founders with one record each (R's "base" fit has relatives and repeated records).
function unrelated_fit()
    base = build_fit("base")
    n = length(IDS)
    return merge(base, (y = base.y[1:n], X = ones(n, 1), Z = sparse(1:n, 1:n, 1.0, n, n),
                        sire = fill(missing, n), dam = fill(missing, n)))
end

function build_fit(name)
    f = I["fits"][name]
    X = Matrix{Float64}(_matrix(f["X"], length(f["y"]), length(f["X"][1])))
    has_ped = only(f["has_pedigree"])
    rec = haskey(f, "rec_animal") ? Int.(f["rec_animal"]) : REC[1:length(f["y"])]
    return (family = only(f["family"]), converged = only(f["converged"]),
            optimizer_status = only(f["optimizer_status"]), y = Float64.(f["y"]), X = X,
            Z = only(f["has_Z"]) ? sparse(1:length(rec), rec, 1.0, length(rec), length(IDS)) : nothing,
            ids = has_ped ? IDS : nothing,
            sire = has_ped ? (haskey(f, "sire") ? Any[_na(v) for v in f["sire"]] : SIRE) : nothing,
            dam = has_ped ? (haskey(f, "dam") ? Any[_na(v) for v in f["dam"]] : DAM) : nothing,
            components = _str(f["components"]), estimates = Float64.(f["estimates"]))
end

function build_markers(name)
    m = I["markers"][name]
    nr, nc = Int(only(m["nrow"])), Int(only(m["ncol"]))
    rows = [_vec(r) for r in m["matrix"]]
    mat = permutedims(reduce(hcat, rows))
    if all(v -> v isa AbstractString && !ismissing(v), mat)
        M = String.(mat)
    elseif any(ismissing, mat)
        M = Matrix{Union{Missing,Float64}}(mat)
    else
        M = Float64.(mat)
    end
    rn = isempty(m["rownames"]) ? nothing : _str(m["rownames"])
    cn = isempty(m["colnames"]) ? nothing : _str(m["colnames"])
    return M, rn, cn
end

function call_gwas(c)
    M, rn, cn = build_markers(only(c["markers"]))
    a = Dict(Symbol(k) => _one(v) for (k, v) in c["args"])
    kw = Dict{Symbol,Any}(:rownames => rn, :colnames => cn)
    for (k, v) in a
        kw[k] = k == :method && v isa Vector && isempty(v) ? nothing :                    # R's NULL
                k == :marker_ids && all(x -> x isa Real, v) ? Float64.(v) : v             # R's doubles
    end
    return gwas(build_fit(only(c["fit"])), M; kw...)
end

# run `f`, returning (value-or-exception, warning messages)
function run_logged(f)
    msgs = String[]
    logs, val = Test.collect_test_logs() do
        try f() catch e; e end
    end
    for l in logs
        l.level == Base.CoreLogging.Warn && push!(msgs, string(l.message))
    end
    return val, msgs
end

function same_calibration(j, r)
    for (k, v) in r
        k == "package_version" && continue
        k == "threshold" && haskey(r, "n_replicates") && !RNG_AS_ORACLE && (@test j.threshold > 0; continue)
        jv = getproperty(j, Symbol(k))
        rv = _one(v)
        if rv isa AbstractString
            @test jv == rv
        elseif rv isa Vector
            @test collect(jv) == rv
        elseif ismissing(rv)
            @test ismissing(jv)
        else
            @test jv == rv || isapprox(jv, rv; rtol = 1e-10)
        end
    end
end

const PCOLS = (:p_value, :bonferroni_p, :bh_qvalue, :genome_wide_p)

# The permutation null depends on Julia's random stream, which differs between Julia versions
# (the oracle ran on 1.13). Where the stream is not the oracle's, only the structure is checked.
using Random
const RNG_AS_ORACLE = randperm(MersenneTwister(7), 12) == [9, 3, 1, 8, 12, 2, 6, 5, 10, 4, 11, 7]
const RNG_COLUMNS = ("genome_wide_p",)

# R's error text for an engine error is "Error happens in Julia.\nArgumentError: <message>\nStacktrace..."
function same_error(e, rmsg)
    e isa Exception || return false
    jm = e isa HSquaredError ? e.message : e isa ArgumentError ? e.msg : sprint(showerror, e)
    startswith(rmsg, "Error happens in Julia") ? occursin(jm, rmsg) : jm == rmsg
end

@testset "R oracle header" begin
    h = O["header"]
    @test occursin(r"^[0-9a-f]{40}$", only(h["r_commit"]))
    @test only(h["digits"]) == "17 significant"
end

@testset "gwas: all cases against R" begin
    # the single-column cases where R's JuliaCall hands the engine a scalar marker id are handled below
    r_marshal_quirk = ("single_marker_mixed", "single_marker_genome_wide")
    ncase_ok = 0
    ncase_err = 0
    for c in O["gwas_cases"]
        name = only(c["name"])
        name in r_marshal_quirk && continue
        @testset "$name" begin
            val, warns = run_logged(() -> call_gwas(c))
            @test warns == _str(c["warnings"])
            if haskey(c, "error")
                ncase_err += 1
                # perfect_fit_* and the rounding-noise cases are decided below
                if name == "perfect_fit_genome_wide"
                    @test val isa Exception && same_error(val, only(c["error"]))
                else
                    @test val isa Exception
                    @test same_error(val, only(c["error"]))
                end
            else
                ncase_ok += 1
                if name == "perfect_fit_single" && val isa Exception
                    # R's residual mean square is rounding noise above zero; where it is exactly zero R stops too
                    @test val isa HSquaredError && val.message == "The single-marker OLS residual mean square must be positive and finite."
                    continue
                end
                @test val isa HSGwas
                val isa HSGwas || continue
                r = c["result"]
                @test collect(keys(val.columns)) == Symbol.(r["names"])
                @test val.scan_method == only(r["scan_method"])
                @test HSquared.gwas_banner(val) == _str(c["banner"])
                for (k, v) in r["columns"]
                    col = getproperty(val.columns, Symbol(k))
                    if k == "marker" && name == "single_marker_single"
                        # R bug, not copied: a one-element id vector reaches Julia as a string and
                        # `hsq_marker_ids[j:j]` cuts it to its first character ("s" for "snp2")
                        @test _str(v) == ["s"] && col == ["snp2"]
                    elseif k == "marker"
                        @test col == _str(v)
                    elseif name in ("perfect_fit_single", "perfect_fit_mixed") && k in ("effect", "z", "chisq", "lod")
                        @test all(x -> abs(x) < 1e-12, col)   # exact zero in R; rounding noise elsewhere
                    elseif name in ("perfect_fit_single", "perfect_fit_mixed") && k in ("p_value", "bonferroni_p", "bh_qvalue")
                        @test all(>(1 - 1e-8), col)
                    elseif name == "perfect_fit_single" && k == "se"
                        @test all(<(1e-12), col)         # rounding noise around zero, not comparable
                    elseif k in RNG_COLUMNS && !RNG_AS_ORACLE
                        @test all(x -> 0 < x <= 1, col)
                    else
                        @test same_num(col, v; log = Symbol(k) in PCOLS)
                    end
                end
                if haskey(r, "calibration")
                    @test val.calibration isa NamedTuple
                    same_calibration(val.calibration, r["calibration"])
                else
                    @test val.calibration === nothing
                end
            end
        end
    end
    @test ncase_ok == 27    # results compared with R
    @test ncase_err == 55   # refusals compared with R (the two scalar-marker-id cases are separate)
end

@testset "gwas: a fit with a variance the scan would ignore is refused, with R's text" begin
    byname = Dict(only(c["name"]) => c for c in O["gwas_cases"])
    for (name, extra) in (("repeatability_fit", "`permanent`"), ("repeatability_fit_loco", "`permanent`"),
                          ("repeatability_fit_genome_wide", "`permanent`"),
                          ("two_effect_fit", "`common_env`"), ("multi_effect_fit", "`g`"),
                          ("two_extras_fit", "`permanent`, `common_env`"))
        e = try call_gwas(byname[name]); nothing catch err; err end
        @test e isa HSquaredError && e.message == only(byname[name]["error"])
        @test occursin("This fit also has " * extra * ", which the scan would ignore", e.message)
        @test occursin("the variance you left out then goes into the animal variance, the residual, or both", e.message)
        @test !occursin("animal variance then also holds", e.message)
    end
    for name in ("direct_maternal_fit", "random_regression_fit")     # no `animal` component: refused earlier
        e = try call_gwas(byname[name]); nothing catch err; err end
        @test e isa HSquaredError && e.message == only(byname[name]["error"])
        @test occursin("needs a fit reporting `animal` and `residual`", e.message)
    end
end

@testset "gwas: plain single is not refused for an extra variance and equals the animal-only scan" begin
    byname = Dict(only(c["name"]) => c for c in O["gwas_cases"])
    # R's saved answers: the repeatability fit and the animal-only fit have the same data and the same scan
    @test haskey(byname["repeatability_fit_single"], "result") && !haskey(byname["repeatability_fit_single"], "error")
    @test byname["repeatability_fit_single"]["result"] == byname["single_default"]["result"]
    # Julia: the same, run live; mixed refuses the same fit
    M, rn, cn = build_markers("m6")
    rep = gwas(build_fit("repeatability"), M; rownames = rn, colnames = cn, method = "single")
    one = gwas(build_fit("base"), M; rownames = rn, colnames = cn, method = "single")
    @test rep isa HSGwas && rep.columns == one.columns
    @test_throws HSquaredError gwas(build_fit("repeatability"), M; rownames = rn, colnames = cn, method = "mixed")
    # fits without an `animal` component are refused by `single` too
    for name in ("direct_maternal_fit", "random_regression_fit")
        e = try gwas(build_fit(only(byname[name]["fit"])), M; rownames = rn, colnames = cn, method = "single"); nothing catch err; err end
        @test e isa HSquaredError && occursin("needs a fit reporting `animal` and `residual`", e.message)
    end
end

@testset "gwas: one marker (R's own mixed/genome-wide path fails on a scalar marker id)" begin
    byname = Dict(only(c["name"]) => c for c in O["gwas_cases"])
    # what R does: the single path works and matches; the other two stop inside Julia on the marshalling
    @test haskey(byname["single_marker_single"], "result")
    for n in ("single_marker_mixed", "single_marker_genome_wide")
        @test occursin("marker_ids must have one entry per marker", only(byname[n]["error"]))
    end
    # Julia computes them: same numbers as the engine called directly
    M, rn, cn = build_markers("m_one")
    f = build_fit("base")
    got = gwas(f, M; rownames = rn, colnames = cn)
    ped = HSquared.normalize_pedigree(IDS, ["0" for _ in IDS], ["0" for _ in IDS])
    @test got isa HSGwas && length(got.columns.marker) == 1 && got.columns.marker == ["snp2"]
    u = unrelated_fit()   # the permutation test refuses the relatives and repeated records in `f`
    gw = gwas(u, M; rownames = rn, colnames = cn, method = "single", genome_wide = true, n_permutations = 30, seed = 1)
    @test length(gw.columns.genome_wide_p) == 1 && gw.calibration.n_replicates == 30
    @test gw.columns.p_value[1] ≈ gwas(u, M; rownames = rn, colnames = cn, method = "single", genome_wide = true,
                                       n_permutations = 5, seed = 9).columns.p_value[1]
end

@testset "calibration metadata checks" begin
    for c in O["calibration_cases"]
        name = only(c["name"])
        @testset "$name" begin
            raw = c["input"]
            input = raw isa Dict ? NamedTuple{Tuple(Symbol.(keys(raw)))}(Tuple(_one(v) for v in values(raw))) :
                    (length(raw) == 1 ? _one(raw) : raw)
            val, _ = run_logged(() -> HSquared.validate_gwas_calibration(input; scan_method = only(c["scan_method"])))
            if haskey(c, "error")
                @test val isa Exception
                @test same_error(val, only(c["error"]))
            else
                @test val isa NamedTuple
                val isa NamedTuple && same_calibration(val, c["result"])
                val isa NamedTuple && @test collect(keys(val)) == [:calibration_method, :threshold_scale, :threshold,
                    :alpha, :empirical_type1, :marker_panel_mode, :scan_method, :n_replicates, :seed, :engine,
                    :package_version, :validation_reference]
            end
        end
    end
    @test HSquared.validate_gwas_calibration(nothing) === nothing
    @test O["calibration_null"]["returns_null"] == [true]
end

@testset "p_adjust is stats::p.adjust" begin
    for c in O["padjust_cases"]
        name = only(c["name"])
        p = Any[_na(v) for v in c["p"]]
        @test same_num(HSquared.p_adjust(p, "bonferroni"), c["bonferroni"]) || (@show name; false)
        @test same_num(HSquared.p_adjust(p, "BH"), c["bh"]) || (@show name; false)
    end
    @test_throws HSquaredError HSquared.p_adjust([0.1], "holm")
end

function hs_gwas_from_p(p, method)
    m = length(p)
    cols = (marker = ["m$i" for i in 1:m], effect = collect(1:m) ./ 10, se = fill(0.1, m), z = Float64.(1:m),
            chisq = Float64.(1:m) .^ 2, p_value = Union{Missing,Float64}[ismissing(v) ? missing : Float64(v) for v in p],
            bonferroni_p = [ismissing(v) || isnan(v) ? v : min(1.0, v * m) for v in p], bh_qvalue = p,
            lod = Float64.(1:m) .^ 2 ./ (2 * log(10)))
    return HSGwas(cols, method, nothing)
end

@testset "Manhattan and QQ data" begin
    for c in O["plot_cases"]
        name = only(c["name"])
        @testset "$name" begin
            p = [_na(v) for v in c["p"]]
            obj = hs_gwas_from_p(p, only(c["method"]))
            val, warns = run_logged(() -> gwas_plot_data(obj; type = only(c["type"])))
            @test warns == _str(c["warnings"])
            if haskey(c, "error")
                @test val isa Exception && same_error(val, only(c["error"]))
                continue
            end
            @test !(val isa Exception)
            val isa Exception && continue
            @test val.title == only(c["title"])
            @test val.subtitle == only(c["subtitle"])
            for (k, v) in c["meta"]
                @test getproperty(val.meta, Symbol(k)) == only(v)
            end
            if only(c["type"]) == "manhattan"
                @test same_num(val.data.index, c["data"]["index"])
                @test same_num(val.data.neglog10p, c["data"]["neglog10p"])
                @test isapprox(val.bonferroni_line, only(c["bonferroni_line"]); rtol = 1e-10)
            else
                @test same_num(val.data.expected, c["data"]["expected"])
                @test same_num(val.data.observed, c["data"]["observed"])
                rl = _num(c["lambda_gc"])[1]
                @test (isinf(rl) && val.lambda_gc == rl) || isapprox(val.lambda_gc, rl; rtol = 1e-10)
            end
        end
    end
    nop = HSGwas((marker = ["a"], lod = [1.0]), "mixed", nothing)
    e, _ = run_logged(() -> gwas_plot_data(nop))
    @test same_error(e, only(O["plot_no_p_value"]["error"]))
    e, _ = run_logged(() -> gwas_plot_data(hs_gwas_from_p([0.1], "mixed"); type = "bogus"))
    @test e isa HSquaredError && occursin("should be one of", e.message)
end

@testset "gwas_table and lod_scores on a scan" begin
    for c in O["table_cases"]
        name = only(c["name"])
        order = _str(c["names"])
        cols = NamedTuple{Tuple(Symbol.(order))}(Tuple(
            (k == "marker" ? _str(c["columns"][k]) : _num(c["columns"][k])) for k in order))
        cal = haskey(c, "calibration") ?
              NamedTuple{Tuple(Symbol.(keys(c["calibration"])))}(Tuple(_one(v) for v in values(c["calibration"]))) : nothing
        obj = HSGwas(cols, only(c["scan_method"]), cal)
        @testset "$name" begin
            t = gwas_table(obj)
            exp = c["gwas_table"]
            @test t isa HSTable && first.(t.columns) == Symbol.(exp["names"])
            @test t.attrs[:scan_method] == only(exp["scan_method"])
            @test (t.attrs[:calibration] === nothing) == !haskey(exp, "calibration")
            val, _ = run_logged(() -> lod_scores(obj))
            lx = c["lod_scores"]
            if haskey(lx, "error")
                @test val isa Exception && same_error(val, only(lx["error"]))
            else
                @test first.(val.columns) == Symbol.(lx["names"]) == [:marker, :lod]
                @test val.marker == _str(lx["columns"]["marker"])
                @test same_num(val.lod, lx["columns"]["lod"])
                @test val.attrs[:scan_method] == only(lx["scan_method"])
                @test (val.attrs[:calibration] === nothing) == !haskey(lx, "calibration")
            end
        end
    end
    # engine scans keep their existing gwas_table behaviour
    @test hasmethod(gwas_table, Tuple{Any})
end

@testset "marker extractor refusal text" begin
    for c in O["default_messages"]
        @test HSquared.marker_extractor_default_message(only(c["name"])) == only(c["message"])
    end
end

@testset "marker variance explained from SNP-BLUP effects" begin
    for c in O["mve_cases"]
        name = only(c["name"])
        @testset "$name" begin
            nr, nc = Int(only(c["nrow"])), Int(only(c["ncol"]))
            M = _matrix(c["markers"], nr, nc)
            kw = (marker_labels = isempty(c["labels"]) ? nothing : _str(c["labels"]),
                  colnames = isempty(c["colnames"]) ? nothing : _str(c["colnames"]),
                  allele_frequencies = isempty(c["allele_frequencies"]) ? nothing : _vec(c["allele_frequencies"]))
            val, _ = run_logged(() -> HSquared.snp_blup_variance_explained(_vec(c["effects"]), M; kw...))
            if haskey(c, "error")
                @test val isa Exception && same_error(val, only(c["error"]))
            else
                r = c["result"]
                @test val isa NamedTuple && collect(keys(val)) == Symbol.(r["names"])
                val isa NamedTuple || continue
                @test val.marker == _str(r["columns"]["marker"])
                for k in ("effect", "centered_marker_variance", "contribution", "proportion")
                    @test same_num(val[Symbol(k)], r["columns"][k])
                end
            end
        end
    end
end

@testset "printing and inputs" begin
    f = build_fit("base")
    M, rn, cn = build_markers("m6")
    s = gwas(f, M; rownames = rn, colnames = cn, method = "single")
    out = sprint(show, MIME"text/plain"(), s)
    @test startswith(out, "<hs_gwas> dense single-marker (OLS) scan -- relatedness-UNcorrected")
    @test occursin("snp1", out)
    @test occursin("HSGwas(single, 6 markers)", sprint(show, s))
    # gwas_inputs fills in what is absent
    gi = HSquared.gwas_inputs((y = [1.0],))
    @test gi.family == "gaussian" && gi.Z === nothing && gi.converged === nothing
    # a different seed gives a different permutation null, the same seed the same
    u = unrelated_fit()   # the permutation test refuses the relatives and repeated records in `f`
    a = gwas(u, M; rownames = rn, colnames = cn, method = "single", genome_wide = true, n_permutations = 40, seed = 3)
    b = gwas(u, M; rownames = rn, colnames = cn, method = "single", genome_wide = true, n_permutations = 40, seed = 3)
    @test a.columns.genome_wide_p == b.columns.genome_wide_p
    @test a.calibration.package_version == string(pkgversion(HSquared))
end

@testset "marker names R would label \"missing\" are refused" begin
    M, rn, cn = build_markers("m6")
    f = build_fit("base")
    for kw in ((; colnames = cn, marker_ids = [missing; cn[2:end]]), (; colnames = [missing; cn[2:end]]))
        e = try gwas(f, M; rownames = rn, kw...) catch e; e end
        @test occursin("must not contain missing values", sprint(showerror, e))
    end
end

# ---- genome_wide = true needs one record per animal and unrelated animals -------------------------

const GW_HEAD = "`genome_wide = TRUE` needs one record per animal and unrelated animals. "
const GW_TAIL = "Use `method = \"mixed\"` and read its `bonferroni_p` column instead."
gw_related_message(x, y) = GW_HEAD * "Animals `" * x * "` and `" * y * "` are related in the pedigree. " *
    "The permutation test treats records as interchangeable, so with related animals it reports too " *
    "many false positives. " * GW_TAIL
gw_repeated_message(x) = GW_HEAD * "Animal `" * x * "` has more than one record. " *
    "The permutation test treats records as interchangeable, so with repeated records it reports too " *
    "many false positives. " * GW_TAIL

# A pedigree of `(id, sire, dam)` rows and the ids of the animals with records, in record order
function gw_fit(rows, records; sigma_a2 = 0.6)
    ids = String[r[1] for r in rows]
    n = length(records)
    cols = Int[findfirst(==(id), ids) for id in records]
    return (y = Float64[(7i) % 11 for i in 1:n], X = ones(n, 1), Z = sparse(1:n, cols, 1.0, n, length(ids)),
            ids = ids, sire = Any[r[2] for r in rows], dam = Any[r[3] for r in rows],
            components = ["animal", "residual"], estimates = [sigma_a2, 0.9])
end
# any two animals differ at every marker, so a scan of a few records never has a constant column
gw_markers(fit) = Float64[2 * (i / (length(fit.ids) + 1))^j for i in eachindex(fit.ids), j in 1:3]
gw_scan(fit; markers = gw_markers(fit), kwargs...) = gwas(fit, markers; rownames = fit.ids,
    method = "single", genome_wide = true, n_permutations = 9, kwargs...)
function gw_refusal(fit; kwargs...)
    try
        gw_scan(fit; kwargs...)
    catch e
        e isa HSquaredError || rethrow()
        return e.message
    end
    return nothing
end
founders(ids...) = [(id, missing, missing) for id in ids]

@testset "gwas genome_wide refuses related animals" begin
    full = [founders("s", "d"); ("k1", "s", "d"); ("k2", "s", "d")]
    @test gw_refusal(gw_fit(full, ["k1", "k2"])) == gw_related_message("k1", "k2")
    # half sibs, through the sire and through the dam
    paternal = [founders("s", "d1", "d2"); ("k1", "s", "d1"); ("k2", "s", "d2")]
    @test gw_refusal(gw_fit(paternal, ["k1", "k2"])) == gw_related_message("k1", "k2")
    maternal = [founders("s1", "s2", "d"); ("k1", "s1", "d"); ("k2", "s2", "d")]
    @test gw_refusal(gw_fit(maternal, ["k1", "k2"])) == gw_related_message("k1", "k2")
    # one an ancestor of the other, whichever record comes first
    line = [founders("g"); ("p", "g", missing); ("c", missing, "p"); founders("u")]
    @test gw_refusal(gw_fit(line, ["p", "c", "u"])) == gw_related_message("p", "c")
    @test gw_refusal(gw_fit(line, ["c", "p", "u"])) == gw_related_message("c", "p")
    @test gw_refusal(gw_fit(line, ["u", "g", "c"])) == gw_related_message("g", "c")     # grandparent
    # cousins: related only through a grandparent with no record
    cousins = [founders("g", "a", "b"); ("p1", "g", "a"); ("p2", "g", "b");
               founders("x", "y"); ("c1", "p1", "x"); ("c2", "y", "p2"); founders("u")]
    @test gw_refusal(gw_fit(cousins, ["u", "c1", "c2"])) == gw_related_message("c1", "c2")
    # parents listed after their offspring
    late = [("c2", "p2", missing); ("c1", "p1", missing); ("p2", "g", missing); ("p1", "g", missing);
            founders("g")]
    @test gw_refusal(gw_fit(late, ["c1", "c2"])) == gw_related_message("c1", "c2")
    # the pair is chosen by record order: the first record with an earlier relative, then the
    # earliest record it is related to
    pair = [founders("a", "b", "c"); ("ka", "a", missing); ("kc", "c", missing); ("kab", "a", "b")]
    @test gw_refusal(gw_fit(pair, ["ka", "c", "kc", "a"])) == gw_related_message("c", "kc")
    @test gw_refusal(gw_fit(pair, ["kab", "c", "ka", "b"])) == gw_related_message("kab", "ka")
    @test gw_refusal(gw_fit(pair, ["b", "ka", "kab"])) == gw_related_message("b", "kab")
    # the estimated animal variance does not matter
    @test gw_refusal(gw_fit(full, ["k1", "k2"]; sigma_a2 = 0.0)) == gw_related_message("k1", "k2")
end

@testset "gwas genome_wide refuses repeated records" begin
    rows = founders("a", "b", "c")
    @test gw_refusal(gw_fit(rows, ["a", "b", "c", "b"])) == gw_repeated_message("b")
    @test gw_refusal(gw_fit(rows, ["a", "b", "b", "a"])) == gw_repeated_message("b")   # first second record
    @test gw_refusal(gw_fit(rows, ["a", "b", "a"]; sigma_a2 = 0.0)) == gw_repeated_message("a")
    # repeated records are checked before relationships
    full = [founders("s", "d"); ("k1", "s", "d"); ("k2", "s", "d")]
    @test gw_refusal(gw_fit(full, ["k1", "k2", "k2"])) == gw_repeated_message("k2")
end

@testset "gwas genome_wide refusal comes after the option checks and before the marker checks" begin
    full = [founders("s", "d"); ("k1", "s", "d"); ("k2", "s", "d")]
    f = gw_fit(full, ["k1", "k2"])
    @test gw_refusal(f; markers = fill(NaN, 4, 3)) == gw_related_message("k1", "k2")
    @test gw_refusal(f; markers = zeros(2, 3)) == gw_related_message("k1", "k2")
    @test gw_refusal(f; n_permutations = 0) == "`n_permutations` must be a positive whole number."
    @test startswith(gw_refusal(merge(f, (X = [1.0 0.0; 1.0 1.0],))), "`genome_wide = TRUE` is validated for")
    # no pedigree to check: stop rather than assume the animals are unrelated
    @test startswith(gw_refusal(merge(f, (sire = nothing, dam = nothing))),
                     "`gwas()` requires a fitted pedigree animal model")
end

@testset "gwas genome_wide runs on unrelated animals with one record each" begin
    # every coding of an unknown parent; a shared "0" does not make two animals relatives
    for unknown in (missing, nothing, NaN, "", "0", 0)
        rows = [(id, unknown, unknown) for id in ("a", "b", "c", "d")]
        @test length(gw_scan(gw_fit(rows, ["a", "b", "c", "d"])).columns.genome_wide_p) == 3
    end
    # relatives in the pedigree that have no record do not matter
    rows = [founders("a", "b", "c", "d"); ("k1", "a", "b"); ("k2", "a", "b"); ("k3", "c", missing)]
    @test length(gw_scan(gw_fit(rows, ["a", "b", "c", "d"])).columns.genome_wide_p) == 3
    @test length(gw_scan(gw_fit(rows, ["k1", "c", "d"])).columns.genome_wide_p) == 3
end

@testset "gwas without genome_wide still runs on related animals and repeated records" begin
    full = [founders("s", "d"); ("k1", "s", "d"); ("k2", "s", "d")]
    for records in (["k1", "k2", "s", "d"], ["k1", "k1", "k2", "k2", "s"])
        f = gw_fit(full, records)
        M = gw_markers(f)
        for kw in ((method = "mixed",), (method = "single",), (method = "loco", marker_groups = ["a", "b", "b"]))
            @test gwas(f, M; rownames = f.ids, kw...) isa HSGwas
        end
    end
end

@testset "gwas genome_wide checks a pedigree of 100,000 animals in seconds" begin
    n = 100_000
    # one long line of descent: the record at the end walks all of it
    chain = [(string(i), i == 1 ? missing : string(i - 1), missing) for i in 1:n]
    f = gw_fit(chain, [string(n), "1"])
    @test (@elapsed @test gw_refusal(f; markers = zeros(1, 1)) == gw_related_message(string(n), "1")) < 30
    # 50,000 unrelated recorded founders, and the last record is a child of the first
    wide = [founders((string(i) for i in 1:n-1)...); (string(n), "1", missing)]
    g = gw_fit(wide, [string.(1:50_000); string(n)])
    @test (@elapsed @test gw_refusal(g; markers = zeros(1, 1)) == gw_related_message("1", string(n))) < 30
end

@testset "gwas print: the genome-wide lines name their limit" begin
    f = gw_fit(founders("a", "b", "c", "d"), ["a", "b", "c", "d"])
    lines = HSquared.gwas_banner(gw_scan(f))
    text = join(strip.(lines), " ")
    @test occursin("unrelated animals with one record each, as far as the pedigree shows.", text)
    @test occursin("Relatives missing from the pedigree are not detected.", text)
    @test occursin("Significant when genome_wide_p <= 0.05.", text)
    @test occursin("columns remain NOT genome-wide calibrated.", text)
    @test all(l -> length(l) <= 78, lines)
    # the plain single scan points to genome_wide = TRUE with the same limit
    plain = HSquared.gwas_banner(gwas(f, gw_markers(f); rownames = f.ids, method = "single"))
    @test occursin("`genome_wide_p` column, for unrelated animals with one record each.", join(strip.(plain), " "))
    @test all(l -> length(l) <= 78, plain)
end

# ---- the nominal columns beside genome_wide_p are the plain single scan's ------------------------

const NOMINAL = (:marker, :effect, :se, :z, :chisq, :p_value, :bonferroni_p, :bh_qvalue, :lod)
# n unrelated animals with one record each
function unrelated(y; sigma_e2 = 0.5)
    ids = [string("a", i) for i in eachindex(y)]
    return merge(gw_fit(founders(ids...), ids), (y = Float64.(y), estimates = [0.5, sigma_e2]))
end
gw_and_plain(f, M; n_permutations = 19, seed = 1) =
    (gwas(f, M; rownames = f.ids, method = "single", genome_wide = true, n_permutations, seed),
     gwas(f, M; rownames = f.ids, method = "single"))
# the engine's own scan of the same data, on the scale of the fit's residual variance
gw_engine(f, M; n_permutations = 19, seed = 1) = genome_wide_marker_scan(f.y, f.X, Matrix{Float64}(f.Z * M);
    n_permutations, alpha = 0.05, sigma_e2 = f.estimates[2], rng = MersenneTwister(seed))

@testset "gwas genome_wide: the nominal columns equal the plain single scan's" begin
    y = Float64[(7i) % 11 for i in 1:12]
    M = Float64[(i^2 * (j + 3) + 5i * j) % 11 % 3 for i in 1:12, j in 1:3]
    half, most = unrelated(y; sigma_e2 = 0.5), unrelated(y; sigma_e2 = 0.9)
    a, plain = gw_and_plain(half, M)
    b, _ = gw_and_plain(most, M)
    for k in NOMINAL
        @test isequal(a.columns[k], plain.columns[k])
    end
    @test a.columns[NOMINAL] == b.columns[NOMINAL]      # neither scan reads the fit's residual variance
    @test a.columns.genome_wide_p == b.columns.genome_wide_p == gw_engine(half, M).genome_wide_p_values
    @test a.calibration.threshold ≈ b.calibration.threshold
    @test occursin("unrelated animals with one record each", a.calibration.validation_reference)
end

@testset "gwas genome_wide: the threshold is on the scale of the lod column" begin
    rng = MersenneTwister(20261223)
    above, nsplit = Int[], 0
    for n in (3, 4, 5, 6, 8, 12, 40), rep in 1:40
        # half of the phenotypes have few distinct values, so permutations tie with the observed scan
        y = isodd(rep) ? randn(rng, n) : Float64.(rand(rng, 0:2, n))
        M = Float64.(rand(rng, 0:2, n, 4))
        (length(unique(y)) > 1 && all(c -> length(unique(c)) > 1, eachcol(M))) || continue
        f = unrelated(y; sigma_e2 = rand(rng))
        r = try gw_and_plain(f, M; seed = rep) catch e
            # a marker that fits the phenotype exactly has no residual variance: plain single stops too
            @test e isa HSquaredError && occursin("residual mean square must be positive", e.message)
            @test_throws HSquaredError gwas(f, M; rownames = f.ids, method = "single")
            continue
        end
        g, plain = r
        old = gw_engine(f, M; seed = rep)
        @test isequal(g.columns[NOMINAL], plain.columns[NOMINAL])
        @test g.columns.genome_wide_p == old.genome_wide_p_values
        reached, was = g.columns.lod .>= g.calibration.threshold, old.chisq .>= old.genome_wide_threshold
        # markers with the same association can round to both sides of the engine's threshold; no
        # single threshold can then repeat that split, and all of them reach the reported one
        tied = abs.(old.chisq .- old.genome_wide_threshold) .<= 1e-12 * old.genome_wide_threshold
        split = any(was .& tied) && any(.!was .& tied)
        @test split ? reached == (was .| tied) : reached == was
        nsplit += split
        ssr, sst = old.genome_wide_threshold * f.estimates[2], sum(abs2, y .- sum(y) / n)
        ssr < 0.999 * sst &&
            @test g.calibration.threshold ≈ ssr * (n - 2) / (sst - ssr) / (2 * log(10)) rtol = 1e-8
        push!(above, count(g.columns.lod .>= g.calibration.threshold))
    end
    @test length(above) > 150 && 0 in above && any(>(0), above)     # both answers were tested
    @test nsplit <= 3
end

@testset "_gwas_lod_threshold follows the lod column to its new scale" begin
    y = Float64[1, 4, 2, 8, 5, 7]
    sst = sum(abs2, y .- sum(y) / 6)
    new_lod(c) = c * 0.5 * 4 / (sst - c * 0.5) / (2 * log(10))
    c = [1.0, 9.0, 20.0]
    @test HSquared._gwas_lod_threshold(10.0, c, new_lod.(c), y, 0.5) ≈ new_lod(10.0) rtol = 1e-14
    # a tie stays a tie, whichever way the two calculations round
    for shift in (1 - 1e-15, 1.0, 1 + 1e-15)
        lod = new_lod.(c) .* shift
        @test (lod .>= HSquared._gwas_lod_threshold(9.0, c, lod, y, 0.5)) == [false, true, true]
        @test (lod .>= HSquared._gwas_lod_threshold(nextfloat(9.0), c, lod, y, 0.5)) == [false, false, true]
    end
    # equally associated markers that rounding splits all reach it, also next to an exact fit, where their
    # LOD scores are rounding noise. No marker reaches it when only rounding puts them just below.
    noisy = [1e60, 3e60, 0.2, 5e60]
    @test (noisy .>= HSquared._gwas_lod_threshold(9.0, [prevfloat(9.0), 9.0, 7.0, prevfloat(9.0)], noisy, y, 0.5)) ==
          [true, true, false, true]
    near = new_lod.([prevfloat(9.0), 7.0])
    @test !any(near .>= HSquared._gwas_lod_threshold(9.0, [prevfloat(9.0), 7.0], near, y, 0.5))
    # a threshold that only an exact fit reaches is finite and above every marker
    @test all(new_lod.(c) .< HSquared._gwas_lod_threshold(sst / 0.5, c, new_lod.(c), y, 0.5) .<= floatmax())
end

@testset "gwas genome_wide: edge cases of the nominal columns and the threshold" begin
    # half of the permutations fit a marker exactly, so no marker short of an exact fit reaches it
    f = unrelated([1, 0, 0, 0, 0, 0])
    M = Float64[i == j + 1 for i in 1:6, j in 1:3]
    g, plain = gw_and_plain(f, M)
    @test isfinite(g.calibration.threshold) && !any(g.columns.lod .>= g.calibration.threshold)
    @test !any(gw_engine(f, M).chisq .>= gw_engine(f, M).genome_wide_threshold)
    @test g.columns.genome_wide_p == gw_engine(f, M).genome_wide_p_values
    @test g.columns.se == plain.columns.se
    # refusals: the same text as before for a constant phenotype and for a constant marker
    @test gw_refusal(unrelated(fill(4, 6)); markers = M) == "GWAS calibration `threshold` must be positive and finite."
    @test_throws "marker marker_2 is collinear with X" gwas(f, hcat(M[:, 1], ones(6)); rownames = f.ids,
        marker_ids = ["marker_1", "marker_2"], method = "single", genome_wide = true, n_permutations = 9)
    # two records leave nothing to estimate a residual variance from, as in the plain scan
    two = unrelated([1, 2])
    @test gw_refusal(two; markers = [0.0 1.0; 1.0 0.0]) ==
          "The single-marker OLS regression has no residual degrees of freedom."
    @test length(gw_scan(unrelated([1, 2, 4]); markers = [0.0 1.0; 1.0 0.0; 1.0 2.0]).columns.lod) == 2
end
