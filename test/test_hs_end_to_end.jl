# From R formula text and raw data to every result, against the saved R answers.
# R calls the same engine, so agreement checks the user layer, not the statistics.
using HSquared, Test
isdefined(@__MODULE__, :r_oracle_load) || include(joinpath(@__DIR__, "r_oracle_utils.jl"))

module HSEndToEnd
using HSquared, JSON3
import ..r_oracle_path

na(x) = x === nothing ? missing : x isa AbstractString && x in ("NaN", "Inf", "-Inf") ? parse(Float64, x) : x

function column(c)
    c.type == "factor" && return HSquared.HSFactor(Union{Missing,String}[na(v) for v in c.values]; levels = collect(String, c.levels), ordered = "ordered" in get(c, :class, ()))
    v = map(na, collect(c.values))
    c.type == "double" && return any(ismissing, v) ? Union{Missing,Float64}[ismissing(x) ? x : Float64(x) for x in v] : Float64.(v)
    return any(ismissing, v) ? Vector{Union{Missing,mapreduce(typeof, promote_type, skipmissing(v); init = Union{})}}(v) : identity.(v)
end
table(t) = (; (Symbol(c.name) => column(c) for c in t.columns)...)

# Differences between a Julia value and R's typed description, as text.
function differences(value, want, path, rtol)
    want isa JSON3.Object || return compare(value isa AbstractVector ? value : [value],
        want isa AbstractVector ? want : [want], path, rtol)
    out = String[]
    kind = String(want.kind)
    if kind == "data.frame"
        value isa HSTable || return ["$path: expected a table, got $(typeof(value))"]
        names = [String(c.name) for c in want.columns]
        have = [String(first(c)) for c in getfield(value, :columns)]
        have == names || return ["$path: columns $have, R has $names"]
        for (c, r) in zip(getfield(value, :columns), want.columns)
            append!(out, compare(collect(last(c)), r.values, "$path\$$(r.name)", rtol))
        end
    elseif kind == "named_vector"
        value isa HSNamed || return ["$path: expected a named vector, got $(typeof(value))"]
        value.names == collect(String, want.names) || push!(out, "$path: names $(value.names), R has $(want.names)")
        append!(out, compare(value.values, want.values, path, rtol))
    elseif kind == "matrix"
        value isa AbstractMatrix || return ["$path: expected a matrix, got $(typeof(value))"]
        size(value) == (want.nrow, want.ncol) || return ["$path: size $(size(value)), R has $((want.nrow, want.ncol))"]
        for (side, r) in ((:rownames, get(want, :rownames, nothing)), (:colnames, get(want, :colnames, nothing)))
            have = value isa HSMatrix ? getfield(value, side) : nothing
            have == (r === nothing ? nothing : collect(String, r)) || push!(out, "$path: $side $have, R has $r")
        end
        for i in 1:want.nrow
            append!(out, compare(collect(value[i, :]), want.rows[i] isa AbstractVector ? want.rows[i] : [want.rows[i]], "$path[$i,]", rtol))
        end
    elseif kind == "vector"
        append!(out, compare(value isa AbstractVector ? value : [value], want.values, path, rtol))
    elseif kind == "list"
        have = String.(collect(keys(value)))
        have == collect(String, want.names) || return ["$path: fields $have, R has $(want.names)"]
        for (k, r) in zip(keys(value), want.elements)
            append!(out, differences(value[k], r, "$path\$$k", rtol))
        end
    elseif kind == "object"
        haskey(want, :names) && value isa AbstractDict && (String.(collect(keys(value))) == collect(String, want.names) ||
            push!(out, "$path: fields differ"))
    end
    return out
end

# Tables that mix text and numbers hold numbers as text. A gradient size of 4.1e-14 against 4.3e-14 is rounding.
function both_rounding(h, w)
    a, b = tryparse(Float64, string(h)), tryparse(Float64, string(w))
    return a !== nothing && b !== nothing && 0 < abs(a) < 1e-10 && 0 < abs(b) < 1e-10
end

function compare(have, want, path, rtol)
    length(have) == length(want) || return ["$path: length $(length(have)), R has $(length(want))"]
    for (i, (h, w0)) in enumerate(zip(have, want))
        w = na(w0)
        h === nothing && (h = missing)
        ok = ismissing(w) || ismissing(h) ? ismissing(w) && ismissing(h) :
            w isa Bool || h isa Bool ? w == h :
            w isa Number && h isa Number ? (isnan(w) && isnan(h)) || isapprox(h, w; rtol, atol = rtol) :
            string(h) == string(w) || both_rounding(h, w)
        ok || return ["$path[$i]: $h, R has $w"]
    end
    return String[]
end

const DATA = Dict{String,Any}()
data(ref) = get!(() -> JSON3.read(read(r_oracle_path("fit", "_data", ref * ".json"), String)), DATA, ref)

function fit(inputs)
    d = data(String(inputs.data_ref))
    ped = table(d.pedigree)
    formula = HSquared.parse_r_formula(String(inputs.formula))
    lookup = Dict{Any,Function}(:ped => () -> ped)
    formula = HSFormula(formula.lhs, formula.rhs, formula.source, lookup)
    c = inputs.control
    plain(x::JSON3.Object) = (; (Symbol(k) => plain(v) for (k, v) in x)...)
    # R writes an empty list as []; the project path is saved as a placeholder
    plain(x) = x isa AbstractVector && isempty(x) ? (;) : x == "<HSquared.jl>" ? pkgdir(HSquared) : x
    control = hs_control(; (Symbol(k) => plain(v) for (k, v) in c)...)
    return hsquared(formula, table(d.data); family = Symbol(inputs.family), REML = inputs.REML, control)
end
end

# Plots need a drawing package and are checked with the plotting extension.
const HS_E2E_ELSEWHERE = ("autoplot", "plot", "print", "summary")

@testset "R formula to results: $(case)" for case in
        [String(e.name) for e in r_oracle_manifest().files if String(e.kind) == "fit"]
    want = r_oracle_load("fit", case)
    a = want.answers
    if a.fit_outcome == "refused"
        err = try HSEndToEnd.fit(want.inputs); nothing catch e; e end
        @test err isa HSquaredError
        @test String(err.class) in a.error.class
        @test err.message == HSquared._julia_text(String(a.error.message))
        continue
    end
    fit = @test_logs min_level = Base.CoreLogging.Error HSEndToEnd.fit(want.inputs)
    problems = String[]
    have = String.(collect(keys(fit.result)))
    have == collect(String, a.names_result) || push!(problems, "result keys $have, R has $(a.names_result)")
    for (k, w) in pairs(a.result_entries)
        haskey(fit.result, k) && append!(problems, HSEndToEnd.differences(fit.result[k], w, "result\$$k", 4e-6))
    end
    fit.warnings == HSquared._julia_text.(collect(String, a.warnings)) || push!(problems, "warnings $(fit.warnings), R gave $(a.warnings)")
    missing_functions = String[]
    for (name, w) in pairs(a.functions)
        String(name) in HS_E2E_ELSEWHERE && continue
        if !isdefined(HSquared, name)
            push!(missing_functions, String(name)); continue
        end
        got = Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do   # warning text: test_hs_results.jl
            try (value = getfield(HSquared, name)(fit),) catch e; e end
        end
        if name === :BIC && a.functions.AIC.outcome == "error"
            # Recorded difference: R's BIC() answers where its own AIC() refuses the fit; here both refuse.
            got isa HSquaredError || push!(problems, "BIC(): returned a value although AIC() is refused")
            continue
        end
        if w.outcome == "error"
            # R refused these two fits over a reliability of -2.2e-16. On another processor it is zero or above, and
            # then both packages answer. The reliabilities themselves are compared above.
            rounding = name === :accuracy && !(got isa Exception) && occursin("near_zero_genetic", case) &&
                occursin("Reliability values must be between 0 and 1", w.error.message) && all(<(1e-6), got.value.value)
            got isa Exception || rounding || push!(problems, "$name(): returned a value, R stops")
            got isa Union{MethodError,UndefVarError,KeyError} && push!(problems, "$name(): $(typeof(got)) instead of R's message")
        elseif got isa Exception
            push!(problems, "$name(): $(first(sprint(showerror, got), 160))")
        else
            append!(problems, HSEndToEnd.differences(got.value, w.value, "$name()", 4e-6))
        end
    end
    isempty(problems) || println(case, "\n  ", join(problems, "\n  "))
    isempty(missing_functions) || println(case, " not in Julia yet: ", join(missing_functions, ", "))
    @test isempty(problems)
    @test isempty(missing_functions)
end

@testset "the comparison catches deliberate faults" begin
    want = r_oracle_load("fit", "ai_reml_interior")
    entries = want.answers.result_entries
    check(fit, key) = HSEndToEnd.differences(fit.result[key], entries[key], String(key), 4e-6)
    fit = HSEndToEnd.fit(want.inputs)
    @test isempty(check(fit, :variance_components))

    column(t, k) = last(only(filter(c -> first(c) == k, getfield(t, :columns))))
    column(fit.result[:variance_components], :estimate)[1] *= 1 + 1e-4
    @test !isempty(check(fit, :variance_components))
    column(fit.result[:heritability_interval], :lower)[1] = 0
    @test !isempty(check(fit, :heritability_interval))
    reverse!(column(fit.result[:breeding_values], :id))
    @test !isempty(check(fit, :breeding_values))

    # The other standard-error method, and a shuffled response, must not pass as R's answer.
    d = HSEndToEnd.data("sim200")
    ped, dat = HSEndToEnd.table(d.pedigree), HSEndToEnd.table(d.data)
    formula = @hs(y ~ sex + age + animal(1 | id, pedigree = ped))
    observed = hsquared(formula, dat; control = hs_control(se_method = "observed"))
    @test !isempty(check(observed, :variance_component_se))
    shuffled = hsquared(formula, merge(dat, (y = circshift(dat.y, 1),)))
    @test !isempty(check(shuffled, :variance_components))
    releveled = hsquared(formula, merge(dat, (sex = HSquared.HSFactor(String.(string.(dat.sex)); levels = ["m", "f"]),)))
    @test !isempty(check(releveled, :fixed_effects))
end

@testset "gwas() on a fit made from a formula" begin
    d = HSEndToEnd.data("sim200")
    ped, dat = HSEndToEnd.table(d.pedigree), HSEndToEnd.table(d.data)
    fit = hsquared(@hs(y ~ sex + age + animal(1 | id, pedigree = ped)), dat)
    ids = fit.payload.ids
    M = Float64[(i^2 * (j + 3) + 5i * j + i ÷ 7) % 11 % 3 for i in eachindex(ids), j in 1:4]
    scan = gwas(fit, M; rownames = ids)
    # sim200's animals are related, so the permutation test is refused (it needs an intercept-only fit).
    intercept = hsquared(@hs(y ~ animal(1 | id, pedigree = ped)), dat)
    refused = try
        gwas(intercept, M; rownames = ids, method = "single", genome_wide = true, n_permutations = 9)
    catch e
        e
    end
    @test refused isa HSquaredError && occursin("needs one record per animal and unrelated animals", refused.message)
    # Unrelated animals with one record each: REML cannot separate the two variances, so a default
    # fit is refused as not converged; with supplied variances the permutation test runs.
    n = 30
    uped = (id = ["u$i" for i in 1:n], sire = fill(missing, n), dam = fill(missing, n))
    udat = (id = uped.id, y = Float64[(7i^2 + 3i) % 23 / 5 for i in 1:n])
    U = Float64[(i^2 * (j + 3) + 5i * j) % 11 % 3 for i in 1:n, j in 1:4]
    genome_wide(f) = gwas(f, U; rownames = uped.id, method = "single", genome_wide = true, n_permutations = 9)
    unidentified = try
        genome_wide(hsquared(@hs(y ~ animal(1 | id, pedigree = uped)), udat))
    catch e
        e
    end
    @test unidentified isa HSquaredError && occursin("did not converge", unidentified.message)
    supplied = hsquared(@hs(y ~ animal(1 | id, pedigree = uped)), udat;
        control = hs_control(engine_control = (target = "henderson_mme",
            variance_components = (sigma_a2 = 0.5, sigma_e2 = 0.5))))
    @test length(genome_wide(supplied).columns.genome_wide_p) == 4
    # Row order must not matter: rows are matched to the pedigree by name.
    @test gwas(fit, M[end:-1:1, :]; rownames = reverse(ids)).columns == scan.columns
    @test gwas(fit, HSMatrix(M; rownames = ids)).columns == scan.columns
    vc = fit.result[:variance_components]
    estimate = last(only(filter(c -> first(c) == :estimate, getfield(vc, :columns))))
    marked = [findfirst(>(0), row) for row in eachrow(fit.payload.Z)]
    direct = HSquared.mixed_model_marker_scan(fit.payload.y, fit.payload.X, fit.payload.Z,
        HSquared.pedigree_inverse(HSquared.normalize_pedigree(ped.id, ped.sire, ped.dam)), M[marked, :], estimate[1], estimate[2])
    @test length(first(values(scan.columns))) == 4
    @test any(c -> c isa AbstractVector{<:Real} && c ≈ direct.effects, values(scan.columns))
end

@testset "text factor levels are in R's order" begin
    levels = String.(JSON3.read(read(r_oracle_path("collation", "levels.json"), String)).levels)
    @test length(levels) >= 400
    @test HSquared.HSFactor(reverse(levels)).levels == levels
    @test sort(levels) != levels          # plain character order is a different answer
    @test HSquared.HSFactor(["b", "A", "a", "B"]).levels == ["a", "A", "b", "B"]
end
