# What R's hs_data() refuses, and what R prints for hs_data, hs_data_status, summary(hs_data) and hs_gwas.
# R's code (R/hs_data.R, R/gwas.R) is the authority for every check, its order, and its words; the saved R
# answers are in test/fixtures/r_oracle/data_print.json (written by tools/r_oracle/data_print.R) and are compared
# in test/test_hs_data_print.jl.

# ---------------------------------------------------------------------------------------------------------------
# R's print of a data frame: numbers formatted as format() does, everything right-aligned, wrapped at 80 columns
# ---------------------------------------------------------------------------------------------------------------

const _R_KP_MAX = 22
const _R_POW10 = Float64[parse(Float64, "1e$k") for k in 0:_R_KP_MAX]   # exact powers of ten

# R: scientific() in format.c, step for step in double precision (R on arm64 has no wider long double):
# (negative, decimal exponent, significant digits, rounding widens). Not an exact decimal rounding: a value
# such as 99999.995 is a tie to R after its scaling, and R rounds it up.
function _r_scientific(x::Float64, digits::Int)
    x == 0 && return (0, 0, 1, false)
    r = abs(x)
    kp = floor(Int, log10(r)) - digits + 1
    r_prec = r
    if abs(kp) <= _R_KP_MAX
        kp > 0 && (r_prec /= _R_POW10[kp + 1])
        kp < 0 && (r_prec *= _R_POW10[-kp + 1])
    elseif kp <= -308
        r_prec = (r * 1e303) / 10.0^Float64(kp + 303)
    else
        r_prec /= 10.0^Float64(kp)
    end
    if r_prec < 10.0^(digits - 1)
        r_prec *= 10.0
        kp -= 1
    end
    alpha = round(r_prec)
    nsig = digits
    for _ in 1:digits
        alpha /= 10.0
        alpha == floor(alpha) ? (nsig -= 1) : break
    end
    if nsig == 0 && digits > 0
        nsig = 1
        kp += 1
    end
    kpower = kp + digits - 1
    # scientific format can round up to 10^kpower where fixed format would not (9996 with 3 digits)
    rgt = clamp(digits - kpower, 0, _R_KP_MAX)
    widens = kpower > 0 && kpower <= _R_KP_MAX && r < 10.0^kpower - 0.5 / 10.0^rgt
    return (x < 0 ? 1 : 0, kpower, nsig, widens)
end

"""
    _r_format_column(x; digits = 7) -> Vector{String}

The cells R's `format()` gives a numeric column (missing is `NA`), padded on the left to one common width.
`x` holds `Float64` values, `NaN` or `missing`. R's choice between fixed and scientific notation, and the number
of decimals shared by the whole column, follow `formatReal`.
"""
function _r_format_column(x::AbstractVector; digits::Int = 7)
    neg = 0
    mxsl = rgt = mxe = mxns = mxl = typemin(Int)
    mne = typemax(Int)
    naflag = nanflag = posinf = neginf = false
    for v in x
        if ismissing(v)
            naflag = true
        elseif isnan(v)
            nanflag = true
        elseif isinf(v)
            v > 0 ? (posinf = true) : (neginf = true)
        else
            neg_i, kp, nsig, widens = _r_scientific(Float64(v), digits)
            left = kp + 1
            widens && (left -= 1)
            sleft = neg_i + (left <= 0 ? 1 : left)
            neg_i == 1 && (neg = 1)
            rgt = max(rgt, nsig - kp - 1)
            mxl = max(mxl, left)
            mxsl = max(mxsl, sleft)
            mxe = max(mxe, kp)
            mne = min(mne, kp)
            mxns = max(mxns, nsig)
        end
    end
    w = d = e = 0
    if mxl != typemin(Int)
        mxl < 0 && (mxsl = 1 + neg)
        rgt < 0 && (rgt = 0)
        rgt > _R_KP_MAX && (rgt = _R_KP_MAX)
        wF = mxsl + rgt + (rgt != 0)
        e = (mxe >= 100 || mne <= -99) ? 2 : 1
        d = mxns - 1
        w = neg + (d > 0) + d + 4 + e
        if wF <= w
            e = 0
            d = rgt
            w = wF
        end
    end
    naflag && (w = max(w, 2))
    nanflag && (w = max(w, 3))
    posinf && (w = max(w, 3))
    neginf && (w = max(w, 4))
    cells = String[]
    for v in x
        s = if ismissing(v)
            "NA"
        elseif isnan(v)
            "NaN"
        elseif isinf(v)
            v > 0 ? "Inf" : "-Inf"
        else
            f = v == 0 ? 0.0 : Float64(v)
            e == 0 ? Base.Ryu.writefixed(f, d) : Base.Ryu.writeexp(f, d)
        end
        push!(cells, lpad(s, w))
    end
    return cells
end

"""
    _r_print_frame(io, header, columns; width = 80)

What R's `print(<data frame>, row.names = FALSE)` writes for columns that are already text: every cell and header
right-aligned to its column, one space before each column, and columns that do not fit in `width` characters
carried to a further block, as R does.
"""
function _r_print_frame(io::IO, header::AbstractVector{<:AbstractString}, columns::AbstractVector; width::Int = 80)
    k = length(header)
    k == 0 && return nothing
    nrow = length(columns[1])
    w = [max(textwidth(header[j]), maximum(textwidth, columns[j]; init = 0)) + 1 for j in 1:k]
    start = 1
    while start <= k
        stop = start
        used = w[start]
        while stop < k && used + w[stop + 1] < width
            stop += 1
            used += w[stop]
        end
        println(io, join((" " * lpad(header[j], w[j] - 1) for j in start:stop), ""))
        for i in 1:nrow
            println(io, join((" " * lpad(columns[j][i], w[j] - 1) for j in start:stop), ""))
        end
        start = stop + 1
    end
    return nothing
end

_r_cell(x::Missing) = "NA"
_r_cell(x) = string(x)

# ---------------------------------------------------------------------------------------------------------------
# print(<hs_data>), print(<hs_data_status>), summary(<hs_data>)
# ---------------------------------------------------------------------------------------------------------------

function Base.show(io::IO, ::MIME"text/plain", data::HSData)
    println(io, "<hs_data>")
    println(io, "  phenotypes: ", something(_row_count(data.phenotypes), 0), " rows")
    println(io, "  phenotype IDs: ", length(data.id_map.phenotype_ids))
    for (label, ids) in (("pedigree IDs", data.id_map.pedigree_ids), ("genotype IDs", data.id_map.genotype_ids),
                         ("expression IDs", data.id_map.expression_ids))
        isempty(ids) || println(io, "  ", label, ": ", length(ids))
    end
    return nothing
end

# one status table as R prints it: `metric` then `count` (integers) or `value` (text)
function _print_status_rows(io::IO, rows)
    first_row = first(rows)
    second = hasproperty(first_row, :count) ? :count : :value
    _r_print_frame(io, ["metric", String(second)],
        [String[r.metric for r in rows], String[string(getproperty(r, second)) for r in rows]])
end

function _print_status_block(io::IO, label::AbstractString, rows; show_missing::Bool)
    if rows === nothing
        show_missing && println(io, "  ", label, " status: not available")
    else
        println(io, "  ", label, " status:")
        _print_status_rows(io, rows)
    end
end

function Base.show(io::IO, ::MIME"text/plain", s::HSDataStatus)
    println(io, "<hs_data_status>")
    println(io, "  components: ", join(string.(s.components), ", "))
    println(io, "  ID overlap:")
    _print_status_rows(io, s.id_overlap)
    _print_status_block(io, "pedigree", s.pedigree_status; show_missing = true)
    _print_status_block(io, "expression", s.expression_status; show_missing = true)
    _print_status_block(io, "genotype", s.genotype_status; show_missing = true)
    _print_status_block(io, "marker", s.marker_status; show_missing = true)
    _print_status_block(io, "annotation", s.annotation_status; show_missing = true)
    _print_status_block(io, "environment", s.environment_status; show_missing = true)
    return nothing
end

"""
    HSDataSummary

What `summary(data)` returns for an [`HSData`](@ref) (R: `summary_hs_data`): `components`, `id_map`,
`id_overlap`, and the status tables `pedigree_status`, `expression_status`, `genotype_status`, `marker_status`,
`annotation_status` and `environment_status` (`nothing` where the component is absent). Printing it gives R's
`<summary_hs_data>` text. [`data_status`](@ref) gives the same tables without `id_map`.
"""
struct HSDataSummary
    components::Vector{Symbol}
    id_map::HSDataIDMap
    id_overlap::Vector{HSDataIDOverlapRow}
    pedigree_status::Union{Nothing,Vector{HSDataPedigreeStatusRow}}
    expression_status::Union{Nothing,Vector{HSDataExpressionStatusRow}}
    genotype_status::Union{Nothing,Vector{HSDataGenotypeStatusRow}}
    marker_status::Union{Nothing,Vector{HSDataMarkerStatusRow}}
    annotation_status::Union{Nothing,Vector{HSDataAnnotationStatusRow}}
    environment_status::Union{Nothing,Vector{HSDataEnvironmentStatusRow}}
end

function Base.summary(data::HSData)
    s = data_status(data)
    return HSDataSummary(s.components, data.id_map, s.id_overlap, s.pedigree_status, s.expression_status,
        s.genotype_status, s.marker_status, s.annotation_status, s.environment_status)
end

function Base.show(io::IO, ::MIME"text/plain", s::HSDataSummary)
    println(io, "<summary_hs_data>")
    println(io, "  components: ", join(string.(s.components), ", "))
    println(io, "  phenotype IDs: ", length(s.id_map.phenotype_ids))
    println(io, "  ID overlap:")
    _print_status_rows(io, s.id_overlap)
    _print_status_block(io, "pedigree", s.pedigree_status; show_missing = false)
    _print_status_block(io, "expression", s.expression_status; show_missing = false)
    _print_status_block(io, "genotype", s.genotype_status; show_missing = false)
    _print_status_block(io, "marker", s.marker_status; show_missing = false)
    _print_status_block(io, "annotation", s.annotation_status; show_missing = false)
    _print_status_block(io, "environment", s.environment_status; show_missing = false)
    return nothing
end
Base.show(io::IO, s::HSDataSummary) = show(io, MIME("text/plain"), s)

# ---------------------------------------------------------------------------------------------------------------
# Named matrices (HSMatrix) as the genotype and expression components, as R's matrices with dimnames
# ---------------------------------------------------------------------------------------------------------------

_genotype_status_marker_ids(source::HSMatrix, genotype_id) =
    source.colnames === nothing ? Union{Nothing,String}[nothing for _ in 1:size(source, 2)] :
    Union{Nothing,String}[c for c in source.colnames]
_expression_status_feature_ids(expression::HSMatrix, expression_id) =
    expression.colnames === nothing ? Union{Nothing,String}[nothing for _ in 1:size(expression, 2)] :
    Union{Nothing,String}[c for c in expression.colnames]
function _expression_feature_ids(expression::HSMatrix, expression_id)
    expression.colnames === nothing &&
        throw(ArgumentError("matrix-like expression requires named feature columns when annotation_id is supplied"))
    return String[c for c in expression.colnames]
end

# ---------------------------------------------------------------------------------------------------------------
# hs_data(): R's checks, in R's order, with R's words
# ---------------------------------------------------------------------------------------------------------------

# R: is.data.frame. A Tables.jl table or a dictionary of columns, but not a matrix (R's matrix is not a data frame).
function _hsd_frame(x)
    x isa AbstractMatrix && return nothing
    return _table_columns(x)
end

_hsd_names(cols) = String[first(p) for p in cols]
_hsd_column(cols, name::AbstractString) = last(cols[findfirst(p -> first(p) == name, cols)::Int])

# R: a column-name argument such as `id`, `annotation_id`: one non-empty string
_hsd_name_arg(x) = (x isa AbstractString || x isa Symbol) && !isempty(String(x)) ? String(x) : nothing

function _hsd_checked_ids(x, label::AbstractString)
    ids = _id_character(x)
    any(v -> ismissing(v) || v == "" || v == "0", ids) &&
        _stop(label, " IDs cannot be missing, empty, or `0`.")
    return String[v for v in ids]
end

function _hsd_checked_keys(x, label::AbstractString, key::AbstractString)
    values = _as_character(x)
    any(v -> ismissing(v) || v == "", values) &&
        _stop(label, " column `", key, "` cannot contain missing or empty values.")
    return String[v for v in values]
end

# R: hs_optional_component_ids. Returns the unique ids of an optional genotype / expression component.
function _hsd_component_ids(x, id::AbstractString, label::AbstractString)
    x === nothing && return String[]
    cols = _hsd_frame(x)
    if cols !== nothing
        id in _hsd_names(cols) && return unique(_hsd_checked_ids(_hsd_column(cols, id), label))
        _stop(label, " must contain ID column `", id, "` or non-missing row names.")
    end
    if x isa AbstractMatrix
        rn = x isa HSMatrix ? x.rownames : nothing
        rn === nothing && _stop(label, " matrix must have individual IDs as row names.")
        return unique(_hsd_checked_ids(rn, label))
    end
    _stop(label, " must be a data frame or matrix when supplied.")
end

function _hsd_optional_frame(x, label::AbstractString)
    x === nothing && return nothing
    cols = _hsd_frame(x)
    cols === nothing && _stop(label, " must be a data frame when supplied.")
    return cols
end

# R: hs_data_pedigree_ids. Returns the name of the pedigree id column.
function _hsd_pedigree(pedigree, phenotype_ids)
    pedigree === nothing && return nothing
    cols = _hsd_frame(pedigree)
    cols === nothing && _stop("`pedigree` must be a data frame when supplied.")
    length(cols) < 3 && _stop("`pedigree` must have at least three columns: `id`, `sire`, and `dam`.")
    picks = _pedigree_column_picks(_hsd_names(cols))
    ids = _hsd_checked_ids(last(cols[picks.id]), "`pedigree`")
    absent = [p for p in unique(phenotype_ids) if !(p in Set(ids))]
    isempty(absent) || _stop("`phenotypes` contain ID", length(absent) > 1 ? "s" : "", " not present in `pedigree`: ",
        join(absent, ", "), ".")
    return first(cols[picks.id])
end

# R: hs_genotype_marker_ids, for the alignment check (only reached when `markers` is supplied)
function _hsd_genotype_markers(genotypes, id::AbstractString)
    if genotypes isa AbstractMatrix
        cn = genotypes isa HSMatrix ? genotypes.colnames : nothing
        cn === nothing && _stop("`genotypes` matrix must have marker IDs as column names when `markers` is supplied.")
        return _hsd_checked_ids(cn, "`genotypes` marker columns")
    end
    cols = _hsd_frame(genotypes)
    names = [n for n in _hsd_names(cols) if n != id]
    isempty(names) && _stop("`genotypes` must contain at least one marker column when `markers` is supplied.")
    return _hsd_checked_ids(names, "`genotypes` marker columns")
end

# R: hs_validate_marker_map. Returns the three column names to pass on, or nothing.
function _hsd_markers(markers)
    markers === nothing && return nothing
    cols = _hsd_optional_frame(markers, "`markers`")
    names = _hsd_names(cols)
    lower = lowercase.(names)
    pick(c) = findfirst(in(c), lower)
    marker = pick(("marker", "marker_id", "snp", "snp_id", "id"))
    chromosome = pick(("chromosome", "chr", "chrom"))
    position = pick(("position", "pos", "bp", "base_pair"))
    absent = String[label for (label, hit) in (("marker", marker), ("chromosome", chromosome), ("position", position))
                    if hit === nothing]
    isempty(absent) || _stop("`markers` must contain marker, chromosome, and position columns. ",
        "Recognized aliases include `marker`, `snp`, or `id`; `chromosome`, `chr`, or `chrom`; ",
        "and `position`, `pos`, `bp`, or `base_pair`. Missing: ", join(absent, ", "), ".")
    ids = _hsd_checked_ids(last(cols[marker]), "`markers`")
    length(unique(ids)) == length(ids) || _stop("`markers` contains duplicate marker IDs.")
    chr = _as_character(last(cols[chromosome]))
    any(v -> ismissing(v) || v == "", chr) &&
        _stop("`markers` chromosome column cannot contain missing or empty values.")
    pos = map(last(cols[position])) do v
        v isa Real && !(v isa Bool) && return Float64(v)
        ismissing(v) && return NaN
        t = tryparse(Float64, strip(string(v)))
        return t === nothing ? NaN : t
    end
    any(p -> !isfinite(p) || p < 0, pos) &&
        _stop("`markers` position column must contain finite non-negative numeric positions.")
    return (marker = Symbol(names[marker]), chromosome = Symbol(names[chromosome]), position = Symbol(names[position]),
            ids = ids)
end

# R: hs_validate_genotype_marker_alignment
function _hsd_alignment(genotypes, id::AbstractString, spec)
    (genotypes === nothing || spec === nothing) && return nothing
    gm = _hsd_genotype_markers(genotypes, id)
    dups = unique([m for (i, m) in enumerate(gm) if m in view(gm, 1:(i - 1))])
    isempty(dups) || _stop("`genotypes` contains duplicate marker column", length(dups) > 1 ? "s" : "", ": ",
        join(dups, ", "), ".")
    from_map = [m for m in gm if !(m in Set(spec.ids))]
    from_genotypes = [m for m in spec.ids if !(m in Set(gm))]
    if !isempty(from_map) || !isempty(from_genotypes)
        details = String[]
        isempty(from_map) || push!(details, "missing from `markers`: " * join(from_map, ", "))
        isempty(from_genotypes) || push!(details, "missing from `genotypes`: " * join(from_genotypes, ", "))
        _stop("`genotypes` marker columns must match `markers` marker IDs exactly; ", join(details, "; "), ".")
    end
    return nothing
end

# R: hs_expression_feature_ids(require_names = TRUE), only for its refusals
function _hsd_expression_features(expression, id::AbstractString)
    expression === nothing && return nothing
    if expression isa AbstractMatrix
        cn = expression isa HSMatrix ? expression.colnames : nothing
        cn === nothing && _stop("`expression` matrix must have feature IDs as column names when ",
            "`annotation_id` is supplied.")
        return nothing
    end
    cols = _hsd_frame(expression)
    cols === nothing && return nothing
    isempty([n for n in _hsd_names(cols) if n != id]) && _stop("`expression` must contain at least one feature ",
        "column when `annotation_id` is supplied.")
    return nothing
end

# R: hs_validate_annotation
function _hsd_annotation(annotation, expression, id::AbstractString, annotation_id)
    acols = _hsd_optional_frame(annotation, "`annotation`")
    if annotation === nothing
        annotation_id === nothing || _stop("`annotation_id` can be supplied only when `annotation` is supplied.")
        return nothing
    end
    annotation_id === nothing && return nothing
    key = _hsd_name_arg(annotation_id)
    key === nothing && _stop("`annotation_id` must be one non-empty column name when supplied.")
    key in _hsd_names(acols) || _stop("`annotation_id` column `", key, "` was not found in `annotation`.")
    _hsd_checked_keys(_hsd_column(acols, key), "`annotation`", key)
    _hsd_expression_features(expression, id)
    return key
end

# R: hs_validate_environment
function _hsd_environment(environment, pcols, environment_id)
    ecols = _hsd_optional_frame(environment, "`environment`")
    if environment === nothing
        environment_id === nothing || _stop("`environment_id` can be supplied only when `environment` is supplied.")
        return nothing
    end
    environment_id === nothing && return nothing
    key = _hsd_name_arg(environment_id)
    key === nothing && _stop("`environment_id` must be one non-empty column name when supplied.")
    key in _hsd_names(pcols) || _stop("`environment_id` column `", key, "` was not found in `phenotypes`.")
    key in _hsd_names(ecols) || _stop("`environment_id` column `", key, "` was not found in `environment`.")
    _hsd_checked_keys(_hsd_column(pcols, key), "`phenotypes`", key)
    _hsd_checked_keys(_hsd_column(ecols, key), "`environment`", key)
    return key
end

# The whole of R's hs_data() checking. Throws HSquaredError with R's text on the first refusal; returns what
# `HSData` needs that the checks found.
function _hsd_validate(phenotypes, pedigree, genotypes, markers, expression, annotation, annotation_id,
                       environment, environment_id, id)
    pcols = _hsd_frame(phenotypes)
    pcols === nothing && _stop("`phenotypes` must be a data frame.")
    idname = _hsd_name_arg(id)
    idname === nothing && _stop("`id` must be one non-empty column name.")
    idname in _hsd_names(pcols) || _stop("`id` column `", idname, "` was not found in `phenotypes`.")
    phenotype_ids = _hsd_checked_ids(_hsd_column(pcols, idname), "`phenotypes`")
    ped_id = _hsd_pedigree(pedigree, phenotype_ids)
    _hsd_component_ids(genotypes, idname, "`genotypes`")
    _hsd_component_ids(expression, idname, "`expression`")
    marker_spec = _hsd_markers(markers)
    _hsd_alignment(genotypes, idname, marker_spec)
    _hsd_annotation(annotation, expression, idname, annotation_id)
    _hsd_environment(environment, pcols, environment_id)
    return (id = Symbol(idname), pedigree_id = ped_id === nothing ? :id : Symbol(ped_id), markers = marker_spec)
end
