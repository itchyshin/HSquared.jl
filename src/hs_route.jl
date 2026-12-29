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
    for k in (:initial, :variance_components)
        values_ = _ctl(d, k, nothing)
        values_ isa Union{NamedTuple,AbstractDict} && any(v -> v === nothing || v isa Union{Missing,AbstractString,Symbol,Bool}, values(values_)) &&
            _plain_error("`", k, "` variance values must be positive and finite.")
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
_fixed_names(payload) = String.(_vec(_pget(_pget(payload, :metadata), :fixed_colnames)))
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
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be), bridge_errors = be.errors)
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
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be), bridge_errors = be.errors)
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
    return (native = fit, result = result, spec = spec, warnings = vcat(warns, _bridge_warnings(be)), bridge_errors = be.errors)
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
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be), bridge_errors = be.errors)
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
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be), bridge_errors = be.errors)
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
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be), bridge_errors = be.errors)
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
           precision_fingerprint = s(:precision_fingerprint), construction_fingerprint = s(:construction_fingerprint))
    (!ismissing(out.relationship_source) && out.relationship_source in ("markers", "supplied_Ginv")) ||
        _plain_error("Internal bridge error: genomic provenance source must be exactly `markers` or `supplied_Ginv`.")
    markers = out.relationship_source == "markers"
    req = markers ? [out.id_order_fingerprint, out.precision_fingerprint, out.marker_content_fingerprint, out.kernel_fingerprint] :
                    [out.id_order_fingerprint, out.precision_fingerprint]
    all(x -> !ismissing(x) && occursin(r"^[0-9a-f]{64}$", x), req) ||
        _plain_error("Internal bridge error: genomic provenance fingerprints must be lowercase SHA-256 values.")
    # Optional, as in R: an engine without this field gives `missing`.
    markers && !ismissing(out.construction_fingerprint) && !occursin(r"^[0-9a-f]{64}$", out.construction_fingerprint) &&
        _plain_error("Internal bridge error: the genomic construction fingerprint must be a lowercase SHA-256 value.")
    if markers
        ok = !ismissing(out.relationship_method) && !ismissing(out.allele_frequency_source) && !ismissing(out.ridge) &&
             !ismissing(out.scale_denominator) && out.relationship_method == "vanraden1" && out.allele_frequency_source == "sample" &&
             isapprox(out.ridge, 0.01) && isfinite(out.scale_denominator) && out.scale_denominator > 0 && isequal(out.relationship_scale, "K_lambda")
        ok || _plain_error("Internal bridge error: marker provenance does not match the frozen VanRaden-1/sample-p/ridge-0.01 contract.")
    else
        ok = all(ismissing, (out.relationship_method, out.allele_frequency_source, out.ridge, out.scale_denominator,
                             out.marker_content_fingerprint, out.kernel_fingerprint, out.construction_fingerprint)) && isequal(out.relationship_scale, "inverse_of_supplied_precision")
        ok || _plain_error("Internal bridge error: supplied-Ginv provenance must leave its construction method, allele frequencies, ridge, denominator, kernel, and construction fingerprint unknown.")
    end
    return out
end

_rename_col(col, from, to) = [x == from ? to : x for x in col]
_drop(nt::NamedTuple, ks...) = Base.structdiff(nt, NamedTuple{ks}(ntuple(_ -> 0, length(ks))))

# R constructs Z and the marker matrix in payload order and then strips
# dimnames. A Julia caller can also supply HSMatrix objects. Match their
# axes before either sparse() or Matrix() discards those names.
function _marker_keys(keys, n, field)
    v = _vec(keys)
    length(v) == n || _plain_error("`", field, "` must have ", n, " entries.")
    any(_isna, v) && _plain_error("`", field, "` must not contain missing labels.")
    names = _name_text.(v)
    (any(isempty, names) || !allunique(names)) &&
        _plain_error("`", field, "` must have unique, nonempty labels.")
    return names
end

function _marker_order(source, wanted, field)
    (source === nothing || source == wanted) && return Colon()
    labels = _marker_keys(source, length(wanted), field)
    order = indexin(wanted, labels)
    any(isnothing, order) && _plain_error("`", field, "` must match the payload labels exactly.")
    return Int.(order)
end

# The R payload assigns exactly one animal to each record. In particular,
# centering Z*M and multiplying Z by centered M agree only if Z*1 = 1.
function _check_marker_incidence(Z::SparseMatrixCSC)
    seen = falses(size(Z, 1))
    msg = "`Z` must assign one animal per record with a single 1 in each row."
    rows = rowvals(Z)
    for (i, value) in enumerate(nonzeros(Z))
        value isa Real || _plain_error(msg)
        iszero(value) && continue
        row = rows[i]
        isone(value) && !seen[row] || _plain_error(msg)
        seen[row] = true
    end
    all(seen) || _plain_error(msg)
end

function _marker_design(payload, n)
    M, Z = _pget(payload, :markers), _pget(payload, :Z)
    M isa AbstractMatrix && !isempty(M) || _plain_error("`markers` must be a nonempty matrix.")
    q, m = size(M)
    ids = _marker_keys(_pget(payload, :ids), q, "ids")
    Z isa AbstractMatrix && size(Z) == (n, q) ||
        _plain_error("`Z` must have one row per record and one column per genotyped animal.")
    rows = _marker_order(M isa HSMatrix ? M.rownames : nothing, ids, "markers row names")
    animals = _marker_order(Z isa HSMatrix ? Z.colnames : nothing, ids, "Z column names")
    columns = M isa HSMatrix ? M.colnames : nothing
    names = _has_payload_field(payload, :marker_names) ? _pget(payload, :marker_names) : columns
    names = names === nothing ? nothing : _marker_keys(names, m, "marker_names")
    loci = _marker_order(columns, names, "markers column names")

    # R's unlabelled matrices are already aligned. Keep sparse incidence
    # matrices sparse, including columns for animals with no observations.
    design = _sparse(animals isa Colon ? Z : Z[:, animals])
    _check_marker_incidence(design)
    all(x -> x isa Real && !(x isa Bool) && 0 <= x <= 2, M) ||
        _plain_error("`markers` must contain only finite, non-missing dosages in [0, 2].")
    aligned = rows isa Colon && loci isa Colon ? M : view(M, rows, loci)
    return (; ids, Z = design, markers = Matrix{Float64}(aligned), marker_names = names)
end

function _route_genomic(payload, ec, se::Symbol, rel::Symbol)
    initial = _validate_initial_variances(_ctl(ec, :initial, (sigma_a2 = 1.0, sigma_e2 = 1.0)))
    iterations = _validate_iterations(_ctl(ec, :iterations, 100))
    from_markers = _phas(payload, :relationship_source) && _pget(payload, :relationship_source) == "markers"
    (_phas(payload, :Ginv) && _pget(payload, :Ginv) !== nothing) || from_markers ||
        _plain_error("Internal bridge error: the genomic payload is missing its `Ginv`.")
    from_markers && !(_phas(payload, :markers) && _pget(payload, :markers) !== nothing) &&
        _plain_error("Internal bridge error: the genomic payload is missing its `markers`.")
    be = _BridgeErrors()
    y, X = Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X))
    relname = String(rel)
    if from_markers
        (; ids, Z, markers, marker_names) = _marker_design(payload, length(y))
        cons = _genomic_activation_construction(markers, ids; marker_names, ridge = Float64(_pget(payload, :ridge)))
        Ginvs, prov, kernel = sparse(cons.Q), cons.provenance, cons.K
    else
        ids, Z = String.(_vec(_pget(payload, :ids))), _sparse(_pget(payload, :Z))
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
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be), bridge_errors = be.errors)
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
    return (native = fit, result = result, spec = _spec_of(payload, String(target)), warnings = _bridge_warnings(be), bridge_errors = be.errors)
end

function _route_snp_blup(payload, ec)
    (_has_payload_field(payload, :relationship_source) && _pget(payload, :relationship_source) == "markers" &&
        _has_payload_field(payload, :markers)) ||
        _plain_error("Internal bridge error: SNP-BLUP requires a marker-matrix genomic payload.")
    supplied = _ctl(ec, :variance_components, nothing)
    vc = supplied === nothing ? nothing : _validate_supplied(_as_dict(supplied), [:sigma_g2, :sigma_e2], "snp_blup")
    y, X = Float64.(_pget(payload, :y)), Matrix{Float64}(_pget(payload, :X))
    (; ids, Z, markers, marker_names) = _marker_design(payload, length(y))
    # SNP-BLUP fits record-weighted frequencies. Reuse those frequencies
    # for every animal, including ones with no phenotype.
    Mrec = Z * markers
    snp = _julia_fit(_DENSE_SCALE_HINT) do
        vc === nothing ? fit_snp_blup_reml(y, X, Mrec) : fit_snp_blup(y, X, Mrec, vc.sigma_g2, vc.sigma_e2)
    end
    Wind = centered_markers(markers; allele_frequencies = snp.p).W
    gebv = Wind * snp.marker_effects
    fitted = X * snp.beta .+ snp.gebv
    reml = vc === nothing
    vcs = reml ? (sigma_g2 = Float64(snp.sigma_g2), sigma_e2 = Float64(snp.sigma_e2)) : vc
    converged = reml ? snp.converged === true : true
    beta, fnames = Float64.(collect(snp.beta)), _fixed_names(payload)
    bv = (id = ids, value = Float64.(gebv))
    effects = Float64.(collect(snp.marker_effects))
    labels = marker_names === nothing ? string.(eachindex(effects)) : marker_names
    p = Float64.(collect(snp.p))
    result = (
        variance_components = (component = ["genomic", "residual"], estimate = [vcs.sigma_g2, vcs.sigma_e2]),
        heritability = (term = ["genomic"], estimate = [vcs.sigma_g2 / (vcs.sigma_g2 + vcs.sigma_e2)]),
        breeding_values = bv,
        fixed_effects = length(beta) == length(fnames) ? _route_named(fnames, beta) : (names = nothing, values = beta),
        marker_effects = (marker = labels, effect = effects),
        marker_allele_frequencies = p,
        marker_variance_explained = snp_blup_variance_explained(effects, Mrec;
            marker_labels = labels, allele_frequencies = p),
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

# ---- multivariate (R: hs_fit_julia_multivariate_payload / hs_normalize_multivariate_result) -------------

_has_payload_field(payload, k::Symbol) = _phas(payload, k) && _pget(payload, k) !== nothing

# R's `hs_y_matrix_for_julia`: a numeric matrix, NA as NaN.
_ymatrix(Y) = Float64[(ismissing(v) || v === nothing) ? NaN : Float64(v) for v in Y] |> v -> reshape(v, size(Y))

# R: hs_validate_genetic_structure_control. Returns the structure name.
function _validate_genetic_structure(ec::Dict{Symbol,Any}, target::Symbol)
    value = _ctl(ec, :genetic_structure, nothing)
    value === nothing && return "unstructured"
    (value isa AbstractString && !ismissing(value)) ||
        _plain_error("`engine_control\$genetic_structure` must be a single string.")
    value = String(value)
    value in ("unstructured", "diagonal", "lowrank", "factor_analytic") ||
        _unsupported("`engine_control\$genetic_structure` must be one of \"unstructured\", \"diagonal\", \"lowrank\", or \"factor_analytic\".")
    target === :multivariate ||
        _unsupported("`engine_control\$genetic_structure` is only planned for the `target = \"multivariate\"` bridge. ",
            "Remove `genetic_structure`, or use `target = \"multivariate\"` with a `cbind(...)` response.")
    rank = _ctl(ec, :rank, nothing)
    if rank !== nothing
        ok = rank isa Real && !(rank isa Bool) && isfinite(rank) && rank >= 1 && rank == floor(rank)
        ok || _plain_error("`engine_control\$rank` must be a single positive integer.")
    end
    if value == "lowrank"
        _unsupported("`genetic_structure = \"lowrank\"` is planned, not activated on the R bridge. ",
            "Use `\"unstructured\"`, `\"diagonal\"`, or the bounded four-trait rank-one `\"factor_analytic\"` opt-in.")
    end
    if value == "factor_analytic"
        (rank !== nothing && Int(rank) == 1) ||
            _unsupported("The R `genetic_structure = \"factor_analytic\"` opt-in requires `engine_control\$rank = 1L` (rank = 1); higher ranks remain closed.")
    elseif rank !== nothing
        _unsupported("`engine_control\$rank` is only used with the bounded `genetic_structure = \"factor_analytic\"` opt-in; ",
            "remove `rank` for unstructured or diagonal G0.")
    end
    return value
end

# R: hs_validate_initial_covariance
function _validate_initial_covariance(x, name::AbstractString, nt::Int)
    m = try
        x isa AbstractMatrix ? Matrix{Float64}(x) : x isa Real ? fill(Float64(x), 1, 1) : nothing
    catch
        nothing
    end
    (m !== nothing && size(m) == (nt, nt)) ||
        _plain_error("`", name, "` must be a numeric ", nt, " x ", nt, " covariance matrix.")
    all(isfinite, m) || _plain_error("`", name, "` must contain only finite values.")
    denom = sum(abs, m)
    (denom == 0 ? 0.0 : sum(abs, m .- m') / denom) <= 1e-8 || _plain_error("`", name, "` must be symmetric.")
    pd = isposdef(Symmetric((m .+ m') ./ 2))
    pd || _plain_error("`", name, "` must be positive definite.")
    return m
end

_named_keys(x) = x === nothing ? Symbol[] : Symbol.(collect(keys(x)))

# R: hs_validate_multivariate_initial. `nothing` means the identity matrices.
function _validate_mv_initial(initial, nt::Int, gs::AbstractString)
    initial === nothing && (initial = (G0 = Matrix{Float64}(I, nt, nt), R0 = Matrix{Float64}(I, nt, nt)))
    nms = _named_keys(initial)
    (initial isa Union{NamedTuple,AbstractDict} && :G0 in nms && :R0 in nms) ||
        _plain_error("`initial` for the multivariate target must be a named list with `G0` and `R0` covariance matrices.")
    if gs == "factor_analytic"
        unsupported = setdiff(nms, [:G0, :R0])
        isempty(unsupported) || _unsupported("FA `initial` currently accepts only `G0` and `R0`; ",
            join(string.("`", unsupported, "`"), ", "), " would otherwise be silently ignored. Remove those fields.")
    end
    G0 = _validate_initial_covariance(initial[:G0], "initial\$G0", nt)
    R0 = _validate_initial_covariance(initial[:R0], "initial\$R0", nt)
    return (G0 = G0, R0 = R0)
end

# R: hs_validate_covariance_correlation
function _validate_covariance_correlation(cov::Matrix{Float64}, cor::Matrix{Float64}, label::AbstractString; allow_semidefinite::Bool = false)
    all(isfinite, cov) || _plain_error(label, " covariance contains non-finite values.")
    n = size(cov, 1)
    mv = diag(cov)
    (all(isfinite, mv) && all(>(0), mv)) || _plain_error(label, " covariance must have positive marginal variances.")
    sd = sqrt.(mv)
    sc = cov ./ sd ./ sd'
    all(isfinite, sc) || _plain_error(label, " covariance has invalid scaled geometry.")
    ctol = 100 * eps() * n * max(1.0, maximum(abs, sc))
    maximum(abs, sc .- sc') > ctol && _plain_error(label, " covariance must be symmetric.")
    sym = sc .+ (sc' .- sc) ./ 2
    ev = eigvals(Symmetric(sym))
    etol = 100 * eps() * n * max(1.0, maximum(abs, ev))
    minimum(ev) < -etol && _plain_error(label, " covariance must be positive semidefinite.")
    (!allow_semidefinite && minimum(ev) <= 0) && _plain_error(label, " covariance must be positive definite.")
    all(isfinite, cor) || _plain_error(label, " correlation contains non-finite values.")
    maximum(abs, cor .- cor') > 100 * eps() * n * maximum(abs, cor) && _plain_error(label, " correlation must be symmetric.")
    ctol2 = 100 * eps() * n
    maximum(abs, diag(cor) .- 1) > ctol2 && _plain_error(label, " correlation must have a unit diagonal.")
    maximum(abs, cor) > 1 + ctol2 && _plain_error(label, " correlation entries must be between -1 and 1.")
    maximum(abs, cor .- sym) > ctol2 && _plain_error(label, " correlation is inconsistent with ", label, " covariance.")
    return true
end

_long_matrix(M, ids, traits) = (id = repeat(String.(ids), length(traits)), trait = repeat(String.(traits), inner = length(ids)), value = Float64.(vec(M)))
_labelled(M, traits) = HSMatrix(Matrix{Float64}(M), traits, traits)
_trait_names(payload, nt) = begin
    tn = _phas(payload, :metadata) && _hasprop(_pget(payload, :metadata), :trait_names) ? _pget(_pget(payload, :metadata), :trait_names) : nothing
    tn === nothing ? ["trait$(i)" for i in 1:nt] : String.(_vec(tn))
end

# Genetic-correlation and PCA plot data (R: hs_julia_attach_multivariate_plot_data + hs_attach_multivariate_plot_data).
function _mv_plot_data(fit, traits, be::_BridgeErrors)
    out = NamedTuple()
    g = _guard(() -> genetic_correlation_plot_data(fit.genetic_covariance; traits = String.(collect(fit.traits)),
        heritabilities = collect(Float64, fit.heritability)), be, "genetic_correlation_plot_data")
    if g !== nothing && g.genetic_correlations isa AbstractMatrix && size(g.genetic_correlations, 1) == size(g.genetic_correlations, 2)
        tn = String.(collect(g.traits))
        length(tn) == size(g.genetic_correlations, 1) || (tn = ["trait_$(i)" for i in 1:size(g.genetic_correlations, 1)])
        d = (traits = tn, genetic_correlations = HSMatrix(Matrix{Float64}(g.genetic_correlations), tn, tn),
             rotation_invariant = g.rotation_invariant === true)
        g.heritabilities !== nothing && length(g.heritabilities) == length(tn) && (d = _with(d, :heritabilities, Float64.(collect(g.heritabilities))))
        out = _with(out, :genetic_correlation_plot_data, d)
    end
    p = _guard(() -> genetic_pca_plot_data(fit.genetic_covariance), be, "genetic_pca_plot_data")
    if p !== nothing
        ev = Float64.(collect(p.eigenvalues))
        d = (eigenvalues = ev, rotation_invariant = p.rotation_invariant === true,
             is_eigenstructure_not_loadings = p.is_eigenstructure_not_loadings === true)
        _hasprop(p, :variance_explained) && length(p.variance_explained) == length(ev) && (d = _with(d, :variance_explained, Float64.(collect(p.variance_explained))))
        _hasprop(p, :axis_labels) && length(p.axis_labels) == length(ev) && (d = _with(d, :axis_labels, String.(collect(p.axis_labels))))
        out = _with(out, :genetic_pca_plot_data, d)
    end
    return out
end

# R: hs_warn_cbind_experimental_once. R warns once a session; the caller decides about "once".
const _CBIND_WARNING = "This cbind() model fitted; multivariate is covered at validation scale (experimental).\nReport point estimates for t=2 unstructured G0/R0 only; intervals are not coverage-calibrated."
const _MV_CAVEAT = "Experimental dense validation-scale path; the Julia engine inverts Ainv internally, so deep-inbreeding/high-condition-number pedigrees remain a twin-side hardening item."
const _FA_CAVEAT = "At four traits, rank-one FA is locally identifiable up to sign only for a regular loading pattern with sufficiently nonzero entries. Sparse or weak loadings and boundary fits can leave Psi poorly identified. Interpret G, genetic correlations, and Psi cautiously; no loadings or standard errors are reported."

_nan_or(x) = x === nothing ? NaN : Float64(x)

function _fa_start_fields(fit, nt::Int, traits)
    fa = fit.fa_start_diagnostics
    st = fa.starts
    names_ = String.([s.name for s in st])
    n = Int(fa.starts_attempted)
    (length(names_) == n && n >= 1 && length(unique(names_)) == n && all(!isempty, names_)) ||
        _plain_error("FA start vectors must have the same length as `fa_start_starts_attempted`.")
    selected = String(fa.selected_start)
    selected in names_ || _plain_error("FA selected start must name one of the returned starts.")
    valid = Bool[s.valid for s in st]
    valid[findfirst(==(selected), names_)] || _plain_error("FA selected start must be valid.")
    loglik = Float64[_nan_or(s.loglik) for s in st]
    minu = Float64[_nan_or(s.minimum_uniqueness) for s in st]
    floord = Float64[_nan_or(s.uniqueness_floor_distance) for s in st]
    its = Int[Int(s.iterations) for s in st]
    conv = Bool[s.converged for s in st]
    all(i -> !valid[i] || (isfinite(loglik[i]) && isfinite(minu[i]) && isfinite(floord[i])), 1:n) ||
        _plain_error("Valid FA starts must have finite numeric diagnostics.")
    return (
        fa_start_strategy = String(fa.strategy), fa_start_starts_attempted = n, fa_start_selected_start = selected,
        fa_start_objective_range = _nan_or(fa.objective_range),
        fa_start_g_relative_disagreement = _nan_or(fa.g_relative_disagreement),
        fa_start_r_relative_disagreement = _nan_or(fa.r_relative_disagreement),
        fa_start_better_nonconverged_start = fa.better_nonconverged_start === true,
        fa_start_minimum_uniqueness = Float64(fa.minimum_uniqueness),
        fa_start_uniqueness_floor_distance = Float64(fa.uniqueness_floor_distance),
        fa_start_near_uniqueness_floor = fa.near_uniqueness_floor === true,
        fa_start_loglik = loglik, fa_start_valid = valid, fa_start_converged = conv, fa_start_iterations = its,
        fa_start_minimum_uniqueness_by_start = minu, fa_start_uniqueness_floor_distance_by_start = floord,
        fa_start_starts = (name = names_, loglik = loglik, valid = valid, converged = conv, iterations = its,
                           minimum_uniqueness = minu, uniqueness_floor_distance = floord))
end

function _route_multivariate(payload, ec, gs::String; message_target::Symbol = :multivariate)
    _has_payload_field(payload, :Y) && _pget(payload, :Y) isa AbstractMatrix ||
        _plain_error("Internal bridge error: the multivariate payload is missing its `Y` response matrix.")
    _has_payload_field(payload, :pedigree) ||
        _plain_error("Internal bridge error: the multivariate target requires a pedigree animal-model payload.")
    Y = _ymatrix(_pget(payload, :Y))
    nt = size(Y, 2)
    initial = _ctl(ec, :initial, nothing)
    (gs != "factor_analytic" || initial !== nothing) && (initial = _validate_mv_initial(initial, nt, gs))
    iterations = _validate_iterations(_ctl(ec, :iterations, 2000))
    mdc = _validate_max_dense_cells(_ctl(ec, :max_dense_cells, 1e6))
    traits = _trait_names(payload, nt)
    rank = _ctl(ec, :rank, nothing)
    be = _BridgeErrors()
    X, Z = Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    ids_payload = String.(_vec(_pget(payload, :ids)))
    ped = nothing; Ainv = nothing
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        pd = _pget(payload, :pedigree)
        ped = normalize_pedigree(String.(_pget(pd, :id)), _parent_for_julia(_pget(pd, :sire)), _parent_for_julia(_pget(pd, :dam)))
        string.(ped.ids) == ids_payload || error("Multivariate pedigree ID order changed across bridge")
        Ainv = pedigree_inverse(ped)
        kw = (initial = initial, iterations = iterations, max_dense_cells = Int(mdc), ids = ped.ids, traits = traits,
              genetic_structure = Symbol(gs))
        gs == "factor_analytic" && (kw = merge(kw, (rank = Int(rank),)))
        fit_multivariate_reml(Y, X, Z, Ainv; kw...)
    end
    structured = nothing
    if fit.genetic_structure == :factor_analytic
        structured = structured_genetic_payload(fit)
    end
    mvse = nothing
    if fit.genetic_structure == :unstructured
        mvse = _guard(() -> multivariate_covariance_standard_errors(fit, Y, X, Z, Ainv), be, "multivariate_covariance_standard_errors")
    end
    plots = _mv_plot_data(fit, traits, be)
    result = _normalize_multivariate(fit, structured, mvse, plots, payload, Y, traits)
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = "multivariate")
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be), bridge_errors = be.errors)
end

function _normalize_multivariate(fit, structured, mvse, plots, payload, Y, expected_traits)
    gstruct = String(fit.genetic_structure)
    traits = String.(collect(fit.traits))
    if gstruct == "factor_analytic"
        (hasproperty(fit, :traits) && hasproperty(fit.breeding_values, :traits) && hasproperty(fit.breeding_values, :ids)) ||
            _plain_error("Julia factor-analytic result is missing required order metadata: traits, breeding_traits, breeding_ids.")
    end
    traits == expected_traits || _plain_error("Julia multivariate result has a different trait order from the payload.")
    String.(collect(fit.breeding_values.traits)) == traits ||
        _plain_error("Julia breeding values have a different breeding-trait order from the covariance result.")
    nt = length(traits)
    fnames = _fixed_names(payload)
    expected_ids = String.(_vec(_pget(payload, :ids)))
    ids = String.(collect(fit.breeding_values.ids))
    (length(expected_ids) > 0 && ids != expected_ids) &&
        _plain_error("Julia breeding values have a different pedigree ID order from the payload.")
    mat(x, nr, nc, label) = begin
        out = Matrix{Float64}(x)
        size(out) == (nr, nc) || (length(out) == nr * nc ? (out = reshape(vec(out), nr, nc)) :
            _plain_error("The Julia multivariate result returned ", label, " with unexpected dimensions."))
        out
    end
    G0 = mat(fit.genetic_covariance, nt, nt, "genetic covariance")
    R0 = mat(fit.residual_covariance, nt, nt, "residual covariance")
    Gcor = mat(fit.genetic_correlation, nt, nt, "genetic correlation")
    Rcor = mat(fit.residual_correlation, nt, nt, "residual correlation")
    _validate_covariance_correlation(G0, Gcor, "genetic")
    _validate_covariance_correlation(R0, Rcor, "residual")
    beta = mat(fit.beta, length(fnames), nt, "fixed effects")
    fixed_effects = (term = repeat(fnames, nt), trait = repeat(traits, inner = length(fnames)), estimate = vec(beta))
    bv = _long_matrix(mat(fit.breeding_values.values, length(ids), nt, "breeding values"), ids, traits)
    converged = fit.converged === true
    p = size(_pget(payload, :X), 2)
    n_genetic_params = hasproperty(fit, :n_genetic_params) ? Int(fit.n_genetic_params) :
        gstruct == "diagonal" ? nt :
        gstruct == "factor_analytic" ? nt * (Int(structured.genetic_rank) + 1) : nt * (nt + 1) ÷ 2
    n_cov = n_genetic_params + nt * (nt + 1) ÷ 2
    nobs = count(!isnan, Y)
    fa = gstruct == "factor_analytic"
    diag_ = (target = "multivariate", variance_components = "estimated_multivariate_reml",
        optimizer_status = converged ? "converged" : "not_converged", iterations = Int(fit.iterations), n_traits = nt,
        n_records = size(Y, 1), n_observed_trait_records = nobs, dense_validation_path = true,
        conditioning_caveat = _MV_CAVEAT, genetic_structure = gstruct,
        genetic_rank = fa ? Int(structured.genetic_rank) : nothing, identifiability_caveat = fa ? _FA_CAVEAT : nothing)
    result = (
        variance_components = (component = repeat(["genetic", "residual"], inner = nt), trait = repeat(traits, 2),
                               estimate = vcat(diag(G0), diag(R0))),
        heritability = (term = traits, trait = traits, estimate = Float64.(collect(fit.heritability))),
        genetic_covariance = _labelled(G0, traits), residual_covariance = _labelled(R0, traits),
        genetic_correlation = _labelled(Gcor, traits), residual_correlation = _labelled(Rcor, traits),
        breeding_values = bv, fixed_effects = fixed_effects, random_effects = (animal = bv,),
        nobs = nobs, converged = converged, diagnostics = diag_)
    if converged
        result = _with(result, :loglik, Float64(fit.loglik))
        result = _with(result, :df, p * nt + n_cov)
    end
    result = _with(result, :genetic_structure, gstruct)
    result = _with(result, :n_genetic_params, n_genetic_params)
    if fa
        String(structured.genetic_uniqueness_identification) == "not_assessed_by_fit" ||
            _plain_error("FA bridge result must declare `genetic_uniqueness_identification = 'not_assessed_by_fit'`.")
        psi = Float64.(collect(structured.genetic_uniqueness))
        (length(psi) == nt && all(isfinite, psi) && all(>(0), psi)) ||
            _plain_error("FA bridge result must contain positive `genetic_uniqueness` for every trait.")
        result = _with(result, :genetic_uniqueness, _route_named(traits, psi))
        d = _with(result.diagnostics, :genetic_uniqueness_identification, "not_assessed_by_fit")
        for (k, v) in pairs(_fa_start_fields(fit, nt, traits))
            d = _with(d, k, v)
        end
        result = _with(result, :diagnostics, d)
    end
    if !fa && mvse !== nothing
        result = _with(result, :covariance_standard_errors, (
            genetic_covariance = _labelled(mvse.genetic_covariance, traits), residual_covariance = _labelled(mvse.residual_covariance, traits),
            genetic_correlation = _labelled(mvse.genetic_correlation, traits), residual_correlation = _labelled(mvse.residual_correlation, traits),
            heritability = _route_named(traits, collect(mvse.heritability))))
    end
    for (k, v) in pairs(plots)
        result = _with(result, k, v)
    end
    return result
end

# ---- multivariate_repeatability (R: hs_fit_julia_multivariate_repeatability_payload) --------------------

# R: hs_validate_multivariate_repeatability_initial
function _validate_mvr_initial(initial, nt::Int)
    if initial === nothing
        eye = Matrix{Float64}(I, nt, nt)
        return (G0 = eye, P0 = copy(eye), R0 = copy(eye))
    end
    nms = _named_keys(initial)
    (initial isa Union{NamedTuple,AbstractDict} && all(k -> k in nms, (:G0, :P0, :R0))) ||
        _plain_error("`initial` for the multivariate_repeatability target must be a named list with `G0`, `P0`, and `R0` covariance matrices.")
    return (G0 = _validate_initial_covariance(initial[:G0], "initial\$G0", nt),
            P0 = _validate_initial_covariance(initial[:P0], "initial\$P0", nt),
            R0 = _validate_initial_covariance(initial[:R0], "initial\$R0", nt))
end

function _check_labels(value, expected, field)
    value === nothing && _plain_error("The Julia multivariate-repeatability result is missing `", field, "` labels.")
    labels = String.(collect(value))
    (any(isempty, labels) || length(unique(labels)) != length(labels)) &&
        _plain_error("The Julia multivariate-repeatability result `", field, "` labels must be unique, nonmissing and nonempty.")
    labels == expected || _plain_error("The Julia multivariate-repeatability result `", field, "` labels must match the request in the same order.")
    return labels
end

function _route_multivariate_repeatability(payload, ec)
    _has_payload_field(payload, :Y) && _pget(payload, :Y) isa AbstractMatrix ||
        _plain_error("Internal bridge error: the multivariate-repeatability payload is missing its `Y` response matrix.")
    _has_payload_field(payload, :pedigree) ||
        _plain_error("Internal bridge error: the multivariate-repeatability target requires a pedigree animal-model payload.")
    "permanent" in _random_block_names(payload) ||
        _plain_error("Internal bridge error: cbind() + permanent() payload is missing the iid `permanent` random-effects block.")
    Y = _ymatrix(_pget(payload, :Y))
    nt = size(Y, 2)
    user_initial = _ctl(ec, :initial, nothing) !== nothing
    initial = _validate_mvr_initial(_ctl(ec, :initial, nothing), nt)
    iterations = _validate_iterations(_ctl(ec, :iterations, 2000))
    mdc = _validate_max_dense_cells(_ctl(ec, :max_dense_cells, 1e6))
    traits = _trait_names(payload, nt)
    X, Z = Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    ped, Ainv, _ = _pedigree_parts(payload)
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        kw = (iterations = iterations, max_dense_cells = Int(mdc), ids = ped.ids, traits = traits)
        user_initial && (kw = merge((initial = initial,), kw))
        fit_multivariate_repeatability_reml(Y, X, Z, Ainv; kw...)
    end
    result = _normalize_mvr(fit, payload, Y, traits)
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = "multivariate_repeatability")
    return (native = fit, result = result, spec = spec, warnings = String[])
end

function _normalize_mvr(fit, payload, Y, expected_traits)
    expected_ids = String.(_vec(_pget(payload, :ids)))
    (length(expected_traits) != size(Y, 2) || any(isempty, expected_traits) || length(unique(expected_traits)) != length(expected_traits)) &&
        _plain_error("Internal bridge error: multivariate-repeatability request trait labels must be unique, nonmissing, nonempty and match Y's columns.")
    (isempty(expected_ids) || any(isempty, expected_ids) || length(unique(expected_ids)) != length(expected_ids)) &&
        _plain_error("Internal bridge error: multivariate-repeatability request animal IDs must be unique, nonmissing and nonempty.")
    traits = _check_labels(fit.traits, expected_traits, "traits")
    ids = _check_labels(fit.breeding_values.ids, expected_ids, "breeding_ids")
    pe_ids = _check_labels(fit.permanent_effects.ids, expected_ids, "pe_ids")
    _check_labels(fit.breeding_values.traits, expected_traits, "breeding_traits")
    _check_labels(fit.permanent_effects.traits, expected_traits, "pe_traits")
    nt = length(traits)
    fnames = _fixed_names(payload)
    mat(x, nr, nc, label) = begin
        out = Matrix{Float64}(x)
        size(out) == (nr, nc) || (length(out) == nr * nc ? (out = reshape(vec(out), nr, nc)) :
            _plain_error("The Julia multivariate result returned ", label, " with unexpected dimensions."))
        out
    end
    G0 = mat(fit.genetic_covariance, nt, nt, "genetic covariance")
    P0 = mat(fit.permanent_covariance, nt, nt, "permanent-environment covariance")
    R0 = mat(fit.residual_covariance, nt, nt, "residual covariance")
    Gc = mat(fit.genetic_correlation, nt, nt, "genetic correlation")
    Pc = mat(fit.permanent_correlation, nt, nt, "permanent-environment correlation")
    Rc = mat(fit.residual_correlation, nt, nt, "residual correlation")
    beta = mat(fit.beta, length(fnames), nt, "fixed effects")
    bv = _long_matrix(mat(fit.breeding_values.values, length(ids), nt, "breeding values"), ids, traits)
    pe = _long_matrix(mat(fit.permanent_effects.values, length(pe_ids), nt, "permanent-environment effects"), pe_ids, traits)
    converged = fit.converged === true
    p = size(_pget(payload, :X), 2)
    comps = String.(collect(fit.component_names))
    nobs = count(!isnan, Y)
    result = (
        variance_components = (component = repeat(comps, inner = nt), trait = repeat(traits, length(comps)),
                               estimate = vcat(diag(G0), diag(P0), diag(R0))),
        heritability = (term = traits, trait = traits, estimate = Float64.(collect(fit.heritability))),
        repeatability = (term = traits, trait = traits, estimate = Float64.(collect(fit.repeatability))),
        genetic_covariance = _labelled(G0, traits), permanent_covariance = _labelled(P0, traits), residual_covariance = _labelled(R0, traits),
        genetic_correlation = _labelled(Gc, traits), permanent_correlation = _labelled(Pc, traits), residual_correlation = _labelled(Rc, traits),
        breeding_values = bv, permanent_effects = pe,
        fixed_effects = (term = repeat(fnames, nt), trait = repeat(traits, inner = length(fnames)), estimate = vec(beta)),
        random_effects = (animal = bv, permanent = pe),
        nobs = nobs, converged = converged,
        diagnostics = (target = String(fit.estimator), variance_components = "estimated_multivariate_repeatability_reml",
            optimizer_status = converged ? "converged" : "not_converged", iterations = Int(fit.iterations), n_traits = nt,
            n_records = size(Y, 1), n_observed_trait_records = nobs, dense_validation_path = true,
            claim_level = "experimental", status = "experimental", component_names = comps))
    if converged
        result = _with(result, :loglik, Float64(fit.loglik))
        result = _with(result, :df, p * nt + 3 * nt * (nt + 1) ÷ 2)
    end
    return result
end

# ---- random_regression (R: hs_fit_julia_random_regression_payload) --------------------------------------

# R: hs_rr_response_scale -- the sample sd, or 1 when it is not a finite positive number.
function _rr_response_scale(y)
    length(y) > 1 || return 1.0
    s = sqrt(sum(abs2, y .- sum(y) / length(y)) / (length(y) - 1))
    return isfinite(s) && s > 0 ? s : 1.0
end

_unstandardize(t, lo, hi) = lo .+ (Float64.(t) .+ 1) .* (hi - lo) ./ 2

function _rr_plot_data(fit, rr, be::_BridgeErrors)
    out = NamedTuple()
    lo, hi = Float64(rr.lower), Float64(rr.upper)
    ts = collect(range(-1.0, 1.0; length = 25))
    K = fit.variance_components.K_g
    gv = _guard(() -> rr_genetic_variance_plot_data(K, ts; residual = fit.variance_components.sigma_e2), be, "rr_genetic_variance_plot_data")
    if gv !== nothing
        cov = _unstandardize(gv.covariate, lo, hi)
        val = Float64.(collect(gv.genetic_variance))
        if length(cov) == length(val)
            d = (covariate = cov, value = val, genetic_variance = val)
            gv.heritability !== nothing && length(gv.heritability) == length(cov) && (d = _with(d, :heritability, Float64.(collect(gv.heritability))))
            d = _with(d, :basis_order, Int(gv.basis_order))
            d = _with(d, :supplied, gv.supplied === true)
            out = _with(out, :rr_genetic_variance_plot_data, d)
        end
    end
    ef = _guard(() -> rr_eigenfunctions_plot_data(K, ts), be, "rr_eigenfunctions_plot_data")
    if ef !== nothing
        cov = _unstandardize(ef.covariate, lo, hi)
        M = Matrix{Float64}(ef.eigenfunctions)
        if size(M, 1) == length(cov)
            k = size(M, 2)
            d = (covariate = cov, eigenfunctions = M, rotation_invariant = ef.rotation_invariant === true)
            length(ef.variance_explained) == k && (d = _with(d, :variance_explained, Float64.(collect(ef.variance_explained))))
            out = _with(out, :rr_eigenfunctions_plot_data, d)
        end
    end
    sf = _guard(() -> rr_covariance_surface_plot_data(K, ts), be, "rr_covariance_surface_plot_data")
    if sf !== nothing
        cov = _unstandardize(sf.covariate, lo, hi)
        S = Matrix{Float64}(sf.surface)
        size(S) == (length(cov), length(cov)) &&
            (out = _with(out, :rr_covariance_surface_plot_data, (covariate = cov, surface = S, is_correlation = sf.is_correlation === true)))
    end
    return out
end

function _route_random_regression(payload, ec)
    _has_payload_field(payload, :y) ||
        _plain_error("Internal bridge error: the random-regression payload is missing its univariate `y` response vector.")
    _has_payload_field(payload, :random_regression) ||
        _plain_error("Internal bridge error: the random-regression target requires an `animal(rr(covariate, order = k) | id, ...)` payload.")
    _has_payload_field(payload, :pedigree) ||
        _plain_error("Internal bridge error: the random-regression target requires a pedigree animal-model payload.")
    rr = _pget(payload, :random_regression)
    iterations = _validate_iterations(_ctl(ec, :iterations, 2000))
    order = Int(_pget(rr, :order))
    y = Float64.(_vec(_pget(payload, :y)))
    X, Z = Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    age = Float64.(_vec(_pget(rr, :values)))
    scale = _rr_response_scale(y)
    be = _BridgeErrors()
    ped, Ainv, _ = _pedigree_parts(payload)
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        Phi = legendre_design(standardize_covariate(age), order)
        f0 = fit_random_regression_reml(y ./ scale, X, Phi, Z, Ainv; iterations = iterations, ids = ped.ids)
        merge(f0, (variance_components = (K_g = f0.variance_components.K_g .* scale^2, sigma_e2 = f0.variance_components.sigma_e2 * scale^2),
                   beta = f0.beta .* scale,
                   random_coefficients = (ids = f0.random_coefficients.ids, values = f0.random_coefficients.values .* scale),
                   loglik = f0.loglik - (length(y) - size(X, 2)) * log(scale)))
    end
    rrn = (lower = Float64(_pget(rr, :lower)), upper = Float64(_pget(rr, :upper)))
    plots = _rr_plot_data(fit, rrn, be)
    result = _normalize_rr(fit, payload, rr, y, plots)
    spec = (method = "REML", family = (family = String(_pget(payload, :family)), link = "identity"), target = "random_regression")
    return (native = fit, result = result, spec = spec, warnings = _bridge_warnings(be), bridge_errors = be.errors)
end

function _normalize_rr(fit, payload, rr, y, plots)
    fnames = _fixed_names(payload)
    ids = String.(collect(fit.random_coefficients.ids))
    k = Int(fit.basis.ncoef)
    k < 1 && (k = Int(_pget(rr, :order)))
    labels = ["legendre$(i)" for i in 0:(k - 1)]
    K = Matrix{Float64}(fit.variance_components.K_g)
    size(K) == (k, k) || _plain_error("The Julia multivariate result returned coefficient genetic covariance with unexpected dimensions.")
    s2 = Float64(fit.variance_components.sigma_e2)
    beta = Float64.(collect(fit.beta))
    C = Matrix{Float64}(fit.random_coefficients.values)
    size(C) == (length(ids), k) || _plain_error("The Julia multivariate result returned random-regression coefficients with unexpected dimensions.")
    converged = fit.converged === true
    p = size(_pget(payload, :X), 2)
    lower, upper = Float64(_pget(rr, :lower)), Float64(_pget(rr, :upper))
    covname = string(_pget(rr, :covariate))
    result = (
        variance_components = (component = vcat(["K_g_" * l for l in labels], ["residual"]), estimate = vcat(diag(K), [s2])),
        coefficient_covariance = HSMatrix(K, labels, labels),
        residual_variance = s2,
        random_coefficients = (id = repeat(ids, k), coefficient = repeat(labels, inner = length(ids)), value = vec(C)),
        fixed_effects = (term = fnames, estimate = beta),
        nobs = length(y), converged = converged,
        random_regression = (covariate = covname, order = k, lower = lower, upper = upper),
        diagnostics = (target = "random_regression", variance_components = "estimated_random_regression_reml",
            optimizer_status = converged ? "converged" : "not_converged", iterations = Int(fit.iterations),
            n_coefficients = k, n_records = length(y), covariate = covname, covariate_range = [lower, upper],
            dense_validation_path = true, residual_model = "homogeneous",
            conditioning_caveat = "Experimental dense validation-scale path with a HOMOGENEOUS residual and NO permanent-environment term; both are planned. The Julia engine inverts Ainv internally, so deep-inbreeding/high-condition-number pedigrees remain a twin-side hardening item."))
    if converged
        result = _with(result, :loglik, Float64(fit.loglik))
        result = _with(result, :df, p + k * (k + 1) ÷ 2 + 1)
    end
    for (kk, v) in pairs(plots)
        result = _with(result, kk, v)
    end
    return result
end

# ---- genetic_gllvm (R: hs_validate_gllvm_optin_spec, hs_fit_julia_gllvm_payload) ----------------------

const _GLLVM_NEEDS = "Genetic GLLVM requires explicit engine = \"julia\" and engine_control = list(target = \"genetic_gllvm\", " *
    "genetic_structure = \"lowrank\", rank = 2L, experimental_gllvm = TRUE, julia_project = ...)."

# Returns the row order that puts the records in pedigree order.
function _validate_gllvm_optin(payload, ec::Dict{Symbol,Any})
    rank = _ctl(ec, :rank, nothing)
    project = _ctl(ec, :julia_project, nothing)
    ok = _ctl(ec, :target, nothing) == "genetic_gllvm" && _ctl(ec, :genetic_structure, nothing) == "lowrank" &&
         rank isa Real && !(rank isa Bool) && rank == 2 && _ctl(ec, :experimental_gllvm, nothing) === true &&
         project isa AbstractString && !isempty(project)
    ok || _unsupported(_GLLVM_NEEDS)
    _check_honoured(ec, :genetic_gllvm)
    (String(_pget(payload, :family)) == "poisson" && String(_pget(payload, :method)) == "REML") ||
        _unsupported("Genetic GLLVM requires Poisson(log) and REML = TRUE; the objective integrates fixed effects under flat measure and is not ordinary ML.")
    Yraw = _has_payload_field(payload, :Y) ? _pget(payload, :Y) : nothing
    (_random_block_names(payload) == ["animal"] && _has_payload_field(payload, :pedigree) && Yraw isa AbstractMatrix && size(Yraw, 2) == 3 &&
     size(_pget(payload, :X), 2) == 1 && _fixed_names(payload) == ["(Intercept)"]) ||
        _unsupported("Genetic GLLVM requires exactly three traits in cbind(), a pedigree animal() effect, and trait intercepts only.")
    anyna = any(v -> ismissing(v) || v === nothing || (v isa AbstractFloat && isnan(v)), Yraw)
    Y = anyna ? nothing : Float64.(Yraw)
    (Y === nothing || any(!isfinite, Y) || any(<(0), Y) || any(v -> v != floor(v), Y)) &&
        _unsupported("Genetic GLLVM requires complete finite nonnegative integer counts.")
    any(==(0), vec(sum(Y, dims = 1))) && _unsupported("An all-zero Poisson trait has no finite intercept mode; remove that trait.")
    Z = _sparse(_pget(payload, :Z))
    nids = length(_vec(_pget(payload, :ids)))
    zok = size(Y, 1) == nids && size(Z, 1) == size(Y, 1) && size(Z, 2) == nids &&
          all(==(1), vec(sum(Z, dims = 1))) && all(==(1), vec(sum(Z, dims = 2))) && all(v -> v == 0 || v == 1, nonzeros(Z))
    zok || _unsupported("Genetic GLLVM requires one complete row per pedigree animal, including ancestors; repeated or unobserved pedigree animals are not supported.")
    return Int[findfirst(!iszero, Z[:, j]) for j in 1:size(Z, 2)], Y
end

function _route_genetic_gllvm(payload, ec)
    row_order, Y = _validate_gllvm_optin(payload, ec)
    iterations = _validate_iterations(_ctl(ec, :iterations, 1000))
    X = Matrix{Float64}(_pget(payload, :X))
    traits = String.(_vec(_pget(_pget(payload, :metadata), :trait_names)))
    ids = String.(_vec(_pget(payload, :ids)))
    ped = nothing
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        pd = _pget(payload, :pedigree)
        ped = normalize_pedigree(String.(_pget(pd, :id)), _parent_for_julia(_pget(pd, :sire)), _parent_for_julia(_pget(pd, :dam)))
        string.(ped.ids) == ids || error("Genetic GLLVM pedigree ID order changed across bridge")
        fit_gllvm_laplace_reml(Y[row_order, :], pedigree_inverse(ped), PoissonResponse(); rank = 2, structure = :lowrank,
            X = X[row_order, :], iterations = iterations, trait_names = traits)
    end
    result = _normalize_gllvm(fit, payload, Y, traits, ids)
    spec = (target = "genetic_gllvm", method = "Laplace integrated fixed-effects objective", family = (family = "poisson", link = "log"))
    warns = result.converged ? String[] : [result.diagnostics.failure_message]
    return (native = fit, result = result, spec = spec, warnings = warns)
end

function _normalize_gllvm(fit, payload, Y, traits, ids)
    String.(collect(fit.trait_names)) == traits || _plain_error("Genetic GLLVM result trait order does not match the input order.")
    conv, optc, modec = fit.converged, fit.optimizer_converged, fit.mode_converged
    (conv isa Bool && optc isa Bool && modec isa Bool) || _plain_error("Genetic GLLVM result has invalid convergence diagnostics.")
    conv == (optc && modec) || _plain_error("Genetic GLLVM combined convergence flag does not match its optimizer and inner-mode flags.")
    g = Float64(fit.mode_gradient_norm)
    isfinite(g) || _plain_error("Genetic GLLVM inner-mode gradient norm must be one finite numeric value.")
    (g >= 0 && fit.mode_iterations >= 0 && fit.mode_backtracks >= 0 && fit.iterations >= 0 && !isempty(string(fit.mode_stop_reason))) ||
        _plain_error("Genetic GLLVM result has invalid optimizer or inner-mode diagnostics.")
    G = Matrix{Float64}(fit.genetic_covariance)
    Gc = Matrix{Float64}(fit.latent_structure.genetic_correlation)
    U = Matrix{Float64}(fit.breeding_values)
    beta = Matrix{Float64}(fit.beta)
    (size(G) == (3, 3) && size(Gc) == (3, 3) && size(U) == (length(ids), 3) && length(beta) == 3) ||
        _plain_error("The Julia multivariate result returned genetic covariance with unexpected dimensions.")
    (all(isfinite, G) && all(isfinite, Gc) && all(isfinite, U) && all(isfinite, beta)) ||
        _plain_error("Genetic GLLVM returned non-finite covariance or conditional modes.")
    _validate_covariance_correlation(G, Gc, "genetic"; allow_semidefinite = true)
    isfinite(Float64(fit.loglik)) || _plain_error("Genetic GLLVM log likelihood must be one finite numeric value.")
    bv = merge(_long_matrix(U, ids, traits), (scale = fill("link", length(U)),))
    reason = string(fit.mode_stop_reason)
    failure = conv ? "" : string("Genetic GLLVM ", join(vcat(optc ? String[] : ["outer optimizer"], modec ? String[] : ["inner mode"]), " and "),
        " did not converge; inner-mode stop reason was ", reason, ". Returned values are diagnostic only; inspect counts and increase",
        " outer or inner iteration limits before interpretation.")
    return (
        genetic_covariance = HSMatrix(G, traits, traits), genetic_correlation = HSMatrix(Gc, traits, traits),
        trait_names = traits, genetic_structure = "lowrank", genetic_rank = 2,
        trait_genetic_modes = HSMatrix(U, ids, traits), breeding_values = bv, random_effects = (animal = bv,),
        fixed_effects = (term = fill("(Intercept)", 3), trait = traits, estimate = vec(beta)),
        variance_components = (component = fill("genetic", 3), trait = traits, estimate = diag(G), scale = fill("link", 3)),
        nobs = length(Y), converged = conv,
        diagnostics = (target = "genetic_gllvm", claim_level = "experimental", optimizer_status = optc ? "converged" : "not_converged",
            optimizer_converged = optc, inner_mode_converged = modec, inner_mode_gradient_norm = g,
            inner_mode_iterations = Int(fit.mode_iterations), inner_mode_stop_reason = reason, inner_mode_backtracks = Int(fit.mode_backtracks),
            iterations = Int(fit.iterations), n_traits = 3, genetic_rank = 2, dense_validation_path = true, effect_scale = "link (log)",
            effect_summary = "trait genetic conditional modes; not posterior means",
            objective = "Laplace approximation integrating fixed effects under flat measure and genetic modes; not ordinary non-Gaussian ML",
            laplace_objective = Float64(fit.loglik), failure_message = failure))
end

# ---- nongaussian (R: hs_fit_julia_nongaussian_payload, hs_normalize_nongaussian_three_field_v09) --------

_ng_abort(msg) = _plain_error("Invalid `nongaussian_three_field_v09` envelope: ", msg)

# R: hs_validate_marginal_method
function _validate_marginal(marginal)
    marginal === nothing && return "laplace"
    m = lowercase(string(marginal))
    m in ("laplace", "la") && return "laplace"
    m in ("variational", "va") && return "variational"
    _plain_error("`engine_control\$marginal` must be \"laplace\" (Laplace approximation) or \"variational\" ",
        "(variational-plus-Laplace; aliases \"la\"/\"va\"); got `", string(marginal), "`.")
end

# R: hs_ng09_validate_trials
function _ng_validate_trials(n_trials, nobs::Int)
    nt = n_trials isa AbstractVector ? collect(n_trials) : [n_trials]
    ok = !isempty(nt) && all(v -> v isa Real && !(v isa Bool) && isfinite(v) && v == round(v) && v >= 1, nt)
    ok || _ng_abort("Binomial `n_trials` must be positive integer scalar or vector.")
    nt = Int.(nt)
    if length(nt) == 1
        nt[1] <= 1 && _ng_abort("Binomial scalar `n_trials` must be greater than one.")
        return nt
    end
    length(nt) == nobs || _ng_abort("Binomial `n_trials` vector must have response length.")
    all(==(1), nt) && _ng_abort("All-one trials are Bernoulli and must not carry n_trials.")
    return nt
end

# R: hs_validate_nongaussian_three_field_v09_admission. Returns (family symbol, n_trials or nothing).
function _ng_admission(payload, family::String, link::String)
    (_has_payload_field(payload, :y) && _has_payload_field(payload, :X)) ||
        _plain_error("The v0.9 non-Gaussian admission helper requires payload y and X.")
    y = Float64.(_vec(_pget(payload, :y)))
    X = _pget(payload, :X)
    (X isa AbstractMatrix && size(X, 1) == length(y) && size(X, 2) == 1 && _fixed_names(payload) == ["(Intercept)"]) ||
        _plain_error("The v0.9 non-Gaussian contract permits exactly one intercept and no fixed predictors.")
    all(isfinite, y) || _plain_error("The v0.9 non-Gaussian response must be numeric and finite.")
    nt_raw = _has_payload_field(payload, :n_trials) ? _pget(payload, :n_trials) : nothing
    if family == "poisson" && link == "log"
        (any(<(0), y) || any(v -> v != round(v), y) || nt_raw !== nothing) &&
            _plain_error("Poisson(log) requires non-negative integer counts and no n_trials.")
        return :poisson, nothing
    end
    (family == "binomial" && link == "logit") ||
        _plain_error("The v0.9 non-Gaussian contract admits only poisson(log) and binomial(logit).")
    if nt_raw === nothing
        all(v -> v == 0 || v == 1, y) || _plain_error("A one-column binomial response must be binary 0/1, not proportions.")
        return :bernoulli, nothing
    end
    ntv = _vec(nt_raw)
    if length(ntv) == length(y) && all(v -> v isa Real && isfinite(v) && v == round(v) && v == 1, ntv)
        all(v -> v == 0 || v == 1, y) || _plain_error("All-one binomial trials require binary 0/1 successes.")
        return :bernoulli, nothing
    end
    nt = _ng_validate_trials(nt_raw, length(y))
    (any(<(0), y) || any(v -> v != round(v), y) || any(y .> (length(nt) == 1 ? fill(nt[1], length(y)) : nt))) &&
        _plain_error("Binomial successes must be non-negative integers no greater than n_trials.")
    length(nt) == 1 && return :binomial, nt
    length(unique(nt)) == 1 && return :binomial, [nt[1]]
    return :binomial, nt
end

function _ng_exact(actual, expected, name)
    (actual isa Real && isfinite(actual)) || _ng_abort(string("`", name, "` must be a finite numeric scalar."))
    a, e = Float64(actual), Float64(expected)
    a == e && return a
    abs(a - e) <= 4 * eps() * max(abs(a), abs(e), 1.0) || _ng_abort(string("`", name, "` does not equal its ratified identity."))
    return a
end

function _route_nongaussian(payload, ec)
    _has_payload_field(payload, :pedigree) ||
        _plain_error("Internal bridge error: the non-Gaussian target requires a pedigree animal-model payload.")
    fam = String(_pget(payload, :family))
    fam == "gaussian" && _unsupported("`target = \"nongaussian\"` fits non-Gaussian families (`poisson(log)`, `binomial(logit)`); ",
        "`family = gaussian()` fits through the default path or `target = \"ai_reml\"`.")
    link = fam == "poisson" ? "log" : fam == "binomial" ? "logit" : "identity"
    marginal_in = _ctl(ec, :marginal, "laplace")
    family_symbol, n_trials = _ng_admission(payload, fam, link)
    marginal = _validate_marginal(marginal_in)
    iterations = _validate_iterations(_ctl(ec, :iterations, 200))
    initial = _ctl(ec, :initial, nothing)
    if initial !== nothing
        (initial isa Union{NamedTuple,AbstractDict} && :sigma_a2 in _named_keys(initial)) ||
            _plain_error("`initial` for the non-Gaussian target must be a list with `sigma_a2`.")
        v = initial[:sigma_a2]
        (v isa Real && !(v isa Bool) && isfinite(v) && v > 0) ||
            _plain_error("`initial\$sigma_a2` must be a single positive finite value.")
        initial = Float64(v)
    end
    rc = _ctl(ec, :restart_check, false)
    rc isa Bool || _plain_error("`engine_control\$restart_check` must be a single TRUE/FALSE value.")
    y = Float64.(_vec(_pget(payload, :y)))
    X, Z = Matrix{Float64}(_pget(payload, :X)), _sparse(_pget(payload, :Z))
    ped, Ainv, _ = _pedigree_parts(payload)
    local env
    fit = _julia_fit(_DENSE_SCALE_HINT) do
        kw = (family = family_symbol, marginal = Symbol(marginal), ids = ped.ids, iterations = iterations)
        family_symbol === :binomial && (kw = merge(kw, (n_trials = length(n_trials) == 1 ? Int(n_trials[1]) : Vector{Int}(n_trials),)))
        initial === nothing || (kw = merge(kw, (initial = (sigma_a2 = initial,),)))
        rc && (kw = merge(kw, (restart_check = true,)))
        f = fit_laplace_reml(y, X, Z, Ainv; kw...)
        env = nongaussian_three_field_payload(f; predictor_variance = 0.0, response_length = length(y))
        f
    end
    result = _normalize_ng(env, fit, y)
    label = result.marginal_method == "variational" ? "Hybrid variational-Laplace objective" : "Laplace marginal likelihood"
    spec = (method = label, family = (family = fam, link = link), target = "nongaussian")
    return (native = fit, result = result, spec = spec, warnings = String[])
end

function _normalize_ng(env, fit, y)
    String(env.schema) == "nongaussian_three_field_v09" || _ng_abort("`schema` must equal `nongaussian_three_field_v09`.")
    family = String(env.family)
    family in ("poisson", "bernoulli", "binomial") || _ng_abort("`family` must be one of poisson, bernoulli, or binomial.")
    method = _validate_marginal(env.method)
    isfinite(Float64(env.loglik)) || _ng_abort("`loglik` must be a finite numeric scalar.")
    fit.converged === true || _ng_abort("`converged` is FALSE; no three-field fit is returned from an unconverged optimization.")
    fit.boundary === true && _route_error(:hsquared_boundary_refused, string("the non-Gaussian fit is at its search boundary (boundary = TRUE): ",
        "the estimate sits on the rail of the engine's log-scale search bracket (log(initial\$sigma_a2) +/- 6), or the two starts disagreed under ",
        "`restart_check = TRUE`; either way it is a function of the search, not the data. Retry with a different `initial` in `engine_control` -- ",
        "`initial = list(sigma_a2 = <a value near the expected scale>)` recentres the bracket and can move the optimum into its interior. ",
        "`restart_check = TRUE` only makes this check stricter; it cannot clear a boundary that is already flagged (HSquared.jl#327)."))
    comp = env.components
    cv = [Float64(comp.V_A), Float64(comp.V_RE), Float64(comp.V_O)]
    (all(isfinite, cv) && all(>=(0), cv) && sum(cv) > 0) ||
        _ng_abort("`components` must be named exactly V_A, V_RE, V_O with finite non-negative values and positive total.")
    (cv[2] != 0 || cv[3] != 0) && _ng_abort("`V_RE` and `V_O` are structural zero in the current 0.9 one-additive-effect model.")
    fe = env.fixed_effects
    (length(fe.values) == 1 && String.(collect(fe.names)) == ["(Intercept)"] && isfinite(Float64(fe.values[1]))) ||
        _ng_abort("`fixed_effects` must contain exactly one finite named `(Intercept)`; 0.9 does not average predictors.")
    mu = Float64(fe.values[1])
    ids = String.(collect(fit.ids)); vals = Float64.(collect(fit.breeding_values))
    (!isempty(ids) && length(ids) == length(vals) && all(!isempty, ids) && all(isfinite, vals)) ||
        _ng_abort("`breeding_ids` and `breeding_values` must be non-empty, aligned, finite vectors.")
    bv = (id = ids, value = vals)
    vtot = sum(cv)
    h2lat = _ng_exact(env.h2_latent, cv[1] / vtot, "h2_latent")
    result = (family = family, marginal_method = method, loglik = Float64(env.loglik),
        loglik_kind = method == "variational" ? "hybrid variational-Laplace objective" : "laplace marginal loglik",
        variance_components = (component = ["V_A", "V_RE", "V_O"], estimate = cv),
        fixed_effects = (names = ["(Intercept)"], values = [mu]), nobs = length(y), converged = true, boundary = false,
        breeding_values = bv, random_effects = (animal = bv,), h2_latent = h2lat, h2_latent_label = "latent-scale h2 (conditional)")
    reason = env.h2_observation_undefined_reason
    n_trials = env.n_trials
    fields = ["h2_latent"]; labels = ["latent-scale h2 (conditional)"]; ests = [h2lat]; reasons = Union{Missing,String}[missing]
    if family == "poisson"
        (env.h2_liability === nothing && reason === nothing && n_trials === nothing) ||
            _ng_abort("Poisson requires present `nothing` for liability, observation reason, and n_trials.")
        obs = _ng_exact(env.h2_observation, cv[1] / (expm1(vtot) + exp(-(mu + vtot / 2))), "h2_observation")
        result = _with(result, :h2_observation, obs)
        result = _with(result, :h2_observation_label, "count-scale observation h2 (conditional)")
        push!(fields, "h2_observation"); push!(labels, "count-scale observation h2 (conditional)"); push!(ests, obs); push!(reasons, missing)
        return _with(result, :heritability, (field = fields, label = labels, estimate = ests, undefined_reason = reasons))
    end
    liab = _ng_exact(env.h2_liability, cv[1] / (vtot + pi^2 / 3), "h2_liability")
    result = _with(result, :h2_liability, liab)
    result = _with(result, :h2_liability_label, "liability-scale h2 (conditional)")
    push!(fields, "h2_liability"); push!(labels, "liability-scale h2 (conditional)"); push!(ests, liab); push!(reasons, missing)
    varying = false
    if family == "bernoulli"
        n_trials === nothing || _ng_abort("Bernoulli requires present `nothing` for n_trials.")
    else
        n_trials = _ng_validate_trials(n_trials, length(y))
        varying = length(n_trials) > 1 && length(unique(n_trials)) > 1
    end
    if varying
        (env.h2_observation isa Real && isnan(env.h2_observation)) || _ng_abort("varying-trial logit `h2_observation` must be literal NaN.")
        string(reason) == "varying_trials_no_scalar_estimand" || _ng_abort("varying-trial `h2_observation_undefined_reason` must equal `varying_trials_no_scalar_estimand`.")
        result = _with(result, :h2_observation, NaN)
        result = _with(result, :h2_observation_label, "observation-scale h2 (no scalar estimand)")
        result = _with(result, :h2_observation_undefined_reason, "varying_trials_no_scalar_estimand")
        push!(fields, "h2_observation"); push!(labels, "observation-scale h2 (no scalar estimand)"); push!(ests, NaN); push!(reasons, "varying_trials_no_scalar_estimand")
    else
        reason === nothing || _ng_abort("defined logit observation h2 requires present `nothing` for its reason.")
        ho = env.h2_observation
        (ho isa Real && isfinite(ho) && ho >= 0) || _ng_abort("`h2_observation` must be a finite numeric scalar >= 0.")
        ho > 1 && _ng_abort("logit `h2_observation` must lie in [0, 1].")
        result = _with(result, :h2_observation, Float64(ho))
        result = _with(result, :h2_observation_label, "observation-scale h2 (conditional)")
        push!(fields, "h2_observation"); push!(labels, "observation-scale h2 (conditional)"); push!(ests, Float64(ho)); push!(reasons, missing)
    end
    result = _with(result, :heritability, (field = fields, label = labels, estimate = Float64.(ests), undefined_reason = reasons))
    family == "bernoulli" || (result = _with(result, :n_trials, n_trials))
    return result
end

# ---- spec-level checks and warnings R runs in hsquared() before it dispatches --------------------------
# R: hs_validate_fa_optin_spec, hs_warn_unmodelled_repeated_records, hs_warn_rr_response_scale.

# R's as.character(signif(x, 3)): the shorter of fixed and scientific notation.
function _r_signif3(x::Real)
    x == 0 && return "0"
    r = round(abs(Float64(x)); sigdigits = 3)
    e = Int(floor(log10(r)))
    m = round(Int, r / 10.0^(e - 2))
    m >= 1000 && (m = div(m, 10); e += 1)
    digits = rstrip(string(m), '0'); isempty(digits) && (digits = "0")
    nd = length(digits)
    neg = x < 0 ? "-" : ""
    sci = string(neg, digits[1], nd > 1 ? "." * digits[2:end] : "", "e", e < 0 ? "-" : "+", lpad(abs(e), 2, '0'))
    body = e >= 0 ? (nd - 1 <= e ? digits * "0"^(e - nd + 1) : digits[1:e+1] * "." * digits[e+2:end]) :
                    "0." * "0"^(-e - 1) * digits
    fixed = neg * body
    return length(fixed) <= length(sci) ? fixed : sci
end

_random_block_names(payload) = _has_payload_field(payload, :random_effects) ?
    String[String(_pget(b, :name)) for b in _vec(_pget(payload, :random_effects))] : String[]

function _validate_fa_optin(payload, engine::String, ec::Dict{Symbol,Any})
    gs = _ctl(ec, :genetic_structure, nothing)
    gs == "factor_analytic" || return
    julia_target = engine == "julia" ? String(_ctl(ec, :target, "fit_animal_model")) : nothing
    (engine == "julia" && julia_target == "multivariate" && _ctl(ec, :target, nothing) == "multivariate") ||
        _unsupported("Factor-analytic G requires explicit `hs_control(engine = \"julia\", ",
            "engine_control = list(target = \"multivariate\", genetic_structure = \"factor_analytic\", rank = 1L, julia_project = ...))`.")
    project = _ctl(ec, :julia_project, nothing)
    (project isa AbstractString && !isempty(project)) ||
        _unsupported("The factor-analytic opt-in requires an explicit `julia_project` path.")
    _validate_genetic_structure(ec, :multivariate)
    Y = _has_payload_field(payload, :Y) ? _pget(payload, :Y) : nothing
    ok = Y isa AbstractMatrix && size(Y, 2) == 4 && !any(v -> ismissing(v) || v === nothing || (v isa AbstractFloat && isnan(v)), Y) &&
         _random_block_names(payload) == ["animal"] && String(_pget(payload, :family)) == "gaussian" &&
         size(_pget(payload, :X), 2) == 1 && _fixed_names(payload) == ["(Intercept)"]
    ok || _unsupported("The factor-analytic R opt-in currently fits only complete Gaussian `cbind()` responses with exactly four traits, ",
        "a pedigree `animal()` effect, trait intercepts only, and unstructured residual covariance.")
    return
end

function _warn_unmodelled_repeated(payload)
    blocks = _random_block_names(payload)
    (isempty(blocks) || blocks[1] != "animal" || length(blocks) > 1) && return String[]
    Z = _sparse(_pget(payload, :Z))
    n_records = size(Z, 1)
    n_ids = count(>(0), vec(sum(abs, Z, dims = 1)))
    n_records <= n_ids && return String[]
    preamble = string("The data have repeated records per individual (", n_records, " records for ", n_ids,
        " individuals), but the model has no `permanent(1 | ...)` term. The additive variance will ABSORB the ",
        "permanent-environment variance, so `animal` and the heritability derived from it are inflated -- they are not ",
        "narrow-sense quantities here.\n")
    if _has_payload_field(payload, :Y)
        return [string(preamble, "To identify Va vs Vpe on a multi-trait repeated-measures model, add `permanent(1 | <id>)` to the cbind() formula ",
            "(hsquared#237; experimental; public_covered_count stays 7):\n  hsquared(\n",
            "    cbind(<t1>, <t2>) ~ <fixed> + animal(1 | <id>, pedigree = ped) + permanent(1 | <id>),\n    data = <data>\n  )\n",
            "That route calls HSquared.fit_multivariate_repeatability_reml (HSquared.jl#398). If this checkout lacks the export, the call names the ",
            "missing fitter instead of absorbing PE into G0. Univariate `target = \"repeatability\"` remains the covered-scale PE path. See ",
            "https://github.com/itchyshin/hsquared/blob/main/docs/design/57-mv-pe-cbind-permanent-237.md.\n",
            "Suppress with suppressWarnings() if the animal-only cbind model is intended.")]
    end
    return [string(preamble, "To separate them, add a permanent-environment effect:\n  hsquared(\n",
        "    <response> ~ <fixed> + animal(1 | <id>, pedigree = ped) + permanent(1 | <id>),\n    data = <data>,\n",
        "    control = hs_control(engine = \"julia\", engine_control = list(\n      target = \"repeatability\", scale_method = \"auto\"))\n  )\n",
        "Suppress with suppressWarnings() if the single-effect model is intended.")]
end

function _warn_rr_response_scale(payload)
    y = _has_payload_field(payload, :y) ? Float64.(_vec(_pget(payload, :y))) : nothing
    (y === nothing || length(y) < 2) && return String[]
    sd_y = sqrt(sum(abs2, y .- sum(y) / length(y)) / (length(y) - 1))
    (!isfinite(sd_y) || sd_y <= 0 || (sd_y >= 0.1 && sd_y <= 10)) && return String[]
    name = string(_pget(_pget(payload, :metadata), :response))
    return [string("The response `", name, "` has standard deviation ", _r_signif3(sd_y), ", far from unit scale. The random-regression fit can ",
        "stop short of the REML optimum on such a response and still report `converged = TRUE` (hsquared#299). Rescale the response to about unit ",
        "variance by dividing it by its sample standard deviation. To return to the original response units, multiply fixed-effect coefficients by ",
        "the original standard deviation and variance components (K_g, residual) by the original standard deviation squared. h2(t) is unchanged.")]
end

"""
    spec_checks(payload, control) -> Vector{String}

What R's `hsquared()` checks on the model before it dispatches: the factor-analytic opt-in gate
(an error), the repeated-records-without-`permanent()` warning, and the random-regression
response-scale warning. `control` has `engine` and `engine_control`. Call it before
`resolve_target`; the returned texts come first in the fit's warnings, as in R.
"""
function spec_checks(payload, control)
    engine = String(_nt(control, :engine, "fit"))
    ec = _control_dict(_nt(control, :engine_control, nothing))
    _validate_fa_optin(payload, engine, ec)
    warns = _warn_unmodelled_repeated(payload)
    engine == "julia" && _ctl(ec, :target, "fit_animal_model") == "random_regression" && append!(warns, _warn_rr_response_scale(payload))
    return warns
end

# ---- fit_payload ------------------------------------------------------------------------------------

"""
    fit_payload(payload, target::Symbol; engine_control = (;), se_method = :ai)
        -> (native, result, spec, warnings)

Send a parsed model to the engine call R would make for `target` and return R's result list.
`target = :fit` is R's default engine (`engine = "fit"`): the AI-REML animal model with
100 iterations. Unknown or unused `engine_control` keys are errors that list the valid ones.
For `:genomic` and `:snp_blup` marker payloads, `ids` defines the order of
marker rows and columns of `Z`. Each row of `Z` assigns a record to one animal
with a single 1. The optional `marker_names` vector defines the marker column
order. Otherwise the marker matrix supplies that order. Named axes of an
`HSMatrix` are matched by key. Unnamed axes must already be in payload order.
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
        if _has_payload_field(payload, :Y)      # R: a cbind() response goes to the dense multivariate fitters
            if "permanent" in _random_block_names(payload)
                out = _route_multivariate_repeatability(payload, ec)
                return merge(out, (warnings = vcat([_CBIND_WARNING], out.warnings),))
            end
            gs = _validate_genetic_structure(ec, :multivariate)
            out = _route_multivariate(payload, ec, gs)
            return merge(out, (warnings = vcat([_CBIND_WARNING], out.warnings),))
        end
        return _route_sparse_ai(payload, ec, se, :ai_reml; default_iterations = 100)
    end
    target in _ROUTE_TARGETS || _unsupported(_TARGET_LIST_TEXT)
    target === :genetic_gllvm && return _route_genetic_gllvm(payload, ec)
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
    target === :multivariate_repeatability && return _route_multivariate_repeatability(payload, ec)
    target === :random_regression && return _route_random_regression(payload, ec)
    target === :nongaussian && return _route_nongaussian(payload, ec)
    target === :multivariate && return _route_multivariate(payload, ec, _validate_genetic_structure(ec, :multivariate))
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

# R: hs_second_effect_target
const _SECOND_EFFECT_TARGET = Dict{Symbol,Symbol}(
    :permanent => :repeatability, :common_env => :two_effect, :maternal_genetic => :two_effect,
    :iid_effects => :multi_effect, :metafounder => :metafounder, :genomic => :genomic,
    :single_step => :single_step, :relmat => :relmat, :precision => :precision)

_nt(x, k, default) = x === nothing ? default : (_hasprop(x, k) ? getproperty(x, k) : default)

# R: hs_format_next_call. The formula text and data name come from the summary when the caller has them.
function _format_next_call(summary, target)
    f = String(_nt(summary, :formula, "<formula>"))
    d = String(_nt(summary, :data_name, "<data>"))
    return string("  hsquared(\n    ", f, ",\n    data = ", d, ",\n    control = hs_control(\n",
        "      engine = \"julia\",\n      engine_control = list(target = \"", target, "\")\n    )\n  )")
end

# R: hs_opt_in_route_note
function _opt_in_route_note(type::Symbol)
    type === :common_env && return "That route is covered for point estimates only (validation-scale, common-environment leg). Intervals are experimental."
    type === :permanent && return "That route is experimental. Do not report these numbers from hsquared alone."
    type === :maternal_genetic && return "`target = \"two_effect\"` is experimental (independent maternal). `target = \"direct_maternal\"` is covered for point estimates only (validation-scale Willham triple: h2_direct, m2, r_am -- not a scalar h2). Intervals are experimental."
    type === :random_regression && return "That route is covered for point estimates only (validation-scale, k = 2). Higher order is experimental."
    return "That route is experimental and opt-in. See formula_status()."
end

_opt_in_term_label(type::Symbol) = type === :iid_effects ? "(1 | group)" : type === :random_regression ? "rr(...)" : string(type, "()")

# R: hs_abort_opt_in_next_call
function _abort_opt_in_next_call(type::Symbol, summary)
    target = type === :random_regression ? :random_regression : _SECOND_EFFECT_TARGET[type]
    extra = type === :maternal_genetic ?
        string("\n\nCovered alternative (Willham triple, not a scalar h2):\n\n", _format_next_call(summary, :direct_maternal)) : ""
    _unsupported("`", _opt_in_term_label(type), "` is not on the default path.\n\nClosest working call:\n\n",
        _format_next_call(summary, target), extra, "\n\n", _opt_in_route_note(type),
        "\nSee: current-limits article, formula_status().")
end

const _MATERNAL_ALLOWED_NOTE = " `target = \"direct_maternal\"` is covered (correlated 2x2 G / Willham triple, not a scalar h2); `target = \"two_effect\"` is experimental (independent maternal)."
const _SINGLE_STEP_ALLOWED_NOTE = " Ordinary/default single-step stays held. Julia `V2-SSHINV` is engine-covered; that is not an R-public ordinary-path promotion. public_covered_count stays 7."

# The default-path refusals R gives a non-default random effect (R/hsquared.R, engine = "fit").
function _abort_default_path_effect(effect::Symbol, summary)
    effect === :maternal_genetic && _unsupported("`maternal_genetic()` is not on the default path. ",
        "Two opt-in targets fit this formula; neither is auto-routed.\n\n",
        "Closest working call (covered correlated 2x2 G / Willham triple, not a scalar h2):\n\n",
        "  control = hs_control(engine = \"julia\", engine_control = list(target = \"direct_maternal\"))\n\n",
        "Experimental alternative (independent maternal):\n\n",
        "  control = hs_control(engine = \"julia\", engine_control = list(target = \"two_effect\"))\n\n",
        "See formula_status() and the current-limits article.")
    effect === :single_step && _unsupported("`single_step()` is not on the default `engine = \"fit\"` path. ",
        "R single-step remains experimental and opt-in. Ordinary/default single-step stays held. Julia `V2-SSHINV` is engine-covered ",
        "(HSquared.jl cf2a9bbf / #301); that is not an R-public ordinary-path promotion. public_covered_count stays 7.\n\n",
        "For a supplied inverse, use `single_step(1 | id, Hinv = Hinv)` with `control = hs_control(engine = \"julia\", engine_control = list(",
        "target = \"single_step\"))`.\n\n",
        "For engine-built H^-1, use `single_step(1 | id, pedigree = ped, markers = M)` with `control = hs_control(engine = \"julia\", engine_control = list(",
        "target = \"single_step_construct\"))` (or the matching `hs_data()` bundle). Neither route is a covered default R formula path.\n\n",
        "See: current-limits article, formula_status().")
    effect === :genomic && _unsupported("`genomic()` is not on the default `engine = \"fit\"` path.\n\n",
        "Ordinary-call / default-route genomic activation remains held (design-44 G5; sealed BOUNDARY_HOLDOUT_FAIL). ",
        "Covered genomic GREML stays explicit opt-in only; this is not a silent ordinary-route promotion and public_covered_count stays 7.\n\n",
        "Closest working call (validation-scale GREML; report `genomic_variance_ratio`, not a bare pedigree h2):\n\n",
        _format_next_call(summary, :genomic), "\n\n",
        "For marker-effect SNP-BLUP use the same `genomic(1 | id, markers = M)` formula with `target = \"snp_blup\"` instead. ",
        "Intervals and SE accessors remain unavailable on the genomic GREML route.\n\nSee: current-limits article, formula_status().")
    effect in (:common_env, :permanent) && _abort_opt_in_next_call(effect, summary)
    label = effect === :iid_effects ? "bare `(1 | group)` i.i.d. random-effect (multi-effect)" : string("`", effect, "`")
    _unsupported("The ", label, " model is experimental and opt-in; the default `engine = \"fit\"` path fits the single-effect Gaussian ",
        "animal model only. Use `control = hs_control(engine = \"julia\", engine_control = list(target = \"",
        _SECOND_EFFECT_TARGET[effect], "\"))`.")
end

const _TARGET_LIST_TEXT = "`engine_control\$target` must be one of \"fit_animal_model\", \"henderson_mme\", \"sparse_reml\", \"ai_reml\", " *
    "\"repeatability\", \"metafounder\", \"two_effect\", \"multi_effect\", \"genomic\", \"single_step\", \"single_step_construct\", " *
    "\"metafounder_single_step\", \"snp_blup\", \"relmat\", \"precision\", \"multivariate\", \"multivariate_repeatability\", " *
    "\"random_regression\", \"nongaussian\", \"genetic_gllvm\", or \"direct_maternal\"."

"""
    resolve_target(spec_summary, control) -> Symbol

Pick the engine target as R does. `spec_summary` has `random` (effect names, `:animal` first),
`multivariate`, `random_regression`, `family` and `reml`; `formula` and `data_name` (text) are
used in R's "Closest working call" blocks. `control` has `engine` ("fit" or "julia"),
`engine_control` and `se_method`. `engine = "fit"` gives `:fit`. With `engine = "julia"`, an
explicit `target` wins; else R's default `:fit_animal_model` where it fits; else the one valid
target; else an error listing the choices. Refusals follow R's order and wording.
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
    if get(ec, :target, nothing) == "genetic_gllvm" && engine != "julia"
        _unsupported("Genetic GLLVM requires explicit engine = \"julia\".")
    end
    if engine == "fit"
        for k in (:target, :variance_components)
            haskey(ec, k) && _plain_error("`engine = \"fit\"` does not use `engine_control` `", k, "`. ",
                "The default path fits by AI-REML (or the dense multivariate fitter for `cbind()`) and would ",
                "ignore that key. Use `engine = \"julia\"` to set `target` or `variance_components`, or omit it.")
        end
        rr && _abort_opt_in_next_call(:random_regression, spec_summary)
        reml || _unsupported("The v0.1 default fit path estimates variance components by REML ",
            "(average-information REML). ML estimation (`REML = FALSE`) is not yet implemented on the fit path; use `REML = TRUE` (the default).")
        !isempty(extra) && !(mv && permanent) && _abort_default_path_effect(extra[1], spec_summary)
        mv && !permanent && _validate_genetic_structure(ec, :multivariate)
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
        Symbol(t) in _ROUTE_TARGETS || _unsupported(_TARGET_LIST_TEXT)
        target = Symbol(t)
    else
        target = _default_target(extra, mv, rr, family, permanent)
    end
    target === :genetic_gllvm && return target
    # R: a multivariate response with the animal-model target auto-selects the multivariate target.
    if mv && target === :fit_animal_model
        target = permanent ? :multivariate_repeatability : :multivariate
    end
    mv && permanent && target === :multivariate && (target = :multivariate_repeatability)
    _validate_genetic_structure(ec, target)
    _check_honoured(ec, target)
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
            ". The `", target, "` target fits the single additive-genetic effect only.",
            extra[1] === :maternal_genetic ? _MATERNAL_ALLOWED_NOTE : extra[1] === :single_step ? _SINGLE_STEP_ALLOWED_NOTE : "",
            "\n\nClosest working call:\n\n",
            _format_next_call(spec_summary, extra[1] === :maternal_genetic ? :direct_maternal : allowed[1]))
    end
    return target
end

# No explicit target: R's default `fit_animal_model` where the model allows it, else the one
# target that does, else an error listing the choices.
function _default_target(extra, mv, rr, family, permanent)
    # R refuses these families without an explicit target; :genetic_gllvm answers with its opt-in keys
    mv && family == "poisson" && return :genetic_gllvm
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
