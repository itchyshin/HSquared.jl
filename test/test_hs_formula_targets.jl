# The targets that test_hs_end_to_end.jl does not reach, from R's formula text to the result.
# The data table is rebuilt from the payload R saved, so no answer here comes from Julia.
using HSquared, JSON3, LinearAlgebra, SparseArrays, Test
isdefined(@__MODULE__, :check_case) || include(joinpath(@__DIR__, "test_hs_route.jl"))

const FORMULA_TARGETS = ("genomic", "snp_blup", "relmat", "precision", "single_step", "henderson_mme",
                         "metafounder", "single_step_construct", "metafounder_single_step")

function raw_inputs(p, formula)
    ids = collect(String, p.ids)
    row_id = [ids[findfirst(!iszero, @view p.Z[i, :])] for i in 1:size(p.Z, 1)]
    X = Matrix(p.X)
    data = (; id = row_id, y = Float64.(vec(collect(p.y))), sex = HSFactor([x == 1 ? "m" : "f" for x in X[:, 2]]; levels = ["f", "m"]))
    named(m, r = ids, c = ids) = HSMatrix(Matrix{Float64}(m); rownames = collect(String, r), colnames = collect(String, c))
    found = Dict{Any,Function}()
    if haskey(p, :pedigree)
        q = p.pedigree
        found[:ped] = () -> (; id = q.id, sire = q.sire, dam = q.dam)
    end
    if haskey(p, :Ginv)
        for name in (:Qmat, :Ginv, :Hinv); found[name] = () -> named(p.Ginv); end
        found[:Kmat] = () -> named(inv(Symmetric(Matrix{Float64}(p.Ginv))))
    end
    if haskey(p, :markers)
        rows = haskey(p, :genotyped_rows) ? ids[Int.(p.genotyped_rows)] : ids
        for name in (:mrk, :M); found[name] = () -> named(p.markers, rows, p.marker_names); end
    end
    if haskey(p, :Gamma)
        labels = collect(String, p.gamma_labels isa AbstractVector ? p.gamma_labels : [p.gamma_labels])
        found[:Gamma] = () -> named(p.Gamma isa Number ? fill(p.Gamma, 1, 1) : p.Gamma, labels, labels)
        found[:mf_group] = () -> [n => (v == "" ? missing : v) for (n, v) in zip(p.group_of.names, p.group_of.values)]
    end
    f = HSquared.parse_r_formula(formula)
    return data, HSFormula(f.lhs, f.rhs, f.source, found)
end

# Back to the plain shapes compare_result() reads.
plain(x::HSTable) = (; (first(c) => plain(last(c)) for c in getfield(x, :columns))...)
plain(x::HSNamed) = (names = x.names, values = x.values)
plain(x::AbstractDict) = (; (Symbol(k) => plain(v) for (k, v) in x)...)
plain(x::NamedTuple) = map(plain, x)
plain(x) = x

@testset "formula to result: $target" for target in FORMULA_TARGETS
    fx = JSON3.read(read(joinpath(ROUTE_DIR, target * ".json"), String))
    fitted = 0
    for (name, case) in pairs(fx.inputs.cases)
        answer = fx.answers[name]
        payload, ec, engine, se = route_inputs(case, fx.inputs.payloads)
        data, formula = raw_inputs(payload, String(case.formula))
        go() = Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
            hsquared(formula, data; REML = case.REML, control = hs_control(; engine, engine_control = ec, se_method = se))
        end
        if String(answer.outcome) == "refused"
            err = try go(); nothing catch e; e end
            @test err isa Exception && !(err isa Union{MethodError,UndefVarError,KeyError})
            continue
        end
        fit = go(); fitted += 1
        bad, _ = compare_result(plain(fit.result), answer.result)
        isempty(bad) || println(target, "/", name, "\n  ", join(first(bad, 6), "\n  "))
        @test isempty(bad)
        @test String(fit.spec.target) == target
    end
    @test fitted > 0
end
