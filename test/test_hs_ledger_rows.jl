# Tests for rows of docs/design/60-r-julia-api-parity-ledger.csv that no other test file names.
# Everything R said is a saved answer: the formula trees come from test/fixtures/r_oracle/formula_ast.json
# and the data_status counts below were printed by R at the commit named next to them. Nothing here runs R.
# A missing fixture is a failure, never a skip.
#
# Also checks the dispositions file against what the other tests compare, so a row cannot say "matches"
# while R's saved answers show only refusals, or the other way round.
using HSquared
using HSquared: HSFormulaError, HSquaredError
using Test
using JSON3

const LEDGER_ORACLE_DIR = joinpath(@__DIR__, "fixtures", "r_oracle")
const LEDGER_DISPOSITIONS = joinpath(@__DIR__, "..", "docs", "design", "60-r-julia-api-parity-dispositions.csv")

# ---- the formula markers ------------------------------------------------------------------------

# R's tree (from JSON) in the contract's normal form (the same reading as test_hs_formula.jl)
function ledger_r_node(n)
    haskey(n, :s) && return Symbol(n[:s])
    haskey(n, :i) && return parse(Int, n[:i])
    haskey(n, :n) && return n[:n] == "Inf" ? Inf : n[:n] == "NaN" ? NaN : parse(Float64, n[:n])
    haskey(n, :str) && return String(n[:str])
    haskey(n, :l) && return Bool(n[:l])
    haskey(n, :na) && return missing
    haskey(n, :null) && return nothing
    args = Any[haskey(a, :n) ? Expr(:kw, Symbol(a[:n]), ledger_r_node(a[:v])) : ledger_r_node(a[:v]) for a in n[:a]]
    Expr(:call, Symbol(n[:c]), args...)
end
ledger_nop(x) = x isa Expr ? (x.head === :call && x.args[1] === Symbol("(") ? ledger_nop(x.args[2]) :
                              Expr(x.head, (ledger_nop(a) for a in x.args)...)) : x
ledger_same_mod_parens(a, b) = HSquared._hs_same(ledger_nop(a), ledger_nop(b))
ledger_calls(x, name::Symbol) = x isa Expr && ((x.head === :call && x.args[1] === name) || any(a -> ledger_calls(a, name), x.args))

# R: these functions only mark a term inside a formula; R's own versions return NULL and do nothing
# else. The Julia versions refuse a direct call and say so, and `@hs` / `hs"..."` read the term
# exactly as R's parser does.
const LEDGER_MARKERS = (:common_env, :cytoplasmic, :dominance, :epistasis, :genomic, :imprinting, :maternal_env,
    :maternal_genetic, :paternal_env, :paternal_genetic, :permanent, :relmat, :single_step,
    :markers, :marker_scan, :qtl_scan)

@testset "formula markers are read as R reads them and refuse outside a formula" begin
    oracle = JSON3.read(read(joinpath(LEDGER_ORACLE_DIR, "formula_ast.json"), String))
    @test length(oracle[:r_commit]) == 40
    formulas = vcat(collect(oracle[:formulas]), collect(oracle[:stress]))
    for term in LEDGER_MARKERS
        @testset "$term" begin
            used = [f for f in formulas if ledger_calls(ledger_r_node(f[:tree]), term)]
            @test !isempty(used)                  # R's own formulas use it, so the check below is not empty
            n_text = n_macro = 0
            for f in used
                text = String(f[:source]); expected = ledger_r_node(f[:tree])
                got = HSquared._hs_root(HSquared.parse_r_formula(text))     # hs"..." reads R's text
                @test ledger_calls(got, term)
                @test HSquared._hs_same(got, expected)
                n_text += 1
                ex = try Meta.parse(text) catch e; e isa Meta.ParseError ? nothing : rethrow() end
                ex === nothing && continue
                via = try HSquared._hs_from_expr(ex) catch e; e isa HSFormulaError ? nothing : rethrow() end
                via === nothing && continue       # @hs refuses what it cannot read as R does; never a silent difference
                @test ledger_same_mod_parens(via, expected)
                n_macro += 1
            end
            @test n_text == length(used)
            @test n_macro >= 1                    # at least one of R's own formulas goes through @hs
            f = getfield(HSquared, term)
            err = try f(1); nothing catch e; e end
            @test err isa ArgumentError           # a direct call is refused with guidance, never a silent value
            @test occursin(string('`', term, "()`"), err.msg)
        end
    end
end

# ---- data_status ---------------------------------------------------------------------------------

# data_status(hs_data(phenotypes, pedigree = ped)) as printed by R at commit 0df2ffd119b555d40222745453450be42aea9948
# (the commit named in manifest.json). Each entry is (metric, count) in R's row order.
const LEDGER_R_DATA_STATUS = Dict(
    "ped_only" => (components = ["phenotypes", "pedigree"],
        id_overlap = [("phenotype_ids", 3), ("pedigree_ids", 5), ("genotype_ids", 0), ("expression_ids", 0), ("phenotypes_without_pedigree", 0), ("phenotypes_without_genotypes", 3), ("genotypes_without_phenotypes", 0), ("phenotypes_without_expression", 3), ("expression_without_phenotypes", 0)],
        pedigree_status = [("pedigree_rows", 5), ("pedigree_ids", 5), ("phenotype_ids_with_pedigree", 3), ("pedigree_only_ids", 2), ("founders", 2), ("nonfounders", 3), ("known_sire_links", 3), ("known_dam_links", 3), ("missing_known_parent_ids", 0), ("duplicate_pedigree_ids", 0), ("self_parent_rows", 0), ("same_known_parent_rows", 0)]),
    "parent_not_listed_repeated_records" => (components = ["phenotypes", "pedigree"],
        id_overlap = [("phenotype_ids", 4), ("pedigree_ids", 6), ("genotype_ids", 0), ("expression_ids", 0), ("phenotypes_without_pedigree", 0), ("phenotypes_without_genotypes", 4), ("genotypes_without_phenotypes", 0), ("phenotypes_without_expression", 4), ("expression_without_phenotypes", 0)],
        pedigree_status = [("pedigree_rows", 6), ("pedigree_ids", 6), ("phenotype_ids_with_pedigree", 4), ("pedigree_only_ids", 2), ("founders", 2), ("nonfounders", 4), ("known_sire_links", 4), ("known_dam_links", 4), ("missing_known_parent_ids", 1), ("duplicate_pedigree_ids", 0), ("self_parent_rows", 0), ("same_known_parent_rows", 0)]),
    "duplicate_pedigree_id" => (components = ["phenotypes", "pedigree"],
        id_overlap = [("phenotype_ids", 1), ("pedigree_ids", 3), ("genotype_ids", 0), ("expression_ids", 0), ("phenotypes_without_pedigree", 0), ("phenotypes_without_genotypes", 1), ("genotypes_without_phenotypes", 0), ("phenotypes_without_expression", 1), ("expression_without_phenotypes", 0)],
        pedigree_status = [("pedigree_rows", 4), ("pedigree_ids", 3), ("phenotype_ids_with_pedigree", 1), ("pedigree_only_ids", 2), ("founders", 2), ("nonfounders", 2), ("known_sire_links", 2), ("known_dam_links", 2), ("missing_known_parent_ids", 0), ("duplicate_pedigree_ids", 1), ("self_parent_rows", 0), ("same_known_parent_rows", 0)]),
    "self_parent" => (components = ["phenotypes", "pedigree"],
        id_overlap = [("phenotype_ids", 1), ("pedigree_ids", 3), ("genotype_ids", 0), ("expression_ids", 0), ("phenotypes_without_pedigree", 0), ("phenotypes_without_genotypes", 1), ("genotypes_without_phenotypes", 0), ("phenotypes_without_expression", 1), ("expression_without_phenotypes", 0)],
        pedigree_status = [("pedigree_rows", 3), ("pedigree_ids", 3), ("phenotype_ids_with_pedigree", 1), ("pedigree_only_ids", 2), ("founders", 1), ("nonfounders", 2), ("known_sire_links", 1), ("known_dam_links", 2), ("missing_known_parent_ids", 0), ("duplicate_pedigree_ids", 0), ("self_parent_rows", 2), ("same_known_parent_rows", 0)]),
    "no_pedigree" => (components = ["phenotypes"],
        id_overlap = [("phenotype_ids", 2), ("pedigree_ids", 0), ("genotype_ids", 0), ("expression_ids", 0), ("phenotypes_without_pedigree", 2), ("phenotypes_without_genotypes", 2), ("genotypes_without_phenotypes", 0), ("phenotypes_without_expression", 2), ("expression_without_phenotypes", 0)],
        pedigree_status = nothing),
)
const LEDGER_PED5 = (id = ["a", "b", "c", "d", "e"], sire = [missing, missing, "a", "a", "c"], dam = [missing, missing, "b", "b", "d"])
const LEDGER_DATA_STATUS_INPUTS = Dict(
    "ped_only" => ((id = ["c", "d", "e"], y = [1.5, 2.5, 3.5]), LEDGER_PED5),
    "parent_not_listed_repeated_records" => ((id = ["c", "d", "e", "f", "c"], y = [1.5, 2.5, 3.5, 4, 5.0]),
        (id = ["a", "b", "c", "d", "e", "f"], sire = [missing, missing, "a", "a", "c", "zz"], dam = [missing, missing, "b", "b", "d", "b"])),
    "duplicate_pedigree_id" => ((id = ["c"], y = [1.0]),
        (id = ["a", "b", "c", "c"], sire = [missing, missing, "a", "a"], dam = [missing, missing, "b", "b"])),
    "self_parent" => ((id = ["c"], y = [1.0]),
        (id = ["a", "b", "c"], sire = [missing, missing, "c"], dam = [missing, "b", "b"])),
    "no_pedigree" => ((id = ["c", "d"], y = [1.0, 2.0]), nothing),
)
ledger_rows(v) = v === nothing ? nothing : [(string(r.metric), Int(r.count)) for r in v]

@testset "data_status counts equal R's saved answers" begin
    @test sort(collect(keys(LEDGER_R_DATA_STATUS))) == sort(collect(keys(LEDGER_DATA_STATUS_INPUTS)))
    for name in sort(collect(keys(LEDGER_DATA_STATUS_INPUTS)))
        @testset "$name" begin
            phenotypes, ped = LEDGER_DATA_STATUS_INPUTS[name]
            want = LEDGER_R_DATA_STATUS[name]
            s = data_status(hs_data(phenotypes; pedigree = ped))
            @test collect(string.(s.components)) == want.components
            @test ledger_rows(s.id_overlap) == want.id_overlap
            @test ledger_rows(s.pedigree_status) == want.pedigree_status
        end
    end
    # R refuses a phenotype ID the pedigree lacks: "`phenotypes` contain ID not present in `pedigree`: x."
    # Julia refuses with the same words as an HSquaredError (every refusal of hs_data() is compared in
    # test_hs_data_print.jl against R's saved answers).
    err = try hs_data((id = ["c", "x"], y = [1.0, 2.0]); pedigree = LEDGER_PED5); nothing catch e; e end
    @test err isa Exception
    @test occursin("x", sprint(showerror, err))
    @test err isa HSquaredError
    @test err isa HSquaredError && err.message == "`phenotypes` contain ID not present in `pedigree`: x."
end

# ---- summary(fit) ----------------------------------------------------------------------------------

@testset "summary of a fit has R's fields (call is formula)" begin
    seen = Set{Tuple}()
    n = 0
    for f in readdir(joinpath(LEDGER_ORACLE_DIR, "fit"); join = true)
        endswith(f, ".json") || continue
        d = JSON3.read(read(f, String))
        haskey(d.answers, :functions) || continue      # the refused case has no functions
        s = get(d.answers.functions, :summary, nothing)
        s === nothing && continue
        push!(seen, Tuple(String.(s.names)))
        n += 1
    end
    @test n >= 30
    @test length(seen) == 1                       # R's summary has the same fields in every case
    r_names = only(seen)
    julia_names = String.(collect(propertynames(summary(HSquaredFit()))))
    # The one recorded difference: R keeps `call`; Julia has no call to keep, so the field is `formula`.
    @test replace(collect(r_names), "call" => "formula") == julia_names
end

# ---- the dispositions file -------------------------------------------------------------------------

# RFC 4180 reader: returns a vector of Dicts keyed by the header row
function ledger_read_csv(path)
    text = read(path, String)
    rows = Vector{Vector{String}}(); row = String[]; field = IOBuffer(); quoted = false
    i = firstindex(text)
    while i <= lastindex(text)
        c = text[i]
        if quoted
            if c == '"'
                j = nextind(text, i)
                if j <= lastindex(text) && text[j] == '"'; print(field, '"'); i = j
                else quoted = false end
            else
                print(field, c)
            end
        elseif c == '"'; quoted = true
        elseif c == ','; push!(row, String(take!(field)))
        elseif c == '\n'; push!(row, String(take!(field))); push!(rows, row); row = String[]
        elseif c != '\r'; print(field, c)
        end
        i = nextind(text, i)
    end
    isempty(row) && position(field) == 0 || (push!(row, String(take!(field))); push!(rows, row))
    header = rows[1]
    return [Dict(zip(header, r)) for r in rows[2:end]]
end

@testset "dispositions agree with R's saved answers" begin
    @test isfile(LEDGER_DISPOSITIONS)
    rows = ledger_read_csv(LEDGER_DISPOSITIONS)
    @test length(rows) >= 200
    tests_text = join((read(joinpath(@__DIR__, f), String) for f in readdir(@__DIR__) if endswith(f, ".jl")), "\n")

    # what R returned and refused, per extractor, over every case file of test_hs_results.jl
    values = Dict{String,Int}(); refusals = Dict{String,Int}()
    for f in readdir(LEDGER_ORACLE_DIR)
        startswith(f, "case_") || continue
        c = JSON3.read(read(joinpath(LEDGER_ORACLE_DIR, f), String))
        for (label, call) in pairs(c.calls)
            base = first(split(String(label), '('))
            d = hasproperty(call, :error) ? refusals : values
            d[base] = get(d, base, 0) + 1
        end
    end
    @test length(values) >= 50

    seen = Set{Tuple{String,String,String}}()
    for r in rows
        key = (r["r_name"], r["kind"], r["s3_class"])
        @test !(key in seen)                      # one answer per row
        push!(seen, key)
        d = r["disposition"]
        @test d in ("", "matches", "refuses_both", "exception")
        if d in ("matches", "refuses_both")
            @test !isempty(r["test_id"]) && occursin(r["test_id"], tests_text)
        else
            @test isempty(r["test_id"])           # an exception carries no test; a blank row is waiting for its builder
        end
        # An extractor compared on a fit: "matches" needs a value somewhere in R's answers, and
        # "refuses_both" needs R to have refused every time.
        name = r["r_name"]
        # (gwas_table and lod_scores refuse on a fit and answer on an hs_gwas scan: their generic is
        # compared in test_hs_gwas.jl, their fit methods here)
        generic_on_scan = r["kind"] == "extractor" && name in ("gwas_table", "lod_scores")
        compared = (r["kind"] == "extractor" || (r["kind"] == "method" && r["s3_class"] == "hsquared_fit")) &&
                   !generic_on_scan && !(name in ("gwas", "plot", "print", "summary", "autoplot")) &&
                   (haskey(values, name) || haskey(refusals, name))
        if compared && d == "matches"
            @test get(values, name, 0) > 0
        elseif compared && d == "refuses_both"
            @test get(values, name, 0) == 0 && get(refusals, name, 0) > 0
        end
    end
end
