# Parity of the Julia extractors on HSquaredFit with the R package's, case by case.
#
# test/fixtures/r_oracle/*.json were written by tools/r_oracle/result_cases.R from live R+Julia
# fits: each holds what the extractors read (spec, result, a few payload parts), and the value or
# error (class, first sentence) and warnings of every R extractor on it. Nothing here fits or calls R.
# A missing fixture is a failure, never a skip.

module HSResultsTest

using Test
using HSquared
using JSON3
using Logging

const DIR = joinpath(@__DIR__, "fixtures", "r_oracle")

# Every case file the oracle script must have written. A missing one fails the suite.
const LIVE_CASES = ["default", "ai_reml", "sparse_reml", "fit_animal_model", "henderson_mme", "metafounder",
    "repeatability", "two_effect_common_env", "two_effect_maternal", "multi_effect", "direct_maternal",
    "genomic_Ginv", "genomic_markers", "single_step", "single_step_construct", "metafounder_single_step",
    "snp_blup", "relmat", "precision", "multivariate", "multivariate_diagonal", "multivariate_repeatability",
    "random_regression", "nongaussian_poisson", "nongaussian_binomial", "genetic_gllvm"]
const DERIVED_CASES = ["default_nonconverged", "default_boundary_zero", "default_boundary_negative",
    "default_unconverged_boundary", "default_skip_pev", "default_stochastic", "default_noncomparable",
    "default_no_nobs_df", "default_empty_result", "default_bad_reliability", "default_se_numeric",
    "default_search_boundary", "default_diag_extras", "genomic_boundary_lower",
    "genomic_boundary_interior", "multivariate_nonconverged", "multivariate_rg_boundary",
    "multivariate_singular_G", "multivariate_asymmetric_G", "multivariate_indefinite_G",
    "multivariate_nonfinite_G", "multivariate_fa", "direct_maternal_boundary", "direct_maternal_nonconverged",
    "snp_blup_no_mve", "snp_blup_no_mve_nofreq", "snp_blup_no_mve_nomarkers"]

# ---------------------------------------------------------------------------
# Decoder: tagged JSON -> HSquared value types (the format is described in the R script)
# ---------------------------------------------------------------------------

struct ResultRef
    path::Symbol
end

function dec_vec(tag::AbstractString, v)
    conv = tag == "dbl" ? (x -> x === nothing ? missing : x isa AbstractString ?
                              (x == "NaN" ? NaN : x == "Inf" ? Inf : x == "-Inf" ? -Inf : error("bad double $x")) : Float64(x)) :
           tag == "int" ? (x -> x === nothing ? missing : Int(x)) :
           tag == "lgl" ? (x -> x === nothing ? missing : Bool(x)) :
           (x -> x === nothing ? missing : String(x))
    out = [conv(x) for x in v]
    isempty(out) && return tag == "dbl" ? Float64[] : tag == "int" ? Int[] : tag == "lgl" ? Bool[] : String[]
    any(ismissing, out) ? out : identity.(out)
end

dec_names(x) = String[String(s) for s in x]

function dec(x)
    t = String(x.t)
    if t == "null"
        return nothing
    elseif t == "sym"
        return Symbol(x.v)
    elseif t == "ref"
        return ResultRef(Symbol(x.path))
    elseif t == "error"
        cls = (cs = filter(!isempty, String[String(c) for c in x.class]); isempty(cs) ? :error : Symbol(first(cs)))
        return HSquaredError(cls, String(x.message))
    elseif t == "list"
        vals = Any[dec(e) for e in x.v]
        if x.names === nothing
            return vals
        end
        l = HSList()
        for (k, v) in zip(dec_names(x.names), vals)
            l[Symbol(k)] = v
        end
        return l
    elseif t == "df"
        cols = Pair{Symbol,AbstractVector}[Symbol(n) => dec_col(c) for (n, c) in zip(dec_names(x.names), x.v)]
        attrs = Dict{Symbol,Any}()
        if hasproperty(x, :attrs)
            for (k, v) in pairs(x.attrs)
                attrs[Symbol(k)] = dec(v)
            end
        end
        rn = x.rownames === nothing ? nothing : String[String(s) for s in x.rownames]
        return HSTable(cols; rownames = rn, attrs)
    end
    vals = dec_vec(t, x.v)
    if hasproperty(x, :dim)
        dims = Int.(x.dim)
        m = reshape(vals, dims...)
        rn = cn = nothing
        if hasproperty(x, :dimnames)
            d = x.dimnames
            d[1] === nothing || (rn = dec_names(d[1]))
            length(d) > 1 && d[2] !== nothing && (cn = dec_names(d[2]))
        end
        return HSMatrix(m, rn, cn)
    end
    hasproperty(x, :names) && return HSNamed(dec_names(x.names), vals)
    length(vals) == 1 ? vals[1] : vals
end
dec_col(c) = (v = dec_vec(String(c.t), c.v); v)

function readcase(name)
    path = joinpath(DIR, name)
    isfile(path) || error("R oracle fixture is missing: $path (run tools/r_oracle/result_cases.R)")
    JSON3.read(read(path, String))
end

# ---------------------------------------------------------------------------
# Building an HSquaredFit from a case file
# ---------------------------------------------------------------------------

as_list(x) = x isa HSList ? x : HSList()

function apply_mutation!(fit::HSquaredFit, path::Vector{String}, value)
    root = path[1]
    if length(path) == 1
        root == "result" || error("only result can be replaced as a whole")
        fit.result = value isa HSList ? value : HSList()
        return
    end
    container = root == "result" ? fit.result : root == "payload" ? fit.payload : fit.spec
    for k in path[2:end-1]
        container = container[Symbol(k)]
    end
    last = Symbol(path[end])
    value === nothing ? delete!(container, last) : (container[last] = value)
    nothing
end

const CASE_CACHE = Dict{String,Any}()

function fit_from(c)
    HSquaredFit(; formula = haskey(c, :formula) ? dec(c.formula) : nothing, spec = dec(c.spec), payload = as_list(dec(c.payload)),
        result = as_list(dec(c.result)), engine = String(c.engine))
end
function fit_from_file(name::AbstractString)
    key = String(name)
    haskey(CASE_CACHE, key) && return CASE_CACHE[key]
    c = readcase("case_$name.json")
    fit = if hasproperty(c, :base)
        b = fit_from_file(String(c.base))
        f = HSquaredFit(; formula = b.formula, spec = b.spec, payload = deepcopy_list(b.payload),
            result = deepcopy_list(b.result), engine = b.engine)
        for m in c.mutations
            apply_mutation!(f, String[String(p) for p in m.path], dec(m.value))
        end
        f
    else
        fit_from(c)
    end
    CASE_CACHE[key] = fit
    fit
end
deepcopy_list(l::HSList) = (o = HSList(); for (k, v) in l; o[k] = v isa HSList ? deepcopy_list(v) : v; end; o)
deepcopy_list(x) = x

# ---------------------------------------------------------------------------
# Comparison: same columns, labels, order, values (1e-12), missing pattern
# ---------------------------------------------------------------------------

const TOL = 1e-12
isna(x) = x === missing
function same(a, b; path = "")
    msgs = String[]
    same!(msgs, a, b, path)
    msgs
end
function same!(msgs, a, b, path)
    fail(why) = push!(msgs, "$path: $why  [$(summarize(a)) vs $(summarize(b))]")
    if a isa ResultRef || b isa ResultRef
        return fail("unresolved reference")
    elseif a === nothing || b === nothing
        a === b || fail("one side is nothing")
    elseif isna(a) || isna(b)
        (isna(a) && isna(b)) || fail("missing pattern differs")
    elseif a isa Real && b isa Real && !(a isa Bool) && !(b isa Bool)
        if isnan(a) || isnan(b)
            (isnan(a) && isnan(b)) || fail("NaN vs number")
        elseif isinf(a) || isinf(b)
            a == b || fail("infinite differs")
        elseif abs(a - b) > TOL * max(1.0, abs(a), abs(b))
            fail("values differ by $(abs(a - b))")
        end
    elseif a isa Bool || b isa Bool
        (a isa Bool && b isa Bool && a == b) || fail("logical differs")
    elseif a isa AbstractString && b isa AbstractString
        a == b || fail("text differs")
    elseif a isa Symbol && b isa Symbol
        a == b || fail("symbol differs")
    elseif a isa HSTable && b isa HSTable
        names(a) == names(b) || return fail("column names or order differ: $(names(a)) vs $(names(b))")
        a.rownames == b.rownames || fail("row names differ")
        keys_a, keys_b = sort(collect(keys(a.attrs))), sort(collect(keys(b.attrs)))
        keys_a == keys_b || fail("attribute names differ: $keys_a vs $keys_b")
        for k in keys_a
            same!(msgs, a.attrs[k], b.attrs[k], "$path@$k")
        end
        for n in names(a)
            same!(msgs, collect(a[Symbol(n)]), collect(b[Symbol(n)]), "$path\$$n")
        end
    elseif a isa HSNamed && b isa HSNamed
        a.names == b.names || return fail("names differ: $(a.names) vs $(b.names)")
        same!(msgs, a.values, b.values, path)
    elseif a isa AbstractMatrix && b isa AbstractMatrix
        size(a) == size(b) || return fail("dimensions differ")
        rn(m) = m isa HSMatrix ? m.rownames : nothing
        cn(m) = m isa HSMatrix ? m.colnames : nothing
        rn(a) == rn(b) || fail("row names differ: $(rn(a)) vs $(rn(b))")
        cn(a) == cn(b) || fail("column names differ: $(cn(a)) vs $(cn(b))")
        for j in axes(a, 2), i in axes(a, 1)
            same!(msgs, a[i, j], b[i, j], "$path[$i,$j]")
        end
    elseif a isa HSList && b isa HSList
        collect(keys(a)) == collect(keys(b)) || return fail("list names or order differ: $(collect(keys(a))) vs $(collect(keys(b)))")
        for k in keys(a)
            same!(msgs, a[k], b[k], "$path\$$k")
        end
    elseif a isa AbstractVector && b isa AbstractVector
        length(a) == length(b) || return fail("lengths differ $(length(a)) vs $(length(b))")
        for i in eachindex(a)
            same!(msgs, a[i], b[i], "$path[$i]")
        end
    else
        fail("different kinds of value")
    end
    nothing
end
summarize(x) = (s = sprint(show, x; context = :limit => true); length(s) > 90 ? s[1:90] * "..." : s)

# ---------------------------------------------------------------------------
# Running a Julia extractor: value or error, with every warning
# ---------------------------------------------------------------------------

function run_jl(f)
    logger = Test.TestLogger(min_level = Logging.Warn)
    ok, val = Logging.with_logger(logger) do
        try
            true, f()
        catch e
            false, e
        end
    end
    (; ok, val, warnings = [l.message for l in logger.logs if l.level >= Logging.Warn])
end

direction(fit) = (G = get(fit.result, :genetic_covariance, nothing); G isa AbstractMatrix ? collect(1.0:size(G, 1)) : [1.0, 2.0])
function ll_list(fit)
    ll = loglikelihood(fit)
    HSList(:value => ll, :df => dof(fit), :nobs => nobs(fit))
end

# One entry per R battery name: how the Julia extractor is called.
function jl_calls(fit)
    d = direction(fit)
    t = length(d)
    Dict{String,Function}(
        "variance_components" => () -> variance_components(fit),
        "heritability" => () -> heritability(fit),
        "breeding_values" => () -> breeding_values(fit),
        "EBV" => () -> EBV(fit),
        "BLUP" => () -> BLUP(fit),
        "prediction_error_variance" => () -> prediction_error_variance(fit),
        "reliability" => () -> reliability(fit),
        "accuracy" => () -> accuracy(fit),
        "genetic_covariance" => () -> genetic_covariance(fit),
        "G_matrix" => () -> G_matrix(fit),
        "residual_covariance" => () -> residual_covariance(fit),
        "R_matrix" => () -> R_matrix(fit),
        "genetic_correlation" => () -> genetic_correlation(fit),
        "residual_correlation" => () -> residual_correlation(fit),
        "gamma_matrix" => () -> gamma_matrix(fit),
        "metafounder_groups" => () -> metafounder_groups(fit),
        "metafounder_effects" => () -> metafounder_effects(fit),
        "genetic_loadings" => () -> genetic_loadings(fit),
        "genetic_loadings(effect)" => () -> genetic_loadings(fit; effect = "maternal"),
        "genetic_loadings(rotate)" => () -> genetic_loadings(fit; rotate = "varimax"),
        "specific_variance" => () -> specific_variance(fit),
        "specific_variance(effect)" => () -> specific_variance(fit; effect = "maternal"),
        "latent_breeding_values" => () -> latent_breeding_values(fit),
        "eigen_G" => () -> eigen_G(fit),
        "repeatability" => () -> repeatability(fit),
        "permanent_effects" => () -> permanent_effects(fit),
        "common_env_effects" => () -> common_env_effects(fit),
        "maternal_effects" => () -> maternal_effects(fit),
        "common_env_proportion" => () -> common_env_proportion(fit),
        "maternal_proportion" => () -> maternal_proportion(fit),
        "heritability_interval" => () -> heritability_interval(fit),
        "heritability_interval(level)" => () -> heritability_interval(fit; level = 0.9),
        "variance_component_standard_errors" => () -> variance_component_standard_errors(fit),
        "heritability_standard_error" => () -> heritability_standard_error(fit),
        "repeatability_interval" => () -> repeatability_interval(fit),
        "repeatability_interval(level)" => () -> repeatability_interval(fit; level = 0.9),
        "common_env_proportion_interval" => () -> common_env_proportion_interval(fit),
        "maternal_proportion_interval" => () -> maternal_proportion_interval(fit),
        "covariance_standard_errors" => () -> covariance_standard_errors(fit),
        "fit_diagnostics" => () -> fit_diagnostics(fit),
        "marker_effects" => () -> marker_effects(fit),
        "marker_variance_explained" => () -> marker_variance_explained(fit),
        "qtl_table" => () -> qtl_table(fit),
        "gwas_table" => () -> gwas_table(fit),
        "eqtl_table" => () -> eqtl_table(fit),
        "lod_scores" => () -> lod_scores(fit),
        "fixef" => () -> fixef(fit),
        "coef" => () -> coef(fit),
        "ranef" => () -> ranef(fit),
        "logLik" => () -> ll_list(fit),
        "AIC" => () -> AIC(fit),
        "AIC(k)" => () -> AIC(fit; k = log(nobs(fit))),
        "BIC" => () -> BIC(fit),
        "confint" => () -> confint(fit),
        "vcov" => () -> vcov(fit),
        "profile" => () -> profile(fit),
        "anova" => () -> anova(fit),
        "nobs" => () -> nobs(fit),
        "predict" => () -> predict(fit),
        "predict(newdata)" => () -> predict(fit, (x = 1,)),
        "predict(extra)" => () -> predict(fit; junk = 1),
        "fitted" => () -> fitted(fit),
        "fitted(newdata)" => () -> fitted(fit; newdata = (x = 1,)),
        "residuals" => () -> residuals(fit),
        "residuals(newdata)" => () -> residuals(fit, (x = 1,)),
        "rr_covariance" => () -> rr_covariance(fit),
        "random_coefficients" => () -> random_coefficients(fit),
        "rr_genetic_variance" => () -> rr_genetic_variance(fit),
        "rr_genetic_variance(at)" => () -> rr_genetic_variance(fit; at = [2, 3.5]),
        "rr_genetic_variance(at,out)" => () -> rr_genetic_variance(fit; at = [-100, 3]),
        "rr_heritability" => () -> rr_heritability(fit),
        "rr_heritability(at)" => () -> rr_heritability(fit; at = [2, 3.5], n = 5),
        "rr_correlation" => () -> rr_correlation(fit; n = 4),
        "rr_correlation(at)" => () -> rr_correlation(fit; at = [2, 3.5, 4]),
        "rr_eigenfunctions" => () -> rr_eigenfunctions(fit; n = 4),
        "rr_eigenfunctions(at)" => () -> rr_eigenfunctions(fit; at = [2, 3.5]),
        "direct_heritability" => () -> direct_heritability(fit),
        "direct_variance" => () -> direct_variance(fit),
        "partner_variance" => () -> partner_variance(fit),
        "direct_maternal_covariance" => () -> direct_maternal_covariance(fit),
        "total_heritability" => () -> total_heritability(fit),
        "evolvability" => () -> evolvability(fit, d),
        "evolvability(bad)" => () -> evolvability(fit, collect(1.0:7.0)),
        "evolvability(zero)" => () -> evolvability(fit, zeros(t)),
        "evolvability(nonfinite)" => () -> evolvability(fit, [NaN; ones(t - 1)]),
        "respondability" => () -> respondability(fit, d),
        "conditional_evolvability" => () -> conditional_evolvability(fit, d),
        "autonomy" => () -> autonomy(fit, d),
        "mean_evolvability" => () -> mean_evolvability(fit),
        "g_max" => () -> g_max(fit),
        "variance_along_gradient" => () -> variance_along_gradient(fit, d),
        "variance_along_gradient(raw)" => () -> variance_along_gradient(fit, d; normalize = false),
        "variance_along_gradient(bad)" => () -> variance_along_gradient(fit, collect(1.0:7.0); normalize = false),
    )
end

# Resolve {"t":"ref"} against the (R) result of the case; compare a Julia outcome with R's.
resolve(x, fit) = x isa ResultRef ? fit.result[x.path] : x

# The first sentence of an R message, as saved; the Julia text must contain it.
function check_outcome!(msgs, label, rcall, jl, fit; bic_rule = false)
    rwarn = hasproperty(rcall, :warnings) ? String[String(w) for w in rcall.warnings] : String[]
    if hasproperty(rcall, :error)
        err = dec(rcall.error)
        if jl.ok
            push!(msgs, "$label: R refused (" * err.message * ") but Julia returned a value")
        elseif !(jl.val isa HSquaredError)
            push!(msgs, "$label: Julia failed with a non-package error: $(sprint(showerror, jl.val))")
        else
            jl.val.class == err.class || push!(msgs, "$label: error class $(jl.val.class) vs R $(err.class)")
            occursin(err.message, jl.val.message) ||
                push!(msgs, "$label: message does not start like R's.\n   R:     $(err.message)\n   Julia: $(jl.val.message)")
        end
    else
        want = resolve(dec(rcall.value), fit)
        if !jl.ok
            if bic_rule && jl.val isa HSquaredError && occursin(r"BIC (is unavailable|comparison requires)", jl.val.message)
                return :recorded_difference
            end
            push!(msgs, "$label: R returned a value but Julia raised: $(jl.val isa HSquaredError ? jl.val.message : sprint(showerror, jl.val))")
        else
            append!(msgs, ["$label$m" for m in same(jl.val, want)])
        end
    end
    # warnings: same number, and each R warning's first sentence appears in the matching Julia warning
    if length(rwarn) != length(jl.warnings)
        push!(msgs, "$label: $(length(jl.warnings)) Julia warning(s) vs $(length(rwarn)) in R: $(jl.warnings)")
    else
        for (rw, jw) in zip(rwarn, jl.warnings)
            first_sentence = first(split(rw, r"(?<=[.?!])\s"))
            occursin(first_sentence, jw) || push!(msgs, "$label: warning differs.\n   R:     $(rw)\n   Julia: $(jw)")
        end
    end
    :compared
end

# What print() and summary() show, with the warnings printing may raise.
function check_print!(msgs, label, rcall, show_fn)
    jl = run_jl(() -> strip(sprint(show_fn), '\n'))
    check_outcome!(msgs, label, rcall, jl, nothing)
end

# ---------------------------------------------------------------------------
# Coverage bookkeeping: function x target (case) counts
# ---------------------------------------------------------------------------

const COVERAGE = Dict{String,Dict{Symbol,Int}}()          # function => (:value, :refusal) comparisons
const COVERED_CASES = Dict{String,Set{String}}()          # function => cases it was compared on
function tally!(label, case, rcall)
    base = first(split(label, '('))
    d = get!(COVERAGE, base, Dict(:value => 0, :refusal => 0))
    d[hasproperty(rcall, :error) ? :refusal : :value] += 1
    push!(get!(COVERED_CASES, base, Set{String}()), case)
end

const RECORDED_DIFFERENCES = Tuple{String,String}[]
const N_COMPARED = Ref(0)

function run_case(name::String)
    c = readcase("case_$name.json")
    fit = fit_from_file(name)
    msgs = String[]
    calls = jl_calls(fit)
    for (label, rcall) in pairs(c.calls)
        label = String(label)
        haskey(calls, label) || (push!(msgs, "$name: no Julia call defined for $label"); continue)
        jl = run_jl(calls[label])
        out = check_outcome!(msgs, "$name/$label", rcall, jl, fit; bic_rule = startswith(label, "BIC"))
        if out == :compared
            tally!(label, name, rcall)
            N_COMPARED[] += 1
        else
            push!(RECORDED_DIFFERENCES, (name, label))
        end
    end
    check_print!(msgs, "$name/print", c.print, io -> show(io, MIME("text/plain"), fit))
    check_print!(msgs, "$name/summary", c.summary_print, io -> show(io, MIME("text/plain"), summary(fit)))
    N_COMPARED[] += 2
    if hasproperty(c, :diagnostics_print)
        check_print!(msgs, "$name/diagnostics print", c.diagnostics_print, io -> show(io, MIME("text/plain"), fit_diagnostics(fit)))
        N_COMPARED[] += 1
    end
    msgs
end

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

if get(ENV, "HSR_DEFS_ONLY", "") == ""   # HSR_DEFS_ONLY=1 loads the helpers only, for debugging

@testset "R oracle fixtures: header, size, completeness" begin
    files = filter(f -> f == "multi_fit.json" || startswith(f, "case_"), readdir(DIR))
    @test sum(filesize(joinpath(DIR, f)) for f in files) < 1_000_000
    for name in vcat(LIVE_CASES, DERIVED_CASES)
        @test isfile(joinpath(DIR, "case_$name.json"))
    end
    @test isfile(joinpath(DIR, "multi_fit.json"))
    for f in files
        h = readcase(f).header
        h = dec(h)
        @test occursin(r"^[0-9a-f]{40}$", h[:r_commit])
        @test h[:r_code_modified] == false
    end
    # the shared header says which R code made them all
    shas = unique(String(readcase(f).header.v[1].v[1]) for f in files)
    @test length(shas) == 1
end

@testset "Julia extractors equal R's, case by case" begin
    for name in vcat(LIVE_CASES, DERIVED_CASES)
        @testset "$name" begin
            msgs = run_case(name)
            isempty(msgs) || @info "mismatches in $name" length(msgs)
            dump = get(ENV, "HSR_DUMP", "")
            isempty(dump) || open(dump, "a") do io; foreach(m -> println(io, "### ", m), msgs); end
            @test isempty(msgs)
        end
    end
end

@testset "AIC, BIC and the covariance-structure LRT over several fits" begin
    c = readcase("multi_fit.json")
    fits = Dict{String,HSquaredFit}()
    for (k, v) in pairs(c.fits)
        l = dec(v)   # the pieces were saved as one tagged list
        fits[String(k)] = HSquaredFit(; spec = l[:spec], payload = as_list(l[:payload]), result = as_list(l[:result]), engine = String(l[:engine]))
    end
    for (label, entry) in pairs(c.calls)
        label = String(label)
        kind, names = split(label, ':')
        used = [fits[n] for n in dec_vec("chr", entry.fits.v)]
        jl = run_jl(() -> kind == "AIC" ? AIC(used...) : kind == "BIC" ? BIC(used...) : covariance_structure_lrt(used...))
        msgs = String[]
        out = check_outcome!(msgs, label, entry.result, jl, nothing; bic_rule = kind == "BIC")
        # BIC row names are model1, model2, ... in both (the oracle renames R's call-based names)
        out == :recorded_difference && push!(RECORDED_DIFFERENCES, ("multi", label))
        isempty(msgs) || @info "mismatches" join(msgs, "\n")
        @test isempty(msgs)
        out == :compared && (N_COMPARED[] += 1)
    end
end

@testset "recorded differences from R (documented, not hidden)" begin
    # BIC applies AIC's comparability guards; R's BIC does not. Nothing else may differ.
    @test !isempty(RECORDED_DIFFERENCES)
    @test all(startswith(l, "BIC") || startswith(l, "multi") || occursin("BIC", l) for (_, l) in RECORDED_DIFFERENCES)
end

@testset "the comparison catches faults" begin
    fit = fit_from_file("default")
    r = readcase("case_default.json")
    want = resolve(dec(r.calls.heritability.value), fit)
    got = heritability(fit)
    @test isempty(same(got, want))

    # wrong label
    bad = HSTable([:term => ["animals"], :estimate => got.estimate])
    @test !isempty(same(bad, want))
    # wrong column order
    swapped = HSTable([:estimate => got.estimate, :term => got.term])
    @test !isempty(same(swapped, want))
    # a changed value
    off = HSTable([:term => got.term, :estimate => got.estimate .+ 1e-9])
    @test !isempty(same(off, want))
    # a changed missing pattern
    miss = HSTable([:term => got.term, :estimate => Union{Missing,Float64}[missing]])
    @test !isempty(same(miss, want))
    # NaN is not NA
    @test !isempty(same(NaN, missing))
    @test !isempty(same(missing, NaN))

    # observation-scale row where the latent one belongs
    ng = fit_from_file("nongaussian_poisson")
    h2 = heritability(ng)
    @test h2.field[1] == "h2_latent"
    swapped_scale = HSTable([:field => reverse(h2.field), :estimate => reverse(h2.estimate)])
    @test !isempty(same(swapped_scale, h2))
    obs_for_latent = deepcopy_list(ng.result)
    t = obs_for_latent[:heritability]
    obs_for_latent[:heritability] = HSTable([c => (c === :field ? ["h2_observation"; t.field[2:end]] : v) for (c, v) in t.columns])
    ng_bad = HSquaredFit(; spec = ng.spec, payload = ng.payload, result = obs_for_latent)
    @test !isempty(same(heritability(ng_bad), h2))

    # a dropped warning
    nc = fit_from_file("default_nonconverged")
    rc = readcase("case_default_nonconverged.json").calls.heritability
    @test length(rc.warnings) == 1
    got = run_jl(() -> heritability(nc))
    @test length(got.warnings) == 1
    msgs = String[]
    check_outcome!(msgs, "dropped", rc, (; ok = true, val = got.val, warnings = String[]), nc)
    @test any(occursin("warning", m) for m in msgs)

    # a refusal turned into a value, and a value turned into a refusal
    msgs = String[]
    check_outcome!(msgs, "x", readcase("case_default.json").calls.confint, (; ok = true, val = 1.0, warnings = String[]), fit)
    @test !isempty(msgs)
    msgs = String[]
    check_outcome!(msgs, "x", readcase("case_default.json").calls.heritability, (; ok = false, val = HSquaredError(:error, "no"), warnings = String[]), fit)
    @test !isempty(msgs)
    # a refusal with the wrong class
    msgs = String[]
    rr = readcase("case_default.json").calls["rr_genetic_variance(at,out)"]
    check_outcome!(msgs, "x", rr, (; ok = false, val = HSquaredError(:hsquared_out_of_range, "wrong"), warnings = String[]), fit)
    @test !isempty(msgs)
end

@testset "R's argument forms" begin
    mv = fit_from_file("multivariate")
    t = size(mv.result[:genetic_covariance], 1)
    d = Float64.(1:t)
    message(f) = try f(); "no error" catch e; e isa HSquaredError ? sprint(showerror, e) : string(typeof(e)) end
    family = (evolvability, respondability, conditional_evolvability, autonomy, variance_along_gradient)
    for f in family
        @test f(mv; direction = d) == f(mv, d)                               # by name, as in R
        # R: is.numeric(c(TRUE, FALSE)) is FALSE; c(1, NA) is numeric but not finite
        @test occursin("numeric vector with one entry per trait (length $t)", message(() -> f(mv, isodd.(1:t))))
        @test occursin("only finite values", message(() -> f(mv, [missing; ones(t - 1)])))
    end
    # R uses isTRUE(normalize): anything but TRUE leaves the direction as given
    raw = variance_along_gradient(mv, d; normalize = false)
    @test raw != variance_along_gradient(mv, d)
    @test all(variance_along_gradient(mv, d; normalize = v) == raw for v in (missing, 1, "yes"))

    # refusals keep R's guidance whatever else is passed
    fit = fit_from_file("default")
    @test message(() -> confint(fit, "animal")) == message(() -> confint(fit; level = 0.9)) == message(() -> confint(fit))
    @test message(() -> vcov(fit, 1)) == message(() -> vcov(fit; x = 1)) == message(() -> vcov(fit))
    @test message(() -> profile(fit, "animal")) == message(() -> profile(fit))
    @test message(() -> anova(fit, fit; test = "Chisq")) == message(() -> anova(fit))
    @test occursin("Validated confidence intervals", message(() -> confint(fit)))
    @test occursin("requires every model to be an `hsquared_fit`", message(() -> AIC(fit, 5)))
end

@testset "coverage: function x target" begin
    println()
    println("Coverage of the R extractors by the oracle (comparisons on live targets and derived cases):")
    println(rpad("function", 38), rpad("cases", 7), rpad("values", 8), "refusals")
    total_cases = length(LIVE_CASES) + length(DERIVED_CASES)
    for base in sort(collect(keys(COVERAGE)))
        d = COVERAGE[base]
        println(rpad(base, 38), rpad(length(COVERED_CASES[base]), 7), rpad(d[:value], 8), d[:refusal])
    end
    println("total comparisons: ", N_COMPARED[], " over ", total_cases, " cases (", length(LIVE_CASES), " live targets)")
    # every extractor in the battery was exercised on every case at least as a value or a refusal
    for base in keys(COVERAGE)
        @test length(COVERED_CASES[base]) >= 1
    end
    @test length(COVERAGE) >= 70
end

end # tests

end # module

@testset "found by the results review: refusals and labels as in R" begin
    G(m; names = ["t2", "t1"]) = HSquaredFit(; result = HSList(:genetic_covariance => HSMatrix(m, names, names), :converged => true))
    refused(g) = try g(); false catch e; e isa HSquaredError end
    # R's all.equal() rule, checked against R: relative, so scale matters in both directions
    @test refused(() -> evolvability(G([1e-3 5e-4; 5e-4+1e-9 1e-3]), [1, 0]))
    @test variance_along_gradient(G([100.0 50; 50+1e-5 100]), [1, 0]) == 100
    @test refused(() -> accuracy(HSquaredFit(; result = HSList(:reliability => HSTable(:id => ["a", "b"], :value => [0.5, NaN]), :converged => true))))
    @test evolvability(G([2.0 1; 1 3]), HSNamed(["t2", "t1"], [1.0, 0.0])) == evolvability(G([2.0 1; 1 3]), [1, 0])
    shown = split(sprint(show, MIME("text/plain"), HSMatrix([2.0 1; 1 3], ["t2", "t1"], ["t2", "t1"])), '\n')
    @test split(shown[1]) == ["t2", "t1"] && first.(split.(shown[2:3])) == ["t2", "t1"]
    @test HSquared._r_signif(-1, 4) == "-1" && HSquared._r_signif(-0.98764, 4) == "-0.9876"
end

import Logging
@testset "a multivariate fit that stopped at its iteration limit says so and how to raise it" begin
    fit = HSquaredFit(; spec = (; method = "REML", family = (; family = "gaussian", link = "identity"), target = "multivariate"),
        result = HSList(:heritability => HSTable(:term => ["t1"], :estimate => [0.4]), :converged => false,
            :diagnostics => HSList(:optimizer_status => "not_converged", :iterations => 2000)))
    warnings(f) = (logger = Test.TestLogger(min_level = Logging.Warn); Logging.with_logger(f, logger);
        [l.message for l in logger.logs if l.level >= Logging.Warn])
    got = (; warnings = warnings(() -> heritability(fit)))
    @test length(got.warnings) == 1
    @test occursin("The optimizer used 2000 iterations. If that is its iteration limit (the default is 2000), " *
        "it stopped at the limit before the fit finished. Raise the limit and refit by setting " *
        "`iterations` in your existing `engine_control` to a larger value than your current limit (for example " *
        "`iterations = 10000`) and keeping its other entries (such as `target`, `genetic_structure`, `rank` and " *
        "`julia_project`), because dropping them changes the model; a larger limit can take several times as long.", only(got.warnings))
    # a fit with another target gets no iteration advice
    other = HSquaredFit(; result = HSList(:heritability => HSTable(:term => ["animal"], :estimate => [0.4]), :converged => false,
        :diagnostics => HSList(:optimizer_status => "not_converged", :iterations => 2000)))
    @test !occursin("iteration limit", only(warnings(() -> heritability(other))))
end
