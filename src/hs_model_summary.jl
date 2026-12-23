# summary(model_spec(...)): R's summary.hs_model_spec and print.summary_hs_model_spec (R/model-spec-inspect.R).
# R's summary is a list of four small tables, `model`, `fixed`, `animal` and `julia`; its print shows only `model`.
# Here each table is a named tuple of columns. Two deliberate differences from R, both in what is counted:
# for a `cbind()` response R counts 0 observations (it reads `payload$y`, which is NULL there) and Julia counts
# the rows; for `relmat()` and `precision()` terms R leaves the animal term, group and relationship blank
# (it reads the pedigree-model fields) and Julia gives the real term.

"""
    HSModelSpecSummary

What `summary(model_spec(...))` returns, as R's `summary_hs_model_spec` does: four tables of columns,
`model` (one row: response, family, link, method, and the counts), `fixed` (the fixed-effect columns),
`animal` (the random term) and `julia` (the engine calls that would run, by stage). Printing it shows
R's text: the `model` table.
"""
struct HSModelSpecSummary
    model::NamedTuple
    fixed::NamedTuple
    animal::NamedTuple
    julia::NamedTuple
end

const _MODEL_SPEC_BLOCKS = (:animal, :metafounder, :genomic, :single_step, :relmat, :precision)

# The engine call of each stage. A relmat() or precision() payload names the fit call only; R then repeats it for
# the three stages (its column has one value), and so does this.
function _stage_targets(md)
    t = String[string(x) for x in (get(md, :ainv_target, nothing), get(md, :julia_spec_target, nothing),
                                   get(md, :julia_fit_target, nothing)) if x !== nothing]
    return length(t) == 1 ? fill(only(t), 3) : t
end

function Base.summary(s::HSModelSpec)
    p = build_payload(s)
    response = p.y === nothing ? p.Y : p.y
    n = response isa AbstractMatrix ? size(response, 1) : length(response)
    key = findfirst(k -> haskey(s.random, k), _MODEL_SPEC_BLOCKS)
    block = key === nothing ? nothing : s.random[_MODEL_SPEC_BLOCKS[key]]
    field(name) = block === nothing ? "" : string(something(get(block, name, ""), ""))
    ped = block === nothing ? nothing : get(block, :pedigree, nothing)
    founders = ped isa HSPedigreeSpec ?
        count(i -> ped.parent_index.sire[i] == 0 && ped.parent_index.dam[i] == 0, eachindex(ped.parent_index.sire)) : 0
    md = p.metadata
    return HSModelSpecSummary(
        (response = [s.response.name], family = [s.family.family], link = [s.family.link], method = [s.method],
         observations = [n], fixed_columns = [size(p.X, 2)], animal_ids = [length(p.ids)],
         random_design_nonzeros = [nnz(p.Z)], pedigree_founders = [founders]),
        (column = String[string(c) for c in md.fixed_colnames],),
        (term = [field(:term)], group = [field(:group)], relationship = [field(:relationship)],
         covariance = [field(:covariance)], pedigree_source = [field(:pedigree_source)],
         ainv_status = [string(get(md, :ainv_status, ""))]),
        (stage = ["Ainv", "model specification", "fit"], target = _stage_targets(md)))
end

Base.show(io::IO, x::HSModelSpecSummary) = print(io, "HSModelSpecSummary(", x.model.response[1], ")")

function Base.show(io::IO, ::MIME"text/plain", x::HSModelSpecSummary)
    println(io, "<summary_hs_model_spec>")
    _r_print_frame(io, String[string(k) for k in keys(x.model)], Any[String[string(v) for v in col] for col in values(x.model)])
    return nothing
end
