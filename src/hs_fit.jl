# Fit object and the small value types the R-twin extractors return.
#
# `HSquaredFit.result` holds the same keys, nesting, labels and units as the R
# package's `fit$result`; the extractors in hs_extractors.jl only read it (and the
# payload where R does). R's data frame is `HSTable`, R's named vector is
# `HSNamed`, R's matrix with dimnames is `HSMatrix`, R's `NA` is `missing`.

import Tables

# ---------------------------------------------------------------------------
# Errors
# ---------------------------------------------------------------------------

"""
    HSquaredError(class, message)

Error raised where the R package stops. `class` is R's condition class when R
has one (for example `:hsquared_unsupported_syntax`), otherwise `:error`.
"""
struct HSquaredError <: Exception
    class::Symbol
    message::String
end
HSquaredError(message::AbstractString) = HSquaredError(:error, String(message))
Base.showerror(io::IO, e::HSquaredError) = print(io, "HSquaredError: ", e.message)

# ---------------------------------------------------------------------------
# HSList: an insertion-ordered Symbol => value map (R's named list)
# ---------------------------------------------------------------------------

"""
    HSList(pairs...)

Ordered map from `Symbol` to value, standing in for an R named list. Fields are
reachable by `list.name` as well as `list[:name]`.
"""
struct HSList <: AbstractDict{Symbol,Any}
    order::Vector{Symbol}
    data::Dict{Symbol,Any}
end
HSList() = HSList(Symbol[], Dict{Symbol,Any}())
function HSList(ps::Pair...)
    l = HSList()
    for (k, v) in ps
        l[Symbol(k)] = v
    end
    l
end
Base.length(l::HSList) = length(l.order)
Base.haskey(l::HSList, k::Symbol) = haskey(l.data, k)
Base.getindex(l::HSList, k::Symbol) = l.data[k]
Base.get(l::HSList, k::Symbol, default) = get(l.data, k, default)
function Base.setindex!(l::HSList, v, k::Symbol)
    haskey(l.data, k) || push!(l.order, k)
    l.data[k] = v
    l
end
function Base.delete!(l::HSList, k::Symbol)
    if haskey(l.data, k)
        delete!(l.data, k)
        filter!(!=(k), l.order)
    end
    l
end
Base.keys(l::HSList) = copy(l.order)
function Base.iterate(l::HSList, i::Int = 1)
    i > length(l.order) && return nothing
    k = l.order[i]
    (k => l.data[k], i + 1)
end
Base.copy(l::HSList) = HSList(copy(l.order), copy(l.data))
function Base.getproperty(l::HSList, s::Symbol)
    (s === :order || s === :data) && return getfield(l, s)
    haskey(getfield(l, :data), s) ? getfield(l, :data)[s] : nothing
end
Base.propertynames(l::HSList, ::Bool = false) = Tuple(l.order)

# ---------------------------------------------------------------------------
# HSNamed: named vector
# ---------------------------------------------------------------------------

"""
    HSNamed(names, values)

A vector whose entries have names (R's named vector). Index by name or position.
"""
struct HSNamed{T}
    names::Vector{String}
    values::Vector{T}
    function HSNamed{T}(names, values) where {T}
        length(names) == length(values) ||
            throw(ArgumentError("HSNamed needs one name per value"))
        new{T}(String.(names), convert(Vector{T}, values))
    end
end
HSNamed(names, values::AbstractVector{T}) where {T} = HSNamed{T}(names, collect(values))
Base.length(x::HSNamed) = length(x.values)
Base.size(x::HSNamed) = (length(x.values),)
Base.keys(x::HSNamed) = x.names
Base.values(x::HSNamed) = x.values
Base.iterate(x::HSNamed, s...) = iterate(x.values, s...)
Base.eltype(::Type{HSNamed{T}}) where {T} = T
Base.getindex(x::HSNamed, i::Integer) = x.values[i]
function Base.getindex(x::HSNamed, name::Union{AbstractString,Symbol})
    i = findfirst(==(String(name)), x.names)
    i === nothing && throw(KeyError(name))
    x.values[i]
end
Base.haskey(x::HSNamed, name::Union{AbstractString,Symbol}) = String(name) in x.names

# ---------------------------------------------------------------------------
# HSMatrix: matrix with optional dimnames
# ---------------------------------------------------------------------------

"""
    HSMatrix(values, rownames, colnames)

A numeric matrix with optional row and column names (R's dimnames). It behaves
as an ordinary `AbstractMatrix`.
"""
struct HSMatrix{T} <: AbstractMatrix{T}
    values::Matrix{T}
    rownames::Union{Nothing,Vector{String}}
    colnames::Union{Nothing,Vector{String}}
end
# Decimal names are written as R's as.character() writes them: 1.0 is "1", 100000.0 is "1e+05".
_name_text(x) = x isa AbstractFloat ? _r_as_character(x) : string(x)
function HSMatrix(values::AbstractMatrix{T}, rn = nothing, cn = nothing;
        rownames = rn, colnames = cn) where {T}
    rows = rownames === nothing ? nothing : String[_name_text(x) for x in rownames]
    cols = colnames === nothing ? nothing : String[_name_text(x) for x in colnames]
    rows === nothing || length(rows) == size(values, 1) ||
        throw(ArgumentError("rownames length must match the number of rows"))
    cols === nothing || length(cols) == size(values, 2) ||
        throw(ArgumentError("colnames length must match the number of columns"))
    return HSMatrix{T}(Matrix{T}(values), rows, cols)
end
Base.size(m::HSMatrix) = size(m.values)
Base.getindex(m::HSMatrix, i::Int, j::Int) = m.values[i, j]
Base.IndexStyle(::Type{<:HSMatrix}) = IndexCartesian()
# Print the row and column names, as R does; without names, print as any matrix.
function Base.show(io::IO, mime::MIME"text/plain", m::HSMatrix)
    m.rownames === nothing && m.colnames === nothing && return show(io, mime, m.values)
    nr, nc = size(m)
    rows = m.rownames === nothing ? ["[$i,]" for i in 1:nr] : m.rownames
    cols = m.colnames === nothing ? ["[,$j]" for j in 1:nc] : m.colnames
    print_table(io, HSTable([Symbol(cols[j]) => m.values[:, j] for j in 1:nc]; rownames = rows))
end

# ---------------------------------------------------------------------------
# HSTable: R data.frame
# ---------------------------------------------------------------------------

"""
    HSTable(columns; rownames = nothing, attrs = Dict())
    HSTable(:a => [1, 2], :b => ["x", "y"])

A labelled table that prints like an R data.frame and follows the Tables.jl
interface. `t.estimate` and `t[:estimate]` return a column. `rownames` is
`nothing` for R's automatic row names. `attrs` carries R attributes such as
`:interpretation`.
"""
struct HSTable
    columns::Vector{Pair{Symbol,AbstractVector}}
    rownames::Union{Nothing,Vector{String}}
    attrs::Dict{Symbol,Any}
end
HSTable(columns::Vector{<:Pair}; rownames = nothing, attrs = Dict{Symbol,Any}()) =
    HSTable(Pair{Symbol,AbstractVector}[Symbol(k) => v for (k, v) in columns],
        rownames === nothing ? nothing : String.(rownames), Dict{Symbol,Any}(attrs))
HSTable(ps::Pair...; kw...) = HSTable(collect(Pair, ps); kw...)

_cols(t::HSTable) = getfield(t, :columns)
Base.names(t::HSTable) = String[string(first(c)) for c in _cols(t)]
Base.propertynames(t::HSTable, ::Bool = false) = (:columns, :rownames, :attrs, Symbol.(names(t))...)
function Base.getproperty(t::HSTable, s::Symbol)
    (s === :columns || s === :rownames || s === :attrs) && return getfield(t, s)
    t[s]
end
function Base.getindex(t::HSTable, s::Symbol)
    for (k, v) in _cols(t)
        k === s && return v
    end
    throw(KeyError(s))
end
Base.getindex(t::HSTable, s::AbstractString) = t[Symbol(s)]
Base.haskey(t::HSTable, s::Symbol) = any(c -> first(c) === s, _cols(t))
Base.size(t::HSTable) = (isempty(_cols(t)) ? 0 : length(last(first(_cols(t)))), length(_cols(t)))
Base.size(t::HSTable, d::Integer) = size(t)[d]
Base.getindex(t::HSTable, i::Integer, s::Symbol) = t[s][i]

Tables.istable(::Type{HSTable}) = true
Tables.columnaccess(::Type{HSTable}) = true
Tables.columns(t::HSTable) = t
Tables.columnnames(t::HSTable) = Tuple(first.(_cols(t)))
Tables.getcolumn(t::HSTable, s::Symbol) = t[s]
Tables.getcolumn(t::HSTable, i::Int) = last(_cols(t)[i])

# ---------------------------------------------------------------------------
# R-style number formatting and printing
# ---------------------------------------------------------------------------

# Number of significant digits (<= digits) and decimal exponent of |x| after
# rounding to `digits` significant digits, as R's formatReal computes them.
function _sig_exp(x::Real, digits::Int)
    x == 0 && return (1, 0)
    s = Base.Ryu.writeexp(abs(Float64(x)), digits - 1)
    m, e = split(s, 'e')
    mant = replace(m, "." => "")
    nsig = digits - (length(mant) - length(rstrip(mant, '0')))
    (max(nsig, 1), parse(Int, e))
end

"""
    r_format(x; digits = 7)

Format a numeric vector the way R's `format()` does: one common number of decimals
(or scientific notation), right-aligned to a common width. `missing` prints `NA`.
"""
function r_format(x::AbstractVector; digits::Int = 7)
    isempty(x) && return String[]
    fin = [v for v in x if v !== missing && isfinite(v)]
    out = Vector{String}(undef, length(x))
    if isempty(fin)
        for (i, v) in pairs(x)
            out[i] = v === missing ? "NA" : isnan(v) ? "NaN" : v > 0 ? "Inf" : "-Inf"
        end
        w = maximum(length, out)
        return lpad.(out, w)
    end
    se = [_sig_exp(v, digits) for v in fin]
    neg = any(<(0), fin)
    rgt = maximum(max(0, s - e - 1) for (s, e) in se)
    left = maximum(max(1, e + 1) for (_, e) in se)
    wF = (neg ? 1 : 0) + left + (rgt > 0 ? rgt + 1 : 0)
    mxsig = maximum(first, se)
    bige = any(e -> abs(e[2]) >= 100, se)
    wE = (neg ? 1 : 0) + (mxsig > 1 ? mxsig + 1 : 1) + (bige ? 5 : 4)
    for (i, v) in pairs(x)
        if v === missing
            out[i] = "NA"
        elseif isnan(v)
            out[i] = "NaN"
        elseif isinf(v)
            out[i] = v > 0 ? "Inf" : "-Inf"
        elseif wF <= wE
            out[i] = Base.Ryu.writefixed(Float64(v), rgt)
        else
            out[i] = Base.Ryu.writeexp(Float64(v), mxsig - 1)
        end
    end
    w = maximum(length, out)
    lpad.(out, w)
end

_fmt_cell(v::Missing) = "NA"
_fmt_cell(v::Bool) = v ? "TRUE" : "FALSE"
_fmt_cell(v) = string(v)

function _format_column(v::AbstractVector)
    T = nonmissingtype(eltype(v))
    if T <: AbstractFloat
        r_format(v)
    elseif T <: AbstractString
        [x === missing ? "<NA>" : String(x) for x in v]
    else
        [_fmt_cell(x) for x in v]
    end
end

"""
    print_table(io, t; rownames = true, width = 80)

Print a table as R's `print.data.frame` does.
"""
function print_table(io::IO, t::HSTable; rownames::Bool = true, width::Int = 80)
    nr, nc = size(t)
    if nc == 0
        println(io, "data frame with 0 columns and ", nr, " rows")
        return
    end
    if nr == 0
        println(io, "[1] ", join(names(t), " "))
        println(io, "<0 rows> (or 0-length row.names)")
        return
    end
    rn = t.rownames === nothing ? string.(1:nr) : t.rownames
    rnw = rownames ? maximum(length, rn) : 0
    cells = [_format_column(v) for (_, v) in _cols(t)]
    heads = names(t)
    colw = [max(length(heads[j]), maximum(length, cells[j])) for j in 1:nc]
    start = 1
    while start <= nc
        stop = start
        used = rnw + 1 + colw[start]
        while stop < nc && used + 1 + colw[stop+1] <= width
            stop += 1
            used += 1 + colw[stop]
        end
        println(io, rownames ? rpad("", rnw) : "", join((" " * lpad(heads[j], colw[j]) for j in start:stop), ""))
        for i in 1:nr
            println(io, rownames ? rpad(rn[i], rnw) : "",
                join((" " * lpad(cells[j][i], colw[j]) for j in start:stop), ""))
        end
        start = stop + 1
    end
end
function Base.show(io::IO, ::MIME"text/plain", t::HSTable)
    if get(t.attrs, :class, nothing) == "hs_fit_diagnostics"
        println(io, "<hs_fit_diagnostics>")
        print_table(io, t; rownames = false)
    else
        print_table(io, t)
    end
end
Base.show(io::IO, t::HSTable) = show(io, MIME("text/plain"), t)

function Base.show(io::IO, ::MIME"text/plain", x::HSNamed)
    vals = eltype(x.values) <: AbstractFloat ? r_format(x.values) :
           [_fmt_cell(v) for v in x.values]
    w = max(maximum(length, vals; init = 0), maximum(length, x.names; init = 0))
    per = max(1, div(80, w + 1))
    for s in 1:per:length(vals)
        r = s:min(s + per - 1, length(vals))
        println(io, join((lpad(x.names[i], w) * " " for i in r), ""))
        println(io, join((lpad(vals[i], w) * " " for i in r), ""))
    end
end
Base.show(io::IO, x::HSNamed) = show(io, MIME("text/plain"), x)

# ---------------------------------------------------------------------------
# The fit
# ---------------------------------------------------------------------------

"""
    HSquaredFit(; formula, spec, payload, native, result, warnings, engine)

A fitted model as the R package's `hsquared_fit` holds it. `spec` carries
`method`, `family` (with `family` and `link`) and `target`; `result` has R's
`fit.result` keys, nesting, labels and units. Every extractor reads `result`
only (and the payload where R does); none refits.
"""
mutable struct HSquaredFit
    formula::Any
    spec::Any
    payload::Any
    native::Any
    result::AbstractDict{Symbol,Any}
    warnings::Vector{String}
    engine::String
    bridge_errors::Dict{String,String}   # full text of post-fit steps that failed, by engine function
end
HSquaredFit(; formula = nothing, spec = (; method = "REML", family = (; family = "gaussian", link = "identity"), target = nothing),
    payload = nothing, native = nothing, result = HSList(), warnings = String[], engine = "HSquared.jl",
    bridge_errors = Dict{String,String}()) =
    HSquaredFit(formula, spec, payload, native, result, warnings, engine, bridge_errors)

# Field of a NamedTuple, dictionary or struct; `nothing` when absent.
function _fit_field(x, name::Symbol)
    x === nothing && return nothing
    x isa AbstractDict && return get(x, name, nothing)
    hasproperty(x, name) ? getproperty(x, name) : nothing
end
_fit_field(x, names::Symbol...) = foldl((a, n) -> _fit_field(a, n), names; init = x)

# Value or `default` when `x` is `nothing` (R's `%||%`).
_or(x, default) = x === nothing ? default : x

function _target_label(fit::HSquaredFit)
    t = _fit_field(fit.spec, :target)
    (t === nothing || isempty(string(t))) ? "default animal" : string(t)
end
_target(fit::HSquaredFit) = (t = _fit_field(fit.spec, :target); t === nothing ? nothing : string(t))

function _formula_label(fit::HSquaredFit)
    f = fit.formula
    f === nothing && (f = _fit_field(fit.spec, :formula))
    f === nothing && return nothing
    f isa AbstractString && return String(f)
    s = _fit_field(f, :source)
    s === nothing ? string(f) : String(s)
end

# R's `signif(x, 4)` then `format()`.
_signif(x::Real, d::Int) = x == 0 || !isfinite(x) ? Float64(x) : round(Float64(x), sigdigits = d)
_fmt4(v::AbstractVector) = r_format([x === missing ? missing : _signif(x, 4) for x in v])
_fmt4(v::Real) = only(_fmt4([v]))

function Base.show(io::IO, ::MIME"text/plain", fit::HSquaredFit)
    println(io, "<hsquared_fit>")
    f = _formula_label(fit)
    f === nothing || println(io, "  formula: ", f)
    println(io, "  target: ", _target_label(fit))
    println(io, "  engine: ", _or(fit.engine, "unknown"))
    println(io, "  family: ", _or(_fit_field(fit.spec, :family, :family), "unknown"))
    println(io, "  method: ", _or(_fit_field(fit.spec, :method), "unknown"))
    conv = get(fit.result, :converged, nothing)
    conv === nothing || println(io, "  converged: ", conv === true ? "TRUE" : "FALSE")
    if _gen_corr_boundary(fit) === true
        println(io, "  genetic correlation boundary: TRUE ",
            "(|r_g| >= 1 - 1e-6; SEs and Wald CIs are not reportable)")
    end
    if _not_converged(fit)
        println(io, "  heritability: not reportable (fit did not converge)")
        _warn_if_unusable(fit)
    else
        _print_fit_peek(io, fit)
    end
    b = get(fit.result, :genomic_boundary, nothing)
    if b !== nothing
        println(io, "  genomic boundary status: ", b.status)
        if b.status in ("boundary_lower", "boundary_upper")
            println(io, "  genomic ratio (scientific endpoint): ", _r_num(b.profile_ratio))
            println(io, "  genomic ratio (numerical MME): ", _r_num(b.numerical_ratio))
        end
    end
    nothing
end
Base.show(io::IO, fit::HSquaredFit) = show(io, MIME("text/plain"), fit)

# A number as R's `cat()` shows it: up to 7 significant digits, no padding.
function _r_num(x)
    x isa Real || return string(x)
    strip(only(r_format([x])))
end

function _print_fit_peek(io::IO, fit::HSquaredFit)
    h2 = get(fit.result, :heritability, nothing)
    if h2 isa HSTable && haskey(h2, :estimate)
        labels = haskey(h2, :term) ? h2.term : haskey(h2, :component) ? h2.component :
                 string.(1:size(h2, 1))
        est = _fmt4(h2.estimate)
        peek = join((string(l, "=", e) for (l, e) in zip(labels, est)), ", ")
        println(io, "  heritability: ", peek)
    elseif h2 isa Real
        println(io, "  heritability: ", _fmt4(h2))
    end
end

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

"""
    HSquaredFitSummary

What `summary(fit)` returns: the fit's headline fields, with the experimental
uncertainty fields left out when the fit is not reportable.
"""
struct HSquaredFitSummary
    fields::HSList
end
Base.getproperty(s::HSquaredFitSummary, name::Symbol) = name === :fields ? getfield(s, :fields) : getfield(s, :fields)[name]
Base.propertynames(s::HSquaredFitSummary, ::Bool = false) = Tuple(keys(getfield(s, :fields)))

function Base.summary(fit::HSquaredFit)
    reportable = !_not_converged(fit) && _boundary_flag(fit) !== true
    r = fit.result
    gated(name) = reportable ? get(r, name, nothing) : nothing
    HSquaredFitSummary(HSList(
        :formula => fit.formula,
        :engine => fit.engine,
        :method => _fit_field(fit.spec, :method),
        :target => _fit_field(fit.spec, :target),
        :family => _fit_field(fit.spec, :family),
        :variance_components => get(r, :variance_components, nothing),
        :heritability => get(r, :heritability, nothing),
        :fixed_effects => get(r, :fixed_effects, nothing),
        :diagnostics => get(r, :diagnostics, nothing),
        :genomic_boundary => get(r, :genomic_boundary, nothing),
        :converged => get(r, :converged, nothing),
        :at_boundary => _boundary_flag(fit),
        :at_boundary_class => _boundary_class(fit),
        :genetic_correlation_boundary => _gen_corr_boundary(fit),
        :heritability_interval => gated(:heritability_interval),
        :heritability_se => gated(:heritability_se),
        :variance_component_se => gated(:variance_component_se),
        :repeatability_interval => gated(:repeatability_interval),
    ))
end

function Base.show(io::IO, ::MIME"text/plain", s::HSquaredFitSummary)
    x = s.fields
    println(io, "<summary_hsquared_fit>")
    println(io, "  engine: ", _or(x[:engine], "unknown"))
    println(io, "  method: ", _or(x[:method], "unknown"))
    x[:converged] === nothing || println(io, "  converged: ", x[:converged] === true ? "TRUE" : "FALSE")
    if x[:genetic_correlation_boundary] === true
        println(io, "  genetic correlation boundary: TRUE ",
            "(|r_g| >= 1 - 1e-6; SEs and Wald CIs are not reportable)")
    end
    b = x[:genomic_boundary]
    if b !== nothing
        println(io, "  genomic boundary status: ", b.status)
        if b.status in ("boundary_lower", "boundary_upper")
            println(io, "  genomic ratio (scientific endpoint): ", _r_num(b.profile_ratio))
            println(io, "  genomic ratio (numerical MME): ", _r_num(b.numerical_ratio))
        end
    end
    if x[:at_boundary] === true
        if x[:at_boundary_class] == "negative"
            println(io, "  at boundary: TRUE (a variance component is NEGATIVE; the fit is ",
                "inadmissible, not a clean boundary, and heritability cannot be read ",
                "as an ordinary interior estimate)")
        else
            println(io, "  at boundary: TRUE (a variance component is at/near zero; ",
                "heritability is a boundary estimate, not an ordinary interior one)")
        end
    end
    _print_uncertainty(io, x)
    nothing
end
Base.show(io::IO, s::HSquaredFitSummary) = show(io, MIME("text/plain"), s)

function _print_uncertainty(io::IO, x::HSList)
    fmt(v) = _fmt4(v)
    t = x[:target]
    univariate = t === nothing || string(t) in ("ai_reml", "sparse_reml")
    if x[:heritability_se] !== nothing || x[:heritability_interval] !== nothing
        println(io, "  heritability uncertainty (experimental; ",
            univariate ? "directional-conservative / not coverage-calibrated" :
            "not coverage-calibrated; no coverage study for this route",
            "; asymptotic REML):")
        x[:heritability_se] === nothing || println(io, "    SE: ", fmt(_first_num(x[:heritability_se])))
        ci = x[:heritability_interval]
        if ci !== nothing
            println(io, "    ", _g(100 * _first_num(ci.level)), "% CI: [", fmt(_first_num(ci.lower)), ", ",
                fmt(_first_num(ci.upper)), "] (", only(ci.method), ")")
        end
    end
    se = x[:variance_component_se]
    if se !== nothing
        println(io, "  variance-component SEs (experimental; NOT coverage-calibrated -- ",
            univariate ? "the sigma_a2 delta/Wald leg under-covers, ~0.897 at nominal 0.95" :
            "no coverage study for this route",
            "; asymptotic REML; point estimate +/- SE for reference only, not a calibrated or ",
            "conservative interval):")
        for i in 1:size(se, 1)
            println(io, "    ", se.component[i], ": ", fmt(se.se[i]))
        end
    end
    ci = x[:repeatability_interval]
    if ci !== nothing
        println(io, "  repeatability uncertainty (experimental; asymptotic REML):")
        println(io, "    ", _g(100 * _first_num(ci.level)), "% CI: [", fmt(_first_num(ci.lower)), ", ",
            fmt(_first_num(ci.upper)), "]")
    end
end

# First element of a column or a scalar.
_first_num(v::AbstractVector) = first(v)
_first_num(v) = v
# R's sprintf("%g") for the round percentages printed in the summary.
function _g(x::Real)
    s = string(round(Float64(x), sigdigits = 6))
    endswith(s, ".0") ? s[1:end-2] : s
end
