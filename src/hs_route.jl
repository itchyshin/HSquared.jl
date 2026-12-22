# Routing: the Julia equivalent of R's fit dispatch (R/hsquared.R, R/julia-bridge.R).
#
#   resolve_target(spec_summary, control) -> Symbol
#   fit_payload(payload, target; engine_control, se_method) -> (native, result, spec, warnings)
#
# Each route calls the same engine function, with the same start values, iteration caps and
# SE calls, as R's `hs_fit_julia_*_payload`, and returns the list R puts in `fit$result`:
# tables are NamedTuples of column vectors (R's NA is `missing`, NaN stays NaN), named
# vectors are `(names = ..., values = ...)`. No estimator is added or changed here.

# ---- errors, control keys --------------------------------------------------------------

# R's condition class travels with the message. HSquaredError (src/hs_fit.jl) is used when
# it is loaded; before that an ErrorException carries "class: message".
function _route_error(class::Symbol, msg::AbstractString)
    isdefined(@__MODULE__, :HSquaredError) && throw(getfield(@__MODULE__, :HSquaredError)(class, String(msg)))
    throw(ErrorException(string(class, ": ", msg)))
end
_unsupported(msg...) = _route_error(:hsquared_unsupported_syntax, string(msg...))
_plain_error(msg...) = _route_error(:error, string(msg...))

# R's `hs_julia_fit`: any engine error becomes an `hsquared_julia_error`, with a hint line.
function _julia_fit(f, hint = nothing)
    try
        return f()
    catch err
        msg = sprint(showerror, err)
        hint !== nothing && !isempty(hint) && (msg = string(msg, "\n", hint))
        _route_error(:hsquared_julia_error, msg)
    end
end
const _DENSE_ROUTE_HINT = "raise max_dense_cells in engine_control or use a sparse route"
const _DENSE_SCALE_HINT = "this route is dense and validation-scale (n <= ~1000); reduce the problem size or use a sparse target"

# Keys each target honours besides `target` and `julia_project` (R: hs_engine_control_honoured_keys).
const _HONOURED_KEYS = Dict{Symbol,Vector{Symbol}}(
    :fit_animal_model => [:initial, :max_dense_cells, :skip_pev_reliability],
    :henderson_mme => [:variance_components],
    :metafounder => [:variance_components],
    :sparse_reml => [:initial, :iterations, :skip_pev_reliability],
    :ai_reml => [:initial, :iterations, :em_warmup, :skip_pev_reliability],
    :repeatability => [:initial, :iterations, :max_dense_cells, :scale_method],
    :two_effect => [:initial, :iterations],
    :multi_effect => [:initial, :iterations, :scale_method],
    :direct_maternal => [:initial, :iterations],
    :genomic => [:initial, :iterations],
    :single_step => [:initial, :iterations],
    :single_step_construct => [:initial, :iterations],
    :metafounder_single_step => [:initial, :iterations],
    :snp_blup => [:variance_components],
    :relmat => [:initial, :iterations],
    :precision => [:initial, :iterations],
    :genetic_gllvm => [:iterations, :genetic_structure, :rank, :experimental_gllvm],
    :multivariate => [:initial, :iterations, :genetic_structure, :rank, :max_dense_cells],
    :multivariate_repeatability => [:initial, :iterations, :max_dense_cells],
    :random_regression => [:iterations],
    :nongaussian => [:marginal, :iterations, :initial, :restart_check],
)
const _ROUTE_TARGETS = [:fit_animal_model, :henderson_mme, :metafounder, :sparse_reml, :ai_reml,
    :repeatability, :two_effect, :multi_effect, :genomic, :single_step, :single_step_construct,
    :metafounder_single_step, :snp_blup, :relmat, :precision, :multivariate,
    :multivariate_repeatability, :random_regression, :nongaussian, :genetic_gllvm, :direct_maternal]
_known_control_names() = sort!(String.(unique(vcat(collect(values(_HONOURED_KEYS))..., [:target, :julia_project]))))

# An `engine_control` as a Dict{Symbol,Any}, with R's `hs_control()` checks: unknown names error.
function _control_dict(ec)
    d = Dict{Symbol,Any}()
    ec === nothing && return d
    for (k, v) in pairs(ec)
        d[Symbol(k)] = v
    end
    known = Symbol.(_known_control_names())
    unknown = sort!(String.(setdiff(collect(keys(d)), known)))
    if !isempty(unknown)
        many = length(unknown) > 1
        _plain_error("`engine_control` name", many ? "s " : " ", join(string.("`", unknown, "`"), ", "),
            many ? " are" : " is", " not recognised. A typo would fall back to the default and be ",
            "ignored. Recognised names are ", join(string.("`", _known_control_names(), "`"), ", "), ".")
    end
    haskey(d, :max_dense_cells) && _validate_max_dense_cells(d[:max_dense_cells])
    return d
end

# R: hs_engine_control_forwarding -- a key the target does not honour is an error naming it.
function _check_honoured(ec::Dict{Symbol,Any}, target::Symbol)
    honoured = _HONOURED_KEYS[target]
    unsupported = sort!(String.(setdiff(collect(keys(ec)), vcat(honoured, [:target, :julia_project]))))
    isempty(unsupported) && return
    many = length(unsupported) > 1
    _unsupported("`engine_control` key", many ? "s " : " ", join(string.("`", unsupported, "`"), ", "),
        many ? " are" : " is", " not honoured by `target = \"", target, "\"`. ",
        "Supported keys (besides `target`/`julia_project`): ",
        isempty(honoured) ? "(none)" : join(string.("`", honoured, "`"), ", "), ".")
end

_ctl(ec, name, default) = haskey(ec, name) ? ec[name] : default

# ---- R's validators -------------------------------------------------------------------

function _validate_initial_variances(initial)
    names_ = initial === nothing ? Symbol[] : Symbol.(collect(keys(initial)))
    (:sigma_a2 in names_ && :sigma_e2 in names_) || _plain_error("`initial` must include `sigma_a2` and `sigma_e2`.")
    a, e = Float64(initial[:sigma_a2]), Float64(initial[:sigma_e2])
    (isfinite(a) && isfinite(e) && a > 0 && e > 0) || _plain_error("`initial` variance values must be positive and finite.")
    return (sigma_a2 = a, sigma_e2 = e)
end

function _validate_skip_pev(x)
    x isa Bool || _plain_error("`engine_control\$skip_pev_reliability` must be a single TRUE/FALSE value.")
    return x
end

function _validate_iterations(x)
    ok = x isa Real && !(x isa Bool) && isfinite(x) && x > 0 && x <= typemax(Int32) && x == floor(x)
    ok || _plain_error("`iterations` must be a single positive integer.")
    return Int(x)
end

function _validate_em_warmup(x)
    ok = x isa Real && !(x isa Bool) && isfinite(x) && x >= 0 && x <= typemax(Int32) && x == floor(x)
    ok || _plain_error("`em_warmup` must be a single non-negative integer.")
    return Int(x)
end

function _validate_max_dense_cells(x)
    v = x isa Real && !(x isa Bool) ? Float64(x) : NaN
    (isfinite(v) && v == floor(v) && v > 0) ||
        _plain_error("`engine_control\$max_dense_cells` must be a single positive integer.")
    return v
end

function _validate_se_method(se_method)
    s = Symbol(se_method)
    s in (:ai, :observed) || _plain_error("`se_method` must be one of \"ai\", \"observed\".")
    return s
end

# ---- payload access ---------------------------------------------------------------------

_pget(p, k::Symbol) = p isa AbstractDict ? p[k] : getproperty(p, k)
_phas(p, k::Symbol) = p isa AbstractDict ? haskey(p, k) : hasproperty(p, k)
_parent_for_julia(x) = [(ismissing(v) || v === nothing || v == "") ? "0" : string(v) for v in x]
_fixed_names(payload) = String.(_pget(_pget(payload, :metadata), :fixed_colnames))
_sparse(Z) = Z isa SparseMatrixCSC ? Z : sparse(Z)

# The pedigree numerator inverse and diag(A) = 1 + F that R builds on every pedigree route.
function _pedigree_parts(payload)
    pd = _pget(payload, :pedigree)
    ped = normalize_pedigree(String.(_pget(pd, :id)), _parent_for_julia(_pget(pd, :sire)), _parent_for_julia(_pget(pd, :dam)))
    return ped, pedigree_inverse(ped), 1 .+ inbreeding_coefficients(ped)
end

# ---- result building (R: hs_normalize_julia_result and friends) ----------------------------

_table(pairs...) = NamedTuple(pairs)
_route_named(names_, values_) = (names = String.(names_), values = Float64.(values_))
_id_values(x) = (id = String.(x.ids), value = Float64.(x.values))
_hasprop(x, k) = x isa NamedTuple ? haskey(x, k) : hasproperty(x, k)

function _normalize_interval(hi)
    se = _hasprop(hi, :se) ? Float64(hi.se) : missing
    return (estimate = [Float64(hi.heritability)], lower = [Float64(hi.lower)], upper = [Float64(hi.upper)],
            level = [Float64(hi.level)], se = Union{Missing,Float64}[se], method = [string(hi.method)])
end

_normalize_vc_se(s) = (component = ["animal", "residual"], se = [Float64(s.sigma_a2), Float64(s.sigma_e2)])

function _normalize_vc_plot_data(pd)
    term = string.(pd.term)
    est = Float64.(pd.estimate)
    length(term) == length(est) || return nothing
    n = length(term)
    out = (term = term, estimate = est)
    for k in (:lo, :hi)
        _hasprop(pd, k) && length(getfield(pd, k)) == n && (out = merge(out, NamedTuple{(k,)}((Float64.(getfield(pd, k)),))))
    end
    _hasprop(pd, :panel) && length(pd.panel) == n && (out = merge(out, (panel = string.(pd.panel),)))
    _hasprop(pd, :interval_status) && (out = merge(out, (interval_status = string(pd.interval_status),)))
    _hasprop(pd, :interval_method) && (out = merge(out, (interval_method = string(pd.interval_method),)))
    return out
end

function _normalize_bv_plot_data(pd)
    id = string.(pd.id)
    value = Float64.(pd.value)
    length(id) == length(value) || return nothing
    n = length(id)
    out = (id = id, value = value)
    if _hasprop(pd, :trait) && length(pd.trait) == n
        tr = string.(pd.trait)
        u = unique(tr)
        (length(u) == 1 && u[1] in ("1", "trait_1")) || (out = merge(out, (trait = tr,)))
    end
    _hasprop(pd, :pev) && length(pd.pev) == n && (out = merge(out, (pev = Float64.(pd.pev),)))
    _hasprop(pd, :pev_scale) && (out = merge(out, (pev_scale = string(pd.pev_scale),)))
    return out
end

# R: hs_normalize_julia_result. `raw` is the engine's result_payload (plus merged slots).
function _normalize_result(raw::NamedTuple, payload)
    fixed = Float64.(raw.fixed_effects)
    fnames = _fixed_names(payload)
    fixed_nv = length(fixed) == length(fnames) ? _route_named(fnames, fixed) : (names = nothing, values = fixed)
    r = (
        variance_components = (component = ["animal", "residual"],
                               estimate = [Float64(raw.variance_components.sigma_a2), Float64(raw.variance_components.sigma_e2)]),
        heritability = (term = ["animal"], estimate = [Float64(raw.heritability)]),
        breeding_values = (id = String.(raw.breeding_values.ids), value = Float64.(raw.breeding_values.values)),
        fixed_effects = fixed_nv,
        random_effects = (animal = (id = String.(raw.random_effects.animal.ids), value = Float64.(raw.random_effects.animal.values)),),
        loglik = Float64(raw.loglik),
        df = Int(raw.df),
        nobs = Int(raw.nobs),
        predictions = NamedTuple{(Symbol(".fitted"),)}((Float64.(raw.predictions),)),
        diagnostics = raw.diagnostics,
        converged = raw.converged === true,
    )
    _hasprop(raw, :prediction_error_variance) && (r = merge(r, (prediction_error_variance = _id_values(raw.prediction_error_variance),)))
    _hasprop(raw, :reliability) && (r = merge(r, (reliability = _id_values(raw.reliability),)))
    _hasprop(raw, :heritability_interval) && (r = merge(r, (heritability_interval = _normalize_interval(raw.heritability_interval),)))
    _hasprop(raw, :variance_component_se) && (r = merge(r, (variance_component_se = _normalize_vc_se(raw.variance_component_se),)))
    _hasprop(raw, :heritability_se) && (r = merge(r, (heritability_se = Float64(raw.heritability_se),)))
    if _hasprop(raw, :variance_components_plot_data)
        pd = _normalize_vc_plot_data(raw.variance_components_plot_data)
        pd === nothing || (r = merge(r, (variance_components_plot_data = pd,)))
    end
    if _hasprop(raw, :breeding_values_plot_data)
        pd = _normalize_bv_plot_data(raw.breeding_values_plot_data)
        pd === nothing || (r = merge(r, (breeding_values_plot_data = pd,)))
    end
    return r
end

# Engine post-fit calls run inside a `try` (R: hsq_bridge_errors): a failure is recorded under
# the engine function's name, the slot stays absent, and one warning lists what failed.
struct _BridgeErrors
    errors::Dict{String,String}
end
_BridgeErrors() = _BridgeErrors(Dict{String,String}())
function _guard(f, be::_BridgeErrors, name::AbstractString)
    try
        return f()
    catch err
        be.errors[String(name)] = sprint(showerror, err)
        return nothing
    end
end
function _bridge_warnings(be::_BridgeErrors)
    isempty(be.errors) && return String[]
    keys_ = sort!(collect(keys(be.errors)))
    n = length(keys_)
    lines = [string("  - ", k, "(): ", first(be.errors[k], 200)) for k in keys_]
    return [string("The fit succeeded, but ", n, " post-fit ", n == 1 ? "quantity" : "quantities",
        " could not be computed and ", n == 1 ? "is" : "are", " absent from the fit. The engine threw:\n",
        join(lines, "\n"), "\nFull messages: attr(fit, \"bridge_errors\").")]
end

_with(nt::NamedTuple, k::Symbol, v) = merge(nt, NamedTuple{(k,)}((v,)))

# Engine SE / interval slots merged into the result payload (R: hs_julia_merge_inference_slots).
function _merge_inference(raw::NamedTuple, fit, se_method::Symbol, be::_BridgeErrors)
    ikw = (information = se_method,)
    hi = _guard(() -> heritability_interval(fit; ikw...), be, "heritability_interval")
    hi === nothing || (raw = _with(raw, :heritability_interval, hi))
    vcse = _guard(() -> variance_component_standard_errors(fit; ikw...), be, "variance_component_standard_errors")
    vcse === nothing || (raw = _with(raw, :variance_component_se, vcse))
    h2se = _guard(() -> heritability_standard_error(fit; ikw...), be, "heritability_standard_error")
    h2se === nothing || (raw = _with(raw, :heritability_se, h2se))
    return raw
end

# Plot data (R: hs_julia_attach_standard_plot_data); it takes no `information`, so it is :ai.
function _attach_plot_data(raw::NamedTuple, fit, be::_BridgeErrors; breeding_values::Bool = true)
    vcpd = _guard(() -> variance_components_plot_data(fit), be, "variance_components_plot_data")
    vcpd === nothing || (raw = _with(raw, :variance_components_plot_data, vcpd))
    if breeding_values
        bvpd = _guard(() -> breeding_values_plot_data(fit), be, "breeding_values_plot_data")
        bvpd === nothing || (raw = _with(raw, :breeding_values_plot_data, bvpd))
    end
    return raw
end

# R: hs_stamp_se_method -- recorded only when the result carries SEs or an interval.
function _stamp_se_method(result::NamedTuple, se_method::Symbol)
    has = haskey(result, :variance_component_se) || haskey(result, :heritability_se) || haskey(result, :heritability_interval)
    has || return result
    result = _with(result, :se_method, String(se_method))
    return _with(result, :diagnostics, _with(result.diagnostics, :se_method, String(se_method)))
end

function _mark_skipped_pev(result::NamedTuple, skip::Bool)
    skip || return result
    return _with(result, :diagnostics, _with(result.diagnostics, :skip_pev_reliability, true))
end

# ---- the animal-model routes -------------------------------------------------------------------

# fit_animal_model (R: hs_fit_julia_payload): dense ML/REML optimiser, no SEs.
function _route_fit_animal_model(payload, ec)
    initial = _validate_initial_variances(_ctl(ec, :initial, (sigma_a2 = 1.0, sigma_e2 = 1.0)))
    skip = _validate_skip_pev(_ctl(ec, :skip_pev_reliability, false))
    mdc = _validate_max_dense_cells(_ctl(ec, :max_dense_cells, 1e6))
    be = _BridgeErrors()
    ped, Ainv, rdiag = _pedigree_parts(payload)
    fit = _julia_fit(_DENSE_ROUTE_HINT) do
        fit_animal_model(Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z)), Ainv;
            ids = ped.ids, method = Symbol(_pget(payload, :method)), relationship_diag = rdiag,
            initial = initial, max_dense_cells = Int(mdc))
    end
    raw = result_payload(fit; skip_pev_reliability = skip)
    raw = _attach_plot_data(raw, fit, be; breeding_values = !skip)
    result = _mark_skipped_pev(_normalize_result(raw, payload), skip)
    spec = (method = String(_pget(payload, :method)), family = (family = String(_pget(payload, :family)), link = "identity"))
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be))
end

# sparse_reml and ai_reml (R: hs_fit_julia_sparse_reml_payload / hs_fit_julia_ai_reml_payload).
function _route_sparse_ai(payload, ec, se_method::Symbol, target::Symbol; default_iterations::Int)
    initial = _validate_initial_variances(_ctl(ec, :initial, (sigma_a2 = 1.0, sigma_e2 = 1.0)))
    skip = _validate_skip_pev(_ctl(ec, :skip_pev_reliability, false))
    iterations = _validate_iterations(_ctl(ec, :iterations, default_iterations))
    em = target === :ai_reml ? _validate_em_warmup(_ctl(ec, :em_warmup, 0)) : 0
    be = _BridgeErrors()
    ped, Ainv, rdiag = _pedigree_parts(payload)
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        spec = animal_model_spec(Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z)), Ainv;
            ids = ped.ids, method = :REML, relationship_diag = rdiag)
        target === :ai_reml ? fit_ai_reml(spec; initial = initial, iterations = iterations, em_warmup = em) :
                              fit_sparse_reml(spec; initial = initial, iterations = iterations)
    end
    raw = result_payload(fit; skip_pev_reliability = skip)
    raw = _merge_inference(raw, fit, se_method, be)
    raw = _attach_plot_data(raw, fit, be; breeding_values = !skip)
    result = _normalize_result(raw, payload)
    result = _with(result, :diagnostics, _with(result.diagnostics, :variance_components,
        target === :ai_reml ? "estimated_ai_reml" : "estimated_sparse_reml"))
    result = _mark_skipped_pev(_stamp_se_method(result, se_method), skip)
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = String(target))
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be))
end

# ---- repeatability, two_effect (R: hs_fit_julia_repeatability_payload / _two_effect_payload) ------------

_vec(x) = x isa AbstractVector ? x : [x]
_unnamed(x) = x isa NamedTuple && haskey(x, :values) ? x.values : x   # an R named vector, names dropped
_na_nan(x) = (x = Float64(x); isnan(x) ? missing : x)

# A named numeric `initial` that must hold exactly `names_`; returned in that order.
function _validate_initial_named(initial, names_::Vector{Symbol}, label::AbstractString)
    ok = initial !== nothing && Set(Symbol.(collect(keys(initial)))) == Set(names_) &&
         all(k -> initial[k] isa Real, names_)
    ok || _plain_error("`initial` for the ", label, " target must be a named numeric vector with ",
        join(string.("`", names_[1:end-1], "`"), ", "), ", and `", names_[end], "`.")
    vals = [Float64(initial[k]) for k in names_]
    all(v -> isfinite(v) && v > 0, vals) || _plain_error("`initial` variance components must be finite and positive.")
    return NamedTuple{Tuple(names_)}(Tuple(vals))
end

# Keep dict-or-NamedTuple `initial` indexable by Symbol in the validators above.
_as_dict(x) = x === nothing ? nothing : Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(x))

_engine_symbol(x) = (x === nothing || ismissing(x)) ? nothing : (s = replace(string(x), r"^:" => ""); isempty(s) ? nothing : s)

function _repeatability_diagnostics(fit, scale_method::String, warns::Vector{String})
    has(k) = hasproperty(fit, k)
    dispatch = has(:dispatch) ? _engine_symbol(fit.dispatch) : nothing
    estimator = has(:estimator) ? _engine_symbol(fit.estimator) : nothing
    trace_mcse = has(:trace_mcse) && fit.trace_mcse !== nothing ? Float64.(collect(fit.trace_mcse)) : nothing
    (trace_mcse !== nothing && (isempty(trace_mcse) || all(isnan, trace_mcse))) && (trace_mcse = nothing)
    loglik_mcse = has(:loglik_mcse) && fit.loglik_mcse !== nothing ? Float64(fit.loglik_mcse) : nothing
    (loglik_mcse !== nothing && isnan(loglik_mcse)) && (loglik_mcse = nothing)
    matrix_free = dispatch == "matrix_free" || estimator == "matrix_free_mc_em_reml"
    if scale_method != "dense" && dispatch === nothing
        push!(warns, "The engine did not return `dispatch` for this `scale_method = \"auto\"` repeatability fit, so the " *
            "provenance label cannot confirm whether exact AI-REML or matrix-free Monte-Carlo EM-REML ran.")
    end
    matrix_free && trace_mcse === nothing && push!(warns, "The engine ran matrix-free Monte-Carlo EM-REML but did not return " *
        "`trace_mcse`; the Monte-Carlo error of the score traces is missing.")
    matrix_free && push!(warns, "This repeatability fit used matrix-free Monte-Carlo EM-REML because the problem exceeded the " *
        "exact-path budget. Variance components carry Monte-Carlo error; inspect diagnostics\$trace_mcse. logLik() is refused.")
    loglik_stochastic = matrix_free || (scale_method != "dense" && dispatch === nothing && isnan(Float64(fit.loglik)))
    source = scale_method == "dense" ? "estimated_repeatability_reml" :
        (estimator == "matrix_free_mc_em_reml" || dispatch == "matrix_free") ? "estimated_repeatability_matrix_free_mc_em_reml" :
        estimator !== nothing ? "estimated_repeatability_" * estimator : "estimated_repeatability_sparse_multi_effect_aireml"
    d = (variance_components = source, scale_method = scale_method,
         loglik_convention = has(:loglik_convention) ? String(fit.loglik_convention) : "unknown",
         loglik_full_constant_offset = has(:loglik_full_constant_offset) ? Float64(fit.loglik_full_constant_offset) : NaN,
         loglik_comparable_across_routes = has(:loglik_comparable_across_routes) && fit.loglik_comparable_across_routes === true,
         loglik_stochastic = loglik_stochastic)
    dispatch === nothing || (d = _with(d, :dispatch, dispatch))
    estimator === nothing || (d = _with(d, :estimator, estimator))
    trace_mcse === nothing || (d = _with(d, :trace_mcse, trace_mcse))
    loglik_mcse === nothing || (d = _with(d, :loglik_mcse, loglik_mcse))
    return d
end

function _route_repeatability(payload, ec, se::Symbol)
    initial = _validate_initial_named(_as_dict(_ctl(ec, :initial, (sigma_a2 = 1.0, sigma_pe2 = 1.0, sigma_e2 = 1.0))),
        [:sigma_a2, :sigma_pe2, :sigma_e2], "repeatability")
    iterations = _validate_iterations(_ctl(ec, :iterations, 200))
    mdc = _validate_max_dense_cells(_ctl(ec, :max_dense_cells, 1e6))
    scale_method = String(_ctl(ec, :scale_method, "dense"))
    scale_method in ("dense", "auto") || _plain_error("'arg' should be one of ‘dense’, ‘auto’")
    warns = String[]
    if scale_method == "auto"
        inert = [string("`", k, "`") for k in (:initial, :iterations) if haskey(ec, k) && ec[k] !== nothing]
        isempty(inert) || push!(warns, "`target = \"repeatability\"` with `scale_method = \"auto\"` ignores " *
            join(inert, " and ") * ": the sparse route picks its own start and iteration count (HSquared.jl#343). " *
            "Use `scale_method = \"dense\"` to control them.")
    end
    be = _BridgeErrors()
    y, X, Z = Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    ped, Ainv, _ = _pedigree_parts(payload)
    fnames = _fixed_names(payload)
    names_ = ["animal", "permanent", "residual"]
    if scale_method == "dense"
        fit = _julia_fit("set engine_control = list(target = \"repeatability\", scale_method = \"auto\") to fit the same model " *
                         "through the sparse route, or raise max_dense_cells in engine_control") do
            fit_repeatability_reml(y, X, Z, Ainv; initial = initial, iterations = iterations, ids = ped.ids, max_dense_cells = Int(mdc))
        end
        vc = fit.variance_components
        sa, spe, se2, rep, h2 = vc.sigma_a2, vc.sigma_pe2, vc.sigma_e2, fit.repeatability, fit.heritability
        aid, aval, pid, pval = fit.animal_effects.ids, fit.animal_effects.values, fit.permanent_effects.ids, fit.permanent_effects.values
        ri = _guard(() -> repeatability_interval(y, X, Z, Ainv; initial = initial, iterations = iterations, ids = ped.ids), be, "repeatability_interval")
    else
        Ipe = spdiagm(0 => ones(size(Ainv, 1)))
        eff = [(Z, Ainv), (Z, Ipe)]
        fit = _julia_fit(() -> fit_multi_effect(y, X, eff; method = :auto, verbose = false))
        s, e = fit.variance_components.sigmas, fit.variance_components.sigma_e2
        tot = s[1] + s[2] + e
        sa, spe, se2, rep, h2 = s[1], s[2], e, (s[1] + s[2]) / tot, s[1] / tot
        aid, aval = ped.ids[collect(fit.effects[1].ids)], fit.effects[1].values
        pid, pval = ped.ids[collect(fit.effects[2].ids)], fit.effects[2].values
        unc = _guard(() -> multi_effect_uncertainty(y, X, eff, s, e; which = 1:2, information = se), be, "post_fit_uncertainty")
        ri = unc === nothing ? nothing : unc.sum_ratio_interval
    end
    animal_bv = (id = String.(aid), value = Float64.(aval))
    pe = (id = String.(pid), value = Float64.(pval))
    beta = Float64.(fit.beta)
    result = (
        variance_components = (component = names_, estimate = [Float64(sa), Float64(spe), Float64(se2)]),
        heritability = (term = ["animal"], estimate = [Float64(h2)]),
        repeatability = (term = ["individual"], estimate = [Float64(rep)]),
        breeding_values = animal_bv, permanent_effects = pe,
        random_effects = (animal = animal_bv, permanent = pe),
        fixed_effects = length(beta) == length(fnames) ? _route_named(fnames, beta) : (names = nothing, values = beta),
        loglik = Float64(fit.loglik), nobs = length(y), converged = fit.converged === true,
        diagnostics = _repeatability_diagnostics(fit, scale_method, warns))
    if scale_method != "dense" && unc !== nothing
        vcse, rse = unc.variance_component_se, Float64.(collect(unc.ratio_se))
        result = merge(result, (variance_component_se = (component = names_, se = [Float64.(collect(vcse.sigmas))..., Float64(vcse.sigma_e2)]),
                                heritability_se = rse[1], permanent_proportion_se = rse[2]))
    end
    if scale_method != "dense"   # the K-effect functions default to observed information; this engine has the switch
        result = _stamp_se_method(result, se)
    end
    has_ri = ri !== nothing && (scale_method == "dense" || !ri.boundary)
    if has_ri
        est = scale_method == "dense" ? ri.repeatability : ri.estimate
        lvl = scale_method == "dense" ? ri.level : 0.95
        result = merge(result, (repeatability_interval = (estimate = [Float64(est)], lower = [Float64(ri.lower)],
            upper = [Float64(ri.upper)], level = [Float64(lvl)], se = [Float64(ri.se)]),))
    end
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = "repeatability")
    return (native = fit, result = result, spec = spec, warnings = vcat(warns, _bridge_warnings(be)))
end

function _normalize_ratio_interval(estimate, lower, upper, se, lc, uc, boundary, level, with_method)
    out = (estimate = [_na_nan(estimate)], lower = [_na_nan(lower)], upper = [_na_nan(upper)], level = [Float64(level)],
           se = [_na_nan(se)], lower_clamped = [lc === true], upper_clamped = [uc === true], boundary = [boundary === true])
    return with_method ? merge(out, (method = ["delta"],)) : out
end

function _route_two_effect(payload, ec)
    initial = _validate_initial_named(_as_dict(_ctl(ec, :initial, (sigma_a2 = 1.0, sigma_c2 = 1.0, sigma_e2 = 1.0))),
        [:sigma_a2, :sigma_c2, :sigma_e2], "two-effect")
    iterations = _validate_iterations(_ctl(ec, :iterations, 200))
    (_phas(payload, :Z2) && _phas(payload, :effect2)) ||
        _plain_error("Internal bridge error: the two-effect payload is missing its second design matrix.")
    be = _BridgeErrors()
    y, X, Z, Z2 = Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z)), _sparse(_pget(payload, :Z2))
    eff2 = _pget(payload, :effect2)
    ped, Ainv, _ = _pedigree_parts(payload)
    if String(eff2.relationship) == "pedigree"
        Ainv2, ids2 = Ainv, ped.ids
    else
        n2 = size(Z2, 2)
        Ainv2, ids2 = sparse(collect(1:n2), collect(1:n2), ones(Float64, n2), n2, n2), String.(_vec(eff2.levels))
    end
    init = (sigma1 = initial.sigma_a2, sigma2 = initial.sigma_c2, sigma_e2 = initial.sigma_e2)
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        fit_two_effect_reml(y, X, Z, Ainv, Z2, Ainv2; initial = init, iterations = iterations, ids1 = ped.ids, ids2 = ids2)
    end
    ci = _guard(() -> two_effect_ratio_interval(y, X, Z, Ainv, Z2, Ainv2; initial = init, iterations = iterations, ids1 = ped.ids, ids2 = ids2),
                be, "two_effect_ratio_interval")
    type2 = String(eff2.type)
    beta, fnames = Float64.(fit.beta), _fixed_names(payload)
    animal_bv = (id = String.(collect(fit.effect1.ids)), value = Float64.(fit.effect1.values))
    second = (id = String.(collect(fit.effect2.ids)), value = Float64.(fit.effect2.values))
    vc = fit.variance_components
    result = (
        variance_components = (component = ["animal", type2, "residual"], estimate = [Float64(vc.sigma1), Float64(vc.sigma2), Float64(vc.sigma_e2)]),
        heritability = (term = ["animal"], estimate = [Float64(fit.ratio1)]),
        breeding_values = animal_bv,
        random_effects = NamedTuple{(:animal, Symbol(type2))}((animal_bv, second)),
        fixed_effects = length(beta) == length(fnames) ? _route_named(fnames, beta) : (names = nothing, values = beta),
        loglik = Float64(fit.loglik), nobs = length(y), converged = fit.converged === true,
        diagnostics = (variance_components = "estimated_two_effect_reml",))
    prop = (term = [type2], estimate = [Float64(fit.ratio2)])
    result = type2 == "common_env" ? merge(result, (common_env_effects = second, common_env_proportion = prop)) :
                                     merge(result, (maternal_effects = second, maternal_proportion = (term = ["maternal_genetic"], estimate = prop.estimate)))
    if ci !== nothing
        r1, r2 = ci.ratio1, ci.ratio2
        result = merge(result, (heritability_interval = _normalize_ratio_interval(r1.estimate, r1.lower, r1.upper, r1.se,
            r1.lower_clamped, r1.upper_clamped, r1.boundary, ci.level, true),))
        i2 = _normalize_ratio_interval(r2.estimate, r2.lower, r2.upper, r2.se, r2.lower_clamped, r2.upper_clamped, r2.boundary, ci.level, false)
        result = merge(result, type2 == "common_env" ? (common_env_proportion_interval = i2,) : (maternal_proportion_interval = i2,))
    end
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = "two_effect")
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be))
end

# ---- multi_effect, direct_maternal: payload v2 (R: hs_fit_julia_n_effect_payload / _direct_maternal_payload) -----

# R's utils::modifyList on two flat lists: a key present in `a` is replaced in place, a new one is appended.
function _modify_list(a::NamedTuple, b::NamedTuple)
    out = a
    for k in keys(b)
        out = merge(out, NamedTuple{(k,)}((b[k],)))
    end
    return out
end

# R: hs_validate_v2_result_metadata -- the result's bookkeeping must be what the payload implies.
function _validate_v2_metadata(raw, payload, expected_df::Int, target::String)
    bad(name) = _plain_error("Julia `", target, "` result has invalid `", name, "`.")
    nobs_expected = length(_pget(payload, :y))
    (raw.df isa Real && raw.df == expected_df) || bad("df")
    (raw.nobs isa Real && raw.nobs == nobs_expected) || bad("nobs")
    method = string(raw.method)
    method == "REML" || bad("method")
    expected_status = raw.converged === true ? "converged" : "not_converged"
    string(raw.optimizer_status) == expected_status || bad("optimizer_status")
    convention = string(raw.loglik_convention)
    convention in ("reml_omit_2pi", "reml_full_constant") || bad("loglik_convention")
    offset = Float64(raw.loglik_full_constant_offset)
    isfinite(offset) || bad("loglik_full_constant_offset")
    p = size(_pget(payload, :X), 2)
    expected_offset = convention == "reml_omit_2pi" ? -(nobs_expected - p) * log(2 * pi) / 2 : 0.0
    isapprox(offset, expected_offset; rtol = 1e-10, atol = 1e-10) || bad("loglik_full_constant_offset")
    comparable, stochastic = raw.loglik_comparable_across_routes, raw.loglik_stochastic
    comparable isa Bool || bad("loglik_comparable_across_routes")
    stochastic isa Bool || bad("loglik_stochastic")
    comparable && (stochastic || convention != "reml_full_constant") &&
        _plain_error("Julia `", target, "` result claims incomparable log-likelihood values are comparable.")
    diag = (method = method, optimizer_status = string(raw.optimizer_status), loglik_convention = convention,
            loglik_full_constant_offset = offset, loglik_comparable_across_routes = comparable, loglik_stochastic = stochastic)
    if stochastic
        mcse = Float64(raw.loglik_mcse)
        (isfinite(mcse) && mcse >= 0) || _plain_error("Julia `", target, "` stochastic result has invalid `loglik_mcse`.")
        diag = _with(diag, :loglik_mcse, mcse)
    end
    return (df = Int(raw.df), nobs = Int(raw.nobs), diagnostics = diag)
end

# The v2 block Dict R builds for one random-effect block of the payload.
function _v2_block(b)
    name, type = String(_pget(b, :name)), String(_pget(b, :type))
    Z = _sparse(_pget(b, :Z))
    ids = String.(_vec(_pget(b, :ids)))
    if type == "pedigree"
        pd = _pget(b, :pedigree)
        ped = Dict{String,Any}("id" => String.(_pget(pd, :id)), "sire" => _parent_for_julia(_pget(pd, :sire)), "dam" => _parent_for_julia(_pget(pd, :dam)))
        return Dict{String,Any}("name" => name, "type" => "pedigree", "Z" => Z, "relmat_status" => "build_in_julia", "pedigree" => ped, "ids" => ids)
    end
    return Dict{String,Any}("name" => name, "type" => "iid", "Z" => Z, "relmat_status" => "identity", "ids" => ids)
end

function _v2_payload(payload, blocks)
    return Dict{String,Any}("payload_version" => 2, "y" => Float64.(_pget(payload, :y)), "X" => Matrix{Float64}(_pget(payload, :X)),
                            "method" => String(_pget(payload, :method)), "random_effects" => Any[blocks...])
end

function _route_multi_effect(payload, ec)
    blocks = collect(_pget(payload, :random_effects))
    length(blocks) >= 2 || _plain_error("Internal bridge error: the multi-effect payload needs at least two random-effect blocks (animal + one or more i.i.d. effects).")
    scale_method = String(_ctl(ec, :scale_method, "dense"))
    scale_method in ("dense", "auto") || _plain_error("'arg' should be one of ‘dense’, ‘auto’")
    k = length(blocks) + 1
    initial = _ctl(ec, :initial, nothing)
    if initial !== nothing
        v = initial isa Real ? [initial] : collect(initial)
        (all(x -> x isa Real, v) && length(v) == k) || _plain_error("`initial` for the multi-effect target must be a numeric vector of length ",
            k, " (one value per random-effect block, in formula order, plus the residual).")
        all(x -> isfinite(x) && x > 0, v) || _plain_error("`initial` variance components must be finite and positive.")
        initial = Float64.(v)
    end
    iterations = _ctl(ec, :iterations, nothing)
    iterations === nothing || (iterations = _validate_iterations(iterations))
    be = _BridgeErrors()
    v2 = _v2_payload(payload, _v2_block.(blocks))
    parsed = parse_payload_v2(v2)
    extra = NamedTuple()
    initial === nothing || (extra = merge(extra, (initial = initial,)))
    iterations === nothing || (extra = merge(extra, (iterations = iterations,)))
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        fit_payload_v2(v2; scale_method = Symbol(scale_method), extra...)
    end
    res = result_payload_v2(fit, parsed)
    vcb = res.variance_components.blocks
    diag = res.diagnostics
    raw = (residual = Float64(res.variance_components.residual), df = res.df, nobs = res.nobs, converged = res.converged,
           method = string(diag.method), optimizer_status = diag.optimizer_status, loglik_convention = string(diag.loglik_convention),
           loglik_full_constant_offset = Float64(diag.loglik_full_constant_offset),
           loglik_comparable_across_routes = diag.loglik_comparable_across_routes, loglik_stochastic = diag.loglik_stochastic)
    raw = diag.loglik_stochastic === true ? merge(raw, (loglik_mcse = Float64(diag.loglik_mcse),)) : raw
    block_names = String[String(b.name) for b in vcb]
    expected = String[String(_pget(b, :name)) for b in blocks]
    block_names == expected || _plain_error("Internal bridge error: the Julia result block names or order do not match the R payload.")
    re_ids = [String.(collect(r.ids)) for r in res.random_effects]
    re_vals = [Float64.(collect(r.values)) for r in res.random_effects]
    for i in eachindex(expected)
        (re_ids[i] == String.(_vec(_pget(blocks[i], :ids))) && length(re_vals[i]) == length(re_ids[i])) ||
            _plain_error("Internal bridge error: the Julia result random-effect IDs or values do not match the R payload block order.")
    end
    meta = _validate_v2_metadata(raw, payload, size(_pget(payload, :X), 2) + length(expected) + 1, "multi_effect")
    beta, fnames = Float64.(fit.beta), _fixed_names(payload)
    bvar = Float64[Float64(b.variance) for b in vcb]
    total = sum(bvar) + raw.residual
    re = NamedTuple{Tuple(Symbol.(block_names))}(Tuple((id = re_ids[i], value = re_vals[i]) for i in eachindex(block_names)))
    ai = findfirst(==("animal"), block_names)
    ai === nothing && _plain_error("Internal bridge error: the multi-effect result has no `animal` block to form a heritability from.")
    result = (
        variance_components = (component = [block_names; "residual"], estimate = [bvar; raw.residual]),
        variance_ratios = (component = block_names, estimate = bvar ./ total),
        heritability = (term = ["animal"], estimate = [bvar[ai] / total]),
        breeding_values = re.animal, random_effects = re,
        fixed_effects = length(beta) == length(fnames) ? _route_named(fnames, beta) : (names = nothing, values = beta),
        loglik = Float64(res.loglik), df = meta.df, nobs = meta.nobs, converged = raw.converged === true,
        diagnostics = _modify_list((variance_components = "estimated_multi_effect_reml",), meta.diagnostics))
    nci = _guard(be, "multi_effect_ratio_interval") do
        neff = [(Matrix{Float64}(b.Z), Matrix{Float64}(b.relmat_inverse)) for b in parsed.blocks]
        multi_effect_ratio_interval(parsed.y, parsed.X, neff; ids = [b.ids for b in parsed.blocks], extra...)
    end
    if nci !== nothing
        one(i, with_method) = _normalize_ratio_interval(nci.ratios[i].estimate, nci.ratios[i].lower, nci.ratios[i].upper, nci.ratios[i].se,
            nci.ratios[i].lower_clamped, nci.ratios[i].upper_clamped, nci.ratios[i].boundary, nci.level, with_method)
        vri = NamedTuple{Tuple(Symbol.(block_names))}(Tuple(one(i, false) for i in eachindex(block_names)))
        result = merge(result, (variance_ratio_intervals = vri, heritability_interval = one(ai, true)))
    end
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = "multi_effect")
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be))
end
function _route_direct_maternal(payload, ec)
    blocks = _pget(payload, :random_effects)
    (length(blocks) >= 2 && String(_pget(blocks[1], :type)) == "pedigree" && String(_pget(blocks[2], :type)) == "pedigree") ||
        _plain_error("Internal bridge error: the direct-maternal payload expects two pedigree blocks (animal + maternal). ",
            "Ensure the formula includes `animal(1 | id, pedigree = ped) + maternal_genetic(1 | dam)` and `target = \"direct_maternal\"`.")
    initial = _ctl(ec, :initial, nothing)
    if initial !== nothing
        (haskey(initial, :G_dm) && haskey(initial, :sigma_e2)) || _plain_error("`initial` for the direct-maternal target must be a list with `G_dm` (a 2x2 matrix) and `sigma_e2` (a positive scalar).")
        g = initial[:G_dm]
        G = g isa AbstractMatrix ? Matrix{Float64}(g) : reshape(Float64.(collect(g)), 2, 2)
        (size(G) == (2, 2) && all(isfinite, G)) || _plain_error("`initial\$G_dm` must be a finite 2x2 matrix.")
        (isapprox(G, G') && eigmin(Symmetric(G)) > 0) || _plain_error("`initial\$G_dm` must be a symmetric positive-definite 2x2 matrix.")
        e = Float64(initial[:sigma_e2])
        (isfinite(e) && e > 0) || _plain_error("`initial\$sigma_e2` must be a single positive finite value.")
        initial = (G_dm = G, sigma_e2 = e)
    end
    iterations = _ctl(ec, :iterations, nothing)
    iterations === nothing || (iterations = _validate_iterations(iterations))
    be = _BridgeErrors()
    b1, b2 = blocks[1], blocks[2]
    Zd, Zm = _sparse(_pget(b1, :Z)), _sparse(_pget(b2, :Z))
    ids = String.(_vec(_pget(b1, :ids)))
    pd = _pget(b1, :pedigree)
    blk = Dict{String,Any}("name" => "animal", "type" => "correlated", "Z" => Zd, "partner_incidence" => Zm, "partner_name" => "maternal",
        "relmat_status" => "build_in_julia", "ids" => ids,
        "pedigree" => Dict{String,Any}("id" => String.(_pget(pd, :id)), "sire" => _parent_for_julia(_pget(pd, :sire)), "dam" => _parent_for_julia(_pget(pd, :dam))))
    v2 = _v2_payload(payload, [blk])
    parsed = parse_payload_v2(v2)
    extra = NamedTuple()
    initial === nothing || (extra = merge(extra, (initial = initial,)))
    iterations === nothing || (extra = merge(extra, (iterations = iterations,)))
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        fit_payload_v2(v2; extra...)
    end
    res = result_payload_v2(fit, parsed)
    vb = res.variance_components.blocks[1]
    d = res.diagnostics
    raw = (df = res.df, nobs = res.nobs, converged = res.converged, method = string(d.method), optimizer_status = d.optimizer_status,
           loglik_convention = string(d.loglik_convention), loglik_full_constant_offset = Float64(d.loglik_full_constant_offset),
           loglik_comparable_across_routes = d.loglik_comparable_across_routes, loglik_stochastic = d.loglik_stochastic)
    ci = _guard(be, "direct_maternal_interval") do
        direct_maternal_interval(Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), Zd, Zm, parsed.blocks[1].relmat_inverse; extra..., ids = ids)
    end
    sad, sam, sdm, se2 = Float64(vb.direct_variance), Float64(vb.partner_variance), Float64(vb.covariance), Float64(res.variance_components.residual)
    converged = res.converged === true
    meta = _validate_v2_metadata(raw, payload, size(_pget(payload, :X), 2) + 4, "direct_maternal")
    sigma_p = sad + sam + sdm + se2
    dids = String.(collect(res.random_effects[1].ids))
    direct_bv = (id = dids, value = Float64.(collect(res.random_effects[1].direct)))
    maternal_bv = (id = dids, value = Float64.(collect(res.random_effects[1].partner)))
    beta, fnames = Float64.(fit.beta), _fixed_names(payload)
    caveat = "Experimental direct-maternal 2x2 G_dm REML estimator (Phase 4). Asymptotic delta-method intervals are NOT coverage-calibrated. " *
        "A negative genetic correlation (r_am) is real and expected in many livestock traits (antagonistic direct-maternal covariance; " *
        "Willham 1963, 1972). Identifiability requires multiple offspring per dam with sires recorded; shallow pedigrees produce boundary G_dm. " *
        "sigma^2_P = sigma_ad + sigma_am + sigma_dm + sigma_e2 (Willham 1972); h2 is denominator-dependent under maternal effects. " *
        "ASReml/BLUPF90/ WOMBAT report raw components and leave sigma^2_P to the user; sommer/ MCMCglmm h2 depends on the user's chosen " *
        "denominator - compare (co)variance components, not h2 values, across software. Use validate = TRUE to inspect the contract before fitting."
    result = (
        variance_components = (component = ["direct", "maternal", "covariance", "residual"], estimate = [sad, sam, sdm, se2]),
        heritability = (term = ["direct"], estimate = Union{Missing,Float64}[sigma_p > 0 ? sad / sigma_p : missing]),
        genetic_correlation = (term_1 = ["direct"], term_2 = ["maternal"], estimate = [Float64(fit.genetic_correlation)]),
        direct_variance = sad, partner_variance = sam, covariance = sdm,
        breeding_values = direct_bv, random_effects = (animal = direct_bv, maternal = maternal_bv), maternal_effects = maternal_bv,
        fixed_effects = length(beta) == length(fnames) ? _route_named(fnames, beta) : (names = nothing, values = beta),
        loglik = converged ? Float64(res.loglik) : missing, df = meta.df, nobs = meta.nobs, converged = converged,
        diagnostics = _modify_list((target = "direct_maternal", variance_components = "estimated_direct_maternal_reml",
            optimizer_status = converged ? "converged" : "not_converged", conditioning_caveat = caveat), meta.diagnostics))
    if ci !== nothing
        vcs = ci.variance_components
        iv(est, lo, hi, se, method) = (estimate = [Float64(est)], lower = [Float64(lo)], upper = [Float64(hi)], level = [Float64(ci.level)],
                                       se = [Float64(se)], method = [string(method)])
        m = String(ci.interval_method)
        result = merge(result, (
            variance_component_se = (component = ["direct", "maternal", "covariance", "residual"],
                se = Float64[vcs.sigma_ad.se, vcs.sigma_am.se, vcs.sigma_dm.se, vcs.sigma_e2.se]),
            heritability_se = Float64(ci.direct_heritability.se),
            heritability_interval = iv(ci.direct_heritability.estimate, ci.direct_heritability.lower, ci.direct_heritability.upper, ci.direct_heritability.se, m),
            maternal_ratio_interval = iv(ci.maternal_ratio.estimate, ci.maternal_ratio.lower, ci.maternal_ratio.upper, ci.maternal_ratio.se, m),
            total_heritability_interval = iv(ci.total_heritability.estimate, ci.total_heritability.lower, ci.total_heritability.upper, ci.total_heritability.se, m),
            genetic_correlation_interval = iv(ci.genetic_correlation.estimate, ci.genetic_correlation.lower, ci.genetic_correlation.upper,
                                              ci.genetic_correlation.se, ci.genetic_correlation.method)))
    end
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = "direct_maternal")
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be))
end

# ---- relationship routes: genomic, single_step, relmat, precision (R: hs_fit_julia_genomic_payload) -----------

_na_str(x) = (x === nothing || ismissing(x)) ? missing : string(x)
_na_num(x) = (x === nothing || ismissing(x)) ? missing : Float64(x)

function _normalize_boundary(raw)
    raw isa NamedTuple || _plain_error("Internal bridge error: genomic boundary metadata is missing.")
    g(k) = _hasprop(raw, k) ? getproperty(raw, k) : nothing
    out = (status = _na_str(g(:status)), reason = _na_str(g(:reason)), profile_ratio = _na_num(g(:profile_ratio)),
           numerical_ratio = _na_num(g(:numerical_ratio)), boundary_epsilon = _na_num(g(:boundary_epsilon)),
           profile_loglik = _na_num(g(:profile_loglik)),
           lower_derivative_per_observation = _na_num(g(:lower_derivative_per_observation)),
           upper_derivative_per_observation = _na_num(g(:upper_derivative_per_observation)))
    (!ismissing(out.status) && out.status in ("boundary_lower", "boundary_upper", "interior", "interior_rescued", "boundary_unresolved")) ||
        _plain_error("Internal bridge error: unknown genomic boundary status.")
    isequal(out.boundary_epsilon, 1e-7) || _plain_error("Internal bridge error: genomic boundary epsilon drift.")
    if out.status != "boundary_unresolved"
        req = (out.profile_ratio, out.numerical_ratio, out.profile_loglik, out.lower_derivative_per_observation, out.upper_derivative_per_observation)
        all(x -> !ismissing(x) && isfinite(x), req) || _plain_error("Internal bridge error: resolved genomic boundary metadata is non-finite.")
    end
    out.status == "boundary_lower" && !(isequal(out.profile_ratio, 0.0) && isequal(out.numerical_ratio, 1e-7)) &&
        _plain_error("Internal bridge error: lower-boundary ratio contract drift.")
    out.status == "boundary_upper" && !(isequal(out.profile_ratio, 1.0) && isequal(out.numerical_ratio, 1 - 1e-7)) &&
        _plain_error("Internal bridge error: upper-boundary ratio contract drift.")
    return out
end

function _normalize_provenance(raw)
    raw isa NamedTuple || _plain_error("Internal bridge error: genomic relationship provenance is missing.")
    s(k) = _hasprop(raw, k) ? _na_str(getproperty(raw, k)) : missing
    n(k) = _hasprop(raw, k) ? _na_num(getproperty(raw, k)) : missing
    out = (relationship_source = s(:relationship_source), relationship_method = s(:relationship_method),
           allele_frequency_source = s(:allele_frequency_source), ridge = n(:ridge), scale_denominator = n(:scale_denominator),
           relationship_scale = s(:relationship_scale), id_order_fingerprint = s(:id_order_fingerprint),
           marker_content_fingerprint = s(:marker_content_fingerprint), kernel_fingerprint = s(:kernel_fingerprint),
           precision_fingerprint = s(:precision_fingerprint))
    (!ismissing(out.relationship_source) && out.relationship_source in ("markers", "supplied_Ginv")) ||
        _plain_error("Internal bridge error: genomic provenance source must be exactly `markers` or `supplied_Ginv`.")
    markers = out.relationship_source == "markers"
    req = markers ? [out.id_order_fingerprint, out.precision_fingerprint, out.marker_content_fingerprint, out.kernel_fingerprint] :
                    [out.id_order_fingerprint, out.precision_fingerprint]
    all(x -> !ismissing(x) && occursin(r"^[0-9a-f]{64}$", x), req) ||
        _plain_error("Internal bridge error: genomic provenance fingerprints must be lowercase SHA-256 values.")
    if markers
        ok = !ismissing(out.relationship_method) && !ismissing(out.allele_frequency_source) && !ismissing(out.ridge) &&
             !ismissing(out.scale_denominator) && out.relationship_method == "vanraden1" && out.allele_frequency_source == "sample" &&
             isapprox(out.ridge, 0.01) && isfinite(out.scale_denominator) && out.scale_denominator > 0 && isequal(out.relationship_scale, "K_lambda")
        ok || _plain_error("Internal bridge error: marker provenance does not match the frozen VanRaden-1/sample-p/ridge-0.01 contract.")
    else
        ok = all(ismissing, (out.relationship_method, out.allele_frequency_source, out.ridge, out.scale_denominator,
                             out.marker_content_fingerprint, out.kernel_fingerprint)) && isequal(out.relationship_scale, "inverse_of_supplied_precision")
        ok || _plain_error("Internal bridge error: supplied-Ginv provenance must leave its construction method, allele frequencies, ridge, denominator, and kernel unknown.")
    end
    return out
end

_rename_col(col, from, to) = [x == from ? to : x for x in col]
_drop(nt::NamedTuple, ks...) = Base.structdiff(nt, NamedTuple{ks}(ntuple(_ -> 0, length(ks))))

function _route_genomic(payload, ec, se::Symbol, rel::Symbol)
    initial = _validate_initial_variances(_ctl(ec, :initial, (sigma_a2 = 1.0, sigma_e2 = 1.0)))
    iterations = _validate_iterations(_ctl(ec, :iterations, 100))
    from_markers = _phas(payload, :relationship_source) && _pget(payload, :relationship_source) == "markers"
    (_phas(payload, :Ginv) && _pget(payload, :Ginv) !== nothing) || from_markers ||
        _plain_error("Internal bridge error: the genomic payload is missing its `Ginv`.")
    from_markers && !(_phas(payload, :markers) && _pget(payload, :markers) !== nothing) &&
        _plain_error("Internal bridge error: the genomic payload is missing its `markers`.")
    be = _BridgeErrors()
    y, X, Z = Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    ids = String.(_vec(_pget(payload, :ids)))
    relname = String(rel)
    if from_markers
        mn = _phas(payload, :marker_names) && _pget(payload, :marker_names) !== nothing ? String.(_vec(_pget(payload, :marker_names))) : nothing
        cons = _genomic_activation_construction(Matrix{Float64}(_pget(payload, :markers)), ids; marker_names = mn, ridge = Float64(_pget(payload, :ridge)))
        Ginvs, prov, kernel = sparse(cons.Q), cons.provenance, cons.K
    else
        G = _pget(payload, :Ginv)
        Ginvs = sparse(Matrix{Float64}(G))
        prov = relname == "genomic" ? _genomic_precision_provenance(Matrix{Float64}(G), ids) : nothing
        kernel = nothing
    end
    with_inference = relname in ("relmat", "genomic")
    eligible = relname == "genomic" && size(Z, 1) == size(Z, 2) && size(Z, 1) <= 2000 &&
               isapprox(Matrix(Z), Matrix(1.0I, size(Z, 1), size(Z, 1)); rtol = 1e-12, atol = 1e-12)
    init = (sigma_a2 = initial.sigma_a2, sigma_e2 = initial.sigma_e2)
    boundary_result = nothing
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        spec = animal_model_spec(y, X, Z, Ginvs; ids = ids, method = :REML)
        if eligible
            boundary_result = _fit_ai_reml_genomic_boundary(spec; provenance = prov, kernel = kernel, initial = init, iterations = iterations)
            boundary_result.fit
        else
            fit_ai_reml(spec; initial = init, iterations = iterations)
        end
    end
    raw = result_payload(fit)
    with_inference && (raw = _merge_inference(raw, fit, se, be))
    raw = _attach_plot_data(raw, fit, be)
    result = _normalize_result(raw, payload)
    with_inference && (result = _stamp_se_method(result, se))
    rename(nt) = merge(nt, (component = _rename_col(nt.component, "animal", relname),))
    result = _with(result, :variance_components, rename(result.variance_components))
    result = _with(result, :heritability, (term = _rename_col(result.heritability.term, "animal", relname), estimate = result.heritability.estimate))
    re = result.random_effects
    result = _with(result, :random_effects, NamedTuple{Tuple(k === :animal ? Symbol(relname) : k for k in keys(re))}(values(re)))
    haskey(result, :variance_component_se) && (result = _with(result, :variance_component_se, rename(result.variance_component_se)))
    result = _with(result, :diagnostics, _with(result.diagnostics, :variance_components, string("estimated_", relname, "_ai_reml")))
    if relname == "genomic"
        pv = _normalize_provenance(prov isa NamedTuple ? prov : nothing)
        result = _with(result, :relationship_provenance, pv)
        h = result.heritability
        h = merge(h, (component = ["genomic_variance_ratio"], relationship_scale = [pv.relationship_scale], relationship_source = [pv.relationship_source],
                      relationship_method = [pv.relationship_method], allele_frequency_source = [pv.allele_frequency_source], ridge = [pv.ridge]))
        if eligible
            bd = _normalize_boundary(boundary_result.boundary)
            result = _with(result, :genomic_boundary, bd)
            h = merge(h, (numerical_estimate = [bd.numerical_ratio],))
            ismissing(bd.profile_ratio) || (h = merge(h, (estimate = [bd.profile_ratio],)))
        end
        result = _with(result, :heritability, h)
        if haskey(result, :genomic_boundary) && result.genomic_boundary.status in ("boundary_lower", "boundary_upper")
            result = _drop(result, :breeding_values, :breeding_values_plot_data, :random_effects, :predictions, :prediction_error_variance,
                           :reliability, :variance_component_se, :heritability_se, :heritability_interval)
        end
    end
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = relname)
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be))
end

# ---- supplied-variance and construction routes: henderson_mme, metafounder, single_step_construct,
# ---- metafounder_single_step, snp_blup -------------------------------------------------------------------

function _validate_supplied(vc, names_::Vector{Symbol}, target::String)
    vc === nothing && _plain_error("`engine_control\$variance_components` is required when `target = \"", target, "\"`",
        target == "snp_blup" ? " (named `sigma_g2` and `sigma_e2`)." : ".")
    have = Set(Symbol.(collect(keys(vc))))
    all(k -> k in have, names_) || _plain_error("`engine_control\$variance_components` must include ",
        target == "snp_blup" ? "`sigma_g2` (genomic) and `sigma_e2` (residual) for `target = \"snp_blup\"`." : "`sigma_a2` and `sigma_e2`.")
    vals = [Float64(vc[k]) for k in names_]
    all(v -> isfinite(v) && v > 0, vals) || _plain_error("`engine_control\$variance_components` values must be positive and finite.")
    return NamedTuple{Tuple(names_)}(Tuple(vals))
end

# R: hs_normalize_julia_henderson_mme_result (supplied variances, no optimiser).
function _mme_result(mme, payload, vc, y)
    bv = breeding_values(mme)
    animal = (id = String.(collect(bv.ids)), value = Float64.(collect(bv.values)))
    fixed, fnames = Float64.(collect(fixed_effects(mme))), _fixed_names(payload)
    pev, rel = prediction_error_variance(mme), reliability(mme)
    result = (
        variance_components = (component = ["animal", "residual"], estimate = [vc.sigma_a2, vc.sigma_e2]),
        heritability = (term = ["animal"], estimate = [vc.sigma_a2 / (vc.sigma_a2 + vc.sigma_e2)]),
        breeding_values = animal,
        fixed_effects = length(fixed) == length(fnames) ? _route_named(fnames, fixed) : (names = nothing, values = fixed),
        random_effects = (animal = animal,),
        predictions = NamedTuple{(Symbol(".fitted"),)}((Float64.(collect(fitted_values(mme))),)),
        nobs = length(y),
        diagnostics = (target = "henderson_mme", variance_components = "supplied", optimizer_status = "not_run"),
        converged = true)
    return merge(result, (prediction_error_variance = _id_values(pev), reliability = _id_values(rel)))
end

_spec_of(payload, target; method = "REML") = (method = String(method), family = (family = String(_pget(payload, :family)), link = "identity"), target = target)

function _route_henderson(payload, ec, target::Symbol)
    vc = _validate_supplied(_as_dict(_ctl(ec, :variance_components, nothing)), [:sigma_a2, :sigma_e2], String(target))
    y, X, Z = Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    ped, Ainv, rdiag = _pedigree_parts(payload)
    pd = _pget(payload, :pedigree)
    mme = _julia_fit(_DENSE_SCALE_HINT) do
        if target === :metafounder
            (_phas(payload, :group_of) && _phas(payload, :Gamma) && _pget(payload, :relationship_source) == "metafounder") ||
                _plain_error("Internal bridge error: the metafounder payload is incomplete (needs group_of and Gamma).")
            collect(String, ped.ids) == String.(_pget(pd, :id)) || error("metafounder: engine pedigree order != R order")
            G = Matrix{Float64}(_pget(payload, :Gamma))
            metafounder_animal_model(y, X, Z, ped, collect(_unnamed(_pget(payload, :group_of))), G, vc.sigma_a2, vc.sigma_e2; ids = ped.ids)
        else
            spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = Symbol(_pget(payload, :method)), relationship_diag = rdiag)
            henderson_mme(spec, vc.sigma_a2, vc.sigma_e2)
        end
    end
    result = _mme_result(mme, payload, vc, y)
    if target === :metafounder
        rn(nt) = merge(nt, (component = _rename_col(nt.component, "animal", "metafounder"),))
        result = _with(result, :variance_components, rn(result.variance_components))
        result = _with(result, :heritability, (term = _rename_col(result.heritability.term, "animal", "metafounder"), estimate = result.heritability.estimate))
        re = result.random_effects
        result = _with(result, :random_effects, NamedTuple{Tuple(k === :animal ? :metafounder : k for k in keys(re))}(values(re)))
        d = _with(_with(_with(result.diagnostics, :target, "metafounder"), :variance_components, "supplied_metafounder"), :gamma_source, "supplied")
        result = _with(result, :diagnostics, d)
    end
    return (native = mme, result = result, spec = _spec_of(payload, String(target); method = _pget(payload, :method)), warnings = String[])
end

# single_step_construct and metafounder_single_step share everything but the engine call.
function _route_single_step_construct(payload, ec, target::Symbol)
    initial = _validate_initial_variances(_ctl(ec, :initial, (sigma_a2 = 1.0, sigma_e2 = 1.0)))
    iterations = _validate_iterations(_ctl(ec, :iterations, 100))
    mf = target === :metafounder_single_step
    complete = _pget(payload, :relationship_source) in ("construct", "metafounder_single_step") && _phas(payload, :markers) &&
               _phas(payload, :pedigree) && _phas(payload, :genotyped_rows)
    complete || _plain_error("Internal bridge error: the single-step construction payload is incomplete (needs pedigree, markers, and genotyped_rows).")
    be = _BridgeErrors()
    y, X, Z = Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    pd = _pget(payload, :pedigree)
    ss = _pget(payload, :single_step)
    markers, grows = Matrix{Float64}(_pget(payload, :markers)), Int.(_vec(_pget(payload, :genotyped_rows)))
    init = (sigma_a2 = initial.sigma_a2, sigma_e2 = initial.sigma_e2)
    fit = _julia_fit("raise ridge or blend_weight in engine_control") do
        ped = normalize_pedigree(String.(_pget(pd, :id)), _parent_for_julia(_pget(pd, :sire)), _parent_for_julia(_pget(pd, :dam)))
        collect(String, ped.ids) == String.(_pget(pd, :id)) ||
            error(mf ? "metafounder single_step: engine pedigree order != R order" : "single_step construct: engine pedigree order != R order")
        G = genomic_relationship_matrix(markers)
        kw = (ids = ped.ids, tau = ss.tau, omega = ss.omega, blend_weight = ss.blend_weight, ridge = ss.ridge, initial = init, iterations = iterations)
        if mf
            Gamma = Matrix{Float64}(_pget(payload, :Gamma))
            fit_metafounder_single_step_reml(y, X, Z, ped, collect(_unnamed(_pget(payload, :group_of))), Gamma, G, grows; kw...)
        else
            fit_single_step_reml(y, X, Z, pedigree_inverse(ped), additive_relationship(ped), G, grows; kw...)
        end
    end
    raw = result_payload(fit)
    raw = _attach_plot_data(raw, fit, be)
    rel = String(_pget(payload, :relationship))
    result = _normalize_result(raw, payload)
    result = _with(result, :variance_components, merge(result.variance_components, (component = _rename_col(result.variance_components.component, "animal", rel),)))
    result = _with(result, :heritability, (term = _rename_col(result.heritability.term, "animal", rel), estimate = result.heritability.estimate))
    re = result.random_effects
    result = _with(result, :random_effects, NamedTuple{Tuple(k === :animal ? Symbol(rel) : k for k in keys(re))}(values(re)))
    d = result.diagnostics
    if mf
        d = _with(_with(_with(d, :target, "metafounder_single_step"), :variance_components, "estimated_metafounder_single_step_ai_reml"), :gamma_source, "supplied")
    else
        d = _with(d, :variance_components, "estimated_single_step_construct_ai_reml")
    end
    result = _with(result, :diagnostics, d)
    return (native = fit, result = result, spec = _spec_of(payload, String(target)), warnings = _bridge_warnings(be))
end

# R: hs_marker_variance_explained_from_snp_blup
function _marker_variance_explained(effects, markers, labels, p)
    size(markers, 2) == length(effects) || _plain_error("Internal bridge error: marker effects and marker matrix columns are not aligned.")
    (size(markers, 1) >= 1 && size(markers, 2) >= 1) || _plain_error("Internal bridge error: marker matrix is empty.")
    (all(isfinite, effects) && all(isfinite, markers)) ||
        _plain_error("Internal bridge error: marker variance explained requires finite marker effects and marker dosages.")
    if p !== nothing
        (length(p) == size(markers, 2) && all(isfinite, p)) || _plain_error("Internal bridge error: allele frequencies must align with marker columns.")
        all(x -> 0 <= x <= 1, p) || _plain_error("Internal bridge error: allele frequencies must lie in [0, 1].")
    end
    center = p === nothing ? vec(sum(markers; dims = 1)) ./ size(markers, 1) : 2 .* p
    cmv = vec(sum((markers .- center') .^ 2; dims = 1)) ./ size(markers, 1)
    contribution = cmv .* effects .^ 2
    total = sum(contribution)
    proportion = total > 0 ? contribution ./ total : fill(missing, length(contribution))
    return (marker = String.(labels), effect = Float64.(effects), centered_marker_variance = cmv, contribution = contribution,
            proportion = proportion)
end

function _route_snp_blup(payload, ec)
    (_pget(payload, :relationship_source) == "markers" && _phas(payload, :markers)) ||
        _plain_error("Internal bridge error: SNP-BLUP requires a marker-matrix genomic payload.")
    supplied = _ctl(ec, :variance_components, nothing)
    vc = supplied === nothing ? nothing : _validate_supplied(_as_dict(supplied), [:sigma_g2, :sigma_e2], "snp_blup")
    y, X, Z = Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    M = Matrix{Float64}(_pget(payload, :markers))
    Mrec = Matrix(Z * M)
    snp = _julia_fit(_DENSE_SCALE_HINT) do
        vc === nothing ? fit_snp_blup_reml(y, X, Mrec) : fit_snp_blup(y, X, Mrec, vc.sigma_g2, vc.sigma_e2)
    end
    Wind = centered_markers(M; allele_frequencies = snp.p).W
    gebv = Wind * snp.marker_effects
    fitted = X * snp.beta .+ snp.gebv
    reml = vc === nothing
    vcs = reml ? (sigma_g2 = Float64(snp.sigma_g2), sigma_e2 = Float64(snp.sigma_e2)) : vc
    converged = reml ? snp.converged === true : true
    beta, fnames = Float64.(collect(snp.beta)), _fixed_names(payload)
    bv = (id = String.(_vec(_pget(payload, :ids))), value = Float64.(gebv))
    effects = Float64.(collect(snp.marker_effects))
    labels = _phas(payload, :marker_names) && _pget(payload, :marker_names) !== nothing && length(_vec(_pget(payload, :marker_names))) == length(effects) ?
        String.(_vec(_pget(payload, :marker_names))) : string.(1:length(effects))
    p = Float64.(collect(snp.p))
    result = (
        variance_components = (component = ["genomic", "residual"], estimate = [vcs.sigma_g2, vcs.sigma_e2]),
        heritability = (term = ["genomic"], estimate = [vcs.sigma_g2 / (vcs.sigma_g2 + vcs.sigma_e2)]),
        breeding_values = bv,
        fixed_effects = length(beta) == length(fnames) ? _route_named(fnames, beta) : (names = nothing, values = beta),
        marker_effects = (marker = labels, effect = effects),
        marker_allele_frequencies = p,
        marker_variance_explained = _marker_variance_explained(effects, Mrec, labels, p),
        random_effects = (genomic = bv,),
        predictions = NamedTuple{(Symbol(".fitted"),)}((Float64.(fitted),)),
        nobs = length(y),
        loglik = reml ? Float64(snp.loglik) : nothing,
        diagnostics = (target = "snp_blup", variance_components = reml ? "estimated_snp_blup_reml" : "supplied",
                       optimizer_status = !reml ? "not_run" : converged ? "converged" : "not_converged", n_markers = length(effects)),
        converged = converged)
    reml && (result = _with(result, :df, size(X, 2) + 2))
    spec = (method = reml ? "SNP-BLUP-REML" : String(_pget(payload, :method)), family = (family = String(_pget(payload, :family)), link = "identity"), target = "snp_blup")
    return (native = snp, result = result, spec = spec, warnings = String[])
end

# ---- fit_payload ------------------------------------------------------------------------------------

"""
    fit_payload(payload, target::Symbol; engine_control = (;), se_method = :ai)
        -> (native, result, spec, warnings)

Send a parsed model to the engine call R would make for `target` and return R's result list.
`target = :fit` is R's default engine (`engine = "fit"`): the AI-REML animal model with
100 iterations. Unknown or unused `engine_control` keys are errors that list the valid ones.
`native` is the engine's own fit object; `result` has the keys, labels and column order of R's
`fit\$result`; `warnings` are the texts R would warn with.
"""
function fit_payload(payload, target::Symbol; engine_control = (;), se_method = :ai)
    se = _validate_se_method(se_method)
    ec = _control_dict(engine_control)
    if target === :fit
        ignored = [k for k in (:target, :variance_components) if haskey(ec, k)]
        isempty(ignored) || _plain_error("`engine = \"fit\"` does not use `engine_control` ",
            join(string.("`", ignored, "`"), ", "), ". The default path fits by AI-REML (or the dense multivariate ",
            "fitter for `cbind()`) and would ignore that key. Use `engine = \"julia\"` to set `target` or ",
            "`variance_components`, or omit it.")
        return _route_sparse_ai(payload, ec, se, :ai_reml; default_iterations = 100)
    end
    target in _ROUTE_TARGETS || _unsupported("`engine_control\$target` must be one of ",
        join(string.("\"", _ROUTE_TARGETS, "\""), ", "), ".")
    _check_honoured(ec, target)
    target === :fit_animal_model && return _route_fit_animal_model(payload, ec)
    target === :sparse_reml && return _route_sparse_ai(payload, ec, se, :sparse_reml; default_iterations = 1000)
    target === :ai_reml && return _route_sparse_ai(payload, ec, se, :ai_reml; default_iterations = 100)
    target === :repeatability && return _route_repeatability(payload, ec, se)
    target === :two_effect && return _route_two_effect(payload, ec)
    target === :multi_effect && return _route_multi_effect(payload, ec)
    target in (:genomic, :single_step, :relmat, :precision) && return _route_genomic(payload, ec, se, target)
    target in (:henderson_mme, :metafounder) && return _route_henderson(payload, ec, target)
    target in (:single_step_construct, :metafounder_single_step) && return _route_single_step_construct(payload, ec, target)
    target === :snp_blup && return _route_snp_blup(payload, ec)
    target === :direct_maternal && return _route_direct_maternal(payload, ec)
    _unsupported("target `", target, "` is not routed yet.")
end

# ---- resolve_target ---------------------------------------------------------------------------------

# Which targets fit a second random effect (R: hs_effect_targets).
const _EFFECT_TARGETS = Dict{Symbol,Vector{Symbol}}(
    :permanent => [:repeatability, :multivariate_repeatability], :common_env => [:two_effect],
    :maternal_genetic => [:two_effect, :direct_maternal], :iid_effects => [:multi_effect],
    :metafounder => [:metafounder], :genomic => [:genomic, :snp_blup],
    :single_step => [:single_step, :single_step_construct, :metafounder_single_step],
    :relmat => [:relmat], :precision => [:precision])

_nt(x, k, default) = x === nothing ? default : (_hasprop(x, k) ? getproperty(x, k) : default)

"""
    resolve_target(spec_summary, control) -> Symbol

Pick the engine target as R does. `spec_summary` has `random` (effect names, `:animal` first),
`multivariate`, `random_regression`, `family` and `reml`. `control` has `engine` ("fit" or "julia"),
`engine_control` and `se_method`. `engine = "fit"` gives `:fit`. With `engine = "julia"`, an
explicit `target` wins; else R's default `:fit_animal_model` where it fits; else the one valid
target; else an error listing the choices.
"""
function resolve_target(spec_summary, control)
    engine = String(_nt(control, :engine, "fit"))
    ec = _control_dict(_nt(control, :engine_control, nothing))
    random = Symbol.(collect(_nt(spec_summary, :random, [:animal])))
    extra = setdiff(random, [:animal])
    mv = _nt(spec_summary, :multivariate, false) === true
    rr = _nt(spec_summary, :random_regression, false) === true
    family = String(_nt(spec_summary, :family, "gaussian"))
    reml = _nt(spec_summary, :reml, true) === true
    permanent = :permanent in random
    if engine == "fit"
        for k in (:target, :variance_components)
            haskey(ec, k) && _plain_error("`engine = \"fit\"` does not use `engine_control` `", k, "`. ",
                "The default path fits by AI-REML (or the dense multivariate fitter for `cbind()`) and would ",
                "ignore that key. Use `engine = \"julia\"` to set `target` or `variance_components`, or omit it.")
        end
        rr && _unsupported("An `animal(rr(...) | id)` term needs `target = \"random_regression\"` with `engine = \"julia\"`.")
        reml || _unsupported("The v0.1 default fit path estimates variance components by REML ",
            "(average-information REML). ML estimation (`REML = FALSE`) is not yet implemented on the fit path; use `REML = TRUE` (the default).")
        if !isempty(extra) && !(mv && permanent)
            _unsupported("The `", extra[1], "` model is experimental and opt-in; the default `engine = \"fit\"` ",
                "path fits the single-effect Gaussian animal model only. Use `engine = \"julia\"` with `target = \"",
                _EFFECT_TARGETS[extra[1]][1], "\"`.")
        end
        return :fit
    end
    engine == "julia" || _plain_error("`engine` must be \"fit\", \"julia\" or \"validate\".")
    explicit = haskey(ec, :target)
    if explicit
        t = ec[:target]
        (t isa AbstractString && !ismissing(t)) || _plain_error("`engine_control\$target` must be a single string.")
        t in ("matrix_free", "matrix_free_reml", "matfree", "matrix_free_mc_em_reml") &&
            _unsupported("`engine_control\$target = \"", t, "\"` is not an R bridge target. The engine's matrix-free REML fitter ",
                "(V1-MATFREE-REML) stays engine-only for experimental 0.9.0. Closest live R paths: `target = \"ai_reml\"` / ",
                "`\"sparse_reml\"` for the univariate animal model, or `target = \"multi_effect\"` / `\"repeatability\"` ",
                "with `scale_method = \"auto\"` for the related experimental large-scale Monte-Carlo route. public_covered_count stays 7.")
        Symbol(t) in _ROUTE_TARGETS || _unsupported("`engine_control\$target` must be one of ",
            join(string.("\"", _ROUTE_TARGETS, "\""), ", "), ".")
        target = Symbol(t)
    else
        target = _default_target(extra, mv, rr, family, permanent)
    end
    # R: a multivariate response with the animal-model target auto-selects the multivariate target.
    if mv && target === :fit_animal_model
        target = permanent ? :multivariate_repeatability : :multivariate
    end
    mv && permanent && target === :multivariate && (target = :multivariate_repeatability)
    if mv && !(target in (:multivariate, :multivariate_repeatability))
        _unsupported("A `cbind(...)` multivariate response requires the multivariate Julia engine path; the `", target,
            "` target fits a univariate response.")
    end
    if target in (:multivariate, :multivariate_repeatability) && !mv
        _unsupported("`target = \"", target, "\"` requires a `cbind(trait1, trait2, ...)` response with `animal(1 | id, pedigree = ped)`.")
    end
    target === :multivariate_repeatability && !permanent &&
        _unsupported("`target = \"multivariate_repeatability\"` requires `cbind(...) ~ ... + animal(1 | id, pedigree = ped) + permanent(1 | id)`.")
    rr && target !== :random_regression && _unsupported("An `animal(rr(...) | id)` random-regression term requires the opt-in ",
        "`target = \"random_regression\"` Julia engine path. The `", target, "` target fits a random-intercept response.")
    target === :random_regression && !rr && _unsupported("`target = \"random_regression\"` requires an ",
        "`animal(rr(covariate, order = k) | id, pedigree = ped)` term in the formula.")
    supplied = target === :snp_blup && haskey(ec, :variance_components) && ec[:variance_components] !== nothing
    exempt = target in (:henderson_mme, :metafounder) || supplied
    reml || exempt || _unsupported("ML estimation (`REML = FALSE`) is not implemented; the v0.1 fit path estimates variance components by REML. Use `REML = TRUE`.")
    if !isempty(extra)
        allowed = _EFFECT_TARGETS[extra[1]]
        target in allowed || _unsupported("The formula has a ", extra[1] === :iid_effects ? "bare `(1 | group)` i.i.d. random" : string("`", extra[1], "(...)`"),
            " term, so it needs `target = \"", allowed[1], "\"`", length(allowed) > 1 ? string(" (or \"", allowed[2], "\")") : "",
            ". The `", target, "` target fits the single additive-genetic effect only.")
    end
    _check_honoured(ec, target)
    return target
end

# No explicit target: R's default `fit_animal_model` where the model allows it, else the one
# target that does, else an error listing the choices.
function _default_target(extra, mv, rr, family, permanent)
    mv && return permanent ? :multivariate_repeatability : :multivariate
    rr && return :random_regression
    family == "gaussian" || return :nongaussian
    isempty(extra) && return :fit_animal_model
    choices = _EFFECT_TARGETS[extra[1]]
    mv || (choices = filter(!=(:multivariate_repeatability), choices))
    length(choices) == 1 && return choices[1]
    _unsupported("The `", extra[1], "` model can be fitted by more than one target: ",
        join(string.("\"", choices, "\""), ", "), ". Set `engine_control = list(target = ...)` to choose one.")
end
