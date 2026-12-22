# R model formulas for Julia users: `hs"y ~ sex + animal(1 | id, pedigree = ped)"` and
# `@hs(y ~ sex + animal(1 | id, pedigree = ped))` read a formula by R's rules and give one
# normal form (see `HSFormula`).  The text form is a small R tokenizer and precedence
# parser.  The `@hs` form takes Julia's already-parsed expression, which Julia may have
# grouped differently from R, so it converts only when R would read the same thing and
# otherwise stops with a message that prints the `hs"..."` text to use instead.

"""
    HSFormulaError(msg)

Thrown when a formula cannot be read the way R reads it: bad text in `hs"..."`, or a
formula in `@hs(...)` that Julia has already grouped differently from R. The message says
which part is the problem and, for `@hs`, prints the `hs"..."` text to use instead.
"""
struct HSFormulaError <: Exception
    msg::String
end
Base.showerror(io::IO, e::HSFormulaError) = print(io, "HSFormulaError: ", e.msg)

"""
    HSFormula(lhs, rhs, source, lookup)

A formula read by R's rules, built with `@hs` or `hs"..."`.

- `lhs`, `rhs`: the two sides as plain Julia values (`nothing` for `lhs` of a one-sided
  formula). Names are `Symbol`s (`:sex`, `Symbol("body.mass")`), numbers are `Int` (written
  as a whole number) or `Float64`, strings are `String`, `TRUE`/`FALSE` are `Bool`, `NULL` is
  `nothing`, `NA` is `missing`. Operators and calls are `Expr(:call, head, args...)` with R's
  operator name as head (`:+`, `Symbol(":")`, `Symbol("%in%")`, `Symbol("|")`, `Symbol("\$")`
  ...), named arguments are `Expr(:kw, name, value)`, and a parenthesis is
  `Expr(:call, Symbol("("), x)` as in R's own parse tree.
- `source`: the formula as text, in R spelling.
- `lookup`: for each named-argument value and each name inside a function-call term such as
  `animal(1 | id, pedigree = ped)`, a zero-argument function returning that value from the
  scope where the formula was written. A function may throw `UndefVarError` (for example
  `id`, a data column); the caller decides what to do.

# Example
```julia
ped = "my pedigree"
f = hs"y ~ sex + animal(1 | id, pedigree = ped)"
f.lhs                    # :y
HSquared.rhs_terms(f)    # [:sex, animal(1 | id, pedigree = ped)] as expressions
```
"""
struct HSFormula
    lhs::Any
    rhs::Any
    source::String
    lookup::Dict{Any,Function}
end

Base.show(io::IO, f::HSFormula) = print(io, "hs\"", f.source, "\"")

# ---------------------------------------------------------------------------------------
# Printing a tree as R text
# ---------------------------------------------------------------------------------------

struct _HSRaw          # text kept as written; only used to print a replacement suggestion
    text::String
end

const _HS_PAREN = Symbol("(")
const _HS_BINARY_NOSPACE = (:(:), :^, Symbol("\$"))
const _HS_OPS = (:+, :-, :*, :/, :^, :(:), :|, :||, :&, :&&, :!, :(==), :(!=), :<, :>, :<=, :>=,
                 :~, Symbol("\$"), Symbol("%in%"), _HS_PAREN)
const _HS_RESERVED = ("if", "else", "repeat", "while", "function", "for", "next", "break", "in",
                      "TRUE", "FALSE", "NULL", "NA", "Inf", "NaN")

function _hs_syntactic(s::AbstractString)
    isempty(s) && return false
    s in _HS_RESERVED && return false
    c = first(s)
    (isletter(c) || (c == '.' && !(length(s) > 1 && isdigit(s[nextind(s, 1)])))) || return false
    all(ch -> isletter(ch) || isdigit(ch) || ch == '.' || ch == '_', s)
end

_hs_name(s::Symbol) = (t = String(s); _hs_syntactic(t) ? t : "`" * replace(t, "`" => "\\`") * "`")

function _hs_dep(io::IO, x)
    if x isa Symbol
        print(io, _hs_name(x))
    elseif x isa Bool
        print(io, x ? "TRUE" : "FALSE")
    elseif x isa Integer
        print(io, x)
    elseif x isa AbstractFloat
        print(io, isnan(x) ? "NaN" : isinf(x) ? "Inf" : repr(x))
    elseif x isa AbstractString
        print(io, '"', replace(x, "\\" => "\\\\", "\"" => "\\\"", "\n" => "\\n", "\t" => "\\t", "\r" => "\\r"), '"')
    elseif x === nothing
        print(io, "NULL")
    elseif x === missing
        print(io, "NA")
    elseif x isa _HSRaw
        print(io, x.text)
    elseif x isa Expr && x.head === :kw
        print(io, _hs_name(x.args[1]), " = "); _hs_dep(io, x.args[2])
    elseif x isa Expr && x.head === :call && x.args[1] isa Symbol
        h, a = x.args[1], x.args[2:end]
        if h === _HS_PAREN && length(a) == 1
            print(io, "("); _hs_dep(io, a[1]); print(io, ")")
        elseif h in _HS_OPS && length(a) == 2
            _hs_dep(io, a[1])
            print(io, h in _HS_BINARY_NOSPACE ? String(h) : " " * String(h) * " ")
            _hs_dep(io, a[2])
        elseif h in (:-, :+, :!, :~) && length(a) == 1
            print(io, h); _hs_dep(io, a[1])
        else
            print(io, _hs_name(h), "(")
            for (k, v) in enumerate(a)
                k > 1 && print(io, ", ")
                _hs_dep(io, v)
            end
            print(io, ")")
        end
    else
        throw(ArgumentError("cannot print $(repr(x)) as an R formula"))
    end
    return nothing
end

"""
    r_deparse(node)

R text for one formula tree node (`f.lhs`, `f.rhs`, an element of `rhs_terms`, or
a whole `~` tree). The tree is printed as it stands: parentheses are the explicit `(` nodes
of the tree, none are added.

```julia
HSquared.r_deparse(hs"y ~ a:b + animal(1 | id)".rhs)   # "a:b + animal(1 | id)"
```
"""
r_deparse(x) = (io = IOBuffer(); _hs_dep(io, x); String(take!(io)))

# ---------------------------------------------------------------------------------------
# Reading R text
# ---------------------------------------------------------------------------------------

struct _Tok
    kind::Symbol      # :num :str :name :const :op :nl :end
    val::Any
    pos::Int
end

function _hs_fail(text::AbstractString, pos::Integer, msg::AbstractString)
    pos = clamp(pos, firstindex(text), nextind(text, lastindex(text)))
    before = text[1:prevind(text, pos)]
    line = count(==('\n'), before) + 1
    ls = something(findlast('\n', before), 0) + 1
    le = something(findnext('\n', text, pos), lastindex(text) + 1) - 1
    col = length(text[ls:prevind(text, pos)])
    throw(HSFormulaError("$msg (line $line, column $(col + 1))\n  $(text[ls:le])\n  $(" "^col)^"))
end

const _HS_NUMBER = r"^(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?L?"
const _HS_CONSTS = Dict("TRUE" => true, "FALSE" => false, "NULL" => nothing, "NA" => missing,
                        "Inf" => Inf, "NaN" => NaN)
const _HS_KEYWORDS = ("if", "else", "repeat", "while", "function", "for", "next", "break", "in")
const _HS_UNSUPPORTED = ("<<-", "->>", "<-", "->", "|>", ":::", "::", "[[", "[", "]", "{", "}", ";", "@", "?")
const _HS_OPERATORS = ("&&", "||", "<=", ">=", "==", "!=", "**", "+", "-", "*", "/", "^", ":", "\$", "~",
                       "!", "&", "|", "<", ">", "(", ")", ",", "=")

function _hs_tokens(s::String)
    toks = _Tok[]
    i = firstindex(s)
    while i <= lastindex(s)
        c = s[i]
        if c == '\n'
            push!(toks, _Tok(:nl, nothing, i)); i = nextind(s, i)
        elseif isspace(c)
            i = nextind(s, i)
        elseif c == '#'
            i = something(findnext('\n', s, i), lastindex(s) + 1)
        elseif isdigit(c) || (c == '.' && nextind(s, i) <= lastindex(s) && isdigit(s[nextind(s, i)]))
            startswith(SubString(s, i), r"0[xX]") && _hs_fail(s, i, "Hexadecimal numbers are not supported in a formula")
            m = match(_HS_NUMBER, SubString(s, i))
            t = m.match
            j = i + ncodeunits(t)
            j <= lastindex(s) && (isletter(s[j]) || s[j] == '_') &&
                _hs_fail(s, i, "R does not allow a name straight after a number")
            body = endswith(t, "L") ? t[1:end-1] : t
            isfloat = occursin(r"[.eE]", body)
            val = if endswith(t, "L")
                v = parse(Float64, body)
                isinteger(v) && abs(v) < 2^31 || _hs_fail(s, i, "`L` needs a whole number")
                Int(v)
            elseif isfloat
                parse(Float64, body)
            else
                something(tryparse(Int, body), parse(Float64, body))
            end
            push!(toks, _Tok(:num, val, i)); i = j
        elseif isletter(c) || c == '.'
            j = i
            while j <= lastindex(s) && (isletter(s[j]) || isdigit(s[j]) || s[j] == '.' || s[j] == '_')
                j = nextind(s, j)
            end
            w = s[i:prevind(s, j)]
            if haskey(_HS_CONSTS, w)
                push!(toks, _Tok(:const, _HS_CONSTS[w], i))
            elseif w in _HS_KEYWORDS
                _hs_fail(s, i, "`$w` is R programming syntax, not part of a formula")
            else
                push!(toks, _Tok(:name, Symbol(w), i))
            end
            i = j
        elseif c == '`' || c == '"' || c == '\''
            buf = IOBuffer(); j = nextind(s, i); closed = false
            while j <= lastindex(s)
                d = s[j]
                if d == c
                    closed = true; break
                elseif d == '\\'
                    j = nextind(s, j)
                    j <= lastindex(s) || break
                    e = s[j]
                    esc = get(Dict('n' => '\n', 't' => '\t', 'r' => '\r', '\\' => '\\', '"' => '"',
                                   '\'' => '\'', '`' => '`', '0' => '\0'), e, nothing)
                    esc === nothing && _hs_fail(s, j - 1, "Unsupported escape `\\$e` in a string")
                    print(buf, esc)
                else
                    print(buf, d)
                end
                j = nextind(s, j)
            end
            closed || _hs_fail(s, i, "This $(c == '`' ? "backticked name" : "string") is never closed")
            v = String(take!(buf))
            push!(toks, c == '`' ? _Tok(:name, Symbol(v), i) : _Tok(:str, v, i))
            i = nextind(s, j)
        elseif c == '%'
            j = findnext('%', s, nextind(s, i))
            (j === nothing || occursin('\n', s[i:j])) && _hs_fail(s, i, "This `%` operator is never closed")
            push!(toks, _Tok(:op, s[i:j], i)); i = nextind(s, j)
        else
            bad = findfirst(o -> startswith(SubString(s, i), o), _HS_UNSUPPORTED)
            bad === nothing || _hs_fail(s, i, "`$(_HS_UNSUPPORTED[bad])` is not supported in a formula")
            op = findfirst(o -> startswith(SubString(s, i), o), _HS_OPERATORS)
            op === nothing && _hs_fail(s, i, "Unexpected character `$c` in a formula")
            o = _HS_OPERATORS[op]
            push!(toks, _Tok(:op, o == "**" ? "^" : o, i)); i += ncodeunits(o)
        end
    end
    push!(toks, _Tok(:end, nothing, lastindex(s) + 1))
    toks
end

# binding power, associativity: R's table (?Syntax), loosest first
const _HS_RBINARY = Dict("~" => (1, :left), "|" => (2, :left), "||" => (2, :left), "&" => (3, :left),
    "&&" => (3, :left), "==" => (5, :none), "!=" => (5, :none), "<" => (5, :none), ">" => (5, :none),
    "<=" => (5, :none), ">=" => (5, :none), "+" => (6, :left), "-" => (6, :left), "*" => (7, :left),
    "/" => (7, :left), ":" => (9, :left), "^" => (11, :right), "\$" => (12, :left))
const _HS_PREC_PERCENT = 8
const _HS_PREC_NOT, _HS_PREC_UNARY, _HS_PREC_TILDE = 4, 10, 1

mutable struct _Parser
    text::String
    toks::Vector{_Tok}
    i::Int
    depth::Int
end

function _peek(p::_Parser)
    while p.depth > 0 && p.toks[p.i].kind === :nl
        p.i += 1
    end
    p.toks[p.i]
end
_next!(p::_Parser) = (t = _peek(p); p.i += 1; t)
function _skipnl!(p::_Parser)
    while p.toks[p.i].kind === :nl
        p.i += 1
    end
end
_isop(t::_Tok, o::AbstractString) = t.kind === :op && t.val == o
_describe(t::_Tok) = t.kind === :end ? "end of the formula" : t.kind === :nl ? "a line break" :
    t.kind === :op ? "`$(t.val)`" : t.kind === :str ? "a string" : t.kind === :num ? "a number" : "`$(t.val)`"

function _expect!(p::_Parser, o::AbstractString)
    t = _next!(p)
    _isop(t, o) || _hs_fail(p.text, t.pos, "Expected `$o` but found $(_describe(t))")
    t
end

function _binary_info(t::_Tok)
    t.kind === :op || return nothing
    startswith(t.val, "%") && return (_HS_PREC_PERCENT, :left)
    get(_HS_RBINARY, t.val, nothing)
end

function _parse_expr(p::_Parser, minprec::Int)
    left = _parse_prefix(p)
    while true
        t = _peek(p)
        info = _binary_info(t)
        info === nothing && break
        prec, assoc = info
        prec < minprec && break
        p.i += 1
        _skipnl!(p)
        if t.val == "\$"
            r = _next!(p)
            r.kind in (:name, :str) || _hs_fail(p.text, r.pos, "Expected a name after `\$`")
            right = r.val
        else
            right = _parse_expr(p, assoc === :right ? prec : prec + 1)
        end
        left = Expr(:call, Symbol(t.val), left, right)
        if assoc === :none
            n = _binary_info(_peek(p))
            n !== nothing && n[1] == prec && _hs_fail(p.text, _peek(p).pos,
                "R does not allow chained comparisons like `a < b < c`")
        end
    end
    left
end

function _parse_prefix(p::_Parser)
    p.depth > 0 || _skipnl!(p)
    t = _next!(p)
    if t.kind === :num || t.kind === :str || t.kind === :const
        return t.val
    elseif t.kind === :name
        nt = p.toks[p.i]
        nt = p.depth > 0 ? _peek(p) : nt
        _isop(nt, "(") || return t.val
        p.i += 1; p.depth += 1
        args = Any[]
        while true
            a = _peek(p)
            _isop(a, ")") && break
            if !isempty(args)
                _isop(a, ",") || _hs_fail(p.text, a.pos, "Expected `,` or `)` but found $(_describe(a))")
                p.i += 1
                a = _peek(p)
                _isop(a, ")") && _hs_fail(p.text, a.pos, "Missing argument after `,`")
            end
            _isop(a, ",") && _hs_fail(p.text, a.pos, "Missing argument before `,`")
            after = a.kind === :end ? a : p.toks[p.i+1]
            if (a.kind === :name || a.kind === :str) && _isop(after, "=")
                p.i += 2
                (_isop(_peek(p), ")") || _isop(_peek(p), ",")) &&
                    _hs_fail(p.text, _peek(p).pos, "Missing value for `$(a.val) =`")
                push!(args, Expr(:kw, Symbol(a.val), _parse_expr(p, 0)))
            else
                push!(args, _parse_expr(p, 0))
            end
        end
        p.i += 1; p.depth -= 1
        return Expr(:call, t.val, args...)
    elseif _isop(t, "(")
        p.depth += 1
        x = _parse_expr(p, 0)
        _expect!(p, ")")
        p.depth -= 1
        return Expr(:call, _HS_PAREN, x)
    elseif t.kind === :op && t.val in ("-", "+")
        _skipnl!(p)
        return Expr(:call, Symbol(t.val), _parse_expr(p, _HS_PREC_UNARY))
    elseif _isop(t, "!")
        _skipnl!(p)
        return Expr(:call, :!, _parse_expr(p, _HS_PREC_NOT + 1))
    elseif _isop(t, "~")
        _skipnl!(p)
        return Expr(:call, :~, _parse_expr(p, _HS_PREC_TILDE + 1))
    end
    _hs_fail(p.text, t.pos, "Unexpected $(_describe(t))")
end

function _hs_parse(text::AbstractString)
    s = String(text)
    p = _Parser(s, _hs_tokens(s), 1, 0)
    _skipnl!(p)
    x = _parse_expr(p, 0)
    _skipnl!(p)
    t = p.toks[p.i]
    t.kind === :end || _hs_fail(s, t.pos, p.i > 1 && p.toks[p.i-1].kind === :nl ?
        "R ends the formula at the line break, so $(_describe(t)) would start a second expression" :
        "Unexpected $(_describe(t)) after the end of the formula")
    x
end

# ---------------------------------------------------------------------------------------
# The HSFormula value and its helpers
# ---------------------------------------------------------------------------------------

function _hs_formula(root, source::AbstractString, lookup)
    (root isa Expr && root.head === :call && root.args[1] === :~ && 2 <= length(root.args) <= 3) ||
        throw(HSFormulaError("A formula needs `~`, as in `y ~ x`; got `$(r_deparse(root))`"))
    length(root.args) == 2 ? HSFormula(nothing, root.args[2], String(source), lookup) :
        HSFormula(root.args[2], root.args[3], String(source), lookup)
end

# the whole `~` tree again (used to compare with R's own tree)
_hs_root(f::HSFormula) = f.lhs === nothing ? Expr(:call, :~, f.rhs) : Expr(:call, :~, f.lhs, f.rhs)

"""
    parse_r_formula(text) -> HSFormula

Read formula `text` by R's rules (what `hs"..."` does), without the scope lookups.
"""
function parse_r_formula(text::AbstractString)
    root = _hs_parse(text)
    _hs_formula(root, strip(text), Dict{Any,Function}())
end

_hs_unwrap(x) = x isa Expr && x.head === :call && x.args[1] === _HS_PAREN && length(x.args) == 2 ? _hs_unwrap(x.args[2]) : x

"""
    rhs_terms(f::HSFormula)

The right-hand side split at its top-level `+` into an ordered vector, parentheses
stripped, as the R package does (`hs_split_additive_rhs`).

```julia
HSquared.rhs_terms(hs"y ~ sex + (age + animal(1 | id))")   # [:sex, :age, animal(1 | id)]
```
"""
function rhs_terms(f::HSFormula)
    out = Any[]
    function split!(x)
        x = _hs_unwrap(x)
        if x isa Expr && x.head === :call && x.args[1] === :+ && length(x.args) == 3
            split!(x.args[2]); split!(x.args[3])
        else
            push!(out, x)
        end
    end
    split!(f.rhs)
    out
end

# ---------------------------------------------------------------------------------------
# Scope lookups
# ---------------------------------------------------------------------------------------

"Value of `obj\$name` for a NamedTuple, a Dict with Symbol or String keys, or any object with properties (a DataFrame)."
function _hs_dollar(obj, name)
    s = Symbol(name)
    if obj isa AbstractDict
        haskey(obj, s) && return obj[s]
        haskey(obj, String(s)) && return obj[String(s)]
        throw(KeyError(s))
    end
    getproperty(obj, s)
end

# Julia code (to run in the caller's scope) that gives the value of a tree node
function _hs_jcode(x)
    x isa Expr || return x
    x.head === :kw && return Expr(:kw, x.args[1], _hs_jcode(x.args[2]))
    h, a = x.args[1], x.args[2:end]
    h === _HS_PAREN && return _hs_jcode(a[1])
    h === Symbol("\$") && return Expr(:call, GlobalRef(@__MODULE__, :_hs_dollar), _hs_jcode(a[1]), QuoteNode(a[2]))
    h === :|| || h === :&& ? Expr(h, map(_hs_jcode, a)...) : Expr(:call, h, map(_hs_jcode, a)...)
end

_hs_is_funcall(x) = x isa Expr && x.head === :call && x.args[1] isa Symbol && !(x.args[1] in _HS_OPS)

function _hs_symbols!(out, x)
    if x isa Symbol
        push!(out, x)
    elseif x isa Expr && x.head === :kw
        _hs_symbols!(out, x.args[2])
    elseif x isa Expr
        h = x.args[1]
        h === Symbol("\$") && return _hs_symbols!(out, x.args[2])
        foreach(a -> _hs_symbols!(out, a), x.args[2:end])
    end
    out
end

function _hs_lookup_keys!(keys, x)
    x isa Expr || return keys
    if x.head === :kw
        _hs_lookup_keys!(keys, x.args[2])
        return keys
    end
    if _hs_is_funcall(x)
        for a in x.args[2:end]
            a isa Expr && a.head === :kw && push!(keys, a.args[2])
        end
        _hs_symbols!(keys, Expr(:call, :f, x.args[2:end]...))
    end
    foreach(a -> _hs_lookup_keys!(keys, a), x.args[2:end])
    keys
end

function _hs_emit(root, source::String)
    f = _hs_formula(root, source, Dict{Any,Function}())
    keys = unique(_hs_lookup_keys!(Any[], root))
    pairs = [Expr(:call, GlobalRef(Base, :Pair), QuoteNode(k), Expr(:->, Expr(:tuple), Expr(:block, _hs_jcode(k)))) for k in keys]
    dict = Expr(:curly, GlobalRef(Base, :Dict), GlobalRef(Core, :Any), GlobalRef(Base, :Function))
    esc(Expr(:call, GlobalRef(@__MODULE__, :HSFormula), QuoteNode(f.lhs), QuoteNode(f.rhs), source,
             Expr(:call, dict, pairs...)))
end

# ---------------------------------------------------------------------------------------
# hs"..." and @hs
# ---------------------------------------------------------------------------------------

"""
    hs"y ~ sex + animal(1 | id, pedigree = ped)"

Read a model formula from text by R's own rules, so a formula copied from R means exactly
what it means in R (`body.mass`, `a %in% b`, `fx\$ped`, `y ~ .`, `0 + x`, backticks and
comments all work). Returns an `HSFormula`. Names used as arguments of a term
(here `ped`) are looked up in the scope where the formula is written, also inside functions.
Bad text throws an `HSFormulaError` that points at the position.

```julia
f = hs"y ~ sex + animal(1 | id, pedigree = ped)"
```
"""
macro hs_str(s)
    _hs_emit(_hs_parse(s), String(strip(s)))
end

"""
    @hs(y ~ sex + animal(1 | id, pedigree = ped))

The same formula as `hs"..."`, written as Julia code so an editor can highlight it. Julia
has already grouped the operators by its own rules, which differ from R's for `:`, `%in%`,
`|` next to `+`, `\$`, `!`, `body.mass`, chained comparisons and backticks. `@hs` converts
only when R reads the same thing, and otherwise throws an `HSFormulaError` at macro
expansion that quotes the part, says in one sentence why Julia reads it differently, and
prints the `hs"..."` text to use instead.

```julia
f = @hs(y ~ sex + animal(1 | id, pedigree = ped))   # same as the hs"..." form
@hs(y ~ sex + age:sex + animal(1 | id))             # throws: Julia groups `:` differently
```
"""
macro hs(ex)
    root = _hs_from_expr(ex)
    _hs_emit(root, r_deparse(root))
end

# --- Julia expression -> normal form ----------------------------------------------------

struct _Ctx
    issues::Vector{Tuple{String,String}}      # (part as Julia shows it, why it is refused)
end

function _hs_issue!(ctx::_Ctx, part, why, raw)
    push!(ctx.issues, (string(part), why))
    _HSRaw(raw)
end

const _HS_JULIA_BINARY = (:+, :-, :*, :/, :^, :(:), :|, :&, :(==), :(!=), :<, :>, :<=, :>=, :~, Symbol("\$"), :%)

function _hs_dotted(x)
    x isa Symbol && return String(x)
    if x isa Expr && x.head === :. && length(x.args) == 2 && x.args[2] isa QuoteNode && x.args[2].value isa Symbol
        a = _hs_dotted(x.args[1])
        a === nothing || return a * "." * String(x.args[2].value)
    end
    nothing
end

_hs_nest(h::Symbol, args) = foldl((l, r) -> Expr(:call, h, l, r), args)

function _hs_conv(x, ctx::_Ctx)
    if x isa Symbol
        s = String(x)
        haskey(_HS_CONSTS, s) ? _HS_CONSTS[s] : x
    elseif x isa Bool
        _hs_issue!(ctx, x, "`$x` is a Julia value; R spells it `$(x ? "TRUE" : "FALSE")` (and has no `$x`)", x ? "TRUE" : "FALSE")
    elseif x isa Int
        x < 0 && x != typemin(Int) ? Expr(:call, :-, -x) : x
    elseif x isa Float64
        signbit(x) && !isnan(x) ? Expr(:call, :-, -x) : x
    elseif x isa AbstractString
        String(x)
    elseif x isa Char
        string(x)
    elseif x isa Expr
        _hs_conv_expr(x, ctx)
    else
        _hs_issue!(ctx, x, "this kind of value is not part of an R formula", repr(x))
    end
end

function _hs_conv_expr(x::Expr, ctx::_Ctx)
    h = x.head
    if h === :call
        return _hs_conv_call(x, ctx)
    elseif (h === :|| || h === :&&) && length(x.args) == 2
        return Expr(:call, h, _hs_conv(x.args[1], ctx), _hs_conv(x.args[2], ctx))
    elseif h === :. && _hs_dotted(x) !== nothing
        return Symbol(_hs_dotted(x))
    elseif h === :macrocall && length(x.args) == 3 && x.args[1] in (Symbol("@cmd"), GlobalRef(Core, Symbol("@cmd"))) && x.args[3] isa AbstractString
        return Symbol(x.args[3])      # `body mass` in backticks is an R name
    elseif h === :comparison
        parts = x.args[1:2:end]; ops = x.args[2:2:end]
        and = foldl((l, r) -> Expr(:call, :&, l, r),
                    [Expr(:call, ops[k], parts[k], parts[k+1]) for k in eachindex(ops)])
        return _hs_issue!(ctx, x, "R does not allow chained comparisons (a < b < c is a syntax error in R); " *
                          "write each comparison, for example with `&`", r_deparse(_hs_conv(and, _Ctx([]))))
    end
    _hs_issue!(ctx, x, "this Julia syntax is not part of an R formula", string(x))
end

function _hs_conv_call(x::Expr, ctx::_Ctx)
    f, args = x.args[1], x.args[2:end]
    n = length(args)
    if f isa Symbol && (f in _HS_JULIA_BINARY || f === :!)
        if f === Symbol("\$") && n == 2
            b = args[2]
            (b isa Symbol || b isa AbstractString) ||
                return _hs_issue!(ctx, x, "R's `\$` takes only a name on its right, but Julia has grouped what follows it " *
                                  "into one expression", r_deparse(Expr(:call, f, _hs_conv(args[1], ctx), _hs_conv(b, ctx))))
            return Expr(:call, f, _hs_conv(args[1], ctx), b isa Symbol ? b : String(b))
        elseif f === :%
            a = n == 2 ? args[1] : nothing
            if a isa Expr && a.head === :call && length(a.args) == 3 && a.args[1] === :% && a.args[3] === :in
                return Expr(:call, Symbol("%in%"), _hs_conv(a.args[2], ctx), _hs_conv(args[2], ctx))
            end
            return _hs_issue!(ctx, x, "`%` is Julia's remainder operator; R's is spelled `%in%`", string(x))
        elseif f === :* && n == 2 && args[1] isa Int && args[2] === :L
            return _hs_issue!(ctx, x, "Julia reads `$(args[1])L` as $(args[1]) times a variable `L` and cannot tell it from " *
                              "`$(args[1]) * L`; in R it is the whole number $(args[1])", "$(args[1])L")
        elseif f in (:+, :-, :!, :~) && n == 1
            return Expr(:call, f, _hs_conv(args[1], ctx))
        elseif (f in (:+, :*) && n >= 2) || (f === :(:) && n in (2, 3)) || (f in _HS_JULIA_BINARY && f !== :% && n == 2)
            return _hs_nest(f, [_hs_conv(a, ctx) for a in args])
        elseif f === :~ && n == 2
            return Expr(:call, f, [_hs_conv(a, ctx) for a in args]...)
        end
        return _hs_issue!(ctx, x, "`$f` is used here in a way R does not read the same", string(x))
    end
    name = f isa Symbol && !Base.isoperator(f) && f !== :in ? String(f) : f isa Expr ? _hs_dotted(f) : nothing
    if name === nothing
        return _hs_issue!(ctx, x, f isa Symbol ? "`$f` is a Julia operator that R does not have" :
                          "only a name can be called in an R formula", string(x))
    end
    out = Any[]
    for a in args
        if a isa Expr && a.head === :kw
            push!(out, Expr(:kw, Symbol(a.args[1]), _hs_conv(a.args[2], ctx)))
        elseif a isa Expr && a.head === :parameters
            push!(out, _hs_issue!(ctx, x, "`;` separates arguments in Julia only; R uses commas", string(a)))
        else
            push!(out, _hs_conv(a, ctx))
        end
    end
    Expr(:call, Symbol(name), out...)
end

# --- parentheses Julia must have had ------------------------------------------------------

const _HS_UNARY_RANK = 14       # Julia: between `//` (13) and `^` (15)

# (kind, precedence, associativity) of a node by JULIA's rules
function _hs_jinfo(x)
    (x isa Expr && x.head === :call && x.args[1] isa Symbol) || return (:atom, 0, :none)
    h, n = x.args[1], length(x.args) - 1
    h === _HS_PAREN && return (:atom, 0, :none)
    if n == 1 && h in (:+, :-, :!, :~)
        return (:unary, _HS_UNARY_RANK, :none)
    elseif n == 2 && h in _HS_OPS
        j = h === Symbol("%in%") ? :% : h
        assoc = Base.operator_associativity(j)
        return (:binary, Base.operator_precedence(j), assoc === :none && j in (:+, :*) ? :left : assoc)
    end
    (:atom, 0, :none)
end

function _hs_needs_parens(child, parent_kind, pprec, passoc, side)
    k, c, _ = _hs_jinfo(child)
    k === :atom && return false
    if parent_kind === :unary
        return c < _HS_UNARY_RANK
    elseif k === :unary
        return side === :left && _HS_UNARY_RANK < pprec
    elseif c != pprec
        return c < pprec
    end
    passoc === :left ? side === :right : passoc === :right ? side === :left : true
end

function _hs_parens(x)
    x isa Expr || return x
    x.head === :kw && return Expr(:kw, x.args[1], _hs_parens(x.args[2]))
    kind, prec, assoc = _hs_jinfo(x)
    kids = x.args[2:end]
    new = Any[]
    for (k, c) in enumerate(kids)
        c = _hs_parens(c)
        if kind !== :atom && !(x.args[1] === Symbol("\$") && k == 2)
            side = kind === :unary || k == 1 ? :left : :right
            _hs_needs_parens(c, kind, prec, assoc, side) && (c = Expr(:call, _HS_PAREN, c))
        end
        push!(new, c)
    end
    Expr(:call, x.args[1], new...)
end

# --- compare with R's reading ---------------------------------------------------------------

_hs_same(a, b) = typeof(a) === typeof(b) && (a isa Expr ?
    (a.head === b.head && length(a.args) == length(b.args) && all(_hs_same(p, q) for (p, q) in zip(a.args, b.args))) :
    isequal(a, b))

_hs_isop(c) = c isa Expr && c.head === :call && c.args[1] in _HS_OPS && c.args[1] !== _HS_PAREN

function _hs_grouped(x)       # every operator grouping written out
    x isa Expr && x.head === :kw && return _hs_name(x.args[1]) * " = " * _hs_grouped(x.args[2])
    (x isa Expr && x.head === :call && x.args[1] isa Symbol) || return r_deparse(x)
    h, a = x.args[1], x.args[2:end]
    wrap(c) = _hs_isop(c) ? "(" * _hs_grouped(c) * ")" : _hs_grouped(c)
    h === _HS_PAREN && return "(" * _hs_grouped(a[1]) * ")"
    _hs_isop(x) && length(a) == 1 && return String(h) * wrap(a[1])
    _hs_isop(x) && length(a) == 2 && return wrap(a[1]) * (h in _HS_BINARY_NOSPACE ? String(h) : " $h ") * wrap(a[2])
    _hs_name(h) * "(" * join((_hs_grouped(c) for c in a), ", ") * ")"
end

function _hs_misread(x)       # smallest part whose own text R groups differently
    if x isa Expr
        for c in (x.head === :kw ? x.args[2:2] : x.args[2:end])
            r = _hs_misread(c)
            r === nothing || return r
        end
        x.head === :call || return nothing
        p = try _hs_parse(r_deparse(x)) catch; nothing end
        (p === nothing || _hs_same(x, p)) || return (x, p)
    end
    nothing
end

function _hs_why(j, r)
    ops = Set{Symbol}()
    for t in (j, r)
        t isa Expr || continue
        push!(ops, t.args[1])
        for c in t.args[2:end]
            c isa Expr && c.head === :call && push!(ops, c.args[1])
        end
    end
    if Symbol("%in%") in ops
        "Julia has no `%in%` and ranks it like the remainder `%`, level with `*`, while R binds `%in%` more tightly than `*` and `/`."
    elseif :(:) in ops
        "Julia ranks `:` below `+` and `*`, while R ranks it above them."
    elseif Symbol("\$") in ops
        "Julia ranks `\$` level with `+`, while R binds `\$` tightest of all."
    elseif :! in ops
        "Julia's `!` binds tightly like a minus sign, while R's `!` binds looser than comparisons."
    elseif :~ in ops
        "Julia's `~` binds tightly in front of a name and nests to the right, while R's `~` is the loosest operator and nests to the left."
    elseif any(o -> o in ops, (:|, :||, :&, :&&))
        "Julia ranks `|` level with `+` and `&` level with `*`, while R ranks `|` and `&` below comparisons and `+`."
    else
        "Julia and R rank these operators differently."
    end
end

_hs_literal(text) = occursin('"', text) ? "hs\"\"\"$text\"\"\"" : "hs\"$text\""

function _hs_from_expr(ex)
    ctx = _Ctx(Tuple{String,String}[])
    t = _hs_parens(_hs_conv(ex, ctx))
    text = r_deparse(t)
    if !isempty(ctx.issues)
        parts = join(("  part: $(p)\n  why:  $(w)" for (p, w) in ctx.issues), "\n\n")
        throw(HSFormulaError("@hs cannot read this formula the way R does.\n$parts\n" *
                             "  Write it as text instead:\n    $(_hs_literal(text))"))
    end
    r = _hs_parse(text)
    if !_hs_same(t, r)
        j, rr = something(_hs_misread(t), (t, r))
        throw(HSFormulaError("@hs cannot be sure R reads this the way Julia has grouped it.\n" *
                             "  part:            $(r_deparse(j))\n" *
                             "  Julia groups it: $(_hs_grouped(j))\n" *
                             "  R groups it:     $(_hs_grouped(rr))\n" *
                             "  why:             $(_hs_why(j, rr))\n" *
                             "  Julia has dropped any parentheses you typed, so check the text below before using it, then write the formula as text instead:\n" *
                             "    $(_hs_literal(text))"))
    end
    (t isa Expr && t.head === :call && t.args[1] === :~) ||
        throw(HSFormulaError("@hs needs a formula with `~` at the top, as in `@hs(y ~ x)`; got `$text`"))
    t
end
