# The R-like entry points: hs_control() and hsquared(). This file only joins the
# formula reader (formula.jl), the model specification (model_spec.jl), the fit
# routing (hs_route.jl) and the fit object (hs_fit.jl); it computes nothing.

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
    v = lowercase(String(value))
    v in choices && return v
    throw(HSquaredError(:error, string("`", name, "` must be one of ",
        join(string.('"', choices, '"'), ", "), "; got \"", value, "\".")))
end

"""
    hs_control(; engine = "auto", backend = "auto", accelerator = "auto",
               precision = "float64", save = "minimal", engine_control = (;),
               se_method = "ai")

Settings for [`hsquared`](@ref), with the argument names of R's `hs_control()`.

- `engine`: `"auto"` (default) picks the fitting method from the formula;
  `"fit"` allows only R's default route; `"julia"` uses `engine_control.target`;
  `"validate"` checks the model and returns its specification without fitting.
  R has no `"auto"`: it asks for a `target` for every model beyond the basic one.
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
        precision = "float64", save = "minimal", engine_control = (;), se_method = "ai")
    engine_control isa Union{NamedTuple,AbstractDict} || throw(HSquaredError(:error,
        "`engine_control` must be a named tuple, for example `(target = \"sparse_reml\",)`."))
    controls = _control_dict(engine_control)
    type = _match_choice(precision, ("float64", "float32"), "precision") == "float64" ? Float64 : Float32
    return HSFitControl(
        _match_choice(engine, ("auto", "fit", "validate", "julia"), "engine"),
        (; controls...),
        _match_choice(se_method, ("ai", "observed"), "se_method"),
        HSControl(backend = Symbol(backend), accelerator = Symbol(accelerator),
            precision = type, save = Symbol(save)),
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
    return (random = collect(keys(spec.random)),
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

"""
    hsquared(formula, data; family = :gaussian, REML = true, control = hs_control())

Fit a quantitative-genetic model written as in the R package hsquared.
Experimental: check [`validation_status`](@ref) before relying on a model type.

Write the formula with `@hs(...)`. Where Julia would read it differently from R,
`@hs` stops and prints the `hs"..."` text to use instead. `data` is any table: a
DataFrame, a CSV file read with CSV.jl, or a named tuple of columns.

```julia
ped = (id = ["a", "b", "c"], sire = [missing, missing, "a"], dam = [missing, missing, "b"])
fit = hsquared(@hs(y ~ sex + animal(1 | id, pedigree = ped)), dat)
summary(fit)
heritability(fit)
```

The fitting method is stored in `fit.spec.target`. When it is not R's default
route, a message names it. With `control = hs_control(engine = "validate")` the
checked model specification is returned and nothing is fitted.
"""
function hsquared(formula::HSFormula, data; family = :gaussian, REML = true,
        control = hs_control(), kwargs...)
    control isa HSFitControl ||
        throw(HSquaredError(:error, "`control` must be created by `hs_control()`."))
    isempty(kwargs) || throw(HSquaredError(:error, string("`hsquared()` does not accept ",
        join(string.('`', keys(kwargs), '`'), ", "), ". Those arguments would be ignored. ",
        "Engine options belong in `control = hs_control(engine_control = (...,))`.")))

    spec = build_model_spec(formula, data; family, REML,
        allow_families = ("gaussian", "poisson", "binomial"))
    control.engine == "validate" && return spec

    summary = _spec_summary(spec, REML)
    chosen = _resolve_engine(summary, control)
    payload = build_payload(spec)
    warned = spec_checks(payload, chosen)
    target = resolve_target(summary, chosen)
    # R asks for this target by name; here it may have been chosen for the user
    target === :random_regression && !haskey(control.engine_control, :target) &&
        append!(warned, _warn_rr_response_scale(payload))
    fitted = fit_payload(payload, target;
        engine_control = chosen.engine_control, se_method = chosen.se_method)
    if target !== :fit && !haskey(control.engine_control, :target)
        @info "hsquared(): fitting with target = \"$(target)\"."
    end
    append!(warned, fitted.warnings)
    foreach(text -> @warn(text), warned)
    return HSquaredFit(; formula, spec = fitted.spec, payload,
        native = fitted.native, result = _wrap_result(fitted.result), warnings = warned)
end

hsquared(::HSFormula; kwargs...) = throw(HSquaredError(:error, "`data` is required."))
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
