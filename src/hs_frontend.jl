# The R-like entry points: hs_control() and hsquared(). This file only joins the
# formula reader (formula.jl), the model specification (model_spec.jl), the fit
# routing (hs_route.jl) and the fit object (hs_fit.jl); it computes nothing.

import StatsAPI: fit

"""
    HSFitControl

Settings for [`hsquared`](@ref), created by [`hs_control`](@ref).
"""
struct HSFitControl
    engine::String
    engine_control::NamedTuple
    se_method::String
    compute::HSControl
end

function _match_choice(value, choices, name)
    value isa Union{AbstractString,Symbol} && String(value) in choices && return String(value)
    throw(HSquaredError(:error, string("`", name, "` must be one of ",
        join(string.('"', choices, '"'), ", "), "; got ", repr(value), ".")))
end

"""
    hs_control(; engine = "auto", backend = "auto", accelerator = "auto",
               precision = "float64", save = "minimal", engine_control = (;),
               se_method = "ai")

Settings for [`hsquared`](@ref), with the argument names of R's `hs_control()`.

- `engine`: `"auto"` (default) picks the fitting method from the formula;
  `"fit"` allows only R's default route; `"julia"` uses `engine_control.target`;
  `"validate"` checks the formula and data and returns the model specification
  without fitting. As in R, it does not check that the chosen `target` fits.
  R has no `"auto"`: it asks for a `target` for most models beyond the basic one.
- `engine_control`: a named tuple, for example
  `(target = "sparse_reml", iterations = 500)`. An unknown name is an error.
- `se_method`: `"ai"` or `"observed"`, the information matrix behind the
  asymptotic standard errors.

`backend`, `accelerator`, `precision` and `save` are recorded, as in R.

```julia
hs_control(engine_control = (target = "repeatability",))
```
"""
function hs_control(; engine = "auto", backend = "auto", accelerator = "auto",
        precision = "float64", save = "minimal", engine_control = (;), se_method = "ai",
        unknown...)
    isempty(unknown) || throw(HSquaredError(:error, string("`hs_control()` has no argument ",
        join(string.('`', keys(unknown), '`'), ", "), ". Fitting options such as `target` or `iterations` go in ",
        "`engine_control = (target = \"ai_reml\",)`.")))
    for (name, value) in (("backend", backend), ("accelerator", accelerator), ("save", save))
        value isa Union{AbstractString,Symbol} ||
            throw(HSquaredError(:error, string("`", name, "` must be text; got ", repr(value), ".")))
    end
    engine_control isa Union{NamedTuple,AbstractDict} || throw(HSquaredError(:error,
        "`engine_control` must be a named tuple, for example `(target = \"sparse_reml\",)`."))
    controls = _control_dict(engine_control)
    type = _match_choice(precision, ("float64", "float32"), "precision") == "float64" ? Float64 : Float32
    compute = try
        HSControl(backend = Symbol(backend), accelerator = Symbol(accelerator), precision = type, save = Symbol(save))
    catch err
        err isa ArgumentError || rethrow()
        throw(HSquaredError(:error, string("`hs_control()`: ", err.msg)))
    end
    return HSFitControl(
        _match_choice(engine, ("auto", "fit", "validate", "julia"), "engine"),
        (; controls...),
        _match_choice(se_method, ("ai", "observed"), "se_method"),
        compute,
    )
end

backend_info(control::HSFitControl) = backend_info(control.compute)

function Base.show(io::IO, c::HSFitControl)
    print(io, "hs_control(engine = \"", c.engine, "\", se_method = \"", c.se_method, '"')
    isempty(c.engine_control) || print(io, ", engine_control = ", c.engine_control)
    print(io, ')')
end

# What resolve_target() needs to know about a model.
function _spec_summary(spec, REML)
    animal = haskey(spec.random, :animal) ? spec.random[:animal] : nothing
    return (formula = spec.formula isa HSFormula ? spec.formula.source : "<formula>", random = collect(keys(spec.random)),
        multivariate = _fit_field(spec.response, :multivariate) === true,
        random_regression = _fit_field(animal, :design) == "random_regression",
        family = spec.family.family, reml = REML)
end

# "auto" is R's default route where R has one, and otherwise the target the
# formula implies. Naming a `target` selects the engine route, as in R.
function _resolve_engine(summary, control::HSFitControl)
    control.engine == "auto" || return control
    extra = setdiff(summary.random, [:animal])
    basic = summary.family == "gaussian" && !summary.random_regression &&
        (isempty(extra) || (summary.multivariate && :permanent in extra))
    uses_engine = haskey(control.engine_control, :target) ||
        haskey(control.engine_control, :variance_components)
    return HSFitControl(basic && !uses_engine ? "fit" : "julia", control.engine_control,
        control.se_method, control.compute)
end

# Plain route output to R-shaped containers: equal-length columns become a table,
# (names, values) a named vector, anything else a named list.
_wrap_result(x, key = :none) = x
function _wrap_result(x::NamedTuple, key = :none)
    keys(x) == (:names, :values) && return HSNamed(collect(String, x.names), collect(x.values))
    columns = !isempty(x) && all(v -> v isa AbstractVector, values(x)) && allequal(length.(values(x)))
    if columns && !endswith(String(key), "_plot_data")
        return HSTable([k => v for (k, v) in pairs(x)])
    end
    return HSList([k => _wrap_result(v, k) for (k, v) in pairs(x)]...)
end

function _resolve_reml(REML, method)
    REML === nothing || REML isa Bool || _stop("`REML` must be `true` or `false`.")
    method === nothing && return something(REML, true)
    name = method isa Union{AbstractString,Symbol} ? uppercase(String(method)) : ""
    name in ("REML", "ML") || _stop(
        "`method` must be :REML or :ML (or the corresponding string). Got $(repr(method)).")
    reml = name == "REML"
    REML === nothing || REML == reml || _stop(
        "`REML = $REML` conflicts with `method = :$name`. Use `REML = $reml` or omit it.")
    return reml
end

"""
    hsquared(formula, data; family = :gaussian, REML = nothing, method = nothing,
             control = hs_control())

Fit a quantitative-genetic model written as in the R package hsquared.
Experimental: check [`validation_status`](@ref) before relying on a model type.

Write the formula with `@hs(...)`. Where Julia would read it differently from R,
`@hs` stops and prints the `hs"..."` text to use instead. `data` is any table: a
DataFrame, a CSV file read with CSV.jl, or a named tuple of columns.

The default is restricted maximum likelihood (`method = :REML`, or `REML = true`).
For maximum likelihood (`method = :ML`, or `REML = false`), use
`control = hs_control(engine = "julia")` for a univariate Gaussian animal model.
The dense `fit_animal_model` target supports both methods. Strings and symbols
are case-insensitive. If supplied together, `REML` and `method` must agree.

Text columns become factors whose levels are sorted as an English R session sorts
them (`a`, `A`, `b`, `B`); the first level is the reference. R in the C locale
sorts capitals first. To set the order yourself, make the column an [`HSFactor`](@ref).

```julia
ped = (id = ["a", "b", "c"], sire = [missing, missing, "a"], dam = [missing, missing, "b"])
fit = hsquared(@hs(y ~ sex + animal(1 | id, pedigree = ped)), dat)
summary(fit)
heritability(fit)
```

`fit.spec.target` names the fitting method; as in R, it is absent for
`target = "fit_animal_model"`. When it is not R's default
route, a message names it. With `control = hs_control(engine = "validate")` the
checked model specification is returned and nothing is fitted.
"""
function hsquared(formula::HSFormula, data; family = :gaussian, REML = nothing, method = nothing,
        control = hs_control(), kwargs...)
    control isa HSFitControl ||
        throw(HSquaredError(:error, "`control` must be created by `hs_control()`."))
    haskey(kwargs, :pedigree) && throw(HSquaredError(:error,
        "`pedigree` goes inside the formula: `@hs(y ~ animal(1 | id, pedigree = ped))`."))
    isempty(kwargs) || throw(HSquaredError(:error, string("`hsquared()` does not accept ",
        join(string.('`', keys(kwargs), '`'), ", "), ". Those arguments would be ignored. ",
        "Engine options belong in `control = hs_control(engine_control = (...,))`.")))

    try
        return _hsquared(formula, data, family, _resolve_reml(REML, method), control)
    catch err
        err isa HSquaredError || rethrow()
        throw(HSquaredError(err.class, _julia_text(err.message)))
    end
end

"""
    StatsAPI.fit(HSquaredFit, formula::HSFormula, data; kwargs...)

Fit the same model as [`hsquared`](@ref), with the same keywords and defaults.
"""
function fit(::Type{HSquaredFit}, formula::HSFormula, data; family = :gaussian,
        REML = nothing, method = nothing, control = hs_control(), kwargs...)
    return hsquared(formula, data; family, REML, method, control, kwargs...)
end

# R allows count families only on the targets that fit them; "auto" may still pick one.
function _allowed_families(control::HSFitControl)
    target = get(control.engine_control, :target, nothing)
    target == "genetic_gllvm" && return ("poisson",)
    picks = target === nothing && control.engine != "fit" && !haskey(control.engine_control, :variance_components)
    return target == "nongaussian" || picks ? ("gaussian", "poisson", "binomial") : ("gaussian",)
end

# The checks and engine routes carry R's messages word for word. Shown to a Julia user, the
# code inside them must run in Julia: `list(target = "x")` becomes `(target = "x",)`, and so on.
function _julia_text(text::AbstractString)
    s = replace(String(text), r"\b(engine_control|initial)\$" => s"\1.", "attr(fit, \"bridge_errors\")" => "fit.bridge_errors",
        "TRUE" => "true", "FALSE" => "false", "Suppress with suppressWarnings() if" => "Ignore this warning if",
        r"hsquared\(\n(\s+)(.+?),\n(\s+)data = ([^\s,]+),\n" => s"hsquared(\n\1hs\"\2\",\n\3\4;\n",
        r"hsquared\(\n(\s+)(.+?),\n(\s+)data = ([^\s,]+)\n" => s"hsquared(\n\1hs\"\2\",\n\3\4\n")
    while (at = findfirst(r"\blist\(", s)) !== nothing
        open_, depth, commas, close_ = last(at), 0, 0, nothing
        for i in eachindex(s)
            i < open_ && continue
            depth += s[i] == '(' ? 1 : s[i] == ')' ? -1 : 0
            commas += depth == 1 && s[i] == ','
            depth == 0 && (close_ = i; break)
        end
        close_ === nothing && break
        inner = replace(s[nextind(s, open_):prevind(s, close_)], r"\b(\d+)L\b" => s"\1")
        s = string(s[1:prevind(s, first(at))], '(', inner, commas == 0 ? ",)" : ")", s[nextind(s, close_):end])
    end
    occursin("no fixed predictors", s) &&
        (s *= " Keep only the intercept and the random effect, for example `count ~ 1 + animal(1 | id, pedigree = ped)`.")
    occursin(r"row(/column)? names matching", s) &&
        (s *= " In Julia, attach them with `HSMatrix(M; rownames = ids, colnames = names)`.")
    return s
end

# A target the user names must have its term in the formula. R: the checks in hsquared(), with its text.
const _TARGET_TERM = Dict{Symbol,Tuple{Vector{Symbol},String,String}}(        # terms, `source` where it matters, text
    :repeatability => ([:permanent], "", "a `permanent(1 | id)` term alongside `animal(1 | id, ...)` in the formula."),
    :two_effect => ([:common_env, :maternal_genetic], "", "a `common_env(1 | group)` term, or a `maternal_genetic(1 | dam)` term, " *
        "alongside `animal(1 | id, ...)` in the formula."),
    :multi_effect => ([:iid_effects], "", "an `animal(1 | id, ...)` term plus one or more bare `(1 | group)` i.i.d. random effects in the formula."),
    :direct_maternal => ([:maternal_genetic], "", "a `maternal_genetic(1 | dam)` term alongside `animal(1 | id, pedigree = ped)` in the formula. " *
        "This is the opt-in correlated direct-maternal model (Phase 4). The INDEPENDENT two-effect maternal model uses `target = \"two_effect\"` instead."),
    :snp_blup => ([:genomic], "markers", "a `genomic(1 | id, markers = M)` term (a raw marker matrix). SNP-BLUP estimates marker effects, " *
        "so a precomputed `Ginv` cannot be used."),
    :single_step_construct => ([:single_step], "construct", "a `single_step(1 | id, pedigree = ped, markers = M)` term in the formula."),
    :metafounder_single_step => ([:single_step], "metafounder_construct",
        "`single_step(1 | id, pedigree = ped, markers = M, group = mf_group, Gamma = Gamma)` in the formula."),
    :metafounder => ([:metafounder], "", "`metafounder(1 | id, pedigree = ped, group = mf_group, Gamma = Gamma)` in the formula."),
    :relmat => ([:relmat], "", "a `relmat(1 | id, K = K)` term in the formula."),
    :precision => ([:precision], "", "a `precision(1 | id, Q = Q)` term in the formula."),
    :genomic => ([:genomic], "", "a `genomic(1 | id, Ginv = Ginv)` term in the formula."),
    :single_step => ([:single_step], "", "a `single_step(1 | id, Hinv = Hinv)` term in the formula."),
)

function _check_target_term(spec, target::Symbol)
    haskey(_TARGET_TERM, target) || return nothing
    terms, source, text = _TARGET_TERM[target]
    found = findfirst(k -> haskey(spec.random, k), terms)
    has(src) = found !== nothing && String(spec.random[terms[found]].source) == src
    target === :single_step_construct && has("metafounder_construct") && _abort_unsupported(
        "`single_step()` with `group` and `Gamma` is the planned `target = \"metafounder_single_step\"` contract, ",
        "not the ordinary `target = \"single_step_construct\"` path.")
    (found === nothing || !(isempty(source) || has(source))) &&
        _abort_unsupported("`target = \"", target, "\"` requires ", text)
    return nothing
end

function _hsquared(formula, data, family, REML, control)
    spec = build_model_spec(formula, data; family, REML, allow_families = _allowed_families(control))
    summary = _spec_summary(spec, REML)
    chosen = _resolve_engine(summary, control)
    REML || chosen.engine == "julia" || _abort_unsupported(
        "ML estimation is unavailable with this engine. For a univariate Gaussian animal model, ",
        "use `method = :ML, control = hs_control(engine = \"julia\")`. Otherwise use `REML = true`.")
    control.engine == "validate" && return spec

    payload = build_payload(spec)
    warned = spec_checks(payload, chosen)
    # The R bridge refuses ML even for the dense optimizer. Only select that
    # optimizer here for its supported model. fit_payload still checks its keys.
    dense_ml = !REML && chosen.engine == "julia" && summary.family == "gaussian" &&
        !summary.multivariate && !summary.random_regression && summary.random == [:animal] &&
        isequal(get(chosen.engine_control, :target, "fit_animal_model"), "fit_animal_model")
    target = dense_ml ? :fit_animal_model : resolve_target(summary, chosen)
    _check_target_term(spec, target)
    # R asks for this target by name; here it may have been chosen for the user
    target === :random_regression && !haskey(control.engine_control, :target) &&
        append!(warned, _warn_rr_response_scale(payload))
    fitted = fit_payload(payload, target;
        engine_control = chosen.engine_control, se_method = chosen.se_method)
    if target !== :fit && !haskey(control.engine_control, :target)
        @info "hsquared(): fitting with target = \"$(target)\"."
    end
    warned = _julia_text.(vcat(warned, fitted.warnings))
    foreach(text -> @warn(text), warned)
    fit = HSquaredFit(; formula, spec = fitted.spec, payload,
        native = fitted.native, result = _wrap_result(fitted.result), warnings = warned,
        bridge_errors = get(fitted, :bridge_errors, Dict{String,String}()))
    _attach_summary_metadata!(fit)
    return fit
end

hsquared(::HSFormula; kwargs...) = throw(HSquaredError(:error, haskey(kwargs, :data) ?
    "Give the data as the second argument, without a name: `hsquared(formula, dat)`." : "`data` is required."))
hsquared(; kwargs...) = throw(HSquaredError(:error, "`formula` is required."))
hsquared(::Any, args...; kwargs...) = throw(HSquaredError(:error,
    "Write the formula as `@hs(y ~ sex + animal(1 | id, pedigree = ped))` or as text, " *
    "`hs\"y ~ sex + animal(1 | id, pedigree = ped)\"`."))

# R checks for a multivariate fit before it notices a missing direction, so
# these answer a one-argument call with R's guidance. `direction` may also be
# given by name, as in R.
for f in (:evolvability, :conditional_evolvability, :autonomy, :respondability, :variance_along_gradient)
    @eval $f(fit::HSquaredFit; direction = nothing, kwargs...) = $f(fit, direction; kwargs...)
end

# What gwas() reads from a fit (R: object$payload and object$result).
function gwas_inputs(fit::HSquaredFit)
    p, r = fit.payload, fit.result
    vc = get(r, :variance_components, nothing)
    column(name) = vc isa HSTable ? last(only(c for c in getfield(vc, :columns) if first(c) === name)) : nothing
    pedigree = _fit_field(p, :pedigree)
    return gwas_inputs((
        family = _fit_field(p, :family), converged = get(r, :converged, nothing),
        optimizer_status = _fit_field(get(r, :diagnostics, nothing), :optimizer_status),
        y = _fit_field(p, :y), X = _fit_field(p, :X), Z = _fit_field(p, :Z), ids = _fit_field(p, :ids),
        sire = _fit_field(pedigree, :sire), dam = _fit_field(pedigree, :dam),
        components = column(:component), estimates = column(:estimate),
    ))
end

# R refuses an unsuitable fit before it notices that the markers are missing.
function gwas(fit::HSquaredFit)
    _validate_gwas_fit(gwas_inputs(fit))
    throw(HSquaredError("`gwas()` needs a marker matrix: `gwas(fit, markers; rownames = ids)`."))
end
