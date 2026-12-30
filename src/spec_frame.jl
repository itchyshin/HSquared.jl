# Fixed-effect design for the R-twin model specification: R's model.frame(),
# terms() and model.matrix() written directly (no StatsModels), plus the small
# pieces of R they lean on (factors, contrasts, deparse, as.character).
# Used by `build_model_spec` in model_spec.jl.

# ---------------------------------------------------------------- errors

_stop(parts...) = throw(HSquaredError(:error, string(parts...)))
_abort_unsupported(parts...) = throw(HSquaredError(:hsquared_unsupported_syntax, string(parts...)))
_abort_out_of_range(parts...) = throw(HSquaredError(:hsquared_out_of_range, string(parts...)))
_spec_warn(class::Symbol, parts...) = @warn string(parts...) _class = class

# ------------------------------------------------------ factors and matrices

# R's factor() orders text levels by the session's language, not by character
# code: "a" "A" "b" "B", not "A" "B" "a" "b". This follows the usual (ICU)
# order of an English session: punctuation, digits, then letters; accents, then
# lower before upper case, only break ties. An R session in the C locale differs.
const _COLLATION_PUNCTUATION = "_-,;:!?.'\"()[]{}@*/\\&#%`^+<=>|~\$"
function _collation_key(label::String)
    # Letters with their accents removed, then the accents, then the case.
    plain = Base.Unicode.normalize(label; stripmark = true)
    primary = map(collect(lowercase(plain))) do c
        isspace(c) && return (0, 0)
        p = findfirst(c, _COLLATION_PUNCTUATION)
        return p !== nothing ? (1, p) : isdigit(c) ? (2, Int(c)) : (3, Int(c))
    end
    accents = [Int(c) for c in lowercase(label)]
    return (primary, accents, [isuppercase(c) for c in plain], label)
end

"""
    HSFactor(values; levels = nothing, ordered = false)

An R factor: `values` are labels (or `missing`); `levels` gives the level order
(default: unique labels sorted with a fixed English-style collation—punctuation,
then digits, then letters; accents and case break ties—not Julia's default string
order). That default matches R's `factor()` when R uses a UTF-8 `LC_COLLATE` with
the same rules (for example `en_US.UTF-8` or `C.UTF-8`), but not the `C` locale;
the first level is the treatment reference. Pass `levels` explicitly when you need
a fixed order. `ordered = true` gives an R ordered factor, coded with polynomial
contrasts.

```julia
HSFactor(["lo", "hi", "mid"]; levels = ["lo", "mid", "hi"], ordered = true)
```
"""
struct HSFactor <: AbstractVector{Union{Missing,String}}
    codes::Vector{Int}
    levels::Vector{String}
    ordered::Bool
end

function HSFactor(values::AbstractVector; levels = nothing, ordered::Bool = false)
    labels = [ismissing(v) ? missing : string(v) for v in values]
    lv = levels === nothing ? sort!(unique(String[v for v in labels if !ismissing(v)]); by = _collation_key) : String[string(l) for l in levels]
    length(unique(lv)) == length(lv) || _stop("factor levels must be unique")
    idx = Dict(l => i for (i, l) in enumerate(lv))
    codes = [ismissing(v) ? 0 : get(idx, v, 0) for v in labels]
    return HSFactor(codes, lv, ordered)
end

Base.size(f::HSFactor) = size(f.codes)
Base.getindex(f::HSFactor, i::Int) = f.codes[i] == 0 ? missing : f.levels[f.codes[i]]

# Numeric matrix value inside an expression (poly(), scale(), cbind()).
struct _NumMat
    data::Matrix{Union{Missing,Float64}}
    colnames::Union{Nothing,Vector{String}}
end

# ------------------------------------------------------------- AST helpers

_is_call(x, name::AbstractString) = x isa Expr && x.head === :call && x.args[1] === Symbol(name)
_is_call(x) = x isa Expr && x.head === :call
_call_name(x::Expr) = x.args[1] isa Symbol ? String(x.args[1]) : ""
_nargs(x::Expr) = length(x.args) - 1

function _unwrap(x)
    while _is_call(x, "(") && _nargs(x) == 1
        x = x.args[2]
    end
    return x
end

_is_num(x) = x isa Real && !(x isa Bool)
_is_one(x) = _is_num(x) && x == 1

# (names, values) of a call's arguments; names are "" for positional arguments.
function _call_args(x::Expr)
    nms = String[]
    vals = Any[]
    for a in x.args[2:end]
        if a isa Expr && a.head === :kw
            push!(nms, String(a.args[1]))
            push!(vals, a.args[2])
        else
            push!(nms, "")
            push!(vals, a)
        end
    end
    return nms, vals
end

# R's `hs_split_additive_rhs`: split top-level `+` (looking through parentheses).
function _split_additive(x)
    x = _unwrap(x)
    if _is_call(x, "+") && _nargs(x) == 2
        return vcat(_split_additive(x.args[2]), _split_additive(x.args[3]))
    end
    return Any[x]
end

# -------------------------------------------------------------- R deparse

const _R_BINARY_SPACED = Set(["+", "-", "*", "|", "||", "~", "==", "!=", "<", ">", "<=", ">=", "&", "&&", "=", "<-", "%in%", "%o%", "%%", "%/%"])
const _R_BINARY_TIGHT = Set(["/", "^", ":", "\$", "::"])

# Fewest significant digits (<= `digits`) that represent `x` to `digits` digits.
function _sig_digits(x::Float64, digits::Int)
    ref = round(x; sigdigits = digits)
    return something(findfirst(k -> round(x; sigdigits = k) == ref, 1:digits), digits)
end

# R's as.character(<double>): up to 15 significant digits, scientific notation
# only when it is strictly shorter than fixed notation. Fixed notation keeps every
# digit before the decimal point, as R does.
function _fmt_double(x::Float64, digits::Int = 15)
    isnan(x) && return "NaN"
    isinf(x) && return x > 0 ? "Inf" : "-Inf"
    x == 0 && return "0"
    d = _sig_digits(x, digits)
    r = round(x; sigdigits = d)
    sci = Base.Ryu.writeexp(r, d - 1)
    e = parse(Int, split(sci, 'e')[2])
    fixed = Base.Ryu.writefixed(x, max(d - 1 - e, 0))
    return length(fixed) <= length(sci) ? fixed : sci
end

_syntactic(s::AbstractString) = occursin(r"^((([A-Za-z]|[.][._A-Za-z])[._A-Za-z0-9]*)|[.])$", s) &&
    !(s in ("if", "else", "repeat", "while", "function", "for", "next", "break", "TRUE", "FALSE", "NULL", "Inf", "NaN", "NA", "in"))

_deparse_name(s::AbstractString) = _syntactic(s) ? String(s) : string('`', s, '`')

"""
Text of an AST node as R's `deparse()` writes it.
"""
function _deparse(x)
    x isa Symbol && return _deparse_name(String(x))
    x isa Bool && return x ? "TRUE" : "FALSE"
    x isa Integer && return string(x)
    x isa AbstractFloat && return _fmt_double(Float64(x))
    x isa AbstractString && return string('"', escape_string(x), '"')
    x === nothing && return "NULL"
    x === missing && return "NA"
    if x isa Expr && x.head === :kw
        return string(_deparse_name(String(x.args[1])), " = ", _deparse(x.args[2]))
    end
    if x isa Expr && x.head === :call
        h = x.args[1]
        name = h isa Symbol ? String(h) : _deparse(h)
        args = x.args[2:end]
        if name == "(" && length(args) == 1
            return string("(", _deparse(args[1]), ")")
        elseif length(args) == 2 && (name in _R_BINARY_SPACED || (startswith(name, "%") && endswith(name, "%")))
            return string(_deparse(args[1]), " ", name, " ", _deparse(args[2]))
        elseif length(args) == 2 && name in _R_BINARY_TIGHT
            return string(_deparse(args[1]), name, _deparse(args[2]))
        elseif length(args) == 1 && name in ("-", "+", "!", "~")
            return string(name, _deparse(args[1]))
        end
        return string(h isa Symbol ? _deparse_name(name) : name, "(", join((_deparse(a) for a in args), ", "), ")")
    end
    return string(x)
end

# ----------------------------------------------- R as.character for ids
# Fixed notation with at most `digits` significant digits and no trailing zeros
# (R: format(x, scientific = FALSE, trim = TRUE)). As in R, digits before the decimal point are never
# dropped: rounding 12345678.0 to 7 digits would merge neighbouring ids.
function _format_fixed(x::Real, digits::Int = 7)
    x isa Integer && return string(x)
    x = Float64(x)
    isnan(x) && return "NaN"
    isinf(x) && return x > 0 ? "Inf" : "-Inf"
    x == 0 && return "0"
    d = _sig_digits(x, digits)
    r = round(x; sigdigits = d)
    e = parse(Int, split(Base.Ryu.writeexp(r, d - 1), 'e')[2])
    return Base.Ryu.writefixed(x, max(d - 1 - e, 0))
end


# R's as.character(<double>): up to 15 significant digits, scientific when shorter.
_r_as_character(x::Integer) = string(x)
_r_as_character(x::Bool) = x ? "TRUE" : "FALSE"
_r_as_character(x::AbstractFloat) = _fmt_double(Float64(x), 15)
_r_as_character(x::AbstractString) = String(x)
_r_as_character(x::Symbol) = String(x)
_r_as_character(x) = string(x)

# R's hs_as_id_character(): numbers print in fixed notation, everything else as.character.
_id_character(col) = _column_text(v -> v isa Real && !(v isa Bool) ? _format_fixed(v) : _r_as_character(v), col)
_as_character(col) = _column_text(_r_as_character, col)

# Different numbers must stay different labels. R merges them silently when they share their first digits
# (12345678.25 and 12345678.5); here that is an error, because it would join different individuals.
function _column_text(text, col)
    out = Union{Missing,String}[ismissing(v) ? missing : text(v) for v in col]
    if any(v -> v isa AbstractFloat, col)
        numbers = unique(v isa AbstractFloat ? v + zero(v) : v for v in skipmissing(col))      # -0.0 is 0.0
        length(unique(skipmissing(out))) == length(numbers) || _stop(
            "Some different numbers in an ID or group column become the same text. Store the column as integers or text.")
    end
    return out
end

# ------------------------------------------------------------ data columns

# Column kinds, as R sees them.
function _kind(col)
    col isa HSFactor && return :factor
    T = nonmissingtype(eltype(col))
    T <: Bool && return :logical
    T <: Integer && return :integer
    T <: Real && return :numeric
    (T <: AbstractString || T <: Symbol || T <: AbstractChar) && return :character
    nameof(T) == :CategoricalValue && return :factor
    return :other
end

# A column type the formula cannot use, such as a date. It is an error only when the model needs the column.
struct _UnusableColumn
    type::Any
end

struct _Columns
    data::Dict{String,Any}
end
Base.haskey(c::_Columns, name) = haskey(c.data, name)
function Base.getindex(c::_Columns, name)
    v = c.data[name]
    v isa _UnusableColumn && _stop("`data` column `", name, "` has type `", v.type,
        "`, which a model cannot use. Convert it to numbers or text first.")
    return v
end

# Convert user columns once: factors from DataAPI-style categorical arrays,
# strings to String, numbers kept (integers stay integers for id formatting).
function _norm_col(col::AbstractVector)
    isconcretetype(nonmissingtype(eltype(col))) || (col = identity.(col))      # a `Vector{Any}` of numbers is numeric
    k = _kind(col)
    if k === :factor && !(col isa HSFactor)
        lv = Tables.DataAPI.levels(col)
        ordered = try
            Bool(getfield(parentmodule(typeof(col)), :isordered)(col))
        catch
            false
        end
        return HSFactor(col; levels = collect(lv), ordered = ordered)
    elseif k === :character
        return Union{Missing,String}[ismissing(v) ? missing : string(v) for v in col]
    elseif k === :logical
        return Union{Missing,Bool}[ismissing(v) ? missing : Bool(v) for v in col]
    elseif k === :integer
        return Union{Missing,Int}[ismissing(v) ? missing : Int(v) for v in col]
    elseif k === :numeric
        return Union{Missing,Float64}[ismissing(v) ? missing : Float64(v) for v in col]
    elseif k === :factor
        return col
    end
    _stop("Unsupported column type `", eltype(col), "` in `data`.")
end

# Columns of a table-like object as ordered (name, column) pairs.
function _table_columns(tbl)
    if tbl isa AbstractDict
        return Pair{String,Any}[String(k) => v for (k, v) in tbl]
    end
    Tables.istable(tbl) || return nothing
    ct = Tables.columntable(tbl)
    return Pair{String,Any}[String(k) => ct[k] for k in keys(ct)]
end

# ----------------------------------------------------------- the evaluator

# Where variables are found: the data columns first, then (via `fallback`) the
# bundle components and the caller's scope.
struct _Scope
    cols::_Columns
    n::Int
    fallback::Function   # Symbol -> value, throws KeyError-like when absent
end

function _lookup(scope::_Scope, s::Symbol)
    haskey(scope.cols, String(s)) && return scope.cols[String(s)]
    v = try
        scope.fallback(s)
    catch
        _stop("object '", s, "' not found")
    end
    v isa AbstractVector || v isa HSMatrix || return v
    return v isa HSMatrix ? v : _norm_col(v)
end

_numvec(v::Real) = Union{Missing,Float64}[Float64(v)]

function _tonum(v, what::AbstractString)
    v isa HSFactor && _stop("\u2018", what, "\u2019 not meaningful for factors")
    v isa _NumMat && return v
    if v isa AbstractVector
        k = _kind(v)
        k === :character && _stop("non-numeric argument to ", what == "math" ? "mathematical function" : "binary operator")
        return Union{Missing,Float64}[ismissing(e) ? missing : Float64(e) for e in v]
    end
    v isa Real && return _numvec(v)
    _stop("non-numeric argument to ", what == "math" ? "mathematical function" : "binary operator")
end

_rsqrt(x) = x < 0 ? NaN : sqrt(x)
_rlog(x) = x < 0 ? NaN : (x == 0 ? -Inf : log(x))
_rlog1p(x) = x < -1 ? NaN : log1p(x)
_rpow(x, y) = (x < 0 && y != round(y)) ? NaN : (x == 0 && y == 0 ? 1.0 : Float64(x)^Float64(y))
_rexp(x) = exp(x)

function _recycle(a::Vector, b::Vector)
    la, lb = length(a), length(b)
    (la == lb || la == 1 || lb == 1) || _stop("variable lengths differ")
    return max(la, lb)
end

function _arith(op, a, b)
    a = _tonum(a, "binary operator")
    b = _tonum(b, "binary operator")
    (a isa _NumMat || b isa _NumMat) && _stop("matrix arithmetic inside a model term is not supported")
    n = _recycle(a, b)
    out = Vector{Union{Missing,Float64}}(undef, n)
    for i in 1:n
        x = a[length(a) == 1 ? 1 : i]
        y = b[length(b) == 1 ? 1 : i]
        out[i] = (ismissing(x) || ismissing(y)) ? missing : op(x, y)
    end
    return out
end

_map_num(f, v) = Union{Missing,Float64}[ismissing(e) ? missing : f(e) for e in v]

# Evaluate one variable expression of a fixed-effect term (or the response).
function _eval(x, scope::_Scope)
    x isa Symbol && return _lookup(scope, x)
    _is_num(x) && return _numvec(x)
    x isa Bool && return Union{Missing,Bool}[x]
    x isa AbstractString && return Union{Missing,String}[x]
    if x isa Expr && x.head === :call
        name = _call_name(x)
        nms, vals = _call_args(x)
        if name == "(" && length(vals) == 1
            return _eval(vals[1], scope)
        elseif name in ("+", "-", "*", "/", "^") && length(vals) == 2
            op = name == "+" ? (+) : name == "-" ? (-) : name == "*" ? (*) : name == "/" ? (/) : _rpow
            return _arith(op, _eval(vals[1], scope), _eval(vals[2], scope))
        elseif name in ("-", "+") && length(vals) == 1
            v = _tonum(_eval(vals[1], scope), "unary operator")
            return name == "-" ? _map_num(-, v) : v
        elseif name == "I" && length(vals) == 1
            return _eval(vals[1], scope)
        elseif name in ("exp", "sqrt", "abs", "log2", "log10", "log1p") && length(vals) == 1
            v = _tonum(_eval(vals[1], scope), "math")
            f = name == "exp" ? _rexp : name == "sqrt" ? _rsqrt : name == "abs" ? abs :
                name == "log2" ? (e -> e < 0 ? NaN : (e == 0 ? -Inf : log2(e))) :
                name == "log10" ? (e -> e < 0 ? NaN : (e == 0 ? -Inf : log10(e))) : _rlog1p
            return _map_num(f, v)
        elseif name == "log" && 1 <= length(vals) <= 2
            v = _tonum(_eval(vals[1], scope), "math")
            if length(vals) == 2
                b = _tonum(_eval(vals[2], scope), "math")
                return _map_num(e -> _rlog(e) / _rlog(b[1]), v)
            end
            return _map_num(_rlog, v)
        elseif name == "poly" && length(vals) >= 1
            return _eval_poly(nms, vals, scope)
        elseif name == "scale" && length(vals) == 1 && nms[1] == ""
            return _eval_scale(_tonum(_eval(vals[1], scope), "math"))
        elseif name in ("factor", "as.factor", "ordered")
            return _eval_factor(name, nms, vals, scope)
        elseif name == "cbind" && !isempty(vals) && all(==(""), nms)
            return _eval_cbind(vals, scope)
        end
        _stop("The Julia spec builder cannot evaluate `", _deparse(x), "`. Supported inside a formula term: ",
            "arithmetic (+ - * / ^), I(), log(), log2(), log10(), log1p(), exp(), sqrt(), abs(), ",
            "poly(), scale(), factor(), ordered(), and cbind() on the response.")
    end
    _stop("The Julia spec builder cannot evaluate `", _deparse(x), "`.")
end

function _eval_cbind(vals, scope)
    cols = Any[_eval(v, scope) for v in vals]
    n = maximum(length, cols)
    if any(c -> c isa AbstractVector && _kind(c) === :character, cols)
        return Union{Missing,String}[ismissing(c[1]) ? missing : string(c[1]) for c in cols[1:1]]  # non-numeric marker
    end
    out = Matrix{Union{Missing,Float64}}(undef, n, length(cols))
    for (j, c) in enumerate(cols)
        c isa HSFactor && (c = Union{Missing,Float64}[code == 0 ? missing : Float64(code) for code in c.codes])
        c isa _NumMat && _stop("cbind() of matrix arguments is not supported")
        v = _tonum(c, "binary operator")
        length(v) == n || length(v) == 1 || _stop("variable lengths differ")
        out[:, j] .= length(v) == 1 ? v[1] : v
    end
    names = String[v isa Symbol ? String(v) : "" for v in vals]
    return _NumMat(out, names)
end

function _eval_poly(nms, vals, scope)
    xpos = findfirst(i -> nms[i] in ("", "x"), eachindex(nms))
    xpos === nothing && _stop("argument \"x\" is missing in `poly()`")
    deg_expr = 1
    raw = false
    others = Any[]                       # R's `...`: a degree, or more variables
    for i in eachindex(vals)
        i == xpos && continue
        nm = nms[i]
        if nm == ""
            push!(others, vals[i])
        elseif nm == "degree"
            deg_expr = vals[i]
        elseif nm == "raw"
            raw = vals[i] === true
            vals[i] isa Bool || _stop("poly(raw = ) must be TRUE or FALSE in the Julia spec builder")
        else
            _stop("`poly()` argument `", nm, "` is not supported by the Julia spec builder.")
        end
    end
    if length(others) == 1 && _is_num(others[1])
        deg_expr = popfirst!(others)
    end
    _is_num(deg_expr) || _stop("poly(degree = ) must be a number in the Julia spec builder")
    d = Int(deg_expr)
    variables = [_tonum(_eval(v, scope), "math") for v in vcat(Any[vals[xpos]], others)]
    all(v -> length(v) == length(variables[1]), variables) || _stop("arguments must have the same length")
    isempty(others) && return _poly_one(variables[1], d, raw)
    # R's polym(): every product of the variables' columns up to total degree d,
    # with the first variable's power moving fastest; columns are named "1.0", "0.1", ...
    parts = [hcat(ones(length(v)), _poly_one(v, d, raw).data) for v in variables]
    powers = [p for p in vec(collect(Iterators.product(ntuple(_ -> 0:d, length(parts))...))) if 0 < sum(p) <= d]
    M = reduce(hcat, [reduce((a, b) -> a .* b, [parts[k][:, p[k] + 1] for k in eachindex(parts)]) for p in powers])
    return _NumMat(Matrix{Union{Missing,Float64}}(M), String[join(p, ".") for p in powers])
end

# R's poly() for one variable: columns for powers 1 to d.
function _poly_one(x, d::Int, raw::Bool)
    x isa _NumMat && _stop("poly() needs a numeric vector")
    any(ismissing, x) && _stop("missing values are not allowed in 'poly'")
    xs = Float64[e for e in x]
    d < 1 && _stop("'degree' must be at least 1")
    length(unique(xs)) <= d && _stop("'degree' must be less than number of unique points")
    n = length(xs)
    cn = String[string(j) for j in 1:d]
    if raw
        M = [xs[i]^j for i in 1:n, j in 1:d]
    else
        xbar = sum(xs) / n
        c = xs .- xbar
        X = [c[i]^j for i in 1:n, j in 0:d]
        F = qr(X)
        Z = Matrix(F.Q) * Diagonal(diag(F.R))
        for j in 1:(d + 1)
            Z[:, j] ./= norm(Z[:, j])
        end
        M = Z[:, 2:end]
    end
    return _NumMat(Matrix{Union{Missing,Float64}}(M), cn)
end

function _eval_scale(v)
    v isa _NumMat && _stop("scale() of a matrix is not supported in the Julia spec builder")
    obs = Float64[e for e in v if !ismissing(e)]
    m = isempty(obs) ? NaN : sum(obs) / length(obs)
    c = Union{Missing,Float64}[ismissing(e) ? missing : e - m for e in v]
    cobs = Float64[e for e in c if !ismissing(e)]
    s = sqrt(sum(abs2, cobs) / max(1, length(cobs) - 1))
    out = Matrix{Union{Missing,Float64}}(undef, length(v), 1)
    for i in eachindex(c)
        out[i, 1] = ismissing(c[i]) ? missing : c[i] / s
    end
    return _NumMat(out, nothing)
end

function _factor_arguments(name, names, formals)
    slots = zeros(Int, length(formals))
    # R matches exact names before partial names, then fills the remaining slots in order.
    for exact in (true, false), (i, arg) in enumerate(names)
        isempty(arg) && continue
        slot = findfirst(==(arg), formals)
        if exact != (slot !== nothing)
            continue
        elseif slot === nothing
            matches = findall(formal -> startswith(formal, arg) && !(formal in names), formals)
            isempty(matches) && _stop("`", name, "()` argument `", arg, "` is not supported.")
            length(matches) == 1 || _stop("`", name, "()` argument `", arg, "` is ambiguous.")
            slot = only(matches)
        end
        iszero(slots[slot]) || _stop("`", name, "()` argument `", formals[slot], "` matched more than once.")
        slots[slot] = i
    end
    for i in findall(isempty, names)
        slot = findfirst(iszero, slots)
        slot === nothing && _stop("`", name, "()` has more positional arguments than supported.")
        slots[slot] = i
    end
    return slots
end

_factor_label(x) = ismissing(x) ? missing : _r_as_character(x)

function _factor_values(expr, scope)
    expr = _unwrap(expr)
    if _is_call(expr, "c")
        _, args = _call_args(expr)
        values = Any[]
        for arg in args
            append!(values, _factor_values(arg, scope))
        end
        # Combine vectors using R's atomic promotion before converting to labels.
        any(x -> x isa AbstractString, values) && return _factor_label.(values)
        if any(_is_num, values)
            return [x isa Bool ? Int(x) : x for x in values]
        end
        return values
    end
    value = expr === nothing || ismissing(expr) ? expr : _eval(expr, scope)
    value === nothing && return String[]
    value isa AbstractVector && return value
    (ismissing(value) || value isa Real || value isa AbstractString) && return [value]
    _stop("`factor()` arguments must be vectors or scalar values.")
end

function _default_factor_levels(v, text)
    if v isa HSFactor
        observed = Set(text)
        return filter(in(observed), v.levels)
    elseif _kind(v) === :character
        return sort!(unique(collect(skipmissing(text))); by = _collation_key)
    end
    return unique(_factor_label.(sort!(unique(collect(skipmissing(v))))))
end

function _factor_ordered(flag)
    length(flag) == 1 || _stop("`factor()` argument `ordered` must be a single logical value.")
    value = only(flag)
    value isa Real && !isnan(value) && return !iszero(value)
    if value isa AbstractString
        value in ("T", "TRUE", "True", "true") && return true
        value in ("F", "FALSE", "False", "false") && return false
    end
    _stop("`factor()` argument `ordered` must be TRUE or FALSE.")
end

function _eval_factor(name, names, vals, scope)
    as_factor = name == "as.factor"
    formals = as_factor ? ("x",) : ("x", "levels", "labels", "exclude", "ordered")
    slots = _factor_arguments(name, names, formals)
    slots[1] > 0 || _stop("argument `x` is missing in `", name, "()`.")
    v = _factor_values(vals[slots[1]], scope)
    as_factor && v isa HSFactor && return v

    _, level_arg, label_arg, exclude_arg, ordered_arg = as_factor ? (0, 0, 0, 0, 0) : slots
    ordered = name == "ordered" || (v isa HSFactor && v.ordered)
    if ordered_arg > 0
        name == "ordered" && _stop("`ordered()` supplies the `ordered` argument itself.")
        ordered = _factor_ordered(_factor_values(vals[ordered_arg], scope))
    end
    levels = level_arg == 0 ? nothing : _factor_values(vals[level_arg], scope)
    labels = label_arg == 0 ? nothing : _factor_values(vals[label_arg], scope)
    exclude = exclude_arg == 0 ? (missing,) : _factor_values(vals[exclude_arg], scope)
    return _eval_factor(v; levels, labels, exclude, ordered)
end

function _eval_factor(v; levels = nothing, labels = nothing, exclude = (missing,),
                      ordered = v isa HSFactor && v.ordered)
    text = _factor_label.(v)
    levels = levels === nothing ? _default_factor_levels(v, text) : _factor_label.(levels)
    excluded = Set(_factor_label.(exclude))
    levels = filter(!in(excluded), levels)
    if any(ismissing, levels) || (any(ismissing, text) && !(missing in excluded))
        _stop("Retaining NA as a factor level is not supported. Recode that level to text before fitting.")
    end

    first_level = Dict{String,Int}()
    for (i, label) in enumerate(levels)
        get!(first_level, label, i)
    end
    codes = Int[ismissing(label) ? 0 : get(first_level, label, 0) for label in text]
    if labels === nothing
        length(first_level) == length(levels) || _stop("factor levels must be unique")
        return HSFactor(codes, String.(levels), ordered)
    end

    labels = _factor_label.(labels)
    any(ismissing, labels) && _stop("Missing factor labels are not supported. Supply text labels before fitting.")
    if length(labels) == 1 && length(levels) != 1
        labels = [string(only(labels), i) for i in eachindex(levels)]
    end
    length(labels) == length(levels) || _stop("invalid 'labels'; length ", length(labels), " should be 1 or ", length(levels))
    # R permits repeated labels to combine levels, preserving their first appearance.
    distinct = unique(String.(labels))
    if length(distinct) < length(labels)
        by_label = Dict(label => i for (i, label) in enumerate(distinct))
        mapping = [by_label[label] for label in labels]
        codes = [code == 0 ? 0 : mapping[code] for code in codes]
    end
    return HSFactor(codes, distinct, ordered)
end

# --------------------------------------------------------------- terms()

mutable struct _TermCtx
    vars::Vector{Any}
    labels::Vector{String}
    intercept::Bool
    negate::Bool
end

function _install!(ctx::_TermCtx, x)
    lab = _deparse(x)
    i = findfirst(==(lab), ctx.labels)
    if i === nothing
        push!(ctx.vars, x)
        push!(ctx.labels, lab)
        i = length(ctx.vars)
    end
    return i
end

_trim(terms) = unique(terms)
_interact(a, b) = [sort!(unique!(vcat(l, r))) for l in a for r in b]

# R's EncodeVars: formula algebra over variable sets.
function _encode!(ctx::_TermCtx, x)
    x = x
    if _is_num(x)
        if x == 1
            ctx.intercept = !ctx.negate
        elseif x == 0
            ctx.intercept = ctx.negate
        else
            _stop("invalid model formula")
        end
        return Vector{Int}[]
    end
    if x isa Expr && x.head === :call
        name = _call_name(x)
        args = x.args[2:end]
        if name == "(" && length(args) == 1
            return _encode!(ctx, args[1])
        elseif name == "+" && length(args) == 2
            return _trim(vcat(_encode!(ctx, args[1]), _encode!(ctx, args[2])))
        elseif name == "+" && length(args) == 1
            return _encode!(ctx, args[1])
        elseif name == ":" && length(args) == 2
            return _trim(_interact(_encode!(ctx, args[1]), _encode!(ctx, args[2])))
        elseif name == "*" && length(args) == 2
            l = _encode!(ctx, args[1])
            r = _encode!(ctx, args[2])
            return _trim(vcat(l, r, _interact(l, r)))
        elseif name == "/" && length(args) == 2
            l = _encode!(ctx, args[1])
            r = _encode!(ctx, args[2])
            allleft = sort!(unique!(reduce(vcat, l; init = Int[])))
            return _trim(vcat(l, [sort!(unique!(vcat(t, allleft))) for t in r]))
        elseif name == "^" && length(args) == 2
            _is_num(args[2]) && args[2] >= 1 || _stop("invalid power in formula")
            l = _encode!(ctx, args[1])
            res = l
            for _ in 2:Int(args[2])
                res = _trim(vcat(res, _interact(res, l)))
            end
            return res
        elseif name == "-" && length(args) == 2
            l = _encode!(ctx, args[1])
            ctx.negate = !ctx.negate
            r = _encode!(ctx, args[2])
            ctx.negate = !ctx.negate
            return [t for t in l if !(t in r)]
        elseif name == "-" && length(args) == 1
            ctx.negate = !ctx.negate
            r = _encode!(ctx, args[1])
            ctx.negate = !ctx.negate
            return Vector{Int}[]
        elseif name == "%in%"
            _abort_unsupported("The `%in%` operator in a fixed-effect term is not supported by the Julia spec builder; write `a:b` or `a/b`.")
        end
    end
    return [[_install!(ctx, x)]]
end

struct _Terms
    vars::Vector{Any}
    labels::Vector{String}          # variable labels (deparse)
    terms::Vector{Vector{Int}}      # ordered by degree, each sorted by variable index
    intercept::Bool
    response::Bool
end

function _terms(lhs, rhs)
    ctx = _TermCtx(Any[], String[], true, false)
    lhs === nothing || _install!(ctx, lhs)
    encoded = _encode!(ctx, rhs)
    sorted = sort(encoded; by = length, alg = MergeSort)
    return _Terms(ctx.vars, ctx.labels, sorted, ctx.intercept, lhs !== nothing)
end

term_label(t::_Terms, term::Vector{Int}) = join((t.labels[i] for i in term), ":")

# R's TermCode: 1 = coded by contrasts, 2 = full dummy coding.
function _term_code(terms::Vector{Vector{Int}}, pos::Int, v::Int)
    rest = [i for i in terms[pos] if i != v]
    isempty(rest) && return 1
    for k in 1:(pos - 1)
        issubset(rest, terms[k]) && return 1
    end
    return 2
end

# ------------------------------------------------------------ model.matrix

# Levels and integer codes of a factor-like variable, as model.frame builds them
# (character becomes a factor with sorted levels).
function _as_factor(v)
    v isa HSFactor && return v
    v isa AbstractVector || return nothing
    k = _kind(v)
    k === :character && return HSFactor(v)
    k === :logical && return HSFactor(Int[ismissing(e) ? 0 : (e ? 2 : 1) for e in v], ["FALSE", "TRUE"], false)
    return nothing
end

# R's contr.poly(n): normalized orthogonal polynomial contrasts on 1:n.
function _contr_poly(n::Int)
    y = collect(1.0:n) .- (n + 1) / 2
    X = [y[i]^j for i in 1:n, j in 0:(n - 1)]
    F = qr(X)
    Z = Matrix(F.Q) * Diagonal(diag(F.R))
    for j in 1:n
        Z[:, j] ./= norm(Z[:, j])
    end
    names = String[".L", ".Q", ".C"]
    cn = String[j <= 3 ? names[j] : string("^", j) for j in 1:(n - 1)]
    return Z[:, 2:end], cn
end

# Rank by LINPACK dqrdc2's rule (R's default qr()): Householder with limited
# pivoting; a column whose remaining norm falls below `tol` times its original
# norm is moved to the end and not counted.
function _qr_rank(X::Matrix{Float64}; tol::Float64 = 1e-7)
    n, p = size(X)
    A = copy(X)
    orig = Float64[(nv = norm(@view A[:, j])) == 0 ? 1.0 : nv for j in 1:p]
    cols = collect(1:p)
    k = p + 1
    for l in 1:min(n, p)
        while l < k && norm(@view A[l:n, cols[l]]) < orig[cols[l]] * tol
            push!(cols, popat!(cols, l))
            k -= 1
        end
        l >= k && break
        l == n && continue
        c = cols[l]
        x = A[l:n, c]
        nrm = norm(x)
        nrm == 0 && continue
        nrm = copysign(nrm, x[1])
        x ./= nrm
        x[1] += 1
        for jj in (l + 1):p
            cj = cols[jj]
            A[l:n, cj] .+= (-dot(x, @view A[l:n, cj]) / x[1]) .* x
        end
        A[l, c] = -nrm
        A[(l + 1):n, c] .= 0
    end
    return min(k - 1, n)
end

"""
Fixed-effect design as R's `model.matrix()` builds it: values, column names and
the contrasts attribute (variable label => contrast family).
"""
function _model_matrix(tm::_Terms, values::Vector{Any}, n::Int)
    nv = length(tm.vars)
    first_var = tm.response ? 2 : 1
    factor_of = Dict{Int,HSFactor}()
    for i in first_var:nv
        f = _as_factor(values[i])
        f === nothing || (factor_of[i] = f)
    end
    # codes[j][v]: 1 contrasts, 2 dummy
    codes = [Dict(v => _term_code(tm.terms, j, v) for v in tm.terms[j]) for j in eachindex(tm.terms)]
    if !tm.intercept
        done = false
        for j in eachindex(tm.terms)
            for i in first_var:nv
                if haskey(factor_of, i) && length(factor_of[i].levels) > 1 && haskey(codes[j], i)
                    codes[j][i] = 2
                    done = true
                    break
                end
            end
            done && break
        end
    end
    colvals = Vector{Vector{Float64}}()
    colnames = String[]
    if tm.intercept
        push!(colvals, ones(n))
        push!(colnames, "(Intercept)")
    end
    for (j, term) in enumerate(tm.terms)
        if tm.response && term == [1]
            @warn "the response appeared on the right-hand side and was dropped"      # as R's model.matrix()
            continue
        end
        blocks = Vector{Tuple{Vector{Vector{Float64}},Vector{String}}}()
        for v in term
            lab = tm.labels[v]
            val = values[v]
            if haskey(factor_of, v)
                f = factor_of[v]
                k = length(f.levels)
                if codes[j][v] == 2
                    cs = [Float64.(f.codes .== l) for l in 1:k]
                    ns = String[string(lab, f.levels[l]) for l in 1:k]
                elseif f.ordered
                    P, pn = _contr_poly(k)
                    cs = [Float64[P[c, l] for c in f.codes] for l in 1:(k - 1)]
                    ns = String[string(lab, s) for s in pn]
                else
                    cs = [Float64.(f.codes .== l) for l in 2:k]
                    ns = String[string(lab, f.levels[l]) for l in 2:k]
                end
                push!(blocks, (cs, ns))
            elseif val isa _NumMat
                m = size(val.data, 2)
                cs = [Float64[e for e in val.data[:, c]] for c in 1:m]
                ns = m == 1 ? String[lab] :
                    String[string(lab, val.colnames === nothing ? string(c) : val.colnames[c]) for c in 1:m]
                push!(blocks, (cs, ns))
            else
                push!(blocks, ([Float64[e for e in val]], String[lab]))
            end
        end
        # first variable varies fastest
        cs = blocks[1][1]
        ns = blocks[1][2]
        for b in blocks[2:end]
            newc = Vector{Vector{Float64}}()
            newn = String[]
            for (c2, n2) in zip(b[1], b[2]), (c1, n1) in zip(cs, ns)
                push!(newc, c1 .* c2)
                push!(newn, string(n1, ":", n2))
            end
            cs, ns = newc, newn
        end
        append!(colvals, cs)
        append!(colnames, ns)
    end
    X = isempty(colvals) ? zeros(n, 0) : reduce(hcat, colvals)
    contrasts = HSSpecList(Pair[Symbol(tm.labels[i]) => (factor_of[i].ordered ? "contr.poly" : "contr.treatment")
                               for i in first_var:nv if haskey(factor_of, i)]...)
    return X, colnames, contrasts
end
