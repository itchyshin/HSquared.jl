# Comparison helpers for test_hs_route.jl and test_hs_formula_targets.jl. The limits are set here.
using Test
using JSON3
using SparseArrays
using HSquared

const ROUTE_DIR = joinpath(@__DIR__, "fixtures", "r_oracle", "route")
# Targets whose fixture must exist. Add a name when its group of routes lands.
const ROUTE_FILES_ALL = ["fit_animal_model", "sparse_reml", "ai_reml", "fit", "repeatability", "two_effect", "multi_effect", "direct_maternal",
                     "genomic", "relmat", "precision", "single_step",
                     "henderson_mme", "metafounder", "single_step_construct", "metafounder_single_step", "snp_blup",
                     "multivariate", "multivariate_repeatability", "random_regression", "genetic_gllvm", "nongaussian"]

# limits (absolute for h2 / log-likelihood, relative otherwise)
# ROUTE_ONLY="multivariate,nongaussian" runs just those fixture files while you work.
const ROUTE_FILES = isempty(get(ENV, "ROUTE_ONLY", "")) ? ROUTE_FILES_ALL : String.(split(ENV["ROUTE_ONLY"], ","))

const TOL_H2 = 4e-6
const TOL_VC = 4e-6
const TOL_LOGLIK = 1e-6
const TOL_SE = 4e-6
# `se_method = "observed"` takes finite differences, so its standard errors carry rounding noise that depends on the
# processor. Measured on six OpenBLAS code paths (2026-12-22): up to 1.1e-5 for repeatability, below 6e-7 for every
# other target. Only repeatability gets the wider limit: elsewhere the two methods differ by as little as 3e-5.
const TOL_SE_FINITE_DIFFERENCE = 5e-5
const SE_LIMIT = Ref(TOL_SE)
const TOL_OTHER = 4e-6
const ROUTE_GAPS = Dict{String,Float64}()
const ROUTE_NOTES = String[]

struct RSymbol end

# ---- decode R's typed dump (tools/r_oracle/common.R: val_js) ------------------------------
function _num(v, type)
    v === nothing && return missing
    v isa AbstractString && return v == "NaN" ? NaN : v == "Inf" ? Inf : v == "-Inf" ? -Inf : v
    return type == "integer" ? Int(v) : Float64(v)
end
function _col(vals, type)
    out = type in ("double", "integer") ? [_num(v, type) for v in vals] :
          type == "character" ? [v === nothing ? missing : String(v) for v in vals] :
          [v === nothing ? missing : v for v in vals]
    return any(ismissing, out) ? out : identity.(out)
end
function dec(n; scalars = false)
    k = String(n.kind)
    if k == "null"
        return nothing
    elseif k == "vector"
        v = _col(n.values, String(n.type))
        return scalars && length(v) == 1 ? v[1] : v
    elseif k == "named_vector"
        return (names = String.(n.names), values = _col(n.values, String(n.type)))
    elseif k == "matrix"
        rows = [_col(r, "double") for r in n.rows]
        m = isempty(rows) ? zeros(n.nrow, n.ncol) : permutedims(reduce(hcat, rows))
        rn = haskey(n, :rownames) && n.rownames !== nothing ? String.(n.rownames) : nothing
        cn = haskey(n, :colnames) && n.colnames !== nothing ? String.(n.colnames) : nothing
        return (rn === nothing && cn === nothing) ? m : HSquared.HSMatrix(m, rn, cn)
    elseif k == "sparse"
        return sparse(Int.(n.i), Int.(n.j), Float64.(n.x), Int(n.nrow), Int(n.ncol))
    elseif k == "data.frame"
        return NamedTuple{Tuple(Symbol(String(c.name)) for c in n.columns)}(Tuple(_col(c.values, String(c.type)) for c in n.columns))
    elseif k == "list"
        els = [dec(e; scalars = scalars) for e in n.elements]
        return n.names === nothing ? els : NamedTuple{Tuple(Symbol.(String.(n.names)))}(Tuple(els))
    elseif k == "object"
        String(n.class[1]) == "name" && return RSymbol()   # a Julia Symbol that reached R
        error("unknown R object class $(n.class)")
    end
    error("unknown node kind $k")
end

# ---- comparison -----------------------------------------------------------------------------
function tol_for(path::String)
    occursin(r"heritability_se|variance_component_se|permanent_proportion_se|heritability_interval", path) && return SE_LIMIT[]
    occursin("plot_data", path) && return TOL_SE
    occursin("loglik", path) && return TOL_LOGLIK
    occursin("heritability.estimate", path) && return TOL_H2
    occursin("variance_components.estimate", path) && return TOL_VC
    return TOL_OTHER
end
_abs_path(p) = occursin("loglik", p) || occursin("heritability.estimate", p)

function cmp_num!(bad, gaps, path, a, b)
    (ismissing(a) || ismissing(b)) && (ismissing(a) && ismissing(b) || push!(bad, "$path: missing pattern $(a) vs $(b)"); return)
    if a isa AbstractFloat && b isa AbstractFloat && (isnan(a) || isnan(b))
        isnan(a) && isnan(b) || push!(bad, "$path: NaN pattern $a vs $b")
        return
    end
    a isa Integer && b isa Integer && (a == b || push!(bad, "$path: $a vs $b"); return)
    gap = _abs_path(path) ? abs(a - b) : abs(a - b) / max(1.0, abs(b))
    push!(gaps, gap)
    gap <= tol_for(path) || push!(bad, "$path: $a vs $b (gap $gap, limit $(tol_for(path)))")
end

# Compare Julia value `a` with the decoded R value `b`.
function cmp!(bad, gaps, path, a, b)
    if b === nothing
        a === nothing || push!(bad, "$path: expected NULL, got $(typeof(a))")
    elseif b isa NamedTuple && !(haskey(b, :names) && haskey(b, :values) && length(b) == 2)
        a isa NamedTuple || return push!(bad, "$path: expected a table/list, got $(typeof(a))")
        keys(a) == keys(b) || return push!(bad, "$path: keys/order $(collect(keys(a))) vs $(collect(keys(b)))")
        for k in keys(b)
            cmp!(bad, gaps, "$path.$k", getfield(a, k), getfield(b, k))
        end
    elseif b isa NamedTuple     # named vector
        a isa NamedTuple && haskey(a, :names) || return push!(bad, "$path: expected a named vector")
        (a.names === nothing ? String[] : a.names) == b.names || push!(bad, "$path: names $(a.names) vs $(b.names)")
        cmp!(bad, gaps, path, a.values, b.values)
    elseif b isa AbstractMatrix
        a isa AbstractMatrix || return push!(bad, "$path: expected a matrix, got $(typeof(a))")
        size(a) == size(b) || return push!(bad, "$path: dim $(size(a)) vs $(size(b))")
        rn = b isa HSquared.HSMatrix ? b.rownames : nothing
        cn = b isa HSquared.HSMatrix ? b.colnames : nothing
        arn = a isa HSquared.HSMatrix ? a.rownames : nothing
        acn = a isa HSquared.HSMatrix ? a.colnames : nothing
        (arn == rn && acn == cn) || push!(bad, "$path: dimnames $((arn, acn)) vs $((rn, cn))")
        for i in eachindex(b)
            cmp_num!(bad, gaps, path, a[i], b[i])
        end
    elseif b isa RSymbol
        a isa Symbol || push!(bad, "$path: expected a Symbol, got $(typeof(a))")
    elseif b isa AbstractVector
        av = a isa AbstractVector ? a : [a]
        length(av) == length(b) || return push!(bad, "$path: length $(length(av)) vs $(length(b))")
        for i in eachindex(b)
            x, y = av[i], b[i]
            if y isa AbstractString || ismissing(y) && x isa AbstractString
                same = x === y || (!ismissing(x) && !ismissing(y) && String(x) == y)
                # These two hash the raw bytes of K and of its inverse. The last bit of both depends on the OpenBLAS build and
                # the processor, so the digests need not match on another machine. Digests of the inputs (IDs, markers) must.
                if !same && endswith(path, r"(kernel|precision)_fingerprint") && !ismissing(x) && !ismissing(y) &&
                   occursin(r"^[0-9a-f]{64}$", String(x)) && occursin(r"^[0-9a-f]{64}$", y)
                    push!(ROUTE_NOTES, "$path: byte digest of a computed matrix differs from the saved one (another OpenBLAS build or processor)")
                    same = true
                end
                same || push!(bad, "$path[$i]: $x vs $y")
            elseif y isa Bool
                x === y || push!(bad, "$path[$i]: $x vs $y")
            else
                x isa Symbol ? push!(bad, "$path[$i]: Symbol where R has a number") : cmp_num!(bad, gaps, path, x, y)
            end
        end
    else
        push!(bad, "$path: unhandled R value $(typeof(b))")
    end
end

function compare_result(julia_result, r_node)
    bad = String[]; gaps = Float64[]
    cmp!(bad, gaps, "result", julia_result, dec(r_node))
    return bad, gaps
end

# What fit_payload needs from R's inputs.
function route_inputs(case, payloads)
    payload = dec(payloads[Symbol(case.payload_ref)]; scalars = true)
    ctl = case.control
    ecv(v) = v isa JSON3.Object && haskey(v, :kind) ? dec(v) : v isa JSON3.Object ? NamedTuple{Tuple(keys(v))}(Tuple(ecv(x) for x in values(v))) : v isa JSON3.Array ? collect(v) : v
    ec = haskey(ctl, :engine_control) ? Dict(Symbol(k) => ecv(v) for (k, v) in pairs(ctl.engine_control)) : Dict{Symbol,Any}()
    return payload, NamedTuple(ec), String(get(ctl, :engine, "julia")), Symbol(get(ctl, :se_method, "ai"))
end

# The model summary resolve_target reads, for the animal-model cases.
# Stand-in for the parser: read the random terms off the formula text.
function animal_summary(case)
    f = String(case.formula)
    random = [:animal]
    for (pat, nm) in (r"permanent\(" => :permanent, r"common_env\(" => :common_env, r"maternal_genetic\(" => :maternal_genetic,
                      r"genomic\(" => :genomic, r"single_step\(" => :single_step, r"relmat\(" => :relmat, r"precision\(" => :precision,
                      r"metafounder\(" => :metafounder)
        occursin(pat, f) && push!(random, nm)
    end
    occursin(r"\+\s*\(1 \|", f) && push!(random, :iid_effects)
    return (random = random, multivariate = occursin("cbind(", f) && String(get(case, :family, "gaussian")) == "gaussian", random_regression = occursin("rr(", f),
            family = String(get(case, :family, "gaussian")), reml = case.REML === true,
            formula = String(case.formula), data_name = "ds\$data")
end

function run_route(case, payloads)
    payload, ec, engine, se = route_inputs(case, payloads)
    control = (engine = engine, engine_control = ec, se_method = se)
    pre = HSquared.spec_checks(payload, control)           # R's checks before it dispatches
    target = HSquared.resolve_target(animal_summary(case), control)
    out = HSquared.fit_payload(payload, target; engine_control = ec,
                               se_method = se)
    return target, merge(out, (warnings = vcat(pre, out.warnings),)), payload
end

_msg(e) = e isa ErrorException ? e.msg : hasproperty(e, :message) ? e.message : sprint(showerror, e)
_cls(e) = hasproperty(e, :class) ? e.class : Symbol(first(split(_msg(e), ": ")))

function check_case(label, case, payloads, answer; fault = nothing)
    bad = String[]; gaps = Float64[]
    r_ok = String(answer.outcome) == "fit"
    out = nothing; err = nothing
    try
        _, out, _ = run_route(case, payloads)
    catch e
        err = e
    end
    if !r_ok
        err === nothing && return (["$label: R refused, Julia fitted"], gaps)
        # JuliaCall adds "Error happens in Julia." and a Julia stack trace; only the engine's own text is compared.
        r_msg = replace(String(answer.error.message), r"^Error happens in Julia\.\n" => "")
        r_msg = String(first(split(r_msg, "\nStacktrace:")))
        occursin(r_msg, _msg(err)) || endswith(_msg(err), r_msg) || push!(bad, "$label: refusal text\n  Julia: $(_msg(err))\n  R:     $r_msg")
        r_cls = Symbol.(String.(answer.error.class))
        _cls(err) in r_cls || push!(bad, "$label: refusal class $(_cls(err)) not in $r_cls")
        return bad, gaps
    end
    err === nothing || return (["$label: Julia threw: $(_msg(err))"], gaps)
    fault === nothing || (out = fault(out))
    finite_difference = get(case.control, :se_method, "ai") == "observed" && get(case, :target, "") == "repeatability"
    SE_LIMIT[] = finite_difference ? TOL_SE_FINITE_DIFFERENCE : TOL_SE
    b, g = try compare_result(out.result, answer.result) finally SE_LIMIT[] = TOL_SE end
    append!(bad, ["$label: $x" for x in b]); append!(gaps, g)
    # spec and warnings
    sb = String[]; cmp!(sb, Float64[], "spec", out.spec, dec(answer.spec))
    append!(bad, ["$label: $x" for x in sb])
    out.warnings == String.(collect(answer.warnings)) || push!(bad, "$label: warnings differ\n  Julia: $(out.warnings)\n  R:     $(collect(answer.warnings))")
    return bad, gaps
end
