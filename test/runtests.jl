using HSquared
using LinearAlgebra
using SparseArrays
using Test
using REPL  # Julia >= 1.11 loads the Docs.doc rendering API through this stdlib.
using TOML
using Statistics  # means used by post-fit contract fixtures
using Random  # seeded fixtures only (e.g. the repeatability-interval test); deterministic/reproducible
using JSON3   # P0.5 payload-v2 cross-lane parity testset

include(joinpath(@__DIR__, "..", "comparator", "prepare_blupf90_multitrait.jl"))
# CI PR tier: TEST_FILES is a comma-separated list relative to test/.
_ci_test_files = get(ENV, "TEST_FILES", "")
for _ci_arg in ARGS
    startswith(_ci_arg, "--test-files=") && (global _ci_test_files = replace(_ci_arg, "--test-files=" => ""; count=1))
end
_ci_selected_list = String[]
if !isempty(_ci_test_files)
    for _ci_file in split(_ci_test_files, ",")
        _ci_name = String(_ci_file)
        _ci_path = joinpath(@__DIR__, _ci_name)
        if occursin(r"^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*$", _ci_name) &&
           !(".." in split(_ci_name, "/")) && endswith(_ci_name, ".jl") &&
           _ci_name != "runtests.jl" && isfile(_ci_path)
            push!(_ci_selected_list, _ci_name)
        else
            @warn "Unknown test file; running the full suite" file=_ci_name
            empty!(_ci_selected_list)
            break
        end
    end
end
if !isempty(_ci_selected_list)
    println("CI: running ", length(_ci_selected_list), " selected test file(s)")
    @testset "Selected PR tests" begin
        for _ci_selected_file in _ci_selected_list
            println("CI selected: ", _ci_selected_file)
            include(joinpath(@__DIR__, _ci_selected_file))
        end
    end
    # Keep the full suite at top level (modules and world age require this).
    # Pkg.test runs this file in a separate process.
    flush(stdout)
    flush(stderr)
    exit(0)
end
include("test_selinv_trace_contracts.jl")
include("test_pedigree_inbred_known_parent.jl")
include("test_ordered_probit_cutpoint_rails.jl")
include("test_ai_reml_em_warmup_posdef.jl")
include("test_issue_404_readme_install.jl")
include("test_issue_405_quickstart_docs.jl")
include("test_issue_406_quickstart_h2_caveat.jl")
include("test_issue_414_heritability_docs.jl")
include("test_issue_417_api_reference_docs.jl")
include("test_issue_418_changelog_claims.jl")
include("test_issue_419_docs_fragment.jl")
include("test_issue_430_laplace_caveat_docs.jl")
include("test_issue_421_sparse_laplace.jl")
include("test_issue_357_henderson_mme_cholesky.jl")
include("test_issue_357_result_payload_reuse.jl")
include("test_issue_413_two_effect_scale_warning.jl")
include("test_issue_413_scale_aware_start.jl")
include("test_issue_429_false_residual_boundary.jl")
include("test_issue_424_nelder_mead_convergence.jl")
include("test_issue_497_sparse_reml_mrode3_boundary.jl")
include("test_issue_426_ace_boundary_optimum.jl")
include("test_issue_416_weak_identifiability_warning.jl")
include("test_issue_416_sibling_fitters_warning.jl")
include("test_issue_407_docs_note.jl")
include("test_issue_412_monotone_ai_reml.jl")
include("test_issue_275_mixedmodels_surface.jl")

# The R-like API, each file in its own module so its helpers stay out of the tests below.
for file in ("test_r_oracle_files", "test_parity_spec", "test_hs_formula", "test_hs_gwas",
             "test_hs_results", "test_hs_route", "test_hs_frontend",
             "test_hs_end_to_end", "test_hs_formula_targets", "test_hs_names",
             "test_hs_ledger_rows", "test_hs_not_a_fit", "test_hs_data_print", "test_hs_names_r")
    sandbox = Module(Symbol(file))
    Core.eval(sandbox, :(include(path) = Base.include($sandbox, path)))
    Core.eval(sandbox, :(using HSquared, Test, LinearAlgebra, SparseArrays, Random, Statistics))
    Base.include(sandbox, joinpath(@__DIR__, file * ".jl"))
end

# dense NRM helper lives in src now: HSquared._numerator_relationship (src/pedigree.jl)

function _csv_strings_for_test(path)
    lines = readlines(path)
    !isempty(lines) || error("empty CSV fixture: $path")
    header = String.(split(lines[1], ","))
    data = Matrix{String}(undef, length(lines) - 1, length(header))
    for (i, line) in enumerate(lines[2:end])
        fields = String.(split(line, ","))
        length(fields) == length(header) ||
            error("CSV fixture row $i in $path has $(length(fields)) fields; expected $(length(header))")
        data[i, :] .= fields
    end
    return header, data
end

function _named_matrix_csv_for_test(path)
    _, data = _csv_strings_for_test(path)
    return vec(data[:, 1]), parse.(Float64, data[:, 2:end])
end

function _metadata_csv_for_test(path)
    _, data = _csv_strings_for_test(path)
    return Dict(data[i, 1] => data[i, 2] for i in axes(data, 1))
end

function _solve_mme_for_test(y, X, Z, Ainv, sigma_a2, sigma_e2)
    yv = Float64.(y)
    Xd = Matrix{Float64}(X)
    Zd = Matrix{Float64}(Z)
    Q = Matrix{Float64}(Ainv)
    n = length(yv)

    Rinv = Matrix{Float64}(I, n, n) / sigma_e2
    Ginv = Q / sigma_a2

    lhs = [
        transpose(Xd) * Rinv * Xd transpose(Xd) * Rinv * Zd
        transpose(Zd) * Rinv * Xd transpose(Zd) * Rinv * Zd + Ginv
    ]
    rhs = [transpose(Xd) * Rinv * yv; transpose(Zd) * Rinv * yv]
    solution = lhs \ rhs

    p = size(Xd, 2)
    return solution[1:p], solution[(p + 1):end]
end

function _mme_inverse_random_block_for_test(X, Z, Ainv, sigma_a2, sigma_e2)
    Xd = Matrix{Float64}(X)
    Zd = Matrix{Float64}(Z)
    Q = Matrix{Float64}(Ainv)
    n = size(Xd, 1)

    Rinv = Matrix{Float64}(I, n, n) / sigma_e2
    Ginv = Q / sigma_a2

    lhs = [
        transpose(Xd) * Rinv * Xd transpose(Xd) * Rinv * Zd
        transpose(Zd) * Rinv * Xd transpose(Zd) * Rinv * Zd + Ginv
    ]
    inverse_lhs = inv(Symmetric(lhs))
    p = size(Xd, 2)
    return inverse_lhs[(p + 1):end, (p + 1):end]
end

# Julia General-registry hygiene (Aqua.jl): deps_compat, stale deps, exports.
# Sister pattern: DRM.jl `test/test_aqua.jl`. A19 — not a covered-flip gate.
include("test_aqua.jl")

@testset "HSquared Phase 0 scaffold" begin
    control = HSControl()
    placeholder_message = sprint(showerror, Phase0NotImplementedError("unwired target"))
    @test occursin("not implemented on this route", placeholder_message)
    @test !occursin("Model fitting is planned but not implemented", placeholder_message)

    @test control.backend isa AutoBackend
    @test control.accelerator == :auto
    @test control.precision === Float64
    @test control.save == :minimal
    @test control.save_fitted == false
    @test control.save_residuals == false
    @test control.save_design == false
    @test control.save_factorization == false
    @test control.disk_cache == false

    @test HSControl(backend = :cpu).backend isa CPUBackend
    @test HSControl(backend = "threads").backend isa ThreadsBackend
    @test HSControl(backend = "cuda", accelerator = "cuda", precision = Float32, save = "tiny").backend isa CUDABackend
    @test HSControl(backend = :amdgpu, accelerator = :amdgpu).backend isa AMDGPUBackend
    @test HSControl(backend = :metal, accelerator = "metal").backend isa MetalBackend
    @test HSControl(backend = "oneapi", accelerator = :oneapi).backend isa OneAPIBackend
    @test HSControl(accelerator = :gpu).accelerator == :gpu

    @test_throws ArgumentError HSControl(backend = :bogus)
    @test_throws ArgumentError HSControl(accelerator = :threads)
    @test_throws ArgumentError HSControl(precision = Float16)
    @test_throws ArgumentError HSControl(save = :everything)

    info = backend_info()
    @test info isa BackendInfo
    @test length(info) == 6
    @test [row.backend for row in info] == [:cpu, :threads, :cuda, :amdgpu, :metal, :oneapi]
    @test [row.accelerator for row in info.rows] == [:none, :none, :cuda, :amdgpu, :metal, :oneapi]
    @test all(row.selectable for row in info)
    @test all(!row.execution_available for row in info)
    @test all(row.status == :planned for row in info)
    @test all(!row.requested for row in info)

    threaded = backend_info(HSControl(backend = :threads))
    @test only(filter(row -> row.backend == :threads, threaded.rows)).requested
    @test !only(filter(row -> row.backend == :cpu, threaded.rows)).requested

    gpu = backend_info(HSControl(accelerator = :gpu))
    @test !only(filter(row -> row.backend == :cpu, gpu.rows)).requested
    @test all(row.requested for row in filter(row -> row.backend in (:cuda, :amdgpu, :metal, :oneapi), gpu.rows))

    metal = backend_info(HSControl(backend = :metal, accelerator = :metal))
    @test only(filter(row -> row.backend == :metal, metal.rows)).requested
    @test_throws ArgumentError backend_info(nothing)

    @test planned_genomic_qtl_terms() == (:genomic, :single_step, :markers, :marker_scan, :qtl_scan)
    @test planned_quantgen_terms() == (
        :permanent,
        :common_env,
        :maternal_genetic,
        :maternal_env,
        :paternal_genetic,
        :paternal_env,
        :cytoplasmic,
        :imprinting,
        :dominance,
        :epistasis,
        :relmat,
        :precision,
        :group,
        :unknown_parent_group,
        :inbreeding,
    )
    @test planned_model_terms() == (
        :genomic,
        :single_step,
        :markers,
        :marker_scan,
        :qtl_scan,
        :permanent,
        :common_env,
        :maternal_genetic,
        :maternal_env,
        :paternal_genetic,
        :paternal_env,
        :cytoplasmic,
        :imprinting,
        :dominance,
        :epistasis,
        :relmat,
        :precision,
        :group,
        :unknown_parent_group,
        :inbreeding,
    )

    grammar = formula_status()
    @test grammar isa FormulaStatus
    # Julia exposes an engine-local diagnostic, not the broader R formula
    # inventory. Equal columns do not imply equal rows or parser behavior.
    @test length(grammar) == 20
    @test [row.term for row in grammar][1] == "animal(1 | id, pedigree = ped)"
    @test grammar[end].term == "animal(trait | id, pedigree = ped, cov = fa(K = 2))"
    @test grammar[1].syntax_status == "parsed"
    @test grammar[1].fitting_status == "experimental"
    # The table says a term fits exactly when hsquared() has a route for it.
    routed = setdiff(union([:animal], keys(HSquared._EFFECT_TARGETS)), [:iid_effects, :metafounder])
    @test Set(HSquared.FITTED_FORMULA_TERMS) == Set(routed)
    @test count(row -> row.syntax_status == "parsed", grammar) == length(routed)
    @test all(row.fitting_status == "not available" for row in grammar if row.syntax_status in ("reserved", "planned"))
    @test "permanent(1 | id)" in [row.term for row in grammar]
    @test "precision(1 | id, Q = Q)" in [row.term for row in grammar]
    @test "genomic(1 | id, Ginv = Ginv)" in [row.term for row in grammar]
    @test any(row.syntax_status == "planned" for row in grammar)
    @test Set(row.syntax_status for row in grammar) == Set(["parsed", "reserved", "planned"])
    @test occursin("experimental", grammar[1].current_behavior)
    @test occursin("R cov = fa() formula syntax remains reserved", grammar[end].current_behavior)
    @test occursin("expert-control route", grammar[end].current_behavior)
    @test !any(occursin("GLLVM", row.term) for row in grammar)

    validation = validation_status()
    @test validation isa ValidationStatus
    @test length(validation) == 57
    # A18: Documenter status table must stay generated from validation_status().
    status_page = read(joinpath(@__DIR__, "..", "docs", "src", "validation-status.md"), String)
    @test occursin("BEGIN GENERATED validation-status-table", status_page)
    @test occursin("END GENERATED validation-status-table", status_page)
    @test all(occursin("`$(row.id)`", status_page) for row in validation)
    # A25 Grace: id-only checks miss prose drift (Rose F3 — C8 cite present in
    # validation_status() but absent from the generated page). Mirror the writer
    # cell escape and require each claim_boundary on the page.
    _status_page_cell(s) = begin
        t = replace(string(s), "|" => "\\|", "\n" => " ")
        replace(t, r"\s+" => " ")
    end
    @test all(occursin(_status_page_cell(row.claim_boundary), status_page) for row in validation)
    @test "V3-NEFFECT-REML" in [row.id for row in validation]
    @test "V2-APY" in [row.id for row in validation]
    @test "V3-NEFFECT-SPARSE" in [row.id for row in validation]
    @test "V3-NEFFECT-MATFREE-FIT" in [row.id for row in validation]
    @test "V4-DIRECT-MATERNAL" in [row.id for row in validation]
    # The S5 tail-scale gate and the G10 S3 dossier both cite V1-MATFREE-REML; the row must
    # exist for that evidence to be auditable, and must stay `partial` until S6/S4/S7 close.
    matfree = only(r for r in validation if r.id == "V1-MATFREE-REML")
    @test matfree.status == "partial"
    @test occursin("25,000", matfree.evidence)
    @test occursin("public_covered_count", matfree.claim_boundary)
    @test validation[begin].id == "V0-LOAD"
    @test validation[end].id == "V6-GGLLVM-LAPLACE"
    @test "V4-EVOLVE" in [row.id for row in validation]
    @test "V6-GGLLVM-DESC" in [row.id for row in validation]
    @test "V6-GGLLVM-MARGINAL" in [row.id for row in validation]
    @test "V6-GGLLVM-LAPLACE" in [row.id for row in validation]
    gllvm_row = only(row for row in validation if row.id == "V6-GGLLVM-LAPLACE")
    @test occursin("fixed-and-genetic-effect integrated Laplace", gllvm_row.evidence)
    @test occursin("not ordinary non-Gaussian ML or REML", gllvm_row.claim_boundary)
    @test occursin("Gaussian reduction", gllvm_row.claim_boundary)
    @test "V5-MARKER-THRESHOLD" in [row.id for row in validation]
    @test "V3-RR-REML" in [row.id for row in validation]
    @test "V1-METAFOUNDER" in [row.id for row in validation]
    @test "V1-PCG" in [row.id for row in validation]
    # Deferred-ledger close-out (C10/I1/H1): three new partial rows.
    c10_row = only(row for row in validation if row.id == "C10-LRT")
    @test c10_row.status == "partial"
    @test occursin("nested_lrt", c10_row.evidence)
    @test occursin("chi-bar", c10_row.evidence)
    @test occursin("Self & Liang", c10_row.evidence)
    @test occursin("Asymptotic-theory helper", c10_row.claim_boundary)
    sire_row = only(row for row in validation if row.id == "V1-SIRE-FIT")
    @test sire_row.status == "partial"
    @test occursin("self-consistency", sire_row.evidence)
    @test occursin("sire", sire_row.evidence)
    @test occursin("external", sire_row.claim_boundary)
    @test occursin("sire-model", sire_row.claim_boundary)
    nbinom_row = only(row for row in validation if row.id == "V6-NBINOM")
    @test nbinom_row.status == "partial"
    @test occursin("NB2", nbinom_row.evidence)
    @test occursin("Poisson limit", nbinom_row.evidence)
    @test occursin("reported-not-gated", lowercase(nbinom_row.evidence)) ||
          occursin("REPORTED-NOT-GATED", nbinom_row.evidence)
    @test occursin("not a covered claim", nbinom_row.claim_boundary)
    legacy_v6_ids = ("V6-NBINOM", "V6-BETABINOMIAL", "V6-PROBIT", "V6-ORDINAL", "V6-GAMMA")
    @test all(
        occursin(
            "outside the 0.9 three-field delivery",
            only(row for row in validation if row.id == id).claim_boundary,
        ) for id in legacy_v6_ids
    )
    @test all(
        occursin(
            "not conventional profiled-fixed-effect Laplace-ML, REML, or AI-REML",
            only(row for row in validation if row.id == id).claim_boundary,
        ) for id in legacy_v6_ids
    )
    @test all(
        occursin("exact REML applies to its Gaussian reduction", only(row for row in validation if row.id == id).claim_boundary) &&
        occursin("joint observed-curvature Hessian", only(row for row in validation if row.id == id).claim_boundary)
        for id in legacy_v6_ids
    )
    # H2: beta-binomial overdispersed-logit family row.
    betabin_row = only(row for row in validation if row.id == "V6-BETABINOMIAL")
    @test betabin_row.status == "partial"
    @test occursin("BetaBinomialResponse", betabin_row.evidence)
    @test occursin("Fisher", betabin_row.evidence)
    @test occursin("BinomialResponse", betabin_row.evidence)   # the ρ→0 trusted-path anchor
    @test occursin("not a covered claim", betabin_row.claim_boundary) ||
          occursin("nor a covered claim", betabin_row.claim_boundary)
    # H3: probit / threshold (liability-scale) family row.
    probit_row = only(row for row in validation if row.id == "V6-PROBIT")
    @test probit_row.status == "partial"
    @test occursin("BernoulliProbitResponse", probit_row.evidence)
    @test occursin("probit", probit_row.evidence)
    @test occursin("LAPLACE ONLY", probit_row.evidence) || occursin("Laplace", probit_row.evidence)
    @test occursin("not a covered claim", probit_row.claim_boundary) ||
          occursin("nor a covered claim", probit_row.claim_boundary)
    # T1: ordered-categorical probit (ordinal threshold) family row.
    ordinal_row = only(row for row in validation if row.id == "V6-ORDINAL")
    @test ordinal_row.status == "covered"
    @test occursin("OrderedProbitResponse", ordinal_row.evidence)
    @test occursin("REDUCTION to", ordinal_row.evidence)
    @test occursin("public default", ordinal_row.claim_boundary)
    @test !occursin("ML-vs-REML", ordinal_row.evidence)
    # T-Gamma: Gamma (log-link) family row.
    gamma_row = only(row for row in validation if row.id == "V6-GAMMA")
    @test gamma_row.status == "covered"
    @test occursin("GammaResponse", gamma_row.evidence)
    @test occursin("EXPONENTIAL", gamma_row.evidence)
    @test !occursin("REML leg", gamma_row.evidence)
    @test occursin("public default", gamma_row.claim_boundary)
    @test Set(row.status for row in validation) == Set(["covered", "covered_external", "partial", "planned"])
    @test "V1-AINV-MRODE9" in [row.id for row in validation]
    mrode9_row = only(row for row in validation if row.id == "V1-AINV-MRODE9")
    @test mrode9_row.status == "covered_external"
    @test occursin("nadiv::Mrode9", mrode9_row.evidence)
    @test occursin("Pedigree inverse agreement only", mrode9_row.claim_boundary)
    mme_row = only(row for row in validation if row.id == "V1-MME")
    @test mme_row.status == "partial"
    @test occursin("ca8bce1", mme_row.evidence)
    @test occursin("Mrode9-shaped supplied-variance fixture", mme_row.evidence)
    @test occursin("Mrode Example 3.1", mme_row.evidence)
    @test occursin("not variance-component estimation", mme_row.claim_boundary)
    @test occursin("JWAS 2.3.6", mme_row.evidence)
    @test occursin("agreement only", mme_row.claim_boundary)
    lik_row = only(row for row in validation if row.id == "V1-LIK")
    @test occursin("Mrode9-shaped supplied-variance fixture", lik_row.evidence)
    sparse_reml_row = only(row for row in validation if row.id == "V1-SPARSE-REML")
    @test occursin("Mrode9-shaped supplied-variance fixture", sparse_reml_row.evidence)
    sparse_reml_opt_row = only(row for row in validation if row.id == "V1-SPARSE-REML-OPT")
    @test sparse_reml_opt_row.status == "partial"
    @test occursin("fit_sparse_reml", sparse_reml_opt_row.evidence)
    @test occursin("not AI-REML", sparse_reml_opt_row.claim_boundary)
    fitted_mrode_row = only(row for row in validation if row.id == "V1-MRODE-FIT")
    @test fitted_mrode_row.status == "covered_external"
    @test occursin("validated via the R-lane bridge", fitted_mrode_row.claim_boundary)
    comparators_row = only(row for row in validation if row.id == "V1-COMPARATORS")
    @test comparators_row.status == "covered_external"
    @test occursin("sommer", comparators_row.evidence)
    aireml_row = only(row for row in validation if row.id == "V1-AI-REML")
    @test aireml_row.status == "covered"
    @test occursin("gryphon", aireml_row.evidence)
    @test !occursin("250-animal", aireml_row.evidence)
    gblup_row = only(row for row in validation if row.id == "V2-GBLUP")
    @test gblup_row.status == "partial"
    @test occursin("genomic_gblup_snpblup_target", gblup_row.evidence)
    @test occursin("hsquared PR #84", gblup_row.evidence)
    @test occursin("Julia-native/R-consumed comparator target only", gblup_row.claim_boundary)
    @test occursin("external AGHmatrix/sommer/BLUPF90/JWAS same-estimand comparator parity", gblup_row.missing)
    snpblup_row = only(row for row in validation if row.id == "V2-SNPBLUP")
    @test snpblup_row.status == "partial"
    @test occursin("serialized #49 target fixture", snpblup_row.evidence)
    @test occursin("hsquared PR #84", snpblup_row.evidence)
    @test occursin("Julia-native/R-consumed comparator target", snpblup_row.claim_boundary)
    @test occursin("comparator parity against the serialized target", snpblup_row.missing)
    ss_row = only(row for row in validation if row.id == "V2-SSHINV")
    @test ss_row.status == "covered"
    @test occursin("NO-ANCHOR", ss_row.evidence)
    @test occursin("0b03d67e", ss_row.evidence)
    @test occursin("8e6e038b", ss_row.evidence) || occursin("0533e9da", ss_row.evidence)
    @test occursin("e6d0573d", ss_row.evidence) || occursin("recovery-substitution", ss_row.evidence)
    @test occursin("e9676014", ss_row.evidence) || occursin("reported, not claim-gated", ss_row.evidence)
    @test occursin("2ca6cdaf", ss_row.evidence)
    @test occursin("82c0b4f5", ss_row.evidence) || occursin("RATIFIED", ss_row.evidence)
    @test occursin("reported, not claim-gated", ss_row.claim_boundary)
    @test occursin("NO-ANCHOR", ss_row.claim_boundary)
    @test occursin("opt-in partial", ss_row.claim_boundary)
    @test occursin("public_covered_count` stays 7", ss_row.claim_boundary)
    @test occursin("0.8.0", ss_row.claim_boundary)

    # Gate B candidate: public wording must retain the explicit genomic target
    # and must not call a non-Gaussian Laplace objective REML.
    index_page = read(joinpath(@__DIR__, "..", "docs", "src", "index.md"), String)
    grammar_page = read(joinpath(@__DIR__, "..", "docs", "src", "model-spec-grammar.md"), String)
    bridge_page = read(joinpath(@__DIR__, "..", "docs", "design", "12-bridge-compatibility.md"), String)
    gllvm_source = read(joinpath(@__DIR__, "..", "src", "genetic_gllvm.jl"), String)
    @test occursin("the explicit", index_page)
    @test occursin("`target = \"genomic\"`", index_page)
    @test !occursin("genomic GREML default-route", index_page)
    @test !occursin("default-routed and covered", status_page)
    @test !occursin("default-routed and covered", grammar_page)
    @test !occursin("R-public default route", bridge_page)
    gllvm_source_normalized = replace(gllvm_source, "\r\n" => "\n")
    @test occursin("fixed-and-genetic-effect integrated objective", gllvm_source_normalized)
    @test occursin("not ordinary non-Gaussian ML", gllvm_source_normalized)
    @test !occursin("structured non-Gaussian REML recovery", gllvm_source)
    @test !occursin("at the REML optimum", gllvm_source)

    # FA/SS engine coverage must remain separate from R-public coverage in
    # both status ledgers; this locks claim boundaries without changing rows.
    capability_page = read(joinpath(@__DIR__, "..", "docs", "design", "capability-status.md"), String)
    debt_page = read(joinpath(@__DIR__, "..", "docs", "design", "validation-debt-register.md"), String)
    capability_lines = split(capability_page, '\n')
    capability_intro = join(capability_lines[1:min(length(capability_lines), 25)], "\n")
    @test occursin("public_covered_count", capability_intro)
    @test occursin("**7**", capability_intro)
    @test occursin("V4-FA", capability_page)
    @test occursin("V2-SSHINV", capability_page)
    @test occursin("not R-public", capability_page)
    @test occursin("V4-FA", debt_page)
    @test occursin("V2-SSHINV", debt_page)
    @test occursin("bounded R FA expert-control route is experimental/partial", debt_page)
    @test occursin("R `single_step()` stays opt-in partial", debt_page)
    @test !occursin("Fitted non-Gaussian (Laplace/VA REML)", capability_page)
    @test !occursin("Fitted non-Gaussian (Laplace/VA REML)", debt_page)
    @test !occursin("REML-style", capability_page)

    mv_row = only(row for row in validation if row.id == "V4-MULTIVARIATE")
    @test mv_row.phase == "Phase 4"
    @test mv_row.status == "partial"
    @test occursin("multivariate_mme", mv_row.evidence)
    @test occursin("missing-trait records", mv_row.evidence)
    @test occursin("variance_components", mv_row.evidence)
    @test occursin("breeding_values", mv_row.evidence)
    @test occursin("does not estimate G0/R0", mv_row.claim_boundary)
    @test occursin("bridge payload change", mv_row.claim_boundary)
    mvreml_row = only(row for row in validation if row.id == "V4-MV-REML")
    @test mvreml_row.phase == "Phase 4"
    @test mvreml_row.status == "covered"
    @test occursin("pre-declared", mvreml_row.evidence)
    @test occursin("48-seed cold-start", mvreml_row.evidence)
    @test occursin("opt-in", mvreml_row.claim_boundary)
    @test occursin("deep-inbreeding", mvreml_row.claim_boundary)
    @test occursin("fit_multivariate_reml", mvreml_row.evidence)
    @test occursin("heritability", mvreml_row.evidence)
    @test occursin("comparator protocol", mvreml_row.evidence)
    @test occursin("external `sommer` 4.4.5", mvreml_row.evidence)
    @test occursin("nadiv::makeA", mvreml_row.evidence)
    @test occursin("genetic_correlation_interval", mvreml_row.evidence)   # C2 (delta CI, partial)
    @test occursin("max |dG0| = 7.529e-05", mvreml_row.evidence)
    @test occursin("loglik is not compared", mvreml_row.evidence)
    @test occursin("Mrode Example 5.1", mvreml_row.evidence)
    @test occursin("hsquared `6a1065e`", mvreml_row.evidence)
    @test occursin("supplied-covariance BLUP/MME anchor", mvreml_row.evidence)
    @test occursin("MCMCglmm", mvreml_row.evidence)
    @test occursin("hsquared `dbf97a7`", mvreml_row.evidence)
    @test occursin("agreement evidence only", mvreml_row.evidence)
    @test occursin("tested preflight", mvreml_row.evidence)
    @test occursin("no header/comment records", mvreml_row.evidence)
    @test occursin("converged in 7 rounds to the same multivariate REML optimum", mvreml_row.evidence)
    @test occursin("explicit `--seeds`", mvreml_row.evidence)
    @test occursin("calibration protocol", mvreml_row.evidence)
    @test occursin("did not pass", mvreml_row.evidence)
    @test occursin("6/10 passed", mvreml_row.evidence)
    @test occursin("failure-mode triage", mvreml_row.evidence)
    @test occursin("3 G-only failures", mvreml_row.evidence)
    @test occursin("100-rep cold-start known-truth study", mvreml_row.evidence)
    @test occursin("100/100 converged", mvreml_row.evidence)
    @test occursin("all 9 reported targets", mvreml_row.evidence)
    @test occursin("EBV accuracy was 0.790/0.742", mvreml_row.evidence)
    @test occursin("result_payload", mvreml_row.claim_boundary)
    @test occursin("comparator protocol", mvreml_row.claim_boundary)
    @test occursin("one reproduced external `sommer` 4.4.5 same-estimand comparator leg", mvreml_row.claim_boundary)
    @test occursin("Mrode Example 5.1 supplied-covariance BLUP/MME anchor", mvreml_row.claim_boundary)
    @test occursin("Bayesian `MCMCglmm` agreement evidence", mvreml_row.claim_boundary)
    @test occursin("tested BLUPF90 preflight harness", mvreml_row.claim_boundary)
    @test occursin("cross-checked by TWO independent same-estimand REML comparators", mvreml_row.claim_boundary)
    @test occursin("not coverage-calibrated", mvreml_row.claim_boundary)
    @test occursin("did not pass", mvreml_row.claim_boundary)
    @test occursin("R-lane cold-start recovery studies", mvreml_row.claim_boundary)
    @test occursin("second independent same-estimand REML comparator is now SATISFIED", mvreml_row.missing)
    @test occursin("MCMCglmm`/JWAS Bayesian agreement only", mvreml_row.missing)
    @test occursin("promotion of the full-unstructured `sommer` leg to a skip-guarded in-suite test", mvreml_row.missing)
    @test !occursin("published Mrode multi-trait estimate", mvreml_row.missing)
    # #47 closeout: covariance SEs + LRT are now provided (no longer "missing")
    @test occursin("multivariate_covariance_standard_errors", mvreml_row.evidence)
    @test occursin("covariance_structure_lrt", mvreml_row.evidence)
    @test !occursin("likelihood-ratio tests for the covariances", mvreml_row.missing)
    fa_row = only(row for row in validation if row.id == "V4-FA")
    @test fa_row.phase == "Phase 4B"
    @test fa_row.status == "covered"
    @test occursin("factor_analytic_covariance", fa_row.evidence)
    @test occursin("sign-canonicalization", fa_row.evidence)
    @test occursin("genetic_loadings", fa_row.evidence)
    @test occursin("rotation-identifiability decision", fa_row.evidence)
    @test occursin("explicit `--seeds`", fa_row.evidence)
    @test occursin("calibration protocol", fa_row.evidence)
    @test occursin("did not pass", fa_row.evidence)
    @test occursin("8/10", fa_row.evidence)
    @test occursin("9/10", fa_row.evidence)
    @test occursin("failure-mode triage", fa_row.evidence)
    @test occursin("R-only failure", fa_row.evidence)
    @test occursin("structured-metadata accessors", fa_row.claim_boundary)
    @test occursin("R-facing `cov=fa` syntax", fa_row.claim_boundary)
    @test occursin("not rotation-identified", fa_row.claim_boundary)
    # design-55: textbook no-anchor is on evidence (claim_boundary left
    # unchanged so the generated docs/src page stays in sync under the g5 lease)
    @test occursin("NO-ANCHOR DISCLOSURE", fa_row.evidence)
    @test occursin("no Mrode factor-analytic pin table", fa_row.evidence)
    @test occursin("55-v08-fa-no-anchor-disclosure", fa_row.evidence)
    @test fa_row.status == "covered"
    @test occursin("d8148a3a", fa_row.evidence) || occursin("ok_recovery", fa_row.evidence)
    @test occursin("d3e9ca09", fa_row.evidence) || occursin("recovery-substitution", fa_row.evidence)
    @test occursin("2ca6cdaf", fa_row.evidence) ||
          occursin("2026-09-03-v08-fa-darwin-sign", fa_row.evidence)
    @test occursin("54-fa-grammar-freeze", fa_row.evidence) || occursin("RATIFIED", fa_row.evidence)
    # #47 closeout: the boundary-aware LRT applies to structured fits; structured
    # SEs stay honestly absent (rotation-nonidentified loadings)
    @test occursin("covariance_structure_lrt", fa_row.evidence)
    @test occursin("rotation-nonidentified", fa_row.missing)
    @test !occursin("covariance SEs or LRTs", fa_row.missing)
    @test occursin("standard errors for the rotation-nonidentified structured loadings", fa_row.missing)
    # #42 scoped: the diagonal/unstructured bridge payload row
    bridge_row = only(row for row in validation if row.id == "V4-BRIDGE")
    @test bridge_row.phase == "Phase 4"
    @test bridge_row.status == "partial"
    @test occursin("multivariate_result_payload", bridge_row.evidence)
    @test occursin("rotation-nonidentified", bridge_row.evidence)
    @test occursin("structured_covariance_parity", bridge_row.evidence)
    @test occursin("external comparator parity", bridge_row.missing)
    @test occursin("structured-payload", bridge_row.missing)   # lowrank/fa now bridged via structured_genetic_payload
    fixed_marker_row = only(row for row in validation if row.id == "V5-MARKER-FIXED")
    @test fixed_marker_row.phase == "Phase 5"
    @test fixed_marker_row.status == "partial"
    @test occursin("single_marker_scan", fixed_marker_row.evidence)
    @test occursin("marker_scan_table", fixed_marker_row.evidence)
    @test occursin("marker_effects", fixed_marker_row.evidence)
    @test occursin("marker_variance_explained", fixed_marker_row.evidence)
    @test occursin("marker_manhattan_data", fixed_marker_row.evidence)
    @test occursin("marker_region_data", fixed_marker_row.evidence)
    @test occursin("marker_significance_summary", fixed_marker_row.evidence)
    @test occursin("marker_qq_data", fixed_marker_row.evidence)
    @test occursin("marker_genomic_inflation", fixed_marker_row.evidence)
    @test occursin("HSMarkerMapSpec", fixed_marker_row.evidence)
    @test occursin("marker-effect summary", fixed_marker_row.evidence)
    @test occursin("scan-table order", fixed_marker_row.evidence)
    @test occursin("marker-variance summary", fixed_marker_row.evidence)
    @test occursin("marker-significance summary", fixed_marker_row.evidence)
    @test occursin("phase5_marker_scan_recovery.jl", fixed_marker_row.evidence)
    @test occursin("seed 20260614", fixed_marker_row.evidence)
    @test occursin("effect relative errors", fixed_marker_row.evidence)
    @test occursin("17/14", fixed_marker_row.evidence)
    @test occursin("marker_scan()", fixed_marker_row.missing)
    @test occursin("Fixed-effect Gaussian screening utility with row-aligned scan-table", fixed_marker_row.claim_boundary)
    @test occursin("regional marker-window data", fixed_marker_row.claim_boundary)
    @test occursin("nominal returned-marker-set significance summary", fixed_marker_row.claim_boundary)
    @test occursin("no calibrated/correlated-marker genome-wide threshold claim", fixed_marker_row.claim_boundary)
    @test occursin("gwas_table(), qtl_table(), and eqtl_table() wrappers only", fixed_marker_row.claim_boundary)
    @test occursin("no p-value calibration claim", fixed_marker_row.claim_boundary)
    @test occursin("no calibrated PVE", fixed_marker_row.claim_boundary)
    @test occursin("no bridge payload change", fixed_marker_row.claim_boundary)
    mixed_marker_row = only(row for row in validation if row.id == "V5-MARKER-MIXED")
    @test mixed_marker_row.phase == "Phase 5"
    @test mixed_marker_row.status == "partial"
    @test occursin("mixed_model_marker_scan", mixed_marker_row.evidence)
    @test occursin("independent GLS", mixed_marker_row.evidence)
    @test occursin("marker-scan-table, marker-effect, and marker-variance summaries", mixed_marker_row.evidence)
    @test occursin("phase5_marker_scan_recovery.jl", mixed_marker_row.evidence)
    @test occursin("half-sib simulated random-effect design", mixed_marker_row.evidence)
    @test occursin("single_marker_scan", mixed_marker_row.evidence)
    @test occursin("marker_scan_result_payload", mixed_marker_row.evidence)
    @test occursin("marker_scan_parity", mixed_marker_row.evidence)
    @test occursin("hsquared PR #82", mixed_marker_row.evidence)
    @test occursin("gwas_table(scan)", mixed_marker_row.evidence)
    @test occursin("post-fit explicit-argument reduction", mixed_marker_row.evidence)
    @test occursin("map-annotated GWAS/QTL/eQTL table activation", mixed_marker_row.missing)
    @test occursin("post-fit bridge payload/fixture only", mixed_marker_row.claim_boundary)
    @test occursin("R scan-result table views are thin views", mixed_marker_row.claim_boundary)
    @test occursin("no p-value calibration", mixed_marker_row.claim_boundary)
    @test occursin("no calibrated PVE", mixed_marker_row.claim_boundary)
    @test occursin("no R formula activation", mixed_marker_row.claim_boundary)
    loco_marker_row = only(row for row in validation if row.id == "V5-MARKER-LOCO")
    @test loco_marker_row.phase == "Phase 5"
    @test loco_marker_row.status == "partial"
    @test occursin("loco_relationship_precisions", loco_marker_row.evidence)
    @test occursin("leave-one-group-out VanRaden", loco_marker_row.evidence)
    @test occursin("loco_mixed_model_marker_scan", loco_marker_row.evidence)
    @test occursin("separate `mixed_model_marker_scan` calls", loco_marker_row.evidence)
    @test occursin("marker-scan-table, marker-effect, and marker-variance summaries", loco_marker_row.evidence)
    @test occursin("phase5_marker_scan_recovery.jl", loco_marker_row.evidence)
    @test occursin("constructed VanRaden-plus-ridge LOCO precisions", loco_marker_row.evidence)
    @test occursin("LOCO defaults", loco_marker_row.missing)
    @test occursin("Dense validation-scale LOCO construction and supplied-matrix selection helpers only", loco_marker_row.claim_boundary)
    @test occursin("no calibrated PVE", loco_marker_row.claim_boundary)
    @test occursin("no bridge payload change", loco_marker_row.claim_boundary)
    threshold_row = only(row for row in validation if row.id == "V5-MARKER-THRESHOLD")
    @test threshold_row.phase == "Phase 5"
    @test threshold_row.status == "covered"   # scoped covered (doc-16 substitutable gate, 2026-06-30)
    @test occursin("fixed-marker-panel type-I smoke", threshold_row.evidence)
    @test occursin("machine-readable TSV evidence", threshold_row.evidence)
    @test occursin("0.015/0.065/0.050", threshold_row.evidence)
    @test occursin("threshold-vs-Bonferroni was mixed", threshold_row.evidence)
    @test occursin("coverage calibration", threshold_row.missing)
    @test occursin("STANDING DEBT", threshold_row.missing)        # covered does not retire owed work
    @test occursin("SCOPED", threshold_row.claim_boundary)        # scoped covered claim
    @test occursin("per-dataset add-one permutation rule", threshold_row.claim_boundary)
    @test occursin("FIXED-EFFECT/intercept-only single-marker scan", threshold_row.claim_boundary)
    @test occursin("type-I-CONTROL", threshold_row.claim_boundary)
    @test occursin("broader-LD/covariate-adjusted calibration", threshold_row.claim_boundary)
    @test occursin("NOT the public default", threshold_row.claim_boundary)
    @test occursin("R-public covered count stays 7", threshold_row.claim_boundary)
    @test !occursin("FITTING = 1", threshold_row.claim_boundary)
    marker_recovery_script = normpath(joinpath(@__DIR__, "..", "sim", "phase5_marker_scan_recovery.jl"))
    @test isfile(marker_recovery_script)
    marker_recovery_source = read(marker_recovery_script, String)
    @test occursin("single_marker_scan", marker_recovery_source)
    @test occursin("mixed_model_marker_scan", marker_recovery_source)
    @test occursin("loco_mixed_model_marker_scan", marker_recovery_source)
    @test occursin("unknown arguments", marker_recovery_source)
    @test occursin("not calibrated genome-wide thresholds", marker_recovery_source)
    # #44 blocker-first: Phase-6 non-Gaussian Laplace+VA now has a citable
    # validation_status() row (already in capability-status + validation-debt)
    v6_row = only(row for row in validation if row.id == "V6-LAPLACE")
    @test v6_row.phase == "Phase 6"
    @test v6_row.status == "partial"
    @test occursin("sparse_reml_loglik", v6_row.evidence)
    @test occursin("fit_laplace_reml", v6_row.evidence)
    @test occursin("NonGaussianFit", v6_row.evidence)
    # #44: MarginalMethod dispatch + nongaussian_result_payload now exist, so they
    # moved from `missing` into `evidence`.
    @test occursin("MarginalMethod", v6_row.evidence)
    @test occursin("nongaussian_result_payload", v6_row.evidence)
    @test occursin("GLLVM.jl/gllvmTMB", v6_row.missing)
    @test occursin("not the public default", v6_row.claim_boundary)
    @test all(!isempty(row.evidence) for row in validation)
    @test all(!isempty(row.missing) for row in validation)

    for (name, fn) in (
        (:genomic, genomic),
        (:single_step, single_step),
        (:markers, markers),
        (:marker_scan, marker_scan),
        (:qtl_scan, qtl_scan),
        (:permanent, permanent),
        (:common_env, common_env),
        (:maternal_genetic, maternal_genetic),
        (:maternal_env, maternal_env),
        (:paternal_genetic, paternal_genetic),
        (:paternal_env, paternal_env),
        (:cytoplasmic, cytoplasmic),
        (:imprinting, imprinting),
        (:dominance, dominance),
        (:epistasis, epistasis),
        (:relmat, relmat),
        (:precision, HSquared.precision),
    )
        err = try
            fn(nothing)
            nothing
        catch caught
            caught
        end

        @test err isa ArgumentError
        if name in HSquared.FITTED_FORMULA_TERMS
            @test occursin("Use it inside a formula", sprint(showerror, err))
        else
            @test occursin("`$(name)()` is a reserved formula term", sprint(showerror, err))
            @test occursin("formula-term route is not implemented", sprint(showerror, err))
        end
        @test !occursin("no genomic prediction", sprint(showerror, err))
    end

    @test_throws HSquaredError hsquared(nothing)
    @test_throws Phase0NotImplementedError fit_animal_model(nothing)
end

include(joinpath(@__DIR__, "..", "sim", "summarize_recovery_calibration.jl"))

@testset "Recovery calibration log summarizer" begin
    root = normpath(joinpath(@__DIR__, ".."))
    log_paths = [
        joinpath(root, "docs", "dev-log", "recovery-checkpoints", "2026-06-14-multivariate-recovery-calibration-unstructured.log"),
        joinpath(root, "docs", "dev-log", "recovery-checkpoints", "2026-06-14-multivariate-recovery-calibration-structured.log"),
    ]
    rows = RecoveryCalibrationSummary.parse_recovery_logs(log_paths)
    summaries = RecoveryCalibrationSummary.case_summaries(rows)
    failure_counts = RecoveryCalibrationSummary.failure_mode_counts(rows)

    @test length(rows) == 30
    @test summaries["unstructured"].seeds == 10
    @test summaries["unstructured"].converged == 10
    @test summaries["unstructured"].passed == 6
    @test summaries["factor_analytic"].passed == 8
    @test summaries["lowrank"].passed == 9
    @test summaries["unstructured"].max_g ≈ 0.478375
    @test summaries["factor_analytic"].max_r ≈ 0.252226
    @test summaries["lowrank"].max_r ≈ 0.262608
    @test failure_counts["unstructured"].g_only == 3
    @test failure_counts["unstructured"].r_only == 0
    @test failure_counts["unstructured"].both == 1
    @test failure_counts["factor_analytic"].g_only == 1
    @test failure_counts["factor_analytic"].both == 1
    @test failure_counts["lowrank"].r_only == 1
    @test all(row.reported_fail == 0 for row in values(failure_counts))

    summary = RecoveryCalibrationSummary.markdown_summary(rows)
    @test occursin("| unstructured | 10 | 10 | 6 | 0.600000 |", summary)
    @test occursin("| unstructured | 4 | 3 | 0 | 1 | 0 |", summary)
    @test occursin("| lowrank | 1 | 0 | 1 | 0 | 0 |", summary)
    @test occursin("20260625 (G; G=0.478375, R=0.105180)", summary)
    @test occursin("20260619 (R; G=0.422179, R=0.262608)", summary)
end

include(joinpath(@__DIR__, "..", "sim", "summarize_validation_debt.jl"))

@testset "Validation-debt burn-down tracker (I9)" begin
    vs = validation_status()
    nrows = length(vs)
    counts = ValidationDebtTracker.status_counts(vs)
    @test [first(p) for p in counts] == ["covered", "covered_external", "partial", "planned"]
    @test sum(last, counts) == nrows                              # buckets partition the table
    debts = ValidationDebtTracker.open_debts(vs)
    @test all(d -> d.status != "covered", debts)
    cov_ids = [r.id for r in vs if r.status == "covered"]
    ce_ids = [r.id for r in vs if r.status == "covered_external"]
    @test length(debts) == nrows - length(cov_ids)               # every non-covered row
    @test all(id -> !any(d -> d.id == id, debts), cov_ids)       # covered rows excluded
    @test !isempty(ce_ids) && all(id -> any(d -> d.id == id, debts), ce_ids)  # covered_external kept
    psc = ValidationDebtTracker.phase_status_counts(vs)
    @test sum(sum(values(d)) for d in values(psc)) == nrows      # phases partition the table
    md = ValidationDebtTracker.markdown_summary(vs)
    @test occursin("# Validation-Debt Burn-Down", md)
    @test occursin("| **total** | $nrows |", md)
    @test occursin("## Open debts", md)
    @test occursin("(covered_external", md)
end

@testset "nested_lrt helper + chi-bar boundary (C10)" begin
    sf = HSquared._chisq_sf
    # 1. interior reduction == plain χ² tail (covariance_structure_lrt's unchanged path)
    r0 = nested_lrt(-100.0, -97.0; df = 2, boundary_df = 0)       # statistic = 6
    @test r0.statistic ≈ 6.0
    @test r0.pvalue ≈ sf(6.0, 2)
    @test r0.mixture == :chisq && r0.boundary == false
    # 2. single-boundary 50:50 mixture: textbook s = 2.706 (χ²_1 90th pct) -> p ≈ 0.05 vs naive 0.10
    s = 2.706
    r1 = nested_lrt(0.0, s / 2; df = 1, boundary_df = 1)
    @test r1.mixture == :chibar_5050 && r1.boundary == true
    @test r1.pvalue ≈ 0.5 * sf(s, 1) atol = 1e-9                  # df-1 = 0 tail is 0
    @test r1.pvalue < sf(s, 1)                                    # anti-conservative vs naive
    @test isapprox(r1.pvalue, 0.05; atol = 2e-3)                  # Stram-Lee halving
    # 3. df >= 2 boundary -> flagged-conservative naive χ² (no false mixture)
    r2 = nested_lrt(0.0, 3.0; df = 2, boundary_df = 2)
    @test r2.mixture == :chisq_conservative && r2.pvalue ≈ sf(6.0, 2)
    # 4. range + monotonicity
    @test 0 <= r0.pvalue <= 1 && 0 <= r1.pvalue <= 1
    @test nested_lrt(0.0, 5.0; df = 1, boundary_df = 1).pvalue <
          nested_lrt(0.0, 1.0; df = 1, boundary_df = 1).pvalue
    # 5. guards + negative statistic
    @test_throws ArgumentError nested_lrt(0.0, 1.0; df = 0)
    @test_throws ArgumentError nested_lrt(0.0, 1.0; df = 1, boundary_df = 2)
    @test_throws ArgumentError nested_lrt(0.0, 1.0; df = 2, boundary_df = -1)
    rneg = nested_lrt(0.0, -1.0; df = 1)                          # full < constrained
    @test rneg.statistic < 0 && rneg.pvalue == 1.0 && occursin("negative statistic", rneg.note)
end

@testset "Phase 6 negative-binomial (NB2, log link) family (H1)" begin
    f = HSquared.NegativeBinomialResponse(2.0)
    # kernel oracle: score = dℓ/dη, weight = -d²ℓ/dη² vs central finite differences
    for (yv, e) in [(3.0, 0.2), (0.0, -0.5), (7.0, 0.8)]
        ll(x) = HSquared._fam_loglik(f, yv, x)
        @test HSquared._fam_score(f, yv, e) ≈ (ll(e + 1e-6) - ll(e - 1e-6)) / 2e-6 rtol = 1e-4
        @test HSquared._fam_weight(f, yv, e) ≈ -(ll(e + 1e-4) - 2ll(e) + ll(e - 1e-4)) / 1e-8 rtol = 1e-3
    end
    # Poisson limit (θ→∞) pins the θ-dependent loggamma normalizer an η-only FD cannot catch
    @test HSquared._fam_loglik(HSquared.NegativeBinomialResponse(1e8), 3.0, 0.2) ≈
          HSquared._fam_loglik(HSquared.PoissonResponse(), 3.0, 0.2) atol = 1e-3
    # geometric closed form at θ = 1
    let yv = 4.0, e = 0.2, mu = exp(0.2)
        @test HSquared._fam_loglik(HSquared.NegativeBinomialResponse(1.0), yv, e) ≈
              yv * e - (yv + 1) * log(1 + mu) atol = 1e-9
    end
    # constructor + count + fitter guards
    @test_throws ArgumentError HSquared.NegativeBinomialResponse(0.0)
    @test_throws ArgumentError HSquared.NegativeBinomialResponse(-1.0)
    ped = normalize_pedigree([1, 2, 3, 4, 5, 6], [0, 0, 1, 1, 3, 3], [0, 0, 2, 2, 4, 4])
    Ai = Matrix(pedigree_inverse(ped))
    na = 6; reps = 4; n = na * reps
    Zt = zeros(n, na)
    for i in 1:n
        Zt[i, ((i - 1) ÷ reps) + 1] = 1.0          # 4 repeated records per animal -> identifiable
    end
    Xt = ones(n, 1)
    yt = Float64[1, 2, 1, 2, 5, 4, 5, 6, 0, 1, 0, 1, 3, 4, 3, 2, 7, 6, 8, 7, 2, 1, 2, 3]
    @test_throws ArgumentError fit_laplace_reml(yt, Xt, Zt, Ai; family = :nbinom, marginal = :variational)
    @test_throws ArgumentError fit_laplace_reml(yt, Xt, Zt, Ai; family = :nbinom, theta_init = -1.0)
    bad = copy(yt); bad[1] = 2.5
    @test_throws ArgumentError fit_laplace_reml(bad, Xt, Zt, Ai; family = :nbinom)
    # fit smoke: NB profiles sigma_a2 + theta jointly (repeated records -> non-singular MME)
    fb = fit_laplace_reml(yt, Xt, Zt, Ai; family = :nbinom, initial = (sigma_a2 = 0.5,), theta_init = 5.0)
    @test fb.family === :nbinom
    @test fb.variance_components.sigma_a2 > 0 && fb.variance_components.theta > 0
    # bridge payload is family-generic and self-describes the nbinom fit (V6-NBINOM row)
    pay = HSquared.nongaussian_result_payload(fb)
    @test pay.family == "nbinom"
    @test pay.n_trials === nothing
    @test haskey(pay.variance_components, :theta) && pay.variance_components.theta > 0
    @test pay.method == "laplace"
    @test !(:heritability in propertynames(pay))
end

@testset "Phase 6 beta-binomial (logit, overdispersion) family (H2)" begin
    # Beta-binomial: an OVERdispersed logit-binomial (the success probability is
    # Beta-distributed across records; intra-class correlation ρ ∈ (0,1); ρ → 0 is the
    # Binomial limit). Laplace-only; the IRLS working weight is the FISHER (expected)
    # information because the family is NOT log-concave in η at larger n.

    # --- (a) BINDING ANCHOR: ρ → 0 reduces to BinomialResponse(m) (trusted path).
    m = 10
    for η in (-1.3, 0.0, 0.7), y in (0.0, 3.0, Float64(m))
        bb = HSquared.BetaBinomialResponse(m, 1e-6)
        bn = HSquared.BinomialResponse(m)
        @test HSquared._fam_loglik(bb, y, η) ≈ HSquared._fam_loglik(bn, y, η) atol = 1e-3
    end
    # weight → Binomial Fisher info n·p(1−p) as ρ → 0
    let η = 0.4, p = HSquared._logistic(η)
        @test HSquared._fam_weight(HSquared.BetaBinomialResponse(m, 1e-6), 0.0, η) ≈
              m * p * (1 - p) rtol = 1e-3
    end

    # --- (b) KERNEL GATE: score == central finite difference of _fam_loglik.
    f = HSquared.BetaBinomialResponse(10, 0.2)
    η0 = 0.37; h = 1e-6
    @test HSquared._fam_score(f, 6.0, η0) ≈
          (HSquared._fam_loglik(f, 6.0, η0 + h) - HSquared._fam_loglik(f, 6.0, η0 - h)) / (2h) rtol = 1e-5

    # --- (b′) PMF/SCORE/WEIGHT internal consistency (independent moment checks):
    #     the beta-binomial pmf integrates to 1, its mean is n·p and its variance is
    #     the closed-form n·p(1−p)·(1+(n−1)ρ) (> binomial variance — overdispersed);
    #     the score is zero-mean; and the Fisher weight equals E[score²].
    let n = f.n_trials, p = HSquared._logistic(η0), ρ = f.rho, s = (1 - ρ) / ρ,
        α = p * s, β = (1 - p) * s
        pk = [exp(HSquared._logbinom(n, k) + HSquared._lbeta(α + k, β + (n - k)) -
                  HSquared._lbeta(α, β)) for k in 0:n]
        @test sum(pk) ≈ 1.0 atol = 1e-10
        mean_bb = sum(k * pk[k + 1] for k in 0:n)
        var_bb = sum((k - mean_bb)^2 * pk[k + 1] for k in 0:n)
        @test mean_bb ≈ n * p atol = 1e-8
        @test var_bb ≈ n * p * (1 - p) * (1 + (n - 1) * ρ) rtol = 1e-6   # overdispersion closed form
        @test var_bb > n * p * (1 - p)
        sc = [HSquared._fam_score(f, Float64(k), η0) for k in 0:n]
        @test sum(sc .* pk) ≈ 0.0 atol = 1e-7                            # zero-mean score
        @test HSquared._fam_weight(f, 0.0, η0) ≈ sum((sc .^ 2) .* pk) atol = 1e-10  # Fisher = E[score²]
    end

    # --- (c) THE LOAD-BEARING TRAP: at larger n the OBSERVED information −d²ℓ/dη²
    #     goes NEGATIVE in the surprising tail (here m=20, ρ=0.5, y=0, η=3 →
    #     ℓ_ηη ≈ +0.099 > 0), which would break cholesky(Symmetric(H)). The Fisher
    #     (expected) information stays > 0, so the Newton Hessian stays PD.
    let fneg = HSquared.BetaBinomialResponse(20, 0.5), y = 0.0, η = 3.0, h2 = 1e-4
        obs = -(HSquared._fam_loglik(fneg, y, η + h2) - 2 * HSquared._fam_loglik(fneg, y, η) +
                HSquared._fam_loglik(fneg, y, η - h2)) / h2^2
        @test obs < 0                               # observed information IS negative here
        @test HSquared._fam_weight(fneg, y, η) > 0  # Fisher information stays positive
    end
    # Fisher weight strictly positive across a wide (ρ, y, η) grid (the PD guarantee).
    for ρ in (0.2, 0.5, 0.8), yy in (0.0, 4.0, 10.0, 20.0), ηη in (-3.0, -0.5, 0.5, 3.0)
        @test HSquared._fam_weight(HSquared.BetaBinomialResponse(20, ρ), yy, ηη) > 0
    end

    # --- (d) VALUE GATE: Laplace marginal vs an INDEPENDENT tensor Gauss–Hermite
    #     quadrature of the TRUE beta-binomial marginal (β-fixed), 3-animal fixture.
    ped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    Z = sparse(1.0I, 3, 3)
    sa2 = 1.0
    mm = 8
    ρ = 0.25
    yb = [6.0, 2.0, 5.0]
    X0 = zeros(3, 0)
    _gh(k) = (E = eigen(SymTridiagonal(zeros(k), [sqrt(j / 2) for j in 1:k-1]));
              (E.values, sqrt(π) .* (E.vectors[1, :] .^ 2)))
    _lbin(M, yy) = HSquared._logfactorial(M) - HSquared._logfactorial(yy) -
                   HSquared._logfactorial(M - yy)
    function _betabin_marginal(y, Zd, G, M, rr, k)
        x, w = _gh(k)
        L = cholesky(Symmetric(G)).L
        n = length(y); qd = size(Zd, 2); tot = 0.0
        s = (1 - rr) / rr
        for idx in CartesianIndices(ntuple(_ -> k, qd))
            z = [sqrt(2) * x[idx[j]] for j in 1:qd]
            wt = prod(w[idx[j]] / sqrt(π) for j in 1:qd)
            η = Zd * (L * z)
            ll = 0.0
            for i in 1:n
                p = HSquared._logistic(η[i]); α = p * s; β = (1 - p) * s
                ll += HSquared._lbeta(α + y[i], β + (M - y[i])) - HSquared._lbeta(α, β) +
                      _lbin(M, Int(y[i]))
            end
            tot += wt * exp(ll)
        end
        return log(tot)
    end
    G = inv(Symmetric(Matrix(Ainv))) .* sa2
    R = _betabin_marginal(yb, Matrix(Z), G, mm, ρ, 32)
    lap = HSquared.laplace_marginal_loglik(yb, X0, Z, Ainv, sa2, HSquared.BetaBinomialResponse(mm, ρ))
    @test lap.converged
    @test abs(lap.loglik - R) < 0.2                 # Laplace close to the true marginal

    # --- guards
    @test_throws ArgumentError HSquared.BetaBinomialResponse(0, 0.2)
    @test_throws ArgumentError HSquared.BetaBinomialResponse(10, 0.0)
    @test_throws ArgumentError HSquared.BetaBinomialResponse(10, 1.0)
    @test_throws ArgumentError HSquared.laplace_marginal_loglik([9.0, 2.0, 5.0], X0, Z, Ainv, sa2,
                                                                HSquared.BetaBinomialResponse(mm, ρ))  # y > m

    # --- fitted path: σ²a at a SUPPLIED FIXED ρ (both keywords required; VA rejected)
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    pedf = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Aif = pedigree_inverse(pedf)
    yf = [7.0, 2.0, 6.0, 8.0, 3.0, 1.0, 7.0, 9.0]   # successes in 0..10
    Xf = ones(8, 1)
    Zf = sparse(1.0I, 8, 8)
    fbb = HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :beta_binomial,
                                    n_trials = 10, rho = 0.2, initial = (sigma_a2 = 1.0,))
    @test fbb.family === :beta_binomial
    @test fbb.converged && fbb.variance_components.sigma_a2 > 0
    @test length(fbb.breeding_values) == 8
    @test fbb.dispersion == 0.2
    @test_throws ArgumentError HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :beta_binomial, rho = 0.2)     # no n_trials
    @test_throws ArgumentError HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :beta_binomial, n_trials = 10) # no rho
    @test_throws ArgumentError HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :beta_binomial,
                                                         n_trials = 10, rho = 0.2, marginal = :variational)

    # --- payload self-describes family + the fixed ρ (dispersion)
    pay = HSquared.nongaussian_result_payload(fbb)
    @test pay.family == "beta_binomial"
    @test pay.dispersion == 0.2
    @test pay.n_trials == 10
    @test pay.method == "laplace"
    @test !(:heritability in propertynames(pay))
end

@testset "Phase 6 Bernoulli probit (threshold/liability) family (H3)" begin
    # Probit threshold model P(y=1|η) = Φ(η). Laplace-only; the conditional is
    # log-concave, so the IRLS weight M(sη)(M(sη)+sη) ∈ (0,1) is the observed ==
    # expected information (no Fisher-scoring substitution, unlike beta-binomial).
    f = HSquared.BernoulliProbitResponse()
    Φ(x) = exp(HSquared._norm_logcdf(x))

    # --- (a) dependency-free normal primitives: known values + DEEP-TAIL stability
    @test HSquared._norm_pdf(0.0) ≈ 1 / sqrt(2π) atol = 1e-14
    @test HSquared._norm_pdf(1.0) ≈ exp(-0.5) / sqrt(2π) atol = 1e-14
    @test HSquared._norm_logpdf(0.7) ≈ log(HSquared._norm_pdf(0.7)) atol = 1e-12
    @test Φ(0.0) ≈ 0.5 atol = 1e-12
    @test Φ(1.96) ≈ 0.9750021048517795 atol = 1e-12        # standard-normal CDF
    @test Φ(-1.96) ≈ 0.024997895148220428 atol = 1e-12
    @test Φ(3.0) ≈ 0.9986501019683699 atol = 1e-12
    # tail STABILITY: logΦ stays FINITE deep in the left tail (a naive log(Φ)
    # underflows to -Inf around x ≈ -39) — the whole reason for the custom log-cdf.
    for x in (-10.0, -20.0, -40.0)
        @test isfinite(HSquared._norm_logcdf(x)) && HSquared._norm_logcdf(x) < 0
    end
    for x in (-40.0, -5.0, -0.3, 0.0, 1.2, 6.0)              # Φ(x) + Φ(−x) = 1
        @test exp(HSquared._norm_logcdf(x)) + exp(HSquared._norm_logcdf(-x)) ≈ 1.0 atol = 1e-12
    end
    # the LOG-form tail cf matches the package's incomplete-gamma Q where both valid
    for z in (1.5, 2.5, 4.0)
        @test exp(-z * z + log(z) - HSquared._loggamma(0.5) +
                  log(HSquared._gamma_q_cf_h(0.5, z * z))) ≈
              HSquared._reg_gamma_q_cf(0.5, z * z) rtol = 1e-10
    end

    # --- (b) conditional score/weight == central finite differences (kernel gate)
    h = 1e-6; h2 = 1e-4
    for y in (0.0, 1.0), η in (-2.0, -0.3, 0.0, 0.3, 2.0)
        ll(x) = HSquared._fam_loglik(f, y, x)
        @test HSquared._fam_score(f, y, η) ≈ (ll(η + h) - ll(η - h)) / (2h) rtol = 1e-5 atol = 1e-9
        @test HSquared._fam_weight(f, y, η) ≈
              -(ll(η + h2) - 2ll(η) + ll(η - h2)) / h2^2 rtol = 1e-3 atol = 1e-6
        @test 0 < HSquared._fam_weight(f, y, η) < 1          # log-concave ⇒ weight ∈ (0,1)
    end
    @test 0 < HSquared._fam_weight(f, 1.0, -6.0) < 1         # deep-tail weight stays in (0,1)
    @test 0 < HSquared._fam_weight(f, 0.0, 6.0) < 1

    # --- (c) marginal sanity on the 3-animal fixture: converged + mode-stationary
    ped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    Z = sparse(1.0I, 3, 3)
    X0 = zeros(3, 0)
    yb = [1.0, 0.0, 1.0]
    lap = HSquared.laplace_marginal_loglik(yb, X0, Z, Ainv, 1.0, f)
    @test lap.converged && lap.gradient_norm < 1e-8

    # --- (d) value gate vs an INDEPENDENT tensor Gauss–Hermite quadrature of the
    #     TRUE probit marginal (β-fixed). Binary, so a documented wider gap (cf. Bernoulli).
    _gh(k) = (E = eigen(SymTridiagonal(zeros(k), [sqrt(j / 2) for j in 1:k-1]));
              (E.values, sqrt(π) .* (E.vectors[1, :] .^ 2)))
    function _probit_marginal(y, Zd, G, k)
        x, w = _gh(k)
        L = cholesky(Symmetric(G)).L
        n = length(y); qd = size(Zd, 2); tot = 0.0
        for idx in CartesianIndices(ntuple(_ -> k, qd))
            zz = [sqrt(2) * x[idx[j]] for j in 1:qd]
            wt = prod(w[idx[j]] / sqrt(π) for j in 1:qd)
            η = Zd * (L * zz)
            ll = sum(HSquared._norm_logcdf((2 * y[i] - 1) * η[i]) for i in 1:n)
            tot += wt * exp(ll)
        end
        return log(tot)
    end
    G = inv(Symmetric(Matrix(Ainv))) .* 1.0
    R = _probit_marginal(yb, Matrix(Z), G, 32)
    @test abs(lap.loglik - R) < 0.5             # binary Laplace gap documented (cf. Bernoulli)

    # --- (e) fitted path: σ²a estimated (Brent), Laplace-only
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    pedf = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Aif = pedigree_inverse(pedf)
    yf = [1.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0]
    Xf = ones(8, 1)
    Zf = sparse(1.0I, 8, 8)
    fp = HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :bernoulli_probit,
                                   initial = (sigma_a2 = 1.0,))
    @test fp.family === :bernoulli_probit
    @test fp.converged && fp.variance_components.sigma_a2 > 0
    @test fp.n_trials === nothing && fp.dispersion === nothing
    @test length(fp.breeding_values) == 8
    @test_throws ArgumentError HSquared.fit_laplace_reml(yf, Xf, Zf, Aif;
                                                         family = :bernoulli_probit, marginal = :variational)

    # --- (f) payload: liability scale ⇒ no heritability; family flows
    pay = HSquared.nongaussian_result_payload(fp)
    @test pay.family == "bernoulli_probit"
    @test pay.dispersion === nothing && pay.n_trials === nothing
    @test pay.method == "laplace"
    @test !(:heritability in propertynames(pay))

    # --- (g) interval: clamp-flagged single-component tuple; :variational rejected
    ci = HSquared.laplace_reml_interval(yf, Xf, Zf, Aif; family = :bernoulli_probit, level = 0.95)
    @test ci.level == 0.95 && ci.sigma_a2 == fp.variance_components.sigma_a2
    @test hasproperty(ci, :lower_clamped) && hasproperty(ci, :upper_clamped) && hasproperty(ci, :converged)
    @test_throws ArgumentError HSquared.laplace_reml_interval(yf, Xf, Zf, Aif;
                                                              family = :bernoulli_probit, marginal = :variational)

    # --- (h) guards: non-binary response throws
    @test_throws ArgumentError HSquared.laplace_marginal_loglik([2.0, 0.0, 1.0], X0, Z, Ainv, 1.0, f)
end

@testset "Phase 6 ordered-categorical probit (ordinal threshold) family (T1, v0.6)" begin
    # OrderedProbitResponse: K ordered categories on a standard-normal latent scale with
    # K-1 SUPPLIED cutpoints, P(y=k|η) = Φ(θ_k−η) − Φ(θ_{k-1}−η). EXPERIMENTAL, internal,
    # supplied thresholds (joint cutpoint estimation is a follow-up).
    op = HSquared.OrderedProbitResponse
    bp = HSquared.BernoulliProbitResponse()

    # --- (a) THE REDUCTION GATE: K=2, θ=[0] reduces EXACTLY to Bernoulli probit
    #     (category 2 ↔ y=1, category 1 ↔ y=0) — loglik, score, AND observed weight.
    let o = op([0.0])
        for η in (-1.7, -0.4, 0.6, 1.9)
            @test HSquared._fam_loglik(o, 2, η) ≈ HSquared._fam_loglik(bp, 1, η) atol = 1e-12
            @test HSquared._fam_loglik(o, 1, η) ≈ HSquared._fam_loglik(bp, 0, η) atol = 1e-12
            @test HSquared._fam_score(o, 2, η) ≈ HSquared._fam_score(bp, 1, η) atol = 1e-12
            @test HSquared._fam_score(o, 1, η) ≈ HSquared._fam_score(bp, 0, η) atol = 1e-12
            @test HSquared._fam_weight(o, 2, η) ≈ HSquared._fam_weight(bp, 1, η) atol = 1e-10
            @test HSquared._fam_weight(o, 1, η) ≈ HSquared._fam_weight(bp, 0, η) atol = 1e-10
        end
    end

    # --- (b) KERNEL GATES on a 3-category family: score == central FD of loglik;
    #     observed weight == −(second FD of loglik) and is > 0 (ordered probit is
    #     log-concave in η); category probabilities sum to 1; the score is zero-mean.
    let f = op([-0.5, 0.8]), K = 3
        for η in (-0.9, 0.4, 1.6)
            P = [exp(HSquared._fam_loglik(f, k, η)) for k in 1:K]
            @test sum(P) ≈ 1.0 atol = 1e-10
            @test sum(P[k] * HSquared._fam_score(f, k, η) for k in 1:K) ≈ 0.0 atol = 1e-8
            h = 1e-5
            for k in 1:K
                ll(x) = HSquared._fam_loglik(f, k, x)
                @test HSquared._fam_score(f, k, η) ≈ (ll(η + h) - ll(η - h)) / (2h) rtol = 1e-5
                @test HSquared._fam_weight(f, k, η) ≈ -(ll(η + h) - 2ll(η) + ll(η - h)) / h^2 rtol = 1e-3
                @test HSquared._fam_weight(f, k, η) > 0
            end
        end
    end

    # --- (c) END-TO-END VALUE GATE: the ordinal Laplace marginal at θ=[0] equals the
    #     Bernoulli-probit marginal on the same binary data (recoded 0/1 → 1/2).
    let ped = normalize_pedigree(string.(1:8), fill("0", 8), fill("0", 8))
        Ainv = pedigree_inverse(ped)
        X = ones(8, 1); Z = Matrix(1.0I, 8, 8); y01 = [0.0, 1, 1, 0, 1, 0, 1, 1]
        mp = HSquared.laplace_marginal_loglik(y01, X, Z, Ainv, 0.5, bp)
        mo = HSquared.laplace_marginal_loglik(y01 .+ 1, X, Z, Ainv, 0.5, op([0.0]))
        @test mo.loglik ≈ mp.loglik atol = 1e-9
    end

    # --- (d) guards: strictly-increasing thresholds; non-empty; category range 1:K.
    @test_throws ArgumentError op([0.5, 0.2])
    @test_throws ArgumentError op(Float64[])
    @test_throws ArgumentError HSquared._check_counts(op([0.0, 1.0]), [0.0])  # category 0 < 1
    @test_throws ArgumentError HSquared._check_counts(op([0.0, 1.0]), [4.0])  # category 4 > K=3
end

@testset "Phase 6 ordered-probit JOINT cutpoint estimation (T1 fit, v0.6)" begin
    # fit_laplace_reml(...; family = :ordered_probit) JOINTLY estimates σ²a AND the K-1
    # cutpoints θ (identified by θ_1 = 0 + positive increments). Structured pedigree so
    # σ²a is at least identifiable via relatives; deterministic optimizer → deterministic.
    ped = normalize_pedigree(
        ["s1", "s2", "d1", "d2", "o1", "o2", "o3", "o4", "o5", "o6", "o7", "o8"],
        ["0", "0", "0", "0", "s1", "s1", "s2", "s2", "s1", "s1", "s2", "s2"],
        ["0", "0", "0", "0", "d1", "d2", "d1", "d2", "d1", "d2", "d1", "d2"])
    Ainv = Matrix(pedigree_inverse(ped)); q = 12
    X = ones(q, 1); Z = Matrix(1.0I, q, q)

    # --- (a) THE FITTED REDUCTION GATE: K=2 :ordered_probit == :bernoulli_probit
    #     (σ²a AND marginal loglik), fitting the same binary data (recoded 1/2 ↔ 0/1).
    let y2 = Float64[1, 2, 2, 1, 2, 1, 1, 2, 2, 1, 2, 2]
        fo = fit_laplace_reml(y2, X, Z, Ainv; family = :ordered_probit)
        fp = fit_laplace_reml(y2 .- 1, X, Z, Ainv; family = :bernoulli_probit)
        @test fo.variance_components.sigma_a2 ≈ fp.variance_components.sigma_a2 rtol = 1e-3
        @test fo.marginal_loglik ≈ fp.marginal_loglik atol = 1e-5
        @test fo.variance_components.cutpoints == [0.0]     # K=2: θ_1 = 0 only
        @test fo.family == :ordered_probit && fo.converged
    end

    # --- (b) K=3 JOINT fit: ordered cutpoints (θ_1=0 < θ_2), σ²a bounded by the rail,
    #     self-consistent marginal loglik at the returned estimate, converged.
    let y3 = Float64[1, 2, 3, 2, 1, 3, 2, 3, 1, 2, 3, 2]
        f3 = fit_laplace_reml(y3, X, Z, Ainv; family = :ordered_probit)
        θ = f3.variance_components.cutpoints
        @test length(θ) == 2 && θ[1] == 0.0 && θ[2] > θ[1]   # identified + strictly ordered
        @test 0 < f3.variance_components.sigma_a2 < 3000      # bounded (rail e^8 ≈ 2981)
        @test f3.converged
        mm = HSquared.laplace_marginal_loglik(y3, X, Z, Ainv,
                 f3.variance_components.sigma_a2, HSquared.OrderedProbitResponse(θ))
        @test f3.marginal_loglik ≈ mm.loglik atol = 1e-8     # self-consistency
    end

    # --- (c) guards: non-integer / <1 category codes; variational rejected.
    @test_throws ArgumentError fit_laplace_reml(Float64[0, 1, 1], ones(3, 1),
        Matrix(1.0I, 3, 3), Matrix(1.0I, 3, 3); family = :ordered_probit)  # code 0
    @test_throws ArgumentError fit_laplace_reml(Float64[1, 2, 2], ones(3, 1),
        Matrix(1.0I, 3, 3), Matrix(1.0I, 3, 3); family = :ordered_probit, marginal = :variational)
end

@testset "Phase 6 Gamma (log link, positive continuous) family (T-Gamma, v0.6)" begin
    # GammaResponse(shape) — strictly-positive continuous response, mean μ=exp(η), SUPPLIED
    # shape ν. EXPERIMENTAL, internal, Laplace-only. (validation_status() row DEFERRED to
    # merge-sequencing per the one-row-adding-PR-at-a-time count-guard discipline.)
    G = HSquared.GammaResponse

    # --- (a) THE REDUCTION GATE: ν=1 reduces EXACTLY to the Exponential
    #     (ℓ=−η−y·e^{-η}, score=y·e^{-η}−1, observed weight=y·e^{-η}).
    let g1 = G(1.0)
        for (y, η) in ((0.5, -0.3), (2.0, 0.7), (1.2, 1.5))
            @test HSquared._fam_loglik(g1, y, η) ≈ -η - y * exp(-η) atol = 1e-12
            @test HSquared._fam_score(g1, y, η) ≈ y * exp(-η) - 1 atol = 1e-12
            @test HSquared._fam_weight(g1, y, η) ≈ y * exp(-η) atol = 1e-12
        end
    end

    # --- (b) KERNEL GATES (ν≠1): score == central FD of loglik; observed weight ==
    #     −(second FD) and is > 0 (Gamma log-link is log-concave in η).
    for ν in (0.5, 2.0, 5.0), (y, η) in ((0.8, -0.2), (3.0, 0.9))
        f = G(ν)
        ll(x) = HSquared._fam_loglik(f, y, x)
        @test HSquared._fam_score(f, y, η) ≈ (ll(η + 1e-6) - ll(η - 1e-6)) / 2e-6 rtol = 1e-5
        @test HSquared._fam_weight(f, y, η) ≈ -(ll(η + 1e-4) - 2ll(η) + ll(η - 1e-4)) / 1e-8 rtol = 1e-3
        @test HSquared._fam_weight(f, y, η) > 0
    end

    # --- (c) END-TO-END: the Laplace marginal is finite on a tiny Gamma fixture.
    let ped = normalize_pedigree(string.(1:6), fill("0", 6), fill("0", 6))
        Ainv = pedigree_inverse(ped)
        X = ones(6, 1); Z = Matrix(1.0I, 6, 6); y = [0.8, 1.5, 2.1, 0.6, 1.2, 3.0]
        @test isfinite(HSquared.laplace_marginal_loglik(y, X, Z, Ainv, 0.5, G(2.0)).loglik)
    end

    # --- (d) guards: positive shape; strictly-positive response.
    @test_throws ArgumentError G(-1.0)
    @test_throws ArgumentError G(0.0)
    @test_throws ArgumentError HSquared._check_counts(G(2.0), [0.0])
end

@testset "Phase 6 Gamma JOINT (σ²a, shape) estimation (T-Gamma fit, v0.6)" begin
    # fit_laplace_reml(...; family = :gamma) JOINTLY estimates σ²a AND the shape ν over
    # (log σ²a, log ν) by NelderMead (same shape as :nbinom). A=I animal model with REPEATED
    # RECORDS: repeated records identify the Gamma shape ν (an uninformative one-record design
    # weakly identifies ν — flat likelihood for large ν → the safety rail), between-animal
    # spread identifies σ²a. Deterministic optimizer + fixed data → deterministic.
    q = 6; reps = 4; n = q * reps
    id = repeat(1:q, inner = reps)
    Ainv = Matrix(1.0I, q, q)
    X = ones(n, 1); Z = zeros(n, q)
    for i in 1:n; Z[i, id[i]] = 1.0; end
    # 3 "high" animals (~2.2) + 3 "low" (~0.7); within-animal spread identifies ν.
    y = [2.3, 1.9, 2.6, 2.1, 0.7, 0.5, 0.9, 0.6, 2.4, 2.0, 2.7, 2.2,
         0.8, 0.6, 1.0, 0.7, 2.5, 2.1, 2.8, 2.3, 0.75, 0.55, 0.95, 0.65]

    f = fit_laplace_reml(y, X, Z, Ainv; family = :gamma)
    sa = f.variance_components.sigma_a2; ν = f.variance_components.shape
    @test f.family == :gamma && f.converged
    @test sa > 1e-3 && 0 < ν < 1.0e4                        # σ²a meaningful; shape BOUNDED (the rail catches a runaway)
    # self-consistency: reported loglik == the marginal at the returned (σ²a, ν)
    mm = HSquared.laplace_marginal_loglik(y, X, Z, Ainv, sa, HSquared.GammaResponse(ν))
    @test f.marginal_loglik ≈ mm.loglik atol = 1e-8
    # the returned optimum beats a deliberately off-optimum (σ²a, ν) point
    off = HSquared.laplace_marginal_loglik(y, X, Z, Ainv, sa * 4, HSquared.GammaResponse(ν * 0.2)).loglik
    @test f.marginal_loglik >= off

    # guards: strictly-positive response; variational rejected.
    @test_throws ArgumentError fit_laplace_reml([1.0, -2.0, 1.0], ones(3, 1),
        Matrix(1.0I, 3, 3), Matrix(1.0I, 3, 3); family = :gamma)
    @test_throws ArgumentError fit_laplace_reml(y, X, Z, Ainv; family = :gamma, marginal = :variational)
end

@testset "Phase 6 non-Gaussian interval cross-family contract (H6)" begin
    # The σ²a profile-LRT interval covers ALL single-component families through ONE
    # shared `_resolve_single_family` + `target`/`_profile_root` path. Lock that
    # uniform return-field contract (incl. BOTH clamp flags) across the families — the
    # CI-safe half of H6; the empirical coverage characterization is the opt-in
    # `sim/phase6_nongaussian_interval_coverage.jl` (capped, outside CI).
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    X = ones(8, 1)
    Z = sparse(1.0I, 8, 8)
    yp = [3.0, 5.0, 8.0, 4.0, 6.0, 2.0, 5.0, 7.0]
    yb = [1.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0]
    ym = [7.0, 2.0, 6.0, 8.0, 3.0, 1.0, 7.0, 9.0]
    @test_throws ArgumentError HSquared.laplace_reml_interval(yp, X, Z, Ainv; family = :poisson)
    @test_throws ArgumentError HSquared.laplace_reml_interval(yb, X, Z, Ainv; family = :bernoulli)
    cis = (
        HSquared.laplace_reml_interval(ym, X, Z, Ainv; family = :binomial, n_trials = 10),
        HSquared.laplace_reml_interval(yb, X, Z, Ainv; family = :bernoulli_probit),
    )
    fields = (:sigma_a2, :lower, :upper, :level, :lower_clamped, :upper_clamped, :converged)
    for ci in cis
        @test propertynames(ci) == fields                       # uniform return contract
        @test ci.lower_clamped isa Bool && ci.upper_clamped isa Bool && ci.converged isa Bool
        @test ci.level == 0.95
    end
    @test all(propertynames(ci) == propertynames(cis[1]) for ci in cis)   # identical across families

    # the V6-LAPLACE validation row records the coverage characterization (H6)
    vrow = only(r for r in validation_status() if r.id == "V6-LAPLACE")
    @test occursin("coverage", vrow.evidence)
end

@testset "Phase 6 non-Gaussian latent/observation-scale heritability (H7)" begin
    # Nakagawa–Schielzeth / de Villemereuil (QGglmm) transform. Latent h² =
    # V_A/(V_A+V_link+V_fixed); observation h² = Ψ²·V_A / V_P,obs integrated over the
    # LINEAR-PREDICTOR distribution N(μ, V_A+V_fixed) (NO π²/3 in the integration var).
    lg(η) = 1.0 / (1.0 + exp(-η))
    # independent 64-node Gauss–Hermite expectation of g over N(μ, v) (NOT the 20-node
    # _gh_expect under test) — the oracle for the observation-scale integrals.
    function _fine(g, μ, v)
        k = 64
        E = eigen(SymTridiagonal(zeros(k), [sqrt(j / 2) for j in 1:k-1]))
        x = E.values; w = sqrt(π) .* (E.vectors[1, :] .^ 2); s = sqrt(2v)
        return sum(w[i] * g(μ + s * x[i]) for i in eachindex(x)) / sqrt(π)
    end

    # (1) Gaussian reduction: latent == observation == V_A/(V_A+σ²e), machine precision.
    g = HSquared.nongaussian_heritability(2.0, 0.0, HSquared.GaussianResponse(3.0))
    @test g.h2_latent ≈ 2.0 / 5.0 atol = 1e-12
    @test g.h2_observation ≈ 2.0 / 5.0 atol = 1e-12
    @test g.family === :gaussian
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped); X = ones(8, 1); Z = sparse(1.0I, 8, 8)
    yg = [1.2, -0.4, 0.8, 1.5, -0.2, 0.1, 0.9, 1.1]
    fg = HSquared.fit_laplace_reml(yg, X, Z, Ainv; family = :gaussian,
                                   initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    hg = HSquared.nongaussian_heritability(fg)
    @test hg.h2_latent ≈ fg.variance_components.sigma_a2 /
          (fg.variance_components.sigma_a2 + fg.variance_components.sigma_e2) atol = 1e-12
    @test hg.h2_latent == hg.h2_observation

    # (2) Logit latent-scale closed form V_A/(V_A+π²/3), exact; Bernoulli info-limited.
    let V_A = 0.8, μ = 0.3
        b = HSquared.nongaussian_heritability(V_A, μ, HSquared.BernoulliResponse())
        @test b.h2_latent ≈ V_A / (V_A + (π^2) / 3) atol = 1e-12
        @test b.var_link ≈ (π^2) / 3 atol = 1e-12
        @test b.information_limited
        @test 0 < b.h2_observation < 1
    end

    # (3) Logit observation-scale vs the INDEPENDENT 64-node quadrature of the same integrals.
    let V_A = 0.8, μ = 0.3, n = 5
        bb = HSquared.nongaussian_heritability(V_A, μ, HSquared.BinomialResponse(n))
        p̄ = _fine(lg, μ, V_A)
        Ψ = _fine(η -> (p = lg(η); p * (1 - p)), μ, V_A)
        var_p = _fine(η -> lg(η)^2, μ, V_A) - p̄^2
        @test bb.h2_observation ≈ (Ψ^2 * V_A) / (var_p + Ψ / n) rtol = 1e-3
        @test 0 < bb.h2_observation < 1
    end

    # (4) Poisson: latent NaN; observation closed form vs independent integration.
    let V_A = 0.5, μ = 1.2
        po = HSquared.nongaussian_heritability(V_A, μ, HSquared.PoissonResponse())
        @test isnan(po.h2_latent)
        λ = _fine(exp, μ, V_A); var_λ = _fine(η -> exp(2η), μ, V_A) - λ^2
        @test po.h2_observation ≈ (λ^2 * V_A) / (var_λ + λ) rtol = 1e-6
        @test 0 < po.h2_observation < 1
        @test po.var_link == 0.0
    end

    # (5) Binomial information gradient: h²_obs RISES with n_trials (1 → 5 → 20) at
    #     fixed (V_A, μ) — the same information effect the engine already documents.
    let V_A = 0.8, μ = 0.0
        h1 = HSquared.nongaussian_heritability(V_A, μ, HSquared.BinomialResponse(1)).h2_observation
        h5 = HSquared.nongaussian_heritability(V_A, μ, HSquared.BinomialResponse(5)).h2_observation
        h20 = HSquared.nongaussian_heritability(V_A, μ, HSquared.BinomialResponse(20)).h2_observation
        @test h1 < h5 < h20 < 1
    end

    # (6) Guards / honesty.
    yb = [1.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0]
    fb = HSquared.fit_laplace_reml(yb, X, Z, Ainv; family = :bernoulli, initial = (sigma_a2 = 1.0,))
    @test HSquared.nongaussian_heritability(fb).information_limited
    nts = [2, 4, 5, 6, 10, 12, 3, 8]
    yv = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 2.0, 7.0]
    fv = HSquared.fit_laplace_reml(yv, X, Z, Ainv; family = :binomial, n_trials = nts,
                                   initial = (sigma_a2 = 1.0,))
    hv = HSquared.nongaussian_heritability(fv)
    @test isnan(hv.h2_observation) && occursin("varying", hv.caveat)
    X2 = [ones(8) [0.1, 0.2, -0.1, 0.3, 0.0, 0.4, -0.2, 0.1]]
    fp2 = HSquared.fit_laplace_reml(yb, X2, Z, Ainv; family = :bernoulli, initial = (sigma_a2 = 1.0,))
    @test_throws ArgumentError HSquared.nongaussian_heritability(fp2)            # ambiguous μ
    @test HSquared.nongaussian_heritability(fp2; mu = 0.0).family === :bernoulli # works with μ
    nf = HSquared.NonGaussianFit((sigma_a2 = 1.0,), -3.0, [0.0], zeros(8), collect(1:8),
                                 false, :poisson, :laplace, nothing, nothing, false, nothing)
    @test_throws ArgumentError HSquared.nongaussian_heritability(nf)             # non-converged refused
    @test_throws ArgumentError HSquared.nongaussian_heritability(1.0, 0.0, HSquared.NegativeBinomialResponse(2.0))

    # (7) validation row present + partial; NOT added to the family-uniform payload.
    nsh2 = only(r for r in validation_status() if r.id == "V6-NS-H2")
    @test nsh2.status == "partial"
    @test occursin("Nakagawa", nsh2.evidence) || occursin("observation", nsh2.evidence)
    @test !(:heritability in propertynames(HSquared.nongaussian_result_payload(fb)))
end

@testset "Phase 6 probit/ordinal LIABILITY + binary-OBSERVED h² (doc-20 Step 4, V6-NS-H2)" begin
    # Threshold models: the liability scale IS the latent scale, with the probit residual
    # V_link = 1 (Dempster–Lerner 1950; doc-19 §2.3). The liability h² = V_A/(V_A + 1 + V_fixed)
    # is the selection-relevant PRIMARY scale; the cutpoints do NOT enter it. The BINARY observed-0/1
    # scale is computed via the QGglmm probit integration (= the Dempster–Lerner transform, verified
    # equal); the ORDINAL (K>2) per-category observed scale needs the cutpoints and stays fenced (NaN).
    # Bernoulli-probit (binary): V_A = 0.5, μ = 0 → h²_liab = 0.5/1.5 = 1/3.
    hb = HSquared.nongaussian_heritability(0.5, 0.0, HSquared.BernoulliProbitResponse())
    @test hb.h2_latent ≈ 1 / 3 atol = 1e-12          # latent == liability for a threshold family
    @test hb.var_link == 1.0
    @test hb.method == :probit_liability
    @test occursin("liability", hb.caveat)
    # Binary observed-0/1 scale: the QGglmm probit integration == the Dempster–Lerner transform.
    let Φ = HSquared._norm_cdf, φ = HSquared._norm_pdf
        Φinv(p) = (lo = -40.0; hi = 40.0; for _ in 1:200; m = (lo + hi) / 2; (Φ(m) < p ? lo = m : hi = m); end; (lo + hi) / 2)
        pbar = HSquared._gh_expect(Φ, 0.0, 0.5)
        dl = (0.5 / 1.5) * φ(Φinv(pbar))^2 / (pbar * (1 - pbar))
        @test hb.h2_observation ≈ dl atol = 1e-6     # QGglmm integration == Dempster–Lerner z²/[p(1−p)]
    end
    @test 0.0 < hb.h2_observation < hb.h2_latent      # observed-0/1 h² < liability h² (classic DL)
    # Ordinal (K=3): cutpoints [0, 1] do NOT change the liability h².
    ho = HSquared.nongaussian_heritability(0.5, 0.0, HSquared.OrderedProbitResponse([0.0, 1.0]))
    @test ho.h2_latent ≈ 1 / 3 atol = 1e-12
    @test ho.var_link == 1.0 && isnan(ho.h2_observation)   # scalar stays NaN (per-category instead)
    @test ho.family === :ordered_probit
    # PER-CATEGORY observed-scale h² (the `h2_observation_by_category` vector field; validated to
    # ≤3e-8 vs QGglmm `model="ordinal"` in comparator/qgglmm_ordinal_observed/).
    @test length(ho.h2_observation_by_category) == 3
    @test ho.h2_observation_by_category ≈ [0.2122066, 0.0205833, 0.1658663] atol = 1e-6
    @test all(0.0 .< ho.h2_observation_by_category .< 1.0)
    # K=2 reduction: the two complementary category indicators have EQUAL observed h², and it equals
    # the bernoulli-probit binary observed-0/1 h² at the same μ, V_A.
    let ho2 = HSquared.nongaussian_heritability(0.8, 0.3, HSquared.OrderedProbitResponse([0.0])),
        hb2 = HSquared.nongaussian_heritability(0.8, 0.3, HSquared.BernoulliProbitResponse())
        @test length(ho2.h2_observation_by_category) == 2
        @test ho2.h2_observation_by_category[1] ≈ ho2.h2_observation_by_category[2] atol = 1e-9
        @test ho2.h2_observation_by_category[1] ≈ hb2.h2_observation atol = 1e-9
    end
    @test_throws ArgumentError HSquared._nongaussian_h2_core(:ordered_probit, 0.5, 0.0, NaN, 1, 0.0, true)
    # Exact reduction: K=2 ordinal liability h² == bernoulli-probit liability h² (same μ, V_A).
    ho2 = HSquared.nongaussian_heritability(0.8, 0.3, HSquared.OrderedProbitResponse([0.0]))
    hb2 = HSquared.nongaussian_heritability(0.8, 0.3, HSquared.BernoulliProbitResponse())
    @test ho2.h2_latent ≈ hb2.h2_latent atol = 1e-14
    # V_fixed enters the liability denominator: V_A = 1, V_fixed = 1 → 1/(1+1+1) = 1/3.
    hf = HSquared.nongaussian_heritability(1.0, 0.0, HSquared.BernoulliProbitResponse();
                                           predictor_variance = 1.0)
    @test hf.h2_latent ≈ 1 / 3 atol = 1e-12
    @test hf.latent_total_variance ≈ 3.0
    # h²_liab ∈ (0,1) and is MONOTONE increasing in V_A (unlike the Poisson observation scale).
    @test 0.0 < hb.h2_latent < 1.0
    @test HSquared.nongaussian_heritability(2.0, 0.0, HSquared.BernoulliProbitResponse()).h2_latent >
          HSquared.nongaussian_heritability(0.5, 0.0, HSquared.BernoulliProbitResponse()).h2_latent
end

@testset "Phase 6 Gamma LATENT + DATA-scale h² (trigamma + multiplicative, doc-19, V6-NS-H2)" begin
    # _trigamma(ν) = ψ₁(ν) against known closed forms (recurrence + asymptotic, ~3e-9).
    @test HSquared._trigamma(1.0) ≈ π^2 / 6 atol = 1e-7            # ψ₁(1)
    @test HSquared._trigamma(2.0) ≈ π^2 / 6 - 1 atol = 1e-7        # ψ₁(2) = ψ₁(1) − 1
    @test HSquared._trigamma(0.5) ≈ π^2 / 2 atol = 1e-7            # ψ₁(1/2)
    # ψ₁(x) = ψ₁(x+1) + 1/x² (the recurrence the code relies on)
    @test HSquared._trigamma(3.7) ≈ HSquared._trigamma(4.7) + 1 / 3.7^2 atol = 1e-9
    # Gamma latent-scale h² = V_A/(V_A + ψ₁(ν) + V_fixed) — the log-scale (V_link = trigamma).
    hg = HSquared.nongaussian_heritability(1.0, 0.0, HSquared.GammaResponse(1.0))
    @test hg.family === :gamma && hg.method === :gamma_trigamma_latent
    @test hg.var_link ≈ π^2 / 6 atol = 1e-7                        # V_link = ψ₁(1) = π²/6
    @test hg.h2_latent ≈ 1 / (1 + π^2 / 6) atol = 1e-7
    # DATA/OBSERVATION scale: h²_obs = V_A/[e^{V_pred}(1+1/ν)−1] (NS-2017 multiplicative; μ CANCELS),
    # validated against QGglmm's custom Gamma model (comparator/qgglmm_gamma_observed/).
    @test hg.h2_observation ≈ 1.0 / (exp(1.0) * (1 + 1 / 1.0) - 1) atol = 1e-9   # V_A=1, V_pred=1, ν=1
    @test 0.0 < hg.h2_observation < 1.0
    # the data-scale h² is μ-independent (the μ-dependent pieces cancel in the ratio).
    @test HSquared.nongaussian_heritability(1.0, 4.2, HSquared.GammaResponse(1.0)).h2_observation ≈ hg.h2_observation atol = 1e-10
    # NON-degenerate (unlike Poisson): a finite positive latent h² for a log link.
    @test 0.0 < hg.h2_latent < 1.0
    # μ-independence (the shape/variances set it, not the location).
    @test HSquared.nongaussian_heritability(1.0, 3.5, HSquared.GammaResponse(1.0)).h2_latent ≈ hg.h2_latent atol = 1e-12
    # V_fixed enters the denominator.
    hf = HSquared.nongaussian_heritability(1.0, 0.0, HSquared.GammaResponse(2.0); predictor_variance = 0.5)
    @test hf.latent_total_variance ≈ 1 + HSquared._trigamma(2.0) + 0.5 atol = 1e-9
    # larger shape ν → smaller V_link (trigamma decreasing) → larger latent h² at fixed V_A.
    @test HSquared.nongaussian_heritability(1.0, 0.0, HSquared.GammaResponse(10.0)).h2_latent >
          HSquared.nongaussian_heritability(1.0, 0.0, HSquared.GammaResponse(1.0)).h2_latent
    # guards: the (sigma_a2, mu, family) path requires a positive shape; a missing shape via the
    # symbol path (should never happen through the public API) throws.
    @test_throws ArgumentError HSquared.nongaussian_heritability(1.0, 0.0, HSquared.GammaResponse(-1.0))
    @test_throws ArgumentError HSquared._nongaussian_h2_core(:gamma, 1.0, 0.0, NaN, 1, 0.0, true)  # shape = NaN
end

@testset "Phase 1 pedigree normalization and Ainv" begin
    ped = normalize_pedigree(
        ["calf", "sire", "dam"],
        ["sire", "0", "0"],
        ["dam", "0", "0"],
    )

    @test ped.ids == ["sire", "dam", "calf"]
    @test ped.sire == [0, 0, 1]
    @test ped.dam == [0, 0, 2]
    @test ped.original_order == [2, 3, 1]

    Ainv = pedigree_inverse(ped)
    @test Ainv isa SparseMatrixCSC{Float64,Int}
    @test Matrix(Ainv) ≈ [
        1.5 0.5 -1.0
        0.5 1.5 -1.0
        -1.0 -1.0 2.0
    ]
    @test Matrix(pedigree_inverse(["calf", "sire", "dam"], ["sire", "0", "0"], ["dam", "0", "0"])) ≈ Matrix(Ainv)

    one_parent = normalize_pedigree(["a", "b"], ["0", "a"], ["0", "0"])
    @test Matrix(pedigree_inverse(one_parent)) ≈ [
        4 / 3 -2 / 3
        -2 / 3 4 / 3
    ]

    inbred = normalize_pedigree(
        ["founder_a", "founder_b", "parent", "offspring"],
        ["0", "0", "founder_a", "founder_a"],
        ["0", "0", "founder_b", "parent"],
    )
    @test inbreeding_coefficients(inbred) ≈ [0.0, 0.0, 0.0, 0.25]
    @test inbreeding_coefficients(
        ["founder_a", "founder_b", "parent", "offspring"],
        ["0", "0", "founder_a", "founder_a"],
        ["0", "0", "founder_b", "parent"],
    ) ≈ [0.0, 0.0, 0.0, 0.25]
    @test Matrix(pedigree_inverse(inbred)) ≈ inv(HSquared._numerator_relationship(inbred))

    @test_throws ArgumentError normalize_pedigree(["a", "a"], ["0", "0"], ["0", "0"])
    @test_throws ArgumentError normalize_pedigree(["a"], ["b"], ["0"])
    @test_throws ArgumentError normalize_pedigree(["a"], ["a"], ["0"])
    @test_throws ArgumentError normalize_pedigree(["a", "b"], ["b", "a"], ["0", "0"])
    @test_throws ArgumentError normalize_pedigree(["a", "b"], ["0", "a"], ["0", "a"])
    # A maximally deep, reverse-listed chain exercises the recursion depth in
    # topological sorting. The existing large-pedigree fixture is broad but shallow.
    chain_n = 12_000
    chain_ids = collect(chain_n:-1:1)
    chain_sire = [id == 1 ? 0 : id - 1 for id in chain_ids]
    deep_chain = normalize_pedigree(chain_ids, chain_sire, zeros(Int, chain_n))
    @test deep_chain.ids == collect(1:chain_n)
    @test deep_chain.original_order == collect(chain_n:-1:1)
    @test all(parent == 0 || parent < child for (child, parent) in pairs(deep_chain.sire))
    deep_chain_Ainv = pedigree_inverse(deep_chain)
    @test size(deep_chain_Ainv) == (chain_n, chain_n)
    @test all(isfinite, nonzeros(deep_chain_Ainv))

    # F1: inbreeding uses the Meuwissen-Luo ancestry traversal without forming a
    # dense relationship matrix; max_relationship_cache does not bound this route.
    @test inbreeding_coefficients(ped; max_relationship_cache = 2) ≈
          [HSquared._numerator_relationship(ped)[i, i] - 1.0 for i in 1:length(ped)]
end

@testset "F1 Meuwissen-Luo inbreeding avoids dense relationship storage" begin
    oracleF(p) = (A = HSquared._numerator_relationship(p); [A[i, i] - 1.0 for i in 1:length(p)])
    # deterministic well-mixed mating (multiplicative hash) so two parents share
    # ancestry -> GENUINE bounded inbreeding (no RNG; q=2000 -> ~1870/2000 inbred,
    # meanF≈0.08, maxF≈0.56). A naive modular rule collapses to constant parents
    # (zero inbreeding), so the inbred-count guard below is load-bearing.
    function det_inbred(q; nf = 20)
        ids = string.(1:q)
        s = fill("0", q); d = fill("0", q)
        for i in (nf + 1):q
            s[i] = string(1 + ((i * 2654435761) % (i - 1)))
            d[i] = string(1 + (((i + 7) * 2246822519) % (i - 1)))
        end
        return normalize_pedigree(ids, s, d; allow_selfing = true)
    end
    # exact match to the dense oracle on small + moderate GENUINELY-INBRED pedigrees
    for q in (200, 2000)
        p = det_inbred(q)
        F = inbreeding_coefficients(p)
        @test count(f -> f > 1e-9, F) > q ÷ 2          # fixture is genuinely inbred (not vacuous)
        @test F ≈ oracleF(p)
        @test inbreeding_coefficients(p; max_relationship_cache = 2) ≈ oracleF(p)  # cache ignored
    end
    # selfing chain: exact match (canonical F = 0, 0.5, 0.75, 0.875)
    selfing = normalize_pedigree(["p", "s1", "s2", "s3"], ["0", "p", "s1", "s2"],
                                 ["0", "p", "s1", "s2"]; allow_selfing = true)
    @test inbreeding_coefficients(selfing) ≈ oracleF(selfing)
    @test inbreeding_coefficients(selfing) ≈ [0.0, 0.5, 0.75, 0.875]
    # scales PAST the old 1e4 dense cap without throwing (the F1 unblock; the dense
    # oracle is infeasible here). pedigree_inverse is unblocked too.
    big = det_inbred(12_000)
    Fbig = inbreeding_coefficients(big)
    @test length(Fbig) == 12_000
    @test count(f -> f > 1e-9, Fbig) > 6_000           # genuinely inbred at scale
    @test all(f -> 0.0 <= f <= 1.0, Fbig)
    @test all(isfinite, Fbig)
    @test nnz(pedigree_inverse(big)) > 0               # pedigree_inverse unblocked at scale
end

@testset "Phase 3 cytoplasmic (maternal-lineage) relationship" begin
    # Cytoplasmic / mitochondrial inheritance is maternal-lineage: two individuals
    # share it (relationship 1) iff they trace to the same maternal founder.
    # Hand fixture: maternal lines A:{A,C,D,F} and B:{B,E}.
    ids = ["A", "B", "C", "D", "E", "F"]
    sire = ["0", "0", "B", "B", "A", "E"]
    dam = ["0", "0", "A", "A", "B", "C"]
    ped = normalize_pedigree(ids, sire, dam)
    idx(id) = findfirst(==(id), ped.ids)

    lab = HSquared.maternal_lineage(ped)
    @test length(lab) == length(ped)
    @test lab[idx("A")] == lab[idx("C")] == lab[idx("D")] == lab[idx("F")]   # A line
    @test lab[idx("B")] == lab[idx("E")]                                     # B line
    @test lab[idx("A")] != lab[idx("B")]
    # founders label their own lineage
    @test lab[idx("A")] == "A" && lab[idx("B")] == "B"
    @test lab[idx("F")] == "A"                                               # F→C→A

    M = HSquared.cytoplasmic_relationship(ped)
    @test size(M) == (6, 6)
    @test issymmetric(M)
    @test all(diag(M) .== 1.0)
    @test M[idx("A"), idx("F")] == 1.0    # same maternal line
    @test M[idx("C"), idx("D")] == 1.0
    @test M[idx("B"), idx("E")] == 1.0
    @test M[idx("A"), idx("B")] == 0.0    # different lines
    @test M[idx("E"), idx("F")] == 0.0
    # M is exactly the same-lineage indicator
    for i in 1:length(ped), j in 1:length(ped)
        @test M[i, j] == (lab[i] == lab[j] ? 1.0 : 0.0)
    end

    # convenience (ids, sire, dam) method agrees
    M2 = HSquared.cytoplasmic_relationship(ids, sire, dam)
    @test M2 == M
    lab2 = HSquared.maternal_lineage(ids, sire, dam)
    @test lab2 == lab

    # all-founder pedigree → identity (every individual its own maternal line)
    fped = normalize_pedigree(["x", "y", "z"], ["0", "0", "0"], ["0", "0", "0"])
    @test HSquared.cytoplasmic_relationship(fped) == Matrix(1.0I, 3, 3)
end

@testset "Phase 3 selfing (self-fertilization)" begin
    # By default selfing (sire == dam) is rejected — preserves the sexual contract.
    @test_throws ArgumentError normalize_pedigree(["P", "i"], ["0", "P"], ["0", "P"])

    # Opt-in: allow_selfing = true. Canonical inbreeding series for repeated
    # selfing of a non-inbred founder: F = 0, 1/2, 3/4, ... (Falconer/Mrode).
    ped = normalize_pedigree(["P", "i", "j"], ["0", "P", "i"], ["0", "P", "i"];
                             allow_selfing = true)
    idx(id) = findfirst(==(id), ped.ids)
    F = inbreeding_coefficients(ped)
    @test F[idx("P")] ≈ 0.0
    @test F[idx("i")] ≈ 0.5            # one generation of selfing
    @test F[idx("j")] ≈ 0.75           # two generations

    A = HSquared._numerator_relationship(ped)
    @test A[idx("i"), idx("i")] ≈ 1.5  # 1 + F_i
    @test A[idx("j"), idx("j")] ≈ 1.75 # 1 + F_j
    @test A[idx("i"), idx("P")] ≈ 1.0  # selfed offspring of a non-inbred founder
    @test issymmetric(A)

    # Henderson's direct inverse rules handle selfing: Ainv == inv(A) exactly.
    @test Matrix(pedigree_inverse(ped)) ≈ inv(A)

    # A selfed founder line still composes with a normal sexual pedigree.
    mixed = normalize_pedigree(["P", "s", "i", "o"],
                               ["0", "0", "P", "s"], ["0", "0", "P", "i"];
                               allow_selfing = true)
    @test inbreeding_coefficients(mixed)[findfirst(==("i"), mixed.ids)] ≈ 0.5
    @test Matrix(pedigree_inverse(mixed)) ≈ inv(HSquared._numerator_relationship(mixed))
end

@testset "Phase 3 clonal (asexual) relationship" begin
    # Genets P, Q (founders), G = sexual offspring of P×Q; r1, r2 = clonal ramets
    # of G. Ramets are genetically identical to their genet and to each other, and
    # inherit the genet's relationships to everyone else (no Mendelian sampling).
    ped = normalize_pedigree(["P", "Q", "G", "r1", "r2"],
                             ["0", "0", "P", "0", "0"], ["0", "0", "Q", "0", "0"])
    idx(id) = findfirst(==(id), ped.ids)
    A = HSquared._numerator_relationship(ped)
    clone_of = [id in ("r1", "r2") ? "G" : "0" for id in ped.ids]   # aligned to ped.ids

    C = HSquared.clonal_relationship(ped, clone_of)
    @test size(C) == (5, 5)
    @test issymmetric(C)
    @test C[idx("r1"), idx("r2")] == 1.0     # clonemates identical
    @test C[idx("r1"), idx("G")] == 1.0      # ramet identical to its genet
    @test C[idx("r1"), idx("r1")] == 1.0
    @test C[idx("r1"), idx("P")] == A[idx("G"), idx("P")]   # inherits genet's links (0.5)
    @test C[idx("r2"), idx("Q")] == A[idx("G"), idx("Q")]   # 0.5
    @test C[idx("P"), idx("Q")] == A[idx("P"), idx("Q")]    # non-clones unchanged (0)
    @test C[idx("G"), idx("G")] == A[idx("G"), idx("G")]    # 1

    # no clones → identical to the numerator relationship
    @test HSquared.clonal_relationship(ped, fill("0", 5)) == A

    # chained ramets resolve to the ultimate genet (clone of a clone)
    ped2 = normalize_pedigree(["G", "r1", "r2"], ["0", "0", "0"], ["0", "0", "0"])
    j(id) = findfirst(==(id), ped2.ids)
    chain = [ped2.ids[k] == "r1" ? "G" : (ped2.ids[k] == "r2" ? "r1" : "0") for k in 1:3]
    C2 = HSquared.clonal_relationship(ped2, chain)
    @test C2 == ones(3, 3)                   # all one genet line → all identical

    # guards
    @test_throws ArgumentError HSquared.clonal_relationship(ped, ["0", "0", "0", "G"])     # wrong length
    @test_throws ArgumentError HSquared.clonal_relationship(ped, [id == "r1" ? "ZZ" : "0" for id in ped.ids])  # unknown genet
    pedc = normalize_pedigree(["a", "b"], ["0", "0"], ["0", "0"])
    cyc = [pedc.ids[k] == "a" ? "b" : "a" for k in 1:2]                  # a→b, b→a cycle
    @test_throws ArgumentError HSquared.clonal_relationship(pedc, cyc)
    self = [pedc.ids[k] == "a" ? "a" : "0" for k in 1:2]                 # a clone of itself
    @test_throws ArgumentError HSquared.clonal_relationship(pedc, self)
end

@testset "Phase 3 dominance relationship" begin
    # Cockerham/Mrode dominance relationship: for animals x, y with parents
    # (sx,dx), (sy,dy), D[x,y] = ¼(A[sx,sy]A[dx,dy] + A[sx,dy]A[dx,sy]); D[x,x]=1
    # (non-inbred parents). Full sibs → ¼, half sibs / parent-offspring → 0.
    ids = ["s1", "d1", "d2", "x", "y", "z", "w"]
    sire = ["0", "0", "0", "s1", "s1", "s1", "s1"]
    dam = ["0", "0", "0", "d1", "d1", "d2", "d2"]
    ped = normalize_pedigree(ids, sire, dam)
    idx(id) = findfirst(==(id), ped.ids)
    D = HSquared.dominance_relationship(ped)

    @test size(D) == (7, 7)
    @test issymmetric(D)
    @test all(diag(D) .== 1.0)
    @test D[idx("x"), idx("y")] ≈ 0.25     # full sibs (s1×d1)
    @test D[idx("z"), idx("w")] ≈ 0.25     # full sibs (s1×d2)
    @test D[idx("x"), idx("z")] ≈ 0.0      # paternal half sibs
    @test D[idx("x"), idx("w")] ≈ 0.0      # paternal half sibs
    @test D[idx("x"), idx("s1")] ≈ 0.0     # parent–offspring
    @test D[idx("s1"), idx("d1")] ≈ 0.0    # unrelated founders
    # off-diagonal matches the explicit Cockerham formula against A
    A = HSquared._numerator_relationship(ped)
    si, di = ped.sire, ped.dam
    for a in 1:length(ped), b in 1:length(ped)
        if a != b && si[a] != 0 && di[a] != 0 && si[b] != 0 && di[b] != 0
            expected = 0.25 * (A[si[a], si[b]] * A[di[a], di[b]] +
                               A[si[a], di[b]] * A[di[a], si[b]])
            @test D[a, b] ≈ expected
        end
    end
    # convenience (ids, sire, dam) method
    @test HSquared.dominance_relationship(ids, sire, dam) == D
end

@testset "Phase 1 additive relationship matrix (public accessor)" begin
    # Public accessor for the dense additive numerator relationship A, the
    # companion of pedigree_inverse and of the exported D / cytoplasmic / clonal
    # relationship matrices.
    ids = ["s", "d", "x", "y"]
    sire = ["0", "0", "s", "s"]
    dam = ["0", "0", "d", "d"]
    ped = normalize_pedigree(ids, sire, dam)
    idx(id) = findfirst(==(id), ped.ids)
    A = additive_relationship(ped)

    @test A == HSquared._numerator_relationship(ped)
    @test issymmetric(A)
    @test all(diag(A) .== 1.0)               # non-inbred founders/offspring
    @test A[idx("x"), idx("y")] ≈ 0.5        # full sibs
    @test A[idx("x"), idx("s")] ≈ 0.5        # parent–offspring
    @test A[idx("s"), idx("d")] ≈ 0.0        # unrelated founders
    @test A ≈ inv(Matrix(pedigree_inverse(ped)))   # exact inverse of Ainv
    @test additive_relationship(ids, sire, dam) == A

    # inbreeding shows on the diagonal (offspring of related parents)
    inbred = normalize_pedigree(["a", "b", "c", "k"],
                                ["0", "0", "a", "a"], ["0", "0", "b", "c"])
    Ai = additive_relationship(inbred)
    @test Ai[findfirst(==("k"), inbred.ids), findfirst(==("k"), inbred.ids)] ≈ 1.25  # 1 + F, F = 0.25
    @test_throws ArgumentError additive_relationship(ped; max_relationship_cache = 2)
end

@testset "Phase 1 Mendelian sampling variances" begin
    # d_i = Var of the within-family deviation: founders 1; both parents known &
    # non-inbred 1/2; one parent known & non-inbred 3/4. (A = T·D·Tᵀ.)
    ped = normalize_pedigree(["s", "d", "o", "o2"], ["0", "0", "s", "s"], ["0", "0", "d", "0"])
    idx(id) = findfirst(==(id), ped.ids)
    dvar = mendelian_sampling_variances(ped)
    @test dvar[idx("s")] ≈ 1.0 && dvar[idx("d")] ≈ 1.0     # founders
    @test dvar[idx("o")] ≈ 0.5                              # both parents known, non-inbred
    @test dvar[idx("o2")] ≈ 0.75                            # one parent known, non-inbred

    # matches the internal per-record helper
    F = inbreeding_coefficients(ped)
    for i in 1:length(ped)
        @test dvar[i] ≈ HSquared._mendelian_sampling_variance(ped.sire[i], ped.dam[i], F)
    end

    # LDL'-style identity: det(A) = ∏ d_i  (A = T·D·Tᵀ, T unit lower-triangular)
    @test det(additive_relationship(ped)) ≈ prod(dvar) atol = 1e-10

    # selfing chain: d_k = ½(1 − F_{k−1})
    sped = normalize_pedigree(["g0", "g1", "g2", "g3"],
                              ["0", "g0", "g1", "g2"], ["0", "g0", "g1", "g2"]; allow_selfing = true)
    ds = mendelian_sampling_variances(sped); Fs = inbreeding_coefficients(sped)
    j(id) = findfirst(==(id), sped.ids)
    @test ds[j("g1")] ≈ 0.5
    @test ds[j("g2")] ≈ 0.5 * (1 - Fs[j("g1")])            # 0.5·(1−0.5) = 0.25
    @test det(additive_relationship(sped)) ≈ prod(ds) atol = 1e-10

    # convenience (ids, sire, dam) method
    @test mendelian_sampling_variances(["s", "d", "o"], ["0", "0", "s"], ["0", "0", "d"]) ==
          mendelian_sampling_variances(normalize_pedigree(["s", "d", "o"], ["0", "0", "s"], ["0", "0", "d"]))
end

@testset "Phase 1 finite deep-inbreeding case (V1-DENSE-COND)" begin
    # This seven-animal selfing chain checks one finite conditioning level. It
    # does not establish accuracy for all conditioning levels or sparse paths.
    ids = ["g0", "g1", "g2", "g3", "g4", "g5", "g6"]
    sire = ["0", "g0", "g1", "g2", "g3", "g4", "g5"]
    dam = ["0", "g0", "g1", "g2", "g3", "g4", "g5"]
    ped = normalize_pedigree(ids, sire, dam; allow_selfing = true)
    idx(id) = findfirst(==(id), ped.ids)
    F = inbreeding_coefficients(ped)
    for k in 0:6
        @test F[idx("g$k")] ≈ 1 - 0.5^k atol = 1e-10
    end

    A = additive_relationship(ped)
    Ainv = Matrix(pedigree_inverse(ped))
    # conditioning genuinely grows with inbreeding (documents the caveat)
    @test cond(A) > 1.0e3
    # The direct construction agrees with the dense oracle at this finite case.
    @test maximum(abs.(Ainv * A - I)) < 1e-9
    @test maximum(abs.(Ainv .- inv(A))) < 1e-6

    # a supplied-variance MME solve on the deeply-inbred pedigree stays finite
    y = [1.0, 2.0, 1.5, 2.5, 1.0, 2.0, 1.5]; X = ones(7, 1); Z = Matrix(1.0I, 7, 7)
    res = henderson_mme(animal_model_spec(y, X, Z, pedigree_inverse(ped); ids = ped.ids), 1.0, 1.5)
    @test all(isfinite, breeding_values(res).values)
    @test all(isfinite, fixed_effects(res))
end

@testset "Phase 3 epistatic relationship (Hadamard products)" begin
    # Henderson (1985): orthogonal epistatic relationship matrices are Hadamard
    # products of the additive A and dominance D matrices — A∘A (additive×additive),
    # A∘D (additive×dominance), D∘D (dominance×dominance).
    ids = ["s1", "d1", "d2", "x", "y", "z", "w"]
    sire = ["0", "0", "0", "s1", "s1", "s1", "s1"]
    dam = ["0", "0", "0", "d1", "d1", "d2", "d2"]
    ped = normalize_pedigree(ids, sire, dam)
    idx(id) = findfirst(==(id), ped.ids)
    A = additive_relationship(ped)
    D = HSquared.dominance_relationship(ped)

    AA = HSquared.epistatic_relationship(ped; kind = :additive_additive)
    AD = HSquared.epistatic_relationship(ped; kind = :additive_dominance)
    DD = HSquared.epistatic_relationship(ped; kind = :dominance_dominance)
    @test AA == A .* A
    @test AD == A .* D
    @test DD == D .* D
    @test issymmetric(AA)
    @test all(diag(AA) .== 1.0)            # non-inbred: A_ii = 1 → (A∘A)_ii = 1

    # full sibs: A = 1/2, D = 1/4 → A∘A = 1/4, A∘D = 1/8, D∘D = 1/16
    @test AA[idx("x"), idx("y")] ≈ 0.25
    @test AD[idx("x"), idx("y")] ≈ 0.125
    @test DD[idx("x"), idx("y")] ≈ 0.0625
    # paternal half sibs: A = 1/4, D = 0 → A∘A = 1/16, A∘D = 0, D∘D = 0
    @test AA[idx("x"), idx("z")] ≈ 0.0625
    @test AD[idx("x"), idx("z")] ≈ 0.0
    @test DD[idx("x"), idx("z")] ≈ 0.0

    @test HSquared.epistatic_relationship(ids, sire, dam; kind = :additive_additive) == AA
    @test_throws ArgumentError HSquared.epistatic_relationship(ped; kind = :bogus)
end

@testset "Phase 1 metafounder relationship / inverse (supplied Γ, #53)" begin
    # 3 founders + 3 descendants (o3 = s2 × o1, an inbreeding-creating mating).
    ids = ["s1", "s2", "d1", "o1", "o2", "o3"]
    sire = ["0", "0", "0", "s1", "s1", "s2"]
    dam = ["0", "0", "0", "d1", "d1", "o1"]
    ped = normalize_pedigree(ids, sire, dam)
    n = length(ped)
    idx(id) = findfirst(==(id), ped.ids)
    needs = [ped.sire[i] == 0 || ped.dam[i] == 0 for i in 1:n]
    group = [needs[i] ? "base" : "0" for i in 1:n]   # all founders share one metafounder

    # REDUCTION GATE (Γ=0 ⇒ classical founders): A^Γ == standard A, descriptive
    # inverse == pedigree_inverse, metafounder F == standard inbreeding.
    A0 = metafounder_relationship(ped, group, zeros(1, 1))
    @test A0 ≈ additive_relationship(ped) atol = 1e-10
    @test metafounder_relationship_inverse(ped, group, zeros(1, 1)) ≈
          Matrix(pedigree_inverse(ped)) atol = 1e-10
    @test metafounder_inbreeding(ped, group, zeros(1, 1)) ≈
          inbreeding_coefficients(ped) atol = 1e-10

    # SHARED-METAFOUNDER RELATEDNESS GATE (m=1, Γ=[γ]): two founders related by γ,
    # diagonal 1+γ/2 (pins the sign against a γ → −γ flip).
    γ = 0.4
    A = metafounder_relationship(ped, group, fill(γ, 1, 1))
    @test A[idx("s1"), idx("s2")] ≈ γ atol = 1e-12
    @test A[idx("s1"), idx("s1")] ≈ 1 + γ / 2 atol = 1e-12
    @test issymmetric(A)
    # metafounder F = γ − 1 < 0 (the BASE), and a founder's Mendelian sampling
    # variance d = 1 − γ/2 EXCEEDS ½ (heterozygote excess) — directly asserted via
    # the internal combined helpers so the no-clamp / negative-F behaviour is a real
    # tested gate, not just an implicit consequence of the round-trip.
    sc1, dc1, m1, _ = HSquared._metafounder_combined_indices(ped, group)
    Acomb1 = HSquared._metafounder_combined_A(m1, fill(0.4, 1, 1), sc1, dc1)
    Fcomb = [Acomb1[x, x] - 1.0 for x in 1:(m1 + n)]
    @test Fcomb[1] ≈ 0.4 - 1.0 atol = 1e-12                                       # metafounder F = γ−1 = −0.6 < 0
    s1c = m1 + idx("s1")
    @test HSquared._mendelian_sampling_variance(sc1[s1c], dc1[s1c], Fcomb) ≈ 0.8 atol = 1e-12  # d = 1−γ/2 = 0.8 > ½ (un-clamped)
    # animal F stays ≥ 0 in this single-group-per-animal slice (self = 1 + γ/2)
    @test all(metafounder_inbreeding(ped, group, fill(0.1, 1, 1)) .>= -1e-12)

    # INDEPENDENT DENSE TABULAR ORACLE (written here, not calling production), with a
    # two-group Γ so the off-diagonal coupling is exercised. Groups: s1,s2 → A; d1 → B.
    g2 = [group[i] for i in 1:n]
    g2[idx("s1")] = "A"; g2[idx("s2")] = "A"; g2[idx("d1")] = "B"
    Γ2 = [0.5 0.2; 0.2 0.3]
    # oracle over [mf A=1, mf B=2; animals 3..]: map each animal to combined idx
    m = 2
    col = Dict("A" => 1, "B" => 2)
    sc = zeros(Int, m + n); dc = zeros(Int, m + n)
    for i in 1:n
        s = ped.sire[i]; d = ped.dam[i]
        sc[m + i] = s == 0 ? col[g2[i]] : m + s
        dc[m + i] = d == 0 ? col[g2[i]] : m + d
    end
    Ao = zeros(m + n, m + n)
    Ao[1:m, 1:m] = Γ2
    for k in (m + 1):(m + n)
        for j in 1:(k - 1)
            v = 0.5 * (Ao[sc[k], j] + Ao[dc[k], j]); Ao[k, j] = v; Ao[j, k] = v
        end
        Ao[k, k] = 1 + 0.5 * Ao[sc[k], dc[k]]
    end
    @test metafounder_relationship(ped, g2, Γ2) ≈ Ao[(m + 1):end, (m + 1):end] atol = 1e-10

    # ROUND-TRIP GATE (combined sparse inverse): A_combined · metafounder_inverse == I.
    Minv = metafounder_inverse(ped, g2, Γ2)
    @test size(Minv) == (m + n, m + n)
    @test Matrix(Ao) * Matrix(Minv) ≈ Matrix(1.0I, m + n, m + n) atol = 1e-8

    # TWO-INVERSE-DISTINCTNESS GATE: the combined-inverse animal block is NOT the
    # descriptive animal-only inverse (deliberate; guards against conflation).
    animblock = Matrix(Minv)[(m + 1):end, (m + 1):end]
    desc = metafounder_relationship_inverse(ped, g2, Γ2)
    @test maximum(abs.(animblock - desc)) > 1e-6

    # GUARDS
    @test_throws ArgumentError metafounder_inverse(ped, group, zeros(1, 1))           # Γ singular on inverse path
    @test_throws ArgumentError metafounder_relationship(ped, group, [1.0 0.0; 0.0 1.0]) # wrong Γ dimension
    @test_throws ArgumentError metafounder_relationship(ped, group, fill(-1.0, 1, 1))  # Γ not PSD
    badgroup = copy(group); badgroup[idx("s1")] = "0"                                  # founder lost its group label
    @test_throws ArgumentError metafounder_relationship(ped, badgroup, zeros(1, 1))
    @test_throws ArgumentError metafounder_relationship(ped, group[1:5], zeros(1, 1))  # group_of length mismatch

    # convenience (ids, sire, dam, ...) wrappers agree with the Pedigree methods
    @test metafounder_relationship(ids, sire, dam, group, fill(γ, 1, 1)) ≈ A atol = 1e-12
end

@testset "Phase 1 metafounder animal-model MME solve (supplied Γ, #53)" begin
    # Wire the validated metafounder precision inv(A^Γ) into the supplied-variance
    # Henderson MME: an animal-only BLUP under the metafounder-augmented relationship.
    ids = ["s1", "s2", "d1", "o1", "o2", "o3"]
    sire = ["0", "0", "0", "s1", "s1", "s2"]
    dam = ["0", "0", "0", "d1", "d1", "o1"]
    ped = normalize_pedigree(ids, sire, dam)
    n = length(ped)
    group = [(ped.sire[i] == 0 || ped.dam[i] == 0) ? "base" : "0" for i in 1:n]
    y = [5.2, 4.8, 5.0, 5.5, 4.6, 5.1]
    X = ones(n, 1)
    Z = Matrix(1.0I, n, n)
    σa, σe = 1.0, 2.0

    # Γ = 0 REDUCTION: the metafounder solve == the classical animal model
    # (metafounder_relationship_inverse reduces to pedigree_inverse at Γ=0).
    res0 = metafounder_animal_model(y, X, Z, ped, group, zeros(1, 1), σa, σe)
    std = henderson_mme(animal_model_spec(y, X, Z, pedigree_inverse(ped); ids = ped.ids), σa, σe)
    @test res0.beta ≈ std.beta atol = 1e-9
    @test res0.animal_effects.values ≈ std.animal_effects.values atol = 1e-9
    @test collect(res0.animal_effects.ids) == collect(ped.ids)

    # FAITHFUL WRAPPER: equals manually building the metafounder-inverse spec + solving
    Γ = fill(0.3, 1, 1)
    manual = henderson_mme(
        animal_model_spec(y, X, Z, metafounder_relationship_inverse(ped, group, Γ); ids = ped.ids),
        σa, σe)
    res = metafounder_animal_model(y, X, Z, ped, group, Γ, σa, σe)
    @test res.beta ≈ manual.beta atol = 1e-12
    @test res.animal_effects.values ≈ manual.animal_effects.values atol = 1e-12

    # Γ ≠ 0 actually CHANGES the solution (the shared-metafounder base enters)
    @test maximum(abs.(res.animal_effects.values .- res0.animal_effects.values)) > 1e-6

    # guard: Z columns must match the pedigree / Ainv size
    @test_throws ArgumentError metafounder_animal_model(y, X, Z[:, 1:5], ped, group, zeros(1, 1), σa, σe)
end

@testset "Phase 1 HSData ID container" begin
    phenotypes = (
        id = ["animal_1", "animal_1", "animal_2"],
        env = ["E1", "E1", "E3"],
        y = [1.0, 1.5, 2.0],
    )
    pedigree = normalize_pedigree(
        ["founder", "animal_1", "animal_2"],
        ["0", "founder", "founder"],
        ["0", "0", "0"],
    )
    genotypes = [
        0.0 1.0
        1.0 0.0
        2.0 2.0
    ]
    markers = (
        marker = ["m1", "m2"],
        chr = ["1", "2"],
        pos = [10, 20],
    )
    expression = (
        id = ["animal_2", "animal_4"],
        gene1 = [4.0, 5.0],
        gene3 = [3.0, 6.0],
    )
    annotation = (
        gene_id = ["gene1", "gene2", "gene2"],
        chromosome = ["1", "1", "2"],
    )
    environment = (
        env = ["E1", "E2", "E2"],
        temperature = [18.0, 20.0, 21.0],
    )

    data = HSData(
        phenotypes;
        id = :id,
        pedigree = pedigree,
        genotypes = genotypes,
        genotype_ids = ["animal_1", "animal_3", "founder"],
        genotype_marker_ids = ["m2", "m1"],
        markers = markers,
        expression = expression,
        expression_id = :id,
        annotation = annotation,
        annotation_id = :gene_id,
        environment = environment,
        environment_id = :env,
    )

    @test data isa HSData
    @test data.pedigree === pedigree
    @test data.environment_spec isa HSEnvironmentSpec
    @test data.environment_spec.key == :env
    @test data.environment_spec.phenotype_environment_ids == ["E1", "E3"]
    @test data.environment_spec.environment_ids == ["E1", "E2"]
    @test data.environment_spec.phenotypes_without_environment == ["E3"]
    @test data.environment_spec.environment_without_phenotypes == ["E2"]
    @test data.environment_spec.duplicate_environment_ids == ["E2"]
    @test data.annotation_spec isa HSAnnotationSpec
    @test data.annotation_spec.key == :gene_id
    @test data.annotation_spec.annotation_features == ["gene1", "gene2"]
    @test data.annotation_spec.expression_features == ["gene1", "gene3"]
    @test data.annotation_spec.expression_without_annotation == ["gene3"]
    @test data.annotation_spec.annotation_without_expression == ["gene2"]
    @test data.annotation_spec.duplicate_annotation_features == ["gene2"]
    @test id_map(data) isa HSDataIDMap
    @test id_map(data).phenotype_ids == ["animal_1", "animal_2"]
    @test id_map(data).pedigree_ids == pedigree.ids
    @test id_map(data).genotype_ids == ["animal_1", "animal_3", "founder"]
    @test id_map(data).expression_ids == ["animal_2", "animal_4"]
    @test id_map(data).phenotypes_without_pedigree == []
    @test id_map(data).phenotypes_without_genotypes == ["animal_2"]
    @test id_map(data).phenotypes_without_expression == ["animal_1"]
    @test id_map(data).genotypes_without_phenotypes == ["animal_3", "founder"]
    @test id_map(data).expression_without_phenotypes == ["animal_4"]
    @test data.marker_spec.marker_ids == ["m1", "m2"]
    @test data.marker_spec.chromosome == ["1", "2"]
    @test data.marker_spec.position == [10.0, 20.0]
    @test data.marker_spec.columns == (marker = :marker, chromosome = :chr, position = :pos)
    @test data.genotype_marker_spec.marker_ids == ["m2", "m1"]
    @test data.genotype_marker_spec.marker_map_index == [2, 1]
    status = data_status(data)
    @test status isa HSDataStatus
    @test status.components == [:phenotypes, :pedigree, :genotypes, :markers, :expression, :annotation, :environment]
    @test [row.metric for row in status.id_overlap] == [
        "phenotype_ids",
        "pedigree_ids",
        "genotype_ids",
        "expression_ids",
        "phenotypes_without_pedigree",
        "phenotypes_without_genotypes",
        "genotypes_without_phenotypes",
        "phenotypes_without_expression",
        "expression_without_phenotypes",
    ]
    @test [row.count for row in status.id_overlap] == [2, 3, 3, 2, 0, 1, 2, 1, 1]
    @test status.pedigree_status isa Vector{HSDataPedigreeStatusRow}
    @test [row.metric for row in status.pedigree_status] == [
        "pedigree_rows",
        "pedigree_ids",
        "phenotype_ids_with_pedigree",
        "pedigree_only_ids",
        "founders",
        "nonfounders",
        "known_sire_links",
        "known_dam_links",
        "missing_known_parent_ids",
        "duplicate_pedigree_ids",
        "self_parent_rows",
        "same_known_parent_rows",
    ]
    @test [row.count for row in status.pedigree_status] == [3, 3, 2, 1, 1, 2, 2, 0, 0, 0, 0, 0]
    @test [row.metric for row in status.marker_status] == [
        "marker_map_markers",
        "genotype_marker_columns",
        "aligned_marker_columns",
        "chromosomes",
        "position_min",
        "position_max",
        "alignment",
    ]
    @test [row.value for row in status.marker_status] == ["2", "2", "2", "2", "10.0", "20.0", "checked"]
    @test status.genotype_status isa Vector{HSDataGenotypeStatusRow}
    @test [row.metric for row in status.genotype_status] == [
        "genotype_rows",
        "genotype_ids",
        "genotype_marker_columns",
        "named_genotype_marker_columns",
        "unnamed_genotype_marker_columns",
        "duplicate_genotype_marker_columns",
        "missing_genotype_values",
        "component_type",
    ]
    @test [row.value for row in status.genotype_status] == ["3", "3", "2", "0", "2", "0", "0", "matrix"]
    @test status.expression_status isa Vector{HSDataExpressionStatusRow}
    @test [row.metric for row in status.expression_status] == [
        "expression_rows",
        "expression_ids",
        "expression_features",
        "named_expression_features",
        "unnamed_expression_features",
        "duplicate_expression_features",
        "component_type",
    ]
    @test [row.value for row in status.expression_status] == ["2", "2", "2", "2", "0", "0", "table"]
    @test status.annotation_status isa Vector{HSDataAnnotationStatusRow}
    @test [row.metric for row in status.annotation_status] == [
        "annotation_rows",
        "annotation_key",
        "annotation_features",
        "expression_features",
        "expression_features_with_annotation",
        "annotation_only_features",
        "expression_features_without_annotation",
        "duplicate_annotation_features",
    ]
    @test [row.value for row in status.annotation_status] == ["3", "gene_id", "2", "2", "1", "1", "1", "1"]
    @test status.environment_status isa Vector{HSDataEnvironmentStatusRow}
    @test [row.metric for row in status.environment_status] == [
        "environment_rows",
        "environment_key",
        "environment_ids",
        "phenotype_environment_ids",
        "phenotype_environment_ids_with_metadata",
        "environment_only_ids",
        "phenotype_environment_ids_without_metadata",
        "duplicate_environment_ids",
    ]
    @test [row.value for row in status.environment_status] == ["3", "env", "2", "2", "1", "1", "1", "1"]
    @test occursin("HSDataStatus", sprint(show, status))

    raw_pedigree = (
        id = ["animal_1", "animal_2", "founder"],
        sire = ["founder", "founder", "0"],
        dam = ["0", "0", "0"],
    )
    raw_data = HSData(phenotypes; pedigree = raw_pedigree)
    @test id_map(raw_data).pedigree_ids == ["animal_1", "animal_2", "founder"]
    @test [row.count for row in data_status(raw_data).pedigree_status] == [3, 3, 2, 1, 1, 2, 2, 0, 0, 0, 0, 0]

    warning_pedigree_data = HSData(
        (id = ["a"], y = [1.0]);
        pedigree = (
            id = ["a", "b", "b", "c", "d"],
            sire = Any[missing, "ghost", missing, "a", "d"],
            dam = Any[missing, "a", missing, "a", "d"],
        ),
    )
    warning_status = data_status(warning_pedigree_data).pedigree_status
    warning_counts = Dict(row.metric => row.count for row in warning_status)
    @test warning_counts["pedigree_rows"] == 5
    @test warning_counts["pedigree_ids"] == 4
    @test warning_counts["phenotype_ids_with_pedigree"] == 1
    @test warning_counts["pedigree_only_ids"] == 3
    @test warning_counts["founders"] == 2
    @test warning_counts["nonfounders"] == 3
    @test warning_counts["known_sire_links"] == 3
    @test warning_counts["known_dam_links"] == 3
    @test warning_counts["missing_known_parent_ids"] == 1
    @test warning_counts["duplicate_pedigree_ids"] == 1
    @test warning_counts["self_parent_rows"] == 1
    @test warning_counts["same_known_parent_rows"] == 2

    genotype_table = (
        id = ["animal_1", "animal_2"],
        m2 = [1, 0],
        m1 = [0, 2],
    )
    table_data = HSData(
        phenotypes;
        genotypes = genotype_table,
        markers = (snp = ["m1", "m2"], chrom = ["1", "1"], bp = ["5", "7"]),
    )
    @test table_data.marker_spec.columns == (marker = :snp, chromosome = :chrom, position = :bp)
    @test table_data.genotype_marker_spec.marker_ids == ["m2", "m1"]
    @test table_data.genotype_marker_spec.marker_map_index == [2, 1]

    zero_chromosome_data = HSData(phenotypes; markers = (marker = ["m1"], chr = ["0"], pos = [0]))
    @test zero_chromosome_data.marker_spec.chromosome == ["0"]

    marker_only_status = data_status(HSData(phenotypes; markers = (marker = ["m1"], chr = ["1"], pos = [10])))
    @test [row.value for row in marker_only_status.marker_status] ==
          ["1", "0", "0", "1", "10.0", "10.0", "not_checked_no_genotypes"]

    genotype_only_status = data_status(
        HSData(
            phenotypes;
            genotypes = genotypes,
            genotype_ids = ["animal_1", "animal_3", "founder"],
        ),
    )
    @test [row.value for row in genotype_only_status.marker_status] ==
          ["0", "2", "0", "not_available", "not_available", "not_available", "not_checked_no_marker_map"]
    @test [row.value for row in genotype_only_status.genotype_status] == ["3", "3", "2", "0", "2", "0", "0", "matrix"]

    @test data_status(HSData(phenotypes)).marker_status === nothing
    @test data_status(HSData(phenotypes)).genotype_status === nothing
    @test data_status(HSData(phenotypes)).pedigree_status === nothing
    @test data_status(HSData(phenotypes)).expression_status === nothing
    @test data_status(HSData(phenotypes)).annotation_status === nothing
    @test data_status(HSData(phenotypes)).environment_status === nothing

    genotype_status_data = HSData(
        (id = ["a", "b"], y = [1.0, 2.0]);
        genotypes = (id = ["a", "b"], m1 = [0, missing], m2 = [1, 2]),
    )
    @test [row.value for row in data_status(genotype_status_data).genotype_status] ==
          ["2", "2", "2", "2", "0", "0", "1", "table"]

    custom_id_marker_status = data_status(
        HSData(
            (id = ["a", "b"], y = [1.0, 2.0]);
            genotypes = (sample = ["a", "b"], m1 = [0, 1]),
            genotype_id = :sample,
        ),
    ).marker_status
    @test [row.value for row in custom_id_marker_status] ==
          ["0", "1", "0", "not_available", "not_available", "not_available", "not_checked_no_marker_map"]

    duplicate_genotypes = Dict(
        :id => ["a", "b"],
        :m1 => [0, 1],
        "m1" => [2, 3],
    )
    @test [row.value for row in data_status(HSData((id = ["a", "b"], y = [1.0, 2.0]); genotypes = duplicate_genotypes)).genotype_status] ==
          ["2", "2", "2", "2", "0", "1", "0", "table"]

    matrix_expression_status = data_status(
        HSData(
            (id = ["a", "b"], y = [1.0, 2.0]);
            expression = [1.0 2.0 3.0; 4.0 5.0 6.0],
            expression_ids = ["a", "b"],
        ),
    ).expression_status
    @test [row.value for row in matrix_expression_status] == ["2", "2", "3", "0", "3", "0", "matrix"]

    @test [row.value for row in data_status(HSData((id = ["a"], y = [1.0]); expression = (id = ["a"],))).expression_status] ==
          ["1", "1", "0", "0", "0", "0", "table"]

    unkeyed_annotation_status = data_status(
        HSData(
            (id = ["a"], y = [1.0]);
            annotation = (gene = ["gene1"], chr = ["1"]),
        ),
    ).annotation_status
    @test [row.value for row in unkeyed_annotation_status] == [
        "1",
        "not_checked_no_annotation_id",
        "not_available",
        "not_available",
        "not_available",
        "not_available",
        "not_available",
        "not_available",
    ]

    unkeyed_environment_status = data_status(
        HSData(
            (id = ["a"], y = [1.0]);
            environment = (env = ["E1"], rainfall = [4.0]),
        ),
    ).environment_status
    @test [row.value for row in unkeyed_environment_status] == [
        "1",
        "not_checked_no_environment_id",
        "not_available",
        "not_available",
        "not_available",
        "not_available",
        "not_available",
        "not_available",
    ]

    @test_throws ArgumentError HSData((id = ["animal_1", missing], y = [1.0, 2.0]))
    @test_throws ArgumentError HSData(phenotypes; pedigree = (id = ["animal_1"],))
    @test_throws ArgumentError HSData(phenotypes; genotypes = genotypes)
    @test_throws ArgumentError HSData(phenotypes; genotypes = genotypes, genotype_ids = ["a"])
    @test_throws ArgumentError HSData(phenotypes; genotypes = genotypes, genotype_ids = ["a", "a", "b"])
    @test_throws ArgumentError HSData(; phenotypes = (animal = ["a"], y = [1.0]))
    @test_throws ArgumentError HSData(phenotypes; markers = (marker = ["m1"], chr = ["1"]))
    @test_throws ArgumentError HSData(phenotypes; markers = (marker = ["m1", "m1"], chr = ["1", "1"], pos = [1, 2]))
    @test_throws ArgumentError HSData(phenotypes; markers = (marker = ["m1"], chr = [""], pos = [1]))
    @test_throws ArgumentError HSData(phenotypes; markers = (marker = ["m1"], chr = ["1"], pos = [-1]))
    @test_throws ArgumentError HSData(
        phenotypes;
        genotypes = genotypes,
        genotype_ids = ["animal_1", "animal_3", "founder"],
        markers = markers,
    )
    @test_throws ArgumentError HSData(
        phenotypes;
        genotypes = genotypes,
        genotype_ids = ["animal_1", "animal_3", "founder"],
        genotype_marker_ids = ["m1", "m_extra"],
        markers = markers,
    )
    @test_throws ArgumentError HSData(
        phenotypes;
        genotypes = (id = ["animal_1"],),
        markers = (marker = ["m1"], chr = ["1"], pos = [1]),
    )
    @test_throws ArgumentError HSData(phenotypes; annotation_id = :gene_id)
    @test_throws ArgumentError HSData(phenotypes; annotation = [1 2; 3 4])
    @test_throws ArgumentError HSData(phenotypes; annotation = (gene_id = ["gene1"],), annotation_id = "")
    @test_throws ArgumentError HSData(phenotypes; annotation = (feature = ["gene1"],), annotation_id = :gene_id)
    @test_throws ArgumentError HSData(
        phenotypes;
        expression = [1.0 2.0; 3.0 4.0],
        expression_ids = ["animal_1", "animal_2"],
        annotation = (gene_id = ["gene1"],),
        annotation_id = :gene_id,
    )
    @test_throws ArgumentError HSData(
        phenotypes;
        expression = (id = ["animal_1"],),
        annotation = (gene_id = ["gene1"],),
        annotation_id = :gene_id,
    )
    @test_throws ArgumentError HSData(
        phenotypes;
        annotation = (gene_id = [missing],),
        annotation_id = :gene_id,
    )
    @test_throws ArgumentError HSData(phenotypes; environment_id = :env)
    @test_throws ArgumentError HSData(phenotypes; environment = [1 2; 3 4])
    @test_throws ArgumentError HSData(phenotypes; environment = (env = ["E1"],), environment_id = "")
    @test_throws ArgumentError HSData((id = ["a"], y = [1.0]); environment = (env = ["E1"],), environment_id = :env)
    @test_throws ArgumentError HSData(
        (id = ["a"], env = [missing], y = [1.0]);
        environment = (env = ["E1"],),
        environment_id = :env,
    )
    @test_throws ArgumentError HSData(
        (id = ["a"], env = ["E1"], y = [1.0]);
        environment = (env = [""],),
        environment_id = :env,
    )
end

@testset "Phase 1 sparse CSC bridge marshalling" begin
    Z = sparse(
        [1, 3, 2, 4],
        [1, 1, 3, 3],
        [1.0, 2.0, 3.0, 4.0],
        4,
        3,
    )

    from_r_slots = sparse_csc_matrix(
        size(Z, 1),
        size(Z, 2),
        Z.colptr .- 1,
        Z.rowval .- 1,
        Z.nzval,
    )
    @test from_r_slots isa SparseMatrixCSC{Float64,Int}
    @test from_r_slots == Z

    from_julia_slots = sparse_csc_matrix(
        size(Z, 1),
        size(Z, 2),
        Z.colptr,
        Z.rowval,
        Z.nzval;
        index_base = :one,
    )
    @test from_julia_slots == Z
    @test sparse_csc_matrix(4, 3, Z.colptr .- 1, Z.rowval .- 1, Z.nzval; index_base = "r") == Z
    @test sparse_csc_matrix(4, 3, Z.colptr, Z.rowval, Z.nzval; index_base = "julia") == Z

    y = [1.0, 2.0, 3.0, 4.0]
    X = ones(4, 1)
    Ainv = sparse(I, 3, 3)
    fit_from_slots = fit_animal_model(
        y,
        X,
        from_r_slots,
        Ainv;
        ids = ["a", "b", "c"],
        method = :ML,
        initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
        iterations = 25,
    )
    fit_from_sparse = fit_animal_model(
        y,
        X,
        Z,
        Ainv;
        ids = ["a", "b", "c"],
        method = :ML,
        initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
        iterations = 25,
    )
    @test fit_from_slots.likelihood.loglik ≈ fit_from_sparse.likelihood.loglik

    @test_throws ArgumentError sparse_csc_matrix(0, 3, Z.colptr .- 1, Z.rowval .- 1, Z.nzval)
    @test_throws ArgumentError sparse_csc_matrix(4, 0, Z.colptr .- 1, Z.rowval .- 1, Z.nzval)
    @test_throws ArgumentError sparse_csc_matrix(4, 3, [0, 2], Z.rowval .- 1, Z.nzval)
    @test_throws ArgumentError sparse_csc_matrix(4, 3, [1, 2, 3, 5], Z.rowval .- 1, Z.nzval)
    @test_throws ArgumentError sparse_csc_matrix(4, 3, [0, 3, 2, 4], Z.rowval .- 1, Z.nzval)
    @test_throws ArgumentError sparse_csc_matrix(4, 3, Z.colptr .- 1, [0, 4, 1, 3], Z.nzval)
    @test_throws ArgumentError sparse_csc_matrix(4, 3, Z.colptr .- 1, [2, 0, 1, 3], Z.nzval)
    @test_throws ArgumentError sparse_csc_matrix(4, 3, Z.colptr .- 1, Z.rowval .- 1, Z.nzval[1:3])
    @test_throws ArgumentError sparse_csc_matrix(4, 3, Z.colptr .- 1, Z.rowval .- 1, Z.nzval; index_base = :two)
end

@testset "Phase 1 animal model spec validation" begin
    y = [1.0, 2.0, 3.0]
    X = [1.0 0.0; 1.0 1.0; 1.0 2.0]
    Z = sparse(I, 3, 3)
    Ainv = sparse(I, 3, 3)

    spec = animal_model_spec(y, X, Z, Ainv; ids = ["a", "b", "c"], method = "reml")

    @test spec.y === y
    @test spec.X === X
    @test spec.Z === Z
    @test spec.Ainv === Ainv
    @test spec.ids == ["a", "b", "c"]
    @test spec.family isa GaussianFamily
    @test spec.method == :REML

    ml_spec = animal_model_spec(y, X, Z, Ainv; method = :ml)
    @test ml_spec.ids == [1, 2, 3]
    @test ml_spec.method == :ML

    @test_throws ArgumentError animal_model_spec(y, X[1:2, :], Z, Ainv)
    @test_throws ArgumentError animal_model_spec(y, X, Z[1:2, :], Ainv)
    @test_throws ArgumentError animal_model_spec(y, X, Z[:, 1:2], Ainv)
    @test_throws ArgumentError animal_model_spec(y, X, Z, sparse(ones(2, 3)))
    @test_throws ArgumentError animal_model_spec(y, X, Z, Ainv; ids = ["a", "b"])
    @test_throws ArgumentError animal_model_spec(y, X, Z, Ainv; family = :gaussian)
    @test_throws ArgumentError animal_model_spec(y, X, Z, Ainv; method = :AI_REML)
end

@testset "Phase 1 Gaussian likelihood evaluation" begin
    y = [1.0, 2.0, 3.0]
    X = ones(3, 1)
    Z = sparse(I, 3, 3)
    Ainv = sparse(I, 3, 3)
    spec = animal_model_spec(y, X, Z, Ainv)

    ml = gaussian_loglik(spec, 1.0, 1.0; method = :ML)
    @test ml.method == :ML
    @test ml.beta ≈ [2.0]
    @test ml.sigma_a2 == 1.0
    @test ml.sigma_e2 == 1.0
    @test ml.nobs == 3
    @test ml.nfixed == 1
    @test ml.loglik ≈ -0.5 * (3 * log(2 * pi) + 3 * log(2.0) + 1.0)

    reml = gaussian_loglik(spec, 1.0, 1.0)
    @test reml.method == :REML
    @test reml.beta ≈ [2.0]
    @test reml.loglik ≈ -0.5 * (2 * log(2 * pi) + 3 * log(2.0) + log(1.5) + 1.0)

    sparse_reml = sparse_reml_loglik(spec, 1.0, 1.0)
    @test sparse_reml.method == :REML
    @test sparse_reml.beta ≈ reml.beta
    @test sparse_reml.loglik ≈ reml.loglik
    @test sparse_reml.sigma_a2 == 1.0
    @test sparse_reml.sigma_e2 == 1.0

    guarded = gaussian_loglik(spec, 1.0, 1.0; max_dense_cells = 18)
    @test guarded.loglik ≈ reml.loglik

    @test_throws ArgumentError gaussian_loglik(spec, 0.0, 1.0)
    @test_throws ArgumentError gaussian_loglik(spec, 1.0, -1.0)
    @test_throws ArgumentError sparse_reml_loglik(spec, 0.0, 1.0)
    @test_throws ArgumentError sparse_reml_loglik(spec, 1.0, -1.0)
    @test_throws ArgumentError gaussian_loglik(spec, 1.0, 1.0; method = :AI_REML)
    @test_throws ArgumentError gaussian_loglik(spec, 1.0, 1.0; max_dense_cells = 17)
    @test_throws ArgumentError gaussian_loglik(spec, 1.0, 1.0; max_dense_cells = 0)
    saturated = animal_model_spec(y, Matrix(I, 3, 3), Z, Ainv)
    @test_throws ArgumentError gaussian_loglik(saturated, 1.0, 1.0)
    @test_throws ArgumentError sparse_reml_loglik(saturated, 1.0, 1.0)
end

@testset "Phase 1 dense variance component fitting" begin
    ids = ["sire", "dam", "calf"]
    ped = normalize_pedigree(ids, ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    y = [1.0, 2.5, 4.0]
    X = ones(3, 1)
    Z = sparse(I, 3, 3)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :ML)

    start = gaussian_loglik(spec, 1.0, 1.0; method = :ML)
    fit = fit_variance_components(spec; initial = (sigma_a2 = 0.5, sigma_e2 = 0.5), method = :ML)

    @test fit isa AnimalModelFit
    @test fit.spec === spec
    @test fit.likelihood.method == :ML
    @test fit.likelihood.loglik >= start.loglik
    @test fit.variance_components.sigma_a2 > 0
    @test fit.variance_components.sigma_e2 > 0
    @test fit.iterations > 0
    @test fit.optimizer_status in ("converged", "not_converged")

    fit2 = fit_animal_model(spec; initial = [1.0, 1.0], iterations = 100)
    @test fit2 isa AnimalModelFit

    reml_spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    sparse_start = sparse_reml_loglik(reml_spec, 1.0, 1.0)
    sparse_fit = fit_sparse_reml(reml_spec; initial = (sigma_a2 = 0.8, sigma_e2 = 0.8), iterations = 100)
    @test sparse_fit isa AnimalModelFit
    @test sparse_fit.spec === reml_spec
    @test sparse_fit.target == :sparse_reml
    @test sparse_fit.likelihood.method == :REML
    @test sparse_fit.likelihood.loglik >= sparse_start.loglik
    @test sparse_fit.variance_components.sigma_a2 > 0
    @test sparse_fit.variance_components.sigma_e2 > 0
    @test sparse_fit.optimizer_status in ("converged", "not_converged")

    target_sparse = fit_animal_model(
        reml_spec;
        target = :sparse_reml,
        initial = [0.8, 0.8],
        iterations = 100,
    )
    @test target_sparse isa AnimalModelFit
    @test target_sparse.target == :sparse_reml
    @test target_sparse.likelihood.loglik ≈ sparse_fit.likelihood.loglik

    target_mme = fit_animal_model(
        spec;
        target = :henderson_mme,
        variance_components = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    )
    direct_mme = henderson_mme(spec, 1.0, 1.0)
    @test target_mme isa HendersonMMEResult
    @test variance_components(target_mme) == (sigma_a2 = 1.0, sigma_e2 = 1.0)
    @test isapprox(fixed_effects(target_mme), fixed_effects(direct_mme))
    @test isapprox(breeding_values(target_mme).values, breeding_values(direct_mme).values)
    @test_throws ArgumentError fit_variance_components(spec; initial = (sigma_a2 = 1.0,))
    @test_throws ArgumentError fit_variance_components(spec; initial = [1.0])
    @test_throws ArgumentError fit_variance_components(spec; initial = (sigma_a2 = -1.0, sigma_e2 = 1.0))
    @test_throws ArgumentError fit_variance_components(spec; max_dense_cells = 17)
    @test_throws ArgumentError fit_sparse_reml(spec)
    @test_throws ArgumentError fit_sparse_reml(reml_spec; initial = (sigma_a2 = -1.0, sigma_e2 = 1.0))
    @test_throws ArgumentError fit_animal_model(spec; target = :sparse_reml)
    @test_throws ArgumentError fit_animal_model(
        reml_spec;
        target = :sparse_reml,
        variance_components = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    )
    @test_throws ArgumentError fit_animal_model(spec; max_dense_cells = 17)
    @test_throws ArgumentError fit_animal_model(
        spec;
        target = :henderson_mme,
    )
    @test_throws ArgumentError fit_animal_model(
        spec;
        target = :henderson_mme,
        variance_components = (sigma_a2 = 1.0, sigma_e2 = 1.0),
        initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    )
    @test_throws ArgumentError fit_animal_model(
        spec;
        target = :variance_components,
        variance_components = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    )
    @test_throws ArgumentError fit_animal_model(spec; target = :unknown)
end

@testset "Phase 1 dense fit extractors" begin
    y = [1.0, 2.0, 3.0]
    X = ones(3, 1)
    Z = sparse(I, 3, 3)
    Ainv = sparse(I, 3, 3)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ["a", "b", "c"], method = :ML)
    likelihood = gaussian_loglik(spec, 1.0, 1.0; method = :ML)
    fit = AnimalModelFit(
        spec,
        likelihood,
        (sigma_a2 = 1.0, sigma_e2 = 1.0),
        true,
        "test",
        0,
    )

    vc = variance_components(fit)
    @test vc.sigma_a2 == 1.0
    @test vc.sigma_e2 == 1.0
    @test fixed_effects(fit) ≈ [2.0]

    ebv = breeding_values(fit)
    @test ebv isa BreedingValues
    @test ebv.ids == ["a", "b", "c"]
    @test ebv.values ≈ [-0.5, 0.0, 0.5]
    @test EBV(fit).ids == ebv.ids
    @test isapprox(EBV(fit).values, ebv.values)
    @test BLUP(fit).ids == ebv.ids
    @test isapprox(BLUP(fit).values, ebv.values)

    @test fitted_values(fit) ≈ [1.5, 2.0, 2.5]
    @test fitted_values(fit; include_random = false) ≈ [2.0, 2.0, 2.0]
    @test heritability(fit) ≈ 0.5
    @test prediction_error_variance(fit).ids == ["a", "b", "c"]
    @test prediction_error_variance(fit).values ≈ diag(_mme_inverse_random_block_for_test(X, Z, Ainv, 1.0, 1.0))
    @test reliability(fit).ids == ["a", "b", "c"]
    @test reliability(fit).values ≈ 1 .- prediction_error_variance(fit).values
    @test accuracy(fit).ids == ["a", "b", "c"]
    @test isapprox(accuracy(fit).values, sqrt.(reliability(fit).values))
    @test_throws ArgumentError HSquared._accuracy_from_reliability((ids = ["a"], values = [1.1]))
    @test_throws ArgumentError HSquared._accuracy_from_reliability((ids = ["a"], values = [NaN]))
    @test_throws ArgumentError HSquared._accuracy_from_reliability((ids = ["a", "b"], values = [0.5]))
    mme = henderson_mme(spec, vc.sigma_a2, vc.sigma_e2)
    @test breeding_values(fit).ids == breeding_values(mme).ids
    @test isapprox(breeding_values(fit).values, breeding_values(mme).values)
    @test EBV(mme).ids == ebv.ids
    @test isapprox(EBV(mme).values, ebv.values)
    @test BLUP(mme).ids == ebv.ids
    @test isapprox(BLUP(mme).values, ebv.values)
    @test accuracy(mme).ids == ["a", "b", "c"]
    @test isapprox(accuracy(mme).values, sqrt.(reliability(mme).values))
    @test isapprox(fitted_values(fit), fitted_values(mme))
    @test isapprox(fitted_values(fit; include_random = false), fitted_values(mme; include_random = false))

    payload = result_payload(fit)
    @test propertynames(payload) == (
        :variance_components,
        :heritability,
        :breeding_values,
        :fixed_effects,
        :random_effects,
        :loglik,
        :df,
        :nobs,
        :predictions,
        :prediction_error_variance,
        :reliability,
        :diagnostics,
        :converged,
    )
    @test payload.variance_components == vc
    @test payload.heritability ≈ 0.5
    @test payload.breeding_values.ids == ["a", "b", "c"]
    @test payload.breeding_values.values ≈ [-0.5, 0.0, 0.5]
    @test payload.fixed_effects ≈ [2.0]
    @test payload.random_effects.animal.values ≈ payload.breeding_values.values
    @test payload.loglik == likelihood.loglik
    @test payload.df == 3
    @test payload.nobs == 3
    @test payload.predictions ≈ [1.5, 2.0, 2.5]
    # #43: PEV/reliability are now standard payload fields, computed via the
    # sparse Takahashi selected inverse (:selinv, cost Θ(Σⱼ|L[:,j]|²)), shaped
    # (ids, values) to match the R bridge's hs_julia_id_values() unpack (hsquared#21).
    # (Non-trivial off-diagonal-Ainv / nfixed>1 parity is in the selinv testset.)
    @test payload.prediction_error_variance.ids == ["a", "b", "c"]
    @test payload.prediction_error_variance.values ≈
          prediction_error_variance(fit; method = :selinv).values
    @test payload.prediction_error_variance.values ≈
          prediction_error_variance(fit; method = :dense).values
    @test payload.reliability.ids == ["a", "b", "c"]
    @test payload.reliability.values ≈ reliability(fit; method = :selinv).values
    @test payload.diagnostics.converged == true
    @test payload.diagnostics.optimizer_status == "test"
    @test payload.diagnostics.method == :ML
    @test payload.diagnostics.dense_validation_path == true
    @test payload.converged == true

    diagnostics = fit_diagnostics(fit)
    @test diagnostics.engine == :julia
    @test diagnostics.result_type == :animal_model_fit
    @test diagnostics.target == :variance_components
    @test fit.target == :variance_components
    @test diagnostics.method == :ML
    @test diagnostics.family == :gaussian
    @test diagnostics.converged == true
    @test diagnostics.optimizer_status == "test"
    @test diagnostics.iterations == 0
    @test diagnostics.loglik == likelihood.loglik
    @test diagnostics.df == 3
    @test diagnostics.nobs == 3
    @test diagnostics.dense_validation_path == true
    @test diagnostics.sparse_mme_path == false
    @test diagnostics.variance_components_source == :estimated_dense_validation

    sparse_fit = AnimalModelFit(
        animal_model_spec(y, X, Z, Ainv; ids = ["a", "b", "c"], method = :REML),
        sparse_reml_loglik(animal_model_spec(y, X, Z, Ainv; ids = ["a", "b", "c"], method = :REML), 1.0, 1.0),
        (sigma_a2 = 1.0, sigma_e2 = 1.0),
        true,
        "sparse_test",
        0,
        :sparse_reml,
        false,
        true,
        :estimated_sparse_reml_validation,
    )
    sparse_diagnostics = fit_diagnostics(sparse_fit)
    @test sparse_diagnostics.target == :sparse_reml
    @test sparse_diagnostics.method == :REML
    @test sparse_diagnostics.dense_validation_path == false
    @test sparse_diagnostics.sparse_mme_path == true
    @test sparse_diagnostics.variance_components_source == :estimated_sparse_reml_validation

    mme_diagnostics = fit_diagnostics(mme)
    @test mme_diagnostics.engine == :julia
    @test mme_diagnostics.result_type == :henderson_mme
    @test mme_diagnostics.target == :henderson_mme
    @test mme_diagnostics.method == :ML
    @test mme_diagnostics.family == :gaussian
    @test mme_diagnostics.converged == true
    @test mme_diagnostics.optimizer_status == "not_applicable"
    @test mme_diagnostics.iterations == 0
    @test mme_diagnostics.loglik === nothing
    @test mme_diagnostics.df === nothing
    @test mme_diagnostics.nobs == 3
    @test mme_diagnostics.dense_validation_path == false
    @test mme_diagnostics.sparse_mme_path == true
    @test mme_diagnostics.variance_components_source == :supplied
end

@testset "Phase 1 bridge payload fit target" begin
    payload_pedigree_id = ["sire", "dam", "calf"]
    payload_pedigree_sire = ["0", "0", "sire"]
    payload_pedigree_dam = ["0", "0", "dam"]
    payload_sire_index = [0, 0, 1]
    payload_dam_index = [0, 0, 2]
    payload_original_order = [1, 2, 3]
    ids = payload_pedigree_id

    ped = normalize_pedigree(payload_pedigree_id, payload_pedigree_sire, payload_pedigree_dam)
    @test ped.ids == ids
    @test ped.sire == payload_sire_index
    @test ped.dam == payload_dam_index
    @test ped.original_order == payload_original_order

    y = [1.0, 2.5, 4.0]
    X = ones(3, 1)
    Z = sparse(I, 3, 3)
    Ainv = pedigree_inverse(ped)

    @test size(Z) == (length(y), length(ids))
    @test size(Ainv) == (length(ids), length(ids))

    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :ML)
    spec_fit = fit_animal_model(spec; initial = (sigma_a2 = 0.8, sigma_e2 = 0.4))
    payload_fit = fit_animal_model(
        y,
        X,
        Z,
        Ainv;
        ids = ped.ids,
        method = :ML,
        initial = (sigma_a2 = 0.8, sigma_e2 = 0.4),
    )

    @test payload_fit isa AnimalModelFit
    @test payload_fit.spec.ids == spec.ids
    @test payload_fit.spec.method == :ML
    @test payload_fit.likelihood.loglik ≈ spec_fit.likelihood.loglik
    @test payload_fit.variance_components.sigma_a2 ≈ spec_fit.variance_components.sigma_a2
    @test payload_fit.variance_components.sigma_e2 ≈ spec_fit.variance_components.sigma_e2
    @test breeding_values(payload_fit).ids == ped.ids
    payload_mme = fit_animal_model(
        y,
        X,
        Z,
        Ainv;
        ids = ped.ids,
        method = :ML,
        target = "henderson_mme",
        variance_components = [1.2, 0.8],
    )
    @test payload_mme isa HendersonMMEResult
    @test payload_mme.spec.ids == ped.ids
    @test payload_mme.spec.method == :ML
    @test variance_components(payload_mme) == (sigma_a2 = 1.2, sigma_e2 = 0.8)

    payload_sparse = fit_animal_model(
        y,
        X,
        Z,
        Ainv;
        ids = ped.ids,
        method = :REML,
        target = "sparse_reml",
        initial = [0.8, 0.8],
        iterations = 100,
    )
    @test payload_sparse isa AnimalModelFit
    @test payload_sparse.target == :sparse_reml
    @test payload_sparse.spec.ids == ped.ids
    @test payload_sparse.spec.method == :REML

    @test_throws ArgumentError fit_animal_model(y[1:2], X, Z, Ainv; ids = ped.ids)
    @test_throws ArgumentError fit_animal_model(y, X, Z, Ainv; ids = ["a"], method = :ML)
    @test_throws ArgumentError fit_animal_model(
        y,
        X,
        Z,
        Ainv;
        ids = ped.ids,
        method = :ML,
        max_dense_cells = 17,
    )
end

@testset "Phase 1 Henderson MME supplied-variance validation fixture" begin
    ids = ["founder_a", "founder_b", "animal_1", "animal_2", "animal_3"]
    ped = normalize_pedigree(
        ids,
        ["0", "0", "founder_a", "founder_a", "animal_1"],
        ["0", "0", "founder_b", "founder_b", "animal_2"],
    )
    Ainv = pedigree_inverse(ped)
    expected_ainv = [
        2.0 1.0 -1.0 -1.0 0.0
        1.0 2.0 -1.0 -1.0 0.0
        -1.0 -1.0 2.5 0.5 -1.0
        -1.0 -1.0 0.5 2.5 -1.0
        0.0 0.0 -1.0 -1.0 2.0
    ]

    y = [3.2, 4.1, 5.4, 5.9]
    X = [
        1.0 0.0
        1.0 1.0
        1.0 0.0
        1.0 1.0
    ]
    Z = sparse(
        [1, 2, 3, 4],
        [3, 4, 5, 5],
        ones(4),
        4,
        5,
    )
    sigma_a2 = 1.2
    sigma_e2 = 0.8
    expected_beta = [3.898701298701298, 0.6454545454545471]
    expected_u = [
        0.0,
        0.0,
        -0.054545454545454695,
        0.05454545454545385,
        0.8571428571428561,
    ]
    expected_fitted = [
        3.844155844155843,
        4.5987012987012985,
        4.755844155844154,
        5.401298701298701,
    ]
    expected_h2 = 0.6

    @test ped.ids == ids
    @test isapprox(Matrix(Ainv), expected_ainv)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :ML)
    likelihood = gaussian_loglik(spec, sigma_a2, sigma_e2; method = :ML)
    dense_reml = gaussian_loglik(spec, sigma_a2, sigma_e2; method = :REML)
    sparse_reml = sparse_reml_loglik(spec, sigma_a2, sigma_e2)
    fit = AnimalModelFit(
        spec,
        likelihood,
        (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
        true,
        "mme_fixture",
        0,
    )

    reference_beta, reference_u = _solve_mme_for_test(y, X, Z, Ainv, sigma_a2, sigma_e2)
    mme = henderson_mme(spec, sigma_a2, sigma_e2)

    @test isapprox(reference_beta, expected_beta)
    @test isapprox(reference_u, expected_u)
    @test sparse_reml.beta ≈ dense_reml.beta
    @test sparse_reml.loglik ≈ dense_reml.loglik
    @test sparse_reml.nobs == length(y)
    @test sparse_reml.nfixed == size(X, 2)

    @test fixed_effects(fit) ≈ expected_beta
    @test breeding_values(fit).ids == ped.ids
    @test breeding_values(fit).values ≈ expected_u
    @test isapprox(fitted_values(fit), expected_fitted)
    @test isapprox(heritability(fit), expected_h2)

    @test mme isa HendersonMMEResult
    @test mme.spec === spec
    @test mme.sigma_a2 == sigma_a2
    @test mme.sigma_e2 == sigma_e2
    @test variance_components(mme) == (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2)
    @test fixed_effects(mme) ≈ expected_beta
    @test breeding_values(mme).ids == ped.ids
    @test breeding_values(mme).values ≈ expected_u
    @test EBV(mme).ids == ped.ids
    @test isapprox(EBV(mme).values, expected_u)
    @test BLUP(mme).ids == ped.ids
    @test isapprox(BLUP(mme).values, expected_u)
    @test isapprox(breeding_values(fit).values, breeding_values(mme).values)
    @test isapprox(fitted_values(mme), expected_fitted)
    @test isapprox(fitted_values(fit), fitted_values(mme))
    @test isapprox(fitted_values(fit; include_random = false), fitted_values(mme; include_random = false))
    @test isapprox(heritability(mme), expected_h2)
    @test fitted_values(mme; include_random = false) ≈ vec(Matrix(X) * expected_beta)
    @test_throws ArgumentError henderson_mme(spec, 0.0, sigma_e2)
    @test_throws ArgumentError henderson_mme(spec, sigma_a2, -1.0)

    expected_pev = diag(_mme_inverse_random_block_for_test(X, Z, Ainv, sigma_a2, sigma_e2))
    relationship = inv(Symmetric(Matrix(Ainv)))
    expected_reliability = 1 .- expected_pev ./ (sigma_a2 .* diag(relationship))

    @test prediction_error_variance(fit).ids == ped.ids
    @test prediction_error_variance(fit).values ≈ expected_pev
    @test reliability(fit).ids == ped.ids
    @test reliability(fit).values ≈ expected_reliability
    @test prediction_error_variance(mme).ids == ped.ids
    @test isapprox(prediction_error_variance(mme).values, expected_pev)
    @test reliability(mme).ids == ped.ids
    @test isapprox(reliability(mme).values, expected_reliability)
    @test_throws ArgumentError accuracy(mme)
end

@testset "Phase 1 Mrode-style supplied-variance validation fixture" begin
    ids = string.([2, 4, 1, 3, 5, 6, 7, 8, 9, 10, 11, 12])
    ped = normalize_pedigree(
        ids,
        ["0", "0", "0", "0", "1", "3", "6", "0", "3", "3", "6", "6"],
        ["0", "0", "0", "0", "2", "4", "5", "5", "8", "8", "8", "8"],
    )
    Ainv = pedigree_inverse(ped)
    expected_ainv = [
        1.5 0.0 0.5 0.0 -1.0 0.0 0.0 0.0 0.0 0.0 0.0 0.0
        0.0 1.5 0.0 0.5 0.0 -1.0 0.0 0.0 0.0 0.0 0.0 0.0
        0.5 0.0 1.5 0.0 -1.0 0.0 0.0 0.0 0.0 0.0 0.0 0.0
        0.0 0.5 0.0 2.5 0.0 -1.0 0.0 1.0 -1.0 -1.0 0.0 0.0
        -1.0 0.0 -1.0 0.0 2.8333333333333335 0.5 -1.0 -0.6666666666666666 0.0 0.0 0.0 0.0
        0.0 -1.0 0.0 -1.0 0.5 3.5 -1.0 1.0 0.0 0.0 -1.0 -1.0
        0.0 0.0 0.0 0.0 -1.0 -1.0 2.0 0.0 0.0 0.0 0.0 0.0
        0.0 0.0 0.0 1.0 -0.6666666666666666 1.0 0.0 3.3333333333333335 -1.0 -1.0 -1.0 -1.0
        0.0 0.0 0.0 -1.0 0.0 0.0 0.0 -1.0 2.0 0.0 0.0 0.0
        0.0 0.0 0.0 -1.0 0.0 0.0 0.0 -1.0 0.0 2.0 0.0 0.0
        0.0 0.0 0.0 0.0 0.0 -1.0 0.0 -1.0 0.0 0.0 2.0 0.0
        0.0 0.0 0.0 0.0 0.0 -1.0 0.0 -1.0 0.0 0.0 0.0 2.0
    ]

    y = [10.2, 9.7, 10.8, 9.9, 11.5, 11.0, 12.4, 10.9, 12.1, 11.8, 12.9, 12.7]
    X = [
        1.0 0.0
        1.0 1.0
        1.0 0.0
        1.0 1.0
        1.0 0.0
        1.0 1.0
        1.0 0.0
        1.0 1.0
        1.0 0.0
        1.0 1.0
        1.0 0.0
        1.0 1.0
    ]
    Z = sparse(1:12, 1:12, ones(12), 12, 12)
    sigma_a2 = 1.4
    sigma_e2 = 0.9
    expected_beta = [11.317393070236822, -1.0063726022361354]
    expected_u = [
        -0.5021061319436008,
        -0.11525433671959359,
        -0.13688874063925227,
        0.20787891031852276,
        0.1355094468877566,
        0.7022497098504573,
        0.7092602946040143,
        0.8873101719197427,
        0.6504124611509037,
        0.9594504746292134,
        1.1394542485192605,
        1.4922422619975693,
    ]
    expected_fitted = [
        10.815286938293221,
        10.195766131281093,
        11.18050432959757,
        10.518899378319208,
        11.452902517124578,
        11.013270177851144,
        12.026653364840836,
        11.198330639920428,
        11.967805531387725,
        11.270470942629899,
        12.456847318756083,
        11.803262729998256,
    ]
    expected_pev = [
        0.7995095200390083,
        0.7610908283670357,
        0.7995095200390082,
        0.7311017691367848,
        0.9080482784527696,
        0.7881609637019633,
        0.9046409311296871,
        0.7330130895894281,
        0.8217902414402057,
        0.8599627801418696,
        0.8487180314157624,
        0.8907596807820399,
    ]
    expected_reliability = [
        0.4289217714007082,
        0.4563636940235458,
        0.4289217714007084,
        0.47778445061658215,
        0.35139408681945017,
        0.43702788307002605,
        0.35382790633593764,
        0.4764192217218369,
        0.4130069703998529,
        0.385740871327236,
        0.3937728347030267,
        0.36374308515568576,
    ]
    expected_h2 = 0.6086956521739131
    expected_ml_loglik = -18.181909573827813
    expected_reml_loglik = -16.973441618108648

    @test ped.ids == ids
    @test isapprox(Matrix(Ainv), expected_ainv)
    @test isapprox(Matrix(Ainv), inv(Symmetric(HSquared._numerator_relationship(ped))))

    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :ML)
    ml_likelihood = gaussian_loglik(spec, sigma_a2, sigma_e2; method = :ML)
    reml_spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    dense_reml = gaussian_loglik(reml_spec, sigma_a2, sigma_e2; method = :REML)
    sparse_reml = sparse_reml_loglik(reml_spec, sigma_a2, sigma_e2)
    fit = AnimalModelFit(
        spec,
        ml_likelihood,
        (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
        true,
        "mrode_style_supplied_variance_fixture",
        0,
    )
    mme = henderson_mme(spec, sigma_a2, sigma_e2)

    reference_beta, reference_u = _solve_mme_for_test(y, X, Z, Ainv, sigma_a2, sigma_e2)
    reference_pev = diag(_mme_inverse_random_block_for_test(X, Z, Ainv, sigma_a2, sigma_e2))

    @test isapprox(reference_beta, expected_beta)
    @test isapprox(reference_u, expected_u)
    @test isapprox(reference_pev, expected_pev)
    @test ml_likelihood.loglik ≈ expected_ml_loglik
    @test dense_reml.loglik ≈ expected_reml_loglik
    @test sparse_reml.loglik ≈ expected_reml_loglik
    @test sparse_reml.beta ≈ expected_beta

    @test fixed_effects(fit) ≈ expected_beta
    @test breeding_values(fit).ids == ped.ids
    @test breeding_values(fit).values ≈ expected_u
    @test EBV(fit).values ≈ expected_u
    @test BLUP(fit).values ≈ expected_u
    @test fitted_values(fit) ≈ expected_fitted
    @test heritability(fit) ≈ expected_h2
    @test prediction_error_variance(fit).values ≈ expected_pev
    @test reliability(fit).values ≈ expected_reliability
    @test accuracy(fit).values ≈ sqrt.(expected_reliability)

    @test mme isa HendersonMMEResult
    @test fixed_effects(mme) ≈ expected_beta
    @test breeding_values(mme).ids == ped.ids
    @test breeding_values(mme).values ≈ expected_u
    @test fitted_values(mme) ≈ expected_fitted
    @test heritability(mme) ≈ expected_h2
    @test prediction_error_variance(mme).ids == ped.ids
    @test prediction_error_variance(mme).values ≈ expected_pev
    @test reliability(mme).ids == ped.ids
    @test reliability(mme).values ≈ expected_reliability
    @test accuracy(mme).values ≈ sqrt.(expected_reliability)
end

@testset "Phase 1 Mrode Example 3.1 published animal-model anchor (#46)" begin
    # Published external canon: Mrode (2014), "Linear Models for the Prediction of
    # Animal Breeding Values", 3rd ed., Example 3.1 (p.39). Inputs and expected
    # solutions are source-recorded in the R lane and independently re-solved there.
    ids = string.(1:8)
    ped = normalize_pedigree(
        ids,
        ["0", "0", "0", "1", "3", "1", "4", "3"],
        ["0", "0", "0", "0", "2", "2", "5", "6"],
    )
    Ainv = pedigree_inverse(ped)

    y = [4.5, 2.9, 3.9, 3.5, 5.0]
    sex = ["male", "female", "female", "male", "male"]
    X = hcat(ones(length(y)), [s == "female" ? 1.0 : 0.0 for s in sex])
    Z = spzeros(length(y), length(ids))
    for (i, animal) in enumerate(4:8)
        Z[i, animal] = 1.0
    end
    sigma_a2 = 20.0
    sigma_e2 = 40.0

    published_ebv = [
        0.09844458,
        -0.01877010,
        -0.04108420,
        -0.00866312,
        -0.18573210,
        0.17687209,
        -0.24945855,
        0.18261469,
    ]
    published_sex_contrast_male_minus_female = 0.95407223

    @test ped.ids == ids
    @test Matrix(Ainv) ≈ inv(Symmetric(HSquared._numerator_relationship(ped))) atol = 1e-10

    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    mme = fit_animal_model(
        y,
        X,
        Z,
        Ainv;
        target = :henderson_mme,
        variance_components = (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
        ids = ped.ids,
    )
    direct = henderson_mme(spec, sigma_a2, sigma_e2)

    @test mme isa HendersonMMEResult
    @test fixed_effects(mme) ≈ fixed_effects(direct)
    @test breeding_values(mme).ids == ids
    @test breeding_values(mme).values ≈ published_ebv atol = 1e-6
    @test breeding_values(direct).values ≈ published_ebv atol = 1e-6

    male_row = X[findfirst(==("male"), sex), :]
    female_row = X[findfirst(==("female"), sex), :]
    contrast = dot(male_row .- female_row, fixed_effects(mme))
    @test contrast ≈ published_sex_contrast_male_minus_female atol = 1e-6

    # Test of test: a material transcription/sign/scale error must be rejected.
    @test !isapprox(breeding_values(mme).values, published_ebv .+ 0.1; atol = 1e-6)
end

@testset "Phase 1 sparse selected-inversion PEV/reliability" begin
    # Kernel: takahashi diagonal matches the dense inverse diagonal exactly
    # (the diagonal is always in the L+Lᵀ pattern).
    C = sparse([4.0 1.0 0.0; 1.0 3.0 1.0; 0.0 1.0 2.0])
    ch = cholesky(Symmetric(C))
    Cinv_diag = diag(inv(Matrix(C)))
    @test diag(HSquared.takahashi_selinv(ch)) ≈ Cinv_diag rtol = 1e-10
    @test HSquared.takahashi_diag(ch) ≈ Cinv_diag rtol = 1e-10

    # Animal-model PEV/reliability: sparse :selinv == dense (identical
    # coefficient matrix, so agreement is to machine precision).
    ids = ["sire", "dam", "calf"]
    ped = normalize_pedigree(ids, ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    y = [1.0, 2.5, 4.0]
    X = ones(3, 1)
    Z = sparse(1.0I, 3, 3)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    mme = henderson_mme(spec, 1.2, 0.8)

    pev_dense = prediction_error_variance(mme; method = :dense)
    pev_selinv = prediction_error_variance(mme; method = :selinv)
    @test pev_selinv.ids == pev_dense.ids
    @test pev_selinv.values ≈ pev_dense.values rtol = 1e-10
    @test reliability(mme; method = :selinv).values ≈ reliability(mme; method = :dense).values rtol = 1e-10

    # default is :selinv since #350 (:dense stays the explicit oracle)
    @test prediction_error_variance(mme).values == pev_selinv.values
    @test reliability(mme).values == reliability(mme; method = :selinv).values

    # AnimalModelFit path also supports :selinv
    fit = fit_variance_components(
        spec;
        initial = (sigma_a2 = 0.8, sigma_e2 = 0.8),
        method = :REML,
    )
    @test prediction_error_variance(fit; method = :selinv).values ≈
          prediction_error_variance(fit; method = :dense).values rtol = 1e-9
    @test reliability(fit; method = :selinv).values ≈
          reliability(fit; method = :dense).values rtol = 1e-9 atol = 1e-8

    # Non-trivial fixture: 8-animal Mrode9-shaped pedigree (genuinely off-diagonal
    # Ainv that exercises the :selinv recursion) and nfixed = 2 (intercept +
    # covariate, so the (nfixed+1):end random-block slice is non-degenerate),
    # at supplied interior variances (no σ²a=0 boundary). Pins the :selinv PEV
    # diagonal == :dense on a larger pedigree (backs the V1-SELINV-PEV wording),
    # and pins the standard result_payload carrying those :selinv values on a
    # non-benign fit (addresses the benign-fixture review nit).
    ped8 = normalize_pedigree(
        ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"],
    )
    y8 = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X8 = hcat(ones(8), Float64[0, 1, 0, 1, 0, 1, 0, 1])
    spec8 = animal_model_spec(y8, X8, sparse(1.0I, 8, 8), pedigree_inverse(ped8);
                              ids = ped8.ids, method = :REML)
    lik8 = gaussian_loglik(spec8, 1.5, 0.7; method = :REML)
    fit8 = AnimalModelFit(spec8, lik8, (sigma_a2 = 1.5, sigma_e2 = 0.7), true, "supplied", 0)
    pev8_selinv = prediction_error_variance(fit8; method = :selinv)
    pev8_dense = prediction_error_variance(fit8; method = :dense)
    @test pev8_selinv.values ≈ pev8_dense.values rtol = 1e-9
    @test reliability(fit8; method = :selinv).values ≈
          reliability(fit8; method = :dense).values rtol = 1e-9 atol = 1e-8
    payload8 = result_payload(fit8)
    @test payload8.prediction_error_variance.values ≈ pev8_selinv.values
    @test payload8.prediction_error_variance.values ≈ pev8_dense.values rtol = 1e-9
    @test payload8.reliability.values ≈ reliability(fit8; method = :selinv).values

    # invalid method rejected on both extractors
    @test_throws ArgumentError prediction_error_variance(mme; method = :nope)
    @test_throws ArgumentError reliability(mme; method = :nope)
end

@testset "Phase 1 selinv PEV — larger multi-generation pedigree (V1-SELINV-PEV)" begin
    # Deterministic (RNG-free) 4-generation pedigree, 110 animals, with genuine
    # off-diagonal relatedness: each generation draws sires and dams from DISJOINT
    # halves of the previous generation (so parents are always distinct and precede
    # their offspring). This exercises the Takahashi :selinv recursion on a deep,
    # densely-related structure far larger than the 8-animal fixture above, backing
    # the V1-SELINV-PEV "larger-pedigree" evidence (still validation-scale, NOT a
    # production-scale / large-sparse claim).
    nf = 20
    ids = String[]; sires = String[]; dams = String[]
    for i in 1:nf
        push!(ids, "f$i"); push!(sires, "0"); push!(dams, "0")
    end
    gens = [["f$i" for i in 1:nf]]
    for g in 1:3
        prev = gens[end]
        half = length(prev) ÷ 2
        spool = prev[1:half]
        dpool = prev[(half + 1):end]
        cur = String[]
        for k in 1:30
            s = spool[1 + (k % length(spool))]
            d = dpool[1 + (k % length(dpool))]
            id = "g$(g)_$(k)"
            push!(ids, id); push!(sires, s); push!(dams, d); push!(cur, id)
        end
        push!(gens, cur)
    end
    ped = normalize_pedigree(ids, sires, dams)
    q = length(ped.ids)
    @test q == nf + 3 * 30          # 110 animals
    Ainv = pedigree_inverse(ped)
    @test count(!iszero, Ainv) > 3 * q   # genuinely off-diagonal (not near-identity)

    # deterministic phenotypes + 2 fixed effects (intercept + covariate)
    y = [2.0 + 0.5 * sin(Float64(i)) for i in 1:q]
    X = hcat(ones(q), [Float64(i % 3) for i in 1:q])
    spec = animal_model_spec(y, X, sparse(1.0I, q, q), Ainv; ids = ped.ids, method = :REML)
    lik = gaussian_loglik(spec, 1.3, 0.9; method = :REML)
    fit = AnimalModelFit(spec, lik, (sigma_a2 = 1.3, sigma_e2 = 0.9), true, "supplied", 0)

    pev_selinv = prediction_error_variance(fit; method = :selinv)
    pev_dense = prediction_error_variance(fit; method = :dense)
    @test length(pev_selinv.values) == q
    @test pev_selinv.ids == ped.ids
    @test pev_selinv.values ≈ pev_dense.values rtol = 1e-8
    @test reliability(fit; method = :selinv).values ≈
          reliability(fit; method = :dense).values rtol = 1e-8 atol = 1e-9
end

@testset "Phase 1 PCG MME solver (iterative == direct, V1-PCG)" begin
    # PCG solves the IDENTICAL sparse SPD MME as henderson_mme and must recover its
    # β and EBVs. Mrode9-shaped 8-animal pedigree, nfixed = 2 (intercept + covariate).
    ped = normalize_pedigree(
        ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"],
    )
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X = hcat(ones(8), Float64[0, 1, 0, 1, 0, 1, 0, 1])
    spec = animal_model_spec(y, X, sparse(1.0I, 8, 8), pedigree_inverse(ped); ids = ped.ids, method = :REML)
    mme = henderson_mme(spec, 1.5, 0.7)

    pcg = solve_animal_model_pcg(spec, 1.5, 0.7; tol = 1e-12)
    @test pcg.converged
    @test pcg.relative_residual <= 1e-12
    @test pcg.preconditioner == :jacobi
    @test pcg.breeding_values.ids == ped.ids
    @test pcg.beta ≈ fixed_effects(mme) atol = 1e-8                       # iterative == direct
    @test pcg.breeding_values.values ≈ breeding_values(mme).values atol = 1e-8

    # plain CG (no preconditioner) reaches the SAME solution; Jacobi takes no more iters.
    cg = solve_animal_model_pcg(spec, 1.5, 0.7; tol = 1e-12, preconditioner = :none)
    @test cg.beta ≈ fixed_effects(mme) atol = 1e-8
    @test cg.breeding_values.values ≈ breeding_values(mme).values atol = 1e-8
    @test pcg.iterations <= cg.iterations

    # IC(0) preconditioner reaches the SAME direct solution, and (being a real preconditioner)
    # in no more iterations than plain CG. :ichol requires the assembled C (not matrix-free).
    ic = solve_animal_model_pcg(spec, 1.5, 0.7; tol = 1e-12, preconditioner = :ichol)
    @test ic.converged
    @test ic.preconditioner == :ichol
    @test ic.beta ≈ fixed_effects(mme) atol = 1e-8                        # IC(0) == direct
    @test ic.breeding_values.values ≈ breeding_values(mme).values atol = 1e-8
    @test ic.iterations <= cg.iterations
    @test_throws ArgumentError solve_animal_model_pcg(spec, 1.5, 0.7; preconditioner = :ichol, matrix_free = true)
    @test_throws ArgumentError solve_animal_model_pcg(spec, 1.5, 0.7; preconditioner = :bogus)

    # also matches on a tiny 3-animal pedigree (intercept only)
    ped3 = normalize_pedigree(["s", "d", "o"], ["0", "0", "s"], ["0", "0", "d"])
    spec3 = animal_model_spec([1.0, 2.5, 4.0], ones(3, 1), sparse(1.0I, 3, 3),
                              pedigree_inverse(ped3); ids = ped3.ids, method = :REML)
    mme3 = henderson_mme(spec3, 1.2, 0.8)
    pcg3 = solve_animal_model_pcg(spec3, 1.2, 0.8; tol = 1e-12)
    @test pcg3.beta ≈ fixed_effects(mme3) atol = 1e-9
    @test pcg3.breeding_values.values ≈ breeding_values(mme3).values atol = 1e-9

    # LARGER deterministic fixture: 110-animal 4-generation pedigree (disjoint sire/dam
    # pools per generation → off-diagonal Ainv), nfixed = 2. iterative == direct at scale.
    nf = 20
    bids = String[]; bsire = String[]; bdam = String[]
    for i in 1:nf
        push!(bids, "f$i"); push!(bsire, "0"); push!(bdam, "0")
    end
    gens = [["f$i" for i in 1:nf]]
    for g in 1:3
        prev = gens[end]; half = length(prev) ÷ 2
        spool = prev[1:half]; dpool = prev[(half + 1):end]; cur = String[]
        for k in 1:30
            push!(bids, "g$(g)_$(k)"); push!(bsire, spool[1 + (k % length(spool))])
            push!(bdam, dpool[1 + (k % length(dpool))]); push!(cur, "g$(g)_$(k)")
        end
        push!(gens, cur)
    end
    pedL = normalize_pedigree(bids, bsire, bdam); qL = length(pedL)
    @test qL == 110
    yL = [2.0 + 0.5 * sin(Float64(i)) for i in 1:qL]
    XL = hcat(ones(qL), [Float64(i % 3) for i in 1:qL])
    specL = animal_model_spec(yL, XL, sparse(1.0I, qL, qL), pedigree_inverse(pedL); ids = pedL.ids, method = :REML)
    mmeL = henderson_mme(specL, 1.3, 0.9)
    pcgL = solve_animal_model_pcg(specL, 1.3, 0.9; tol = 1e-11)
    @test pcgL.converged
    @test pcgL.beta ≈ fixed_effects(mmeL) atol = 1e-7
    @test pcgL.breeding_values.values ≈ breeding_values(mmeL).values atol = 1e-7
    # IC(0) also recovers the direct solve at the 110-animal scale, in ≤ plain-CG iterations.
    cgL = solve_animal_model_pcg(specL, 1.3, 0.9; tol = 1e-11, preconditioner = :none)
    icL = solve_animal_model_pcg(specL, 1.3, 0.9; tol = 1e-11, preconditioner = :ichol)
    @test icL.converged
    @test icL.beta ≈ fixed_effects(mmeL) atol = 1e-7
    @test icL.breeding_values.values ≈ breeding_values(mmeL).values atol = 1e-7
    @test icL.iterations <= cgL.iterations

    # MATRIX-FREE path: the operator applies C·v from X/Z/Ainv without assembling C.
    # (a) operator == assembled C column-by-column (exact), and the matrix-free Jacobi
    # diagonal == diag(C); (b) matrix_free solve == assembled solve == direct.
    lhs8, _, _ = HSquared._sparse_mme_system(spec, 1.5, 0.7)
    Xs = sparse(X); Zs = sparse(1.0I, 8, 8); Ai = sparse(Matrix(pedigree_inverse(ped)))
    Xt = transpose(Xs); Zt = transpose(Zs); N8 = size(lhs8, 1)
    colerr = 0.0
    for i in 1:N8
        e = zeros(N8); e[i] = 1.0
        col = HSquared._mme_matvec(Xs, Xt, Zs, Zt, Ai, 1 / 0.7, 1 / 1.5, 2, e)
        colerr = max(colerr, maximum(abs.(col .- Vector(lhs8[:, i]))))
    end
    @test colerr == 0.0                                                   # matrix-free C·eᵢ == C[:,i] exactly
    @test HSquared._mme_diag(Xs, Zs, Ai, 1 / 0.7, 1 / 1.5) ≈ Vector(diag(lhs8)) atol = 1e-12
    pf = solve_animal_model_pcg(spec, 1.5, 0.7; tol = 1e-12, matrix_free = true)
    @test pf.matrix_free
    @test pf.beta ≈ fixed_effects(mme) atol = 1e-8                        # matrix-free == direct
    @test pf.breeding_values.values ≈ breeding_values(mme).values atol = 1e-8
    @test pf.beta ≈ pcg.beta atol = 1e-10                                 # matrix-free == assembled PCG
    @test pf.breeding_values.values ≈ pcg.breeding_values.values atol = 1e-10
    pfL = solve_animal_model_pcg(specL, 1.3, 0.9; tol = 1e-11, matrix_free = true)
    @test pfL.beta ≈ fixed_effects(mmeL) atol = 1e-7                      # also at the 110-animal scale
    @test pfL.breeding_values.values ≈ breeding_values(mmeL).values atol = 1e-7

    # deterministic non-convergence flag when the iteration budget is too small
    starved = solve_animal_model_pcg(spec, 1.5, 0.7; tol = 1e-14, maxiter = 1)
    @test !starved.converged
    @test starved.relative_residual > 1e-14

    # guards
    @test_throws ArgumentError solve_animal_model_pcg(spec, -1.0, 0.7)
    @test_throws ArgumentError solve_animal_model_pcg(spec, 1.5, 0.0)
    @test_throws ArgumentError solve_animal_model_pcg(spec, 1.5, 0.7; tol = -1.0)
    @test_throws ArgumentError solve_animal_model_pcg(spec, 1.5, 0.7; maxiter = 0)
    @test_throws ArgumentError solve_animal_model_pcg(spec, 1.5, 0.7; preconditioner = :bogus)
end

@testset "Multi-effect matrix-free PCG (iterative == direct, V1-PCG multi-effect / v0.8-S2)" begin
    # solve_multi_effect_pcg solves the IDENTICAL sparse SPD multi-effect MME as the direct
    # Cholesky in fit_sparse_multi_effect_aireml / sparse_multi_reml_loglik, matrix-free.
    # Ground truth is an INDEPENDENT dense-Cholesky solve of C assembled from the definition.
    ped = normalize_pedigree(
        ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"],
    )
    n = 8
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X = hcat(ones(n), Float64[0, 1, 0, 1, 0, 1, 0, 1])
    p = size(X, 2)
    Ainv = sparse(Matrix(pedigree_inverse(ped)))
    Z1 = sparse(1.0I, n, 8)                                   # record → animal
    ng = 3
    Z2 = spzeros(n, ng)                                       # record → environmental group
    for i in 1:n
        Z2[i, (i % ng) + 1] = 1.0
    end
    A2inv = sparse(1.0I, ng, ng)
    effects = [(Z1, Ainv), (Z2, A2inv)]
    s1, s2, se2 = 1.5, 0.6, 0.7

    # INDEPENDENT ground truth: assemble C = [[X'X/σe² X'Z/σe²]; [Z'X/σe² Z'Z/σe² + Ginv]]
    Zf = hcat(Z1, Z2)
    Ginv = blockdiag(Ainv ./ s1, A2inv ./ s2)
    rp = 1 / se2
    C = [rp .* (transpose(X) * X)   rp .* (transpose(X) * Zf)
         rp .* (transpose(Zf) * X)  rp .* (transpose(Zf) * Zf) .+ Ginv]
    rhs = vcat(rp .* (transpose(X) * y), rp .* (transpose(Zf) * y))
    direct = cholesky(Symmetric(Matrix(C))) \ rhs
    dbeta = direct[1:p]
    du1 = direct[(p + 1):(p + 8)]
    du2 = direct[(p + 9):(p + 8 + ng)]

    pf = solve_multi_effect_pcg(y, X, effects, [s1, s2], se2; tol = 1e-12)
    @test pf.matrix_free                                      # matrix-free is the default
    @test pf.converged
    @test pf.relative_residual <= 1e-12
    @test length(pf.effects) == 2
    @test pf.beta ≈ dbeta atol = 1e-8                         # matrix-free iterative == direct
    @test pf.effects[1].values ≈ du1 atol = 1e-8
    @test pf.effects[2].values ≈ du2 atol = 1e-8
    @test pf.effects[1].ids == collect(1:8)                   # default per-block ids
    @test pf.effects[2].ids == collect(1:ng)

    # assembled path (matrix_free = false) reaches the SAME solution; :ichol works on it.
    asm = solve_multi_effect_pcg(y, X, effects, [s1, s2], se2; tol = 1e-12, matrix_free = false)
    @test !asm.matrix_free
    @test asm.beta ≈ pf.beta atol = 1e-10                     # matrix-free == assembled
    @test asm.effects[1].values ≈ pf.effects[1].values atol = 1e-10
    cgm = solve_multi_effect_pcg(y, X, effects, [s1, s2], se2; tol = 1e-12,
                                 matrix_free = false, preconditioner = :none)
    @test cgm.beta ≈ dbeta atol = 1e-8
    @test pf.iterations <= cgm.iterations                     # Jacobi in no more iters than plain CG
    icm = solve_multi_effect_pcg(y, X, effects, [s1, s2], se2; tol = 1e-12,
                                 matrix_free = false, preconditioner = :ichol)
    @test icm.beta ≈ dbeta atol = 1e-8                        # IC(0) == direct
    @test icm.iterations <= cgm.iterations

    # matrix-free operator == assembled C column-by-column (exact), and matrix-free Jacobi
    # diagonal == diag(C).
    N = size(C, 1)
    Xs = sparse(X); Xt = transpose(Xs)
    Zsv = [Z1, Z2]; Zts = [transpose(Z1), transpose(Z2)]
    Ainvs = [Ainv, A2inv]; qs = [8, ng]; offs = [p, p + 8]
    invs = [1 / s1, 1 / s2]
    colerr = 0.0
    for i in 1:N
        e = zeros(N); e[i] = 1.0
        col = HSquared._multi_mme_matvec(Xs, Xt, Zsv, Zts, Ainvs, rp, invs, p, offs, qs, e)
        colerr = max(colerr, maximum(abs.(col .- Vector(C[:, i]))))
    end
    @test colerr < 1e-12                                     # matrix-free C·eᵢ == C[:,i] (to summation-order rounding)
    @test HSquared._multi_mme_diag(Xs, Zsv, Ainvs, rp, invs, p, offs, qs, N) ≈
          Vector(diag(C)) atol = 1e-12

    # REDUCTION: with K = 1 (animal effect only) it equals the single-effect solve_animal_model_pcg.
    spec1 = animal_model_spec(y, X, Z1, pedigree_inverse(ped); ids = ped.ids, method = :REML)
    one_effect = solve_multi_effect_pcg(y, X, [(Z1, Ainv)], [s1], se2; tol = 1e-12)
    single = solve_animal_model_pcg(spec1, s1, se2; tol = 1e-12)
    @test one_effect.beta ≈ single.beta atol = 1e-9
    @test one_effect.effects[1].values ≈ single.breeding_values.values atol = 1e-9

    # supplied per-block ids are threaded through
    lab = solve_multi_effect_pcg(y, X, effects, [s1, s2], se2; tol = 1e-12,
                                 ids = [ped.ids, ["g1", "g2", "g3"]])
    @test lab.effects[1].ids == ped.ids
    @test lab.effects[2].ids == ["g1", "g2", "g3"]

    # deterministic non-convergence flag when the iteration budget is too small
    starved = solve_multi_effect_pcg(y, X, effects, [s1, s2], se2; tol = 1e-14, maxiter = 1)
    @test !starved.converged

    # guards
    @test_throws ArgumentError solve_multi_effect_pcg(y, X, effects, [s1, s2], se2;
                                                      preconditioner = :ichol, matrix_free = true)
    @test_throws ArgumentError solve_multi_effect_pcg(y, X, effects, [s1, s2], se2; preconditioner = :bogus)
    @test_throws ArgumentError solve_multi_effect_pcg(y, X, effects, [-1.0, s2], se2)
    @test_throws ArgumentError solve_multi_effect_pcg(y, X, effects, [s1, s2], 0.0)
    @test_throws ArgumentError solve_multi_effect_pcg(y, X, effects, [s1], se2)   # sigmas length ≠ K
    @test_throws ArgumentError solve_multi_effect_pcg(y, X, effects, [s1, s2], se2; maxiter = 0)
end

@testset "Matrix-free MC REML block traces (Hutchinson == selinv, v0.8-S2 fit primitive)" begin
    # mc_reml_block_traces is a matrix-free stochastic (Hutchinson) estimator of the K REML
    # score-trace terms tr(Aᵢ⁻¹ C⁻¹[uᵢ,uᵢ]) — the building block for a matrix-free Monte-Carlo
    # REML fit. It must be an UNBIASED estimate of the EXACT selinv_block_traces (Takahashi
    # selected inverse of the assembled C), converging as ~1/√nprobe. K=2 animal-A + env-group.
    ped = normalize_pedigree(
        ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"],
    )
    n = 8
    X = hcat(ones(n), Float64[0, 1, 0, 1, 0, 1, 0, 1])
    p = size(X, 2)
    Ainv = sparse(Matrix(pedigree_inverse(ped)))
    Z1 = sparse(1.0I, n, 8)
    ng = 3
    Z2 = spzeros(n, ng)
    for i in 1:n
        Z2[i, (i % ng) + 1] = 1.0
    end
    A2inv = sparse(1.0I, ng, ng)
    effects = [(Z1, Ainv), (Z2, A2inv)]
    s1, s2, se2 = 1.5, 0.6, 0.7

    # EXACT reference: assemble C (the _sparse_multi_lhs_rhs coefficient matrix), factor,
    # selected-inverse block traces.
    Zf = hcat(Z1, Z2)
    Ginv = blockdiag(Ainv ./ s1, A2inv ./ s2)
    rp = 1 / se2
    C = [rp .* (transpose(X) * X)   rp .* (transpose(X) * Zf)
         rp .* (transpose(Zf) * X)  rp .* (transpose(Zf) * Zf) .+ Ginv]
    ch = cholesky(Symmetric(sparse(C)))
    exact = HSquared.selinv_block_traces(ch, [Ainv, A2inv], [p, p + 8])
    @test length(exact) == 2

    # MC estimate at a large probe count sits within a few MCSE of the exact trace (unbiased),
    # deterministic given the seed.
    tr, mcse = mc_reml_block_traces(X, effects, [s1, s2], se2; nprobe = 400, seed = 20260703)
    @test length(tr) == 2 && length(mcse) == 2
    @test all(mcse .> 0)                                        # honest noise band reported
    for b in 1:2
        @test abs(tr[b] - exact[b]) < 5 * mcse[b]              # within its own MC error band (unbiased)
        @test abs(tr[b] - exact[b]) / exact[b] < 0.05          # and practically close at nprobe=400
    end

    # MCSE shrinks with more probes (~1/√nprobe): 4× probes ⇒ ~½ MCSE.
    _, mcse_hi = mc_reml_block_traces(X, effects, [s1, s2], se2; nprobe = 1600, seed = 20260704)
    for b in 1:2
        @test mcse_hi[b] < mcse[b]                             # more probes ⇒ tighter
    end

    # SHARED probes (V8.2): one full-random probe per solve yields all K block traces
    # (nprobe solves total, not nprobe·K), still UNBIASED vs the exact selinv traces.
    trs, mcses = mc_reml_block_traces(X, effects, [s1, s2], se2; nprobe = 400, seed = 20260705,
                                      shared_probes = true)
    @test length(trs) == 2 && all(mcses .> 0)
    for b in 1:2
        @test abs(trs[b] - exact[b]) < 5 * mcses[b]            # shared estimator is unbiased too
        @test abs(trs[b] - exact[b]) / exact[b] < 0.05
    end

    # guards
    @test_throws ArgumentError mc_reml_block_traces(X, effects, [s1], se2)          # sigmas length ≠ K
    @test_throws ArgumentError mc_reml_block_traces(X, effects, [s1, s2], 0.0)       # σ²e > 0
    @test_throws ArgumentError mc_reml_block_traces(X, effects, [-1.0, s2], se2)     # positive σ
    @test_throws ArgumentError mc_reml_block_traces(X, effects, [s1, s2], se2; nprobe = 0)
end

@testset "Matrix-free REML loglik via stochastic Lanczos quadrature (v0.8 V8.1)" begin
    # matrix_free_reml_loglik estimates the Gaussian REML loglik matrix-free: log|C| by SLQ,
    # the rest exact. It must match the exact sparse_multi_reml_loglik within the SLQ MC error.
    function _hs(q)
        nsire = max(2, round(Int, 0.04q)); ndam = max(2, round(Int, 0.08q)); noff = q - nsire - ndam
        sids = ["s$i" for i in 1:nsire]; dids = ["d$i" for i in 1:ndam]; oids = ["o$i" for i in 1:noff]
        normalize_pedigree(vcat(sids, dids, oids),
            vcat(fill("0", nsire + ndam), [sids[((i - 1) % nsire) + 1] for i in 1:noff]),
            vcat(fill("0", nsire + ndam), [dids[((i - 1) % ndam) + 1] for i in 1:noff]))
    end
    rng = MersenneTwister(3); q = 400
    ped = _hs(q); na = length(ped.ids); Ainv = pedigree_inverse(ped)
    n = na; X = ones(n, 1); y = 5.0 .+ randn(rng, n)
    ng = q ÷ 8; Z2 = spzeros(n, ng)
    for r in 1:n; Z2[r, rand(rng, 1:ng)] = 1.0; end
    effects = [(sparse(1.0I, n, na), Ainv), (Z2, sparse(1.0I, ng, ng))]
    sig = [1.2, 0.6]; se2 = 0.8

    exll, _, _ = HSquared.sparse_multi_reml_loglik(y, X, effects, sig, se2)
    mfll, mcse = matrix_free_reml_loglik(y, X, effects, sig, se2; slq_probes = 40, slq_steps = 50, seed = 7)
    @test mcse > 0                                            # honest MC noise band on the loglik
    @test abs(mfll - exll) < 4 * mcse                         # matches exact within the SLQ error band
    @test abs(mfll - exll) / abs(exll) < 0.02                 # practically close

    # more SLQ probes ⇒ tighter (MC error ∝ 1/√probes)
    _, mcse_hi = matrix_free_reml_loglik(y, X, effects, sig, se2; slq_probes = 160, slq_steps = 50, seed = 8)
    @test mcse_hi < mcse

    # guards
    @test_throws ArgumentError matrix_free_reml_loglik(y, X, effects, [1.2], se2)   # sigmas length
    @test_throws ArgumentError matrix_free_reml_loglik(y, X, effects, sig, 0.0)      # σ²e > 0
    @test_throws ArgumentError matrix_free_reml_loglik(y, X, effects, sig, se2; slq_probes = 0)
    @test_throws ArgumentError matrix_free_reml_loglik(y, X, effects, sig, se2; slq_steps = 1)
end

@testset "Matrix-free AI information + ratio intervals (v0.8 V8.3)" begin
    # matrix_free_reml_information builds the (K+1)x(K+1) average-information matrix matrix-free
    # (working-variate P-projections; NO stochastic trace). It must reproduce the exact
    # Cholesky-factor AI matrix; the delta-method ratio intervals then match the exact-AI intervals.
    function _hs(q)
        nsire = max(2, round(Int, 0.04q)); ndam = max(2, round(Int, 0.08q)); noff = q - nsire - ndam
        sids = ["s$i" for i in 1:nsire]; dids = ["d$i" for i in 1:ndam]; oids = ["o$i" for i in 1:noff]
        normalize_pedigree(vcat(sids, dids, oids),
            vcat(fill("0", nsire + ndam), [sids[((i - 1) % nsire) + 1] for i in 1:noff]),
            vcat(fill("0", nsire + ndam), [dids[((i - 1) % ndam) + 1] for i in 1:noff]))
    end
    rng = MersenneTwister(3); q = 300
    ped = _hs(q); na = length(ped.ids); Ainv = pedigree_inverse(ped); n = na; X = ones(n, 1)
    ng = q ÷ 6; Z2 = spzeros(n, ng)
    for r in 1:n; Z2[r, rand(rng, 1:ng)] = 1.0; end
    # add BOTH an env-group signal and residual so both variance components are identified
    # (a near-zero env variance rides the boundary and yields NaN intervals on both paths).
    y = 5.0 .+ Z2 * (randn(rng, ng) .* sqrt(0.6)) .+ randn(rng, n)
    effects = [(sparse(1.0I, n, na), Ainv), (Z2, sparse(1.0I, ng, ng))]
    fit = fit_sparse_multi_effect_aireml(y, X, effects; em_warmup = 0)
    sig = fit.variance_components.sigmas; se2 = fit.variance_components.sigma_e2

    # EXACT factor-based AI matrix at the estimate (0.5·WᵀPW via the Cholesky factor)
    Xs = sparse(X); Zf = hcat(effects[1][1], effects[2][1]); Xt = transpose(Xs); Zft = transpose(Zf)
    Ainvs = [effects[1][2], effects[2][2]]; qs = [na, ng]; p = 1
    lhs, rhs = HSquared._sparse_multi_lhs_rhs(sparse(Xt * Xs), sparse(Xt * Zf), sparse(Zft * Xs),
                                              sparse(Zft * Zf), Vector(Xt * y), Vector(Zft * y),
                                              Ainvs, sig, se2)
    factor = cholesky(Symmetric(lhs)); sol = factor \ rhs; offs = [p, p + na]
    us = [sol[(offs[i] + 1):(offs[i] + qs[i])] for i in 1:2]
    e = y .- Xs * sol[1:p]; for i in 1:2; e .-= effects[i][1] * us[i]; end
    W = Matrix{Float64}(undef, n, 3)
    W[:, 1] = (effects[1][1] * us[1]) ./ sig[1]; W[:, 2] = (effects[2][1] * us[2]) ./ sig[2]; W[:, 3] = e ./ se2
    PW = similar(W)
    for j in 1:3; PW[:, j] = HSquared._reml_project(factor, Xs, Zf, W[:, j], se2, p); end
    AI_exact = 0.5 .* (transpose(W) * PW)

    AI_mf = matrix_free_reml_information(y, X, effects, sig, se2; pcg_tol = 1e-13)
    @test size(AI_mf) == (3, 3)
    @test maximum(abs.(Matrix(AI_mf) .- AI_exact)) < 1e-6          # matrix-free AI == exact AI

    ci = matrix_free_ratio_intervals(y, X, effects, sig, se2; pcg_tol = 1e-13)
    @test length(ci) == 2
    theta = vcat(sig, se2)
    ci_exact = [HSquared._ratio_delta_ci(Symmetric(AI_exact), theta, i, 0.95, 1e-6) for i in 1:2]
    for i in 1:2
        @test ci[i].estimate ≈ ci_exact[i].estimate atol = 1e-8
        # matrix-free and exact-AI agree on boundary-NaN-ness; where finite, the intervals match
        # (logit(inv(AI)) amplifies the PCG-tolerance AI residual, so a modest atol).
        @test isnan(ci[i].lower) == isnan(ci_exact[i].lower)
        if !isnan(ci[i].lower)
            @test ci[i].lower ≈ ci_exact[i].lower atol = 1e-3
            @test ci[i].upper ≈ ci_exact[i].upper atol = 1e-3
        end
    end
    # animal-block ratio is a valid h2 in (0,1) with finite bounds
    @test 0 < ci[1].estimate < 1 && (isnan(ci[1].lower) || (0 <= ci[1].lower < ci[1].upper <= 1))

    # guards
    @test_throws ArgumentError matrix_free_reml_information(y, X, effects, [sig[1]], se2)   # sigmas length
    @test_throws ArgumentError matrix_free_ratio_intervals(y, X, effects, sig, se2; level = 1.5)
end

@testset "fit_multi_effect :auto/:exact/:matrix_free dispatch (v0.8 usability)" begin
    # fit_multi_effect routes between the exact sparse AI-REML and the matrix-free MC-REML by
    # feasibility, with a forced override. Small K=2 case (animal-A + env group).
    ped = normalize_pedigree(["a1","a2","a3","a4","a5","a6","a7","a8"],
        ["0","0","a1","a1","a2","a2","a3","a5"], ["0","0","a2","a2","0","0","a4","a6"])
    n = 8; X = ones(n, 1); Ainv = sparse(Matrix(pedigree_inverse(ped)))
    Z1 = sparse(1.0I, n, 8); ng = 3; Z2 = spzeros(n, ng)
    for i in 1:n; Z2[i, (i % ng) + 1] = 1.0; end
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    effects = [(Z1, Ainv), (Z2, sparse(1.0I, ng, ng))]
    N = 1 + 8 + ng

    # forced exact
    ex = fit_multi_effect(y, X, effects; method = :exact)
    @test ex.dispatch == :exact
    @test ex.estimator == :sparse_multi_effect_aireml
    @test !haskey(ex, :trace_mcse)

    # forced matrix-free
    mf = fit_multi_effect(y, X, effects; method = :matrix_free, nprobe = 200, verbose = false)
    @test mf.dispatch == :matrix_free
    @test mf.estimator == :matrix_free_mc_em_reml
    @test haskey(mf, :trace_mcse)

    # :auto with K≥2 and N ≤ direct_max_n ⇒ exact
    a_ex = fit_multi_effect(y, X, effects; method = :auto, direct_max_n = 10_000)
    @test a_ex.dispatch == :exact

    # :auto with K≥2 and N > direct_max_n ⇒ matrix-free (switch)
    a_mf = fit_multi_effect(y, X, effects; method = :auto, direct_max_n = N - 1,
                            nprobe = 200, verbose = false)
    @test a_mf.dispatch == :matrix_free

    # :auto with a single random effect (K=1) ⇒ always exact regardless of threshold
    a_k1 = fit_multi_effect(y, X, [(Z1, Ainv)]; method = :auto, direct_max_n = 1)
    @test a_k1.dispatch == :exact

    # forced and auto matrix-free route to the same engine (recovery accuracy is covered by the
    # dedicated MC-EM-REML recovery testset, not re-checked on this tiny 8-record fixture)
    @test a_mf.estimator == mf.estimator

    @test_throws ArgumentError fit_multi_effect(y, X, effects; method = :bogus)
end

@testset "V1-MATFREE-REML opt-in fence (fit_matrix_free_reml reachable only by name)" begin
    # The `V1-MATFREE-REML` ledger row records this fitter as OPT-IN ONLY: no router may select
    # it on a user's behalf, because the regime a route would serve is largely the one in which
    # it has not been measured. On this branch the fence held STRUCTURALLY but nothing PINNED it
    # -- `f261165e` ported the fitter body from the v0.7 lineage without the v0.7 in-CI fence
    # tests, so re-wiring a route in would not have failed loudly. This testset is that pin.
    #
    # SCOPE, stated because the wider claim is false: this is the two-component ANIMAL-MODEL
    # target router only. `fit_multi_effect(method = :auto)` is a DIFFERENT estimator
    # (`V3-NEFFECT-MATFREE-FIT`) whose `:auto` router DOES deliberately route to a matrix-free
    # engine -- see the dispatch testset immediately above. "`:auto` never selects matrix-free"
    # holds here and nowhere else.
    #
    # NOT A PORT of the v0.7 fence testset, because the API differs and the v0.7 assertions would
    # be WRONG here: v0.7 ACCEPTED `fit_animal_model(spec; target = :matrix_free)` and fenced only
    # its `_auto_reml_route`, whereas this branch refuses the target outright. The debt is
    # therefore discharged in a different form. A future porter must not "repair" (1) by
    # re-admitting `:matrix_free` as a target -- that would widen the surface, not restore parity.
    ped = normalize_pedigree(["a1","a2","a3","a4","a5","a6","a7","a8"],
        ["0","0","a1","a1","a2","a2","a3","a5"], ["0","0","a2","a2","0","0","a4","a6"])
    n = 8; X = ones(n, 1); Z = sparse(1.0I, n, 8); Ainv = pedigree_inverse(ped)
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids)

    # (1) fit_animal_model refuses every matrix-free spelling, and :auto, as Symbol or String.
    for bad in (:matrix_free, :matrix_free_reml, :matrix_free_mc_em_reml, :auto,
                "matrix_free", "matrix_free_reml", "auto")
        @test_throws ArgumentError fit_animal_model(spec; target = bad)
    end

    # (2) The accepted target surface is exactly four canonical targets and their aliases.
    #     Adding a matrix-free target to `_coerce_fit_target` is what (1) exists to catch; this
    #     pins the complement, so a silent WIDENING of the surface also goes red.
    accepted = Dict(:variance_components => :variance_components,
                    :dense_validation => :variance_components,
                    :sparse_reml => :sparse_reml,
                    :sparse_reml_validation => :sparse_reml,
                    :ai_reml => :ai_reml,
                    :ai_reml_validation => :ai_reml,
                    :henderson_mme => :henderson_mme)
    for (alias, canonical) in accepted
        @test HSquared._coerce_fit_target(alias) === canonical
    end
    @test Set(values(accepted)) ==
          Set([:variance_components, :sparse_reml, :ai_reml, :henderson_mme])

    # (3) There is no `:auto` REML router on this branch at all. The v0.7 lineage had
    #     `_auto_reml_route`; if one is reintroduced, this goes red and the fence is revisited.
    @test !isdefined(HSquared, :_auto_reml_route)

    # (4) No other engine module reaches the fitter. The only `src/` files that name it are its
    #     own definition, the export list, and the ledger prose -- so wiring a call into
    #     `likelihood.jl` or `bridge_payload_v2.jl` grows this set and goes red.
    #     The walk is recursive (`walkdir`, not a top-level `readdir`): a call planted
    #     under a future `src/` subdirectory still grows this set (JL-8).
    srcdir = joinpath(@__DIR__, "..", "src")
    src_jl_files_containing = function (rootdir, needle)
        sort(String[
            replace(relpath(joinpath(dir, f), rootdir), '\\' => '/')
            for (dir, _, files) in walkdir(rootdir)
            for f in files
            if endswith(f, ".jl") && occursin(needle, read(joinpath(dir, f), String))
        ])
    end
    naming = src_jl_files_containing(srcdir, "fit_matrix_free_reml")
    @test naming == ["HSquared.jl", "iterative_solve.jl", "validation_status.jl"]

    # Recursion pin: the same walker must see a nested file. Switching it to
    # `readdir` would miss `nested/hidden.jl` and this goes red.
    probe_root = mktempdir()
    try
        mkpath(joinpath(probe_root, "nested"))
        write(joinpath(probe_root, "nested", "hidden.jl"), "fit_matrix_free_reml\n")
        write(joinpath(probe_root, "top.jl"), "unrelated\n")
        @test src_jl_files_containing(probe_root, "fit_matrix_free_reml") ==
              ["nested/hidden.jl"]
    finally
        rm(probe_root; recursive = true, force = true)
    end

    # (5) Opt-in, not banned: calling it by name works and the fit self-labels. ONE EM step,
    #     with no convergence or accuracy assertion -- the accuracy claim belongs to the frozen
    #     S5 gate (opt-in, at q = 25,000 on a cluster), never to CI.
    fit = fit_matrix_free_reml(spec; nprobe = 8, iterations = 1, seed = 1, compute_loglik = false)
    @test fit.target === :matrix_free_reml
    @test fit.variance_components_source === :estimated_matrix_free_mc_reml

    # (6) REML-only, per the row: an ML spec is refused before any numerics run.
    ml_spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :ml)
    @test_throws ArgumentError fit_matrix_free_reml(ml_spec)
end

# v0.7 in-CI deterministic NUMERIC pins for fit_matrix_free_reml (path exists /
# identities hold). Dedicated file so the fence testset above stays a fence.
# NOT a covered flip. See the file header for what was deliberately not ported.
include(joinpath(@__DIR__, "test_matfree_reml_inci_pins.jl"))
include(joinpath(@__DIR__, "test_genomic_greml_s0_identity.jl"))

@testset "Matrix-free MC-EM-REML fit recovers exact AI-REML (v0.8-S2 fit)" begin
    # fit_multi_effect_mc_reml is the matrix-free Monte-Carlo EM-REML FIT: every EM step is a
    # matrix-free PCG solve + the Hutchinson trace (C never assembled/factorized). It must
    # RECOVER the exact fit_sparse_multi_effect_aireml optimum within MC error (~1/√nprobe),
    # deterministically given the probe seed. Half-sib pedigree animal effect + env group, K=2.
    function _halfsib(q)
        nsire = max(2, round(Int, 0.04q)); ndam = max(2, round(Int, 0.08q)); noff = q - nsire - ndam
        sids = ["s$i" for i in 1:nsire]; dids = ["d$i" for i in 1:ndam]; oids = ["o$i" for i in 1:noff]
        normalize_pedigree(vcat(sids, dids, oids),
            vcat(fill("0", nsire + ndam), [sids[((i - 1) % nsire) + 1] for i in 1:noff]),
            vcat(fill("0", nsire + ndam), [dids[((i - 1) % ndam) + 1] for i in 1:noff]))
    end
    rng = MersenneTwister(11); q = 300
    ped = _halfsib(q); na = length(ped.ids); Ainv = pedigree_inverse(ped)
    u = zeros(na)
    for i in 1:na
        s = ped.sire[i]; d = ped.dam[i]; pa = s > 0 ? u[s] : 0.0; pb = d > 0 ? u[d] : 0.0
        nk = (s > 0) + (d > 0); msv = nk == 0 ? 1.0 : (nk == 1 ? 0.75 : 0.5)
        u[i] = 0.5 * (pa + pb) + sqrt(msv) * randn(rng)
    end
    n = na; X = ones(n, 1); y = 5.0 .+ u
    ng = q ÷ 20; Z2 = spzeros(n, ng)
    for r in 1:n; Z2[r, rand(rng, 1:ng)] = 1.0; end
    y .+= Z2 * (randn(rng, ng) .* sqrt(0.5)); y .+= randn(rng, n)
    effects = [(sparse(1.0I, n, na), Ainv), (Z2, sparse(1.0I, ng, ng))]

    exact = fit_sparse_multi_effect_aireml(y, X, effects; em_warmup = 0)
    exsig = exact.variance_components.sigmas; exse = exact.variance_components.sigma_e2

    fit = fit_multi_effect_mc_reml(y, X, effects; nprobe = 300, seed = 20260703)
    @test fit.estimator == :matrix_free_mc_em_reml
    @test fit.converged
    @test length(fit.variance_components.sigmas) == 2
    @test all(fit.trace_mcse .> 0)                                  # honest gradient noise band
    relerr = vcat(abs.(fit.variance_components.sigmas .- exsig) ./ exsig,
                  abs(fit.variance_components.sigma_e2 - exse) / exse)
    @test maximum(relerr) < 0.05                                    # recovers exact optimum within MC error
    @test length(fit.beta) == 1 && length(fit.effects) == 2

    # more probes ⇒ closer to the exact optimum (MC error ∝ 1/√nprobe)
    coarse = fit_multi_effect_mc_reml(y, X, effects; nprobe = 40, seed = 20260703)
    fine = fit_multi_effect_mc_reml(y, X, effects; nprobe = 500, seed = 20260703)
    err_coarse = abs(coarse.variance_components.sigmas[1] - exsig[1]) / exsig[1]
    err_fine = abs(fine.variance_components.sigmas[1] - exsig[1]) / exsig[1]
    @test err_fine <= err_coarse                                    # tighter with more probes

    # guards
    @test_throws ArgumentError fit_multi_effect_mc_reml(y, X, effects; initial = [1.0, 1.0])  # wrong length
    @test_throws ArgumentError fit_multi_effect_mc_reml(y, X, effects; initial = [1.0, -1.0, 1.0])
end

@testset "Phase 1 fused AI-REML selinv trace (selinv_trace_against)" begin
    # The fused kernel must equal the materialize-then-broadcast formula it
    # replaces in fit_ai_reml — sum(Ainv .* takahashi_selinv(factor)[uu]) — to
    # rtol 1e-10, on tiny and larger (Mrode9-shaped) pedigree MME factors.
    function _trace_ref_and_fused(spec, sa2, se2)
        lhs, _, _ = HSquared._sparse_mme_system(spec, sa2, se2)
        factor = cholesky(Symmetric(lhs); check = true)
        Ainv = sparse(Float64.(spec.Ainv))
        nfixed = size(spec.X, 2)
        ref = sum(Ainv .*
                  HSquared.takahashi_selinv(factor)[(nfixed + 1):end, (nfixed + 1):end])
        fused = HSquared.selinv_trace_against(factor, Ainv, nfixed)
        return ref, fused
    end

    # tiny 3-animal sire/dam/calf
    ped1 = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    spec1 = animal_model_spec([1.0, 2.5, 4.0], ones(3, 1), sparse(1.0I, 3, 3),
                              pedigree_inverse(ped1); ids = ped1.ids, method = :REML)
    r1, f1 = _trace_ref_and_fused(spec1, 1.2, 0.8)
    @test f1 ≈ r1 rtol = 1e-10

    # larger 8-animal pedigree with deeper relationship structure, two ratios
    ids8 = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped8 = normalize_pedigree(ids8,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    spec8 = animal_model_spec([2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5],
                              ones(8, 1), sparse(1.0I, 8, 8),
                              pedigree_inverse(ped8); ids = ped8.ids, method = :REML)
    r8, f8 = _trace_ref_and_fused(spec8, 1.5, 0.7)
    @test f8 ≈ r8 rtol = 1e-10
    r8b, f8b = _trace_ref_and_fused(spec8, 0.5, 2.0)
    @test f8b ≈ r8b rtol = 1e-10

    # fit_ai_reml's recovered optimum is unchanged: still matches the independent
    # sparse REML optimizer (the trace refactor is numerically equivalent).
    ai = fit_ai_reml(spec8; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    sr = fit_sparse_reml(spec8; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test ai.converged
    # loglik is the tight invariant (the n=8 REML surface is flat, so the
    # variance components agree only loosely — matching the AI-REML testset).
    @test ai.likelihood.loglik ≈ sr.likelihood.loglik rtol = 1e-5
    @test ai.variance_components.sigma_a2 ≈ sr.variance_components.sigma_a2 rtol = 2e-2
    @test ai.variance_components.sigma_e2 ≈ sr.variance_components.sigma_e2 rtol = 2e-2
end

@testset "Variance-component forest plot-data (#54 set B, R hs_gg_forest)" begin
    # REML fit (interior 8-animal pedigree) -> estimated VC + h2 forest data
    ids8 = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped8 = normalize_pedigree(ids8,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    spec8 = animal_model_spec([2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5], ones(8, 1),
        sparse(1.0I, 8, 8), pedigree_inverse(ped8); ids = ped8.ids, method = :REML)
    rfit = fit_ai_reml(spec8; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    vc = variance_components(rfit)
    pd = variance_components_plot_data(rfit)
    @test pd.term == ["sigma_a2", "sigma_e2", "h2"]
    @test pd.estimate ≈ [vc.sigma_a2, vc.sigma_e2, heritability(rfit)]
    @test pd.panel == ["variance components", "variance components", "heritability"]
    @test pd.supplied === false                                   # ESTIMATED, not supplied
    @test pd.level == 0.95
    @test propertynames(pd) ==
          (:term, :estimate, :lo, :hi, :panel, :level, :interval_method, :interval_status,
           :interval_reason, :supplied)
    # interval consistency: matches the extractors when available, else NaN / "none"
    local h2ci
    try
        h2ci = heritability_interval(rfit; level = 0.95)
    catch
        h2ci = nothing
    end
    if h2ci === nothing
        @test pd.interval_status == "none" && all(isnan, pd.lo) && all(isnan, pd.hi)
    else
        @test pd.interval_status == "experimental_asymptotic"
        @test pd.lo[3] ≈ h2ci.lower && pd.hi[3] ≈ h2ci.upper
        @test 0 <= pd.lo[3] <= 1 && 0 <= pd.hi[3] <= 1            # h2 row in (0,1)
        # VC-row whiskers: raw normal-Wald estimate ± z·SE, UNCLAMPED (may cross 0)
        ses = variance_component_standard_errors(rfit)
        zq = HSquared._standard_normal_quantile(0.975)
        @test pd.lo[1] ≈ vc.sigma_a2 - zq * ses.sigma_a2
        @test pd.hi[1] ≈ vc.sigma_a2 + zq * ses.sigma_a2
        @test pd.lo[2] ≈ vc.sigma_e2 - zq * ses.sigma_e2
        @test pd.hi[2] ≈ vc.sigma_e2 + zq * ses.sigma_e2
    end

    # ML fit -> SE machinery is REML-only: graceful degrade to points-only (no whiskers)
    mlspec = animal_model_spec([1.0, 2.0, 3.0], ones(3, 1), sparse(1.0I, 3, 3),
        sparse(1.0I, 3, 3); ids = ["a", "b", "c"], method = :ML)
    mlfit = AnimalModelFit(mlspec, gaussian_loglik(mlspec, 1.0, 1.0; method = :ML),
        (sigma_a2 = 1.0, sigma_e2 = 1.0), true, "test", 0)
    pdml = variance_components_plot_data(mlfit)
    @test pdml.estimate ≈ [1.0, 1.0, 0.5]
    @test pdml.interval_status == "none"
    @test all(isnan, pdml.lo) && all(isnan, pdml.hi)
    @test pdml.supplied === false

    @test_throws ArgumentError variance_components_plot_data(rfit; level = 1.5)
end

@testset "Phase 1 REML optimizer recovery (dense vs sparse)" begin
    # Interior REML optimum (8-animal pedigree, one record each). The dense
    # `fit_variance_components(:REML)` and sparse `fit_sparse_reml` optimize the
    # SAME REML objective, so they must recover the same variance components,
    # heritability, log-likelihood, and EBVs — and a different start must reach
    # the same optimum. This pins optimizer correctness AT the optimum, beyond
    # the earlier "improves over the start" check.
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(
        ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"],
    )
    Ainv = pedigree_inverse(ped)
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X = ones(8, 1)
    Z = sparse(1.0I, 8, 8)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)

    dense = fit_variance_components(
        spec;
        initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
        method = :REML,
    )
    sparse_fit = fit_sparse_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))

    # genuine interior optimum (not the σ²a = 0 boundary)
    @test dense.variance_components.sigma_a2 > 0.5
    @test 0 < heritability(dense) < 1

    # dense and sparse recover the same REML optimum
    @test sparse_fit.variance_components.sigma_a2 ≈
          dense.variance_components.sigma_a2 rtol = 1e-3
    @test sparse_fit.variance_components.sigma_e2 ≈
          dense.variance_components.sigma_e2 rtol = 1e-3
    @test heritability(sparse_fit) ≈ heritability(dense) rtol = 1e-3
    @test sparse_fit.likelihood.loglik ≈ dense.likelihood.loglik rtol = 1e-6
    @test breeding_values(sparse_fit).values ≈
          breeding_values(dense).values rtol = 1e-3 atol = 1e-6

    # multi-start robustness: a different start reaches the same optimum
    sparse_alt = fit_sparse_reml(spec; initial = (sigma_a2 = 3.0, sigma_e2 = 0.3))
    @test sparse_alt.variance_components.sigma_a2 ≈
          sparse_fit.variance_components.sigma_a2 rtol = 1e-2
    @test sparse_alt.variance_components.sigma_e2 ≈
          sparse_fit.variance_components.sigma_e2 rtol = 1e-2

    # boundary optimum: dense and sparse still agree when the REML optimum is at
    # σ²a = 0 (a small all-different-start fixture)
    bped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    bspec = animal_model_spec(
        [1.0, 2.5, 4.0],
        ones(3, 1),
        sparse(1.0I, 3, 3),
        pedigree_inverse(bped);
        ids = bped.ids,
        method = :REML,
    )
    bdense = fit_variance_components(
        bspec;
        initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
        method = :REML,
    )
    bsparse = fit_sparse_reml(bspec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test bsparse.variance_components.sigma_a2 ≈
          bdense.variance_components.sigma_a2 atol = 1e-5
    @test bsparse.likelihood.loglik ≈ bdense.likelihood.loglik rtol = 1e-6
end

@testset "Phase 1 AI-REML estimator" begin
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(
        ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"],
    )
    Ainv = pedigree_inverse(ped)
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X = ones(8, 1)
    Z = sparse(1.0I, 8, 8)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)

    ai = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    nm = fit_sparse_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))

    @test ai isa AnimalModelFit
    @test ai.target == :ai_reml
    @test ai.converged
    # F3 made the convergence criterion scale-invariant (also stops on the relative VC
    # change, not only the absolute REML score, which scales with n). This tiny FLAT 8-animal
    # surface cannot reproduce the large-n behavior — it converges via the score path and
    # takes ~69 iterations regardless — so there is no meaningful in-CI assertion for the F3
    # path here; the scale evidence is the DRAC checkpoint (q=300k 36 s -> 2.3 s, converged:
    # docs/dev-log/recovery-checkpoints/2026-06-23-f0-scale-baseline.md). `@test ai.converged`
    # above is the regression guard against convergence breaking.
    # AI-REML recovers the same REML optimum as the NelderMead optimizer: the
    # log-likelihood matches tightly; the variance components agree (looser, the
    # surface is flat for this tiny fixture).
    @test ai.likelihood.loglik ≈ nm.likelihood.loglik rtol = 1e-5
    @test ai.variance_components.sigma_a2 ≈ nm.variance_components.sigma_a2 rtol = 2e-2
    @test ai.variance_components.sigma_e2 ≈ nm.variance_components.sigma_e2 rtol = 2e-2
    @test heritability(ai) ≈ heritability(nm) rtol = 1e-2
    @test breeding_values(ai).values ≈ breeding_values(nm).values rtol = 1e-2 atol = 1e-6

    # path-aware diagnostics
    d = fit_diagnostics(ai)
    @test d.target == :ai_reml
    @test d.sparse_mme_path == true
    @test d.variance_components_source == :estimated_ai_reml

    # target dispatch reaches the same optimum from a different start
    t = fit_animal_model(spec; target = :ai_reml, initial = (sigma_a2 = 0.5, sigma_e2 = 0.5))
    @test t.target == :ai_reml
    @test t.likelihood.loglik ≈ ai.likelihood.loglik rtol = 1e-5

    # guards
    @test_throws ArgumentError fit_ai_reml(
        animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :ML),
    )
    @test_throws ArgumentError fit_ai_reml(spec; initial = (sigma_a2 = -1.0, sigma_e2 = 1.0))
    @test_throws ArgumentError fit_animal_model(
        spec;
        target = :ai_reml,
        variance_components = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    )
end

@testset "fit_ai_reml internal optimizer-localization diagnostics" begin
    ids = ["d1", "d2", "d3", "d4", "d5", "d6", "d7", "d8"]
    ped = normalize_pedigree(
        ids,
        ["0", "0", "d1", "d1", "d2", "d2", "d3", "d5"],
        ["0", "0", "d2", "d2", "0", "0", "d4", "d6"],
    )
    spec = animal_model_spec(
        [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5],
        ones(8, 1),
        sparse(1.0I, 8, 8),
        pedigree_inverse(ped);
        ids = ped.ids,
        method = :REML,
    )

    # The public wrapper remains the exact fit half of the internal path.
    public_fit = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    internal = HSquared._fit_ai_reml_diagnostics(
        spec;
        initial = (sigma_a2 = 1.0, sigma_e2 = 1.0),
    )
    @test internal.fit.spec === public_fit.spec
    @test internal.fit.likelihood.loglik == public_fit.likelihood.loglik
    @test internal.fit.likelihood.beta == public_fit.likelihood.beta
    @test internal.fit.variance_components == public_fit.variance_components
    @test internal.fit.converged == public_fit.converged
    @test internal.fit.optimizer_status == public_fit.optimizer_status
    @test internal.fit.iterations == public_fit.iterations
    @test internal.fit.target == public_fit.target
    @test internal.fit.dense_validation_path == public_fit.dense_validation_path
    @test internal.fit.sparse_mme_path == public_fit.sparse_mme_path
    @test internal.fit.variance_components_source == public_fit.variance_components_source
    @test internal.diagnostics.termination_reason in
          ("score_tolerance", "relative_change_tolerance")
    @test internal.diagnostics.factorizations ==
          internal.fit.iterations + internal.diagnostics.em_steps
    @test internal.diagnostics.step_halvings >= 0
    @test isfinite(internal.diagnostics.ai_score_norm)
    @test all(isfinite, (internal.diagnostics.ai_score_a, internal.diagnostics.ai_score_e))

    capped = HSquared._fit_ai_reml_diagnostics(spec; iterations = 1)
    @test !capped.fit.converged
    @test capped.diagnostics.termination_reason == "iteration_limit"
    @test capped.diagnostics.factorizations == 1
    @test capped.diagnostics.em_steps == 0
    @test isfinite(capped.diagnostics.last_relative_change)

    warmed = HSquared._fit_ai_reml_diagnostics(spec; iterations = 1, em_warmup = 5)
    @test 0 <= warmed.diagnostics.em_steps <= 5
    @test warmed.diagnostics.factorizations ==
          warmed.fit.iterations + warmed.diagnostics.em_steps
end

@testset "v0.7 genomic closed-boundary resolution (doc 46)" begin
    function boundary_fixture(mode)
        # Deliberately construct strong lower/interior/upper profile targets.
        # Do not regenerate endpoint expectations from a stdlib RNG: randn's
        # seeded stream changed between Julia 1.10 and 1.12.
        values = repeat(collect(range(0.25, 4.0; length = 20)), inner = 2)
        n = length(values)
        exponent = mode == :lower ? 0.0 : mode == :interior ? 0.3 :
                   mode == :upper ? 0.75 : error("unknown boundary fixture mode")
        signs = repeat([1.0, -1.0], n ÷ 2)
        y = signs .* values .^ exponent
        K = Matrix(Diagonal(values))
        Q = Matrix(Diagonal(1 ./ values))
        ids = ["id$(i)" for i in 1:n]
        provenance = (
            relationship_source = "markers",
            relationship_method = "deterministic_test_kernel",
            allele_frequency_source = "deterministic_test",
            ridge = 0.0,
            scale_denominator = 1.0,
            relationship_scale = "K_test",
            id_order_fingerprint = HSquared._genomic_id_order_fingerprint(ids),
            marker_content_fingerprint = repeat("0", 64),
            kernel_fingerprint = HSquared._genomic_matrix_fingerprint("K_lambda", K, ids),
            precision_fingerprint = HSquared._genomic_matrix_fingerprint("Q_lambda", Q, ids),
        )
        spec = animal_model_spec(y, ones(n, 1), sparse(1.0I, n, n), Q;
                                 ids = ids, method = :REML)
        return (spec = spec, provenance = provenance, K = K)
    end

    @test HSquared._GENOMIC_BOUNDARY_EPSILON == 1e-7
    @test HSquared._GENOMIC_BOUNDARY_GRID_STEP == 0.0025
    @test HSquared._GENOMIC_BOUNDARY_DELTA == 1e-6
    @test HSquared._GENOMIC_BOUNDARY_KKT_TOL == 1e-8
    @test HSquared._GENOMIC_BOUNDARY_DOC46_COMMIT == "fe96a147"
    @test HSquared._GENOMIC_BOUNDARY_DOC46_SHA256 ==
          "283ab00bab3da925f0ac2916959efacaa7fb711c5da4dce09dd49ea568eef030"

    lower_fixture = boundary_fixture(:lower)
    lower = HSquared._fit_ai_reml_genomic_boundary(lower_fixture.spec;
        provenance = lower_fixture.provenance, kernel = lower_fixture.K)
    @test lower.boundary.status == "boundary_lower"
    @test lower.boundary.profile_ratio == 0.0
    @test lower.boundary.numerical_ratio == 1e-7
    @test lower.fit.converged
    @test lower.fit.optimizer_status == "boundary_lower"
    @test lower.fit.variance_components.sigma_a2 > 0
    @test lower.fit.variance_components.sigma_e2 > 0
    @test abs(lower.fit.likelihood.loglik - lower.boundary.profile_loglik) /
          length(lower_fixture.spec.y) <= 1e-8
    @test lower.boundary.lower_derivative_per_observation <= 1e-8

    upper_fixture = boundary_fixture(:upper)
    upper = HSquared._fit_ai_reml_genomic_boundary(upper_fixture.spec;
        provenance = upper_fixture.provenance, kernel = upper_fixture.K)
    @test upper.boundary.status == "boundary_upper"
    @test upper.boundary.profile_ratio == 1.0
    @test upper.boundary.numerical_ratio == 1 - 1e-7
    @test upper.fit.converged
    @test upper.fit.optimizer_status == "boundary_upper"
    # This compares the epsilon representation (r = 1 - 1e-7) with the exact
    # r = 1 profile. Its first-order gap is about 1e-8 per observation; Julia
    # 1.12 BLAS/LAPACK variation raises the observed gap to 1.09e-8.
    @test abs(upper.fit.likelihood.loglik - upper.boundary.profile_loglik) /
          length(upper_fixture.spec.y) <= 2e-8
    @test upper.boundary.upper_derivative_per_observation >= -1e-8

    interior_fixture = boundary_fixture(:interior)
    interior_spec = interior_fixture.spec
    ordinary = fit_ai_reml(interior_spec)
    interior = HSquared._fit_ai_reml_genomic_boundary(interior_spec;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K)
    @test interior.boundary.status == "interior"
    @test interior.fit.variance_components == ordinary.variance_components
    @test interior.fit.likelihood.loglik == ordinary.likelihood.loglik
    @test interior.fit.optimizer_status == ordinary.optimizer_status
    @test 1e-7 < interior.boundary.profile_ratio < 1 - 1e-7
    @test all(isfinite, (interior.boundary.profile_loglik,
                         interior.boundary.lower_derivative_per_observation,
                         interior.boundary.upper_derivative_per_observation))

    # The eigen-rotated evaluator is a performance rewrite of the frozen dense-H
    # formula, so compare the two directly at both endpoints and an interior r.
    precheck = HSquared._genomic_boundary_precheck(
        interior_spec, interior_fixture.provenance, interior_fixture.K)
    context = HSquared._genomic_profile_context(precheck)
    n_boundary = length(interior_spec.y)
    K_reconstructed = Matrix(precheck.qfactor \ Matrix{Float64}(I, n_boundary, n_boundary))
    function dense_profile(r)
        H = Symmetric(r .* K_reconstructed .+
                      (1-r) .* Matrix{Float64}(I, n_boundary, n_boundary))
        F = cholesky(H)
        hi_x = F \ Matrix(interior_spec.X)
        hi_y = F \ Vector(interior_spec.y)
        fixed = cholesky(Symmetric(transpose(interior_spec.X) * hi_x))
        rhs = transpose(interior_spec.X) * hi_y
        quad = dot(interior_spec.y, hi_y) - dot(rhs, fixed \ rhs)
        df = n_boundary - size(interior_spec.X, 2)
        t_hat = quad / df
        ll = -0.5 * (df * (1 + log(2pi*t_hat)) +
            2sum(log, diag(F.U)) + 2sum(log, diag(fixed.U)))
        (loglik=ll, t_hat=t_hat)
    end
    for r in (0.0, 0.37, 1.0)
        fast = HSquared._genomic_profile_reml(context, r)
        dense = dense_profile(r)
        @test fast.loglik ≈ dense.loglik atol=1e-10 rtol=0
        @test fast.t_hat ≈ dense.t_hat atol=1e-10 rtol=0
    end

    supplied_provenance = HSquared._genomic_precision_provenance(
        Matrix(interior_spec.Ainv), interior_spec.ids)
    supplied_route = HSquared._fit_ai_reml_genomic_boundary(interior_spec;
        provenance = supplied_provenance)
    @test supplied_route.boundary.profile_ratio == interior.boundary.profile_ratio
    @test supplied_route.boundary.profile_loglik == interior.boundary.profile_loglik

    bad_z = animal_model_spec(interior_spec.y, interior_spec.X,
        sparse(circshift(Matrix{Float64}(I, n_boundary, n_boundary), (0, 1))), interior_spec.Ainv;
        ids = interior_spec.ids, method = :REML)
    unresolved = HSquared._fit_ai_reml_genomic_boundary(bad_z;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K)
    @test unresolved.boundary.status == "boundary_unresolved"
    @test unresolved.boundary.reason == "nonidentity_Z"
    @test unresolved.fit === nothing
    @test unresolved.boundary.profile_ratio === nothing
    @test unresolved.boundary.numerical_ratio === nothing

    rescued = HSquared._fit_ai_reml_genomic_boundary(interior_spec;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K,
        iterations = 1)
    @test rescued.boundary.status == "interior_rescued"
    @test rescued.fit.converged
    @test rescued.fit.optimizer_status == "interior_rescued"
    @test abs(rescued.fit.likelihood.loglik - rescued.boundary.profile_loglik) /
          n_boundary <= 1e-8

    Q = Matrix(interior_spec.Ainv)
    asymmetric = copy(Q); asymmetric[1, 2] += 0.1
    asymmetric_spec = animal_model_spec(interior_spec.y, interior_spec.X,
        interior_spec.Z, asymmetric; ids = interior_spec.ids, method = :REML)
    asymmetric_result = HSquared._fit_ai_reml_genomic_boundary(asymmetric_spec;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K)
    @test asymmetric_result.fit === nothing
    @test asymmetric_result.boundary.reason == "asymmetric_precision"

    nonfinite_y = copy(interior_spec.y); nonfinite_y[1] = NaN
    nonfinite_y_spec = animal_model_spec(nonfinite_y, interior_spec.X,
        interior_spec.Z, interior_spec.Ainv; ids = interior_spec.ids, method = :REML)
    @test HSquared._fit_ai_reml_genomic_boundary(nonfinite_y_spec;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K).boundary.reason == "nonfinite_y"

    nonfinite_q = copy(Q); nonfinite_q[1, 1] = NaN
    nonfinite_q_spec = animal_model_spec(interior_spec.y, interior_spec.X,
        interior_spec.Z, nonfinite_q; ids = interior_spec.ids, method = :REML)
    @test HSquared._fit_ai_reml_genomic_boundary(nonfinite_q_spec;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K).boundary.reason == "nonfinite_precision"

    indefinite_q = copy(Q); indefinite_q[1, 1] = -1
    indefinite_q_spec = animal_model_spec(interior_spec.y, interior_spec.X,
        interior_spec.Z, indefinite_q; ids = interior_spec.ids, method = :REML)
    @test HSquared._fit_ai_reml_genomic_boundary(indefinite_q_spec;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K).boundary.reason == "nonpositive_precision"

    rank_bad_X = hcat(interior_spec.X, interior_spec.X)
    rank_bad_spec = animal_model_spec(interior_spec.y, rank_bad_X,
        interior_spec.Z, interior_spec.Ainv; ids = interior_spec.ids, method = :REML)
    @test HSquared._fit_ai_reml_genomic_boundary(rank_bad_spec;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K).boundary.reason == "rank_deficient_X"

    ml_spec = animal_model_spec(interior_spec.y, interior_spec.X,
        interior_spec.Z, interior_spec.Ainv; ids = interior_spec.ids, method = :ML)
    ml_result = HSquared._fit_ai_reml_genomic_boundary(ml_spec;
        provenance = interior_fixture.provenance, kernel = interior_fixture.K)
    @test ml_result.fit === nothing
    @test ml_result.boundary.reason == "non_reml_method"

    malformed_kernel = fill("not-a-number", size(interior_fixture.K))
    malformed_kernel_result = HSquared._fit_ai_reml_genomic_boundary(interior_spec;
        provenance = interior_fixture.provenance, kernel = malformed_kernel)
    @test malformed_kernel_result.fit === nothing
    @test malformed_kernel_result.boundary.reason == "nonnumeric_marker_kernel"

    @test HSquared._genomic_refinement_accepted(true, 0.4, -10.0, 0.3, 0.5, 10.0, 120)
    @test !HSquared._genomic_refinement_accepted(false, 0.4, -10.0, 0.3, 0.5, 10.0, 120)
    @test !HSquared._genomic_refinement_accepted(true, NaN, -10.0, 0.3, 0.5, 10.0, 120)
    @test !HSquared._genomic_refinement_accepted(true, 0.6, -10.0, 0.3, 0.5, 10.0, 120)

    wrong_provenance = merge(interior_fixture.provenance,
        (precision_fingerprint = repeat("0", 64),))
    @test HSquared._fit_ai_reml_genomic_boundary(interior_spec;
        provenance = wrong_provenance, kernel = interior_fixture.K).boundary.reason == "precision_fingerprint_mismatch"
    nongeno_provenance = merge(interior_fixture.provenance,
        (relationship_source = "pedigree",))
    @test HSquared._fit_ai_reml_genomic_boundary(interior_spec;
        provenance = nongeno_provenance, kernel = interior_fixture.K).boundary.reason == "non_genomic_provenance"

    tie_ids = ["t$(i)" for i in 1:8]
    tie_Q = Matrix{Float64}(I, 8, 8)
    tie_spec = animal_model_spec(collect(1.0:8.0), ones(8, 1),
        sparse(1.0I, 8, 8), tie_Q; ids = tie_ids, method = :REML)
    tie_provenance = HSquared._genomic_precision_provenance(tie_Q, tie_ids)
    tie_result = HSquared._fit_ai_reml_genomic_boundary(tie_spec;
        provenance = tie_provenance, iterations = 1)
    @test tie_result.boundary.status == "boundary_unresolved"
    @test tie_result.boundary.reason == "endpoint_pair_tie"
    @test tie_result.fit !== nothing && !tie_result.fit.converged
    @test tie_result.fit.optimizer_status == "boundary_unresolved"

    endpoint_interior_tie = HSquared._genomic_boundary_classify_candidates(
        10.0, 10.0, 9.0, true, -0.1, -0.1, 120)
    @test endpoint_interior_tie.status == "boundary_unresolved"
    @test endpoint_interior_tie.reason == "endpoint_interior_tie"
    reversed_lower_kkt = HSquared._genomic_boundary_classify_candidates(
        10.0, 9.0, 8.0, true, 0.1, -0.1, 120)
    @test reversed_lower_kkt.status == "boundary_unresolved"
    @test reversed_lower_kkt.reason == "classification_disagreement"

    big_n = 2001
    big_ids = ["big$(i)" for i in 1:big_n]
    big_spec = animal_model_spec(ones(big_n), ones(big_n, 1),
        sparse(1.0I, big_n, big_n), sparse(1.0I, big_n, big_n);
        ids = big_ids, method = :REML)
    big_result = HSquared._fit_ai_reml_genomic_boundary(big_spec;
        provenance = (relationship_source = "supplied_Ginv",
            id_order_fingerprint = "not-read", precision_fingerprint = "not-read"))
    @test big_result.fit === nothing
    @test big_result.boundary.reason == "dense_limit"
end

include("wave4_genomic_boundary_near_endpoint.jl")
include("test_issue_399_spectral_boundary.jl")

@testset "fit_ai_reml graceful σ²→0 boundary (no throw on degenerate spec)" begin
    # A degenerate spec (constant y → no genetic signal → the REML optimum sits at the
    # σ²a→0 boundary) drives AI-REML toward σ²→0, where the finite Newton step grows large
    # relative to the tiny σ and 60 step-halvings can no longer keep σ positive. The old
    # code THREW "could not keep variance components positive" — intermittently on CI
    # (FP/environment-sensitive: a Mac grinds to the iteration cap, Linux CI reaches the
    # boundary in fewer iters and threw). It must instead STOP at the current finite,
    # positive σ with converged=false (the V1-REML boundary contract: finite positive OR
    # documented error, never NaN garbage). Both fixtures below threw deterministically
    # pre-fix.
    bAinv = Matrix(pedigree_inverse([1, 2, 3], [0, 0, 1], [0, 0, 2]))
    bspec = animal_model_spec([5.0, 5.0, 5.0], ones(3, 1), Matrix(1.0I, 3, 3), bAinv; method = :REML)
    bfit = fit_ai_reml(bspec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0), iterations = 1000)  # must NOT throw
    @test bfit isa AnimalModelFit
    @test !bfit.converged                                          # boundary: did not converge
    @test bfit.variance_components.sigma_a2 > 0 && isfinite(bfit.variance_components.sigma_a2)
    @test bfit.variance_components.sigma_e2 > 0 && isfinite(bfit.variance_components.sigma_e2)
    # the single-step fixture (y has no genetic signal) pushed to the boundary — threw at
    # 5000 iters pre-fix; must now return finite positive σ.
    sAinv = Matrix(pedigree_inverse([1, 2, 3, 4, 5], [0, 0, 1, 1, 3], [0, 0, 2, 2, 4]))
    sspec = animal_model_spec([10.0, 12, 11, 9, 13], ones(5, 1), Matrix(1.0I, 5, 5), sAinv; method = :REML)
    sfit = fit_ai_reml(sspec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0), iterations = 5000)
    @test sfit.variance_components.sigma_a2 > 0 && isfinite(sfit.variance_components.sigma_a2)
    @test sfit.variance_components.sigma_e2 > 0 && isfinite(sfit.variance_components.sigma_e2)
end

@testset "fit_ai_reml EM-REML warm-start (em_warmup, opt-in robustness)" begin
    # EM-REML warm-start: a few monotone, in-bounds EM iterations (the closed form that zeroes
    # the REML score) before the AI/Newton step. OPT-IN — default `em_warmup = 0` is byte-
    # identical to the pre-warm-start path. CI-gated here: OPTIMUM-INVARIANCE on an identified
    # fixture + extreme-start correctness; it does NOT change the σ²→0 / non-identified boundary
    # contract (finite positive + never throws). The measured iteration reduction is in
    # `sim/em_warmstart_benchmark.jl` + the 2026-06-23 after-task report, not pinned here.

    # ── identified interior fixture: seeded gene-dropping (real genetic signal → σ²a > 0) ──
    let
        nsire, ndam, noff = 10, 30, 100
        sids = ["ws$i" for i in 1:nsire]; dids = ["wd$i" for i in 1:ndam]; oids = ["wo$i" for i in 1:noff]
        ids = vcat(sids, dids, oids)
        sire = vcat(fill("0", nsire + ndam), [sids[((i - 1) % nsire) + 1] for i in 1:noff])
        dam = vcat(fill("0", nsire + ndam), [dids[((i - 1) % ndam) + 1] for i in 1:noff])
        ped = normalize_pedigree(ids, sire, dam); q = length(ped.ids)
        Ainv = pedigree_inverse(ped)
        rng = MersenneTwister(20260623); u = zeros(q)            # gene-dropping BVs (σ²a = 1)
        @inbounds for i in 1:q
            s = ped.sire[i]; d = ped.dam[i]
            pa = s > 0 ? u[s] : 0.0; pb = d > 0 ? u[d] : 0.0
            nk = (s > 0) + (d > 0); msv = nk == 0 ? 1.0 : (nk == 1 ? 0.75 : 0.5)
            u[i] = 0.5 * (pa + pb) + sqrt(msv) * randn(rng)
        end
        y = 5.0 .+ u .+ randn(rng, q)                            # σ²e = 1
        spec = animal_model_spec(y, ones(q, 1), sparse(1.0I, q, q), Ainv; ids = ped.ids, method = :REML)

        # default == em_warmup = 0 (the opt-in default is byte-identical to the pre-warm-start path)
        f_default = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
        f_zero = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0), em_warmup = 0)
        @test f_default.converged
        @test f_default.variance_components.sigma_a2 > 0                       # interior, not boundary
        @test f_default.variance_components.sigma_a2 == f_zero.variance_components.sigma_a2
        @test f_default.variance_components.sigma_e2 == f_zero.variance_components.sigma_e2
        @test f_default.iterations == f_zero.iterations

        # OPTIMUM-INVARIANT: the warm-start never changes the converged estimates
        for ew in (3, 5, 15)
            fw = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0), em_warmup = ew)
            @test fw.converged
            @test fw.variance_components.sigma_a2 ≈ f_default.variance_components.sigma_a2 rtol = 1e-6
            @test fw.variance_components.sigma_e2 ≈ f_default.variance_components.sigma_e2 rtol = 1e-6
        end

        # EXTREME-START correctness: from a terrible start the warm-start still reaches the SAME optimum
        f_bad = fit_ai_reml(spec; initial = (sigma_a2 = 1e4, sigma_e2 = 1e-2), em_warmup = 5)
        @test f_bad.converged
        @test f_bad.variance_components.sigma_a2 ≈ f_default.variance_components.sigma_a2 rtol = 1e-6
        @test f_bad.variance_components.sigma_e2 ≈ f_default.variance_components.sigma_e2 rtol = 1e-6
    end

    # ── boundary contract preserved on the non-identified #182 single-step fixture ──
    # σ²a is genuinely unidentified here, so the fit does NOT converge regardless of warm-up; the
    # warm-start must still return FINITE POSITIVE σ and never throw. It does NOT fix the boundary
    # and may shift the non-converged estimate — by design `converged = false` is the honest
    # signal, not the value (so we assert the contract, not optimum-invariance).
    let
        sAinv = Matrix(pedigree_inverse([1, 2, 3, 4, 5], [0, 0, 1, 1, 3], [0, 0, 2, 2, 4]))
        sspec = animal_model_spec([10.0, 12, 11, 9, 13], ones(5, 1), Matrix(1.0I, 5, 5), sAinv; method = :REML)
        for ew in (0, 5, 25)
            f = fit_ai_reml(sspec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0), em_warmup = ew)  # must NOT throw
            @test isfinite(f.variance_components.sigma_a2) && f.variance_components.sigma_a2 > 0
            @test isfinite(f.variance_components.sigma_e2) && f.variance_components.sigma_e2 > 0
        end
    end
end

@testset "Phase 1 large-pedigree sparse AI-REML fit + selinv PEV hardening (#6)" begin
    # Deterministic ~420-animal half-sib pedigree. The existing AI-REML / selinv tests
    # use ≤110 animals; this hardens the SPARSE fit path (`fit_ai_reml` → sparse CHOLMOD
    # Cholesky + Takahashi selected inverse) at a larger scale. CORRECTNESS-at-scale only
    # — NO timing is asserted (this is not a performance claim).
    nsire, ndam, noff = 30, 90, 300
    sids = ["s$i" for i in 1:nsire]; dids = ["d$i" for i in 1:ndam]; oids = ["o$i" for i in 1:noff]
    ids = vcat(sids, dids, oids)
    sire = vcat(fill("0", nsire + ndam), [sids[((i - 1) % nsire) + 1] for i in 1:noff])
    dam = vcat(fill("0", nsire + ndam), [dids[((i - 1) % ndam) + 1] for i in 1:noff])
    ped = normalize_pedigree(ids, sire, dam)
    Ainv = pedigree_inverse(ped); q = length(ped.ids)
    @test q == nsire + ndam + noff                                  # 420 animals
    y = [2.0 + sin(0.07 * i) + 0.5 * cos(0.013 * i) for i in 1:q]   # deterministic, structured
    X = ones(q, 1); Z = sparse(1.0I, q, q)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)

    fit = fit_ai_reml(spec; initial = (sigma_a2 = 0.5, sigma_e2 = 0.5))
    @test fit.converged
    @test fit.variance_components.sigma_a2 > 0 && fit.variance_components.sigma_e2 > 0

    # self-consistency at scale: henderson_mme at the fitted VCs reproduces β + EBVs EXACTLY
    hm = henderson_mme(spec, fit.variance_components.sigma_a2, fit.variance_components.sigma_e2)
    @test fixed_effects(fit) ≈ hm.beta atol = 1e-8
    @test breeding_values(fit).values ≈ hm.animal_effects.values atol = 1e-7

    # the Takahashi selected-inverse PEV/reliability matches the dense MME-inverse
    # diagonal at 420 animals (extends V1-SELINV-PEV from a 110-animal pedigree to 420)
    @test prediction_error_variance(fit; method = :selinv).values ≈
          prediction_error_variance(fit; method = :dense).values atol = 1e-8
    @test reliability(fit; method = :selinv).values ≈
          reliability(fit; method = :dense).values atol = 1e-8
end

@testset "Phase 1 sparse AI-REML / selinv boundary hardening (#6)" begin
    # Deterministic (RNG-free) boundary / stress cases for the sparse AI-REML + selinv
    # PEV path. CORRECTNESS ONLY — no timing or performance is asserted.
    #
    # Pedigree: two founders (f1, f2) + a 3-generation selfing chain (s1, s2, s3) from f1,
    # then three offspring that cross back to f2 or f1. This produces inbreeding
    # coefficients F ∈ {0, 0.5, 0.75, 0.875} in the same pedigree, exercising the
    # Henderson Ainv rule and the AI-REML / selinv paths under high inbreeding.

    ib_ids   = ["f1", "f2", "s1",  "s2",  "s3",  "c1",  "c2",  "c3"]
    ib_sires = ["0",  "0",  "f1",  "s1",  "s2",  "s3",  "s3",  "f1"]
    ib_dams  = ["0",  "0",  "f1",  "s1",  "s2",  "f2",  "f2",  "f2"]
    ib_ped = normalize_pedigree(ib_ids, ib_sires, ib_dams; allow_selfing = true)
    ib_q   = length(ib_ped.ids)

    # --- Case 1: highly-inbred pedigree: Ainv == inv(A), convergence, self-consistency ---

    ib_F = inbreeding_coefficients(ib_ped)
    @test any(ib_F .>= 0.5)                  # at least one animal with high F
    @test any(ib_F .>= 0.875)                # selfing chain reaches deep inbreeding

    ib_A    = additive_relationship(ib_ped)
    ib_Ainv = pedigree_inverse(ib_ped)
    # pedigree_inverse == inv(additive_relationship) holds even under high inbreeding
    @test Matrix(ib_Ainv) ≈ inv(Symmetric(ib_A)) atol = 1e-8

    # Structured deterministic y: groups high-value animals (founders f2, offspring c1/c2)
    # and low-value animals (inbred selfing chain). Provides interior REML optimum.
    ib_y = [1.0, 3.5, 1.5, 1.2, 1.0, 3.2, 3.8, 2.5]
    ib_X = ones(ib_q, 1)
    ib_Z = sparse(1.0I, ib_q, ib_q)
    ib_spec = animal_model_spec(ib_y, ib_X, ib_Z, ib_Ainv; ids = ib_ped.ids, method = :REML)

    ib_fit = fit_ai_reml(ib_spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test ib_fit.converged                                        # converges on inbred pedigree
    @test ib_fit.variance_components.sigma_a2 > 0
    @test ib_fit.variance_components.sigma_e2 > 0

    # self-consistency at the inbred optimum: henderson_mme reproduces β + EBVs EXACTLY
    ib_hm = henderson_mme(ib_spec,
                          ib_fit.variance_components.sigma_a2,
                          ib_fit.variance_components.sigma_e2)
    @test fixed_effects(ib_fit) ≈ ib_hm.beta atol = 1e-8
    @test breeding_values(ib_fit).values ≈ ib_hm.animal_effects.values atol = 1e-7

    # --- Case 2: near-boundary σ²a (low heritability, near-zero optimum) ---
    # A near-constant y drives σ²a toward zero. Since PR #182 `fit_ai_reml` STOPS GRACEFULLY
    # at this boundary: it returns a finite, POSITIVE optimum with `converged = false` rather
    # than throwing (the σ²→0 boundary `throw` was replaced by a graceful `break`; see
    # `src/likelihood.jl`). The engine never returns NaN garbage. The try/catch below is now
    # defense-in-depth only — the boundary `ErrorException` is gone, so the sole error still
    # theoretically reachable is a `PosDefException` from an indefinite MME factorization
    # (`cholesky(...; check = true)`); in practice the graceful path (a) is taken.
    low_y    = [3.01, 2.99, 3.00, 3.01, 2.99, 3.00, 3.01, 2.99]
    low_spec = animal_model_spec(low_y, ib_X, ib_Z, ib_Ainv; ids = ib_ped.ids, method = :REML)
    low_fit = nothing
    low_err = nothing
    try
        low_fit = fit_ai_reml(low_spec; initial = (sigma_a2 = 0.1, sigma_e2 = 0.5))
    catch e
        low_err = e
    end
    if low_err === nothing
        # (a) reached a finite, positive optimum: VCs finite/positive + self-consistency
        @test isfinite(low_fit.variance_components.sigma_a2) && low_fit.variance_components.sigma_a2 > 0
        @test isfinite(low_fit.variance_components.sigma_e2) && low_fit.variance_components.sigma_e2 > 0
        low_hm = henderson_mme(low_spec,
                               low_fit.variance_components.sigma_a2,
                               low_fit.variance_components.sigma_e2)
        @test fixed_effects(low_fit) ≈ low_hm.beta atol = 1e-8
        @test breeding_values(low_fit).values ≈ low_hm.animal_effects.values atol = 1e-7
    else
        # (b) defensive only: the boundary `ErrorException` was removed in PR #182, so the
        # sole error still reachable here is a `PosDefException` (indefinite factorization),
        # never NaN garbage. The `ErrorException` disjunct is kept as harmless belt-and-braces.
        @test low_err isa ErrorException || low_err isa LinearAlgebra.PosDefException
    end

    # Note: low_fit.converged may be false on a boundary optimum — that is correct
    # behavior and is NOT asserted either way; no @test on low_fit.converged.

    # --- Case 3: selinv exact at the boundary — inbred pedigree, high-F animals ---
    # On ib_fit (highly-inbred pedigree), the Takahashi selected inverse must equal
    # the dense MME-inverse diagonal at the same machine precision as non-inbred cases.

    @test prediction_error_variance(ib_fit; method = :selinv).values ≈
          prediction_error_variance(ib_fit; method = :dense).values atol = 1e-8
    @test reliability(ib_fit; method = :selinv).values ≈
          reliability(ib_fit; method = :dense).values atol = 1e-8
end

@testset "Phase 2 genomic relationship matrix (VanRaden)" begin
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 1]   # 4 individuals x 3 biallelic markers
    G = genomic_relationship_matrix(M)
    @test size(G) == (4, 4)
    @test G ≈ transpose(G)                          # symmetric
    @test G[1, 1] ≈ 1.130435 rtol = 1e-5            # hand-computed VanRaden entries
    @test G[1, 2] ≈ -1.304348 rtol = 1e-5
    @test minimum(eigvals(Symmetric(G))) > -1e-8    # PSD (rank-deficient: m < n)

    # supplied allele frequencies reproduce the estimated-frequency result
    G2 = genomic_relationship_matrix(M; allele_frequencies = [0.375, 0.625, 0.5])
    @test G2 ≈ G

    # guards
    @test_throws ArgumentError genomic_relationship_matrix(M; allele_frequencies = [0.5, 0.5])
    @test_throws ArgumentError genomic_relationship_matrix([3.0 1.0; 0.0 2.0])
    @test_throws ArgumentError genomic_relationship_matrix(zeros(2, 2))
end

@testset "Phase 2 VanRaden method-2 (standardized) genomic relationship" begin
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 2; 1 0 2; 2 1 1]   # 6 individuals x 3 markers
    G1 = genomic_relationship_matrix(M)                          # method 1 (default)
    G2 = genomic_relationship_matrix(M; method = :vanraden2)     # standardized markers

    @test genomic_relationship_matrix(M; method = :vanraden1) == G1   # default == :vanraden1
    @test issymmetric(G2)
    @test minimum(eigvals(Symmetric(G2))) >= -1e-8               # PSD
    @test !isapprox(G2, G1)                                       # genuinely different construction

    # explicit standardized construction: Zs[:,j] = (M-2p)/sqrt(2p(1-p)), G2 = Zs Zs' / m
    cm = HSquared.centered_markers(M)
    Zs = cm.W ./ transpose(sqrt.(2 .* cm.p .* (1 .- cm.p)))
    @test G2 ≈ Zs * transpose(Zs) ./ size(M, 2)

    # supplied allele frequencies path works for method 2
    @test genomic_relationship_matrix(M; method = :vanraden2,
                                      allele_frequencies = cm.p) ≈ G2

    # guards: unknown method, and a monomorphic marker (2p(1-p)=0) under standardization
    @test_throws ArgumentError genomic_relationship_matrix(M; method = :bogus)
    mono = [0.0 1.0; 0.0 1.0; 0.0 2.0]   # column 1 monomorphic (p = 0)
    @test_throws ArgumentError genomic_relationship_matrix(mono; method = :vanraden2)
end

@testset "APY genomic inverse (Algorithm for Proven & Young, v0.8 V8.5)" begin
    # apy_genomic_relationship_inverse: core=all reduces EXACTLY to the full regularized inverse;
    # the approximation improves with core size (GEBV -> full-inverse GEBV as core -> effective rank).
    rng = MersenneTwister(3); n = 120; m = 600
    pf = 0.05 .+ 0.9 .* rand(rng, m)
    M = Float64[(rand(rng) < pf[j]) + (rand(rng) < pf[j]) for i in 1:n, j in 1:m]
    G = genomic_relationship_matrix(M; method = :vanraden1)
    ridge = 0.01

    # (1) EXACT REDUCTION: core = all animals == inv(G + ridge·I)
    full_inv = genomic_relationship_inverse(G; ridge = ridge)
    apy_all = apy_genomic_relationship_inverse(G, collect(1:n); ridge = ridge)
    @test size(apy_all) == (n, n)
    @test maximum(abs.(apy_all .- full_inv)) < 1e-8               # core=all == full inverse
    @test issymmetric(Symmetric(apy_all))

    # (2) APPROXIMATION improves as the core approaches all animals. A near-full core (only a few
    # non-core) is ~exact, and clearly closer to the full-inverse GEBV than a small core (with a
    # full-rank G, m > n, a mid-size core is a genuine low-rank approximation — the near-full core
    # is the robust demonstration that APY converges to the full inverse).
    y = 5.0 .+ randn(rng, n); X = ones(n, 1); sa2, se2 = 1.0, 1.0
    Z = sparse(1.0I, n, n)
    gebv_full = breeding_values(fit_gblup(y, X, Z, full_inv, sa2, se2)).values
    core_near = collect(1:(n - 3))          # 3 non-core → APY ~exact
    core_small = collect(1:(n ÷ 3))         # many non-core → approximate
    gebv_near = breeding_values(fit_gblup(y, X, Z, apy_genomic_relationship_inverse(G, core_near; ridge = ridge), sa2, se2)).values
    gebv_small = breeding_values(fit_gblup(y, X, Z, apy_genomic_relationship_inverse(G, core_small; ridge = ridge), sa2, se2)).values
    relerr(g) = norm(g .- gebv_full) / norm(gebv_full)           # relative L2 distance to full-inverse GEBV
    @test relerr(gebv_near) < relerr(gebv_small)                 # closer to all ⇒ closer to full
    @test relerr(gebv_near) < 0.05                               # near-full core is ~exact
    # core=all GEBV equals the full-inverse GEBV exactly
    gebv_apy_all = breeding_values(fit_gblup(y, X, Z, apy_all, sa2, se2)).values
    @test maximum(abs.(gebv_apy_all .- gebv_full)) < 1e-6

    # guards
    @test_throws ArgumentError apy_genomic_relationship_inverse(G, Int[]; ridge = ridge)      # empty core
    @test_throws ArgumentError apy_genomic_relationship_inverse(G, [1, n + 1]; ridge = ridge)  # out-of-range
    @test_throws ArgumentError apy_genomic_relationship_inverse(G, collect(1:n); ridge = -1.0) # ridge >= 0
end

@testset "v0.7 G-D backend dispatch (:cpu default / :cuda routing)" begin
    # backend = :cpu (default) is byte-identical; :cuda routes to the GPU stub (MethodError
    # without CUDA in scope); invalid backend throws. No GPU is exercised in CI.
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 2; 1 0 2; 2 1 1]   # 6 individuals x 3 markers
    G_default = genomic_relationship_matrix(M)
    @test genomic_relationship_matrix(M; backend = :cpu) == G_default          # :cpu byte-identical
    @test genomic_relationship_matrix(M; method = :vanraden2, backend = :cpu) ==
          genomic_relationship_matrix(M; method = :vanraden2)
    @test genomic_relationship_inverse(G_default; ridge = 0.05, backend = :cpu) ==
          genomic_relationship_inverse(G_default; ridge = 0.05)               # :cpu byte-identical
    # :cuda routes to the method-less GPU stub → MethodError until the CUDA extension loads
    @test_throws MethodError genomic_relationship_matrix(M; backend = :cuda)
    @test_throws MethodError genomic_relationship_inverse(G_default; backend = :cuda)
    # invalid backend
    @test_throws ArgumentError genomic_relationship_matrix(M; backend = :bogus)
    @test_throws ArgumentError genomic_relationship_inverse(G_default; backend = :bogus)
end

@testset "Phase 2 weighted genomic relationship (weighted GBLUP)" begin
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 2; 1 0 2; 2 1 1]   # 6 individuals x 3 markers
    G1 = genomic_relationship_matrix(M)                         # unweighted method 1
    m = size(M, 2)

    # equal weights reduce EXACTLY to the unweighted method-1 G
    @test genomic_relationship_matrix(M; weights = ones(m)) ≈ G1
    @test genomic_relationship_matrix(M; weights = fill(3.0, m)) ≈ G1   # scale-invariant

    # a genuine non-uniform weighting: G_w = Z diag(w) Z' / sum(w_j 2 p_j(1-p_j))
    w = [2.0, 0.5, 1.0]
    Gw = genomic_relationship_matrix(M; weights = w)
    cm = HSquared.centered_markers(M)
    scale = sum(w .* 2 .* cm.p .* (1 .- cm.p))
    @test Gw ≈ (cm.W * Diagonal(w) * transpose(cm.W)) ./ scale
    @test issymmetric(Gw)
    @test minimum(eigvals(Symmetric(Gw))) >= -1e-8              # PSD
    @test !isapprox(Gw, G1)                                      # weighting genuinely changes G

    # guards: length, positivity, and method-2 + weights not supported
    @test_throws ArgumentError genomic_relationship_matrix(M; weights = [1.0, 2.0])
    @test_throws ArgumentError genomic_relationship_matrix(M; weights = [1.0, -1.0, 1.0])
    @test_throws ArgumentError genomic_relationship_matrix(M; method = :vanraden2, weights = ones(m))
end

@testset "Phase 2 regularized genomic inverse (Ginv)" begin
    # full-rank symmetric PD matrix: ridge = 0 returns the plain inverse
    Gpd = [2.0 0.5; 0.5 2.0]
    Ginv0 = genomic_relationship_inverse(Gpd; ridge = 0.0)
    @test Ginv0 ≈ [2.0 -0.5; -0.5 2.0] ./ 3.75   # hand inverse, det = 2·2 − 0.5² = 3.75
    @test Ginv0 ≈ transpose(Ginv0)               # symmetric
    @test Gpd * Ginv0 ≈ I(2)                      # defining identity

    # the ridge is added to the diagonal before inversion
    Ginvr = genomic_relationship_inverse(Gpd; ridge = 0.01)
    @test (Gpd + 0.01I) * Ginvr ≈ I(2)
    @test !(Ginvr ≈ Ginv0)                        # ridge changed the result

    # a singular matrix needs the ridge: ridge = 0 throws
    @test_throws ArgumentError genomic_relationship_inverse([1.0 1.0; 1.0 1.0]; ridge = 0.0)

    # round-trip: a rank-deficient marker G (m < n) inverts with the default ridge
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 1]   # 4 individuals x 3 markers
    G = genomic_relationship_matrix(M)
    Gi = genomic_relationship_inverse(G)
    @test (G + 0.01I) * Gi ≈ I(4)
    @test Gi ≈ transpose(Gi)

    # guards
    @test_throws ArgumentError genomic_relationship_inverse([1.0 2.0 3.0; 4 5 6])  # non-square
    @test_throws ArgumentError genomic_relationship_inverse(Gpd; ridge = -1.0)     # negative ridge
end

@testset "Phase 2 GBLUP supplied-variance solve" begin
    # GBLUP = animal model with a genomic relationship inverse in the Ainv slot.
    y = [10.0, 12.0, 11.0]
    X = reshape(ones(3), 3, 1)
    Z = Matrix{Float64}(I, 3, 3)
    G = [1.00 0.25 0.10; 0.25 1.00 0.30; 0.10 0.30 1.00]   # symmetric PD: ridge = 0 ok
    @test isposdef(Symmetric(G))
    Ginv = inv(Symmetric(G))
    sigma_a2 = 2.0; sigma_e2 = 1.0
    res = fit_gblup(y, X, Z, Ginv, sigma_a2, sigma_e2)

    # pinned hand-reproducible values
    @test fixed_effects(res) ≈ [10.944869831546713] atol = 1e-8
    @test breeding_values(res).values ≈
          [-0.5620214395099584, 0.6314446145992807, 0.09596733027054087] atol = 1e-8

    # invariant 1: independent dense MME assembly agrees (assembled here, not via src)
    C = [transpose(X) * X / sigma_e2  transpose(X) * Z / sigma_e2
         transpose(Z) * X / sigma_e2  transpose(Z) * Z / sigma_e2 + Ginv / sigma_a2]
    rhs = [transpose(X) * y / sigma_e2; transpose(Z) * y / sigma_e2]
    sol = C \ rhs
    @test maximum(abs.(sol[1:1] .- fixed_effects(res))) < 1e-10
    @test maximum(abs.(sol[2:end] .- breeding_values(res).values)) < 1e-10

    # invariant 2: with G = A, GBLUP reproduces pedigree BLUP exactly
    Ainv = pedigree_inverse([1, 2, 3], [0, 0, 1], [0, 0, 2])
    ped_ebv = breeding_values(henderson_mme(animal_model_spec(y, X, Z, Ainv), 2.0, 1.0)).values
    A = inv(Symmetric(Matrix(Ainv)))
    gen_ebv = breeding_values(fit_gblup(y, X, Z, inv(Symmetric(A)), 2.0, 1.0)).values
    @test ped_ebv ≈ [-2.0 / 3, 2.0 / 3, 0.0] atol = 1e-8
    @test maximum(abs.(gen_ebv .- ped_ebv)) < 1e-10

    # invariant 3: solution depends only on lambda = sigma_e2/sigma_a2
    @test breeding_values(fit_gblup(y, X, Z, Ginv, 4.0, 2.0)).values ≈
          breeding_values(res).values atol = 1e-10

    # guards / finiteness
    @test isfinite(only(fixed_effects(res)))
    @test all(isfinite, breeding_values(res).values)
    @test_throws ArgumentError fit_gblup(y, X, Z, Ginv, -1.0, 1.0)
end

@testset "Phase 2 SNP-BLUP and GBLUP-SNP-BLUP equivalence" begin
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 2]   # 4 individuals x 3 markers (n > m)
    X = ones(4, 1); y = [10.0, 12.0, 11.0, 9.0]
    sigma_e2 = 1.0; sigma_g2 = 2.0

    cm = centered_markers(M)
    @test cm.p ≈ [0.375, 0.625, 0.625] atol = 1e-12
    @test cm.k ≈ 1.40625 atol = 1e-12
    @test all(abs.(vec(sum(cm.W, dims = 1))) .< 1e-12)             # columns centered
    @test genomic_relationship_matrix(M) ≈ (cm.W * transpose(cm.W)) ./ cm.k

    fit = fit_snp_blup(y, X, M, sigma_g2, sigma_e2)
    @test fit.beta ≈ [10.5] atol = 1e-8
    @test fit.marker_effects ≈
          [0.5020889425308699, -0.5139727044842634, -0.50208894253087] atol = 1e-8
    @test fit.gebv ≈
          [-0.6246402376752391, 1.3837155324482406, 0.37953764738650075, -1.1386129421595024] atol = 1e-8
    @test (X * fit.beta .+ fit.gebv) ≈
          [9.875359762324761, 11.88371553244824, 10.8795376473865, 9.361387057840497] atol = 1e-8
    @test haskey(fit, :marker_effects) && haskey(fit, :gebv)       # relabeled (not breeding_values/EBV)

    # GBLUP<->SNP-BLUP equivalence: route GBLUP through the marginal V (never invert singular G)
    function gblup_via_marginal(Mk, X, y, sg2, se2)
        G = genomic_relationship_matrix(Mk)
        V = sg2 .* G + se2 * I
        beta = (transpose(X) * (V \ X)) \ (transpose(X) * (V \ y))
        u = sg2 .* G * (V \ (y .- X * beta))
        return beta, u
    end
    bg, ug = gblup_via_marginal(M, X, y, sigma_g2, sigma_e2)
    @test maximum(abs.(ug .- fit.gebv)) < 1e-10                    # observed ~5e-17
    @test maximum(abs.(bg .- fit.beta)) < 1e-10

    # second regime: markers > records (n < m)
    M2 = [0.0 1 2 1 0 2; 2 1 0 1 2 0; 1 0 1 2 1 1; 0 2 1 0 2 1]    # 4 x 6
    fit2 = fit_snp_blup(y, X, M2, sigma_g2, sigma_e2)
    bg2, ug2 = gblup_via_marginal(M2, X, y, sigma_g2, sigma_e2)
    @test maximum(abs.(ug2 .- fit2.gebv)) < 1e-10
    @test maximum(abs.(bg2 .- fit2.beta)) < 1e-10

    # guards
    @test_throws ArgumentError fit_snp_blup(y, X, M, -1.0, 1.0)    # sigma_g2 <= 0
    @test_throws ArgumentError centered_markers(fill(2.0, 4, 3))   # monomorphic (k = 0)
end

@testset "Phase 5 fixed-effect single-marker scan" begin
    y = [1.0, 2.0, 4.0, 2.0, 3.0]
    X = ones(5, 1)
    M = [
        0.0 0.0
        1.0 0.0
        2.0 1.0
        0.0 2.0
        1.0 2.0
    ]
    scan = single_marker_scan(y, X, M; marker_ids = ["m1", "m2"])

    @test scan.marker_ids == ["m1", "m2"]
    @test scan.p ≈ [0.4, 0.5] atol = 1e-12
    @test scan.k ≈ 0.98 atol = 1e-12
    @test scan.denominators ≈ [2.8, 4.0] atol = 1e-12
    @test scan.effects ≈ [17 / 14, 0.5] atol = 1e-12
    @test scan.standard_errors ≈ [sqrt(1.3 / 2.8), sqrt(1.3 / 4.0)] atol = 1e-12
    @test scan.z_scores ≈ [(17 / 14) / sqrt(1.3 / 2.8), 0.5 / sqrt(1.3 / 4.0)] atol = 1e-12
    @test scan.chisq ≈ scan.z_scores .^ 2 atol = 1e-12
    @test scan.p_values ≈ [0.07473539790247391, 0.3804550407754143] atol = 1e-6
    @test scan.bonferroni_p_values ≈ [0.14947079580494782, 0.7609100815508286] atol = 1e-6
    @test scan.bh_q_values ≈ [0.14947079580494782, 0.3804550407754143] atol = 1e-6
    @test scan.lod_scores ≈ scan.chisq ./ (2 * log(10)) atol = 1e-12
    scan_table = marker_scan_table(scan)
    @test scan_table.target == :direct_marker_scan
    @test scan_table.marker_ids == scan.marker_ids
    @test scan_table.scan_indices == [1, 2]
    @test scan_table.effects ≈ scan.effects atol = 1e-12
    @test scan_table.abs_effects ≈ abs.(scan.effects) atol = 1e-12
    @test scan_table.standard_errors ≈ scan.standard_errors atol = 1e-12
    @test scan_table.z_scores ≈ scan.z_scores atol = 1e-12
    @test scan_table.chisq ≈ scan.chisq atol = 1e-12
    @test scan_table.p_values ≈ scan.p_values atol = 1e-12
    @test scan_table.bonferroni_p_values ≈ scan.bonferroni_p_values atol = 1e-12
    @test scan_table.bh_q_values ≈ scan.bh_q_values atol = 1e-12
    @test scan_table.lod_scores ≈ scan.lod_scores atol = 1e-12
    @test scan_table.denominators ≈ scan.denominators atol = 1e-12
    @test scan_table.allele_frequencies ≈ scan.p atol = 1e-12
    @test scan_table.allele_variances ≈ 2 .* scan.p .* (1 .- scan.p) atol = 1e-12
    @test scan_table.marker_variances ≈ 2 .* scan.p .* (1 .- scan.p) .* scan.effects .^ 2 atol = 1e-12
    @test scan_table.proportion_variance_explained === nothing
    @test scan_table.total_variance === nothing
    @test scan_table.vanraden_scale ≈ scan.k atol = 1e-12
    scan_table_total = marker_scan_table(scan; total_variance = 2.0)
    @test scan_table_total.total_variance == 2.0
    @test scan_table_total.proportion_variance_explained ≈ scan_table.marker_variances ./ 2 atol = 1e-12
    inflation = marker_genomic_inflation(scan)
    @test inflation.target == :direct_marker_scan
    @test inflation.n_markers == 2
    @test inflation.median_chisq ≈ sum(scan.chisq) / 2 atol = 1e-12
    @test inflation.expected_median ≈ HSquared._CHISQ1_MEDIAN atol = 1e-15
    @test inflation.lambda_gc ≈ inflation.median_chisq / HSquared._CHISQ1_MEDIAN atol = 1e-12
    significance = marker_significance_summary(scan; alpha = 0.1)
    @test significance.target == :direct_marker_scan
    @test significance.marker_count == 2
    @test significance.alpha == 0.1
    @test significance.nominal_p_threshold == 0.1
    @test significance.bonferroni_raw_p_threshold == 0.05
    @test significance.adjusted_p_threshold == 0.1
    @test significance.bh_q_threshold == 0.1
    @test significance.raw_significant == [true, false]
    @test significance.bonferroni_significant == [false, false]
    @test significance.bh_significant == [false, false]
    @test significance.n_raw_significant == 1
    @test significance.n_bonferroni_significant == 0
    @test significance.n_bh_significant == 0
    @test significance.raw_marker_ids == ["m1"]
    @test significance.bonferroni_marker_ids == String[]
    @test significance.bh_marker_ids == String[]
    @test significance.raw_scan_indices == [1]
    @test significance.bonferroni_scan_indices == Int[]
    @test significance.bh_scan_indices == Int[]
    @test significance.min_p_value ≈ minimum(scan.p_values) atol = 1e-12
    @test significance.min_bonferroni_p_value ≈ minimum(scan.bonferroni_p_values) atol = 1e-12
    @test significance.min_bh_q_value ≈ minimum(scan.bh_q_values) atol = 1e-12
    @test significance.max_chisq ≈ maximum(scan.chisq) atol = 1e-12
    @test significance.max_lod_score ≈ maximum(scan.lod_scores) atol = 1e-12
    @test significance.top_marker_id == "m1"
    @test significance.top_scan_index == 1
    @test significance.top_p_value ≈ scan.p_values[1] atol = 1e-12
    @test significance.top_bonferroni_p_value ≈ scan.bonferroni_p_values[1] atol = 1e-12
    @test significance.top_bh_q_value ≈ scan.bh_q_values[1] atol = 1e-12
    @test significance.top_chisq ≈ scan.chisq[1] atol = 1e-12
    @test significance.top_lod_score ≈ scan.lod_scores[1] atol = 1e-12
    summary = marker_effects(scan)
    @test summary.target == :direct_marker_scan
    @test summary.sort_by == :p_value
    @test summary.decreasing == false
    @test summary.top_n == 2
    @test summary.scan_indices == [1, 2]
    @test summary.marker_ids == scan.marker_ids
    @test summary.effects ≈ scan.effects atol = 1e-12
    @test summary.abs_effects ≈ abs.(scan.effects) atol = 1e-12
    @test summary.standard_errors ≈ scan.standard_errors atol = 1e-12
    @test summary.chisq ≈ scan.chisq atol = 1e-12
    @test summary.p_values ≈ scan.p_values atol = 1e-12
    @test summary.bonferroni_p_values ≈ scan.bonferroni_p_values atol = 1e-12
    @test summary.bh_q_values ≈ scan.bh_q_values atol = 1e-12
    @test summary.lod_scores ≈ scan.lod_scores atol = 1e-12
    @test summary.denominators ≈ scan.denominators atol = 1e-12
    top_chisq = marker_effects(scan; sort_by = :chisq, top_n = 1)
    @test top_chisq.sort_by == :chisq
    @test top_chisq.decreasing == true
    @test top_chisq.top_n == 1
    @test top_chisq.marker_ids == ["m1"]
    @test top_chisq.scan_indices == [1]
    expected_marker_variances = 2 .* scan.p .* (1 .- scan.p) .* scan.effects .^ 2
    variance_summary = marker_variance_explained(scan)
    variance_order = sortperm(collect(1:2); by = i -> (-expected_marker_variances[i], i))
    @test variance_summary.target == :direct_marker_scan
    @test variance_summary.sort_by == :marker_variance
    @test variance_summary.decreasing == true
    @test variance_summary.top_n == 2
    @test variance_summary.marker_ids == scan.marker_ids[variance_order]
    @test variance_summary.effects ≈ scan.effects[variance_order] atol = 1e-12
    @test variance_summary.allele_frequencies ≈ scan.p[variance_order] atol = 1e-12
    @test variance_summary.allele_variances ≈ (2 .* scan.p .* (1 .- scan.p))[variance_order] atol = 1e-12
    @test variance_summary.marker_variances ≈ expected_marker_variances[variance_order] atol = 1e-12
    @test variance_summary.proportion_variance_explained === nothing
    @test variance_summary.p_values ≈ scan.p_values[variance_order] atol = 1e-12
    @test variance_summary.scan_indices == variance_order
    top_pve = marker_variance_explained(
        scan;
        total_variance = 2.0,
        sort_by = :proportion_variance_explained,
        top_n = 1,
    )
    @test top_pve.sort_by == :proportion_variance_explained
    @test top_pve.total_variance == 2.0
    @test top_pve.marker_ids == ["m1"]
    @test top_pve.proportion_variance_explained ≈ [expected_marker_variances[1] / 2] atol = 1e-12
    pvalue_variance = marker_variance_explained(scan; sort_by = :p_value)
    @test pvalue_variance.sort_by == :p_value
    @test pvalue_variance.decreasing == false
    @test pvalue_variance.marker_ids == scan.marker_ids
    @test HSquared._standard_normal_two_sided_pvalue(0.0) ≈ 1.0 atol = 1e-12
    @test HSquared._standard_normal_two_sided_pvalue(1.96) ≈ 0.04999579029644087 atol = 1e-6
    @test all(0 .<= scan.p_values .<= 1)
    @test all(0 .<= scan.bonferroni_p_values .<= 1)
    @test all(0 .<= scan.bh_q_values .<= 1)
    @test all(scan.lod_scores .>= 0)
    @test HSquared._bonferroni_adjust([0.04, 0.01, 0.20, 0.03]) ≈
          [0.16, 0.04, 0.80, 0.12] atol = 1e-12
    @test HSquared._benjamini_hochberg_adjust([0.04, 0.01, 0.20, 0.03]) ≈
          [0.05333333333333334, 0.04, 0.20, 0.05333333333333334] atol = 1e-12

    # With a nontrivial fixed-effect design, the scan equals independent
    # residualization of y and each marker against X.
    X2 = [ones(5) [0.0, 1.0, 0.0, 1.0, 0.0]]
    scan2 = single_marker_scan(y, X2, M; sigma_e2 = 2.0)
    cm = centered_markers(M)
    XtX = Symmetric(transpose(X2) * X2)
    y_resid = y - X2 * (XtX \ (transpose(X2) * y))
    for j in axes(M, 2)
        w = cm.W[:, j]
        w_resid = w - X2 * (XtX \ (transpose(X2) * w))
        denom = dot(w_resid, w_resid)
        effect = dot(w_resid, y_resid) / denom
        @test scan2.denominators[j] ≈ denom atol = 1e-12
        @test scan2.effects[j] ≈ effect atol = 1e-12
        @test scan2.standard_errors[j] ≈ sqrt(2.0 / denom) atol = 1e-12
        @test scan2.p_values[j] ≈ HSquared._standard_normal_two_sided_pvalue(scan2.z_scores[j]) atol = 1e-12
    end
    @test scan2.bonferroni_p_values ≈ HSquared._bonferroni_adjust(scan2.p_values) atol = 1e-12
    @test scan2.bh_q_values ≈ HSquared._benjamini_hochberg_adjust(scan2.p_values) atol = 1e-12
    @test scan2.lod_scores ≈ scan2.chisq ./ (2 * log(10)) atol = 1e-12

    zeroZ = zeros(5, 1)
    fixed_reduction = mixed_model_marker_scan(
        y,
        X,
        zeroZ,
        Matrix{Float64}(I, 1, 1),
        M,
        2.0,
        1.3;
        marker_ids = ["m1", "m2"],
    )
    @test fixed_reduction.target == :mixed_model_marker_scan
    @test fixed_reduction.variance_components == (sigma_a2 = 2.0, sigma_e2 = 1.3)
    @test fixed_reduction.marker_ids == scan.marker_ids
    @test fixed_reduction.effects ≈ scan.effects atol = 1e-12
    @test fixed_reduction.standard_errors ≈ scan.standard_errors atol = 1e-12
    @test fixed_reduction.p_values ≈ scan.p_values atol = 1e-12
    @test fixed_reduction.bh_q_values ≈ scan.bh_q_values atol = 1e-12
    @test fixed_reduction.lod_scores ≈ scan.lod_scores atol = 1e-12

    ids = [1, 2, 3, 4, 5]
    Ainv_mixed = pedigree_inverse(ids, [0, 0, 1, 1, 3], [0, 0, 2, 2, 4])
    Z_mixed = Matrix{Float64}(I, 5, 5)
    mixed = mixed_model_marker_scan(
        y,
        X2,
        Z_mixed,
        Ainv_mixed,
        M,
        0.7,
        1.2;
        marker_ids = ["m1", "m2"],
    )
    @test mixed.marker_ids == ["m1", "m2"]
    @test mixed.p ≈ scan.p atol = 1e-12
    @test mixed.k ≈ scan.k atol = 1e-12
    @test mixed.variance_components == (sigma_a2 = 0.7, sigma_e2 = 1.2)

    A_mixed = inv(Symmetric(Matrix(Ainv_mixed)))
    V_mixed = Symmetric(0.7 * Z_mixed * A_mixed * transpose(Z_mixed) + 1.2 * Matrix{Float64}(I, 5, 5))
    cholV = cholesky(V_mixed)
    Vinv_X = cholV \ X2
    Vinv_y = cholV \ y
    XtVinvX = Symmetric(transpose(X2) * Vinv_X)
    cholXtVinvX = cholesky(XtVinvX)
    Py = Vinv_y - Vinv_X * (cholXtVinvX \ (transpose(X2) * Vinv_y))
    for j in axes(M, 2)
        w = cm.W[:, j]
        Vinv_w = cholV \ w
        Pw = Vinv_w - Vinv_X * (cholXtVinvX \ (transpose(X2) * Vinv_w))
        denom = dot(w, Pw)
        effect = dot(w, Py) / denom
        @test mixed.denominators[j] ≈ denom atol = 1e-12
        @test mixed.effects[j] ≈ effect atol = 1e-12
        @test mixed.standard_errors[j] ≈ sqrt(inv(denom)) atol = 1e-12
        @test mixed.p_values[j] ≈ HSquared._standard_normal_two_sided_pvalue(mixed.z_scores[j]) atol = 1e-12
    end
    @test mixed.chisq ≈ mixed.z_scores .^ 2 atol = 1e-12
    @test mixed.bonferroni_p_values ≈ HSquared._bonferroni_adjust(mixed.p_values) atol = 1e-12
    @test mixed.bh_q_values ≈ HSquared._benjamini_hochberg_adjust(mixed.p_values) atol = 1e-12
    @test mixed.lod_scores ≈ mixed.chisq ./ (2 * log(10)) atol = 1e-12
    @test marker_manhattan_data(mixed).marker_ids == mixed.marker_ids
    @test marker_qq_data(mixed).marker_ids == mixed.marker_ids
    mixed_inflation = marker_genomic_inflation(mixed)
    @test mixed_inflation.target == :mixed_model_marker_scan
    @test mixed_inflation.median_chisq ≈ sum(mixed.chisq) / 2 atol = 1e-12
    @test marker_significance_summary(mixed).target == :mixed_model_marker_scan
    mixed_summary = marker_effects(mixed; sort_by = :lod_score)
    @test mixed_summary.target == :mixed_model_marker_scan
    @test mixed_summary.sort_by == :lod_score
    @test mixed_summary.decreasing == true
    @test mixed_summary.marker_ids == mixed.marker_ids[sortperm(collect(1:2); by = i -> (-mixed.lod_scores[i], i))]
    mixed_variance = marker_variance_explained(mixed; total_variance = 3.0)
    @test mixed_variance.target == :mixed_model_marker_scan
    @test mixed_variance.total_variance == 3.0
    @test mixed_variance.proportion_variance_explained !== nothing
    mixed_table = marker_scan_table(mixed; total_variance = 3.0)
    @test mixed_table.target == :mixed_model_marker_scan
    @test mixed_table.marker_ids == mixed.marker_ids
    @test mixed_table.variance_components == mixed.variance_components
    @test mixed_table.proportion_variance_explained ≈ mixed_table.marker_variances ./ 3 atol = 1e-12

    Ainv_loco1 = Matrix(Ainv_mixed)
    Ainv_loco2 = 1.4 .* Matrix(Ainv_mixed)
    loco = loco_mixed_model_marker_scan(
        y,
        X2,
        Z_mixed,
        Dict("chr1" => Ainv_loco1, "chr2" => Ainv_loco2),
        ["chr1", "chr2"],
        M,
        0.7,
        1.2;
        marker_ids = ["m1", "m2"],
    )
    @test loco.target == :loco_mixed_model_marker_scan
    @test loco.marker_ids == ["m1", "m2"]
    @test loco.marker_groups == ["chr1", "chr2"]
    @test loco.relationship_groups == ["chr1", "chr2"]
    @test loco.variance_components == (sigma_a2 = 0.7, sigma_e2 = 1.2)
    ref_chr1 = mixed_model_marker_scan(
        y,
        X2,
        Z_mixed,
        Ainv_loco1,
        M[:, 1:1],
        0.7,
        1.2;
        marker_ids = ["m1"],
    )
    ref_chr2 = mixed_model_marker_scan(
        y,
        X2,
        Z_mixed,
        Ainv_loco2,
        M[:, 2:2],
        0.7,
        1.2;
        marker_ids = ["m2"],
    )
    @test loco.effects ≈ [only(ref_chr1.effects), only(ref_chr2.effects)] atol = 1e-12
    @test loco.standard_errors ≈ [only(ref_chr1.standard_errors), only(ref_chr2.standard_errors)] atol = 1e-12
    @test loco.denominators ≈ [only(ref_chr1.denominators), only(ref_chr2.denominators)] atol = 1e-12
    @test loco.p_values ≈ [only(ref_chr1.p_values), only(ref_chr2.p_values)] atol = 1e-12
    @test loco.bonferroni_p_values ≈ HSquared._bonferroni_adjust(loco.p_values) atol = 1e-12
    @test loco.bh_q_values ≈ HSquared._benjamini_hochberg_adjust(loco.p_values) atol = 1e-12
    @test loco.lod_scores ≈ loco.chisq ./ (2 * log(10)) atol = 1e-12
    @test marker_manhattan_data(loco).marker_ids == loco.marker_ids
    @test marker_qq_data(loco).marker_ids == loco.marker_ids
    loco_inflation = marker_genomic_inflation(loco)
    @test loco_inflation.target == :loco_mixed_model_marker_scan
    @test loco_inflation.median_chisq ≈ sum(loco.chisq) / 2 atol = 1e-12
    @test marker_significance_summary(loco).target == :loco_mixed_model_marker_scan
    loco_summary = marker_effects(loco; top_n = 1)
    @test loco_summary.target == :loco_mixed_model_marker_scan
    @test length(loco_summary.marker_ids) == 1
    loco_variance = marker_variance_explained(loco; top_n = 1)
    @test loco_variance.target == :loco_mixed_model_marker_scan
    @test length(loco_variance.marker_ids) == 1
    loco_table = marker_scan_table(loco)
    @test loco_table.target == :loco_mixed_model_marker_scan
    @test loco_table.marker_groups == ["chr1", "chr2"]
    @test loco_table.marker_ids == loco.marker_ids

    loco_precisions = loco_relationship_precisions(M, ["chr1", "chr2"]; ridge = 0.2)
    @test sort(collect(keys(loco_precisions))) == ["chr1", "chr2"]
    @test loco_precisions["chr1"] ≈ genomic_relationship_inverse(
        genomic_relationship_matrix(M[:, 2:2]);
        ridge = 0.2,
    ) atol = 1e-12
    @test loco_precisions["chr2"] ≈ genomic_relationship_inverse(
        genomic_relationship_matrix(M[:, 1:1]);
        ridge = 0.2,
    ) atol = 1e-12
    loco_precisions_p = loco_relationship_precisions(
        M,
        ["chr1", "chr2"];
        allele_frequencies = [0.25, 0.45],
        ridge = 0.2,
    )
    @test loco_precisions_p["chr1"] ≈ genomic_relationship_inverse(
        genomic_relationship_matrix(M[:, 2:2]; allele_frequencies = [0.45]);
        ridge = 0.2,
    ) atol = 1e-12
    @test loco_precisions_p["chr2"] ≈ genomic_relationship_inverse(
        genomic_relationship_matrix(M[:, 1:1]; allele_frequencies = [0.25]);
        ridge = 0.2,
    ) atol = 1e-12
    loco_constructed = loco_mixed_model_marker_scan(
        y,
        X2,
        Z_mixed,
        loco_precisions,
        ["chr1", "chr2"],
        M,
        0.7,
        1.2;
        marker_ids = ["m1", "m2"],
    )
    ref_constructed_chr1 = mixed_model_marker_scan(
        y,
        X2,
        Z_mixed,
        loco_precisions["chr1"],
        M[:, 1:1],
        0.7,
        1.2;
        marker_ids = ["m1"],
    )
    ref_constructed_chr2 = mixed_model_marker_scan(
        y,
        X2,
        Z_mixed,
        loco_precisions["chr2"],
        M[:, 2:2],
        0.7,
        1.2;
        marker_ids = ["m2"],
    )
    @test loco_constructed.effects ≈ [only(ref_constructed_chr1.effects), only(ref_constructed_chr2.effects)] atol = 1e-12
    @test loco_constructed.standard_errors ≈
          [only(ref_constructed_chr1.standard_errors), only(ref_constructed_chr2.standard_errors)] atol = 1e-12
    @test loco_constructed.p_values ≈ [only(ref_constructed_chr1.p_values), only(ref_constructed_chr2.p_values)] atol = 1e-12

    manhattan = marker_manhattan_data(scan)
    @test manhattan.marker_ids == ["m1", "m2"]
    @test manhattan.chromosomes == ["1", "1"]
    @test manhattan.positions == [1.0, 2.0]
    @test manhattan.plot_positions == [1.0, 2.0]
    @test manhattan.p_values ≈ scan.p_values atol = 1e-12
    @test manhattan.neglog10_p_values ≈ .-log10.(scan.p_values) atol = 1e-12
    @test manhattan.order == [1, 2]

    custom_scan = (
        marker_ids = ["a", "b", "c"],
        p_values = [0.01, 0.0, 1.0],
    )
    custom_manhattan = marker_manhattan_data(
        custom_scan;
        chromosomes = ["2", "1", "2"],
        positions = [5, 2, 1],
        p_floor = 1e-12,
        chromosome_gap = 2,
    )
    @test custom_manhattan.order == [3, 1, 2]
    @test custom_manhattan.chromosomes == ["2", "1", "2"]
    @test custom_manhattan.positions == [5.0, 2.0, 1.0]
    @test custom_manhattan.plot_positions == [5.0, 9.0, 1.0]
    @test custom_manhattan.neglog10_p_values ≈ [2.0, 12.0, -0.0] atol = 1e-12
    @test custom_manhattan.p_floor == 1e-12

    marker_map_data = HSData(
        (id = ["a"], y = [1.0]);
        markers = (marker = ["m2", "m1"], chr = ["1", "2"], pos = [1, 5]),
    )
    map_manhattan = marker_manhattan_data(scan, marker_map_data.marker_spec)
    @test map_manhattan.marker_ids == ["m1", "m2"]
    @test map_manhattan.chromosomes == ["2", "1"]
    @test map_manhattan.positions == [5.0, 1.0]
    @test map_manhattan.plot_positions == [7.0, 1.0]
    @test map_manhattan.order == [2, 1]
    @test marker_manhattan_data(scan, marker_map_data).plot_positions == map_manhattan.plot_positions
    map_summary = marker_effects(scan, marker_map_data)
    @test map_summary.marker_ids == ["m1", "m2"]
    @test map_summary.chromosomes == ["2", "1"]
    @test map_summary.positions == [5.0, 1.0]
    @test map_summary.scan_indices == [1, 2]
    map_variance = marker_variance_explained(scan, marker_map_data)
    @test map_variance.marker_ids == ["m1", "m2"]
    @test map_variance.chromosomes == ["2", "1"]
    @test map_variance.positions == [5.0, 1.0]
    @test map_variance.scan_indices == [1, 2]
    map_table = marker_scan_table(scan, marker_map_data)
    @test map_table.marker_ids == ["m1", "m2"]
    @test map_table.chromosomes == ["2", "1"]
    @test map_table.positions == [5.0, 1.0]
    @test map_table.scan_indices == [1, 2]
    gwas = gwas_table(scan; trait = :height, total_variance = 2.0)
    @test gwas.analysis == :gwas
    @test gwas.trait == "height"
    @test gwas.marker_ids == scan.marker_ids
    @test gwas.target == :direct_marker_scan
    @test gwas.proportion_variance_explained ≈ scan_table.marker_variances ./ 2 atol = 1e-12
    map_gwas = gwas_table(scan, marker_map_data; trait = "height")
    @test map_gwas.analysis == :gwas
    @test map_gwas.trait == "height"
    @test map_gwas.chromosomes == ["2", "1"]
    @test map_gwas.positions == [5.0, 1.0]
    qtl = qtl_table(mixed; trait = "yield")
    @test qtl.analysis == :qtl
    @test qtl.trait == "yield"
    @test qtl.target == :mixed_model_marker_scan
    @test qtl.marker_ids == mixed.marker_ids
    @test qtl.lod_scores ≈ mixed.lod_scores atol = 1e-12
    eqtl = eqtl_table(loco; feature = "geneA")
    @test eqtl.analysis == :eqtl
    @test eqtl.feature == "geneA"
    @test eqtl.target == :loco_mixed_model_marker_scan
    @test eqtl.marker_groups == ["chr1", "chr2"]
    map_eqtl = eqtl_table(scan, marker_map_data.marker_spec; feature = :transcript_1)
    @test map_eqtl.analysis == :eqtl
    @test map_eqtl.feature == "transcript_1"
    @test map_eqtl.chromosomes == ["2", "1"]
    map_region = marker_region_data(
        scan,
        marker_map_data;
        chromosome = "2",
        start = 4,
        stop = 4,
        flank = 1,
        total_variance = 2.0,
    )
    @test map_region.marker_ids == ["m1"]
    @test map_region.chromosomes == ["2"]
    @test map_region.positions == [5.0]
    @test map_region.plot_positions == [5.0]
    @test map_region.scan_indices == [1]
    @test map_region.effects ≈ [scan.effects[1]] atol = 1e-12
    @test map_region.p_values ≈ [scan.p_values[1]] atol = 1e-12
    @test map_region.marker_variances ≈ [map_table.marker_variances[1]] atol = 1e-12
    @test map_region.proportion_variance_explained ≈ [map_table.marker_variances[1] / 2] atol = 1e-12
    @test map_region.total_variance == 2.0
    @test map_region.chromosome == "2"
    @test map_region.requested_start == 4.0
    @test map_region.requested_stop == 4.0
    @test map_region.flank == 1.0
    @test map_region.window_start == 3.0
    @test map_region.window_stop == 5.0
    @test map_region.neglog10_p_values ≈ .-log10.([scan.p_values[1]]) atol = 1e-12
    @test map_region.target == :direct_marker_scan
    @test marker_region_data(scan, marker_map_data.marker_spec; chromosome = :1).marker_ids == ["m2"]
    qq = marker_qq_data(scan)
    @test qq.marker_ids == ["m1", "m2"]
    @test qq.p_values ≈ scan.p_values atol = 1e-12
    @test qq.order == [1, 2]
    @test qq.sorted_marker_ids == ["m1", "m2"]
    @test qq.sorted_p_values ≈ scan.p_values atol = 1e-12
    @test qq.expected_p_values ≈ [1 / 3, 2 / 3] atol = 1e-12
    @test qq.observed_neglog10_p_values ≈ .-log10.(scan.p_values) atol = 1e-12
    @test qq.expected_neglog10_p_values ≈ .-log10.([1 / 3, 2 / 3]) atol = 1e-12

    custom_qq = marker_qq_data(custom_scan; p_floor = 1e-12)
    @test custom_qq.order == [2, 1, 3]
    @test custom_qq.sorted_marker_ids == ["b", "a", "c"]
    @test custom_qq.sorted_p_values == [0.0, 0.01, 1.0]
    @test custom_qq.expected_p_values ≈ [0.25, 0.5, 0.75] atol = 1e-12
    @test custom_qq.observed_neglog10_p_values ≈ [12.0, 2.0, -0.0] atol = 1e-12
    @test custom_qq.expected_neglog10_p_values ≈ .-log10.([0.25, 0.5, 0.75]) atol = 1e-12
    @test custom_qq.p_floor == 1e-12
    custom_inflation = marker_genomic_inflation((chisq = [9.0, 1.0, 4.0], target = :custom); expected_median = 1.0)
    @test custom_inflation.target == :custom
    @test custom_inflation.n_markers == 3
    @test custom_inflation.median_chisq == 4.0
    @test custom_inflation.lambda_gc == 4.0
    custom_effects_summary = marker_effects((
        marker_ids = ["a", "b", "c"],
        effects = [-3.0, 2.0, 0.5],
        standard_errors = [1.0, 1.0, 0.5],
        z_scores = [-3.0, 2.0, 1.0],
        chisq = [9.0, 4.0, 1.0],
        p_values = [0.01, 0.02, 0.5],
        bonferroni_p_values = [0.03, 0.06, 1.0],
        bh_q_values = [0.03, 0.03, 0.5],
        lod_scores = [9.0, 4.0, 1.0] ./ (2 * log(10)),
        denominators = [2.0, 3.0, 4.0],
        target = :custom,
    ); sort_by = :abs_effect, top_n = 2)
    @test custom_effects_summary.target == :custom
    @test custom_effects_summary.sort_by == :abs_effect
    @test custom_effects_summary.marker_ids == ["a", "b"]
    @test custom_effects_summary.abs_effects == [3.0, 2.0]
    @test custom_effects_summary.scan_indices == [1, 2]
    bh_summary = marker_effects(custom_effects_summary; sort_by = :bh_q_value, decreasing = true)
    @test bh_summary.sort_by == :bh_q_value
    @test bh_summary.decreasing == true
    @test bh_summary.marker_ids == ["a", "b"]
    custom_variance_summary = marker_variance_explained((
        marker_ids = ["a", "b", "c"],
        effects = [-3.0, 2.0, 0.5],
        p = [0.5, 0.25, 0.0],
        p_values = [0.01, 0.02, 0.5],
        target = :custom,
    ); total_variance = 10.0, sort_by = :abs_effect, top_n = 2)
    @test custom_variance_summary.target == :custom
    @test custom_variance_summary.sort_by == :abs_effect
    @test custom_variance_summary.marker_ids == ["a", "b"]
    @test custom_variance_summary.marker_variances ≈ [4.5, 1.5] atol = 1e-12
    @test custom_variance_summary.proportion_variance_explained ≈ [0.45, 0.15] atol = 1e-12
    custom_full_scan = (
        marker_ids = ["a", "b", "c"],
        effects = [-3.0, 2.0, 0.5],
        standard_errors = [1.0, 1.0, 0.5],
        z_scores = [-3.0, 2.0, 1.0],
        chisq = [9.0, 4.0, 1.0],
        p_values = [0.01, 0.02, 0.5],
        bonferroni_p_values = [0.03, 0.06, 1.0],
        bh_q_values = [0.03, 0.03, 0.5],
        lod_scores = [9.0, 4.0, 1.0] ./ (2 * log(10)),
        denominators = [2.0, 3.0, 4.0],
        p = [0.5, 0.25, 0.0],
        target = :custom,
    )
    custom_table = marker_scan_table(custom_full_scan; total_variance = 10.0)
    @test custom_table.marker_ids == ["a", "b", "c"]
    @test custom_table.scan_indices == [1, 2, 3]
    @test custom_table.marker_variances ≈ [4.5, 1.5, 0.0] atol = 1e-12
    @test custom_table.proportion_variance_explained ≈ [0.45, 0.15, 0.0] atol = 1e-12
    custom_significance = marker_significance_summary(custom_full_scan; alpha = 0.05)
    @test custom_significance.target == :custom
    @test custom_significance.marker_count == 3
    @test custom_significance.bonferroni_raw_p_threshold ≈ 0.05 / 3 atol = 1e-12
    @test custom_significance.raw_significant == [true, true, false]
    @test custom_significance.bonferroni_significant == [true, false, false]
    @test custom_significance.bh_significant == [true, true, false]
    @test custom_significance.n_raw_significant == 2
    @test custom_significance.n_bonferroni_significant == 1
    @test custom_significance.n_bh_significant == 2
    @test custom_significance.raw_marker_ids == ["a", "b"]
    @test custom_significance.bonferroni_marker_ids == ["a"]
    @test custom_significance.bh_marker_ids == ["a", "b"]
    @test custom_significance.raw_scan_indices == [1, 2]
    @test custom_significance.bonferroni_scan_indices == [1]
    @test custom_significance.bh_scan_indices == [1, 2]
    @test custom_significance.top_marker_id == "a"
    @test custom_significance.top_scan_index == 1
    @test custom_significance.max_chisq == 9.0
    @test custom_significance.max_lod_score ≈ 9.0 / (2 * log(10)) atol = 1e-12
    custom_region = marker_region_data(
        custom_full_scan;
        chromosomes = ["2", "1", "2"],
        positions = [5, 2, 1],
        chromosome = "2",
        start = 0.5,
        stop = 5,
        p_floor = 1e-12,
    )
    @test custom_region.marker_ids == ["c", "a"]
    @test custom_region.positions == [1.0, 5.0]
    @test custom_region.scan_indices == [3, 1]
    @test custom_region.neglog10_p_values ≈ .-log10.([0.5, 0.01]) atol = 1e-12
    @test custom_region.window_start == 0.5
    @test custom_region.window_stop == 5.0

    default_ids = single_marker_scan(y, X, M).marker_ids
    @test default_ids == ["marker_1", "marker_2"]
    @test_throws ArgumentError single_marker_scan(y, X, M; sigma_e2 = 0.0)
    @test_throws ArgumentError single_marker_scan(y, X, M; marker_ids = ["m1"])
    @test_throws ArgumentError HSquared._standard_normal_two_sided_pvalue(NaN)
    @test_throws ArgumentError HSquared._bonferroni_adjust(Float64[])
    @test_throws ArgumentError HSquared._bonferroni_adjust([-0.01, 0.5])
    @test_throws ArgumentError HSquared._bonferroni_adjust([0.5, 1.01])
    @test_throws ArgumentError HSquared._benjamini_hochberg_adjust([0.5, NaN])
    @test_throws ArgumentError marker_manhattan_data((p_values = [0.5],))
    @test_throws ArgumentError marker_manhattan_data((marker_ids = ["m1"],))
    @test_throws ArgumentError marker_manhattan_data((marker_ids = ["m1"], p_values = [0.5, 0.6]))
    @test_throws ArgumentError marker_manhattan_data(scan; chromosomes = ["1"])
    @test_throws ArgumentError marker_manhattan_data(scan; positions = [1.0])
    @test_throws ArgumentError marker_manhattan_data(scan; positions = [1.0, -1.0])
    @test_throws ArgumentError marker_manhattan_data(scan; p_floor = 0.0)
    @test_throws ArgumentError marker_manhattan_data(scan; chromosome_gap = -1.0)
    @test_throws ArgumentError marker_qq_data((p_values = [0.5],))
    @test_throws ArgumentError marker_qq_data((marker_ids = ["m1"],))
    @test_throws ArgumentError marker_qq_data((marker_ids = ["m1"], p_values = [0.5, 0.6]))
    @test_throws ArgumentError marker_qq_data(scan; p_floor = 0.0)
    @test_throws ArgumentError marker_genomic_inflation((p_values = [0.5],))
    @test_throws ArgumentError marker_genomic_inflation((chisq = Float64[],))
    @test_throws ArgumentError marker_genomic_inflation((chisq = [0.5, -0.1],))
    @test_throws ArgumentError marker_genomic_inflation((chisq = [0.5, NaN],))
    @test_throws ArgumentError marker_genomic_inflation(scan; expected_median = 0.0)
    @test_throws ArgumentError marker_significance_summary((p_values = [0.5],))
    @test_throws ArgumentError marker_significance_summary((marker_ids = ["m1"], p_values = [0.5]))
    @test_throws ArgumentError marker_significance_summary(merge(scan, (bonferroni_p_values = [0.5],)))
    @test_throws ArgumentError marker_significance_summary(merge(scan, (bh_q_values = [0.5, NaN],)))
    @test_throws ArgumentError marker_significance_summary(merge(scan, (chisq = [1.0, -0.1],)))
    @test_throws ArgumentError marker_significance_summary(merge(scan, (lod_scores = [0.1],)))
    @test_throws ArgumentError marker_significance_summary(scan; alpha = 0.0)
    @test_throws ArgumentError marker_significance_summary(scan; alpha = 1.1)
    @test_throws ArgumentError marker_significance_summary(scan; alpha = NaN)
    @test_throws ArgumentError marker_significance_summary(scan; alpha = "not numeric")
    @test_throws ArgumentError marker_effects((marker_ids = ["m1"], p_values = [0.5]))
    @test_throws ArgumentError marker_effects(merge(scan, (effects = [1.0],)))
    @test_throws ArgumentError marker_effects(merge(scan, (effects = [NaN, 1.0],)))
    @test_throws ArgumentError marker_effects(merge(scan, (standard_errors = [0.0, 1.0],)))
    @test_throws ArgumentError marker_effects(merge(scan, (chisq = [1.0, -0.1],)))
    @test_throws ArgumentError marker_effects(scan; sort_by = :unsupported)
    @test_throws ArgumentError marker_effects(scan; top_n = 0)
    @test_throws ArgumentError marker_effects(scan; top_n = 3)
    @test_throws ArgumentError marker_effects(scan; top_n = 1.5)
    @test_throws ArgumentError marker_effects(scan, HSData((id = ["a"], y = [1.0])))
    @test_throws ArgumentError marker_variance_explained((marker_ids = ["m1"], effects = [1.0]))
    @test_throws ArgumentError marker_variance_explained(merge(scan, (effects = [1.0],)))
    @test_throws ArgumentError marker_variance_explained(merge(scan, (effects = [NaN, 1.0],)))
    @test_throws ArgumentError marker_variance_explained(merge(scan, (p = [0.5],)))
    @test_throws ArgumentError marker_variance_explained(merge(scan, (p = [-0.1, 0.5],)))
    @test_throws ArgumentError marker_variance_explained(merge(scan, (p = [NaN, 0.5],)))
    @test_throws ArgumentError marker_variance_explained(scan; total_variance = 0.0)
    @test_throws ArgumentError marker_variance_explained(scan; sort_by = :unsupported)
    @test_throws ArgumentError marker_variance_explained(scan; sort_by = :proportion)
    @test_throws ArgumentError marker_variance_explained(scan; top_n = 0)
    @test_throws ArgumentError marker_variance_explained(scan; top_n = 3)
    @test_throws ArgumentError marker_variance_explained(scan; top_n = 1.5)
    @test_throws ArgumentError marker_variance_explained(
        (marker_ids = ["m1"], effects = [1.0], p = [0.5]);
        sort_by = :p_value,
    )
    @test_throws ArgumentError marker_variance_explained(scan, HSData((id = ["a"], y = [1.0])))
    @test_throws ArgumentError marker_scan_table((marker_ids = ["m1"], p_values = [0.5]))
    @test_throws ArgumentError marker_scan_table(merge(scan, (effects = [1.0],)))
    @test_throws ArgumentError marker_scan_table(merge(scan, (standard_errors = [0.0, 1.0],)))
    @test_throws ArgumentError marker_scan_table(merge(scan, (chisq = [1.0, -0.1],)))
    @test_throws ArgumentError marker_scan_table(merge(scan, (p = [-0.1, 0.5],)))
    @test_throws ArgumentError marker_scan_table(merge(scan, (k = missing,)))
    @test_throws ArgumentError marker_scan_table(merge(scan, (marker_groups = ["chr1"],)))
    @test_throws ArgumentError marker_scan_table(scan; total_variance = 0.0)
    @test_throws ArgumentError marker_scan_table(scan; total_variance = "not numeric")
    @test_throws ArgumentError marker_scan_table(scan, HSData((id = ["a"], y = [1.0])))
    @test_throws ArgumentError gwas_table(scan; trait = "")
    @test_throws ArgumentError qtl_table(scan; trait = " ")
    @test_throws ArgumentError eqtl_table(scan; feature = "")
    @test_throws ArgumentError gwas_table((marker_ids = ["m1"], p_values = [0.5]))
    @test_throws ArgumentError gwas_table(scan, HSData((id = ["a"], y = [1.0])))
    @test_throws ArgumentError qtl_table(scan, HSData((id = ["a"], y = [1.0])))
    @test_throws ArgumentError eqtl_table(scan, HSData((id = ["a"], y = [1.0])))
    @test_throws ArgumentError marker_region_data(scan; chromosome = "1")
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1"], positions = [1.0], chromosome = "1")
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", "1"], positions = [1.0], chromosome = "1")
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", ""], positions = [1.0, 2.0], chromosome = "1")
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", "1"], positions = [1.0, -2.0], chromosome = "1")
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", "1"], positions = [1.0, 2.0], chromosome = "")
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", "1"], positions = [1.0, 2.0], chromosome = "1", start = -1.0)
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", "1"], positions = [1.0, 2.0], chromosome = "1", start = 2.0, stop = 1.0)
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", "1"], positions = [1.0, 2.0], chromosome = "1", flank = -1.0)
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", "1"], positions = [1.0, 2.0], chromosome = "1", p_floor = 0.0)
    @test_throws ArgumentError marker_region_data(scan; chromosomes = ["1", "1"], positions = [1.0, 2.0], chromosome = "2")
    @test_throws ArgumentError marker_region_data(scan, HSData((id = ["a"], y = [1.0])); chromosome = "1")
    @test_throws ArgumentError mixed_model_marker_scan(y, X, Z_mixed, Ainv_mixed, M, -1.0, 1.0)
    @test_throws ArgumentError mixed_model_marker_scan(y, X, Z_mixed, Ainv_mixed, M, 1.0, 0.0)
    @test_throws ArgumentError mixed_model_marker_scan(y, X, Z_mixed[1:4, :], Ainv_mixed, M, 1.0, 1.0)
    @test_throws ArgumentError mixed_model_marker_scan(y, X, Z_mixed, Matrix{Float64}(I, 4, 4), M, 1.0, 1.0)
    @test_throws ArgumentError mixed_model_marker_scan(y, [ones(5) ones(5)], Z_mixed, Ainv_mixed, M, 1.0, 1.0)
    @test_throws ArgumentError loco_mixed_model_marker_scan(
        y,
        X,
        Z_mixed,
        Dict("chr1" => Ainv_loco1),
        ["chr1", "chr2"],
        M,
        1.0,
        1.0,
    )
    @test_throws ArgumentError loco_mixed_model_marker_scan(
        y,
        X,
        Z_mixed,
        Dict("chr1" => Ainv_loco1, "chr2" => Ainv_loco2),
        ["chr1"],
        M,
        1.0,
        1.0,
    )
    @test_throws ArgumentError loco_mixed_model_marker_scan(
        y,
        X,
        Z_mixed,
        Dict("chr1" => Ainv_loco1, "chr2" => Matrix{Float64}(I, 4, 4)),
        ["chr1", "chr2"],
        M,
        1.0,
        1.0,
    )
    @test_throws ArgumentError loco_mixed_model_marker_scan(
        y,
        X,
        Z_mixed,
        Dict{String,Matrix{Float64}}(),
        ["chr1", "chr2"],
        M,
        1.0,
        1.0,
    )
    @test_throws ArgumentError marker_manhattan_data(scan, HSData((id = ["a"], y = [1.0])))
    @test_throws ArgumentError marker_manhattan_data(
        (marker_ids = ["m1", "m1"], p_values = [0.1, 0.2]),
        marker_map_data.marker_spec,
    )
    @test_throws ArgumentError marker_manhattan_data(
        scan,
        HSData((id = ["a"], y = [1.0]); markers = (marker = ["m1"], chr = ["1"], pos = [1])).marker_spec,
    )
    cm_one = centered_markers(M[:, 1:1])
    @test_throws ArgumentError single_marker_scan(y, [ones(5) cm_one.W], M[:, 1:1])
    @test_throws ArgumentError mixed_model_marker_scan(
        y,
        [ones(5) cm_one.W],
        Z_mixed,
        Ainv_mixed,
        M[:, 1:1],
        1.0,
        1.0,
    )
    @test_throws ArgumentError loco_mixed_model_marker_scan(
        y,
        [ones(5) cm_one.W],
        Z_mixed,
        Dict("chr1" => Ainv_loco1),
        ["chr1"],
        M[:, 1:1],
        1.0,
        1.0,
    )
    @test_throws ArgumentError loco_relationship_precisions(M, ["chr1"])
    @test_throws ArgumentError loco_relationship_precisions(M, ["chr1", ""])
    @test_throws ArgumentError loco_relationship_precisions(M, ["chr1", "chr1"])
    @test_throws ArgumentError loco_relationship_precisions(M, ["chr1", "chr2"]; ridge = -0.1)
    @test_throws ArgumentError loco_relationship_precisions(M, ["chr1", "chr2"]; ridge = Inf)
    @test_throws ArgumentError loco_relationship_precisions(M, ["chr1", "chr2"]; allele_frequencies = [0.4])
    @test_throws ArgumentError loco_relationship_precisions(M, ["chr1", "chr2"]; allele_frequencies = [0.4, 1.2])
    @test_throws ArgumentError single_marker_scan(y, [ones(5) ones(5)], M)
    @test_throws ArgumentError single_marker_scan([1.0, 2.0], ones(2, 1), M)
end

@testset "Phase 5 post-fit marker scan (#45)" begin
    # The (fit, markers) entry points must reduce EXACTLY to the explicit-argument
    # scans at the fit's design (y/X/Z), relationship precision (Ainv), and fitted
    # variance components — the fit object already carries spec.Ainv.
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6"],
        ["0", "0", "a1", "a1", "a2", "a2"], ["0", "0", "a2", "a2", "0", "0"])
    Ainv = pedigree_inverse(ped)
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5]
    X = ones(6, 1)
    Z = sparse(1.0I, 6, 6)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    lik = gaussian_loglik(spec, 1.2, 0.8; method = :REML)
    fit = AnimalModelFit(spec, lik, (sigma_a2 = 1.2, sigma_e2 = 0.8), true, "supplied", 0)
    markers = Float64[0 1 2; 1 1 0; 2 0 1; 0 2 1; 1 0 2; 2 1 0]
    mids = ["m1", "m2", "m3"]

    # mixed-model (relatedness-corrected GLS) post-fit == explicit args
    pf = mixed_model_marker_scan(fit, markers; marker_ids = mids)
    ex = mixed_model_marker_scan(y, X, Z, Ainv, markers, 1.2, 0.8; marker_ids = mids)
    @test pf == ex
    @test pf.target == :mixed_model_marker_scan
    @test pf.marker_ids == mids
    @test length(pf.effects) == 3
    payload = marker_scan_result_payload(pf)
    @test propertynames(payload) == (
        :engine,
        :target,
        :n_markers,
        :marker_ids,
        :effects,
        :standard_errors,
        :z_scores,
        :chisq,
        :p_values,
        :bonferroni_p_values,
        :bh_q_values,
        :lod_scores,
        :denominators,
        :allele_frequencies,
        :vanraden_scale,
        :variance_components,
    )
    @test payload.engine == "HSquared.jl"
    @test payload.target == :mixed_model_marker_scan
    @test payload.n_markers == 3
    @test payload.marker_ids == mids
    @test payload.effects ≈ pf.effects
    @test payload.standard_errors ≈ pf.standard_errors
    @test payload.z_scores ≈ pf.z_scores
    @test payload.chisq ≈ pf.chisq
    @test payload.p_values ≈ pf.p_values
    @test payload.bonferroni_p_values ≈ pf.bonferroni_p_values
    @test payload.bh_q_values ≈ pf.bh_q_values
    @test payload.lod_scores ≈ pf.lod_scores
    @test payload.denominators ≈ pf.denominators
    @test payload.allele_frequencies ≈ pf.p
    @test payload.vanraden_scale ≈ pf.k
    @test payload.variance_components == (sigma_a2 = 1.2, sigma_e2 = 0.8)

    # fixed-effect post-fit == explicit args (uses the fit's residual variance)
    pf2 = single_marker_scan(fit, markers; marker_ids = mids)
    ex2 = single_marker_scan(y, X, markers; sigma_e2 = 0.8, marker_ids = mids)
    @test pf2 == ex2

    # Discriminating (review #45, Curie): a NON-identity (permutation) random-effect
    # incidence Z changes the GLS covariance V = σ²a Z A Z' + σ²e I, so the fit's Z
    # must genuinely be threaded through (not silently treated as identity).
    P = sparse(Float64[0 1 0 0 0 0
                       1 0 0 0 0 0
                       0 0 0 1 0 0
                       0 0 1 0 0 0
                       0 0 0 0 0 1
                       0 0 0 0 1 0])
    specP = animal_model_spec(y, X, P, Ainv; ids = ped.ids, method = :REML)
    likP = gaussian_loglik(specP, 1.2, 0.8; method = :REML)
    fitP = AnimalModelFit(specP, likP, (sigma_a2 = 1.2, sigma_e2 = 0.8), true, "supplied", 0)
    @test mixed_model_marker_scan(fitP, markers; marker_ids = mids) ==
          mixed_model_marker_scan(y, X, P, Ainv, markers, 1.2, 0.8; marker_ids = mids)
    @test mixed_model_marker_scan(fitP, markers).effects != pf.effects   # permutation Z ≠ identity Z
    # the fixed-effect screen ignores Z/Ainv: same y/X/σ²e ⇒ identical regardless of Z
    @test single_marker_scan(fitP, markers; marker_ids = mids) ==
          single_marker_scan(fit, markers; marker_ids = mids)

    # Fitted convenience routes fail closed before delegating when convergence
    # was not reported, even though their six-argument fixture constructor is valid.
    unresolved = AnimalModelFit(spec, lik, (sigma_a2 = 1.2, sigma_e2 = 0.8), false, "supplied", 0)
    for scan in (mixed_model_marker_scan, single_marker_scan)
        err = try
            scan(unresolved, markers)
            nothing
        catch e
            e
        end
        @test err isa ArgumentError
        @test occursin("fit must have converged", sprint(showerror, err))
    end

    # At sigma_a2 = 0 the mixed GLS covariance is sigma_e2*I. Compare its
    # coefficients and Wald errors to an independent residualized OLS calculation.
    sigma_e2_zero_additive = 0.8
    W = markers .- mean(markers; dims = 1)
    XtX = transpose(X) * X
    y_resid = y - X * (XtX \ (transpose(X) * y))
    oracle_effects = Float64[]
    oracle_ses = Float64[]
    oracle_denominators = Float64[]
    for j in axes(W, 2)
        w = W[:, j]
        w_resid = w - X * (XtX \ (transpose(X) * w))
        d = dot(w_resid, w_resid)
        push!(oracle_denominators, d)
        push!(oracle_effects, dot(w_resid, y_resid) / d)
        push!(oracle_ses, sqrt(sigma_e2_zero_additive / d))
    end
    zero_mixed = mixed_model_marker_scan(y, X, Z, Ainv, markers, 0.0, sigma_e2_zero_additive)
    zero_loco = loco_mixed_model_marker_scan(
        y, X, Z, Dict("chr1" => Matrix{Float64}(I, length(y), length(y))),
        fill("chr1", size(markers, 2)), markers, 0.0, sigma_e2_zero_additive,
    )
    for scan in (zero_mixed, zero_loco)
        @test scan.effects ≈ oracle_effects rtol = 1e-12 atol = 1e-12
        @test scan.standard_errors ≈ oracle_ses rtol = 1e-12 atol = 1e-12
        @test scan.z_scores ≈ oracle_effects ./ oracle_ses rtol = 1e-12 atol = 1e-12
        @test scan.denominators .* sigma_e2_zero_additive ≈ oracle_denominators rtol = 1e-12 atol = 1e-12
    end
    @test zero_mixed.variance_components == (sigma_a2 = 0.0, sigma_e2 = sigma_e2_zero_additive)
    @test_throws ArgumentError mixed_model_marker_scan(y, X, Z, Ainv, markers, -eps(), 1.0)
    @test_throws ArgumentError mixed_model_marker_scan(y, X, Z, Ainv, markers, NaN, 1.0)
    @test_throws ArgumentError mixed_model_marker_scan(y, X, Z, Ainv, markers, Inf, 1.0)
    negative_tiny = -BigFloat(10)^(-1000)
    @test negative_tiny < 0
    @test iszero(Float64(negative_tiny)) && signbit(Float64(negative_tiny))
    @test_throws ArgumentError mixed_model_marker_scan(y, X, Z, Ainv, markers, negative_tiny, 1.0)
    @test_throws ArgumentError loco_mixed_model_marker_scan(
        y, X, Z, Dict("chr1" => Matrix{Float64}(I, length(y), length(y))),
        fill("chr1", size(markers, 2)), markers, negative_tiny, 1.0,
    )
end

@testset "Phase 5 marker-scan parity fixture (#45)" begin
    fixture_dir = joinpath(@__DIR__, "fixtures", "marker_scan_parity")
    _, ped_rows = _csv_strings_for_test(joinpath(fixture_dir, "pedigree.csv"))
    ped = normalize_pedigree(ped_rows[:, 1], ped_rows[:, 2], ped_rows[:, 3])
    Ainv = pedigree_inverse(ped)

    _, pheno = _csv_strings_for_test(joinpath(fixture_dir, "phenotypes.csv"))
    ids = vec(pheno[:, 1])
    y = parse.(Float64, pheno[:, 2])
    @test ids == ped.ids

    marker_header, marker_rows = _csv_strings_for_test(joinpath(fixture_dir, "markers.csv"))
    marker_ids = marker_header[2:end]
    @test marker_rows[:, 1] == ids
    markers = parse.(Float64, marker_rows[:, 2:end])

    payload_header, payload_rows =
        _csv_strings_for_test(joinpath(fixture_dir, "expected_marker_scan_payload.csv"))
    @test payload_header == [
        "marker_id",
        "effect",
        "standard_error",
        "z_score",
        "chisq",
        "p_value",
        "bonferroni_p_value",
        "bh_q_value",
        "lod_score",
        "denominator",
        "allele_frequency",
    ]
    expected_marker_ids = vec(payload_rows[:, 1])
    expected_payload = parse.(Float64, payload_rows[:, 2:end])
    metadata = _metadata_csv_for_test(joinpath(fixture_dir, "expected_metadata.csv"))

    sigma_a2 = parse(Float64, metadata["sigma_a2"])
    sigma_e2 = parse(Float64, metadata["sigma_e2"])
    X = ones(length(y), 1)
    Z = sparse(1.0I, length(y), length(y))
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    lik = gaussian_loglik(spec, sigma_a2, sigma_e2; method = :REML)
    fit = AnimalModelFit(spec, lik, (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2), true, "supplied", 0)

    scan = mixed_model_marker_scan(fit, markers; marker_ids = marker_ids)
    payload = marker_scan_result_payload(scan)
    @test metadata["engine"] == payload.engine
    @test Symbol(metadata["target"]) == payload.target
    @test parse(Int, metadata["n_markers"]) == payload.n_markers
    @test parse(Float64, metadata["vanraden_scale"]) ≈ payload.vanraden_scale atol = 1e-12
    @test expected_marker_ids == payload.marker_ids
    @test expected_payload[:, 1] ≈ payload.effects atol = 1e-12
    @test expected_payload[:, 2] ≈ payload.standard_errors atol = 1e-12
    @test expected_payload[:, 3] ≈ payload.z_scores atol = 1e-12
    @test expected_payload[:, 4] ≈ payload.chisq atol = 1e-12
    @test expected_payload[:, 5] ≈ payload.p_values atol = 1e-12
    @test expected_payload[:, 6] ≈ payload.bonferroni_p_values atol = 1e-12
    @test expected_payload[:, 7] ≈ payload.bh_q_values atol = 1e-12
    @test expected_payload[:, 8] ≈ payload.lod_scores atol = 1e-12
    @test expected_payload[:, 9] ≈ payload.denominators atol = 1e-12
    @test expected_payload[:, 10] ≈ payload.allele_frequencies atol = 1e-12

    corrupted = copy(expected_payload)
    corrupted[1, 1] += 0.1
    @test !isapprox(corrupted[:, 1], payload.effects; atol = 1e-12)
end

@testset "Phase 5 genome-wide threshold machinery (#48)" begin
    # _scan_max_statistic: max chi-square / max -log10 p over a scan
    fake_scan = (chisq = [1.0, 9.0, 4.0], p_values = [0.3, 0.001, 0.05])
    @test HSquared._scan_max_statistic(fake_scan; statistic = :chisq) == 9.0
    @test HSquared._scan_max_statistic(fake_scan; statistic = :neglog10p) ≈ -log10(0.001)
    @test_throws ArgumentError HSquared._scan_max_statistic(fake_scan; statistic = :nope)
    @test_throws ArgumentError HSquared._scan_max_statistic((p_values = [0.1],); statistic = :chisq)

    # _empirical_upper_quantile: type-7 linear interpolation vs hand values
    @test HSquared._empirical_upper_quantile([1.0, 2.0, 3.0, 4.0], 0.0) == 1.0
    @test HSquared._empirical_upper_quantile([1.0, 2.0, 3.0, 4.0], 1.0) == 4.0
    @test HSquared._empirical_upper_quantile([1.0, 2.0, 3.0, 4.0], 0.5) ≈ 2.5
    @test HSquared._empirical_upper_quantile([10.0], 0.95) == 10.0          # single value
    @test HSquared._empirical_upper_quantile([3.0, 1.0, 2.0], 0.5) ≈ 2.0    # unsorted input
    @test_throws ArgumentError HSquared._empirical_upper_quantile(Float64[], 0.5)
    @test_throws ArgumentError HSquared._empirical_upper_quantile([1.0], 1.5)

    # genome_wide_threshold_from_null: (1-alpha) empirical quantile of the null
    nulls = collect(1.0:100.0)
    thr5 = genome_wide_threshold_from_null(nulls; alpha = 0.05)
    @test thr5.threshold ≈ HSquared._empirical_upper_quantile(nulls, 0.95)
    @test thr5.alpha == 0.05
    @test thr5.statistic == :chisq
    @test thr5.n_null == 100
    # monotonicity: smaller alpha ⇒ larger (more stringent) threshold
    thr1 = genome_wide_threshold_from_null(nulls; alpha = 0.01)
    @test thr1.threshold > thr5.threshold
    @test_throws ArgumentError genome_wide_threshold_from_null(nulls; alpha = 0.0)
    @test_throws ArgumentError genome_wide_threshold_from_null(Float64[])
    @test_throws ArgumentError genome_wide_threshold_from_null(nulls; statistic = :nope)

    # genome_wide_pvalue: add-one empirical p (never 0), monotone in observed
    nulls2 = [1.0, 2.0, 3.0, 4.0]
    @test genome_wide_pvalue(5.0, nulls2) == 1 / 5         # exceeds all -> (1+0)/(4+1)
    @test genome_wide_pvalue(0.0, nulls2) == 5 / 5         # below all  -> (1+4)/(4+1)
    @test genome_wide_pvalue(3.0, nulls2) == 3 / 5         # >= 3 and 4 -> (1+2)/(4+1)
    @test genome_wide_pvalue(1.0e9, nulls2) > 0            # never zero
    @test_throws ArgumentError genome_wide_pvalue(1.0, Float64[])

    # The type-7 quantile threshold and the add-one p are DIFFERENT estimators that
    # agree only asymptotically; at small n_null the quantile is mildly anti-
    # conservative. Pin the ACTUAL add-one p at the threshold (not a hidden atol):
    @test genome_wide_pvalue(thr5.threshold, nulls) ≈ 6 / 101   # n=100 -> 0.0594, not 0.05
    big = collect(1.0:1000.0)
    thr_big = genome_wide_threshold_from_null(big; alpha = 0.05)
    @test genome_wide_pvalue(thr_big.threshold, big) ≈ 0.05 atol = 0.002   # converges to alpha

    # finite guards (review #48, Gauss): non-finite scan stats / observed throw
    @test_throws ArgumentError HSquared._scan_max_statistic((chisq = [1.0, NaN],); statistic = :chisq)
    @test_throws ArgumentError genome_wide_pvalue(NaN, nulls)
    @test_throws ArgumentError genome_wide_pvalue(1.0, [1.0, Inf])

    # -----------------------------------------------------------------------
    # Calibration-property tests (#7): verify the threshold machinery
    # returns the KNOWN analytic (1-alpha) type-7 quantile on a hand-
    # constructed null, and that the add-one p-value is exactly the formula
    # and strictly monotone.  ALL deterministic — no RNG.
    # -----------------------------------------------------------------------

    # (a) genome_wide_threshold_from_null matches the hand-computed type-7
    # quantile for alpha=0.05 and alpha=0.01 on a small known null.
    # nulls_cal = [10, 20, ..., 200] (n=20).
    # Type-7: h = (n-1)*p + 1 (1-based); lo = floor(h); frac = h - lo;
    #         q = v[lo] + frac*(v[lo+1] - v[lo])   (v sorted ascending)
    # alpha=0.05 -> p=0.95: h = 19*0.95+1 = 19.05, lo=19, frac=0.05
    #   q = 190 + 0.05*(200-190) = 190 + 0.5 = 190.5
    # alpha=0.01 -> p=0.99: h = 19*0.99+1 = 19.81, lo=19, frac=0.81
    #   q = 190 + 0.81*(200-190) = 190 + 8.1 = 198.1
    nulls_cal = collect(10.0:10.0:200.0)        # [10,20,...,200], n=20
    thr_cal_05 = genome_wide_threshold_from_null(nulls_cal; alpha = 0.05)
    thr_cal_01 = genome_wide_threshold_from_null(nulls_cal; alpha = 0.01)
    @test thr_cal_05.threshold == 190.5          # exact arithmetic, no atol needed
    @test thr_cal_01.threshold == 198.1
    @test thr_cal_05.n_null == 20
    @test thr_cal_01.n_null == 20
    # monotonicity: alpha=0.01 threshold is more stringent (higher) than alpha=0.05
    @test thr_cal_01.threshold > thr_cal_05.threshold

    # (b) genome_wide_pvalue is exactly (1 + #{null >= obs}) / (n+1), hand cases.
    # null_cal2 = [1,2,3,4,5] (n=5).
    # observed=5.0: #{null>=5} = 1 -> p = (1+1)/6 = 2/6
    # observed=2.5: #{null>=2.5} = 3 (3,4,5) -> p = (1+3)/6 = 4/6
    # observed=6.0: #{null>=6} = 0 -> p = (1+0)/6 = 1/6  (never zero)
    null_cal2 = [1.0, 2.0, 3.0, 4.0, 5.0]
    @test genome_wide_pvalue(5.0, null_cal2) == 2 / 6   # obs == max element
    @test genome_wide_pvalue(2.5, null_cal2) == 4 / 6   # obs in interior
    @test genome_wide_pvalue(6.0, null_cal2) == 1 / 6   # obs exceeds all
    @test genome_wide_pvalue(0.5, null_cal2) == 6 / 6   # obs below all = 1.0
    # strict monotonicity in observed (increasing obs -> decreasing add-one p)
    obs_seq = [0.5, 1.5, 2.5, 3.5, 4.5, 5.5]
    p_seq = [genome_wide_pvalue(o, null_cal2) for o in obs_seq]
    @test issorted(p_seq; rev = true)           # strictly decreasing (all steps distinct here)

    # (c) threshold-p consistency: at the exact type-7 threshold, the add-one
    # p equals (1 + #{null >= threshold}) / (n+1), NOT necessarily == alpha
    # (they converge only asymptotically).  Pin the exact relationship for the
    # 20-element null at alpha=0.05: threshold = 190.5; #{null >= 190.5} = 1
    # (only 200 >= 190.5) -> p = (1+1)/21 = 2/21 ≈ 0.0952, not 0.05.
    # This pins the documented anti-conservative gap: quantile p > alpha at n=20.
    @test genome_wide_pvalue(thr_cal_05.threshold, nulls_cal) == 2 / 21
    @test genome_wide_pvalue(thr_cal_05.threshold, nulls_cal) > thr_cal_05.alpha

    # (d) The opt-in RNG harness is outside CI for calibration runs, but its
    # command-line/output contract is deterministic and unit-testable.
    include(joinpath(@__DIR__, "..", "sim", "phase5_threshold_calibration.jl"))
    @test _parse_seed_list("1, 2,3") == [1, 2, 3]
    @test_throws ArgumentError _parse_seed_list("")
    @test _checked_type1_marker_mode("fixed") === :fixed
    @test _checked_type1_marker_mode("fresh") === :fresh
    @test_throws ArgumentError _checked_type1_marker_mode("panel")

    fake_threshold_result = (
        seed = 1,
        n = 10,
        markers = 4,
        permutations = 5,
        alpha = 0.05,
        type1_reps = 20,
        type1_marker_mode = :fixed,
        threshold = 3.0,
        bonferroni_chisq = 4.0,
        threshold_less_than_bonferroni = true,
        exceed = 1,
        empirical_type1 = 0.05,
    )
    fake_threshold_result2 = merge(fake_threshold_result, (
        seed = 2,
        threshold = 3.5,
        exceed = 2,
        empirical_type1 = 0.10,
    ))
    summary = _summarize_threshold_calibration_results([
        fake_threshold_result,
        fake_threshold_result2,
    ])
    @test summary.n_seeds == 2
    @test summary.mean_threshold == 3.25
    @test summary.mean_empirical_type1 ≈ 0.075
    @test summary.max_abs_type1_error == 0.05
    @test summary.all_thresholds_below_bonferroni
    @test_throws ArgumentError _summarize_threshold_calibration_results([])

    mktempdir() do dir
        path = joinpath(dir, "threshold.tsv")
        _write_threshold_calibration_tsv(path, [fake_threshold_result])
        lines = readlines(path)
        @test lines[1] == _threshold_calibration_tsv_header()
        @test lines[2] == _threshold_calibration_tsv_row(fake_threshold_result)
        @test occursin("type1_marker_mode", lines[1])
        @test occursin("\tfixed\t", lines[2])
    end

    # -----------------------------------------------------------------------

    # validation_status carries the new V5-MARKER-THRESHOLD row
    @test "V5-MARKER-THRESHOLD" in [row.id for row in validation_status()]
end

@testset "genome_wide_marker_scan (R-activation entry point, exact per-dataset rule)" begin
    rng = MersenneTwister(20264100)
    n, m = 200, 40
    X = ones(n, 1)
    # build a small correlated panel + one planted causal marker
    M = Float64.(rand(rng, 0:2, n, m))
    causal = 10
    gc = M[:, causal] .- (sum(M[:, causal]) / n)
    y = 2.0 .+ 0.7 .* gc .+ randn(rng, n)

    scan = genome_wide_marker_scan(y, X, M; n_permutations = 300, alpha = 0.05,
                                   rng = MersenneTwister(99))

    # (1) reduces to single_marker_scan on the per-marker fields (same y/X/M)
    base = single_marker_scan(y, X, M)
    @test scan.effects ≈ base.effects
    @test scan.chisq ≈ base.chisq
    @test scan.p_values ≈ base.p_values
    @test scan.marker_ids == base.marker_ids

    # (2) genome-wide p-values are valid add-one p's: in (0, 1], never zero,
    # bounded below by the add-one floor 1/(nperm+1)
    @test length(scan.genome_wide_p_values) == m
    @test all(0 .< scan.genome_wide_p_values .<= 1)
    @test minimum(scan.genome_wide_p_values) >= 1 / (scan.n_permutations + 1) - 1e-12

    # (3) genome_wide_p_min is the top marker's genome-wide p (= min over markers)
    @test scan.genome_wide_p_min == minimum(scan.genome_wide_p_values)
    @test scan.genome_wide_p_min == genome_wide_pvalue(maximum(scan.chisq), scan.null_max)

    # (4) per-marker genome-wide p is monotone non-increasing in the marker chisq
    ord = sortperm(scan.chisq)
    @test issorted(scan.genome_wide_p_values[ord]; rev = true)

    # (5) the planted causal marker is the top hit and genome-wide significant here
    @test argmax(scan.chisq) == causal
    @test scan.genome_wide_p_min < 0.05

    # (6) threshold matches genome_wide_threshold_from_null on the same null
    thr = genome_wide_threshold_from_null(scan.null_max; alpha = 0.05)
    @test scan.genome_wide_threshold == thr.threshold

    # (7) determinism: same rng seed -> identical genome-wide p's
    scan2 = genome_wide_marker_scan(y, X, M; n_permutations = 300, alpha = 0.05,
                                    rng = MersenneTwister(99))
    @test scan2.genome_wide_p_values == scan.genome_wide_p_values

    # (8) calibration payload describes the exact per-dataset rule
    @test scan.calibration.method === :permutation_addone
    @test scan.calibration.rebuilt_per_dataset === true
    @test scan.calibration.n_permutations == 300
    @test scan.calibration.alpha == 0.05
    @test scan.target === :genome_wide_marker_scan

    # (9) a PURE-NULL dataset is not spuriously genome-wide significant at the floor
    ynull = 2.0 .+ randn(MersenneTwister(7), n)
    snull = genome_wide_marker_scan(ynull, X, M; n_permutations = 300,
                                    rng = MersenneTwister(7))
    @test snull.genome_wide_p_min > 1 / (snull.n_permutations + 1)

    # (10) input guards
    @test_throws ArgumentError genome_wide_marker_scan(y, X, M; n_permutations = 0)
    @test_throws ArgumentError genome_wide_marker_scan(y, X, M; alpha = 0.0)
    @test_throws ArgumentError genome_wide_marker_scan(y, X, M; sigma_e2 = -1.0)

    # (11) R-bridge parity fixture. The scan fields (effects/chisq) are DETERMINISTIC
    # (no RNG) and pinned EXACTLY against the committed payload. The genome-wide
    # p-values come from a permutation null, whose MersenneTwister stream is NOT stable
    # across Julia MAJOR versions — so they are checked STRUCTURALLY (valid add-one p's,
    # monotone in chisq, the planted causal genome-wide significant), NOT for exact
    # cross-version byte-identity. The fixture's stored genome_wide_p_value column is the
    # Julia-1.10 reference; the R `gwas(..., genome_wide = TRUE)` LIVE bridge checks exact
    # parity against the SAME Julia it calls (a within-version property).
    fdir = joinpath(@__DIR__, "fixtures", "genome_wide_scan_parity")
    _, fph = _csv_strings_for_test(joinpath(fdir, "phenotypes.csv"))
    yf = parse.(Float64, fph[:, 2])
    fmh, fmr = _csv_strings_for_test(joinpath(fdir, "markers.csv"))
    fmids = fmh[2:end]
    Mf = parse.(Float64, fmr[:, 2:end])
    ph, pr = _csv_strings_for_test(joinpath(fdir, "expected_genome_wide_scan_payload.csv"))
    @test ph[end] == "genome_wide_p_value"
    sf = genome_wide_marker_scan(yf, ones(length(yf), 1), Mf;
                                 n_permutations = 300, alpha = 0.05,
                                 sigma_e2 = 1.0,
                                 marker_ids = fmids, rng = MersenneTwister(20264200))
    @test sf.marker_ids == vec(pr[:, 1])
    @test sf.chisq ≈ parse.(Float64, pr[:, 5]) rtol = 1e-8          # deterministic
    @test all(0 .< sf.genome_wide_p_values .<= 1)                    # valid add-one p's
    ordf = sortperm(sf.chisq)
    @test issorted(sf.genome_wide_p_values[ordf]; rev = true)        # monotone in chisq
    @test sf.genome_wide_p_values[argmax(sf.chisq)] < 0.05           # planted causal sig
end

@testset "Phase 2 dense NRM helper" begin
    ids = [1, 2, 3, 4, 5]; sire = [0, 0, 1, 1, 3]; dam = [0, 0, 2, 2, 4]   # 5=(3x4), full-sib parents
    ped = normalize_pedigree(ids, sire, dam)
    A = HSquared._numerator_relationship(ped)
    @test A ≈ [1.0 0.0 0.5  0.5  0.5;
               0.0 1.0 0.5  0.5  0.5;
               0.5 0.5 1.0  0.5  0.75;
               0.5 0.5 0.5  1.0  0.75;
               0.5 0.5 0.75 0.75 1.25] atol = 1e-12
    @test issymmetric(A)
    # cross-check against the independent sparse-inverse route
    @test A ≈ inv(Symmetric(Matrix(pedigree_inverse(ids, sire, dam)))) atol = 1e-8
    # inbreeding extractor against the hand value: only animal 5 (full-sib parents) is inbred
    @test inbreeding_coefficients(ids, sire, dam) ≈ [0.0, 0.0, 0.0, 0.0, 0.25] atol = 1e-12
    # submatrix method (A22 for single-step) equals the indexed block
    g = [3, 4, 5]
    A22 = HSquared._numerator_relationship(ped, g)
    @test A22 ≈ A[g, g] atol = 1e-12
    @test A22 ≈ [1.0 0.5 0.75; 0.5 1.0 0.75; 0.75 0.75 1.25] atol = 1e-12
    # cache guard still fires (now from the shared helper)
    @test_throws ArgumentError HSquared._numerator_relationship(ped; max_relationship_cache = 2)
end

@testset "Phase 2 genomic reliability / PEV / accuracy semantics" begin
    M = [0.0 1 2 1 0 2; 2 1 0 1 2 0; 1 0 1 2 1 1; 0 2 1 0 2 1]   # 4 x 6
    y = [10.0, 12.0, 11.0, 9.0]; X = ones(4, 1); Z = Matrix{Float64}(I, 4, 4)
    sigma_a2 = 1.5; sigma_e2 = 1.0; ridge = 0.05
    G = genomic_relationship_matrix(M)
    Ginv = genomic_relationship_inverse(G; ridge = ridge)
    res = fit_gblup(y, X, Z, Ginv, sigma_a2, sigma_e2)

    rel = reliability(res); pev = prediction_error_variance(res)
    A_implied = inv(Symmetric(Matrix(Ginv)))                  # = G + ridge*I

    # independent PEV: re-assemble the MME, invert, take the random-block diagonal
    nf = size(X, 2)
    C = [transpose(X) * X / sigma_e2  transpose(X) * Z / sigma_e2
         transpose(Z) * X / sigma_e2  transpose(Z) * Z / sigma_e2 + Ginv / sigma_a2]
    pev_indep = diag(inv(Symmetric(C)))[(nf + 1):end]
    @test pev.values ≈ pev_indep atol = 1e-8                  # PEV independently anchored

    # reliability uses the regularized genomic self-relationship diag(inv(Ginv)) =
    # diag(G) + ridge as the denominator (NOT the pedigree diag(A) = 1); rebuild it from
    # the independent PEV so a wrong denominator in reliability() would FAIL this test
    @test diag(A_implied) ≈ diag(G) .+ ridge atol = 1e-10
    rel_indep = 1 .- pev_indep ./ (sigma_a2 .* diag(A_implied))
    @test rel.values ≈ rel_indep atol = 1e-8
    @test all(0 .<= rel.values .<= 1)
    @test any(abs.(diag(A_implied) .- 1) .> 1e-6)            # genomic self-relationships ≠ 1

    # accuracy = sqrt(reliability), checked against the INDEPENDENT reliability
    @test accuracy(res).values ≈ sqrt.(rel_indep) atol = 1e-8

    # selinv carries over to a genomic Ginv (correctness only; dense Ginv gives no speedup)
    @test prediction_error_variance(res; method = :selinv).values ≈ pev.values atol = 1e-8

    # reliability(:selinv)'s A_ii denominator (now via _relationship_diag(Ginv, :selinv),
    # not the unconditional dense inv(Ainv) this replaced) still matches the INDEPENDENT
    # genomic reliability on this dense Ginv fixture, and accuracy(:selinv) forwards
    # method through
    @test reliability(res; method = :selinv).values ≈ rel_indep atol = 1e-8
    @test accuracy(res; method = :selinv).values ≈ sqrt.(rel_indep) atol = 1e-8
end

@testset "_relationship_diag(:selinv) matches dense diag(inv(Ainv)) directly (pedigree + genomic)" begin
    # Direct pin of the selected-inverse helper against an independent dense reference, so a
    # future regression in _relationship_diag itself (not just its downstream reliability()
    # callers) is caught even if the dense-vs-selinv parity tests above happened to compare
    # two equally-wrong values. Ported from PR #355's `_selinv_ainv_diag` pin (Szymek
    # Drobniak, `6bb10c97`) onto our own `_relationship_diag(Ainv, :selinv)`, which forces
    # the selected-inverse route regardless of Ainv's storage/density (same behavior his
    # standalone helper had) -- the #350 rebase (Szymek's #355 comment) took `reliability`/
    # `_relationship_diag`/`_resolve_pev_method`/the `:auto` default from this branch
    # wholesale and dropped his `_selinv_ainv_diag` as a duplicate of this.
    ped = normalize_pedigree([1, 2, 3, 4, 5], [0, 0, 1, 1, 3], [0, 0, 2, 2, 4])
    Ainv = pedigree_inverse(ped)
    @test HSquared._relationship_diag(Ainv, :selinv) ≈ diag(inv(Symmetric(Matrix(Ainv)))) atol = 1e-8

    M = [0.0 1 2 1 0 2; 2 1 0 1 2 0; 1 0 1 2 1 1; 0 2 1 0 2 1]
    Ginv = genomic_relationship_inverse(genomic_relationship_matrix(M); ridge = 0.05)
    @test HSquared._relationship_diag(Ginv, :selinv) ≈ diag(inv(Symmetric(Matrix(Ginv)))) atol = 1e-8

    # non-positive-definite Ainv: :selinv throws a named ArgumentError (wrapping the
    # cholesky check=true PosDefException), unlike :dense's general LDLᵀ inv(), which
    # would return a finite-but-meaningless value instead
    non_pd = [1.0 2.0; 2.0 1.0]  # eigenvalues -1, 3: indefinite, not PD
    @test_throws ArgumentError HSquared._relationship_diag(non_pd, :selinv)

    # PR #355's density-gate assertions (`_effectively_sparse`, a standalone nnz/n^2 ratio
    # check) are NOT ported: that helper was dropped entirely in the #350 rebase in favor of
    # `:auto`'s simpler storage-type gate (`_resolve_pev_method`'s `issparse` check, which
    # Szymek's own #355 comment endorsed as "the more complete piece of work" and "a better
    # interface than my hard gate"). That routing decision -- a dense genomic Ginv stays on
    # :dense under :auto, a sparse pedigree Ainv routes to :selinv -- is pinned directly on
    # `_resolve_pev_method` in test/test_selinv_defaults_350.jl, testset "350 (iii)".
end

@testset "_sparse_mme_from_cross_products matches _sparse_mme_system bit-for-bit" begin
    # Gauss review: confirms the fit_ai_reml loop's cross-product caching (this slice) is not
    # merely algebraically equal to the old per-iteration rebuild but bitwise identical, at
    # several representative (sigma_a2, sigma_e2) pairs including extreme ratios. A future edit
    # to either builder that silently changes lhs/rhs would fail this immediately.
    ids = [1, 2, 3, 4, 5, 6, 7, 8]
    sire = [0, 0, 1, 1, 3, 3, 5, 6]
    dam = [0, 0, 2, 2, 4, 4, 4, 7]
    ped = normalize_pedigree(ids, sire, dam)
    Ainv = pedigree_inverse(ped)
    q = length(ped.ids)
    y = [2.0, 4, 3, 5, 2, 6, 3, 4]
    X = [ones(q, 1) collect(1.0:q)]
    Z = sparse(1.0I, q, q)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)

    Xs = sparse(Float64.(spec.X))
    Zs = sparse(Float64.(spec.Z))
    Ainvs = sparse(Float64.(spec.Ainv))
    cp = HSquared._sparse_mme_cross_products(Xs, Zs, Ainvs, Float64.(spec.y))

    for (sa, se) in ((1.0, 1.0), (0.3, 0.7), (1e-10, 1.0), (1e10, 1e-10), (0.123, 9.88))
        lhs1, rhs1, ypy1 = HSquared._sparse_mme_system(spec, sa, se)
        lhs2, rhs2, ypy2 = HSquared._sparse_mme_from_cross_products(cp, sa, se)
        @test lhs1.colptr == lhs2.colptr
        @test lhs1.rowval == lhs2.rowval
        @test reinterpret(UInt64, lhs1.nzval) == reinterpret(UInt64, lhs2.nzval)
        @test reinterpret(UInt64, rhs1) == reinterpret(UInt64, rhs2)
        @test reinterpret(UInt64, [ypy1]) == reinterpret(UInt64, [ypy2])
    end
end

@testset "_selinv_zvals clique-scatter path == per-pair reference, bitwise" begin
    # The selected-inverse recursion walks each clique member's column once and scatters
    # both symmetric contributions into a length-m accumulator (no search, no m×m block,
    # no clique-width cap). Every accumulator receives its terms in the same ascending
    # order as the original per-pair binary-search recursion, so the agreement must be
    # BITWISE, not approximate. `per_pair = true` runs that original recursion.
    #
    # The DEFAULT path additionally vectorises the aligned clique tail, which reassociates
    # one reduction, so the bitwise claim is on `strict_order = true`; the default is pinned
    # against it at rtol in the "aligned-tail SIMD path" testset below.
    zbits(ch; kw...) = reinterpret(UInt64, HSquared._selinv_zvals(ch; strict_order = true, kw...)[1])
    rng = Random.MersenneTwister(20260919)
    for (n, p) in ((40, 0.12), (150, 0.05), (300, 0.2))
        B = sprandn(rng, n, n, p)
        A = sparse(B * B' + (n * 0.1) * I)
        ch = cholesky(Symmetric(A); check = true)
        @test zbits(ch) == zbits(ch; per_pair = true)
    end

    # same check on a real pedigree Ainv and on a full Henderson MME coefficient matrix
    ped = normalize_pedigree([1, 2, 3, 4, 5, 6, 7, 8], [0, 0, 1, 1, 3, 3, 5, 6],
                             [0, 0, 2, 2, 4, 4, 4, 7])
    Ainv = pedigree_inverse(ped)
    q = length(ped.ids)
    ch_a = cholesky(Symmetric(sparse(Ainv)); check = true)
    @test zbits(ch_a) == zbits(ch_a; per_pair = true)

    spec = animal_model_spec([2.0, 4, 3, 5, 2, 6, 3, 4], hcat(ones(q), collect(1.0:q)),
                             sparse(1.0I, q, q), Ainv; ids = ped.ids, method = :REML)
    lhs, = HSquared._sparse_mme_system(spec, 1.3, 0.9)
    ch_m = cholesky(Symmetric(lhs); check = true)
    @test zbits(ch_m) == zbits(ch_m; per_pair = true)

    # fully random mating from 4 founders: the factor has wide cliques and long columns,
    # so both the merge and the per-entry-search branches of the scatter run
    rq = 600
    rsire = zeros(Int, rq); rdam = zeros(Int, rq)
    for i in 5:rq
        rsire[i] = rand(rng, 1:(i - 1))
        rdam[i] = rand(rng, 1:(i - 1))
        while rdam[i] == rsire[i]
            rdam[i] = rand(rng, 1:(i - 1))
        end
    end
    rped = normalize_pedigree(collect(1:rq), rsire, rdam)
    rAinv = pedigree_inverse(rped)
    rspec = animal_model_spec(randn(rng, rq), ones(rq, 1), sparse(1.0I, rq, rq), rAinv;
                              ids = rped.ids, method = :REML)
    rlhs, = HSquared._sparse_mme_system(rspec, 1.0, 1.0)
    ch_r = cholesky(Symmetric(rlhs); check = true)
    widest = maximum(diff(sparse(ch_r.L).colptr)) - 1
    @test widest > 100
    @test zbits(ch_r) == zbits(ch_r; per_pair = true)
    ch_ra = cholesky(Symmetric(sparse(rAinv)); check = true)
    @test zbits(ch_ra) == zbits(ch_ra; per_pair = true)
end

@testset "_selinv_zvals aligned-tail SIMD path: fill-path property, rtol, fit-level equality" begin
    # The aligned-tail fast path takes column i_p's first `ntail` rows as the clique tail
    # after three cheap tests. That is exact ONLY because the tail is a subset of column
    # i_p's pattern -- the Cholesky fill-path property. Assert the property itself on
    # CHOLMOD's patterns (supernodal amalgamation pads columns with explicit zeros, so this
    # is worth pinning rather than assuming), then pin the path's numerics at a stated rtol
    # (it reassociates one reduction, so it is NOT bitwise) and the fit-level estimates.
    function fillpath_holds(ch)
        L = sparse(ch.L); cp = L.colptr; rv = L.rowval
        for j in 1:size(L, 1)
            rows = @view rv[(cp[j] + 1):(cp[j + 1] - 1)]
            for (a, ip) in enumerate(rows)
                own = @view rv[(cp[ip] + 1):(cp[ip + 1] - 1)]
                for iq in @view rows[(a + 1):end]
                    insorted(iq, own) || return false
                end
            end
        end
        return true
    end

    rng = Random.MersenneTwister(20260920)
    ped = normalize_pedigree([1, 2, 3, 4, 5, 6, 7, 8], [0, 0, 1, 1, 3, 3, 5, 6],
                             [0, 0, 2, 2, 4, 4, 4, 7])
    Ainv = pedigree_inverse(ped)
    q8 = length(ped.ids)
    spec8 = animal_model_spec([2.0, 4, 3, 5, 2, 6, 3, 4], hcat(ones(q8), collect(1.0:q8)),
                              sparse(1.0I, q8, q8), Ainv; ids = ped.ids, method = :REML)
    lhs8, = HSquared._sparse_mme_system(spec8, 1.3, 0.9)

    # a wider, higher-fill factor: 400-animal fully random mating
    rq = 400
    rsire = zeros(Int, rq); rdam = zeros(Int, rq)
    for i in 5:rq
        rsire[i] = rand(rng, 1:(i - 1)); rdam[i] = rand(rng, 1:(i - 1))
        while rdam[i] == rsire[i]; rdam[i] = rand(rng, 1:(i - 1)); end
    end
    rped = normalize_pedigree(collect(1:rq), rsire, rdam)
    rAinv = pedigree_inverse(rped)
    # additive signal, not pure noise: a noise-only y sits on the REML boundary and
    # `converged` is false, which would test the fixture rather than the kernel
    ra = zeros(rq)
    for i in 1:rq
        si, di = rped.sire[i], rped.dam[i]
        ra[i] = (si == 0 && di == 0) ? randn(rng) : 0.5 * (ra[si] + ra[di]) + sqrt(0.5) * randn(rng)
    end
    ry = ra .+ 0.5 .* randn(rng, rq)
    rspec = animal_model_spec(ry, ones(rq, 1), sparse(1.0I, rq, rq), rAinv;
                              ids = rped.ids, method = :REML)
    rlhs, = HSquared._sparse_mme_system(rspec, 1.0, 1.0)

    for A in (sparse(Symmetric(lhs8)), sparse(Symmetric(rlhs)), sparse(Ainv), sparse(rAinv))
        ch = cholesky(Symmetric(A); check = true)
        @test fillpath_holds(ch)
        strict, = HSquared._selinv_zvals(ch; strict_order = true)
        simd, = HSquared._selinv_zvals(ch)
        @test reinterpret(UInt64, strict) == reinterpret(UInt64, HSquared._selinv_zvals(ch; per_pair = true)[1])
        @test maximum(abs.(simd .- strict)) <= 1e-12 * maximum(abs.(strict))
    end

    # fit level: the reassociation must not move the REML optimum beyond rtol 1e-10
    fit_simd = HSquared.fit_ai_reml(rspec)
    pev_simd = HSquared.prediction_error_variance(fit_simd; method = :selinv).values
    @test fit_simd.converged
    @test isapprox(HSquared.selinv_trace_against(cholesky(Symmetric(sparse(Symmetric(rlhs)))), rAinv, 1),
                   sum(rAinv .* HSquared.takahashi_selinv(cholesky(Symmetric(sparse(Symmetric(rlhs)))))[2:end, 2:end]);
                   rtol = 1e-10)
    @test all(isfinite, pev_simd) && all(>(0), pev_simd)
end

@testset "_relationship_diag(:selinv) matches the analytic 1+F oracle beyond dense-feasible scale" begin
    # Gauss review: diag(inv(Ainv)) == 1 .+ F is an exact analytic identity for ANY pedigree
    # size, independent of the dense reference's own O(n^2)/O(n^3) feasibility limit. This
    # validates _relationship_diag(:selinv)'s correctness at a scale the dense-vs-selinv
    # parity tests elsewhere in this file cannot reach (they are capped by needing a dense
    # comparison). Ported from PR #355's `_selinv_ainv_diag` pin onto our own
    # `_relationship_diag(Ainv, :selinv)` -- see the testset above for why.
    rng = Random.MersenneTwister(20260917)
    n = 3000
    founders = 30
    window = 300
    ids = collect(1:n)
    sire = zeros(Int, n)
    dam = zeros(Int, n)
    for i in (founders + 1):n
        lo = max(1, i - window)
        s = rand(rng, lo:(i - 1))
        d = rand(rng, lo:(i - 1))
        while d == s
            d = rand(rng, lo:(i - 1))
        end
        sire[i] = s
        dam[i] = d
    end
    ped = normalize_pedigree(ids, sire, dam)
    Ainv = pedigree_inverse(ped)
    F = inbreeding_coefficients(ped)
    @test HSquared._relationship_diag(Ainv, :selinv) ≈ 1 .+ F atol = 1e-8
end

@testset "Phase 2 single-step H-inverse construction" begin
    ids = [1, 2, 3, 4, 5]; sire = [0, 0, 1, 1, 3]; dam = [0, 0, 2, 2, 4]
    ped = normalize_pedigree(ids, sire, dam)
    A = HSquared._numerator_relationship(ped)
    Ainv = Matrix(pedigree_inverse(ids, sire, dam))
    g = [3, 4, 5]

    function dense_single_step_H_oracle(A, G, rows)
        idx = collect(rows)
        other = setdiff(1:size(A, 1), idx)
        A22 = Matrix{Float64}(A[idx, idx])
        A22inv = inv(Symmetric(A22))
        Gmat = Matrix{Float64}(G)
        Δ = Gmat .- A22
        H = Matrix{Float64}(A)
        H[other, other] = A[other, other] .+
                          A[other, idx] * A22inv * Δ * A22inv * A[idx, other]
        H[other, idx] = A[other, idx] * A22inv * Gmat
        H[idx, other] = Gmat * A22inv * A[idx, other]
        H[idx, idx] = Gmat
        return H
    end

    # the critical distinction: A22^-1 = inv(A[g,g]) is NOT the submatrix (A^-1)[g,g]
    A22inv = inv(Symmetric(A[g, g]))
    @test A22inv[1, 1] ≈ 11 / 6 atol = 1e-10
    @test Ainv[g, g][1, 1] ≈ 2.5 atol = 1e-10
    @test !isapprox(A22inv[1, 1], Ainv[g, g][1, 1]; atol = 1e-6)

    # reduction: G = A22  =>  H^-1 = A^-1 exactly
    Hred = HSquared._single_step_Hinv(Ainv, A, A[g, g], g)
    @test maximum(abs.(Hred .- Ainv)) < 1e-10

    # locality: only the (g,g) block changes for a generic G
    Gtest = A[g, g] + 0.1 * I
    H2 = HSquared._single_step_Hinv(Ainv, A, Gtest, g)
    nong = setdiff(1:5, g)
    @test maximum(abs.(H2[nong, :] .- Ainv[nong, :])) < 1e-12
    @test maximum(abs.(H2[:, nong] .- Ainv[:, nong])) < 1e-12
    @test maximum(abs.(H2 .- transpose(H2))) < 1e-12              # symmetry
    H_oracle = dense_single_step_H_oracle(A, Gtest, g)
    @test maximum(abs.(H_oracle .- transpose(H_oracle))) < 1e-12
    @test H_oracle[g, g] ≈ Gtest atol = 1e-12
    @test H2 * H_oracle ≈ Matrix(1.0I, 5, 5) atol = 1e-10
    @test H_oracle * H2 ≈ Matrix(1.0I, 5, 5) atol = 1e-10
    @test H2 ≈ inv(Symmetric(H_oracle)) atol = 1e-10

    # scattered (non-trailing) genotyped rows
    gs = [1, 3, 5]; nongs = setdiff(1:5, gs)
    Gs = A[gs, gs] + 0.1 * I
    Hs = HSquared._single_step_Hinv(Ainv, A, Gs, gs)
    @test maximum(abs.(Hs[nongs, :] .- Ainv[nongs, :])) < 1e-12
    Hs_oracle = dense_single_step_H_oracle(A, Gs, gs)
    @test Hs * Hs_oracle ≈ Matrix(1.0I, 5, 5) atol = 1e-10
    @test Hs_oracle * Hs ≈ Matrix(1.0I, 5, 5) atol = 1e-10

    # singular raw genomic G throws unless blended/ridged
    G3 = genomic_relationship_matrix([0.0 1 2; 2 1 0; 1 1 1])     # 3x3, rank-deficient
    @test_throws ArgumentError HSquared._single_step_Hinv(Ainv, A, G3, g)
    @test all(isfinite, HSquared._single_step_Hinv(Ainv, A, G3, g; blend_weight = 0.1))

    # dimension guard: G size must match the genotyped count
    @test_throws ArgumentError HSquared._single_step_Hinv(Ainv, A, A[g, g], [3, 4])
end

@testset "Phase 2 single-step fitting (public Hinv + fit)" begin
    ids = [1, 2, 3, 4, 5]; sire = [0, 0, 1, 1, 3]; dam = [0, 0, 2, 2, 4]
    ped = normalize_pedigree(ids, sire, dam)
    A = HSquared._numerator_relationship(ped)
    Ainv = Matrix(pedigree_inverse(ids, sire, dam))
    g = [3, 4, 5]
    y = [10.0, 12.0, 11.0, 9.0, 13.0]; X = ones(5, 1); Z = Matrix(1.0I, 5, 5)

    # public wrapper delegates to the internal constructor
    Hinv = single_step_inverse(Ainv, A, A[g, g] + 0.1 * I, g)
    @test Hinv == HSquared._single_step_Hinv(Ainv, A, A[g, g] + 0.1 * I, g)
    # reduction: G = A22 ⇒ H⁻¹ = A⁻¹
    @test single_step_inverse(Ainv, A, A[g, g], g) ≈ Ainv atol = 1e-10

    # fit_single_step at G = A22 reproduces the pedigree animal model (supplied variance)
    fs = fit_single_step(y, X, Z, Ainv, A, A[g, g], g, 1.0, 1.5)
    ped_fit = fit_gblup(y, X, Z, Ainv, 1.0, 1.5)
    @test breeding_values(fs).values ≈ breeding_values(ped_fit).values atol = 1e-9

    # fit_single_step with a genomic block uses the single-step H-inverse
    Hg = single_step_inverse(Ainv, A, A[g, g] + 0.1 * I, g)
    fs2 = fit_single_step(y, X, Z, Ainv, A, A[g, g] + 0.1 * I, g, 1.0, 1.5)
    direct = fit_gblup(y, X, Z, Hg, 1.0, 1.5)
    @test breeding_values(fs2).values ≈ breeding_values(direct).values atol = 1e-10

    # REML variant at G = A22 reproduces the pedigree REML optimum
    fsr = fit_single_step_reml(y, X, Z, Ainv, A, A[g, g], g; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    ped_reml = fit_ai_reml(animal_model_spec(y, X, Z, Ainv; method = :REML);
                           initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test fsr isa AnimalModelFit
    @test fsr.converged == ped_reml.converged                                   # same optimizer state
    @test fsr.likelihood.loglik ≈ ped_reml.likelihood.loglik rtol = 1e-6        # identical REML objective
    @test fsr.variance_components.sigma_a2 ≈ ped_reml.variance_components.sigma_a2 rtol = 1e-5 atol = 1e-7
    @test fsr.variance_components.sigma_e2 ≈ ped_reml.variance_components.sigma_e2 rtol = 1e-5

    # guards delegate to the constructor
    @test_throws ArgumentError single_step_inverse(Ainv, A, A[g, g], [3, 4])
    @test_throws ArgumentError fit_single_step(y, X, Z, Ainv, A, genomic_relationship_matrix([0.0 1 2; 2 1 0; 1 1 1]), g, 1.0, 1.5)  # singular raw G
end

@testset "Phase 2 metafounder single-step H^Gamma bridge primitive" begin
    ids = [1, 2, 3, 4, 5]; sire = [0, 0, 1, 1, 3]; dam = [0, 0, 2, 2, 4]
    ped = normalize_pedigree(ids, sire, dam)
    needs = [ped.sire[i] == 0 || ped.dam[i] == 0 for i in 1:length(ped)]
    group = [needs[i] ? "base" : "0" for i in 1:length(ped)]
    A = additive_relationship(ped)
    Ainv = Matrix(pedigree_inverse(ped))
    g = [3, 4, 5]
    y = [10.0, 12.0, 11.0, 9.0, 13.0]; X = ones(5, 1); Z = Matrix(1.0I, 5, 5)

    # Gamma = 0 reduction: H^Gamma is the ordinary pedigree single-step H.
    @test metafounder_single_step_inverse(ped, group, zeros(1, 1), A[g, g], g) ≈
          single_step_inverse(Ainv, A, A[g, g], g) atol = 1e-10

    Γ = fill(0.35, 1, 1)
    Aγ = metafounder_relationship(ped, group, Γ)
    Aγinv = metafounder_relationship_inverse(ped, group, Γ)
    Gγ = Aγ[g, g] + 0.1 * I
    Hγ = metafounder_single_step_inverse(ped, group, Γ, Gγ, g)
    @test Hγ ≈ single_step_inverse(Aγinv, Aγ, Gγ, g) atol = 1e-10
    @test maximum(abs.(Hγ .- transpose(Hγ))) < 1e-12
    @test !isapprox(Hγ, single_step_inverse(Ainv, A, Gγ, g); atol = 1e-6)

    # Supplied-variance and REML wrappers delegate to the H^Gamma precision path.
    fit = fit_metafounder_single_step(y, X, Z, ped, group, Γ, Gγ, g, 1.0, 1.5)
    direct = fit_gblup(y, X, Z, Hγ, 1.0, 1.5; ids = ped.ids)
    @test breeding_values(fit).values ≈ breeding_values(direct).values atol = 1e-10

    reml = fit_metafounder_single_step_reml(y, X, Z, ped, group, zeros(1, 1), A[g, g], g;
                                            initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    ordinary = fit_single_step_reml(y, X, Z, Ainv, A, A[g, g], g;
                                    initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test reml.likelihood.loglik ≈ ordinary.likelihood.loglik rtol = 1e-6
    @test reml.variance_components.sigma_a2 ≈ ordinary.variance_components.sigma_a2 rtol = 1e-5 atol = 1e-7
    @test reml.variance_components.sigma_e2 ≈ ordinary.variance_components.sigma_e2 rtol = 1e-5

    # Nonzero-Gamma REML results still use the standard bridge-facing
    # AnimalModelFit payload: no H^Gamma-specific extractor branch is needed.
    y_bridge = [8.0, 13.0, 12.0, 7.0, 15.0]
    reml_hgamma = fit_metafounder_single_step_reml(y_bridge, X, Z, ped, group, Γ, Gγ, g;
                                                   initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test reml_hgamma.converged
    @test reml_hgamma.variance_components.sigma_a2 > 0
    @test reml_hgamma.variance_components.sigma_e2 > 0
    pev_dense = prediction_error_variance(reml_hgamma; method = :dense)
    pev_selinv = prediction_error_variance(reml_hgamma; method = :selinv)
    rel_dense = reliability(reml_hgamma; method = :dense)
    rel_selinv = reliability(reml_hgamma; method = :selinv)
    @test pev_dense.ids == ped.ids
    @test pev_selinv.ids == ped.ids
    @test pev_selinv.values ≈ pev_dense.values atol = 1e-10
    @test rel_dense.ids == ped.ids
    @test rel_selinv.ids == ped.ids
    @test rel_selinv.values ≈ rel_dense.values atol = 1e-10
    @test all(isfinite, rel_selinv.values)
    @test all(0 .<= rel_selinv.values .<= 1)

    payload = result_payload(reml_hgamma)
    @test propertynames(payload) == (
        :variance_components,
        :heritability,
        :breeding_values,
        :fixed_effects,
        :random_effects,
        :loglik,
        :df,
        :nobs,
        :predictions,
        :prediction_error_variance,
        :reliability,
        :diagnostics,
        :converged,
    )
    @test payload.breeding_values.ids == ped.ids
    @test payload.random_effects.animal.ids == ped.ids
    @test payload.prediction_error_variance.ids == ped.ids
    @test payload.prediction_error_variance.values ≈ pev_selinv.values atol = 1e-10
    @test payload.reliability.ids == ped.ids
    @test payload.reliability.values ≈ rel_selinv.values atol = 1e-10
    @test payload.diagnostics.converged
    @test payload.diagnostics.method == :REML
    @test payload.diagnostics.dense_validation_path == false
    @test payload.converged

    diagnostics = fit_diagnostics(reml_hgamma)
    @test diagnostics.engine == :julia
    @test diagnostics.result_type == :animal_model_fit
    @test diagnostics.target == :ai_reml
    @test diagnostics.method == :REML
    @test diagnostics.family == :gaussian
    @test diagnostics.converged
    @test diagnostics.sparse_mme_path
    @test diagnostics.variance_components_source == :estimated_ai_reml

    @test_throws ArgumentError metafounder_single_step_inverse(ped, group, zeros(1, 1), A[g, g], [3, 4])
    @test_throws ArgumentError metafounder_single_step_inverse(ped, group, Γ, genomic_relationship_matrix([0.0 1 2; 2 1 0; 1 1 1]), g)
end

@testset "Phase 2 GBLUP REML variance-component estimation" begin
    # the existing REML optimizers estimate genomic variance components on a Ginv spec
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 2; 1 0 2; 2 1 1]   # 6 animals x 3 markers
    y = [10.0, 12.0, 11.0, 9.0, 13.0, 10.5]
    X = ones(6, 1); Z = Matrix(1.0I, 6, 6)
    G = genomic_relationship_matrix(M)
    Ginv = genomic_relationship_inverse(G; ridge = 0.05)
    spec = animal_model_spec(y, X, Z, Ginv; method = :REML)

    ai = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    nm = fit_sparse_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test ai isa AnimalModelFit
    @test ai.target == :ai_reml
    @test ai.converged
    @test ai.variance_components.sigma_a2 > 0
    @test ai.variance_components.sigma_e2 > 0
    # AI-REML and NelderMead reach the same genomic REML optimum
    @test ai.likelihood.loglik ≈ nm.likelihood.loglik rtol = 1e-5
    @test ai.variance_components.sigma_a2 ≈ nm.variance_components.sigma_a2 rtol = 2e-2
    @test ai.variance_components.sigma_e2 ≈ nm.variance_components.sigma_e2 rtol = 2e-2

    # GBLUP at the REML-estimated variance components reproduces the REML breeding values
    res = fit_gblup(y, X, Z, Ginv,
                    ai.variance_components.sigma_a2, ai.variance_components.sigma_e2)
    @test breeding_values(res).values ≈ breeding_values(ai).values atol = 1e-8

    # target dispatch reaches the same optimum from a different start
    t = fit_animal_model(spec; target = :ai_reml, initial = (sigma_a2 = 0.5, sigma_e2 = 0.5))
    @test t.target == :ai_reml
    @test t.likelihood.loglik ≈ ai.likelihood.loglik rtol = 1e-5
end

@testset "Phase 2 GBLUP/SNP-BLUP REML convenience (variance-component estimation)" begin
    # one-call genomic/marker fitting that ESTIMATES the variance components by REML
    # (closes the supplied-variance-only limitation of fit_gblup / fit_snp_blup).
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 2; 1 0 2; 2 1 1]   # 6 animals x 3 markers
    y = [10.0, 12.0, 11.0, 9.0, 13.0, 10.5]
    X = ones(6, 1); Z = Matrix(1.0I, 6, 6)
    G = genomic_relationship_matrix(M)
    Ginv = genomic_relationship_inverse(G; ridge = 0.05)
    spec = animal_model_spec(y, X, Z, Ginv; method = :REML)
    ai = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))

    # fit_gblup_reml estimates (σ²_g, σ²_e) on the Ginv spec == generic AI-REML
    g = fit_gblup_reml(y, X, Z, Ginv; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test g isa AnimalModelFit
    @test g.converged
    @test g.variance_components.sigma_a2 ≈ ai.variance_components.sigma_a2 rtol = 1e-6
    @test g.variance_components.sigma_e2 ≈ ai.variance_components.sigma_e2 rtol = 1e-6
    @test breeding_values(g).values ≈ breeding_values(ai).values atol = 1e-8

    # fit_snp_blup_reml estimates σ²_g and returns marker effects + GEBVs
    s = fit_snp_blup_reml(y, X, M; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test s.converged
    @test s.sigma_g2 > 0 && s.sigma_e2 > 0
    @test length(s.marker_effects) == 3
    @test length(s.gebv) == 6
    # the REML wrapper reproduces supplied-variance SNP-BLUP at the ESTIMATED variances
    sup = fit_snp_blup(y, X, M, s.sigma_g2, s.sigma_e2)
    @test sup.gebv ≈ s.gebv atol = 1e-8
    @test sup.marker_effects ≈ s.marker_effects atol = 1e-8

    # guards inherited from the REML core
    @test_throws ArgumentError fit_gblup_reml(y, X, Z, Ginv; initial = (sigma_a2 = -1.0, sigma_e2 = 1.0))
    @test_throws ArgumentError fit_snp_blup_reml(y, X, M; initial = (sigma_a2 = -1.0, sigma_e2 = 1.0))
end

@testset "Phase 1 variance-component covariance and heritability interval" begin
    # standard-normal quantile (Acklam) against known values
    @test HSquared._standard_normal_quantile(0.975) ≈ 1.959963985 atol = 1e-6
    @test HSquared._standard_normal_quantile(0.95) ≈ 1.644853627 atol = 1e-6
    @test HSquared._standard_normal_quantile(0.995) ≈ 2.575829304 atol = 1e-6
    @test HSquared._standard_normal_quantile(0.5) ≈ 0.0 atol = 1e-9
    @test_throws ArgumentError HSquared._standard_normal_quantile(0.0)
    @test_throws ArgumentError HSquared._standard_normal_quantile(1.0)

    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X = ones(8, 1); Z = sparse(1.0I, 8, 8)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    fit = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    sa2 = fit.variance_components.sigma_a2; se2 = fit.variance_components.sigma_e2

    # the AI information matrix matches an independent finite-difference Hessian of
    # the REML log-likelihood (observed information) to ~8% on this fixture
    info = HSquared._reml_information_matrix(spec, sa2, se2)
    ll(a, e) = sparse_reml_loglik(spec, a, e).loglik
    hh = 1e-4
    faa = (ll(sa2 + hh, se2) - 2ll(sa2, se2) + ll(sa2 - hh, se2)) / hh^2
    fee = (ll(sa2, se2 + hh) - 2ll(sa2, se2) + ll(sa2, se2 - hh)) / hh^2
    fae = (ll(sa2 + hh, se2 + hh) - ll(sa2 + hh, se2 - hh) -
           ll(sa2 - hh, se2 + hh) + ll(sa2 - hh, se2 - hh)) / (4hh^2)
    Hobs = -[faa fae; fae fee]
    @test isapprox(Matrix(info), Hobs; rtol = 0.12)

    # variance-component covariance / standard errors
    cov = variance_component_covariance(fit)
    @test cov ≈ transpose(cov) atol = 1e-12
    @test cov[1, 1] > 0 && cov[2, 2] > 0
    ses = variance_component_standard_errors(fit)
    @test ses.sigma_a2 ≈ sqrt(cov[1, 1]) atol = 1e-10
    @test ses.sigma_e2 ≈ sqrt(cov[2, 2]) atol = 1e-10

    # heritability SE matches a direct delta computation
    denom = (sa2 + se2)^2
    g = [se2 / denom, -sa2 / denom]
    @test heritability_standard_error(fit) ≈ sqrt(dot(g, cov * g)) atol = 1e-10

    # logit-delta interval stays in (0, 1), contains the estimate, and nests by level
    ci95 = heritability_interval(fit; level = 0.95)
    ci80 = heritability_interval(fit; level = 0.80)
    @test ci95.heritability ≈ heritability(fit)
    @test 0 < ci95.lower < ci95.heritability < ci95.upper < 1
    @test ci95.lower < ci80.lower && ci80.upper < ci95.upper        # 95% ⊃ 80%
    @test ci95.se ≈ heritability_standard_error(fit)

    # profile-likelihood interval (method = :profile), an alternative to logit-delta
    @test heritability_interval(fit).method == :delta                 # default unchanged
    h2hat = heritability(fit)
    llmax = HSquared._profile_reml_loglik(spec, h2hat)
    # the profile maximum over total variance at ĥ² recovers the fitted REML optimum
    @test llmax ≈ sparse_reml_loglik(spec, sa2, se2).loglik atol = 1e-4
    # and is an upper envelope of any fixed-total-variance slice at the same ratio
    @test llmax ≥ sparse_reml_loglik(spec, h2hat * 3.0, (1 - h2hat) * 3.0).loglik - 1e-8
    pci95 = heritability_interval(fit; level = 0.95, method = :profile)
    pci50 = heritability_interval(fit; level = 0.50, method = :profile)
    @test pci95.method == :profile
    @test pci95.heritability ≈ h2hat
    @test 0 < pci95.lower < h2hat < pci95.upper < 1
    @test pci95.lower <= pci50.lower && pci50.upper <= pci95.upper     # 95% ⊇ 50% (weak; both clamp here)
    # This tiny n=8 fixture has a very flat REML profile in h²: the maximum
    # deviance over (0,1) stays below even the 50% χ²₁ threshold, so the profile
    # interval correctly CLAMPS to the (1e-6, 1-1e-6) search bounds — the data
    # barely constrain h². Verify both the flatness and the resulting clamp.
    maxdev = maximum(2 * (llmax - HSquared._profile_reml_loglik(spec, h)) for h in 0.01:0.01:0.99)
    @test maxdev < HSquared._standard_normal_quantile(0.75)^2          # below the 50% threshold
    @test pci95.lower ≈ 1e-6 atol = 1e-9
    @test pci95.upper ≈ 1 - 1e-6 atol = 1e-9
    # The LRT-inversion root-finder itself, on a synthetic deviance with known
    # crossings at 0.3 and 0.7 (target(h) = 10(h-0.5)² − 0.4):
    synth(h) = 10 * (h - 0.5)^2 - 0.4
    @test HSquared._profile_root(synth, 1e-6, 0.5) ≈ 0.3 atol = 1e-6
    @test HSquared._profile_root(synth, 1 - 1e-6, 0.5) ≈ 0.7 atol = 1e-6
    @test HSquared._profile_root(h -> -1.0, 1e-6, 0.5) == 1e-6          # never crosses -> clamps
    @test_throws ArgumentError heritability_interval(fit; method = :bogus)

    # guards: level range and REML-only
    @test_throws ArgumentError heritability_interval(fit; level = 1.5)
    ml = fit_variance_components(animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :ML))
    @test_throws ArgumentError variance_component_covariance(ml)

    # works on a genomic REML fit too (interval stays in (0, 1))
    M = [0.0 1 2; 2 1 0; 1 1 1; 0 2 2; 1 0 2; 2 1 1]
    Ginv = genomic_relationship_inverse(genomic_relationship_matrix(M); ridge = 0.05)
    gspec = animal_model_spec([10.0, 12.0, 11.0, 9.0, 13.0, 10.5],
                              ones(6, 1), Matrix(1.0I, 6, 6), Ginv)
    gfit = fit_ai_reml(gspec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    gci = heritability_interval(gfit)
    @test 0 < gci.lower < gci.upper < 1

    # variance_component_interval applies UNCHANGED to a genomic GBLUP / supplied-Ginv
    # REML fit (the profiler reads only the spec via sparse_reml_loglik); on a genomic
    # spec sigma_a2 is the GENOMIC additive variance, conditional on the supplied Ginv.
    gvc = variance_components(gfit)
    gsa2ci = variance_component_interval(gfit; level = 0.95)
    gsa2ci50 = variance_component_interval(gfit; level = 0.50)
    @test gsa2ci.method == :profile
    @test gsa2ci.sigma_a2 ≈ gvc.sigma_a2
    @test (gsa2ci.lower ≤ gsa2ci.sigma_a2 ≤ gsa2ci.upper) ||
          gsa2ci.lower_clamped || gsa2ci.upper_clamped          # brackets or self-describes
    @test gsa2ci50.lower ≥ gsa2ci.lower && gsa2ci50.upper ≤ gsa2ci.upper   # 95% ⊇ 50%
    @test gsa2ci.lower_clamped isa Bool && gsa2ci.upper_clamped isa Bool
    # the profile max over sigma_e2 at σ̂²a recovers the fitted genomic REML optimum
    @test HSquared._profile_reml_loglik_sigma_a2(gspec, gsa2ci.sigma_a2) ≈
          sparse_reml_loglik(gspec, gvc.sigma_a2, gvc.sigma_e2).loglik atol = 1e-4
    # the genomic convenience entry point flows through end-to-end
    gbci = variance_component_interval(fit_gblup_reml(gspec.y, gspec.X, gspec.Z, Ginv))
    @test gbci.method == :profile && gbci.lower_clamped isa Bool

    # sigma_a2 profile-LRT interval (variance_component_interval): the
    # variance-component companion of the h² profile — fixes sigma_a2 and profiles
    # sigma_e2 (the nuisance). This tiny n=8 fixture has a flat REML surface, so
    # endpoints may clamp; these assertions hold whether clamped or not.
    sa2ci95 = variance_component_interval(fit; level = 0.95)
    sa2ci50 = variance_component_interval(fit; level = 0.50)
    @test sa2ci95.method == :profile
    @test sa2ci95.sigma_a2 ≈ sa2
    @test sa2ci95.lower ≤ sa2 ≤ sa2ci95.upper                              # brackets the estimate
    @test sa2ci50.lower ≥ sa2ci95.lower && sa2ci50.upper ≤ sa2ci95.upper   # 95% ⊇ 50%
    @test sa2ci95.lower_clamped isa Bool && sa2ci95.upper_clamped isa Bool
    # the profile maximum over sigma_e2 at σ̂²a recovers the fitted REML optimum and
    # is an upper envelope of any fixed-sigma_e2 slice at the same sigma_a2
    llmax_a = HSquared._profile_reml_loglik_sigma_a2(spec, sa2)
    @test llmax_a ≈ sparse_reml_loglik(spec, sa2, se2).loglik atol = 1e-4
    @test llmax_a ≥ sparse_reml_loglik(spec, sa2, se2 * 3.0).loglik - 1e-8
    # guards: level range, method, and REML-only (ml is the ML fit above)
    @test_throws ArgumentError variance_component_interval(fit; level = 1.5)
    @test_throws ArgumentError variance_component_interval(fit; method = :bogus)
    @test_throws ArgumentError variance_component_interval(ml)
end

@testset "Phase 1 parametric-bootstrap variance-component interval (C6)" begin
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X = ones(8, 1); Z = sparse(1.0I, 8, 8)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    fit = fit_sparse_reml(spec)
    sa2 = fit.variance_components.sigma_a2; se2 = fit.variance_components.sigma_e2
    h2 = sa2 / (sa2 + se2)

    bs = bootstrap_variance_component_interval(fit; n_boot = 200, rng = MersenneTwister(20260622))
    # point passthrough + shape
    @test bs.sigma_a2 == sa2 && bs.sigma_e2 == se2 && bs.heritability == h2
    @test bs.method === :parametric_bootstrap_percentile && bs.level == 0.95 && bs.n_boot == 200
    # bracketing (≤: the tiny-n REML surface is flat, so an endpoint may sit at the
    # estimate) + non-degenerate + h² CI in (0,1)
    @test bs.sigma_a2_ci.lower ≤ sa2 ≤ bs.sigma_a2_ci.upper && bs.sigma_a2_ci.lower < bs.sigma_a2_ci.upper
    @test bs.sigma_e2_ci.lower ≤ se2 ≤ bs.sigma_e2_ci.upper && bs.sigma_e2_ci.lower < bs.sigma_e2_ci.upper
    @test bs.heritability_ci.lower ≤ h2 ≤ bs.heritability_ci.upper
    # h² CI lies in the CLOSED [0,1]: this tiny-n fixture has σ̂²a on the boundary
    # (≈6e-10), so bootstrap replicates legitimately hit σ²a_b→0 (h²→0) and σ²e_b→0
    # (h²→1) — an honest reflection of boundary uncertainty, not a fabricated range.
    @test 0 ≤ bs.heritability_ci.lower ≤ bs.heritability_ci.upper ≤ 1
    # n_converged accounting (dropped refits surfaced, not hidden)
    @test 0 < bs.n_converged ≤ 200
    @test length(bs.replicates.sigma_a2) == bs.n_converged
    @test length(bs.replicates.sigma_e2) == bs.n_converged
    @test length(bs.replicates.heritability) == bs.n_converged
    # determinism: same seed → byte-identical; different seed → different draws
    bs2 = bootstrap_variance_component_interval(fit; n_boot = 200, rng = MersenneTwister(20260622))
    @test bs.sigma_a2_ci == bs2.sigma_a2_ci && bs.replicates.sigma_a2 == bs2.replicates.sigma_a2
    bs3 = bootstrap_variance_component_interval(fit; n_boot = 200, rng = MersenneTwister(99))
    @test bs.replicates.sigma_a2 != bs3.replicates.sigma_a2
    # monotone in level (same seed ⇒ same replicates, wider percentile): 0.80 ⊆ 0.99
    lo80 = bootstrap_variance_component_interval(fit; n_boot = 200, level = 0.80, rng = MersenneTwister(20260622))
    hi99 = bootstrap_variance_component_interval(fit; n_boot = 200, level = 0.99, rng = MersenneTwister(20260622))
    @test hi99.sigma_a2_ci.lower ≤ lo80.sigma_a2_ci.lower && lo80.sigma_a2_ci.upper ≤ hi99.sigma_a2_ci.upper
    @test hi99.heritability_ci.lower ≤ lo80.heritability_ci.lower && lo80.heritability_ci.upper ≤ hi99.heritability_ci.upper
    # estimator = :ai_reml path runs + brackets
    bsa = bootstrap_variance_component_interval(fit; n_boot = 120, estimator = :ai_reml, rng = MersenneTwister(7))
    @test bsa.sigma_a2_ci.lower ≤ sa2 ≤ bsa.sigma_a2_ci.upper && bsa.n_converged > 0
    # percentile contract: endpoints == the in-package type-7 `_empirical_upper_quantile`
    @test bs.sigma_a2_ci.lower == HSquared._empirical_upper_quantile(bs.replicates.sigma_a2, (1 - bs.level) / 2)
    @test bs.sigma_a2_ci.upper == HSquared._empirical_upper_quantile(bs.replicates.sigma_a2, (1 + bs.level) / 2)
    # guards
    @test_throws ArgumentError bootstrap_variance_component_interval(fit; level = 1.5)
    @test_throws ArgumentError bootstrap_variance_component_interval(fit; n_boot = 0)
    @test_throws ArgumentError bootstrap_variance_component_interval(fit; estimator = :bogus)
    ml = fit_variance_components(animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :ML))
    @test_throws ArgumentError bootstrap_variance_component_interval(ml)   # REML-only

    # V1-HERIT-CI row now records the bootstrap cross-check
    hci = only(r for r in validation_status() if r.id == "V1-HERIT-CI")
    @test occursin("bootstrap_variance_component_interval", hci.evidence)
end

@testset "Phase 3 repeatability / permanent-environment MME (supplied variance)" begin
    Ainv = pedigree_inverse([1, 2, 3], [0, 0, 1], [0, 0, 2])
    Z = [1.0 0 0; 1 0 0; 0 1 0; 0 1 0; 0 0 1]   # 5 records; animals 1 & 2 repeated
    y = [10.0, 11.0, 12.0, 13.0, 9.0]; X = ones(5, 1)
    sa2 = 1.0; spe2 = 0.5; se2 = 2.0
    r = repeatability_mme(y, X, Z, Ainv, sa2, spe2, se2)

    # pinned hand values
    @test r.beta ≈ [11.0] atol = 1e-8
    @test r.animal_effects.values ≈ [-0.4, 0.4, -1 / 3] atol = 1e-8
    @test r.permanent_effects.values ≈ [-1 / 30, 11 / 30, -1 / 3] atol = 1e-8
    @test r.variance_components == (sigma_a2 = 1.0, sigma_pe2 = 0.5, sigma_e2 = 2.0)

    # independent marginal-GLS cross-check of the a and pe BLUPs
    A = inv(Symmetric(Matrix(Ainv)))
    V = sa2 .* (Z * A * transpose(Z)) .+ spe2 .* (Z * transpose(Z)) .+ se2 .* Matrix(1.0I, 5, 5)
    bg = (transpose(X) * (V \ X)) \ (transpose(X) * (V \ y))
    resid = y .- X * bg
    ag = sa2 .* A * transpose(Z) * (V \ resid)
    pg = spe2 .* (transpose(Z) * (V \ resid))
    @test maximum(abs.(r.beta .- bg)) < 1e-9
    @test maximum(abs.(r.animal_effects.values .- ag)) < 1e-9
    @test maximum(abs.(r.permanent_effects.values .- pg)) < 1e-9

    # reduction: as sigma_pe2 -> 0 the additive effects approach the animal model
    animal_ebv = breeding_values(henderson_mme(animal_model_spec(y, X, Z, Ainv), sa2, se2)).values
    rr = repeatability_mme(y, X, Z, Ainv, sa2, 1e-8, se2)
    @test maximum(abs.(rr.animal_effects.values .- animal_ebv)) < 1e-6

    # guards
    @test_throws ArgumentError repeatability_mme(y, X, Z, Ainv, -1.0, spe2, se2)
    @test_throws ArgumentError repeatability_mme(y, X, Z, Ainv, sa2, -1.0, se2)
    @test_throws ArgumentError repeatability_mme(y, X, Z[:, 1:2], Ainv, sa2, spe2, se2)
end

@testset "Phase 3 repeatability t confidence interval (delta method)" begin
    # The interval FUNCTION is RNG-free/deterministic; only this test FIXTURE is
    # seeded (the repeatability model needs genuine independent pe/e variation,
    # which a hand-pattern can't supply without collapsing the σpe/σe split).
    rng = MersenneTwister(20260618)
    nsire, ndam, noff, reps = 8, 16, 40, 3
    sids = ["s$i" for i in 1:nsire]; dids = ["d$i" for i in 1:ndam]; oids = ["o$i" for i in 1:noff]
    ids = vcat(sids, dids, oids)
    sire = vcat(fill("0", nsire + ndam), [sids[((i - 1) % nsire) + 1] for i in 1:noff])
    dam = vcat(fill("0", nsire + ndam), [dids[((i - 1) % ndam) + 1] for i in 1:noff])
    ped = normalize_pedigree(ids, sire, dam)
    Ainv = pedigree_inverse(ped)
    A = Matrix(inv(Symmetric(Matrix(Ainv)))); q = length(ped.ids)
    LA = cholesky(Symmetric(A)).L
    a = (LA * randn(rng, q)) .* sqrt(1.0)        # σ²a = 1.0
    pe = randn(rng, q) .* sqrt(0.6)              # σ²pe = 0.6
    n = q * reps; X = ones(n, 1); Z = zeros(n, q); y = zeros(n)
    for an in 1:q, k in 1:reps
        row = (an - 1) * reps + k
        Z[row, an] = 1.0
        y[row] = 5.0 + a[an] + pe[an] + sqrt(1.4) * randn(rng)   # σ²e = 1.4
    end

    ci = repeatability_interval(y, X, Z, Ainv; initial = (sigma_a2 = 1.0, sigma_pe2 = 1.0, sigma_e2 = 1.0))
    @test 0 < ci.lower < ci.repeatability < ci.upper < 1     # valid bracketing (0,1) interval
    @test ci.level == 0.95
    @test ci.se > 0
    fit = fit_repeatability_reml(y, X, Z, Ainv; initial = (sigma_a2 = 1.0, sigma_pe2 = 1.0, sigma_e2 = 1.0))
    @test ci.repeatability ≈ fit.repeatability               # point estimate matches the fit
    # higher confidence ⇒ wider interval
    # (same explicit start as `ci`: the REML surface is flat in the sigma_a2/sigma_pe2
    # split, so a different start (the scale-aware default, #413) stops at a different
    # point and the widths would not be comparable)
    unit = (sigma_a2 = 1.0, sigma_pe2 = 1.0, sigma_e2 = 1.0)
    ci90 = repeatability_interval(y, X, Z, Ainv; level = 0.90, initial = unit)
    ci99 = repeatability_interval(y, X, Z, Ainv; level = 0.99, initial = unit)
    @test ci99.lower < ci90.lower && ci99.upper > ci90.upper
    # guard
    @test_throws ArgumentError repeatability_interval(y, X, Z, Ainv; level = 1.5)
end

@testset "Phase 3 repeatability REML (variance-component estimation)" begin
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    A = inv(Symmetric(Matrix(Ainv)))
    Z = zeros(8, 4)
    for (rec, an) in enumerate([1, 1, 2, 2, 3, 3, 4, 4]); Z[rec, an] = 1.0; end
    y = [14.0, 13.0, 6.9, 6.1, 12.1, 11.5, 8.9, 8.5]; X = ones(8, 1)

    # (1) dense 2-RE REML loglik reduces to the animal-model REML (up to a constant) when sigma_pe2 = 0
    spec = animal_model_spec(y, X, sparse(Z), sparse(Matrix(Ainv)); method = :REML)
    d = HSquared._repeatability_dense(y, X, Z, A, 1.0, 0.0, 2.0)[1] -
        HSquared._repeatability_dense(y, X, Z, A, 2.0, 0.0, 1.0)[1]
    s = sparse_reml_loglik(spec, 1.0, 2.0).loglik - sparse_reml_loglik(spec, 2.0, 1.0).loglik
    @test d ≈ s rtol = 1e-6

    # (2) dense BLUPs at a supplied interior point equal the sparse repeatability_mme solve
    _, _, ad, pd = HSquared._repeatability_dense(y, X, Z, A, 1.0, 0.5, 2.0)
    rm = repeatability_mme(y, X, Z, Ainv, 1.0, 0.5, 2.0)
    @test maximum(abs.(ad .- rm.animal_effects.values)) < 1e-10
    @test maximum(abs.(pd .- rm.permanent_effects.values)) < 1e-10

    # (3) the REML estimator: converges, valid VCs, t and h2 in [0,1], t >= h2
    fit = fit_repeatability_reml(y, X, Z, Ainv)
    @test fit.converged
    @test fit.variance_components.sigma_a2 >= 0
    @test fit.variance_components.sigma_pe2 >= 0
    @test fit.variance_components.sigma_e2 > 0
    @test 0 <= fit.heritability <= 1
    @test 0 <= fit.repeatability <= 1
    @test fit.heritability <= fit.repeatability + 1e-10

    # (4) the optimum beats a coarse grid (near-global)
    vc = fit.variance_components
    @test all(
        HSquared._repeatability_dense(y, X, Z, A, max(vc.sigma_a2, 1e-6) * f1,
            max(vc.sigma_pe2, 1e-6) * f2, vc.sigma_e2 * f3)[1] <= fit.loglik + 1e-6
        for f1 in (0.7, 1.3), f2 in (0.7, 1.3), f3 in (0.7, 1.3)
    )

    # guards
    @test_throws ArgumentError fit_repeatability_reml(y, X, Z, Ainv;
        initial = (sigma_a2 = -1.0, sigma_pe2 = 1.0, sigma_e2 = 1.0))
    @test_throws ArgumentError fit_repeatability_reml(y, X, Z[:, 1:2], Ainv)
end

@testset "Phase 3 general two-effect MME (common environment)" begin
    # common-environment model: animal (A) + common-env group (I)
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    A = inv(Symmetric(Matrix(Ainv)))
    Z1 = Matrix(1.0I, 4, 4)                        # record -> animal
    Z2 = [1.0 0; 1 0; 0 1; 0 1]                    # record -> common-env group (2 groups)
    y = [10.0, 11.0, 9.0, 12.0]; X = ones(4, 1)
    s1 = 1.0; s2 = 0.5; se2 = 2.0
    r = two_effect_mme(y, X, Z1, Ainv, Z2, Matrix(1.0I, 2, 2), s1, s2, se2)

    # independent marginal-GLS cross-check of the two BLUPs
    V = s1 .* (Z1 * A * transpose(Z1)) .+ s2 .* (Z2 * transpose(Z2)) .+ se2 .* Matrix(1.0I, 4, 4)
    bg = (transpose(X) * (V \ X)) \ (transpose(X) * (V \ y))
    resid = y .- X * bg
    u1g = s1 .* A * transpose(Z1) * (V \ resid)
    u2g = s2 .* transpose(Z2) * (V \ resid)
    @test maximum(abs.(r.beta .- bg)) < 1e-9
    @test maximum(abs.(r.effect1.values .- u1g)) < 1e-9
    @test maximum(abs.(r.effect2.values .- u2g)) < 1e-9
    @test length(r.effect2.values) == 2           # one per common-env group

    # repeatability_mme is the Z2 = Z1, A2 = I special case (identical BLUPs)
    Zr = [1.0 0 0; 1 0 0; 0 1 0; 0 1 0; 0 0 1]; yr = [10.0, 11.0, 12.0, 13.0, 9.0]; Xr = ones(5, 1)
    Ainvr = pedigree_inverse([1, 2, 3], [0, 0, 1], [0, 0, 2])
    rep = repeatability_mme(yr, Xr, Zr, Ainvr, 1.0, 0.5, 2.0)
    gen = two_effect_mme(yr, Xr, Zr, Ainvr, Zr, Matrix(1.0I, 3, 3), 1.0, 0.5, 2.0)
    @test rep.animal_effects.values ≈ gen.effect1.values atol = 1e-10
    @test rep.permanent_effects.values ≈ gen.effect2.values atol = 1e-10

    # guards
    @test_throws ArgumentError two_effect_mme(y, X, Z1, Ainv, Z2, Matrix(1.0I, 2, 2), -1.0, s2, se2)
    @test_throws ArgumentError two_effect_mme(y, X, Z1, Ainv, Z2[:, 1:1], Matrix(1.0I, 2, 2), s1, s2, se2)
end

@testset "Phase 3 two-effect REML (common-environment / maternal estimation)" begin
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    A = inv(Symmetric(Matrix(Ainv)))
    Z = zeros(8, 4)
    for (rec, an) in enumerate([1, 1, 2, 2, 3, 3, 4, 4]); Z[rec, an] = 1.0; end
    y = [14.0, 13.0, 6.9, 6.1, 12.1, 11.5, 8.9, 8.5]; X = ones(8, 1)

    # reduction: with Z2 = Z1 and A2 = I it equals fit_repeatability_reml
    rep = fit_repeatability_reml(y, X, Z, Ainv)
    gen = fit_two_effect_reml(y, X, Z, Ainv, Z, Matrix(1.0I, 4, 4))
    @test gen.variance_components.sigma1 ≈ rep.variance_components.sigma_a2 rtol = 1e-4
    @test gen.variance_components.sigma2 ≈ rep.variance_components.sigma_pe2 atol = 1e-4
    @test gen.variance_components.sigma_e2 ≈ rep.variance_components.sigma_e2 rtol = 1e-4

    # dense loglik reduces to the animal-model REML (up to a constant) when sigma2 = 0
    spec = animal_model_spec(y, X, sparse(Z), sparse(Matrix(Ainv)); method = :REML)
    d = HSquared._two_effect_dense(y, X, Z, A, Z, Matrix(1.0I, 4, 4), 1.0, 0.0, 2.0)[1] -
        HSquared._two_effect_dense(y, X, Z, A, Z, Matrix(1.0I, 4, 4), 2.0, 0.0, 1.0)[1]
    s = sparse_reml_loglik(spec, 1.0, 2.0).loglik - sparse_reml_loglik(spec, 2.0, 1.0).loglik
    @test d ≈ s rtol = 1e-6

    # common-environment fit: converges with valid VCs and ratios in [0,1]
    Z2 = [1.0 0; 1 0; 0 1; 0 1; 1 0; 0 1; 1 0; 0 1]   # records -> 2 common-env groups
    cf = fit_two_effect_reml(y, X, Z, Ainv, Z2, Matrix(1.0I, 2, 2))
    @test cf.converged
    @test cf.variance_components.sigma1 >= 0
    @test cf.variance_components.sigma2 >= 0
    @test cf.variance_components.sigma_e2 > 0
    @test 0 <= cf.ratio1 <= 1
    @test 0 <= cf.ratio2 <= 1

    # guards
    @test_throws ArgumentError fit_two_effect_reml(y, X, Z, Ainv, Z2, Matrix(1.0I, 2, 2);
        initial = (sigma1 = -1.0, sigma2 = 1.0, sigma_e2 = 1.0))
    @test_throws ArgumentError fit_two_effect_reml(y, X, Z, Ainv, Z2[:, 1:1], Matrix(1.0I, 2, 2))
end

@testset "Phase 3 two-effect ratio interval (asymptotic delta-method)" begin
    # (A) interior common-environment dataset: BOTH ratios well-identified.
    # half-sib pedigree + a common-env grouping assigned INDEPENDENTLY of pedigree,
    # truth (sigma1,sigma2,sigma_e2) = (1.0, 0.5, 1.0).
    rng = MersenneTwister(20260701)
    sires = 20; q = 200
    sire = zeros(Int, sires + q)
    for i in 1:q; sire[sires + i] = rand(rng, 1:sires); end
    Ainv = pedigree_inverse(collect(1:(sires + q)), sire, zeros(Int, sires + q))
    A = inv(Symmetric(Matrix(Ainv))); na = size(Ainv, 1)
    g = cholesky(Symmetric(A + 1e-8I)).L * randn(rng, na)          # sigma1 = 1
    ngrp = 40; grp_eff = randn(rng, ngrp) .* sqrt(0.5)            # sigma2 = 0.5
    recs = (sires + 1):(sires + q); n = q; X = ones(n, 1)
    Z1 = zeros(n, na); Z2 = zeros(n, ngrp); y = zeros(n)
    for (r, an) in enumerate(recs)
        Z1[r, an] = 1.0; gg = rand(rng, 1:ngrp); Z2[r, gg] = 1.0
        y[r] = 3.0 + g[an] + grp_eff[gg] + randn(rng)            # sigma_e2 = 1
    end
    A2I = sparse(Matrix(1.0I, ngrp, ngrp))
    ci = two_effect_ratio_interval(y, X, sparse(Z1), Ainv, sparse(Z2), A2I)

    # brackets the point estimate; both ratios strictly inside (0,1)
    @test ci.converged
    for r in (ci.ratio1, ci.ratio2)
        @test r.boundary == false
        @test 0 < r.lower < r.estimate < r.upper < 1
        @test r.se > 0
        @test r.lower_clamped == false && r.upper_clamped == false
    end
    # point estimates equal the underlying REML fit
    fit = fit_two_effect_reml(y, X, sparse(Z1), Ainv, sparse(Z2), A2I)
    @test ci.ratio1.estimate ≈ fit.ratio1
    @test ci.ratio2.estimate ≈ fit.ratio2

    # level nesting: 99% ⊇ 95% ⊇ 90% for both ratios
    ci90 = two_effect_ratio_interval(y, X, sparse(Z1), Ainv, sparse(Z2), A2I; level = 0.90)
    ci99 = two_effect_ratio_interval(y, X, sparse(Z1), Ainv, sparse(Z2), A2I; level = 0.99)
    @test ci99.ratio1.lower < ci90.ratio1.lower && ci99.ratio1.upper > ci90.ratio1.upper
    @test ci99.ratio2.lower < ci90.ratio2.lower && ci99.ratio2.upper > ci90.ratio2.upper

    # which selection: :ratio1 computes ratio1 only, ratio2 point-only (NaN CI)
    c1 = two_effect_ratio_interval(y, X, sparse(Z1), Ainv, sparse(Z2), A2I; which = :ratio1)
    @test !isnan(c1.ratio1.lower)
    @test isnan(c1.ratio2.lower) && isnan(c1.ratio2.upper)
    @test c1.ratio2.estimate ≈ ci.ratio2.estimate

    # guards
    @test_throws ArgumentError two_effect_ratio_interval(y, X, sparse(Z1), Ainv, sparse(Z2), A2I; level = 1.5)
    @test_throws ArgumentError two_effect_ratio_interval(y, X, sparse(Z1), Ainv, sparse(Z2), A2I; which = :bogus)

    # (B) reduction: pure animal model (no common-env variance) → sigma2 → 0.
    # ratio2 must be FLAGGED at the boundary (no spurious CI); ratio1 must reduce
    # to heritability_interval on the underlying animal fit.
    rng2 = MersenneTwister(2)
    sb = 40; qb = 400
    sireb = zeros(Int, sb + qb)
    for i in 1:qb; sireb[sb + i] = rand(rng2, 1:sb); end
    Ainvb = pedigree_inverse(collect(1:(sb + qb)), sireb, zeros(Int, sb + qb))
    Ab = inv(Symmetric(Matrix(Ainvb))); nab = size(Ainvb, 1)
    gb = cholesky(Symmetric(Ab + 1e-8I)).L * randn(rng2, nab)
    recsb = (sb + 1):(sb + qb); nb = qb; Xb = ones(nb, 1)
    Zb = zeros(nb, nab); yb = zeros(nb)
    for (r, an) in enumerate(recsb); Zb[r, an] = 1.0; yb[r] = 2.0 + gb[an] + randn(rng2); end
    ngrpb = 40; grpb = rand(rng2, 1:ngrpb, nb)
    Z2b = zeros(nb, ngrpb); for r in 1:nb; Z2b[r, grpb[r]] = 1.0; end

    spec = animal_model_spec(yb, Xb, sparse(Zb), sparse(Matrix(Ainvb)); method = :REML)
    afit = fit_ai_reml(spec)
    hci = heritability_interval(afit; level = 0.95)
    cib = two_effect_ratio_interval(yb, Xb, sparse(Zb), Ainvb, sparse(Z2b),
                                    sparse(Matrix(1.0I, ngrpb, ngrpb)))
    # sigma2 collapsed → ratio2 flagged, NaN interval (not a bogus tight CI)
    @test cib.ratio2.boundary == true
    @test isnan(cib.ratio2.lower) && isnan(cib.ratio2.upper) && isnan(cib.ratio2.se)
    # ratio1 stays well-defined and reduces to the animal-model heritability interval.
    # Point matches tightly; endpoints match to a few % (FD observed information vs
    # the analytic AI matrix used by heritability_interval — same estimand, different
    # information estimator), so a realistic tol, not machine precision.
    @test cib.ratio1.boundary == false
    @test cib.ratio1.estimate ≈ heritability(afit) rtol = 1e-3
    @test cib.ratio1.lower ≈ hci.lower rtol = 0.05
    @test cib.ratio1.upper ≈ hci.upper rtol = 0.05

    # (C) fully degenerate data (no genetic, no group signal) → BOTH ratios flagged,
    # neither emits a spurious interval.
    rng3 = MersenneTwister(99)
    Ainvc = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    Zc = zeros(8, 4); for (rec, an) in enumerate([1, 1, 2, 2, 3, 3, 4, 4]); Zc[rec, an] = 1.0; end
    Z2c = [1.0 0; 1 0; 0 1; 0 1; 1 0; 0 1; 1 0; 0 1]
    yc = randn(rng3, 8) .* 0.5 .+ 10.0; Xc = ones(8, 1)
    cic = two_effect_ratio_interval(yc, Xc, Zc, Ainvc, Z2c, Matrix(1.0I, 2, 2))
    @test cic.ratio1.boundary == true && isnan(cic.ratio1.lower)
    @test cic.ratio2.boundary == true && isnan(cic.ratio2.lower)
end

@testset "Phase 3 N-effect MME + REML (arbitrary independent random effects)" begin
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    A = inv(Symmetric(Matrix(Ainv)))
    Z1 = Matrix(1.0I, 4, 4)                       # record -> animal (A-structured)
    Z2 = [1.0 0; 1 0; 0 1; 0 1]                   # record -> common-env group (I)
    y = [10.0, 11.0, 9.0, 12.0]; X = ones(4, 1)
    s1 = 1.0; s2 = 0.5; se2 = 2.0

    # K=2 MME is byte-identical to two_effect_mme (the honesty-backbone reduction)
    m = multi_effect_mme(y, X, [(Z1, Ainv), (Z2, Matrix(1.0I, 2, 2))], [s1, s2], se2)
    t = two_effect_mme(y, X, Z1, Ainv, Z2, Matrix(1.0I, 2, 2), s1, s2, se2)
    @test length(m.effects) == 2
    @test m.beta ≈ t.beta atol = 1e-12
    @test m.effects[1].values ≈ t.effect1.values atol = 1e-12
    @test m.effects[2].values ≈ t.effect2.values atol = 1e-12

    # K=3 MME: independent marginal-GLS cross-check with a second i.i.d. grouping
    Z3 = [1.0 0; 0 1; 1 0; 0 1]
    s3 = 0.7
    m3 = multi_effect_mme(y, X, [(Z1, Ainv), (Z2, Matrix(1.0I, 2, 2)), (Z3, Matrix(1.0I, 2, 2))],
                          [s1, s2, s3], se2)
    V = s1 .* (Z1 * A * transpose(Z1)) .+ s2 .* (Z2 * transpose(Z2)) .+
        s3 .* (Z3 * transpose(Z3)) .+ se2 .* Matrix(1.0I, 4, 4)
    bg = (transpose(X) * (V \ X)) \ (transpose(X) * (V \ y))
    resid = y .- X * bg
    @test m3.beta ≈ bg atol = 1e-9
    @test m3.effects[1].values ≈ s1 .* A * transpose(Z1) * (V \ resid) atol = 1e-9
    @test m3.effects[2].values ≈ s2 .* transpose(Z2) * (V \ resid) atol = 1e-9
    @test m3.effects[3].values ≈ s3 .* transpose(Z3) * (V \ resid) atol = 1e-9

    # K=1 MME reduces to the single-effect marginal-GLS animal-model solve
    m1 = multi_effect_mme(y, X, [(Z1, Ainv)], [1.0], 2.0)
    V1 = 1.0 .* (Z1 * A * transpose(Z1)) .+ 2.0 .* Matrix(1.0I, 4, 4)
    b1 = (transpose(X) * (V1 \ X)) \ (transpose(X) * (V1 \ y))
    @test m1.effects[1].values ≈ 1.0 .* A * transpose(Z1) * (V1 \ (y .- X * b1)) atol = 1e-9

    # MME guards
    @test_throws ArgumentError multi_effect_mme(y, X, [(Z1, Ainv)], [1.0, 2.0], se2)
    @test_throws ArgumentError multi_effect_mme(y, X, [(Z1, Ainv)], [-1.0], se2)
    @test_throws ArgumentError multi_effect_mme(y, X, [(Z2[:, 1:1], Matrix(1.0I, 2, 2))], [1.0], se2)

    # ---- REML ----
    Zf = zeros(8, 4)
    for (rec, an) in enumerate([1, 1, 2, 2, 3, 3, 4, 4]); Zf[rec, an] = 1.0; end
    yf = [14.0, 13.0, 6.9, 6.1, 12.1, 11.5, 8.9, 8.5]; Xf = ones(8, 1)
    Z2f = [1.0 0; 1 0; 0 1; 0 1; 1 0; 0 1; 1 0; 0 1]

    # K=2 REML byte-identical to fit_two_effect_reml on identified data
    gen2 = fit_multi_effect_reml(yf, Xf, [(Zf, Ainv), (Z2f, Matrix(1.0I, 2, 2))])
    # (explicit unit start: `fit_multi_effect_reml` starts at (1, ..., 1); the two-effect
    # default is scale-aware since #413, so the same start is passed to compare optima)
    two = fit_two_effect_reml(yf, Xf, Zf, Ainv, Z2f, Matrix(1.0I, 2, 2);
                              initial = (sigma1 = 1.0, sigma2 = 1.0, sigma_e2 = 1.0))
    @test gen2.variance_components.sigmas[1] ≈ two.variance_components.sigma1 atol = 1e-10
    @test gen2.variance_components.sigmas[2] ≈ two.variance_components.sigma2 atol = 1e-10
    @test gen2.variance_components.sigma_e2 ≈ two.variance_components.sigma_e2 atol = 1e-10

    # K=1 REML recovers the univariate fit_sparse_reml optimum
    spec1 = animal_model_spec(yf, Xf, sparse(Zf), sparse(Matrix(Ainv)); method = :REML)
    sp = fit_sparse_reml(spec1)
    g1 = fit_multi_effect_reml(yf, Xf, [(Zf, Ainv)])
    @test g1.variance_components.sigmas[1] ≈ sp.variance_components.sigma_a2 rtol = 1e-3
    @test g1.variance_components.sigma_e2 ≈ sp.variance_components.sigma_e2 rtol = 1e-3

    # K=3 REML: converges, valid components + ratios, permutation-invariant loglik
    g3 = fit_multi_effect_reml(yf, Xf, [(Zf, Ainv), (Z2f, Matrix(1.0I, 2, 2)),
                                        (Z2f, Matrix(1.0I, 2, 2))])
    @test g3.converged
    @test all(g3.variance_components.sigmas .>= 0)
    @test g3.variance_components.sigma_e2 > 0
    @test all(0 .<= g3.ratios .<= 1)
    @test length(g3.boundary) == 3
    g3p = fit_multi_effect_reml(yf, Xf, [(Z2f, Matrix(1.0I, 2, 2)), (Zf, Ainv),
                                         (Z2f, Matrix(1.0I, 2, 2))])
    @test g3.loglik ≈ g3p.loglik rtol = 1e-6

    # REML guards
    @test_throws ArgumentError fit_multi_effect_reml(yf, Xf, [(Zf, Ainv)]; initial = [1.0, 1.0, 1.0])
    @test_throws ArgumentError fit_multi_effect_reml(yf, Xf, [(Zf, Ainv)]; initial = [-1.0, 1.0])
    @test_throws ArgumentError fit_multi_effect_reml(yf, Xf, [(Zf, Ainv)]; max_dense_cells = 4)
end

@testset "Phase 3 N-effect ratio interval (asymptotic delta-method)" begin
    # (A) interior K=3 dataset: all three ratios well-identified. half-sib pedigree
    # + two common-env groupings assigned INDEPENDENTLY of pedigree; truth
    # (σ1²,σ2²,σ3²,σe²) = (1.0, 0.5, 0.4, 1.0).
    rng = MersenneTwister(20260702)
    sires = 25; q = 260
    sire = zeros(Int, sires + q)
    for i in 1:q; sire[sires + i] = rand(rng, 1:sires); end
    Ainv = pedigree_inverse(collect(1:(sires + q)), sire, zeros(Int, sires + q))
    A = inv(Symmetric(Matrix(Ainv))); na = size(Ainv, 1)
    g = cholesky(Symmetric(A + 1e-8I)).L * randn(rng, na)          # σ1² = 1
    ng2 = 40; e2 = randn(rng, ng2) .* sqrt(0.5)                    # σ2² = 0.5
    ng3 = 30; e3 = randn(rng, ng3) .* sqrt(0.4)                    # σ3² = 0.4
    recs = (sires + 1):(sires + q); n = q; X = ones(n, 1)
    Z1 = zeros(n, na); Z2 = zeros(n, ng2); Z3 = zeros(n, ng3); y = zeros(n)
    for (r, an) in enumerate(recs)
        Z1[r, an] = 1.0
        gg2 = rand(rng, 1:ng2); Z2[r, gg2] = 1.0
        gg3 = rand(rng, 1:ng3); Z3[r, gg3] = 1.0
        y[r] = 3.0 + g[an] + e2[gg2] + e3[gg3] + randn(rng)       # σe² = 1
    end
    I2 = sparse(Matrix(1.0I, ng2, ng2)); I3 = sparse(Matrix(1.0I, ng3, ng3))
    effs = [(sparse(Z1), Ainv), (sparse(Z2), I2), (sparse(Z3), I3)]
    ci = multi_effect_ratio_interval(y, X, effs)

    # brackets each point estimate; every ratio strictly inside (0,1)
    @test ci.converged
    @test length(ci.ratios) == 3
    for r in ci.ratios
        @test r.boundary == false
        @test 0 < r.lower < r.estimate < r.upper < 1
        @test r.se > 0
        @test r.lower_clamped == false && r.upper_clamped == false
    end
    # point estimates equal the underlying REML fit
    fit = fit_multi_effect_reml(y, X, effs)
    for i in 1:3
        @test ci.ratios[i].estimate ≈ fit.ratios[i]
    end

    # level nesting: 99% ⊇ 95% ⊇ 90% for every ratio
    ci90 = multi_effect_ratio_interval(y, X, effs; level = 0.90)
    ci99 = multi_effect_ratio_interval(y, X, effs; level = 0.99)
    for i in 1:3
        @test ci99.ratios[i].lower < ci90.ratios[i].lower
        @test ci99.ratios[i].upper > ci90.ratios[i].upper
    end

    # which selection: an integer index computes only that ratio; the rest are
    # point-only (NaN CI)
    c2 = multi_effect_ratio_interval(y, X, effs; which = 2)
    @test !isnan(c2.ratios[2].lower)
    @test isnan(c2.ratios[1].lower) && isnan(c2.ratios[3].lower)
    @test c2.ratios[1].estimate ≈ ci.ratios[1].estimate
    @test c2.ratios[3].estimate ≈ ci.ratios[3].estimate

    # guards
    @test_throws ArgumentError multi_effect_ratio_interval(y, X, effs; level = 1.5)
    @test_throws ArgumentError multi_effect_ratio_interval(y, X, effs; which = :bogus)
    @test_throws ArgumentError multi_effect_ratio_interval(y, X, effs; which = 4)
    @test_throws ArgumentError multi_effect_ratio_interval(y, X, effs; which = 0)

    # (B) K=2 REDUCTION: on the SAME data/effects, multi_effect_ratio_interval with
    # two effects matches two_effect_ratio_interval tightly (same FD observed
    # information, same estimand — only iteration path differs).
    eff2 = [(sparse(Z1), Ainv), (sparse(Z2), I2)]
    m2 = multi_effect_ratio_interval(y, X, eff2)
    # (explicit unit start: `multi_effect_ratio_interval` starts at (1, ..., 1); the
    # two-effect default is scale-aware since #413)
    t2 = two_effect_ratio_interval(y, X, sparse(Z1), Ainv, sparse(Z2), I2;
                                   initial = (sigma1 = 1.0, sigma2 = 1.0, sigma_e2 = 1.0))
    @test m2.ratios[1].estimate ≈ t2.ratio1.estimate rtol = 1e-6
    @test m2.ratios[2].estimate ≈ t2.ratio2.estimate rtol = 1e-6
    @test m2.ratios[1].lower ≈ t2.ratio1.lower rtol = 1e-4
    @test m2.ratios[1].upper ≈ t2.ratio1.upper rtol = 1e-4
    @test m2.ratios[2].lower ≈ t2.ratio2.lower rtol = 1e-4
    @test m2.ratios[2].upper ≈ t2.ratio2.upper rtol = 1e-4

    # (C) K=1 REDUCTION: single effect matches heritability_interval on the same
    # animal fit. Point matches tightly; endpoints to a few % (FD observed
    # information here vs the analytic AI matrix used by heritability_interval —
    # same estimand, different information estimator), so a realistic tol.
    rng2 = MersenneTwister(7)
    sb = 40; qb = 400
    sireb = zeros(Int, sb + qb)
    for i in 1:qb; sireb[sb + i] = rand(rng2, 1:sb); end
    Ainvb = pedigree_inverse(collect(1:(sb + qb)), sireb, zeros(Int, sb + qb))
    Ab = inv(Symmetric(Matrix(Ainvb))); nab = size(Ainvb, 1)
    gb = cholesky(Symmetric(Ab + 1e-8I)).L * randn(rng2, nab)
    recsb = (sb + 1):(sb + qb); nb = qb; Xb = ones(nb, 1)
    Zb = zeros(nb, nab); yb = zeros(nb)
    for (r, an) in enumerate(recsb); Zb[r, an] = 1.0; yb[r] = 2.0 + gb[an] + randn(rng2); end
    spec1 = animal_model_spec(yb, Xb, sparse(Zb), sparse(Matrix(Ainvb)); method = :REML)
    afit = fit_ai_reml(spec1)
    hci = heritability_interval(afit; level = 0.95)
    m1 = multi_effect_ratio_interval(yb, Xb, [(sparse(Zb), Ainvb)])
    @test m1.ratios[1].boundary == false
    @test m1.ratios[1].estimate ≈ heritability(afit) rtol = 1e-3
    @test m1.ratios[1].lower ≈ hci.lower rtol = 0.05
    @test m1.ratios[1].upper ≈ hci.upper rtol = 0.05

    # (D) BOUNDARY behavior: an effect with no signal collapses (σ_i → 0). Reuse
    # the K=1 animal data and append a pure-noise i.i.d. grouping as effect 2:
    # effect 2 must be FLAGGED (NaN CI); effect 1 stays well-defined (drops the
    # degenerate block, uses the sub-block information — the h² reduction pattern).
    ngd = 40; grpd = rand(rng2, 1:ngd, nb)
    Zd = zeros(nb, ngd); for r in 1:nb; Zd[r, grpd[r]] = 1.0; end
    md = multi_effect_ratio_interval(yb, Xb,
            [(sparse(Zb), Ainvb), (sparse(Zd), sparse(Matrix(1.0I, ngd, ngd)))])
    # effect 2 is a no-signal grouping → σ₂ collapses toward 0. Whether it lands BELOW
    # boundary_tol (flagged, NaN CI) or at a tiny non-boundary variance with a valid CI is
    # optimizer/BLAS-version-sensitive (Julia 1.10 vs ≥1.11), so assert the CONTRACT either
    # way; the DECISIVE boundary path is exercised by the fully-degenerate case below.
    r2 = md.ratios[2]
    if r2.boundary
        @test isnan(r2.lower) && isnan(r2.upper) && isnan(r2.se)
    else
        @test 0 <= r2.estimate < 1
        @test !isnan(r2.lower) && !isnan(r2.upper) && r2.lower <= r2.upper
    end
    @test md.ratios[1].boundary == false
    @test 0 < md.ratios[1].lower < md.ratios[1].estimate < md.ratios[1].upper < 1

    # fully degenerate data → every ratio flagged, none emits a spurious interval
    rng3 = MersenneTwister(99)
    Ainvc = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    Zc = zeros(8, 4); for (rec, an) in enumerate([1, 1, 2, 2, 3, 3, 4, 4]); Zc[rec, an] = 1.0; end
    Z2c = [1.0 0; 1 0; 0 1; 0 1; 1 0; 0 1; 1 0; 0 1]
    yc = randn(rng3, 8) .* 0.5 .+ 10.0; Xc = ones(8, 1)
    mc = multi_effect_ratio_interval(yc, Xc, [(Zc, Ainvc), (Z2c, Matrix(1.0I, 2, 2))])
    @test mc.ratios[1].boundary == true && isnan(mc.ratios[1].lower)
    @test mc.ratios[2].boundary == true && isnan(mc.ratios[2].lower)
end

@testset "Phase 5 sparse multi-effect AI-REML (reduces EXACTLY to dense N-effect optimum)" begin
    # The correctness gate for the sparse K-component AI-REML scale path: on the SAME
    # data at small scale, its optimum must reduce to the DENSE fit_multi_effect_reml
    # optimum (K=2 AND K=3), and N=1 must reduce to fit_ai_reml. If the selected-inverse
    # score/AI trace were wrong, these would fail.
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    Zf = zeros(8, 4); for (rec, an) in enumerate([1, 1, 2, 2, 3, 3, 4, 4]); Zf[rec, an] = 1.0; end
    yf = [14.0, 13.0, 6.9, 6.1, 12.1, 11.5, 8.9, 8.5]; Xf = ones(8, 1)
    Z2f = [1.0 0; 1 0; 0 1; 0 1; 1 0; 0 1; 1 0; 0 1]
    Z3f = [1.0 0; 0 1; 1 0; 0 1; 1 0; 0 1; 0 1; 1 0]
    Aiid = sparse(Matrix(1.0I, 2, 2)); Zfs = sparse(Zf); Ais = sparse(Matrix(Ainv))
    n = length(yf); p = size(Xf, 2)
    const2pi = 0.5 * (n - p) * log(2 * pi)          # dense (no-2π) → sparse (full) offset

    # --- (A) machine-precision objective identity at ARBITRARY variance components:
    #     sparse_multi_reml_loglik == _multi_effect_dense (minus the (n-p)log(2π) const).
    #     This proves the sparse objective IS the dense REML objective (independent of
    #     any optimizer).
    As = [inv(Symmetric(Matrix(Ainv))), Matrix(1.0I, 2, 2), Matrix(1.0I, 2, 2)]
    ZAs = [(Zf, As[1]), (Z2f, As[2]), (Z3f, As[3])]
    effS3 = [(Zfs, Ais), (sparse(Z2f), Aiid), (sparse(Z3f), Aiid)]
    for θ in ([0.7, 0.3, 0.5, 1.3], [2.0, 1.0, 0.5, 3.0], [0.1, 0.9, 1.5, 0.4])
        sp = sparse_multi_reml_loglik(yf, Xf, effS3, θ[1:3], θ[4])[1]
        de = HSquared._multi_effect_dense(yf, Xf, ZAs, θ[1:3], θ[4])[1]
        @test sp ≈ de - const2pi atol = 1e-8
    end

    # --- (B) N=1 reduces to fit_ai_reml (~1e-6; observed ~1e-14) ---
    spec1 = animal_model_spec(yf, Xf, Zfs, Ais; method = :REML)
    ai = fit_ai_reml(spec1)
    s1 = fit_sparse_multi_effect_aireml(yf, Xf, [(Zfs, Ais)])
    @test s1.variance_components.sigmas[1] ≈ ai.variance_components.sigma_a2 rtol = 1e-6
    @test s1.variance_components.sigma_e2 ≈ ai.variance_components.sigma_e2 rtol = 1e-6
    @test s1.loglik ≈ ai.likelihood.loglik rtol = 1e-6
    @test s1.converged

    # --- (C) analytic score (selected-inverse trace) == central-FD gradient of the
    #     sparse REML loglik (~1e-5; observed ~2e-8). Directly verifies the trace term. ---
    sparse_ll(θ) = sparse_multi_reml_loglik(yf, Xf, effS3, θ[1:3], θ[4])[1]
    θ0 = [0.8, 0.4, 0.6, 1.2]; h = 1e-6
    fdg = [ (sparse_ll([k == j ? θ0[k] + h : θ0[k] for k in 1:4]) -
             sparse_ll([k == j ? θ0[k] - h : θ0[k] for k in 1:4])) / (2h) for j in 1:4 ]
    # rebuild the analytic score exactly as the estimator does at θ0
    Zs0 = [Zfs, sparse(Z2f), sparse(Z3f)]; Ainvs0 = [Ais, Aiid, Aiid]
    qs0 = [4, 2, 2]; offs0 = [1, 5, 7]; Zfull0 = reduce(hcat, Zs0)
    rp0 = inv(θ0[4]); Xs0 = sparse(Xf)
    G0 = HSquared.blockdiag((Ainvs0[i] .* inv(θ0[i]) for i in 1:3)...)
    lhs0 = [rp0 .* (transpose(Xs0) * Xs0)  rp0 .* (transpose(Xs0) * Zfull0)
            rp0 .* (transpose(Zfull0) * Xs0)  rp0 .* (transpose(Zfull0) * Zfull0) .+ G0]
    fac0 = cholesky(Symmetric(lhs0); check = true)
    sol0 = fac0 \ vcat(rp0 .* (transpose(Xs0) * yf), rp0 .* (transpose(Zfull0) * yf))
    e0 = yf .- Xs0 * sol0[1:1] .- Zfull0 * sol0[2:end]
    tr0 = HSquared.selinv_block_traces(fac0, Ainvs0, offs0)
    asc = zeros(4)
    for i in 1:3
        ui = sol0[(offs0[i] + 1):(offs0[i] + qs0[i])]
        asc[i] = -0.5 / θ0[i]^2 * (qs0[i] * θ0[i] - tr0[i] - dot(ui, Ainvs0[i] * ui))
    end
    asc[4] = -0.5 / θ0[4]^2 * (θ0[4] * (n - 1 - 8 + sum(tr0[i] / θ0[i] for i in 1:3)) - dot(e0, e0))
    @test maximum(abs.(asc .- fdg)) < 1e-5

    # --- (D) K=2 reduction to the dense fit_multi_effect_reml optimum ---
    dense2 = fit_multi_effect_reml(yf, Xf, [(Zf, Ainv), (Z2f, Matrix(1.0I, 2, 2))])
    sp2 = fit_sparse_multi_effect_aireml(yf, Xf, [(Zfs, Ais), (sparse(Z2f), Aiid)]; em_warmup = 5)
    @test sp2.converged
    d2 = vcat(dense2.variance_components.sigmas, dense2.variance_components.sigma_e2)
    v2 = vcat(sp2.variance_components.sigmas, sp2.variance_components.sigma_e2)
    @test v2 ≈ d2 rtol = 1e-3                                  # optimum agreement (dense NelderMead-limited)
    @test sp2.loglik ≈ dense2.loglik - const2pi atol = 1e-6    # REML loglik agreement (tight)
    @test sp2.loglik >= dense2.loglik - const2pi - 1e-9        # sparse Newton is at least as good

    # --- (E) K=3 reduction to the dense fit_multi_effect_reml optimum ---
    dense3 = fit_multi_effect_reml(yf, Xf, [(Zf, Ainv), (Z2f, Matrix(1.0I, 2, 2)), (Z3f, Matrix(1.0I, 2, 2))])
    sp3 = fit_sparse_multi_effect_aireml(yf, Xf, effS3; em_warmup = 5)
    @test sp3.converged
    d3 = vcat(dense3.variance_components.sigmas, dense3.variance_components.sigma_e2)
    v3 = vcat(sp3.variance_components.sigmas, sp3.variance_components.sigma_e2)
    @test v3 ≈ d3 rtol = 1e-3
    @test sp3.loglik ≈ dense3.loglik - const2pi atol = 1e-6
    @test sp3.loglik >= dense3.loglik - const2pi - 1e-9

    # --- (F) the sparse optimum is the TRUE stationary point of the DENSE REML
    #     objective: its central-FD gradient there is ~0 (observed ~6e-9). This is the
    #     tolerance-independent proof that the sparse AI-REML lands on the exact dense
    #     optimum (the ~2e-4 VC gap above is dense NelderMead stopping short, not sparse). ---
    dense_ll3(θ) = HSquared._multi_effect_dense(yf, Xf, ZAs, θ[1:3], θ[4])[1]
    grad_at_sparse = [ (dense_ll3([k == j ? v3[k] + h : v3[k] for k in 1:4]) -
                        dense_ll3([k == j ? v3[k] - h : v3[k] for k in 1:4])) / (2h) for j in 1:4 ]
    @test norm(grad_at_sparse) < 1e-5

    # --- (G) BLUP shape + ratios + boundary honesty ---
    @test length(sp3.effects) == 3
    @test length(sp3.effects[1].values) == 4 && length(sp3.effects[2].values) == 2
    @test all(0 .<= sp3.ratios .<= 1)
    @test length(sp3.boundary) == 3
    @test sp3.estimator == :sparse_multi_effect_aireml

    # --- (H) input guards mirror multi_effect_mme / fit_multi_effect_reml ---
    @test_throws ArgumentError fit_sparse_multi_effect_aireml(yf, Xf, [(Zfs, Ais)]; initial = [1.0, 1.0, 1.0])
    @test_throws ArgumentError fit_sparse_multi_effect_aireml(yf, Xf, [(Zfs, Ais)]; initial = [-1.0, 1.0])
    @test_throws ArgumentError fit_sparse_multi_effect_aireml(yf, Xf, [(sparse(Z2f[:, 1:1]), Aiid)])
    @test_throws ArgumentError sparse_multi_reml_loglik(yf, Xf, effS3, [1.0, 1.0], 1.0)
    @test_throws ArgumentError sparse_multi_reml_loglik(yf, Xf, effS3, [1.0, 1.0, -1.0], 1.0)
end

@testset "Phase 4 direct–maternal 2×2 G (first correlated genetic effect)" begin
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    A = inv(Symmetric(Matrix(Ainv)))
    Zd = zeros(8, 4); for (rec, an) in enumerate([1, 1, 2, 2, 3, 3, 4, 4]); Zd[rec, an] = 1.0; end
    Zm = zeros(8, 4); for (rec, dm) in enumerate([1, 2, 1, 2, 1, 2, 1, 2]); Zm[rec, dm] = 1.0; end
    y = [14.0, 13.0, 6.9, 6.1, 12.1, 11.5, 8.9, 8.5]; X = ones(8, 1)

    # reduction: diagonal G_dm (σ_dm = 0) equals two independent effects [(Zd,A),(Zm,A)]
    G = [1.0 0.0; 0.0 0.5]; se2 = 2.0
    dm = HSquared._direct_maternal_dense(y, X, Zd, Zm, A, G, se2)
    me = HSquared._multi_effect_dense(y, X, [(Zd, A), (Zm, A)], [1.0, 0.5], se2)
    @test dm[1] ≈ me[1] atol = 1e-9          # loglik
    @test dm[2] ≈ me[2] atol = 1e-9          # beta
    @test dm[3] ≈ me[3][1] atol = 1e-9       # a_d
    @test dm[4] ≈ me[3][2] atol = 1e-9       # a_m

    # full 2×2 (σ_dm ≠ 0) matches an independent marginal-GLS oracle
    Gf = [1.0 -0.3; -0.3 0.6]
    Sig = kron(Gf, A); W = hcat(Zd, Zm)
    V = W * Sig * transpose(W) .+ se2 .* Matrix(1.0I, 8, 8)
    b = (transpose(X) * (V \ X)) \ (transpose(X) * (V \ y))
    u = Sig * (transpose(W) * (V \ (y .- X * b)))
    d2 = HSquared._direct_maternal_dense(y, X, Zd, Zm, A, Gf, se2)
    @test d2[2] ≈ b atol = 1e-9
    @test d2[3] ≈ u[1:4] atol = 1e-9
    @test d2[4] ≈ u[5:8] atol = 1e-9

    # fit runs, returns a PD 2×2 G_dm and a finite r_am in [-1,1] (tiny data may sit on
    # a boundary → convergence NOT asserted; the estimator flags it honestly)
    f = fit_direct_maternal_reml(y, X, Zd, Zm, Ainv)
    @test size(f.variance_components.G_dm) == (2, 2)
    @test isposdef(Symmetric(f.variance_components.G_dm))
    @test -1 - 1e-8 <= f.genetic_correlation <= 1 + 1e-8
    @test length(f.direct_effects.values) == 4
    @test length(f.maternal_effects.values) == 4
    @test isfinite(f.loglik)

    # guards
    @test_throws ArgumentError fit_direct_maternal_reml(y, X, Zd[:, 1:3], Zm, Ainv)
    @test_throws ArgumentError fit_direct_maternal_reml(y, X, Zd, Zm, Ainv; max_dense_cells = 4)
    @test_throws ArgumentError fit_direct_maternal_reml(y, X, Zd, Zm, Ainv;
        initial = (G_dm = [1.0 2.0; 2.0 1.0], sigma_e2 = 1.0))
end

@testset "direct_maternal_interval (asymptotic delta-method SEs/CIs)" begin
    # Compact 3-generation confound-broken design (gen-1 dams have BOTH their own
    # record AND recorded offspring); correlated direct+maternal BVs drawn from
    # G ⊗ A. Deterministic (fixed seed → interior r_am, PD information).
    ids = String[]; sire = String[]; dam = String[]
    addp!(i, s, d) = (push!(ids, i); push!(sire, s); push!(dam, d))
    fd = ["fd$i" for i in 1:10]; fs = ["fs$i" for i in 1:5]
    for d in fd; addp!(d, "0", "0"); end
    for s in fs; addp!(s, "0", "0"); end
    g1 = String[]; k = 0
    for d in fd, _ in 1:6
        k += 1; o = "g1_$k"; addp!(o, fs[(k % 5) + 1], d); push!(g1, o)
    end
    g1dams = g1[1:15]; g1sires = g1[16:30]
    g2 = String[]; k = 0
    for d in g1dams, _ in 1:6
        k += 1; o = "g2_$k"; addp!(o, g1sires[(k % length(g1sires)) + 1], d); push!(g2, o)
    end
    P = normalize_pedigree(ids, sire, dam)
    Ainv = pedigree_inverse(P)
    q = size(Ainv, 1)
    pos = Dict(id => i for (i, id) in enumerate(P.ids))
    dam_of = Dict(ids[i] => dam[i] for i in eachindex(ids))
    recorded = vcat(g1, g2); n = length(recorded)
    Zd = zeros(n, q); Zm = zeros(n, q)
    for (r, o) in enumerate(recorded)
        Zd[r, pos[o]] = 1.0; Zm[r, pos[dam_of[o]]] = 1.0
    end
    rng = MersenneTwister(20264106)
    A = inv(Symmetric(Matrix(Ainv)))
    LA = cholesky(Symmetric(A + 1e-10I)).L
    LG = cholesky(Symmetric([1.0 -0.25; -0.25 0.6])).L
    U = LA * randn(rng, q, 2) * transpose(LG)
    X = ones(n, 1)
    y = 5.0 .+ [U[pos[o], 1] for o in recorded] .+ [U[pos[dam_of[o]], 2] for o in recorded] .+ randn(rng, n)

    ci = direct_maternal_interval(y, X, Zd, Zm, Ainv)
    fit = fit_direct_maternal_reml(y, X, Zd, Zm, Ainv)

    @test ci.information_posdef
    @test ci.converged
    @test ci.level == 0.95
    @test ci.interval_method == "asymptotic_delta_uncalibrated"

    zq = HSquared._standard_normal_quantile(0.975)
    # every reported quantity: positive SE, brackets the point estimate, width = 2·z·se
    for k in (:sigma_ad, :sigma_am, :sigma_dm, :sigma_e2)
        c = getfield(ci.variance_components, k)
        @test c.se > 0
        @test c.lower < c.estimate < c.upper
        @test c.upper - c.lower ≈ 2 * zq * c.se rtol = 1e-8
    end
    # VC point estimates match the fit exactly
    @test ci.variance_components.sigma_ad.estimate ≈ fit.variance_components.sigma_ad
    @test ci.variance_components.sigma_dm.estimate ≈ fit.variance_components.sigma_dm

    # genetic correlation: Fisher-z interval, strictly inside (-1, 1)
    r = ci.genetic_correlation
    @test r.estimate ≈ fit.genetic_correlation
    @test -1 < r.lower < r.estimate < r.upper < 1
    @test r.method == :fisher_z

    # Willham labelled triple present and bracketed
    for c in (ci.direct_heritability, ci.maternal_ratio, ci.total_heritability)
        @test c.se > 0
        @test c.lower < c.estimate < c.upper
    end
    @test occursin("Willham", ci.total_heritability.convention)

    # wider confidence level → wider interval
    lo = direct_maternal_interval(y, X, Zd, Zm, Ainv; level = 0.90).variance_components.sigma_ad
    hi = direct_maternal_interval(y, X, Zd, Zm, Ainv; level = 0.99).variance_components.sigma_ad
    @test (hi.upper - hi.lower) > (lo.upper - lo.lower)

    # This generated fit varies across supported platforms, so check its internal
    # point/interval relationships above rather than pinning one platform's values.
    # The deterministic Hessian test below compares the new fill with the old full loop.

    # argument guard: level ∈ (0, 1)
    @test_throws ArgumentError direct_maternal_interval(y, X, Zd, Zm, Ainv; level = 0.0)
    @test_throws ArgumentError direct_maternal_interval(y, X, Zd, Zm, Ainv; level = 1.0)
    # boundary/flat-surface guard: tiny uninformative data → information not PD
    @test_throws ArgumentError direct_maternal_interval([1.0, 2.0, 1.5, 2.5], ones(4, 1),
        Matrix(1.0I, 4, 4), Matrix(1.0I, 4, 4), Matrix(1.0I, 4, 4))
end

@testset "direct_maternal FD information fills the upper triangle only (#411)" begin
    # A smooth non-quadratic surface with off-diagonal curvature; calls are counted.
    ncalls = Ref(0)
    f(t) = (ncalls[] += 1; -0.5 * (t[1]^2 + 2t[2]^2 + 3t[3]^2 + 4t[4]^2) +
            0.3 * t[1] * t[2] - 0.2 * t[2] * t[3] + 0.1 * t[3] * t[4] + 0.05 * t[1]^2 * t[4])
    theta = [1.5, 0.7, -0.6, 0.8]
    h = HSquared._uncertainty_component_steps(theta, 1e-4)
    H = HSquared._direct_maternal_fd_hessian(f, theta, h)
    # 10 upper-triangle cells x 4 evaluations, not 16 x 4
    @test ncalls[] == 40
    @test H == transpose(H)
    # agrees with the full d x d central-difference loop it replaces
    Hfull = zeros(4, 4)
    for i in 1:4, j in 1:4
        ei = zeros(4); ei[i] = h[i]
        ej = zeros(4); ej[j] = h[j]
        Hfull[i, j] = (f(theta + ei + ej) - f(theta + ei - ej) -
                       f(theta - ei + ej) + f(theta - ei - ej)) / (4 * h[i] * h[j])
    end
    @test H ≈ Hfull rtol = 1e-8
end

@testset "Phase 4 multivariate (multi-trait) animal model (supplied covariance)" begin
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    A = inv(Symmetric(Matrix(Ainv)))
    q = 4
    n = q
    t = 2
    Z = Matrix(1.0I, n, q)            # one balanced record per animal
    X = ones(n, 1)                    # shared intercept
    Y = [10.0 50.0; 12.0 47.0; 9.0 53.0; 11.0 49.0]   # deterministic, 2 traits
    G0 = [1.0 0.4; 0.4 1.5]
    R0 = [2.0 0.3; 0.3 1.0]

    res = multivariate_mme(Y, X, Z, Ainv, G0, R0)
    @test size(res.beta) == (1, t)
    @test size(res.breeding_values.values) == (q, t)
    @test res.breeding_values.ids == collect(1:q)
    res_vc = variance_components(res)
    @test res_vc.genetic_covariance ≈ res.genetic_covariance
    @test res_vc.residual_covariance ≈ res.residual_covariance
    @test fixed_effects(res) ≈ res.beta
    @test breeding_values(res).values ≈ res.breeding_values.values
    @test EBV(res).values ≈ res.breeding_values.values
    @test BLUP(res).values ≈ res.breeding_values.values
    res_vc.genetic_covariance[1, 1] = -999.0
    @test res.genetic_covariance[1, 1] == G0[1, 1]
    res_beta = fixed_effects(res)
    res_beta[1, 1] = -999.0
    @test res.beta[1, 1] != -999.0
    res_ebv = breeding_values(res)
    res_ebv.values[1, 1] = -999.0
    @test res.breeding_values.values[1, 1] != -999.0
    @test_throws ArgumentError heritability(res)
    @test_throws ArgumentError variance_components((foo = 1,))

    # Reference 1: loop-built multivariate MME (independent assembly, trait-fastest)
    invR0 = inv(R0); invG0 = inv(G0); p = size(X, 2)
    Xbig = zeros(n * t, p * t); Zbig = zeros(n * t, q * t); ybig = zeros(n * t)
    for i in 1:n, k in 1:t
        r = (i - 1) * t + k; ybig[r] = Y[i, k]
        for j in 1:p; Xbig[r, (j - 1) * t + k] = X[i, j]; end
        for a in 1:q; Zbig[r, (a - 1) * t + k] = Z[i, a]; end
    end
    Rinvbig = zeros(n * t, n * t)
    for i in 1:n, k1 in 1:t, k2 in 1:t
        Rinvbig[(i - 1) * t + k1, (i - 1) * t + k2] = invR0[k1, k2]
    end
    Ginvbig = zeros(q * t, q * t)
    for a in 1:q, b in 1:q, k in 1:t, l in 1:t
        Ginvbig[(a - 1) * t + k, (b - 1) * t + l] = Matrix(Ainv)[a, b] * invG0[k, l]
    end
    LHS = [transpose(Xbig) * Rinvbig * Xbig  transpose(Xbig) * Rinvbig * Zbig;
           transpose(Zbig) * Rinvbig * Xbig  transpose(Zbig) * Rinvbig * Zbig + Ginvbig]
    RHS = vcat(transpose(Xbig) * Rinvbig * ybig, transpose(Zbig) * Rinvbig * ybig)
    sol = LHS \ RHS
    beta_ref = permutedims(reshape(sol[1:p * t], t, p))
    u_ref = permutedims(reshape(sol[p * t + 1:end], t, q))
    @test res.beta ≈ beta_ref atol = 1e-10
    @test res.breeding_values.values ≈ u_ref atol = 1e-10

    # Reference 2: marginal-GLS BLUP via the big V (independent of MME assembly)
    AkG = kron(A, G0)
    V = Zbig * AkG * transpose(Zbig) + kron(Matrix(1.0I, n, n), R0)
    Vi = inv(V)
    beta_gls = (transpose(Xbig) * Vi * Xbig) \ (transpose(Xbig) * Vi * ybig)
    u_gls = AkG * transpose(Zbig) * Vi * (ybig - Xbig * beta_gls)
    @test res.beta ≈ permutedims(reshape(beta_gls, t, p)) atol = 1e-10
    @test res.breeding_values.values ≈ permutedims(reshape(u_gls, t, q)) atol = 1e-10

    # Reference 3: univariate reduction (t = 1 equals the standard animal-model MME)
    y1 = Y[:, 1:1]; G1 = reshape([1.0], 1, 1); R1 = reshape([2.0], 1, 1)
    res1 = multivariate_mme(y1, X, Z, Ainv, G1, R1)
    lam = R1[1, 1] / G1[1, 1]
    LHS1 = [transpose(X) * X  transpose(X) * Z; transpose(Z) * X  transpose(Z) * Z + Matrix(Ainv) * lam]
    sol1 = LHS1 \ vcat(transpose(X) * y1, transpose(Z) * y1)
    @test res1.beta[1, 1] ≈ sol1[1, 1] atol = 1e-10
    @test vec(res1.breeding_values.values) ≈ sol1[p + 1:end] atol = 1e-10

    # Reference 4: diagonal G0, R0 decouple into independent single-trait fits
    resd = multivariate_mme(Y, X, Z, Ainv, [1.0 0.0; 0.0 1.5], [2.0 0.0; 0.0 1.0])
    rA = multivariate_mme(Y[:, 1:1], X, Z, Ainv, reshape([1.0], 1, 1), reshape([2.0], 1, 1))
    rB = multivariate_mme(Y[:, 2:2], X, Z, Ainv, reshape([1.5], 1, 1), reshape([1.0], 1, 1))
    @test resd.breeding_values.values[:, 1] ≈ vec(rA.breeding_values.values) atol = 1e-10
    @test resd.breeding_values.values[:, 2] ≈ vec(rB.breeding_values.values) atol = 1e-10

    # genetic_correlation extractor
    rg = genetic_correlation(G0)
    @test rg[1, 2] ≈ 0.4 / sqrt(1.0 * 1.5)
    @test rg[1, 1] == 1.0 && rg[2, 2] == 1.0
    @test genetic_correlation(res) === res.genetic_correlation
    @test res.genetic_correlation ≈ rg
    @test res.residual_correlation[1, 2] ≈ 0.3 / sqrt(2.0 * 1.0)

    # custom trait labels propagate
    resl = multivariate_mme(Y, X, Z, Ainv, G0, R0; traits = ["wt", "ln"])
    @test resl.traits == ["wt", "ln"]
    @test resl.breeding_values.traits == ["wt", "ln"]

    # guards
    @test_throws ArgumentError multivariate_mme(Y, X, Z, Ainv, [1.0 0.4; 0.5 1.5], R0)  # nonsymmetric
    @test_throws ArgumentError multivariate_mme(Y, X, Z, Ainv, [1.0 2.0; 2.0 1.0], R0)  # non-PD
    @test_throws ArgumentError multivariate_mme(Y, X, Z, Ainv, G0[1:1, 1:1], R0)        # wrong t
    @test_throws ArgumentError multivariate_mme(Y, X, Z[:, 1:3], Ainv, G0, R0)          # Z/Ainv mismatch
    @test_throws ArgumentError multivariate_mme(Y, X, Z, Ainv, G0, R0; ids = [1, 2, 3]) # ids length
    # fail-loud on non-finite data (Inf is not the missing marker) and empty traits
    let Yinf = [10.0 50.0; 12.0 Inf; 9.0 53.0; 11.0 49.0]
        @test_throws ArgumentError multivariate_mme(Yinf, X, Z, Ainv, G0, R0)            # Inf phenotype
    end
    let Zinf = copy(Z); Zinf[1, 1] = Inf
        @test_throws ArgumentError multivariate_mme(Y, X, Zinf, Ainv, G0, R0)            # Inf in Z
    end
    @test_throws ArgumentError multivariate_mme([10.0 NaN; 12.0 NaN; 9.0 NaN; 11.0 NaN], X, Z, Ainv, G0, R0)  # empty trait 2
end

@testset "Phase 4 multivariate covariance hardening" begin
    # genetic_correlation: valid PD -> correlations in [-1,1]; rank-deficient PSD
    # (e.g. low-rank G) is allowed; asymmetric, indefinite, or non-square reject.
    G = [2.0 0.6; 0.6 1.0]
    Rg = genetic_correlation(G)
    @test Rg ≈ [1.0 0.6/sqrt(2.0); 0.6/sqrt(2.0) 1.0]
    @test all(-1 .<= Rg .<= 1)
    @test genetic_correlation([1.0 1.0; 1.0 1.0]) ≈ [1.0 1.0; 1.0 1.0]   # rank-1 PSD allowed
    @test_throws ArgumentError genetic_correlation([1.0 0.5; 0.6 1.0])    # asymmetric
    @test_throws ArgumentError genetic_correlation([1.0 2.0; 2.0 1.0])    # indefinite (eig -1, 3)
    @test_throws ArgumentError genetic_correlation([1.0 0.0 0.0; 0.0 1.0 0.0])  # non-square
    @test_throws ArgumentError genetic_correlation([1.0 0.0; 0.0 -1.0])   # non-positive diagonal

    # Cholesky-parameterisation roundtrip is exact for t >= 3 (parameter-order regression)
    for t in (3, 4)
        A = [i == j ? Float64(t + 1) : 1.0 / (abs(i - j) + 1) for i in 1:t, j in 1:t]
        v = HSquared._cov_to_chol_params(A, t)
        @test length(v) == t * (t + 1) ÷ 2
        @test HSquared._chol_params_to_cov(v, t) ≈ A rtol = 1e-12
    end
end

@testset "Phase 4 multivariate missing-trait records (unbalanced)" begin
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    A = inv(Symmetric(Matrix(Ainv)))
    q = 4; n = q; t = 2; p = 1
    Z = Matrix(1.0I, n, q); X = ones(n, 1)
    G0 = [1.0 0.4; 0.4 1.5]; R0 = [2.0 0.3; 0.3 1.0]
    Yb = [10.0 50.0; 12.0 47.0; 9.0 53.0; 11.0 49.0]
    Ymiss = [10.0 50.0; 12.0 NaN; NaN 53.0; 11.0 49.0]   # animal 2 missing t2, animal 3 missing t1

    # balanced data is unchanged by the missing-aware path (no missing → fast path)
    @test multivariate_mme(Yb, X, Z, Ainv, G0, R0).breeding_values.values ==
          multivariate_mme(Yb, X, Z, Ainv, G0, R0).breeding_values.values

    rm = multivariate_mme(Ymiss, X, Z, Ainv, G0, R0)
    @test size(rm.breeding_values.values) == (q, t)   # EBVs for every animal × trait still returned

    # Reference 1: loop-built MME over observed (i,k) rows, per-individual residual block
    invG0 = inv(G0)
    present = [!isnan(Ymiss[i, k]) for i in 1:n, k in 1:t]
    rows = [(i, k) for i in 1:n for k in 1:t if present[i, k]]
    N = length(rows)
    Xbig = zeros(N, p * t); Zbig = zeros(N, q * t); ybig = zeros(N)
    for (rIdx, (i, k)) in enumerate(rows)
        ybig[rIdx] = Ymiss[i, k]
        for j in 1:p; Xbig[rIdx, (j - 1) * t + k] = X[i, j]; end
        for a in 1:q; Zbig[rIdx, (a - 1) * t + k] = Z[i, a]; end
    end
    Rinvbig = zeros(N, N); rowstart = 0
    for i in 1:n
        Si = findall(present[i, :]); isempty(Si) && continue
        m = length(Si)
        Rinvbig[rowstart + 1:rowstart + m, rowstart + 1:rowstart + m] = inv(R0[Si, Si])
        rowstart += m
    end
    Ginvbig = zeros(q * t, q * t)
    for a in 1:q, b in 1:q, k in 1:t, l in 1:t
        Ginvbig[(a - 1) * t + k, (b - 1) * t + l] = Matrix(Ainv)[a, b] * invG0[k, l]
    end
    LHS = [transpose(Xbig) * Rinvbig * Xbig  transpose(Xbig) * Rinvbig * Zbig;
           transpose(Zbig) * Rinvbig * Xbig  transpose(Zbig) * Rinvbig * Zbig + Ginvbig]
    sol = LHS \ vcat(transpose(Xbig) * Rinvbig * ybig, transpose(Zbig) * Rinvbig * ybig)
    @test rm.beta ≈ permutedims(reshape(sol[1:p * t], t, p)) atol = 1e-9
    @test rm.breeding_values.values ≈ permutedims(reshape(sol[p * t + 1:end], t, q)) atol = 1e-9

    # Reference 2: marginal-GLS with block-diagonal residual V over observed rows
    AkG = kron(A, G0); Rblk = zeros(N, N); rowstart = 0
    for i in 1:n
        Si = findall(present[i, :]); isempty(Si) && continue
        m = length(Si)
        Rblk[rowstart + 1:rowstart + m, rowstart + 1:rowstart + m] = R0[Si, Si]
        rowstart += m
    end
    V = Zbig * AkG * transpose(Zbig) + Rblk; Vi = inv(V)
    beta_gls = (transpose(Xbig) * Vi * Xbig) \ (transpose(Xbig) * Vi * ybig)
    u_gls = AkG * transpose(Zbig) * Vi * (ybig - Xbig * beta_gls)
    @test rm.beta ≈ permutedims(reshape(beta_gls, t, p)) atol = 1e-9
    @test rm.breeding_values.values ≈ permutedims(reshape(u_gls, t, q)) atol = 1e-9

    # `missing` entries are equivalent to `NaN`
    Ymiss2 = Union{Missing,Float64}[10.0 50.0; 12.0 missing; missing 53.0; 11.0 49.0]
    @test multivariate_mme(Ymiss2, X, Z, Ainv, G0, R0).breeding_values.values ≈
          rm.breeding_values.values atol = 1e-12

    # an all-missing Y is rejected
    @test_throws ArgumentError multivariate_mme(fill(NaN, n, t), X, Z, Ainv, G0, R0)
end

@testset "Phase 4 multivariate REML (estimate G0/R0)" begin
    # interior-optimum fixture (same 8-animal pedigree as the univariate recovery)
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y1 = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X = ones(8, 1); Z = Matrix(1.0I, 8, 8)
    spec = animal_model_spec(y1, X, sparse(Z), Ainv; ids = ped.ids, method = :REML)

    # (1) t=1 reduction: multivariate REML recovers the univariate REML estimate
    uni = fit_sparse_reml(spec)
    mv1 = fit_multivariate_reml(reshape(y1, 8, 1), X, Z, Ainv)
    @test mv1.converged
    @test mv1.genetic_covariance[1, 1] ≈ uni.variance_components.sigma_a2 rtol = 1e-2
    @test mv1.residual_covariance[1, 1] ≈ uni.variance_components.sigma_e2 rtol = 1e-2
    @test 0 < mv1.heritability[1] < 1
    @test mv1.genetic_correlation == reshape([1.0], 1, 1)

    # (2) the multivariate REML loglik is the FULL REML loglik (incl. the 2π
    # constant), so at t=1 it equals the univariate sparse_reml_loglik exactly —
    # not merely up to a constant. This pins the package-wide loglik scale.
    h = HSquared._multivariate_reml_loglik
    @test h(reshape(y1, 8, 1), X, Z, Ainv, reshape([1.0], 1, 1), reshape([2.0], 1, 1)) ≈
          sparse_reml_loglik(spec, 1.0, 2.0).loglik atol = 1e-7
    @test h(reshape(y1, 8, 1), X, Z, Ainv, reshape([0.5], 1, 1), reshape([3.0], 1, 1)) ≈
          sparse_reml_loglik(spec, 0.5, 3.0).loglik atol = 1e-7

    # (3) two-trait fit (non-collinear traits → interior PD estimate): optimum
    # beats a coarse (G0, R0) grid, and EBVs match the independent MME at the
    # estimate (MME ≡ GLS BLUP when G0 is PD)
    Y2 = hcat(y1, reverse(y1))
    mv2 = fit_multivariate_reml(Y2, X, Z, Ainv)
    @test mv2.converged
    @test size(mv2.genetic_covariance) == (2, 2)
    @test isposdef(Symmetric(mv2.genetic_covariance))
    @test isposdef(Symmetric(mv2.residual_covariance))
    gridmax = -Inf
    for va1 in (0.5, 1.5), va2 in (0.5, 1.5), ve1 in (0.5, 1.5), ve2 in (0.5, 1.5)
        G = [va1 0.0; 0.0 va2]; R = [ve1 0.0; 0.0 ve2]
        gridmax = max(gridmax, h(Y2, X, Z, Ainv, G, R))
    end
    @test mv2.loglik >= gridmax - 1e-6
    chk = multivariate_mme(Y2, X, Z, Ainv, mv2.genetic_covariance, mv2.residual_covariance)
    @test chk.breeding_values.values ≈ mv2.breeding_values.values atol = 1e-6   # GLS vs MME solve
    @test -1 <= mv2.genetic_correlation[1, 2] <= 1
    @test all(0 .<= mv2.heritability .<= 1)
    mv2_vc = variance_components(mv2)
    @test mv2_vc.genetic_covariance ≈ mv2.genetic_covariance
    @test mv2_vc.residual_covariance ≈ mv2.residual_covariance
    @test fixed_effects(mv2) ≈ mv2.beta
    @test heritability(mv2) ≈ mv2.heritability
    @test breeding_values(mv2).ids == mv2.breeding_values.ids
    @test breeding_values(mv2).traits == mv2.breeding_values.traits
    @test breeding_values(mv2).values ≈ mv2.breeding_values.values
    @test EBV(mv2).values ≈ mv2.breeding_values.values
    @test BLUP(mv2).values ≈ mv2.breeding_values.values
    mv2_h2 = heritability(mv2)
    mv2_h2[1] = -999.0
    @test mv2.heritability[1] != -999.0

    # (4) missing records are handled by the estimator too (a boundary estimate
    # is still valid — the EBV solve is robust to a singular G0)
    Ymiss = copy(Y2); Ymiss[2, 2] = NaN; Ymiss[5, 1] = NaN
    mvm = fit_multivariate_reml(Ymiss, X, Z, Ainv)
    @test mvm.converged
    @test size(mvm.breeding_values.values) == (8, 2)
    @test -1 <= mvm.genetic_correlation[1, 2] <= 1
    @test issymmetric(Symmetric(mvm.genetic_covariance))

    # (5) supplied initial values are accepted
    mv_init = fit_multivariate_reml(Y2, X, Z, Ainv;
        initial = (G0 = [1.0 0.2; 0.2 1.0], R0 = [1.0 0.0; 0.0 1.0]))
    @test mv_init.converged

    # guards — including fail-loud on non-finite data and an empty trait, so a
    # boundary/garbage input never returns plausible-looking covariances
    @test_throws ArgumentError fit_multivariate_reml(Y2, X, Z[:, 1:3], Ainv)
    @test_throws ArgumentError fit_multivariate_reml(Y2, X[1:4, :], Z, Ainv)
    let Y2inf = copy(Y2); Y2inf[3, 1] = Inf
        @test_throws ArgumentError fit_multivariate_reml(Y2inf, X, Z, Ainv)
    end
    @test_throws ArgumentError fit_multivariate_reml(hcat(y1, fill(NaN, 8)), X, Z, Ainv)  # empty trait 2
end

@testset "Phase 4 derived-estimand identities on the REML fit path" begin
    # docs/design/04-validation-canon.md § Locked Derived-Estimand Identities:
    #   h²_k = diag(G0) ./ (diag(G0) .+ diag(R0))
    #   r_g  = D⁻¹ G0 D⁻¹,  D = diag(sqrt.(diag(G0)))   (R's cov2cor)
    # Both are built by construction inside fit_multivariate_reml, and the suite
    # otherwise pins only their ranges plus the supplied-covariance
    # multivariate_mme cov2cor identity — so a refactor that recomputed h² from
    # a different source would not turn anything red. These assertions pin the
    # definitions on the ESTIMATED path, against references written out here
    # rather than obtained from genetic_correlation (which would be circular).
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y1 = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    Y2 = hcat(y1, reverse(y1))
    X = ones(8, 1)
    Z = Matrix(1.0I, 8, 8)
    Ymiss = copy(Y2); Ymiss[2, 2] = NaN; Ymiss[5, 1] = NaN

    h2_ref(G0, R0) = [G0[k, k] / (G0[k, k] + R0[k, k]) for k in axes(G0, 1)]
    function corr_ref(C)
        D = Diagonal(sqrt.(diag(C)))
        M = Matrix(D \ Matrix(C) / D)
        for i in axes(M, 1)
            M[i, i] = 1.0
        end
        return M
    end

    fits = (
        unstructured = fit_multivariate_reml(Y2, X, Z, Ainv),
        diagonal = fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :diagonal),
        lowrank = fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :lowrank,
            rank = 1,
            initial = (loadings = reshape([0.7, -0.4], 2, 1), R0 = [1.0 0.0; 0.0 1.0])),
        trait_reduction = fit_multivariate_reml(reshape(y1, 8, 1), X, Z, Ainv),
        missing_records = fit_multivariate_reml(Ymiss, X, Z, Ainv),
    )

    for (name, fit) in pairs(fits)
        @testset "$name" begin
            G0 = fit.genetic_covariance
            R0 = fit.residual_covariance
            @test fit.converged
            @test all(>(0), diag(G0))            # both identities need a positive diagonal
            @test all(>(0), diag(R0))

            # h²: the extractor AND the stored field equal the defining ratio,
            # trait by trait (not merely inside [0, 1])
            @test heritability(fit) ≈ h2_ref(G0, R0) rtol = 1e-12
            @test collect(fit.heritability) ≈ h2_ref(G0, R0) rtol = 1e-12
            for k in axes(G0, 1)
                @test heritability(fit)[k] ≈ G0[k, k] / (G0[k, k] + R0[k, k]) rtol = 1e-12
            end

            # r_g and r_e: D⁻¹ C D⁻¹, unit diagonal, symmetric — on the fitted
            # path, not only the supplied-covariance MME path
            @test fit.genetic_correlation ≈ corr_ref(G0) rtol = 1e-12
            @test genetic_correlation(fit) ≈ corr_ref(G0) rtol = 1e-12
            @test fit.residual_correlation ≈ corr_ref(R0) rtol = 1e-12
            @test diag(fit.genetic_correlation) == ones(size(G0, 1))
            @test diag(fit.residual_correlation) == ones(size(R0, 1))
            @test fit.genetic_correlation ≈ transpose(fit.genetic_correlation)
        end
    end

    # the identities are discriminating, not vacuous: this fixture has clearly
    # distinct per-trait h², a non-zero genetic covariance, and the two maps
    # respond differently to dropping that covariance (h² ignores it, r_g does
    # not) — so h² and r_g are pinned as different functions of the same G0
    unstr = fits.unstructured
    h2 = heritability(unstr)
    G0u = unstr.genetic_covariance
    R0u = unstr.residual_covariance
    @test G0u[1, 2] != 0
    @test !isapprox(h2[1], h2[2]; rtol = 1e-6)
    @test !isapprox(h2, reverse(h2_ref(G0u, R0u)); rtol = 1e-6)   # trait order matters
    G0diag = Matrix(Diagonal(diag(G0u)))
    @test h2_ref(G0diag, R0u) ≈ h2 rtol = 1e-12
    @test !isapprox(corr_ref(G0diag), unstr.genetic_correlation; rtol = 1e-6)
end

@testset "Phase 4 shared multi-trait parity fixture" begin
    fixture_dir = joinpath(@__DIR__, "fixtures", "phase4_multitrait_parity")

    _, ped_rows = _csv_strings_for_test(joinpath(fixture_dir, "pedigree.csv"))
    ped = normalize_pedigree(ped_rows[:, 1], ped_rows[:, 2], ped_rows[:, 3])
    Ainv = pedigree_inverse(ped)

    _, pheno = _csv_strings_for_test(joinpath(fixture_dir, "phenotypes.csv"))
    record_animals = pheno[:, 2]
    x = parse.(Float64, pheno[:, 3])
    Y = hcat(parse.(Float64, pheno[:, 4]), parse.(Float64, pheno[:, 5]))
    X = hcat(ones(length(x)), x)
    Z = zeros(length(x), length(ped.ids))
    animal_index = Dict(id => i for (i, id) in enumerate(ped.ids))
    for (i, animal) in enumerate(record_animals)
        Z[i, animal_index[animal]] = 1.0
    end

    cov_traits, G0 = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_genetic_covariance.csv"))
    residual_traits, R0 = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_residual_covariance.csv"))
    effects, beta_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_beta.csv"))
    h_traits, h_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_heritability.csv"))
    ebv_ids, ebv_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_ebv.csv"))
    metadata = _metadata_csv_for_test(joinpath(fixture_dir, "expected_metadata.csv"))

    @test cov_traits == ["trait1", "trait2"]
    @test residual_traits == cov_traits
    @test effects == ["Intercept", "x"]
    @test h_traits == cov_traits
    @test ebv_ids == ped.ids
    @test isposdef(Symmetric(G0))
    @test isposdef(Symmetric(R0))

    mme = multivariate_mme(Y, X, Z, Ainv, G0, R0; ids = ped.ids, traits = cov_traits)
    h_calc = [G0[k, k] / (G0[k, k] + R0[k, k]) for k in 1:length(cov_traits)]
    loglik = HSquared._multivariate_reml_loglik(Y, X, Z, Ainv, G0, R0)

    @test mme.beta ≈ beta_expected atol = 5e-6
    @test mme.breeding_values.values ≈ ebv_expected atol = 5e-6
    @test h_calc ≈ vec(h_expected) atol = 5e-6
    @test loglik ≈ parse(Float64, metadata["loglik"]) atol = 5e-6
    @test mme.genetic_correlation[1, 2] ≈ parse(Float64, metadata["genetic_correlation_trait1_trait2"]) atol = 5e-6
    @test mme.residual_correlation[1, 2] ≈ parse(Float64, metadata["residual_correlation_trait1_trait2"]) atol = 5e-6
end

@testset "Phase 4B diagonal structured-covariance parity fixture" begin
    fixture_dir = joinpath(@__DIR__, "fixtures", "structured_covariance_parity")

    _, ped_rows = _csv_strings_for_test(joinpath(fixture_dir, "pedigree.csv"))
    ped = normalize_pedigree(ped_rows[:, 1], ped_rows[:, 2], ped_rows[:, 3])
    Ainv = pedigree_inverse(ped)

    _, pheno = _csv_strings_for_test(joinpath(fixture_dir, "phenotypes.csv"))
    record_animals = pheno[:, 2]
    x = parse.(Float64, pheno[:, 3])
    Y = hcat(parse.(Float64, pheno[:, 4]), parse.(Float64, pheno[:, 5]))
    X = hcat(ones(length(x)), x)
    Z = zeros(length(x), length(ped.ids))
    animal_index = Dict(id => i for (i, id) in enumerate(ped.ids))
    for (i, animal) in enumerate(record_animals)
        Z[i, animal_index[animal]] = 1.0
    end

    cov_traits, G0 = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_genetic_covariance.csv"))
    _, R0 = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_residual_covariance.csv"))
    _, beta_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_beta.csv"))
    _, ebv_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_ebv.csv"))
    _, h_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_heritability.csv"))
    metadata = _metadata_csv_for_test(joinpath(fixture_dir, "expected_metadata.csv"))

    @test cov_traits == ["trait1", "trait2"]
    @test metadata["genetic_structure"] == "diagonal"
    @test parse(Int, metadata["n_genetic_params"]) == 2          # diagonal: t (vs t(t+1)/2)
    @test G0[1, 2] == 0.0 && G0[2, 1] == 0.0                     # diagonal target: no genetic covariance
    @test isposdef(Symmetric(G0))
    @test isposdef(Symmetric(R0))

    # self-consistency: the supplied-covariance MME at the stored diagonal G0/R0
    # reproduces beta/EBVs/h², and the REML loglik matches the stored target.
    mme = multivariate_mme(Y, X, Z, Ainv, G0, R0; ids = ped.ids, traits = cov_traits)
    @test mme.beta ≈ beta_expected atol = 5e-6
    @test mme.breeding_values.values ≈ ebv_expected atol = 5e-6
    h_calc = [G0[k, k] / (G0[k, k] + R0[k, k]) for k in 1:length(cov_traits)]
    @test h_calc ≈ vec(h_expected) atol = 5e-6
    loglik = HSquared._multivariate_reml_loglik(Y, X, Z, Ainv, G0, R0)
    @test loglik ≈ parse(Float64, metadata["loglik"]) atol = 5e-6
end

@testset "Univariate fitted animal-model target fixture (#46)" begin
    fixture_dir = joinpath(@__DIR__, "fixtures", "animal_model_fitted_target")
    _, ped_rows = _csv_strings_for_test(joinpath(fixture_dir, "pedigree.csv"))
    ped = normalize_pedigree(ped_rows[:, 1], ped_rows[:, 2], ped_rows[:, 3])
    Ainv = pedigree_inverse(ped)

    _, pheno = _csv_strings_for_test(joinpath(fixture_dir, "phenotypes.csv"))
    record_animals = pheno[:, 1]
    x = parse.(Float64, pheno[:, 2])
    y = parse.(Float64, pheno[:, 3])
    X = hcat(ones(length(x)), x)
    Z = zeros(length(x), length(ped.ids))
    animal_index = Dict(id => i for (i, id) in enumerate(ped.ids))
    for (i, animal) in enumerate(record_animals)
        Z[i, animal_index[animal]] = 1.0
    end

    vc_names, vc_vals = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_variance_components.csv"))
    effects, beta_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_beta.csv"))
    ebv_ids, ebv_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_ebv.csv"))
    rel_ids, rel_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_reliability.csv"))
    metadata = _metadata_csv_for_test(joinpath(fixture_dir, "expected_metadata.csv"))

    @test vc_names == ["sigma_a2", "sigma_e2"]
    @test effects == ["Intercept", "x"]
    @test ebv_ids == ped.ids
    @test rel_ids == ped.ids
    sigma_a2 = vc_vals[1]; sigma_e2 = vc_vals[2]
    @test sigma_a2 > 0 && sigma_e2 > 0                       # interior, non-boundary target
    @test metadata["converged"] == "true"

    # Self-consistency: the Henderson MME at the STORED variance components reproduces
    # the serialized fixed effects, EBVs, PEV/reliability, and REML loglik. The fixture
    # is the engine's OWN fitted output (generate.jl), so this pins the serialized
    # target without re-running the optimizer — and no textbook EBVs are typed by hand.
    # Note (review #46, Mrode): beta (dense GLS vs sparse MME), loglik (dense REML vs
    # the sparse Henderson identity), and PEV/reliability (:selinv vs :dense) each agree
    # across two DISTINCT numerical routes; the EBV check re-solves the SAME Henderson
    # MME, so it is a determinism/integrity pin (it still catches a corrupted serialized
    # EBV — mutation-verified), not method-independent corroboration.
    mme = fit_animal_model(y, X, Z, Ainv; target = :henderson_mme,
                           variance_components = (sigma_a2 = sigma_a2, sigma_e2 = sigma_e2),
                           ids = ped.ids)
    @test fixed_effects(mme) ≈ vec(beta_expected) atol = 1e-6
    @test breeding_values(mme).ids == ped.ids
    @test breeding_values(mme).values ≈ vec(ebv_expected) atol = 1e-6
    @test reliability(mme).values ≈ rel_expected[:, 2] atol = 1e-6
    @test prediction_error_variance(mme).values ≈ rel_expected[:, 1] atol = 1e-6

    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    @test sparse_reml_loglik(spec, sigma_a2, sigma_e2).loglik ≈ parse(Float64, metadata["loglik"]) atol = 1e-6
    @test parse(Float64, metadata["h2"]) ≈ sigma_a2 / (sigma_a2 + sigma_e2) atol = 1e-8
end

@testset "Phase 2 genomic GBLUP/SNP-BLUP target fixture (#49)" begin
    fixture_dir = joinpath(@__DIR__, "fixtures", "genomic_gblup_snpblup_target")

    _, pheno = _csv_strings_for_test(joinpath(fixture_dir, "phenotypes.csv"))
    ids = vec(pheno[:, 1])
    y = parse.(Float64, pheno[:, 2])

    marker_header, marker_rows = _csv_strings_for_test(joinpath(fixture_dir, "markers.csv"))
    marker_ids = marker_header[2:end]
    @test marker_rows[:, 1] == ids
    M = parse.(Float64, marker_rows[:, 2:end])

    freq_ids, freq_values = _named_matrix_csv_for_test(joinpath(fixture_dir, "allele_frequencies.csv"))
    g_ids, G_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_genomic_relationship.csv"))
    ginv_ids, Ginv_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_genomic_precision.csv"))
    effects, beta_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_beta.csv"))
    gebv_ids, gebv_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_gebv.csv"))
    marker_effect_ids, marker_effects_expected =
        _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_marker_effects.csv"))
    metadata = _metadata_csv_for_test(joinpath(fixture_dir, "expected_metadata.csv"))

    @test freq_ids == marker_ids
    @test g_ids == ids
    @test ginv_ids == ids
    @test effects == ["Intercept"]
    @test gebv_ids == ids
    @test marker_effect_ids == marker_ids
    @test metadata["method"] == "vanraden1_supplied_frequencies"
    @test metadata["g_positive_definite"] == "true"

    p = vec(freq_values)
    sigma_g2 = parse(Float64, metadata["sigma_g2"])
    sigma_e2 = parse(Float64, metadata["sigma_e2"])
    X = ones(length(y), 1)
    Z = Matrix{Float64}(I, length(y), length(y))

    G = genomic_relationship_matrix(M; allele_frequencies = p)
    @test isposdef(Symmetric(G))
    @test G ≈ G_expected atol = 1e-12
    Ginv = inv(Symmetric(G))
    @test Ginv ≈ Ginv_expected atol = 1e-12

    gblup = fit_gblup(y, X, Z, Ginv, sigma_g2, sigma_e2; ids = ids)
    snp = fit_snp_blup(y, X, M, sigma_g2, sigma_e2; allele_frequencies = p, ids = marker_ids)
    @test fixed_effects(gblup) ≈ vec(beta_expected) atol = 1e-12
    @test snp.beta ≈ vec(beta_expected) atol = 1e-12
    @test breeding_values(gblup).ids == ids
    @test breeding_values(gblup).values ≈ gebv_expected[:, 1] atol = 1e-12
    @test snp.gebv ≈ gebv_expected[:, 2] atol = 1e-12
    @test snp.marker_effects ≈ vec(marker_effects_expected) atol = 1e-12
    @test snp.k ≈ parse(Float64, metadata["k"]) atol = 1e-12

    max_route_diff = maximum(abs.(breeding_values(gblup).values .- snp.gebv))
    @test max_route_diff ≈ parse(Float64, metadata["gblup_snp_blup_max_abs_gebv_diff"]) atol = 1e-15
    @test max_route_diff < 5e-12

    corrupted_gebv = copy(gebv_expected[:, 1])
    corrupted_gebv[1] += 0.1
    @test maximum(abs.(breeding_values(gblup).values .- corrupted_gebv)) > 0.05
end

@testset "v0.7 genomic public-activation construction and provenance" begin
    # Independent Python struct.pack('<Q', ...) + hashlib.sha256 golden for the canonical
    # id-order byte stream. This pins framing and byte order, not merely digest shape.
    golden_bytes = "48537175617265642d70726f76656e616e63652d76310069645f6f7264657200" *
                   "02000000000000000500000000000000616c7068610300000000000000696432"
    golden_digest = "e91221fde844edffa91e7d4701b28ecbfe2176eacb2eb341d062597726e2c4dc"
    io = HSquared._provenance_buffer("id_order")
    HSquared._provenance_write_strings(io, ["alpha", "id2"])
    @test bytes2hex(take!(io)) == golden_bytes
    @test HSquared._genomic_id_order_fingerprint(["alpha", "id2"]) == golden_digest

    # Independently generated with Python struct.pack('<Q'/'<d') + hashlib.sha256.
    # This pins dimensions, row/column ID framing, Float64 byte order, column-major
    # semantic order, negative non-integers, and -0.0 -> +0.0 canonicalization.
    numeric_golden_bytes =
        "48537175617265642d70726f76656e616e63652d7631004b5f6c616d62646100" *
        "020000000000000002000000000000000200000000000000010000000000000061" *
        "01000000000000006202000000000000000100000000000000610100000000000000" *
        "62000000000000f03f00000000000004c000000000000000000000000000000000"
    numeric_golden_digest = "2c21985923be46408dd7d1c9387a9faac9c167b75e677bd952dfef6e7fc7221e"
    numeric_matrix = [1.0 -0.0; -2.5 0.0]
    numeric_io = HSquared._provenance_buffer("K_lambda")
    HSquared._provenance_write_u64(numeric_io, 2)
    HSquared._provenance_write_u64(numeric_io, 2)
    HSquared._provenance_write_strings(numeric_io, ["a", "b"])
    HSquared._provenance_write_strings(numeric_io, ["a", "b"])
    for value in numeric_matrix
        HSquared._provenance_write_float64(numeric_io, value)
    end
    @test bytes2hex(take!(numeric_io)) == numeric_golden_bytes
    @test HSquared._genomic_matrix_fingerprint("K_lambda", numeric_matrix, ["a", "b"]) ==
          numeric_golden_digest

    tiny_ids = ["a", "b", "c", "d"]
    tiny_markers = [0.0 1.0 2.0; 2.0 1.0 0.0; 1.0 0.0 1.0; 0.0 2.0 1.0]
    tiny_names = ["m1", "m2", "m3"]
    tiny = HSquared._genomic_activation_construction(
        tiny_markers, tiny_ids; marker_names = tiny_names,
    )
    @test tiny.p ≈ vec(sum(tiny_markers, dims = 1)) ./ (2 * length(tiny_ids))
    @test tiny.W ≈ tiny_markers .- 2 .* transpose(tiny.p)
    @test tiny.k ≈ 2 * sum(tiny.p .* (1 .- tiny.p))
    @test tiny.G ≈ tiny.W * transpose(tiny.W) / tiny.k
    @test tiny.K ≈ tiny.G + 0.01I
    @test tiny.K * tiny.Q ≈ I(4)

    # Tests of the tests: each frozen estimand choice changes the construction.
    half_p = fill(0.5, size(tiny_markers, 2))
    half_p_G = genomic_relationship_matrix(tiny_markers; allele_frequencies = half_p)
    @test maximum(abs.(half_p_G .- tiny.G)) > 1e-6
    wrong_denominator_G = tiny.W * transpose(tiny.W) / (tiny.k + 1.0)
    @test maximum(abs.(wrong_denominator_G .- tiny.G)) > 1e-6
    zero_ridge = HSquared._genomic_activation_construction(
        tiny_markers, tiny_ids; marker_names = tiny_names, ridge = 0.0,
    )
    @test zero_ridge.provenance.kernel_fingerprint != tiny.provenance.kernel_fingerprint
    @test zero_ridge.provenance.precision_fingerprint != tiny.provenance.precision_fingerprint
    @test tiny.provenance.relationship_source == "markers"
    @test tiny.provenance.relationship_method == "vanraden1"
    @test tiny.provenance.allele_frequency_source == "sample"
    @test tiny.provenance.relationship_scale == "K_lambda"
    @test tiny.provenance.ridge == 0.01
    @test tiny.provenance.scale_denominator == tiny.k
    for name in (:id_order_fingerprint, :marker_content_fingerprint,
                 :kernel_fingerprint, :precision_fingerprint)
        digest = getproperty(tiny.provenance, name)
        @test occursin(r"^[0-9a-f]{64}$", digest)
    end

    # +0.0 and -0.0 have one semantic fingerprint. Every other declared mutation is visible.
    signed_zero = copy(tiny_markers)
    signed_zero[1, 1] = -0.0
    zero_twin = HSquared._genomic_activation_construction(
        signed_zero, tiny_ids; marker_names = tiny_names,
    )
    @test zero_twin.provenance.marker_content_fingerprint ==
          tiny.provenance.marker_content_fingerprint
    @test HSquared._genomic_activation_construction(
        tiny_markers[:, 1:2], tiny_ids; marker_names = tiny_names[1:2],
    ).provenance.marker_content_fingerprint != tiny.provenance.marker_content_fingerprint
    @test HSquared._genomic_activation_construction(
        tiny_markers, reverse(tiny_ids); marker_names = tiny_names,
    ).provenance.marker_content_fingerprint != tiny.provenance.marker_content_fingerprint
    @test HSquared._genomic_activation_construction(
        tiny_markers, tiny_ids; marker_names = reverse(tiny_names),
    ).provenance.marker_content_fingerprint != tiny.provenance.marker_content_fingerprint
    changed_value = copy(tiny_markers); changed_value[1, 1] = 0.25
    @test HSquared._genomic_activation_construction(
        changed_value, tiny_ids; marker_names = tiny_names,
    ).provenance.marker_content_fingerprint != tiny.provenance.marker_content_fingerprint
    ridge_twin = HSquared._genomic_activation_construction(
        tiny_markers, tiny_ids; marker_names = tiny_names, ridge = 0.02,
    )
    @test ridge_twin.provenance.kernel_fingerprint != tiny.provenance.kernel_fingerprint
    @test ridge_twin.provenance.precision_fingerprint != tiny.provenance.precision_fingerprint

    supplied = HSquared._genomic_precision_provenance(tiny.Q, tiny_ids)
    @test supplied.relationship_source == "supplied_Ginv"
    @test supplied.relationship_method === nothing
    @test supplied.allele_frequency_source === nothing
    @test supplied.ridge === nothing
    @test supplied.scale_denominator === nothing
    @test supplied.relationship_scale == "inverse_of_supplied_precision"
    @test supplied.id_order_fingerprint == tiny.provenance.id_order_fingerprint
    @test supplied.precision_fingerprint == tiny.provenance.precision_fingerprint
    @test supplied.marker_content_fingerprint === nothing
    @test supplied.kernel_fingerprint === nothing

    @test_throws ArgumentError HSquared._genomic_activation_construction(
        tiny_markers, ["a", "a", "c", "d"]; marker_names = tiny_names,
    )
    @test_throws ArgumentError HSquared._genomic_activation_construction(
        tiny_markers, Any["a", missing, "c", "d"]; marker_names = tiny_names,
    )
    @test_throws ArgumentError HSquared._genomic_activation_construction(
        tiny_markers, Any["a", nothing, "c", "d"]; marker_names = tiny_names,
    )
    @test_throws ArgumentError HSquared._genomic_activation_construction(
        tiny_markers, tiny_ids; marker_names = ["m1", "m1", "m3"],
    )
    @test_throws ArgumentError HSquared._genomic_activation_construction(
        tiny_markers, tiny_ids; marker_names = Any["m1", missing, "m3"],
    )
    @test_throws ArgumentError HSquared._genomic_activation_construction(
        tiny_markers, tiny_ids; marker_names = tiny_names, ridge = Inf,
    )
    @test_throws ArgumentError HSquared._genomic_precision_provenance(
        [1.0 NaN; NaN 1.0], ["a", "b"],
    )

    fixture_dir = joinpath(@__DIR__, "fixtures", "genomic_public_activation_target")
    marker_header, marker_rows = _csv_strings_for_test(joinpath(fixture_dir, "markers.csv"))
    ids = vec(marker_rows[:, 1])
    marker_names = marker_header[2:end]
    markers = parse.(Float64, marker_rows[:, 2:end])
    construction = HSquared._genomic_activation_construction(
        markers, ids; marker_names = marker_names,
    )

    # Stream the large long-form target so the test never duplicates all matrices in strings.
    max_construction_diff = 0.0
    open(joinpath(fixture_dir, "expected_construction.csv"), "r") do fixture
        readline(fixture) == "quantity,row,column,value" || error("bad construction fixture header")
        for line in eachline(fixture)
            quantity, row, column, stored = split(line, ",")
            i = parse(Int, row); j = parse(Int, column); expected = parse(Float64, stored)
            observed = if quantity == "k"
                construction.k
            elseif quantity == "p"
                construction.p[i]
            else
                getproperty(construction, Symbol(quantity))[i, j]
            end
            max_construction_diff = max(max_construction_diff, abs(observed - expected))
        end
    end
    @test max_construction_diff <= 1e-10

    _, phenotype_rows = _csv_strings_for_test(joinpath(fixture_dir, "phenotypes.csv"))
    record_ids = vec(phenotype_rows[:, 2])
    x = parse.(Float64, phenotype_rows[:, 3])
    y = parse.(Float64, phenotype_rows[:, 4])
    id_to_row = Dict(id => i for (i, id) in enumerate(ids))
    record_rows = [id_to_row[id] for id in record_ids]
    X = hcat(ones(length(y)), x)
    Z = sparse(1:length(y), record_rows, 1.0, length(y), length(ids))
    marker_fit = fit_gblup_reml(y, X, Z, construction.Q; ids = ids)
    supplied_Q = genomic_relationship_inverse(
        genomic_relationship_matrix(markers); ridge = 0.01,
    )
    supplied_fit = fit_gblup_reml(y, X, Z, supplied_Q; ids = ids)
    @test marker_fit.converged && supplied_fit.converged
    @test breeding_values(marker_fit).ids == ids
    @test breeding_values(supplied_fit).ids == ids
    @test marker_fit.variance_components.sigma_a2 ≈
          supplied_fit.variance_components.sigma_a2 atol = 1e-10
    @test marker_fit.variance_components.sigma_e2 ≈
          supplied_fit.variance_components.sigma_e2 atol = 1e-10
    @test marker_fit.likelihood.beta ≈ supplied_fit.likelihood.beta atol = 1e-10
    @test breeding_values(marker_fit).values ≈ breeding_values(supplied_fit).values atol = 1e-10
    @test HSquared._genomic_precision_provenance(supplied_Q, ids).precision_fingerprint ==
          construction.provenance.precision_fingerprint

    _, fit_rows = _csv_strings_for_test(joinpath(fixture_dir, "expected_fit.csv"))
    scalar = Dict(fit_rows[i, 1] => fit_rows[i, 3]
                  for i in axes(fit_rows, 1) if isempty(fit_rows[i, 2]))
    @test parse(Int, scalar["seed"]) == 20270701
    @test parse(Int, scalar["n_genotyped"]) == 120
    @test parse(Int, scalar["n_markers"]) == 600
    @test parse(Int, scalar["n_records"]) == 120
    @test parse(Float64, scalar["sigma_g2"]) ≈ marker_fit.variance_components.sigma_a2 atol = 1e-8
    @test parse(Float64, scalar["sigma_e2"]) ≈ marker_fit.variance_components.sigma_e2 atol = 1e-8
    @test parse(Float64, scalar["genomic_variance_ratio"]) ≈ heritability(marker_fit) atol = 1e-8
    @test scalar["id_order_fingerprint"] == construction.provenance.id_order_fingerprint
    @test scalar["marker_content_fingerprint"] == construction.provenance.marker_content_fingerprint
    # The stored matrix hashes record the generator run. BLAS/LAPACK-last-bit differences can
    # change exact Float64 fingerprints across processes even when the serialized numeric target
    # agrees to tolerance; route identity is therefore pinned above within one engine run.
    @test occursin(r"^[0-9a-f]{64}$", scalar["kernel_fingerprint"])
    @test occursin(r"^[0-9a-f]{64}$", scalar["precision_fingerprint"])
    expected_gebv = Dict(fit_rows[i, 2] => parse(Float64, fit_rows[i, 3])
                         for i in axes(fit_rows, 1) if fit_rows[i, 1] == "gebv")
    expected_beta = Dict(parse(Int, fit_rows[i, 2]) => parse(Float64, fit_rows[i, 3])
                         for i in axes(fit_rows, 1) if fit_rows[i, 1] == "beta")
    @test maximum(abs.(marker_fit.likelihood.beta .-
                       [expected_beta[j] for j in eachindex(marker_fit.likelihood.beta)])) <= 1e-8
    @test maximum(abs.(breeding_values(marker_fit).values .-
                       [expected_gebv[id] for id in ids])) <= 1e-8

    # The old unregularized SNP-BLUP identity is not an identity for K = G + 0.01I.
    y_one = 1.0 .+ construction.W[:, 1] .+ collect(range(-0.2, 0.2; length = length(ids)))
    X_one = ones(length(ids), 1)
    Z_one = sparse(1.0I, length(ids), length(ids))
    ridged_gblup = fit_gblup(y_one, X_one, Z_one, construction.Q, 0.5, 0.5; ids = ids)
    unregularized_snp = fit_snp_blup(y_one, X_one, markers, 0.5, 0.5;
                                    ids = marker_names)
    @test maximum(abs.(breeding_values(ridged_gblup).values .- unregularized_snp.gebv)) > 1e-6
end

@testset "Sire-model fitted target fixture (#16)" begin
    fixture_dir = joinpath(@__DIR__, "fixtures", "sire_model_fitted_target")
    _, ped_rows = _csv_strings_for_test(joinpath(fixture_dir, "pedigree.csv"))
    ped = normalize_pedigree(ped_rows[:, 1], ped_rows[:, 2], ped_rows[:, 3])
    Ainv = pedigree_inverse(ped)

    _, pheno = _csv_strings_for_test(joinpath(fixture_dir, "phenotypes.csv"))
    record_sires = pheno[:, 2]
    x = parse.(Float64, pheno[:, 3])
    y = parse.(Float64, pheno[:, 4])
    X = hcat(ones(length(x)), x)
    Z = zeros(length(x), length(ped.ids))               # record -> SIRE incidence
    sire_index = Dict(id => i for (i, id) in enumerate(ped.ids))
    for (i, s) in enumerate(record_sires)
        Z[i, sire_index[s]] = 1.0
    end

    vc_names, vc_vals = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_variance_components.csv"))
    effects, beta_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_beta.csv"))
    ebv_ids, ebv_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_ebv.csv"))
    _, rel_expected = _named_matrix_csv_for_test(joinpath(fixture_dir, "expected_reliability.csv"))
    metadata = _metadata_csv_for_test(joinpath(fixture_dir, "expected_metadata.csv"))

    @test vc_names == ["sigma_s2", "sigma_e2"]
    @test effects == ["Intercept", "x"]
    @test ebv_ids == ped.ids
    sigma_s2 = vc_vals[1]; sigma_e2 = vc_vals[2]
    @test sigma_s2 > 0 && sigma_e2 > 0                   # interior, non-boundary target
    @test metadata["converged"] == "true"
    @test metadata["model"] == "sire"

    # Self-consistency: a sire model is an ordinary animal-model spec with a record->sire
    # Z and a sires-only Ainv; the engine sigma_a2 slot IS the sire variance. Henderson MME
    # at the stored components reproduces the serialized output (the fixture is the engine's
    # OWN fitted result via generate.jl); β/loglik/PEV agree across distinct numerical routes.
    mme = fit_animal_model(y, X, Z, Ainv; target = :henderson_mme,
                           variance_components = (sigma_a2 = sigma_s2, sigma_e2 = sigma_e2),
                           ids = ped.ids)
    @test fixed_effects(mme) ≈ vec(beta_expected) atol = 1e-6
    @test breeding_values(mme).ids == ped.ids
    @test breeding_values(mme).values ≈ vec(ebv_expected) atol = 1e-6
    @test reliability(mme).values ≈ rel_expected[:, 2] atol = 1e-6
    @test prediction_error_variance(mme).values ≈ rel_expected[:, 1] atol = 1e-6

    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    @test sparse_reml_loglik(spec, sigma_s2, sigma_e2).loglik ≈ parse(Float64, metadata["loglik"]) atol = 1e-6

    # Heritability mapping (honesty pin): a sire model's narrow-sense h² is
    # 4·σ²s/(σ²s+σ²e), NOT the engine's generic accessor σ²s/(σ²s+σ²e) (mislabelled for a
    # sire spec). The fixture stores the corrected h²; pin it AND pin that it differs from
    # the generic mapping, and the implied σ²a = 4·σ²s.
    @test parse(Float64, metadata["h2"]) ≈ 4 * sigma_s2 / (sigma_s2 + sigma_e2) atol = 1e-8
    @test !isapprox(parse(Float64, metadata["h2"]), sigma_s2 / (sigma_s2 + sigma_e2); atol = 1e-3)
    @test parse(Float64, metadata["sigma_a2_implied"]) ≈ 4 * sigma_s2 atol = 1e-8
    @test 0 < parse(Float64, metadata["h2"]) < 1        # a sane heritability

    # mutation / test-of-test: a corrupted serialized EBV is rejected
    corrupted = copy(vec(ebv_expected)); corrupted[1] += 0.1
    @test !isapprox(breeding_values(mme).values, corrupted; atol = 0.05)
end

@testset "Comparator target manifest (#49 coordination)" begin
    manifest_path = joinpath(@__DIR__, "fixtures", "comparator_targets.toml")
    manifest = TOML.parsefile(manifest_path)
    @test manifest["schema_version"] == 1
    @test occursin("not add external comparator evidence", manifest["claim_boundary"])

    targets = manifest["target"]
    ids = [target["id"] for target in targets]
    @test length(ids) == length(unique(ids))
    @test Set(ids) == Set([
        "animal_model_fitted_target",
        "sire_model_fitted_target",
        "phase4_multitrait_parity",
        "genomic_gblup_snpblup_target",
        "marker_scan_parity",
        "structured_covariance_parity",
        "non_gaussian_parity",
    ])

    allowed_evidence = Set([
        "julia_target",
        "julia_target_r_consumed",
        "julia_target_external_one_leg",
        "bridge_payload_fixture",
    ])
    for target in targets
        fixture_dir = joinpath(@__DIR__, "fixtures", target["fixture"])
        @test isdir(fixture_dir)
        @test target["evidence_type"] in allowed_evidence
        @test !isempty(target["capability_rows"])
        @test occursin("no", lowercase(target["boundary"])) ||
              occursin("not", lowercase(target["boundary"]))
        @test !isempty(strip(target["required_comparator"]))
        for file in target["required_files"]
            @test isfile(joinpath(fixture_dir, file))
        end
    end

    multivariate = only(target for target in targets if target["id"] == "phase4_multitrait_parity")
    @test multivariate["issue"] == 49
    @test occursin("sommer", multivariate["external_status"])
    @test occursin("second independent", multivariate["boundary"])

    genomic = only(target for target in targets if target["id"] == "genomic_gblup_snpblup_target")
    @test genomic["evidence_type"] == "julia_target_r_consumed"
    @test occursin("PR #84", genomic["external_status"])
    @test occursin("R internal consumer check", genomic["boundary"])
    @test occursin("no external genomic comparator", genomic["boundary"])

    marker_scan_target = only(target for target in targets if target["id"] == "marker_scan_parity")
    @test occursin("PR #83", marker_scan_target["external_status"])

    nongaussian_target = only(target for target in targets if target["id"] == "non_gaussian_parity")
    @test nongaussian_target["issue"] == 44
    @test nongaussian_target["evidence_type"] == "bridge_payload_fixture"
    @test occursin("no per-record varying-trial R activation", nongaussian_target["boundary"])

    sire_target = only(target for target in targets if target["id"] == "sire_model_fitted_target")
    @test sire_target["issue"] == 16
    @test sire_target["capability_rows"] == ["V1-SIRE-FIT"]
    @test occursin("sire", lowercase(sire_target["external_status"]))
    @test occursin("no", lowercase(sire_target["boundary"])) ||
          occursin("not", lowercase(sire_target["boundary"]))
end

# Loaded into its own module so the harness's own `include` of the BLUPF90
# packet does not replace the copy this file already loaded at line 9.
module ComparatorHarnessUnderTest
include(joinpath(@__DIR__, "..", "comparator", "run_targets.jl"))
end

@testset "Unified comparator harness (A11 validate-only)" begin
    H = ComparatorHarnessUnderTest

    manifest = TOML.parsefile(joinpath(@__DIR__, "fixtures", "comparator_targets.toml"))
    toml_ids = Set(target["id"] for target in manifest["target"])

    @testset "target accounting" begin
        @test H.TARGET_COUNT == length(toml_ids)
        @test Set(keys(H.ADAPTERS)) == toml_ids
        for target in manifest["target"]
            @test haskey(H.EXTERNAL_TIER, target["evidence_type"])
        end
        # No evidence_type may claim a completed external comparator. If one
        # ever does, that is a covered-flip decision, not a harness edit.
        @test !any(==("complete"), values(H.EXTERNAL_TIER))
    end

    @testset "CLI refuses to imply an external run" begin
        @test H.parse_cli(String[]).strict == false
        @test H.parse_cli(["--validate-only"]).write_manifest_file == true
        @test H.parse_cli(["--strict"]).strict == true
        @test H.parse_cli(["--no-write"]).write_manifest_file == false
        @test_throws ErrorException H.parse_cli(["--run"])
        @test_throws ErrorException H.parse_cli(["--nonsense"])
    end

    @testset "CSV validation catches rot, not just absence" begin
        mktempdir() do dir
            good = joinpath(dir, "good.csv")
            write(good, "name,value\nsigma_a2,1.5\nsigma_e2,0.5\n")
            @test H.validate_csv(good) === nothing

            ragged = joinpath(dir, "ragged.csv")
            write(ragged, "name,value\nsigma_a2,1.5\nsigma_e2\n")
            @test occursin("cell", H.validate_csv(ragged))

            nonfinite = joinpath(dir, "nonfinite.csv")
            write(nonfinite, "name,value\nsigma_a2,NaN\n")
            @test occursin("non-finite", H.validate_csv(nonfinite))

            headeronly = joinpath(dir, "headeronly.csv")
            write(headeronly, "name,value\n")
            @test occursin("fewer than 2", H.validate_csv(headeronly))

            # A non-finite value written as Inf is caught the same way.
            infinite = joinpath(dir, "inf.csv")
            write(infinite, "name,value\nsigma_a2,Inf\n")
            @test occursin("non-finite", H.validate_csv(infinite))
        end
    end

    @testset "validate-only run over all targets" begin
        out = H.run_harness(; write_manifest_file = false, verbose = false)
        entries = out.entries

        @test length(entries) == H.TARGET_COUNT
        @test Set(entry.id for entry in entries) == toml_ids
        @test all(entry.status in H.ALLOWED_STATUSES for entry in entries)
        @test all(entry.r_mirror in ("agree", "drift", "absent", "uncheckable") for entry in entries)
        @test all(entry.external_comparator in ("none", "one_leg", "complete") for entry in entries)

        # Every fixture in the repo validates, so every target carries a
        # SHA-256 rollup digest over its required files.
        @test all(length(entry.fixture_digest) == 64 for entry in entries)
        @test all(!isempty(entry.file_digests) for entry in entries)
        @test all(!isempty(entry.capability_rows) for entry in entries)

        text = out.manifest_text
        @test occursin("\"schema_version\": 2", text)
        @test occursin("\"mode\": \"validate-only\"", text)
        @test !occursin("\"mode\": \"run\"", text)
        @test occursin("no external comparator was run", text)
        @test occursin("\"external_comparator_complete\": 0", text)
    end

    @testset "cross-lane mirror parity is reported, not assumed" begin
        out = H.run_harness(; write_manifest_file = false, verbose = false)
        entries = out.entries

        # Byte drift between the two lanes must never read as validated: two
        # lanes comparing different data would agree about the wrong thing.
        for entry in entries
            entry.r_mirror == "drift" && @test entry.status == "gap"
        end

        if H.R_LANE !== nothing && H.R_FROZEN !== nothing
            @test !any(entry.r_mirror == "drift" for entry in entries)
            # The sire target is the one fixture the R lane has never mirrored.
            sire = only(entry for entry in entries if entry.id == "sire_model_fitted_target")
            @test sire.r_mirror == "absent"
            @test sire.status == "gap"
        end
    end
end

@testset "Real-data validation manifest (A13 three-tier ladder)" begin
    manifest_path = joinpath(@__DIR__, "..", "docs", "design", "real-data-validation-manifest.toml")
    manifest = TOML.parsefile(manifest_path)
    @test manifest["schema_version"] == 1
    @test manifest["lane"] == "HSquared.jl"
    @test occursin("does not promote any capability to covered", lowercase(manifest["claim_boundary"]))
    @test occursin("does not claim field-empirical", lowercase(manifest["claim_boundary"]))

    tier_summary = manifest["tier_summary"]
    @test occursin("Not empirical validation", tier_summary["tier_1"])
    @test occursin("Not field empirical", tier_summary["tier_2"])
    @test occursin("NOT STARTED", tier_summary["tier_4"])

    arcs = manifest["arc"]
    ids = [arc["id"] for arc in arcs]
    @test length(ids) == length(unique(ids))

    tiers_present = sort(unique(arc["tier"] for arc in arcs))
    @test tiers_present == [1, 2, 3, 4]

    tier_counts = Dict(t => count(arc -> arc["tier"] == t, arcs) for t in tiers_present)
    @test tier_counts[1] >= 5
    @test tier_counts[2] >= 4
    @test tier_counts[3] >= 3
    @test tier_counts[4] == 1

    allowed_origins = Set([
        "synthetic",
        "teaching-simulated",
        "published-textbook",
        "generated-comparator",
        "field-empirical",
    ])
    allowed_darwin = Set(["pending", "signed", "blocked"])
    allowed_ci = Set(["in-CI", "skip-guarded", "opt-in"])

    for arc in arcs
        @test arc["data_origin"] in allowed_origins
        @test arc["darwin_review"] in allowed_darwin
        @test arc["ci_policy"] in allowed_ci
        @test !isempty(strip(arc["claim_boundary"]))
        if arc["tier"] < 4
            boundary = lowercase(arc["claim_boundary"])
            @test occursin("not", boundary) ||
                  occursin("no", boundary) ||
                  occursin("only", boundary) ||
                  occursin("open", boundary) ||
                  occursin("internal", boundary) ||
                  occursin("test-of-test", boundary) ||
                  occursin("frozen", boundary)
        end
        if arc["tier"] < 4
            @test arc["data_origin"] != "field-empirical"
        end
    end

    gryphon = only(arc for arc in arcs if arc["id"] == "gryphon_bwt_reml")
    @test gryphon["tier"] == 2
    @test gryphon["data_origin"] == "teaching-simulated"
    @test occursin("Not field empirical", gryphon["claim_boundary"])

    placeholder = only(arc for arc in arcs if arc["id"] == "field_empirical_placeholder")
    @test placeholder["tier"] == 4
    @test placeholder["darwin_review"] == "blocked"
    @test occursin("NOT STARTED", placeholder["claim_boundary"])

    review = manifest["darwin_review"]
    @test review["status"] == "pending"
    @test review["signed_date"] == ""
    @test review["reviewer"] == ""
    @test length(review["questions"]) >= 3
    @test length(review["checklist"]) >= 3
    @test all(item -> item["status"] == "pending", review["checklist"])
    @test any(q -> "gryphon_bwt_reml" in q["arc_ids"], review["questions"])
end

@testset "FA t=4 K=1 local rank, uniqueness, and variance units" begin
    # Differential of vech(λλ' + diag(ψ)) with respect to (λ, ψ).
    function fa_jacobian(λ)
        J = zeros(10, 8)
        row = 0
        for i in 1:4, j in i:4
            row += 1
            J[row, i] += λ[j]
            J[row, j] += λ[i]
            if i == j
                J[row, 4 + i] = 1.0
            end
        end
        return J
    end

    λ = [0.9, 0.55, -0.35, 0.4]
    ψ = [0.35, 0.45, 0.55, 0.5]
    G = factor_analytic_covariance(reshape(λ, 4, 1), ψ)
    @test ledermann_slack(4, 1) == 4
    @test rank(fa_jacobian(λ)) == 8
    @test factor_analytic_covariance(reshape(-λ, 4, 1), ψ) ≈ G
    trait_order = [3, 1, 4, 2]
    @test factor_analytic_covariance(reshape(λ[trait_order], 4, 1), ψ[trait_order]) ≈
          G[trait_order, trait_order]
    # Three nonzero off-diagonal products recover each loading square,
    # hence ψ_i = G_ii - λ_i², up to the single global loading sign.
    pairs = ((2, 3), (1, 3), (1, 2), (1, 2))
    ψ_recovered = [G[i, i] - G[i, j] * G[i, k] / G[j, k]
                   for (i, (j, k)) in enumerate(pairs)]
    @test ψ_recovered ≈ ψ

    # Positive Ledermann slack alone does not identify ψ: with only two
    # nonzero loadings, their product is fixed while their squares can move.
    λ_sparse = [1.0, 1.0, 0.0, 0.0]
    ψ_sparse = ones(4)
    c = 1.1
    λ_alternative = [c, inv(c), 0.0, 0.0]
    ψ_alternative = [2 - c^2, 2 - inv(c)^2, 1.0, 1.0]
    @test minimum(ψ_alternative) > FA_UNIQUENESS_FLOOR
    @test rank(fa_jacobian(λ_sparse)) == 7
    @test ψ_alternative != ψ_sparse
    @test factor_analytic_covariance(reshape(λ_sparse, 4, 1), ψ_sparse) ≈
          factor_analytic_covariance(reshape(λ_alternative, 4, 1), ψ_alternative)
    # The LRT still computes a nominal tail for this singular FA point; its
    # note must not certify regularity from the rotation-adjusted df alone.
    G_sparse = factor_analytic_covariance(reshape(λ_sparse, 4, 1), ψ_sparse)
    fa_null = (genetic_covariance = G_sparse, genetic_structure = :factor_analytic,
               genetic_rank = 1, loglik = -100.0, converged = true)
    unrestricted = (genetic_covariance = G_sparse, genetic_structure = :unstructured,
                    genetic_rank = nothing, loglik = -95.0, converged = true)
    lrt = covariance_structure_lrt(fa_null, unrestricted)
    @test lrt.df == 2
    @test lrt.reference == :chisq
    @test occursin("nominal", lrt.note)
    @test !occursin("exact", lrt.note)

    # ψ is a variance: multiplying trait values by c multiplies λ by c and
    # ψ by c². The frozen 1e-4 fitter floor stays absolute, so its admissible
    # start region changes near the floor even though the covariance scales.
    near_floor = fill(2 * FA_UNIQUENESS_FLOOR, 4)
    scale = 0.5
    @test factor_analytic_covariance(reshape(scale .* λ, 4, 1), scale^2 .* near_floor) ≈
          scale^2 .* factor_analytic_covariance(reshape(λ, 4, 1), near_floor)
    @test all(isfinite, HSquared._fa_uniqueness_to_unconstrained(near_floor))
    @test_throws ArgumentError HSquared._fa_uniqueness_to_unconstrained(scale^2 .* near_floor)
end

@testset "Phase 4B structured genetic covariance (diag/lowrank/fa)" begin
    @test diagonal_covariance([1.0, 2.0, 3.0]) == Matrix(Diagonal([1.0, 2.0, 3.0]))
    Λ = reshape([1.0, -2.0], 2, 1)
    @test lowrank_covariance(Λ) ≈ Λ * transpose(Λ)
    @test factor_analytic_covariance(Λ, [0.5, 0.25]) ≈ Λ * transpose(Λ) + Diagonal([0.5, 0.25])
    Λraw = [-2.0 0.1; 1.0 -3.0; 0.5 2.0]
    Λcanon = HSquared._canonicalize_loadings(Λraw)
    @test Λraw[1, 1] == -2.0
    @test Λcanon[:, 1] == [2.0, -1.0, -0.5]
    @test Λcanon[:, 2] == [-0.1, 3.0, -2.0]
    @test Λcanon * transpose(Λcanon) ≈ Λraw * transpose(Λraw)
    @test_throws ArgumentError HSquared._canonicalize_loadings(zeros(0, 1))
    @test_throws ArgumentError diagonal_covariance([1.0, 0.0])
    @test_throws ArgumentError lowrank_covariance(reshape([0.0, 1.0], 2, 1))
    @test_throws ArgumentError factor_analytic_covariance(Λ, [0.5, -0.1])
    @test_throws ArgumentError factor_analytic_covariance(zeros(0, 1), Float64[])

    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y1 = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    Y2 = hcat(y1, reverse(y1))
    X = ones(8, 1)
    Z = Matrix(1.0I, 8, 8)
    h = HSquared._multivariate_reml_loglik

    full = fit_multivariate_reml(Y2, X, Z, Ainv)
    @test genetic_structure(full) == (structure = :unstructured, rank = nothing)
    @test genetic_loadings(full) === nothing
    @test genetic_uniqueness(full) === nothing

    diagfit = fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :diagonal)
    @test diagfit.converged
    @test diagfit.genetic_structure == :diagonal
    @test diagfit.genetic_rank === nothing
    @test diagfit.genetic_loadings === nothing
    @test diagfit.genetic_uniqueness ≈ diag(diagfit.genetic_covariance)
    @test genetic_structure(diagfit) == (structure = :diagonal, rank = nothing)
    @test genetic_loadings(diagfit) === nothing
    diag_uniq = genetic_uniqueness(diagfit)
    @test diag_uniq ≈ diagfit.genetic_uniqueness
    diag_uniq[1] = -1.0
    @test diagfit.genetic_uniqueness[1] > 0
    @test diagfit.genetic_covariance[1, 2] == 0.0
    @test diagfit.loglik ≈ h(Y2, X, Z, Ainv, diagfit.genetic_covariance, diagfit.residual_covariance) atol = 1e-6
    @test diagfit.loglik <= full.loglik + 1e-6

    low = fit_multivariate_reml(Y2, X, Z, Ainv;
        genetic_structure = :lowrank,
        rank = 1,
        initial = (loadings = reshape([0.7, -0.4], 2, 1), R0 = [1.0 0.0; 0.0 1.0]))
    @test low.converged
    @test low.genetic_structure == :lowrank
    @test low.genetic_rank == 1
    @test genetic_structure(low) == (structure = :lowrank, rank = 1)
    @test low.genetic_covariance ≈ lowrank_covariance(low.genetic_loadings) atol = 1e-8
    @test low.genetic_loadings[argmax(abs.(low.genetic_loadings[:, 1])), 1] >= 0
    @test minimum(eigvals(Symmetric(low.genetic_covariance))) >= -1e-8
    @test low.genetic_uniqueness === nothing   # pure low-rank G = ΛΛ' has NO specific variance
    low_loadings = genetic_loadings(low)
    @test low_loadings ≈ low.genetic_loadings
    low_loadings[1, 1] = -99.0
    @test low.genetic_loadings[1, 1] != -99.0
    @test genetic_uniqueness(low) === nothing  # accessor returns nothing for low-rank
    @test low.loglik ≈ h(Y2, X, Z, Ainv, low.genetic_covariance, low.residual_covariance) atol = 1e-6
    @test low.loglik <= full.loglik + 1e-6

    fa = fit_multivariate_reml(Y2, X, Z, Ainv;
        genetic_structure = :factor_analytic,
        rank = 1,
        initial = (loadings = reshape([0.5, -0.3], 2, 1), uniqueness = [0.4, 0.4], R0 = [1.0 0.0; 0.0 1.0]))
    @test fa.converged
    @test fa.genetic_structure == :factor_analytic
    @test fa.genetic_rank == 1
    @test genetic_structure(fa) == (structure = :factor_analytic, rank = 1)
    @test all(fa.genetic_uniqueness .>= FA_UNIQUENESS_FLOOR)
    @test fa.genetic_covariance ≈ factor_analytic_covariance(fa.genetic_loadings, fa.genetic_uniqueness) atol = 1e-8
    @test fa.genetic_loadings[argmax(abs.(fa.genetic_loadings[:, 1])), 1] >= 0
    fa_loadings = genetic_loadings(fa)
    @test fa_loadings ≈ fa.genetic_loadings
    fa_loadings[1, 1] = -99.0
    @test fa.genetic_loadings[1, 1] != -99.0
    fa_uniq = genetic_uniqueness(fa)
    @test fa_uniq ≈ fa.genetic_uniqueness
    fa_uniq[1] = -99.0
    @test fa.genetic_uniqueness[1] > 0
    @test isposdef(Symmetric(fa.genetic_covariance))
    @test fa.loglik ≈ h(Y2, X, Z, Ainv, fa.genetic_covariance, fa.residual_covariance) atol = 1e-6
    @test fa.loglik <= full.loglik + 1e-6

    @test_throws ArgumentError genetic_structure((foo = 1,))
    @test_throws ArgumentError genetic_loadings((foo = 1,))
    @test_throws ArgumentError genetic_uniqueness((foo = 1,))
    @test_throws ArgumentError fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :lowrank)
    @test_throws ArgumentError fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :factor_analytic, rank = 0)
    @test_throws ArgumentError fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :unknown)

    # multivariate_result_payload — bridge-ready :diagonal/:unstructured payload (#42 scoped,
    # the rotation-free subset; unblocks the R-lane diagonal-vs-unstructured LRT)
    pd = multivariate_result_payload(diagfit)
    @test pd.engine == "HSquared.jl"
    @test pd.target == "multivariate_reml"
    @test pd.genetic_structure == "diagonal"
    @test pd.n_traits == 2
    @test pd.genetic_variances ≈ diag(pd.genetic_covariance)
    @test pd.genetic_covariance[1, 2] == 0.0          # diagonal => no genetic covariance surfaced
    @test pd.n_genetic_params == 2                    # diagonal: t
    @test pd.loglik ≈ diagfit.loglik
    @test pd.heritability ≈ diagfit.heritability
    @test pd.fixed_effects ≈ diagfit.beta
    @test pd.breeding_values.values == diagfit.breeding_values.values
    @test pd.converged == diagfit.converged
    @test !hasproperty(pd, :genetic_loadings)         # rotation-arbitrary loadings NOT surfaced
    @test !hasproperty(pd, :genetic_uniqueness)

    pu = multivariate_result_payload(full)
    @test pu.genetic_structure == "unstructured"
    @test pu.n_genetic_params == 3                    # unstructured: t(t+1)/2

    # the diagonal-vs-unstructured LRT df is just the difference of the counts (interior null)
    lrt = covariance_structure_lrt(diagfit, full)
    @test lrt.df == pu.n_genetic_params - pd.n_genetic_params == 1   # t(t-1)/2
    @test lrt.boundary == false

    # lowrank/fa are gated at the engine boundary — payload refuses them (rotation-nonidentified)
    @test_throws ArgumentError multivariate_result_payload(low)
    @test_throws ArgumentError multivariate_result_payload(fa)

    # structured_genetic_payload — the rotation-gated companion: bridges :lowrank /
    # :factor_analytic via rotation-INVARIANT functionals of G (eigenstructure + Ψ),
    # NEVER the rotation-nonidentified loadings (#42 / FA convention).
    for (sfit, sname) in ((low, "lowrank"), (fa, "factor_analytic"))
        sp = structured_genetic_payload(sfit)
        @test sp.engine == "HSquared.jl"
        @test sp.target == "multivariate_reml_structured"
        @test sp.genetic_structure == sname
        @test sp.genetic_rank == 1
        @test sp.rotation_invariant && sp.loadings_excluded
        @test sp.traits == collect(sfit.traits)
        @test sp.genetic_uniqueness == sfit.genetic_uniqueness
        @test sp.genetic_uniqueness_identification ==
              (sname == "factor_analytic" ? :not_assessed_by_fit : nothing)
        @test !(:genetic_loadings in keys(sp))              # hard contract: no raw loadings
        @test sp.genetic_covariance ≈ Matrix(sfit.genetic_covariance) atol = 1e-10
        @test sp.genetic_variances ≈ diag(sfit.genetic_covariance)
        spca = genetic_pca(sfit.genetic_covariance)         # eigenstructure is rotation-invariant
        @test sp.genetic_eigenvalues ≈ spca.values
        @test sp.genetic_principal_axes ≈ spca.vectors
        @test sp.mean_evolvability ≈ mean_evolvability(sfit.genetic_covariance)
        @test sp.heritability ≈ sfit.heritability
        @test sp.fixed_effects ≈ sfit.beta
        @test sp.breeding_values.values == sfit.breeding_values.values
        @test sp.loglik ≈ sfit.loglik
    end
    @test structured_genetic_payload(low).genetic_uniqueness === nothing  # pure low-rank: no Ψ
    @test all(structured_genetic_payload(fa).genetic_uniqueness .> 0)     # FA: positive Ψ
    # rotation-free structures route to multivariate_result_payload, not here
    @test_throws ArgumentError structured_genetic_payload(diagfit)
    @test_throws ArgumentError structured_genetic_payload(full)
    @test_throws ArgumentError structured_genetic_payload((foo = 1,))
end

@testset "Phase 6 non-Gaussian Laplace marginal (foundation)" begin
    ped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    X = ones(3, 1)
    Z = sparse(1.0I, 3, 3)
    sa2 = 1.3
    se2 = 0.7

    # (1) The Gaussian family is exact: the Laplace marginal (integrating β + u)
    # reduces to the REML log-likelihood, and the mode equals the Henderson MME
    # solution at (sa2, se2).
    yg = [1.0, 2.5, 4.0]
    spec = animal_model_spec(yg, X, Z, Ainv; ids = ped.ids, method = :REML)
    lap = HSquared.laplace_marginal_loglik(yg, X, Z, Ainv, sa2, HSquared.GaussianResponse(se2))
    @test lap.converged
    @test lap.loglik ≈ sparse_reml_loglik(spec, sa2, se2).loglik rtol = 1e-8
    @test lap.u ≈ breeding_values(henderson_mme(spec, sa2, se2)).values rtol = 1e-7 atol = 1e-9

    # (2) Poisson family: the Newton mode solves the penalized score equation.
    yp = [3.0, 5.0, 8.0]
    pf = HSquared.laplace_marginal_loglik(yp, X, Z, Ainv, sa2, HSquared.PoissonResponse())
    @test pf.converged
    @test pf.gradient_norm < 1e-8
    @test isfinite(pf.loglik)

    # (3) per-family kernels: score = dℓ/dη, weight = -d²ℓ/dη² (finite differences)
    for fam in (HSquared.GaussianResponse(se2), HSquared.PoissonResponse())
        y0 = 4.0; η0 = 0.3
        ll(η) = HSquared._fam_loglik(fam, y0, η)
        h1 = 1e-6
        @test HSquared._fam_score(fam, y0, η0) ≈ (ll(η0 + h1) - ll(η0 - h1)) / (2h1) rtol = 1e-5
        h2 = 1e-4   # larger step for the 2nd difference (1e-6 is roundoff-dominated ÷ h²)
        @test HSquared._fam_weight(fam, y0, η0) ≈
              -(ll(η0 + h2) - 2ll(η0) + ll(η0 - h2)) / h2^2 rtol = 1e-3
    end

    # guard
    @test_throws ArgumentError HSquared.laplace_marginal_loglik(yg, X, Z, Ainv, -1.0,
                                                                HSquared.GaussianResponse(se2))
end

@testset "Phase 6 variational (VA) marginal (foundation)" begin
    ped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    X = ones(3, 1)
    Z = sparse(1.0I, 3, 3)
    sa2 = 1.3
    se2 = 0.7

    # T1 — Gaussian exactness (primary gate): full-covariance VA-ELBO is tight and
    # equals both the Laplace marginal and the REML log-likelihood; the variational
    # mean is the BLUP and S is the Henderson MME u-block inverse.
    yg = [1.0, 2.5, 4.0]
    spec = animal_model_spec(yg, X, Z, Ainv; ids = ped.ids, method = :REML)
    va = HSquared.variational_marginal_loglik(yg, X, Z, Ainv, sa2, HSquared.GaussianResponse(se2))
    lap = HSquared.laplace_marginal_loglik(yg, X, Z, Ainv, sa2, HSquared.GaussianResponse(se2))
    @test va.converged
    @test va.covariance === :full
    @test va.elbo ≈ lap.loglik rtol = 1e-8
    @test va.elbo ≈ sparse_reml_loglik(spec, sa2, se2).loglik rtol = 1e-8
    @test va.elbo <= lap.loglik + 1e-9                  # ELBO ≤ true marginal (tight for Gaussian)
    @test va.m ≈ breeding_values(henderson_mme(spec, sa2, se2)).values rtol = 1e-7 atol = 1e-9
    Huu = transpose(Matrix(Z)) * ((1 / se2) .* Matrix(Z)) .+ Matrix(Ainv) ./ sa2
    @test va.S ≈ inv(Symmetric(Huu)) rtol = 1e-7

    # T3 — Poisson: the variational optimum solves the ELBO stationarity equation.
    yp = [3.0, 5.0, 8.0]
    vp = HSquared.variational_marginal_loglik(yp, X, Z, Ainv, sa2, HSquared.PoissonResponse())
    @test vp.converged
    @test vp.gradient_norm < 1e-8
    @test isfinite(vp.elbo)
    # NB: do not assert va.elbo <= laplace.loglik — the Laplace value itself lies
    # below the true Poisson marginal, so the two approximations do not bound
    # each other (a proper Poisson-value gate vs Gauss–Hermite is future work).

    # T5 — per-family expected-loglik / weight closed forms (pin the Poisson
    # normalizer that the Gaussian-only value gate cannot catch).
    gf = HSquared.GaussianResponse(se2)
    @test HSquared._fam_expected_loglik(gf, 4.0, 0.3, 0.5) ≈
          HSquared._fam_loglik(gf, 4.0, 0.3) - 0.5 * 0.5 / se2 rtol = 1e-12
    @test HSquared._fam_expected_loglik(HSquared.PoissonResponse(), 4.0, 0.3, 0.5) ≈
          4.0 * 0.3 - exp(0.3 + 0.25) - HSquared._logfactorial(4.0) rtol = 1e-12
    @test HSquared._fam_expected_weight(HSquared.PoissonResponse(), 0.3, 0.5) ≈ exp(0.3 + 0.25) rtol = 1e-12

    # :diagonal (mean-field) VA: converges and is a LOOSER lower bound than full
    # covariance (β-fixed, where the ELBO is a proper lower bound on log p(y)).
    X0 = zeros(3, 0)
    vfull = HSquared.variational_marginal_loglik(yp, X0, Z, Ainv, sa2, HSquared.PoissonResponse(); covariance = :full)
    vdiag = HSquared.variational_marginal_loglik(yp, X0, Z, Ainv, sa2, HSquared.PoissonResponse(); covariance = :diagonal)
    @test vdiag.converged && vdiag.covariance === :diagonal
    @test vfull.elbo >= vdiag.elbo - 1e-9               # richer q ⇒ tighter bound
    @test_throws ArgumentError HSquared.variational_marginal_loglik(yg, X, Z, Ainv, sa2,
        HSquared.GaussianResponse(se2); covariance = :bogus)
end

@testset "Phase 6 non-Gaussian family hardening" begin
    ped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    X = ones(3, 1)
    Z = sparse(1.0I, 3, 3)
    sa2 = 1.3
    # GaussianResponse requires sigma_e2 > 0
    @test_throws ArgumentError HSquared.GaussianResponse(-1.0)
    @test_throws ArgumentError HSquared.GaussianResponse(0.0)
    # Poisson requires non-negative integer counts (both marginals)
    @test_throws ArgumentError HSquared.laplace_marginal_loglik([1.5, 2.0, 3.0], X, Z, Ainv, sa2, HSquared.PoissonResponse())
    @test_throws ArgumentError HSquared.variational_marginal_loglik([1.0, 2.0, -3.0], X, Z, Ainv, sa2, HSquared.PoissonResponse())
    # a non-converged fit returns NaN (not a finite non-mode value), flagged converged=false
    r1 = HSquared.laplace_marginal_loglik([3.0, 5.0, 8.0], X, Z, Ainv, sa2, HSquared.PoissonResponse(); maxiter = 1)
    @test !r1.converged && isnan(r1.loglik)
    v1 = HSquared.variational_marginal_loglik([3.0, 5.0, 8.0], X, Z, Ainv, sa2, HSquared.PoissonResponse(); maxiter = 1)
    @test !v1.converged && isnan(v1.elbo)
end

@testset "Phase 6 Poisson marginal value vs Gauss–Hermite (β-fixed)" begin
    # The honest Poisson-VALUE gate: against an independent tensor Gauss–Hermite
    # quadrature of the true marginal ∫ ∏ Poisson(yᵢ | exp((Zu)ᵢ))·N(u; 0, A·σ²a) du
    # (β-fixed via a zero-column X), the VA ELBO is a valid LOWER BOUND and the
    # Laplace value is close (not a bound).
    ped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    Z = sparse(1.0I, 3, 3)
    sa2 = 1.3
    yp = [3.0, 5.0, 8.0]
    X0 = zeros(3, 0)                      # β-fixed (no fixed effects)

    _gh(m) = (E = eigen(SymTridiagonal(zeros(m), [sqrt(k / 2) for k in 1:m-1]));
              (E.values, sqrt(π) .* (E.vectors[1, :] .^ 2)))
    function _poisson_marginal(y, Zd, G, m)
        x, w = _gh(m)
        L = cholesky(Symmetric(G)).L
        n = length(y); qd = size(Zd, 2)
        tot = 0.0
        for idx in CartesianIndices(ntuple(_ -> m, qd))
            z = [sqrt(2) * x[idx[j]] for j in 1:qd]
            wt = prod(w[idx[j]] / sqrt(π) for j in 1:qd)
            η = Zd * (L * z)
            ll = sum(y[i] * η[i] - exp(η[i]) - HSquared._logfactorial(y[i]) for i in 1:n)
            tot += wt * exp(ll)
        end
        return log(tot)
    end

    G = inv(Symmetric(Matrix(Ainv))) .* sa2
    R = _poisson_marginal(yp, Matrix(Z), G, 24)
    lap = HSquared.laplace_marginal_loglik(yp, X0, Z, Ainv, sa2, HSquared.PoissonResponse())
    va = HSquared.variational_marginal_loglik(yp, X0, Z, Ainv, sa2, HSquared.PoissonResponse())
    @test lap.converged && va.converged
    @test va.elbo <= R + 1e-6            # ELBO is a valid lower bound on log p(y)
    @test isapprox(lap.loglik, R; atol = 5e-2)   # Laplace close to the true marginal (documents the gap)
end

@testset "Phase 6 public (exported) non-Gaussian fitting API" begin
    # fit_laplace_reml and laplace_reml_interval are now part of the public
    # (experimental) surface — exercise them UNQUALIFIED (no HSquared. prefix).
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    Z = sparse(1.0I, 8, 8)
    X = ones(8, 1)

    # Gaussian non-Gaussian fit equals the exact sparse REML (the validated gate)
    yg = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    fg = fit_laplace_reml(yg, X, Z, Ainv; family = :gaussian, ids = ped.ids,
                          initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    sr = fit_sparse_reml(animal_model_spec(yg, X, Z, Ainv; ids = ped.ids, method = :REML);
                         initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test fg.converged
    @test fg.marginal_loglik ≈ sr.likelihood.loglik rtol = 1e-6

    # Poisson fit + the exported profile interval. Repeated records give this
    # fixture an interior variance estimate, so the point-fit boundary guard
    # does not prevent endpoint checks.
    groups = repeat(1:8, inner = 8)
    Zp = sparse(1:length(groups), groups, ones(length(groups)), length(groups), 8)
    yp = Float64.(repeat([1, 1, 1, 2, 2, 15, 16, 17], inner = 8))
    Xp = ones(length(yp), 1)
    fp = fit_laplace_reml(yp, Xp, Zp, Ainv; family = :poisson, initial = (sigma_a2 = 1.0,))
    @test fp.family === :poisson && fp.converged
    ci = laplace_reml_interval(yp, Xp, Zp, Ainv; family = :poisson, level = 0.95)
    @test ci.lower < ci.sigma_a2 < ci.upper
    @test ci.level == 0.95

    # fitted-object extractor API (same contract as AnimalModelFit; distinct type,
    # so it does NOT collide with the multivariate NamedTuple extractors)
    @test fg isa HSquared.NonGaussianFit
    bv = breeding_values(fg)
    @test bv isa HSquared.BreedingValues
    @test bv.values == fg.breeding_values           # function wraps the field vector
    @test bv.ids == ped.ids                          # ids threaded through
    @test length(bv.values) == 8
    @test variance_components(fg) === fg.variance_components
    @test fixed_effects(fg) == fg.beta
    @test EBV(fg).values == bv.values
    # ids default to 1:q when not supplied
    @test breeding_values(fp).ids == collect(1:8)
end

@testset "Phase 6 MarginalMethod dispatch + non-Gaussian bridge payload (#44)" begin
    # MarginalMethod dispatch: canonical mapping the bridge uses for the R-facing
    # method name; accepts engine (:laplace/:variational) and DRM-style (:LA/:VA).
    @test HSquared._marginal_method(:laplace) === HSquared.Laplace()
    @test HSquared._marginal_method(:LA) === HSquared.Laplace()
    @test HSquared._marginal_method(:variational) === HSquared.Variational()
    @test HSquared._marginal_method(:VA) === HSquared.Variational()
    @test HSquared._marginal_method(HSquared.Variational()) === HSquared.Variational()
    @test_throws ArgumentError HSquared._marginal_method(:nope)
    @test HSquared._marginal_method_string(HSquared.Laplace()) == "laplace"
    @test HSquared._marginal_method_string(HSquared.Variational()) == "variational"
    @test HSquared._marginal_method_symbol(HSquared.Laplace()) === :laplace
    @test HSquared._marginal_method_symbol(HSquared.Variational()) === :variational

    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    Z = sparse(1.0I, 8, 8)
    X = ones(8, 1)

    # Poisson fit (single variance component), :laplace marginal
    yp = [3.0, 5.0, 8.0, 4.0, 6.0, 2.0, 5.0, 7.0]
    fp = fit_laplace_reml(yp, X, Z, Ainv; family = :poisson, ids = ped.ids,
                          initial = (sigma_a2 = 1.0,))
    pp = nongaussian_result_payload(fp)
    @test propertynames(pp) == (
        :engine, :target, :family, :n_trials, :dispersion, :method, :variance_components,
        :fixed_effects, :breeding_values, :loglik, :converged,
    )
    @test pp.dispersion === nothing   # ρ only set for the beta-binomial family
    @test pp.engine == "HSquared.jl"
    @test pp.target == "nongaussian_reml"
    @test pp.family == "poisson"
    @test pp.n_trials === nothing          # only :binomial carries a trials denominator
    @test pp.method == "laplace"
    @test pp.variance_components === fp.variance_components
    @test pp.fixed_effects == fp.beta
    @test pp.breeding_values.ids == ped.ids
    @test pp.breeding_values.values == fp.breeding_values
    @test pp.loglik == fp.marginal_loglik
    @test pp.converged == (fp.converged && !fp.boundary)   # #345: boundary fits report converged = false
    # HONESTY: NO heritability field (the payload shape is family-uniform)
    @test !hasproperty(pp, :heritability)

    # Gaussian fit (two variance components), :variational marginal -> "variational"
    yg = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    fgv = fit_laplace_reml(yg, X, Z, Ainv; family = :gaussian, marginal = :variational,
                           ids = ped.ids, initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    pg = nongaussian_result_payload(fgv)
    @test pg.family == "gaussian"
    @test pg.method == "variational"
    @test pg.n_trials === nothing
    @test haskey(pg.variance_components, :sigma_a2)
    @test haskey(pg.variance_components, :sigma_e2)
    @test pg.loglik == fgv.marginal_loglik
    @test !hasproperty(pg, :heritability)

    # Binomial fit: the payload is self-describing — it carries the trials denominator
    yb = [3, 5, 8, 4, 6, 2, 5, 7]
    fb = fit_laplace_reml(yb, X, Z, Ainv; family = :binomial, n_trials = 10,
                          ids = ped.ids, initial = (sigma_a2 = 1.0,))
    pb = nongaussian_result_payload(fb)
    @test pb.family == "binomial"
    @test pb.n_trials == 10
    @test fb.n_trials == 10

    # The MarginalMethod dispatch is wired into the fitter: :LA / :VA aliases work
    # and store the canonical symbol; value-preserving vs :laplace / :variational.
    fp_la = fit_laplace_reml(yp, X, Z, Ainv; family = :poisson, marginal = :LA,
                             ids = ped.ids, initial = (sigma_a2 = 1.0,))
    @test fp_la.marginal === :laplace
    @test fp_la.marginal_loglik == fp.marginal_loglik
    fgv_va = fit_laplace_reml(yg, X, Z, Ainv; family = :gaussian, marginal = :VA,
                              ids = ped.ids, initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test fgv_va.marginal === :variational
    @test fgv_va.marginal_loglik == fgv.marginal_loglik

    # payload arrays are copies (mutating must not corrupt the fit)
    pp.fixed_effects[1] = NaN
    @test !isnan(fp.beta[1])
    pp.breeding_values.values[1] = NaN
    @test !isnan(fp.breeding_values[1])
    pp.breeding_values.ids[1] = "MUT"
    @test fp.ids[1] != "MUT"               # ids are copied too (symmetry with values)
end

@testset "Phase 6 non-Gaussian parity fixture (#44)" begin
    fixture_dir = joinpath(@__DIR__, "fixtures", "non_gaussian_parity")

    _, ped_rows = _csv_strings_for_test(joinpath(fixture_dir, "pedigree.csv"))
    ped = normalize_pedigree(ped_rows[:, 1], ped_rows[:, 2], ped_rows[:, 3])
    Ainv = pedigree_inverse(ped)

    _, poisson_rows = _csv_strings_for_test(joinpath(fixture_dir, "poisson_phenotypes.csv"))
    _, binomial_rows = _csv_strings_for_test(joinpath(fixture_dir, "binomial_phenotypes.csv"))
    @test vec(poisson_rows[:, 1]) == ped.ids
    @test vec(binomial_rows[:, 1]) == ped.ids

    X = [ones(length(ped.ids)) parse.(Float64, poisson_rows[:, 3])]
    @test X[:, 2] == parse.(Float64, binomial_rows[:, 4])
    Z = sparse(1.0I, length(ped.ids), length(ped.ids))

    metadata_header, metadata_rows =
        _csv_strings_for_test(joinpath(fixture_dir, "expected_payload_metadata.csv"))
    @test metadata_header == ["case", "field", "value"]
    metadata = Dict((metadata_rows[i, 1], metadata_rows[i, 2]) => metadata_rows[i, 3]
                    for i in axes(metadata_rows, 1))

    _, vc_rows = _csv_strings_for_test(joinpath(fixture_dir, "expected_variance_components.csv"))
    variance_components_expected =
        Dict((vc_rows[i, 1], vc_rows[i, 2]) => parse(Float64, vc_rows[i, 3])
             for i in axes(vc_rows, 1))
    _, fixed_rows = _csv_strings_for_test(joinpath(fixture_dir, "expected_fixed_effects.csv"))
    fixed_expected = Dict((fixed_rows[i, 1], fixed_rows[i, 2]) => parse(Float64, fixed_rows[i, 3])
                          for i in axes(fixed_rows, 1))
    _, ebv_rows = _csv_strings_for_test(joinpath(fixture_dir, "expected_breeding_values.csv"))
    ebv_expected = Dict((ebv_rows[i, 1], ebv_rows[i, 2]) => parse(Float64, ebv_rows[i, 3])
                        for i in axes(ebv_rows, 1))

    cases = [
        (
            id = "poisson_laplace",
            fit = fit_laplace_reml(
                parse.(Float64, poisson_rows[:, 2]),
                X,
                Z,
                Ainv;
                family = :poisson,
                marginal = :LA,
                ids = ped.ids,
                initial = (sigma_a2 = 1.0,),
                iterations = 500,
            ),
        ),
        (
            id = "binomial_vector_variational",
            fit = fit_laplace_reml(
                parse.(Float64, binomial_rows[:, 2]),
                X,
                Z,
                Ainv;
                family = :binomial,
                n_trials = parse.(Int, binomial_rows[:, 3]),
                marginal = :VA,
                ids = ped.ids,
                initial = (sigma_a2 = 1.0,),
                iterations = 500,
            ),
        ),
    ]

    for case in cases
        payload = nongaussian_result_payload(case.fit)
        @test propertynames(payload) == (
            :engine,
            :target,
            :family,
            :n_trials,
            :dispersion,
            :method,
            :variance_components,
            :fixed_effects,
            :breeding_values,
            :loglik,
            :converged,
        )
        @test !hasproperty(payload, :heritability)
        @test payload.dispersion === nothing   # ρ only set for the beta-binomial family
        @test payload.engine == metadata[(case.id, "engine")]
        @test payload.target == metadata[(case.id, "target")]
        @test payload.family == metadata[(case.id, "family")]
        @test payload.method == metadata[(case.id, "method")]
        @test payload.converged == (metadata[(case.id, "converged")] == "true")
        @test payload.converged
        payload_atol = 1e-5
        @test payload.loglik ≈ parse(Float64, metadata[(case.id, "loglik")]) atol = payload_atol
        @test length(payload.fixed_effects) == parse(Int, metadata[(case.id, "n_fixed_effects")])
        @test length(payload.breeding_values.values) == parse(Int, metadata[(case.id, "n_breeding_values")])
        @test payload.breeding_values.ids == ped.ids
        @test payload.variance_components.sigma_a2 ≈
              variance_components_expected[(case.id, "sigma_a2")] atol = payload_atol
        @test payload.fixed_effects[1] ≈ fixed_expected[(case.id, "Intercept")] atol = payload_atol
        @test payload.fixed_effects[2] ≈ fixed_expected[(case.id, "x")] atol = payload_atol
        expected_ebv = [ebv_expected[(case.id, id)] for id in ped.ids]
        @test payload.breeding_values.values ≈ expected_ebv atol = payload_atol

        if case.id == "poisson_laplace"
            @test payload.n_trials === nothing
            @test metadata[(case.id, "n_trials")] == "nothing"
            @test case.fit.marginal === :laplace
        else
            expected_trials = parse.(Int, split(metadata[(case.id, "n_trials")], ";"))
            @test payload.n_trials == expected_trials
            @test payload.n_trials == parse.(Int, binomial_rows[:, 3])
            @test case.fit.marginal === :variational
        end

        corrupted_ebv = copy(expected_ebv)
        corrupted_ebv[1] += 0.1
        @test maximum(abs.(payload.breeding_values.values .- corrupted_ebv)) > 0.05
    end
end

@testset "Phase 6 fitted non-Gaussian (Laplace/VA marginal fitting)" begin
    # 8-animal interior fixture (where the REML optimum is interior)
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    X = ones(8, 1)
    Z = sparse(1.0I, 8, 8)
    spec = animal_model_spec(y, X, Z, Ainv; ids = ped.ids, method = :REML)
    sr = fit_sparse_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))

    # Gaussian Laplace-REML maximises the EXACT REML loglik => recovers fit_sparse_reml.
    fl = HSquared.fit_laplace_reml(y, X, Z, Ainv; family = :gaussian,
                                   initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test fl.converged
    @test fl.marginal_loglik ≈ sr.likelihood.loglik rtol = 1e-6
    @test fl.variance_components.sigma_a2 ≈ sr.variance_components.sigma_a2 rtol = 1e-2
    @test fl.variance_components.sigma_e2 ≈ sr.variance_components.sigma_e2 rtol = 1e-2
    # VA variant (full covariance) recovers the same REML optimum for Gaussian.
    fv = HSquared.fit_laplace_reml(y, X, Z, Ainv; family = :gaussian, marginal = :variational,
                                   initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    @test fv.marginal_loglik ≈ sr.likelihood.loglik rtol = 1e-6

    # Poisson: estimates a positive sigma_a2 and converges.
    yp = [3.0, 5.0, 8.0, 4.0, 6.0, 2.0, 5.0, 7.0]
    fp = HSquared.fit_laplace_reml(yp, X, Z, Ainv; family = :poisson, initial = (sigma_a2 = 1.0,))
    @test fp.converged && fp.variance_components.sigma_a2 > 0
    @test fp.family === :poisson
    # fitted breeding values are the BLUP at the fitted variance components (Gaussian)
    @test fl.breeding_values ≈
          breeding_values(henderson_mme(spec, fl.variance_components.sigma_a2,
                                        fl.variance_components.sigma_e2)).values rtol = 1e-6 atol = 1e-9
    @test length(fp.breeding_values) == 8

    @test_throws ArgumentError HSquared.fit_laplace_reml(y, X, Z, Ainv; family = :bogus)
    @test_throws ArgumentError HSquared.fit_laplace_reml(y, X, Z, Ainv; marginal = :bogus)
end

@testset "Phase 6 Poisson variance-component profile interval" begin
    # Profile LRT interval for the Poisson animal-model sigma_a2, by inverting
    # 2·(ℓ̂ − ℓ(σ²a)) = χ²₁,level. Repeated records provide within-animal
    # information, so this fixture supports interior endpoint checks.
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    groups = repeat(1:8, inner = 8)
    Z = sparse(1:length(groups), groups, ones(length(groups)), length(groups), 8)
    yp = Float64.(repeat([1, 1, 1, 2, 2, 15, 16, 17], inner = 8))
    X = ones(length(yp), 1)

    fp = HSquared.fit_laplace_reml(yp, X, Z, Ainv; family = :poisson, initial = (sigma_a2 = 1.0,))
    sa2hat = fp.variance_components.sigma_a2
    llhat = fp.marginal_loglik
    dev(s) = 2 * (llhat - HSquared.laplace_marginal_loglik(yp, X, Z, Ainv, s,
                                                           HSquared.PoissonResponse()).loglik)

    ci = HSquared.laplace_reml_interval(yp, X, Z, Ainv; family = :poisson, level = 0.95)
    @test ci.level == 0.95
    @test ci.sigma_a2 == sa2hat                          # point estimate is the REML optimum
    @test dev(sa2hat) ≈ 0.0 atol = 1e-8                  # deviance vanishes at the MLE
    @test ci.lower < ci.sigma_a2 < ci.upper              # interval brackets the estimate
    @test ci.lower > 0                                   # variance stays positive

    # Upper endpoint is an interior LRT root: deviance reaches χ²₁,₀.₉₅ = 3.841459.
    @test dev(ci.upper) ≈ 3.841459 atol = 1e-4
    # Lower endpoint clamps (flat profile toward zero) → deviance stays below the threshold.
    @test dev(ci.lower) < 3.841459

    # Higher confidence ⇒ wider interval (nesting on the interior upper endpoint).
    ci90 = HSquared.laplace_reml_interval(yp, X, Z, Ainv; family = :poisson, level = 0.90)
    @test 0 < ci90.upper < ci.upper
    @test dev(ci90.upper) ≈ 2.705543 atol = 1e-4         # χ²₁,₀.₉₀

    # Guards.
    @test_throws ArgumentError HSquared.laplace_reml_interval(yp, X, Z, Ainv; family = :gaussian)
    @test_throws ArgumentError HSquared.laplace_reml_interval(yp, X, Z, Ainv; level = 1.5)
    @test_throws ArgumentError HSquared.laplace_reml_interval(yp, X, Z, Ainv; marginal = :bogus)
end

@testset "Phase 6 Binomial/Bernoulli profile-LRT interval (σ²a)" begin
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    X = ones(8, 1)
    Z = sparse(1.0I, 8, 8)
    m = 20
    yb = [8.0, 2.0, 9.0, 3.0, 7.0, 1.0, 6.0, 9.0]        # successes out of m
    fb = HSquared.fit_laplace_reml(yb, X, Z, Ainv; family = :binomial, n_trials = m,
                                   initial = (sigma_a2 = 1.0,))
    sa2hat = fb.variance_components.sigma_a2
    llhat = fb.marginal_loglik
    devb(s) = 2 * (llhat - HSquared.laplace_marginal_loglik(yb, X, Z, Ainv, s,
                                                            HSquared.BinomialResponse(m)).loglik)

    ci = HSquared.laplace_reml_interval(yb, X, Z, Ainv; family = :binomial, n_trials = m, level = 0.95)
    @test ci.level == 0.95
    @test ci.sigma_a2 == sa2hat                          # point estimate is the REML optimum
    @test devb(sa2hat) ≈ 0.0 atol = 1e-8                 # deviance vanishes at the MLE
    @test 0 < ci.lower < ci.sigma_a2 < ci.upper          # interval brackets the estimate, σ²a > 0
    # For THIS fixture (σ̂²a ≈ 0.98, clear of zero) the profile is two-sided: each
    # endpoint is an INTERIOR χ²₁,₀.₉₅ = 3.841459 LRT root. The `*_clamped` flags
    # report this honestly — two-sidedness depends on where σ̂²a sits, not on the
    # family (see the per-record fixture below, which is lower-clamped).
    @test !ci.lower_clamped && !ci.upper_clamped && ci.converged
    @test devb(ci.upper) ≈ 3.841459 atol = 1e-4
    @test devb(ci.lower) ≈ 3.841459 atol = 1e-4

    # Higher confidence ⇒ wider interval (nesting on both interior endpoints).
    ci90 = HSquared.laplace_reml_interval(yb, X, Z, Ainv; family = :binomial, n_trials = m, level = 0.90)
    @test ci90.lower > ci.lower && ci90.upper < ci.upper
    @test devb(ci90.upper) ≈ 2.705543 atol = 1e-4        # χ²₁,₀.₉₀
    @test devb(ci90.lower) ≈ 2.705543 atol = 1e-4

    # Per-record n_trials vector is accepted; HERE σ̂²a ≈ 0.37 is small, so the LOWER
    # endpoint clamps (flagged) while the upper is interior — witnessing that
    # two-sidedness is fixture-dependent, not a property of "adequate trials".
    ntv = [20, 18, 22, 16, 24, 15, 19, 21]
    @test all(0 .<= yb .<= ntv)
    civ = HSquared.laplace_reml_interval(yb, X, Z, Ainv; family = :binomial, n_trials = ntv)
    @test 0 < civ.lower < civ.sigma_a2 < civ.upper
    @test civ.lower_clamped && !civ.upper_clamped        # lower clamps, upper interior

    # This binary fixture puts the point fit at the search boundary. The interval
    # API refuses it rather than returning finite-looking endpoints for an
    # uninformative profile.
    yb01 = [1.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0]
    @test_throws ArgumentError HSquared.laplace_reml_interval(
        yb01, X, Z, Ainv; family = :bernoulli, level = 0.95)

    # The variational objective does not supply a calibrated χ²₁ likelihood-ratio test.
    @test_throws ArgumentError HSquared.laplace_reml_interval(yb, X, Z, Ainv;
                                    family = :binomial, n_trials = m, marginal = :variational)

    # Guards.
    @test_throws ArgumentError HSquared.laplace_reml_interval(yb, X, Z, Ainv; family = :gaussian)
    @test_throws ArgumentError HSquared.laplace_reml_interval(yb, X, Z, Ainv; family = :binomial)  # missing n_trials
    @test_throws ArgumentError HSquared.laplace_reml_interval(yb, X, Z, Ainv;
                                    family = :binomial, n_trials = [20, 18, 22])  # length mismatch
    @test_throws ArgumentError HSquared.laplace_reml_interval(yb, X, Z, Ainv;
                                    family = :binomial, n_trials = 20.5)          # non-integer scalar
end

@testset "Phase 6 Bernoulli (logit) family (Laplace + VA)" begin
    # Binary/threshold traits (disease, survival, reproductive success) are a
    # major real-world quantitative-genetic case. The logistic log-partition has
    # NO closed-form Gaussian expectation, so the VA expected kernels use 1D
    # Gauss–Hermite quadrature (the Poisson case had a closed-form MGF).
    f = HSquared.BernoulliResponse()

    # --- conditional kernels match finite differences of the conditional loglik
    η0 = 0.37
    h = 1e-6
    @test HSquared._fam_score(f, 1.0, η0) ≈
          (HSquared._fam_loglik(f, 1.0, η0 + h) - HSquared._fam_loglik(f, 1.0, η0 - h)) / (2h) rtol = 1e-5
    h2 = 1e-4
    @test HSquared._fam_weight(f, 1.0, η0) ≈
          -(HSquared._fam_loglik(f, 1.0, η0 + h2) - 2 * HSquared._fam_loglik(f, 1.0, η0) +
            HSquared._fam_loglik(f, 1.0, η0 - h2)) / h2^2 rtol = 1e-3
    # logistic weight p(1-p) ∈ (0, 0.25]
    @test 0 < HSquared._fam_weight(f, 1.0, 2.0) <= 0.25

    # --- VA expected kernels are the η̄-derivatives of the expected loglik
    ηb, vv = 0.4, 0.6
    @test HSquared._fam_expected_score(f, 1.0, ηb, vv) ≈
          (HSquared._fam_expected_loglik(f, 1.0, ηb + h, vv) -
           HSquared._fam_expected_loglik(f, 1.0, ηb - h, vv)) / (2h) rtol = 1e-5
    @test HSquared._fam_expected_weight(f, ηb, vv) ≈
          -(HSquared._fam_expected_loglik(f, 1.0, ηb + h2, vv) -
            2 * HSquared._fam_expected_loglik(f, 1.0, ηb, vv) +
            HSquared._fam_expected_loglik(f, 1.0, ηb - h2, vv)) / h2^2 rtol = 1e-3
    # at v → 0 the expected kernels reduce to the conditional kernels
    @test HSquared._fam_expected_loglik(f, 1.0, ηb, 0.0) ≈ HSquared._fam_loglik(f, 1.0, ηb) atol = 1e-10
    @test HSquared._fam_expected_score(f, 1.0, ηb, 0.0) ≈ HSquared._fam_score(f, 1.0, ηb) atol = 1e-10

    # --- value gate vs an independent tensor Gauss–Hermite quadrature (β-fixed)
    ped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    Z = sparse(1.0I, 3, 3)
    sa2 = 1.3
    yb = [1.0, 0.0, 1.0]
    X0 = zeros(3, 0)                      # β-fixed (no fixed effects)
    _gh(m) = (E = eigen(SymTridiagonal(zeros(m), [sqrt(k / 2) for k in 1:m-1]));
              (E.values, sqrt(π) .* (E.vectors[1, :] .^ 2)))
    _l1pe(η) = η > 0 ? η + log1p(exp(-η)) : log1p(exp(η))
    function _bern_marginal(y, Zd, G, m)
        x, w = _gh(m)
        L = cholesky(Symmetric(G)).L
        n = length(y); qd = size(Zd, 2); tot = 0.0
        for idx in CartesianIndices(ntuple(_ -> m, qd))
            z = [sqrt(2) * x[idx[j]] for j in 1:qd]
            wt = prod(w[idx[j]] / sqrt(π) for j in 1:qd)
            η = Zd * (L * z)
            ll = sum(y[i] * η[i] - _l1pe(η[i]) for i in 1:n)
            tot += wt * exp(ll)
        end
        return log(tot)
    end
    G = inv(Symmetric(Matrix(Ainv))) .* sa2
    R = _bern_marginal(yb, Matrix(Z), G, 32)
    lap = HSquared.laplace_marginal_loglik(yb, X0, Z, Ainv, sa2, HSquared.BernoulliResponse())
    va = HSquared.variational_marginal_loglik(yb, X0, Z, Ainv, sa2, HSquared.BernoulliResponse())
    @test lap.converged && va.converged
    @test va.elbo <= R + 1e-6                       # ELBO is a valid lower bound on log p(y)
    @test abs(lap.loglik - R) < 0.5                 # Laplace in the right ballpark (binary gap documented)

    # --- guard: Bernoulli requires binary 0/1 responses
    @test_throws ArgumentError HSquared.laplace_marginal_loglik([2.0, 0.0, 1.0], X0, Z, Ainv, sa2,
                                                                HSquared.BernoulliResponse())

    # --- fitted: estimate sigma_a2 by Laplace and by VA on an 8-animal binary fixture
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    pedf = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Aif = pedigree_inverse(pedf)
    yf = [1.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0]
    Xf = ones(8, 1)
    Zf = sparse(1.0I, 8, 8)
    fb = HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :bernoulli, initial = (sigma_a2 = 1.0,))
    @test fb.family === :bernoulli
    @test fb.converged && fb.variance_components.sigma_a2 > 0
    @test length(fb.breeding_values) == 8
    fbv = HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :bernoulli, marginal = :variational,
                                    initial = (sigma_a2 = 1.0,))
    @test fbv.family === :bernoulli && fbv.converged
end

@testset "Phase 6 Binomial (logit, n trials) family" begin
    # The Binomial(m) family generalises Bernoulli (m = 1). With more trials per
    # record the data is more informative, so the Laplace variance bias shrinks —
    # the scientific resolution of the "binary σ²a is uncalibrated" limit.
    b1 = HSquared.BinomialResponse(1)
    bern = HSquared.BernoulliResponse()
    # --- reduces to Bernoulli at m = 1 (kernels identical)
    for η in (-1.3, 0.0, 0.7), y in (0.0, 1.0)
        @test HSquared._fam_loglik(b1, y, η) ≈ HSquared._fam_loglik(bern, y, η) atol = 1e-12
        @test HSquared._fam_score(b1, y, η) ≈ HSquared._fam_score(bern, y, η) atol = 1e-12
        @test HSquared._fam_weight(b1, y, η) ≈ HSquared._fam_weight(bern, y, η) atol = 1e-12
    end

    f = HSquared.BinomialResponse(10)
    η0 = 0.37; h = 1e-6
    @test HSquared._fam_score(f, 6.0, η0) ≈
          (HSquared._fam_loglik(f, 6.0, η0 + h) - HSquared._fam_loglik(f, 6.0, η0 - h)) / (2h) rtol = 1e-5
    h2 = 1e-4
    @test HSquared._fam_weight(f, 6.0, η0) ≈
          -(HSquared._fam_loglik(f, 6.0, η0 + h2) - 2 * HSquared._fam_loglik(f, 6.0, η0) +
            HSquared._fam_loglik(f, 6.0, η0 - h2)) / h2^2 rtol = 1e-3
    # VA expected kernels are the η̄-derivatives of the expected loglik
    ηb, vv = 0.4, 0.6
    @test HSquared._fam_expected_score(f, 6.0, ηb, vv) ≈
          (HSquared._fam_expected_loglik(f, 6.0, ηb + h, vv) -
           HSquared._fam_expected_loglik(f, 6.0, ηb - h, vv)) / (2h) rtol = 1e-5
    @test HSquared._fam_expected_weight(f, ηb, vv) ≈
          -(HSquared._fam_expected_loglik(f, 6.0, ηb + h2, vv) -
            2 * HSquared._fam_expected_loglik(f, 6.0, ηb, vv) +
            HSquared._fam_expected_loglik(f, 6.0, ηb - h2, vv)) / h2^2 rtol = 1e-3

    # --- value gate vs an independent tensor Gauss–Hermite quadrature (β-fixed)
    ped = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ainv = pedigree_inverse(ped)
    Z = sparse(1.0I, 3, 3)
    sa2 = 1.0
    m = 8
    yb = [6.0, 2.0, 5.0]                  # successes in 0..m
    X0 = zeros(3, 0)
    _gh(k) = (E = eigen(SymTridiagonal(zeros(k), [sqrt(j / 2) for j in 1:k-1]));
              (E.values, sqrt(π) .* (E.vectors[1, :] .^ 2)))
    _l1pe(η) = η > 0 ? η + log1p(exp(-η)) : log1p(exp(η))
    _lbin(mm, yy) = HSquared._logfactorial(mm) - HSquared._logfactorial(yy) -
                    HSquared._logfactorial(mm - yy)
    function _binom_marginal(y, Zd, G, mm, k)
        x, w = _gh(k)
        L = cholesky(Symmetric(G)).L
        n = length(y); qd = size(Zd, 2); tot = 0.0
        for idx in CartesianIndices(ntuple(_ -> k, qd))
            z = [sqrt(2) * x[idx[j]] for j in 1:qd]
            wt = prod(w[idx[j]] / sqrt(π) for j in 1:qd)
            η = Zd * (L * z)
            ll = sum(y[i] * η[i] - mm * _l1pe(η[i]) + _lbin(mm, Int(y[i])) for i in 1:n)
            tot += wt * exp(ll)
        end
        return log(tot)
    end
    G = inv(Symmetric(Matrix(Ainv))) .* sa2
    R = _binom_marginal(yb, Matrix(Z), G, m, 32)
    lap = HSquared.laplace_marginal_loglik(yb, X0, Z, Ainv, sa2, HSquared.BinomialResponse(m))
    va = HSquared.variational_marginal_loglik(yb, X0, Z, Ainv, sa2, HSquared.BinomialResponse(m))
    @test lap.converged && va.converged
    @test va.elbo <= R + 1e-6                       # ELBO valid lower bound
    @test abs(lap.loglik - R) < 0.2                 # Laplace close (better than m=1)

    # --- guards
    @test_throws ArgumentError HSquared.BinomialResponse(0)
    @test_throws ArgumentError HSquared.laplace_marginal_loglik([9.0, 2.0, 5.0], X0, Z, Ainv, sa2,
                                                                HSquared.BinomialResponse(m))  # y > m

    # --- fitted: family = :binomial requires n_trials and converges
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    pedf = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Aif = pedigree_inverse(pedf)
    yf = [7.0, 2.0, 6.0, 8.0, 3.0, 1.0, 7.0, 9.0]    # successes in 0..10
    Xf = ones(8, 1)
    Zf = sparse(1.0I, 8, 8)
    fbn = HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :binomial, n_trials = 10,
                                    initial = (sigma_a2 = 1.0,))
    @test fbn.family === :binomial
    @test fbn.converged && fbn.variance_components.sigma_a2 > 0
    @test length(fbn.breeding_values) == 8
    @test_throws ArgumentError HSquared.fit_laplace_reml(yf, Xf, Zf, Aif; family = :binomial)  # missing n_trials
end

@testset "Phase 6 Binomial per-record n_trials (cbind GLMM)" begin
    # Per-record trials `n_trials[i]` — the general cbind(successes, failures) GLMM
    # where the denominator varies by observation. Resolved per record to the scalar
    # BinomialResponse via `_fam_record`, so the scalar family math is shared.
    BVR = HSquared.BinomialVectorResponse
    BR = HSquared.BinomialResponse

    # --- _fam_record: scalar families are identity; the vector form returns the
    #     scalar BinomialResponse for record i (allocation-free bitstype)
    bv = BVR([3, 5, 8])
    @test HSquared._fam_record(bv, 1) === BR(3) || HSquared._fam_record(bv, 1).n_trials == 3
    @test HSquared._fam_record(bv, 2).n_trials == 5
    @test HSquared._fam_record(bv, 3).n_trials == 8
    @test HSquared._fam_record(HSquared.PoissonResponse(), 7) === HSquared.PoissonResponse()
    @test HSquared._fam_record(BR(10), 4) === BR(10)              # scalar Binomial unchanged

    # --- constructor guards
    @test_throws ArgumentError BVR(Int[])                         # empty
    @test_throws ArgumentError BVR([3, 0, 5])                     # a zero entry
    @test_throws ArgumentError BVR([3, -1, 5])                    # a negative entry

    # --- pedigree / design fixture (interior 8-animal)
    ids = ["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"]
    ped = normalize_pedigree(ids,
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ai = pedigree_inverse(ped)
    Z = sparse(1.0I, 8, 8)
    X0 = zeros(8, 0)
    sa2 = 1.0
    yv = [6.0, 2.0, 5.0, 7.0, 3.0, 1.0, 4.0, 8.0]

    # === REDUCTION INVARIANT 1: constant per-record vector == scalar (machine prec)
    m = 9
    @test all(0 .<= yv .<= m)
    lap_scalar = HSquared.laplace_marginal_loglik(yv, X0, Z, Ai, sa2, BR(m))
    lap_vector = HSquared.laplace_marginal_loglik(yv, X0, Z, Ai, sa2, BVR(fill(m, 8)))
    @test lap_vector.converged
    @test lap_vector.loglik ≈ lap_scalar.loglik atol = 1e-12
    @test lap_vector.beta ≈ lap_scalar.beta atol = 1e-10
    @test lap_vector.u ≈ lap_scalar.u atol = 1e-10
    va_scalar = HSquared.variational_marginal_loglik(yv, X0, Z, Ai, sa2, BR(m))
    va_vector = HSquared.variational_marginal_loglik(yv, X0, Z, Ai, sa2, BVR(fill(m, 8)))
    @test va_vector.elbo ≈ va_scalar.elbo atol = 1e-10           # VA path also reduces

    # === REDUCTION INVARIANT 2: all-ones per-record vector == Bernoulli
    yb = [1.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0]
    lap_ones = HSquared.laplace_marginal_loglik(yb, X0, Z, Ai, sa2, BVR(ones(Int, 8)))
    lap_bern = HSquared.laplace_marginal_loglik(yb, X0, Z, Ai, sa2, HSquared.BernoulliResponse())
    @test lap_ones.loglik ≈ lap_bern.loglik atol = 1e-12
    @test lap_ones.u ≈ lap_bern.u atol = 1e-10

    # === HETEROGENEOUS n_trials: finite, converged, and NOT equal to any scalar
    nt = [10, 4, 6, 12, 5, 3, 8, 15]
    @test all(0 .<= yv .<= nt)
    lap_het = HSquared.laplace_marginal_loglik(yv, X0, Z, Ai, sa2, BVR(nt))
    @test lap_het.converged && isfinite(lap_het.loglik)
    # differs from the closest constant-denominator fits (the heterogeneity matters)
    @test !isapprox(lap_het.loglik, HSquared.laplace_marginal_loglik(yv, X0, Z, Ai, sa2, BR(10)).loglik; atol = 1e-6)
    @test !isapprox(lap_het.loglik, HSquared.laplace_marginal_loglik(yv, X0, Z, Ai, sa2, BR(15)).loglik; atol = 1e-6)

    # === score/weight ARE the η-derivatives at a heterogeneous record (record 4, n=12)
    f4 = HSquared._fam_record(BVR(nt), 4)
    @test f4.n_trials == 12
    η0 = 0.31; h = 1e-6; h2 = 1e-4
    @test HSquared._fam_score(f4, yv[4], η0) ≈
          (HSquared._fam_loglik(f4, yv[4], η0 + h) - HSquared._fam_loglik(f4, yv[4], η0 - h)) / (2h) rtol = 1e-5
    @test HSquared._fam_weight(f4, yv[4], η0) ≈
          -(HSquared._fam_loglik(f4, yv[4], η0 + h2) - 2 * HSquared._fam_loglik(f4, yv[4], η0) +
            HSquared._fam_loglik(f4, yv[4], η0 - h2)) / h2^2 rtol = 1e-3

    # === value gate vs an independent PER-RECORD tensor Gauss–Hermite oracle (β-fixed)
    peds = normalize_pedigree(["sire", "dam", "calf"], ["0", "0", "sire"], ["0", "0", "dam"])
    Ais = pedigree_inverse(peds)
    Zs = sparse(1.0I, 3, 3)
    X0s = zeros(3, 0)
    nts = [8, 5, 11]
    ys = [6.0, 2.0, 9.0]
    @test all(0 .<= ys .<= nts)
    _gh(k) = (E = eigen(SymTridiagonal(zeros(k), [sqrt(j / 2) for j in 1:k-1]));
              (E.values, sqrt(π) .* (E.vectors[1, :] .^ 2)))
    _l1pe(η) = η > 0 ? η + log1p(exp(-η)) : log1p(exp(η))
    _lbin(mm, yy) = HSquared._logfactorial(mm) - HSquared._logfactorial(yy) -
                    HSquared._logfactorial(mm - yy)
    function _binom_marginal_perrec(y, Zd, G, mm, k)   # mm is a PER-RECORD vector
        x, w = _gh(k)
        L = cholesky(Symmetric(G)).L
        n = length(y); qd = size(Zd, 2); tot = 0.0
        for idx in CartesianIndices(ntuple(_ -> k, qd))
            z = [sqrt(2) * x[idx[j]] for j in 1:qd]
            wt = prod(w[idx[j]] / sqrt(π) for j in 1:qd)
            η = Zd * (L * z)
            ll = sum(y[i] * η[i] - mm[i] * _l1pe(η[i]) + _lbin(mm[i], Int(y[i])) for i in 1:n)
            tot += wt * exp(ll)
        end
        return log(tot)
    end
    Gs = inv(Symmetric(Matrix(Ais))) .* sa2
    Roracle = _binom_marginal_perrec(ys, Matrix(Zs), Gs, nts, 32)
    lap_s = HSquared.laplace_marginal_loglik(ys, X0s, Zs, Ais, sa2, BVR(nts))
    va_s = HSquared.variational_marginal_loglik(ys, X0s, Zs, Ais, sa2, BVR(nts))
    @test lap_s.converged && va_s.converged
    @test va_s.elbo <= Roracle + 1e-6                            # ELBO valid lower bound
    @test abs(lap_s.loglik - Roracle) < 0.2                      # Laplace close to truth

    # === _check_counts rejections
    @test_throws ArgumentError HSquared.laplace_marginal_loglik(yv, X0, Z, Ai, sa2, BVR([10, 4, 6, 12, 5, 3, 8]))      # length mismatch (7 vs 8)
    @test_throws ArgumentError HSquared.laplace_marginal_loglik([11.0, 2.0, 5.0, 7.0, 3.0, 1.0, 4.0, 8.0], X0, Z, Ai, sa2, BVR(nt))  # y[1]=11 > n[1]=10

    # === fitted path: vector n_trials converges; fit + payload carry the vector
    fbv = HSquared.fit_laplace_reml(yv, ones(8, 1), Z, Ai; family = :binomial,
                                    n_trials = nt, initial = (sigma_a2 = 1.0,))
    @test fbv.family === :binomial
    @test fbv.converged && fbv.variance_components.sigma_a2 > 0
    @test fbv.n_trials == nt
    pbv = HSquared.nongaussian_result_payload(fbv)
    @test pbv.n_trials == nt
    @test pbv.n_trials !== fbv.n_trials                          # payload copies, no alias
    # a constant vector fit equals the scalar fit (sigma_a2 to high precision)
    fconst_v = HSquared.fit_laplace_reml(yv, ones(8, 1), Z, Ai; family = :binomial,
                                         n_trials = fill(9, 8), initial = (sigma_a2 = 1.0,))
    fconst_s = HSquared.fit_laplace_reml(yv, ones(8, 1), Z, Ai; family = :binomial,
                                         n_trials = 9, initial = (sigma_a2 = 1.0,))
    @test fconst_v.variance_components.sigma_a2 ≈ fconst_s.variance_components.sigma_a2 rtol = 1e-6
    # length-mismatch vector at the fitter throws
    @test_throws ArgumentError HSquared.fit_laplace_reml(yv, ones(8, 1), Z, Ai;
                                    family = :binomial, n_trials = [10, 4, 6])
    # bridge realism: R marshals doubles, so an INTEGER-VALUED Float64 vector is
    # accepted (== the Int vector); a genuinely non-integer vector gets a clean error
    ffloat = HSquared.fit_laplace_reml(yv, ones(8, 1), Z, Ai; family = :binomial,
                                       n_trials = Float64.(nt), initial = (sigma_a2 = 1.0,))
    @test ffloat.n_trials == nt && ffloat.n_trials isa Vector{Int}
    @test ffloat.variance_components.sigma_a2 ≈ fbv.variance_components.sigma_a2 rtol = 1e-8
    @test_throws ArgumentError HSquared.fit_laplace_reml(yv, ones(8, 1), Z, Ai;
                                    family = :binomial, n_trials = [10.0, 4.5, 6.0, 12.0, 5.0, 3.0, 8.0, 15.0])
end

@testset "Phase 4 multivariate covariance SEs + LRTs" begin
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y1 = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    y2 = [2.2, 2.8, 3.1, 3.0, 3.6, 2.1, 2.7, 4.1]   # correlated-but-distinct trait
    X = ones(8, 1); Z = Matrix(1.0I, 8, 8)
    h = HSquared._multivariate_reml_loglik

    # (1) chi-square survival validates against textbook 5% critical values
    @test HSquared._chisq_sf(3.841458820694124, 1) ≈ 0.05 atol = 1e-3
    @test HSquared._chisq_sf(5.991464547107979, 2) ≈ 0.05 atol = 1e-3
    @test HSquared._chisq_sf(7.814727903251179, 3) ≈ 0.05 atol = 1e-3
    @test HSquared._chisq_sf(9.487729036781154, 4) ≈ 0.05 atol = 1e-3
    @test HSquared._chisq_sf(0.0, 2) == 1.0
    @test HSquared._chisq_sf(1.0e6, 2) < 1e-50
    @test HSquared._chisq_sf(2.0, 2) > HSquared._chisq_sf(4.0, 2)   # monotone decreasing
    @test HSquared._loggamma(5.0) ≈ log(24.0) atol = 1e-10          # Γ(5) = 4! = 24
    @test HSquared._loggamma(0.5) ≈ 0.5 * log(π) atol = 1e-10       # Γ(1/2) = √π

    # (2) unstructured SEs (t=2) on an INTERIOR optimum. At n=8 single-record the
    # multivariate optimum sits on the genetic-correlation boundary (rg→±1), so
    # SEs are genuinely unavailable there (tested in (6)); repeated records
    # (n=24, 3/animal) identify the covariance and give an interior optimum.
    reps = 3
    rows = reduce(vcat, [fill(i, reps) for i in 1:8])
    Zr = zeros(length(rows), 8); for (k, i) in enumerate(rows); Zr[k, i] = 1.0; end
    Xr = ones(length(rows), 1)
    off1 = [0.0, 0.3, -0.3]; off2 = [0.2, -0.2, 0.0]   # deterministic within-animal residual
    yr1 = Float64[]; yr2 = Float64[]
    for i in 1:8, r in 1:reps
        push!(yr1, y1[i] + off1[r]); push!(yr2, y2[i] + off2[r])
    end
    Yr = hcat(yr1, yr2)
    mv2 = fit_multivariate_reml(Yr, Xr, Zr, Ainv)
    @test mv2.converged
    @test -1 < mv2.genetic_correlation[1, 2] < 1            # interior optimum
    se = multivariate_covariance_standard_errors(mv2, Yr, Xr, Zr, Ainv)
    @test size(se.genetic_covariance) == (2, 2)
    @test issymmetric(se.genetic_covariance) && issymmetric(se.residual_covariance)
    @test all(isfinite, se.genetic_covariance) && all(se.genetic_covariance .>= 0)
    @test all(isfinite, se.residual_covariance) && all(se.residual_covariance .>= 0)
    @test length(se.heritability) == 2 && all(se.heritability .>= 0)
    @test isposdef(Symmetric(se.information))
    @test se.genetic_correlation[1, 1] == 0.0 && se.genetic_correlation[2, 2] == 0.0

    # (3) t=1 cross-check: the SE for σ²a from the (log-Cholesky + delta-method)
    # machinery matches an INDEPENDENT direct FD-Hessian SE on the raw (σ²a, σ²e)
    # parameterization of the same REML log-likelihood (validates the delta method)
    Y1 = reshape(y1, 8, 1)
    mv1 = fit_multivariate_reml(Y1, X, Z, Ainv)
    se1 = multivariate_covariance_standard_errors(mv1, Y1, X, Z, Ainv)
    va = mv1.genetic_covariance[1, 1]; ve = mv1.residual_covariance[1, 1]
    fll(p) = h(Y1, X, Z, Ainv, reshape([p[1]], 1, 1), reshape([p[2]], 1, 1))
    Hraw = HSquared._fd_hessian(fll, [va, ve]; h = 1e-4)
    Σraw = inv(Symmetric(-Hraw))
    @test se1.genetic_covariance[1, 1] ≈ sqrt(Σraw[1, 1]) rtol = 0.1
    @test se1.residual_covariance[1, 1] ≈ sqrt(Σraw[2, 2]) rtol = 0.1

    # (4) LRT — diagonal (interior null) nested in unstructured (interior fixture)
    mv2_diag = fit_multivariate_reml(Yr, Xr, Zr, Ainv; genetic_structure = :diagonal)
    lrt = covariance_structure_lrt(mv2_diag, mv2)
    @test lrt.df == 1                       # one off-diagonal genetic covariance
    @test lrt.statistic >= -1e-6            # full nests + dominates constrained
    @test 0.0 <= lrt.pvalue <= 1.0
    @test lrt.boundary == false             # off-diagonal=0 is an interior null
    @test lrt.pvalue ≈ HSquared._chisq_sf(max(lrt.statistic, 0.0), 1) atol = 1e-12

    # (5) LRT boundary flag — low-rank (rank deficiency) nested in unstructured
    mv2_lr = fit_multivariate_reml(Yr, Xr, Zr, Ainv; genetic_structure = :lowrank, rank = 1)
    lrt_lr = covariance_structure_lrt(mv2_lr, mv2)
    @test lrt_lr.df == 1
    @test lrt_lr.boundary == true           # rank/PSD-boundary null; naive χ² tail, direction unknown (#331)
    @test lrt_lr.reference == :chisq_naive_boundary
    @test lrt_lr.pvalue ≈ HSquared._chisq_sf(max(lrt_lr.statistic, 0.0), 1) atol = 1e-12   # was 0.5x this before #331

    # (6) honest small-n limitation: at n=8 single-record the unstructured optimum
    # is on the genetic-correlation boundary, so standard errors are unavailable
    # (the function says so rather than guessing). Pin the throw on |r_g|≈1 as
    # well as a non-PD FD Hessian: the Hessian alone can look PD on some
    # Julia/BLAS builds (CI flake on 1.10 at this site). Keep the check.
    mv2_bnd = fit_multivariate_reml(hcat(y1, y2), X, Z, Ainv)
    @test abs(mv2_bnd.genetic_correlation[1, 2]) >= 1 - 1e-6
    @test_throws ArgumentError multivariate_covariance_standard_errors(mv2_bnd, hcat(y1, y2), X, Z, Ainv)
    # Contract lock: |r_g|=1 is a boundary even if a later Hessian would look PD.
    fake_bnd = (
        genetic_structure = :unstructured,
        genetic_covariance = [1.0 1.0; 1.0 1.0],
        residual_covariance = [1.0 0.0; 0.0 1.0],
    )
    @test_throws ArgumentError multivariate_covariance_standard_errors(fake_bnd, hcat(y1, y2), X, Z, Ainv)

    # (7) guards
    @test_throws ArgumentError covariance_structure_lrt(mv2, mv2_diag)        # df <= 0 (wrong order)
    @test_throws ArgumentError multivariate_covariance_standard_errors(mv2_diag, Yr, Xr, Zr, Ainv)  # structured unsupported
end

@testset "Phase 4 genetic-correlation interval (C2)" begin
    # Fisher-z delta CI for each off-diagonal genetic correlation of an :unstructured
    # fit, reusing the validated `multivariate_covariance_standard_errors` SE. Same
    # interior (n=24) + boundary (n=8) fixtures as the SE testset above.
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y1 = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]
    y2 = [2.2, 2.8, 3.1, 3.0, 3.6, 2.1, 2.7, 4.1]
    reps = 3
    rows = reduce(vcat, [fill(i, reps) for i in 1:8])
    Zr = zeros(length(rows), 8); for (k, i) in enumerate(rows); Zr[k, i] = 1.0; end
    Xr = ones(length(rows), 1)
    off1 = [0.0, 0.3, -0.3]; off2 = [0.2, -0.2, 0.0]
    yr1 = Float64[]; yr2 = Float64[]
    for i in 1:8, r in 1:reps
        push!(yr1, y1[i] + off1[r]); push!(yr2, y2[i] + off2[r])
    end
    Yr = hcat(yr1, yr2)
    mv2 = fit_multivariate_reml(Yr, Xr, Zr, Ainv)

    ci = genetic_correlation_interval(mv2, Yr, Xr, Zr, Ainv; method = :delta)
    @test length(ci.estimate) == 1                       # t=2 → one strict-lower pair
    @test ci.trait_i[1] == 2 && ci.trait_j[1] == 1
    @test ci.estimate[1] ≈ mv2.genetic_correlation[2, 1] atol = 1e-12
    @test ci.lower[1] < ci.estimate[1] < ci.upper[1]
    @test -1 < ci.lower[1] && ci.upper[1] < 1            # Fisher-z keeps it in (−1,1)
    @test ci.level == 0.95 && ci.method === :delta
    @test !ci.lower_clamped[1] && !ci.upper_clamped[1] && ci.converged
    @test ci.lower_matrix[2, 1] == ci.lower[1] && ci.lower_matrix[1, 2] == ci.lower[1]
    @test isnan(ci.lower_matrix[1, 1]) && isnan(ci.upper_matrix[2, 2])   # no fabricated diagonal

    # internal consistency: EXACTLY tanh(atanh(rg) ± z·se_z) from the validated SE path
    se = multivariate_covariance_standard_errors(mv2, Yr, Xr, Zr, Ainv)
    r = mv2.genetic_correlation[2, 1]
    zq = HSquared._standard_normal_quantile(0.975)
    se_z = se.genetic_correlation[2, 1] / (1 - r^2); zr = atanh(r)
    @test ci.lower[1] ≈ tanh(zr - zq * se_z) rtol = 1e-8
    @test ci.upper[1] ≈ tanh(zr + zq * se_z) rtol = 1e-8

    # nesting in level: 0.99 strictly contains 0.90
    ci90 = genetic_correlation_interval(mv2, Yr, Xr, Zr, Ainv; level = 0.90)
    ci99 = genetic_correlation_interval(mv2, Yr, Xr, Zr, Ainv; level = 0.99)
    @test ci99.lower[1] < ci90.lower[1] && ci90.upper[1] < ci99.upper[1]

    # guards
    @test_throws ArgumentError genetic_correlation_interval(mv2, Yr, Xr, Zr, Ainv; method = :profile)
    @test_throws ArgumentError genetic_correlation_interval(mv2, Yr, Xr, Zr, Ainv; level = 1.5)
    mv2_diag = fit_multivariate_reml(Yr, Xr, Zr, Ainv; genetic_structure = :diagonal)
    @test_throws ArgumentError genetic_correlation_interval(mv2_diag, Yr, Xr, Zr, Ainv)  # structured rejected

    # boundary: n=8 single-record → rg on the boundary → SE path throws → :delta throws
    # (a clear ArgumentError, never a fabricated whisker). Same |r_g| pin as (6).
    X = ones(8, 1); Z = Matrix(1.0I, 8, 8)
    mv_bnd = fit_multivariate_reml(hcat(y1, y2), X, Z, Ainv)
    @test_throws ArgumentError genetic_correlation_interval(mv_bnd, hcat(y1, y2), X, Z, Ainv)
end

@testset "Phase 4B evolvability / G-matrix geometry (#55)" begin
    # --- 2x2 diagonal G: hand-checked Hansen-Houle identities ---
    Gd = [4.0 0.0; 0.0 1.0]
    @test evolvability(Gd, [1.0, 0.0]) ≈ 4.0
    @test evolvability(Gd, [0.0, 1.0]) ≈ 1.0
    @test evolvability(Gd, [1.0, 1.0]) ≈ 2.5             # unit β weights variances by squared cosines
    @test conditional_evolvability(Gd, [1.0, 1.0]) ≈ 1.6  # 1/(0.5/4 + 0.5/1)
    @test autonomy(Gd, [1.0, 1.0]) ≈ 1.6 / 2.5
    @test respondability(Gd, [1.0, 0.0]) ≈ 4.0
    @test respondability(Gd, [0.0, 1.0]) ≈ 1.0
    @test variance_along_gradient(Gd, [1.0, 0.0]) ≈ 4.0                  # normalized default == evolvability
    @test variance_along_gradient(Gd, [1.0, 1.0]; normalize = false) ≈ 5.0  # raw β'Gβ = 4 + 1
    @test mean_evolvability(Gd) ≈ 2.5                                    # tr/2 = 5/2

    # --- isotropic G = cI: e == c == r == c for ALL directions; autonomy == 1 ---
    Gi = 2.0 * Matrix(I, 3, 3)
    for b in ([1.0, 0.0, 0.0], [1.0, 1.0, 1.0], [0.3, -0.7, 0.5], [1.0, 2.0, -3.0])
        @test evolvability(Gi, b) ≈ 2.0 atol = 1e-12
        @test conditional_evolvability(Gi, b) ≈ 2.0 atol = 1e-12
        @test respondability(Gi, b) ≈ 2.0 atol = 1e-12
        @test autonomy(Gi, b) ≈ 1.0 atol = 1e-12
    end
    @test mean_evolvability(Gi) ≈ 2.0

    # --- non-diagonal PD G = [3 1; 1 3]: eig 4 @ [1,1]/√2, 2 @ [1,-1]/√2 (deterministic) ---
    Ge = [3.0 1.0; 1.0 3.0]
    v1 = [1.0, 1.0]; v2 = [1.0, -1.0]
    @test evolvability(Ge, v1) ≈ 4.0
    @test evolvability(Ge, v2) ≈ 2.0
    @test conditional_evolvability(Ge, v1) ≈ 4.0
    @test conditional_evolvability(Ge, v2) ≈ 2.0
    @test respondability(Ge, v1) ≈ 4.0
    @test respondability(Ge, v2) ≈ 2.0
    @test autonomy(Ge, v1) ≈ 1.0 atol = 1e-12
    @test autonomy(Ge, v2) ≈ 1.0 atol = 1e-12
    pca = genetic_pca(Ge)
    @test issorted(pca.values; rev = true)
    @test pca.values ≈ [4.0, 2.0]
    @test abs(dot(pca.vectors[:, 1], v1 ./ sqrt(2))) ≈ 1.0 atol = 1e-12
    @test abs(dot(pca.vectors[:, 2], v2 ./ sqrt(2))) ≈ 1.0 atol = 1e-12
    gm = g_max(Ge)
    @test gm.eigenvalue ≈ 4.0
    @test abs(dot(gm.eigenvector, v1 ./ sqrt(2))) ≈ 1.0 atol = 1e-12
    @test gm.eigenvector[argmax(abs.(gm.eigenvector))] > 0     # sign-canonicalized
    @test g_max(Ge).eigenvector == gm.eigenvector              # deterministic/reproducible
    @test mean_evolvability(Ge) ≈ 3.0                          # tr/2 = 6/2
    # c ≤ e always (constraint cannot increase available variance)
    for b in ([1.0, 0.0], [2.0, -1.0], [1.0, 3.0])
        @test conditional_evolvability(Ge, b) ≤ evolvability(Ge, b) + 1e-9
    end

    # --- rotation-invariance: metrics depend on G = ΛΛ', not the loading rotation ---
    L = [1.0 0.5; 0.5 1.0; -0.3 0.8]          # 3 traits × 2 factors -> rank-2 (singular) G
    G_lr = lowrank_covariance(L)
    θ = 0.7
    Qr = [cos(θ) -sin(θ); sin(θ) cos(θ)]
    G_lr_rot = lowrank_covariance(L * Qr)
    β = [0.4, -0.5, 0.3]
    @test evolvability(G_lr, β) ≈ evolvability(G_lr_rot, β) atol = 1e-10
    @test respondability(G_lr, β) ≈ respondability(G_lr_rot, β) atol = 1e-10
    @test evolvability(G_lr, β) ≥ 0           # PSD-safe on a rank-deficient G

    # --- NamedTuple convenience: read result.genetic_covariance ---
    res = (genetic_covariance = Gd,)
    @test evolvability(res, [1.0, 0.0]) ≈ 4.0
    @test g_max(res).eigenvalue ≈ 4.0

    # --- guards ---
    @test_throws ArgumentError evolvability([1.0 2.0; 3.0 4.0], [1.0, 0.0])   # non-symmetric
    @test_throws ArgumentError evolvability(ones(2, 3), [1.0, 0.0])           # non-square
    @test_throws ArgumentError evolvability([1.0 0.0; 0.0 -1.0], [1.0, 0.0])  # indefinite
    @test_throws ArgumentError evolvability(Gd, [1.0, 0.0, 0.0])              # β dimension mismatch
    @test_throws ArgumentError evolvability(Gd, [0.0, 0.0])                   # zero β
    # singular PSD G: evolvability/respondability OK, but conditional/autonomy throw
    Gsing = [1.0 1.0; 1.0 1.0]               # rank-1 PSD
    @test evolvability(Gsing, [1.0, 1.0]) ≈ 2.0
    @test respondability(Gsing, [1.0, 0.0]) ≈ sqrt(2.0)
    @test_throws ArgumentError conditional_evolvability(Gsing, [1.0, 1.0])
    @test_throws ArgumentError autonomy(Gsing, [1.0, 1.0])

    # --- scale-aware guards + variance clamp (review #55, Gauss) ---
    # A meaningfully-indefinite LARGE-scale G is rejected (rel eigmin ~ -1e-3):
    @test_throws ArgumentError evolvability([1.0e6 0.0; 0.0 -1.0e3], [0.0, 1.0])
    # A well-conditioned PD G at TINY scale is accepted (not wrongly rejected):
    Gtiny = [2.0e-11 0.0; 0.0 1.0e-11]
    @test isfinite(conditional_evolvability(Gtiny, [1.0, 1.0]))
    @test conditional_evolvability(Gtiny, [1.0, 1.0]) > 0
    @test isfinite(autonomy(Gtiny, [1.0, 1.0]))
    # A numerically-PSD G (rel eigmin within tolerance) is accepted and the scalar
    # variance metrics are clamped at 0 — never a negative "variance":
    Gpsd_eps = [1.0 0.0; 0.0 -1.0e-12]
    @test evolvability(Gpsd_eps, [0.0, 1.0]) == 0.0
    @test variance_along_gradient(Gpsd_eps, [0.0, 1.0]; normalize = false) ≥ 0.0
end

@testset "G-geometry plot-data preparers (#54 plotting, rotation-invariant)" begin
    # genetic_pca_plot_data: rotation-invariant eigenstructure ONLY, never raw loadings
    G = [3.0 1.0; 1.0 3.0]
    pca = genetic_pca(G)
    pd = genetic_pca_plot_data(G)
    @test pd.eigenvalues == pca.values
    @test pd.eigenvectors == pca.vectors
    @test pd.variance_explained ≈ pca.values ./ sum(pca.values)
    @test sum(pd.variance_explained) ≈ 1.0
    @test pd.loadings_scaled ≈ pca.vectors .* sqrt.(pca.values)'
    @test pd.axis_labels == ["PC1", "PC2"]
    @test pd.rotation_invariant === true && pd.is_eigenstructure_not_loadings === true
    @test !(:loadings in propertynames(pd))                       # never raw FA loadings
    pd1 = genetic_pca_plot_data(G; n_axes = 1)
    @test size(pd1.eigenvectors) == (2, 1) && pd1.axis_labels == ["PC1"]

    # HARD rotation-invariance: low-rank G = ΛΛᵀ and rotated (ΛQ) give the SAME G → same data
    Λ = [0.8 0.2; 0.3 0.9; 0.5 0.1]
    Q = [cos(0.7) -sin(0.7); sin(0.7) cos(0.7)]
    @test genetic_pca_plot_data(lowrank_covariance(Λ)).eigenvalues ≈
          genetic_pca_plot_data(lowrank_covariance(Λ * Q)).eigenvalues

    # genetic_correlation_plot_data
    cd = genetic_correlation_plot_data(G; traits = ["a", "b"])
    @test cd.genetic_correlations == genetic_correlation(G)
    @test cd.traits == ["a", "b"] && cd.rotation_invariant === true
    @test diag(cd.genetic_correlations) ≈ ones(2)
    @test genetic_correlation_plot_data(G).traits == ["trait_1", "trait_2"]
    @test genetic_correlation_plot_data(G; heritabilities = [0.3, 0.5]).heritabilities == [0.3, 0.5]

    # guards
    @test_throws ArgumentError genetic_pca_plot_data([1.0 0.0; 0.0 -1.0])         # indefinite
    @test_throws ArgumentError genetic_pca_plot_data(G; n_axes = 3)               # n_axes > p
    @test_throws ArgumentError genetic_correlation_plot_data(G; traits = ["a"])   # label length
end

@testset "Phase 3 random-regression covariance-function descriptors (#54)" begin
    # --- normalized Legendre basis: exact closed forms at t = -1, 0, 1 ---
    @test legendre_basis(0.0, 3) ≈ [sqrt(1 / 2), 0.0, sqrt(5 / 2) * (-1 / 2)]
    @test legendre_basis(1.0, 3) ≈ [sqrt(1 / 2), sqrt(3 / 2) * 1.0, sqrt(5 / 2) * 1.0]
    @test legendre_basis(-1.0, 3) ≈ [sqrt(1 / 2), sqrt(3 / 2) * -1.0, sqrt(5 / 2) * 1.0]
    @test length(legendre_basis(0.3, 4)) == 4
    @test legendre_basis(0.5, 1) ≈ [sqrt(1 / 2)]                      # degree 0 is the constant

    # orthonormality on [-1,1] by trapezoid quadrature: ∫ φ_m φ_n ≈ δ_mn
    grid = range(-1, 1; length = 4001)
    Φg = reduce(vcat, transpose(legendre_basis(t, 4)) for t in grid)  # 4001 × 4
    gram = zeros(4, 4)
    for j in 1:4, k in 1:4
        gram[j, k] = sum((Φg[i, j] * Φg[i, k] + Φg[i + 1, j] * Φg[i + 1, k]) / 2 *
                         (grid[i + 1] - grid[i]) for i in 1:(length(grid) - 1))
    end
    @test gram ≈ Matrix(I, 4, 4) atol = 1e-3

    # standardize_covariate: endpoints -> ∓1, midpoint -> 0
    @test standardize_covariate([10.0, 20.0, 30.0]) ≈ [-1.0, 0.0, 1.0]
    @test standardize_covariate([2.0, 6.0]; lower = 0.0, upper = 8.0) ≈ [-0.5, 0.5]
    @test_throws ArgumentError standardize_covariate([5.0, 5.0])

    # --- supplied-K_g descriptors on the documented fixture (convention lock) ---
    Kg = [1.0 0.3 0.0; 0.3 0.5 0.1; 0.0 0.1 0.2]
    ts = [-1.0, -0.5, 0.0, 0.5, 1.0]
    vg = rr_genetic_variance(Kg, ts)
    @test vg.covariate == ts
    @test vg.values ≈ [0.8431, 0.4597, 0.625, 0.9309, 2.6569] atol = 1e-3   # Kirkpatrick/Meyer Legendre convention
    @test all(vg.values .>= 0)

    surf = rr_genetic_covariance_surface(Kg, ts)
    @test surf.values ≈ transpose(surf.values)                              # symmetric
    @test diag(surf.values) ≈ vg.values                                     # diagonal == variance trajectory
    @test eigmin(Symmetric(surf.values)) >= -1e-8                           # PSD inherited from K_g

    cor = rr_genetic_correlation_surface(Kg, ts)
    @test diag(cor.values) ≈ ones(5)
    @test all(abs.(cor.values) .<= 1 + 1e-10)
    @test cor.values ≈ genetic_correlation(surf.values)
    @test cor.values[1, 5] ≈ 0.167 atol = 1e-3                              # ρ_g(-1, +1)

    h2 = rr_heritability(Kg, 0.4, ts)
    @test h2.values ≈ [0.678, 0.535, 0.610, 0.700, 0.869] atol = 1e-3
    @test all(0 .< h2.values .< 1)
    # heteroscedastic residual vector; constant vector reduces to the scalar case
    @test rr_heritability(Kg, fill(0.4, 5), ts).values ≈ h2.values
    @test rr_heritability(Kg, [0.4, 0.5, 0.6, 0.5, 0.4], ts).values[1] ≈
          vg.values[1] / (vg.values[1] + 0.4)

    # K_g = I gives v_g(t) = ‖φ(t)‖²
    @test rr_genetic_variance(Matrix(1.0I, 3, 3), ts).values ≈
          [sum(legendre_basis(t, 3) .^ 2) for t in ts]

    # --- guards ---
    @test_throws ArgumentError legendre_basis(1.5, 3)                       # |t| > 1
    @test_throws ArgumentError legendre_basis(0.0, 0)                       # order < 1
    @test_throws ArgumentError rr_genetic_variance([1.0 0.0; 0.0 -1.0], [0.0])  # indefinite K_g
    @test_throws ArgumentError rr_genetic_variance(ones(2, 3), [0.0])          # non-square
    @test_throws ArgumentError rr_heritability(Kg, -0.1, ts)               # non-positive residual
    @test_throws ArgumentError rr_heritability(Kg, [0.4, 0.5], ts)         # residual length mismatch
    @test_throws ArgumentError rr_genetic_correlation_surface([0.0 0.0; 0.0 1.0], [0.0])  # zero-variance point
end

@testset "Phase 3 random-regression eigen-function decomposition (#54 slice 4)" begin
    # Kirkpatrick covariance-function eigen-analysis of a supplied coefficient
    # genetic covariance K_g: eigen-decompose K_g, evaluate the eigenfunctions
    # ψ_j(t) = φ(t)ᵀ v_j over the Legendre basis. Rotation-invariant (reuses
    # genetic_pca), descriptive, supplied-covariance only.
    Kg = [1.0 0.3 0.0; 0.3 0.5 0.1; 0.0 0.1 0.2]
    k = size(Kg, 1)
    ts = [-1.0, -0.5, 0.0, 0.5, 1.0]
    ef = rr_eigenfunctions(Kg, ts)

    # eigenvalues / eigen-coefficients ARE the genetic_pca of K_g (the
    # rotation-invariant representation), descending
    pca = genetic_pca(Kg)
    @test ef.eigenvalues ≈ pca.values
    @test ef.eigen_coefficients ≈ pca.vectors
    @test issorted(ef.eigenvalues; rev = true)
    @test ef.covariate == ts

    # eigenfunctions evaluated at ts == Φ * eigen_coefficients
    Φ = legendre_design(ts, k)
    @test size(ef.eigenfunctions) == (length(ts), k)
    @test ef.eigenfunctions ≈ Φ * ef.eigen_coefficients

    # spectral reconstruction of the covariance surface:
    # Φ K_g Φᵀ = Σ_j λ_j ψ_j ψ_jᵀ = Ψ diag(λ) Ψᵀ
    surf = rr_genetic_covariance_surface(Kg, ts)
    @test ef.eigenfunctions * Diagonal(ef.eigenvalues) * transpose(ef.eigenfunctions) ≈
          surf.values atol = 1e-10

    # variance explained: descending, sums to 1, == λ / Σλ
    @test ef.variance_explained ≈ ef.eigenvalues ./ sum(ef.eigenvalues)
    @test sum(ef.variance_explained) ≈ 1.0
    @test issorted(ef.variance_explained; rev = true)

    # eigenfunction ORTHONORMALITY on [-1,1] (Kirkpatrick): ∫ ψ_i ψ_j ≈ δ_ij,
    # since the eigen-coefficients and the Legendre basis are both orthonormal
    grid = range(-1, 1; length = 4001)
    Ψg = rr_eigenfunctions(Kg, collect(grid)).eigenfunctions
    gram = zeros(k, k)
    for a in 1:k, b in 1:k
        gram[a, b] = sum((Ψg[i, a] * Ψg[i, b] + Ψg[i + 1, a] * Ψg[i + 1, b]) / 2 *
                         (grid[i + 1] - grid[i]) for i in 1:(length(grid) - 1))
    end
    @test gram ≈ Matrix(I, k, k) atol = 1e-3

    # diagonal K_g = diag(d): eigenvalues are sorted(d) descending
    d = [0.2, 0.9, 0.4]
    @test rr_eigenfunctions(Matrix(Diagonal(d)), ts).eigenvalues ≈ sort(d; rev = true)

    # rank-1 K_g = λ v vᵀ (unit v): one nonzero eigenvalue, all variance on axis 1
    v = [0.6, -0.8, 0.0]
    ef1 = rr_eigenfunctions(2.5 .* (v * transpose(v)), ts)
    @test ef1.variance_explained[1] ≈ 1.0 atol = 1e-8
    @test all(ef1.variance_explained[2:end] .< 1e-8)

    # guards (reuse the K_g PSD/shape guard and the |t| ≤ 1 basis guard)
    @test_throws ArgumentError rr_eigenfunctions([1.0 0.0; 0.0 -1.0], ts)   # indefinite K_g
    @test_throws ArgumentError rr_eigenfunctions(ones(2, 3), ts)           # non-square
    @test_throws ArgumentError rr_eigenfunctions(Kg, [1.5])                # |t| > 1
end

@testset "Phase 3 random-regression plot-data preparers (#54, plotting layer)" begin
    # Thin *_plot_data wrappers (marker_*_data convention): delegate to the existing
    # tested RR descriptors + carry honest-status flags (supplied, rotation_invariant)
    # for the R ggplot2 / Julia Makie drawing layer. No backend, no estimation.
    Kg = [1.0 0.3 0.0; 0.3 0.5 0.1; 0.0 0.1 0.2]
    ts = [-1.0, -0.5, 0.0, 0.5, 1.0]

    ef = rr_eigenfunctions(Kg, ts)
    pd = rr_eigenfunctions_plot_data(Kg, ts)
    @test pd.covariate == ef.covariate
    @test pd.eigenvalues == ef.eigenvalues
    @test pd.eigenfunctions == ef.eigenfunctions
    @test pd.variance_explained == ef.variance_explained
    @test pd.basis_order == 3
    @test pd.rotation_invariant === true && pd.supplied === true
    @test propertynames(pd) ==
          (:covariate, :eigenvalues, :eigenfunctions, :variance_explained, :basis_order, :rotation_invariant, :supplied)

    vg = rr_genetic_variance(Kg, ts)
    pv = rr_genetic_variance_plot_data(Kg, ts)
    @test pv.covariate == vg.covariate
    @test pv.genetic_variance == vg.values
    @test pv.heritability === nothing
    @test pv.basis_order == 3 && pv.supplied === true
    @test rr_genetic_variance_plot_data(Kg, ts; residual = 0.4).heritability ==
          rr_heritability(Kg, 0.4, ts).values

    ps = rr_covariance_surface_plot_data(Kg, ts)
    @test ps.surface == rr_genetic_covariance_surface(Kg, ts).values
    @test ps.is_correlation === false && ps.supplied === true
    pc = rr_covariance_surface_plot_data(Kg, ts; correlation = true)
    @test pc.surface == rr_genetic_correlation_surface(Kg, ts).values
    @test pc.is_correlation === true

    # guards delegate to the underlying descriptors
    @test_throws ArgumentError rr_eigenfunctions_plot_data([1.0 0.0; 0.0 -1.0], ts)  # non-PSD
    @test_throws ArgumentError rr_covariance_surface_plot_data(Kg, [1.5])            # |t| > 1
end

@testset "Phase 3 supplied-covariance random-regression MME (#54 slice 2)" begin
    # 5-animal pedigree, 2 records each at distinct covariates (n = 10), k = 2
    # (linear reaction norm: intercept + slope).
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5"],
        ["0", "0", "a1", "a1", "a2"], ["0", "0", "a2", "a2", "a3"])
    Ainv = pedigree_inverse(ped)
    q = length(ped.ids)
    rec = ["a1", "a1", "a2", "a2", "a3", "a3", "a4", "a4", "a5", "a5"]
    ts = standardize_covariate([1.0, 4.0, 2.0, 5.0, 1.5, 6.0, 3.0, 4.5, 2.5, 5.5])
    Phi = legendre_design(ts, 2)
    n = length(ts)
    @test size(Phi) == (10, 2)
    @test Phi[1, :] ≈ legendre_basis(ts[1], 2)          # design rows are the basis vectors
    Zinc = zeros(n, q)
    idx = Dict(id => i for (i, id) in enumerate(ped.ids))
    for r in 1:n
        Zinc[r, idx[rec[r]]] = 1.0
    end
    y = [2.3, 3.1, 1.8, 4.0, 2.9, 5.2, 3.3, 3.9, 2.1, 4.7]
    X = ones(n, 1)
    Kg = [1.0 0.2; 0.2 0.5]        # PD, UNEQUAL diagonal + off-diagonal coupling (pins coefficient ordering)
    σe2 = 0.4

    res = random_regression_mme(y, X, Phi, Zinc, Ainv, Kg, σe2; ids = ped.ids)
    @test res.random_coefficients.ids == ped.ids
    @test size(res.random_coefficients.values) == (q, 2)
    @test res.variance_components.K_g == Kg
    @test res.basis.ncoef == 2

    # INDEPENDENT dense marginal-GLS oracle (W built here from scratch, NOT via the
    # implementation's _rr_random_design, so a design/ordering bug cannot pass):
    A = inv(Matrix(Ainv))
    W = zeros(n, q * 2)
    for r in 1:n
        a = idx[rec[r]]
        W[r, (a - 1) * 2 + 1] = Phi[r, 1]
        W[r, (a - 1) * 2 + 2] = Phi[r, 2]
    end
    Gcov = kron(A, Kg)
    V = W * Gcov * transpose(W) + σe2 * Matrix(I, n, n)
    Vi = inv(V)
    β_oracle = (transpose(X) * Vi * X) \ (transpose(X) * Vi * y)
    a_oracle = permutedims(reshape(Gcov * transpose(W) * Vi * (y - X * β_oracle), 2, q))
    @test res.beta ≈ β_oracle atol = 1e-8
    @test res.random_coefficients.values ≈ a_oracle atol = 1e-8

    # degree-0 reduction: with k = 1 and K_g = [2σ²a], the RR MME equals the scalar
    # animal model (φ_0 = sqrt(1/2), so var(φ_0·a) = 0.5·2σ²a·A = σ²a·A): β matches
    # henderson_mme, and the RR coefficient a = sqrt(2)·u (since φ_0·a = u).
    σa2 = 0.8
    spec = animal_model_spec(y, X, sparse(Zinc), Ainv; ids = ped.ids, method = :REML)
    mme_h = henderson_mme(spec, σa2, σe2)
    rr0 = random_regression_mme(y, X, legendre_design(ts, 1), Zinc, Ainv,
                                fill(2σa2, 1, 1), σe2; ids = ped.ids)
    @test rr0.beta ≈ fixed_effects(mme_h) atol = 1e-8
    @test rr0.random_coefficients.values[:, 1] ≈ sqrt(2) .* breeding_values(mme_h).values atol = 1e-8

    # guards
    @test_throws ArgumentError random_regression_mme(y, X, Phi, Zinc, Ainv, [1.0 0.0; 0.0 -1.0], σe2)  # K_g not PD
    @test_throws ArgumentError random_regression_mme(y, X, Phi, Zinc, Ainv, Kg, -0.1)                  # σe2 ≤ 0
    @test_throws ArgumentError random_regression_mme(y, X, Phi[:, 1:1], Zinc, Ainv, Kg, σe2)           # Phi cols ≠ K_g dim
    @test_throws ArgumentError random_regression_mme(y[1:9], X, Phi, Zinc, Ainv, Kg, σe2)              # row mismatch
end

@testset "Phase 3 random-regression REML (#54 slice 3)" begin
    # Same 5-animal pedigree / 10 records (2 per animal at distinct covariates),
    # k = 2 (intercept + slope reaction norm). REML now ESTIMATES K_g (2×2) + σ²e.
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5"],
        ["0", "0", "a1", "a1", "a2"], ["0", "0", "a2", "a2", "a3"])
    Ainv = pedigree_inverse(ped)
    q = length(ped.ids)
    rec = ["a1", "a1", "a2", "a2", "a3", "a3", "a4", "a4", "a5", "a5"]
    ts = standardize_covariate([1.0, 4.0, 2.0, 5.0, 1.5, 6.0, 3.0, 4.5, 2.5, 5.5])
    n = length(ts)
    Zinc = zeros(n, q)
    idx = Dict(id => i for (i, id) in enumerate(ped.ids))
    for r in 1:n
        Zinc[r, idx[rec[r]]] = 1.0
    end
    # strong within-animal / family signal so the degree-0 reduction lands at an
    # INTERIOR σ²a (not the zero-variance boundary), making K_g[1,1] = 2σ²a a
    # non-vacuous check. Deterministic (the test suite is RNG-free).
    y = [4.5, 4.4, 1.5, 1.4, 3.8, 3.7, 3.9, 4.0, 2.3, 2.2]
    X = ones(n, 1)
    A = inv(Matrix(Ainv))

    # INDEPENDENT marginal-REML oracle log-likelihood at supplied (K_g, σ²e). W is
    # built here from scratch (NOT via the implementation), so a design/ordering or
    # likelihood-scale bug cannot pass. Full (n − p)·log(2π) constant included.
    function rr_oracle_loglik(Kg, σe2, order)
        Phi = legendre_design(ts, order)
        W = zeros(n, q * order)
        for r in 1:n
            a = idx[rec[r]]
            for c in 1:order
                W[r, (a - 1) * order + c] = Phi[r, c]
            end
        end
        V = W * kron(A, Kg) * transpose(W) + σe2 * Matrix(I, n, n)
        Vi = inv(V)
        XtViX = transpose(X) * Vi * X
        β = XtViX \ (transpose(X) * Vi * y)
        resid = y - X * β
        return -0.5 * ((n - size(X, 2)) * log(2π) + logdet(V) + logdet(XtViX) +
                       dot(resid, Vi * resid))
    end

    # --- k = 2 REML fit ---
    fit = fit_random_regression_reml(y, X, legendre_design(ts, 2), Zinc, Ainv; ids = ped.ids)
    @test fit.converged
    @test fit.basis.ncoef == 2
    @test size(fit.variance_components.K_g) == (2, 2)
    @test issymmetric(Symmetric(fit.variance_components.K_g))
    @test isposdef(Symmetric(fit.variance_components.K_g))
    @test fit.variance_components.sigma_e2 > 0
    @test fit.random_coefficients.ids == ped.ids
    @test size(fit.random_coefficients.values) == (q, 2)

    Khat = fit.variance_components.K_g
    σe2hat = fit.variance_components.sigma_e2

    # reported log-likelihood matches the independent oracle at the estimate
    @test fit.loglik ≈ rr_oracle_loglik(Khat, σe2hat, 2) atol = 1e-6
    # the estimate is a genuine maximum: it beats deliberately-wrong points
    @test fit.loglik >= rr_oracle_loglik([1.0 0.2; 0.2 0.5], 0.4, 2) - 1e-8
    @test fit.loglik >= rr_oracle_loglik(2.0 .* Khat, σe2hat, 2) - 1e-8
    @test fit.loglik >= rr_oracle_loglik(Khat, 4.0 * σe2hat, 2) - 1e-8
    @test fit.loglik >= rr_oracle_loglik(Matrix(0.25 * I, 2, 2), 1.0, 2) - 1e-8

    # EBV/coefficient consistency: the supplied-covariance MME at the estimate
    # reproduces the fit's BLUP coefficients and β (GLS BLUP == MME for a PD K_g).
    mme = random_regression_mme(y, X, legendre_design(ts, 2), Zinc, Ainv, Khat, σe2hat; ids = ped.ids)
    @test fit.beta ≈ mme.beta atol = 1e-7
    @test fit.random_coefficients.values ≈ mme.random_coefficients.values atol = 1e-7

    # --- degree-0 reduction (order = 1) to the scalar animal-model REML ---
    # at k = 1, V = (1/2)·K_g[1,1]·ZAZ' + σ²e·I, so the RR REML optimum maps to the
    # univariate REML optimum via K_g[1,1] = 2σ²a (φ_0² = 1/2): equal σ²e, equal loglik.
    spec = animal_model_spec(y, X, sparse(Zinc), Ainv; ids = ped.ids, method = :REML)
    uni = fit_sparse_reml(spec)
    rr1 = fit_random_regression_reml(y, X, legendre_design(ts, 1), Zinc, Ainv; ids = ped.ids)
    @test rr1.variance_components.K_g[1, 1] / 2 ≈ uni.variance_components.sigma_a2 rtol = 1e-3
    @test rr1.variance_components.sigma_e2 ≈ uni.variance_components.sigma_e2 rtol = 1e-3
    @test rr1.loglik ≈ uni.likelihood.loglik atol = 1e-4

    # guards
    @test_throws ArgumentError fit_random_regression_reml(y[1:9], X, legendre_design(ts, 2), Zinc, Ainv)  # row mismatch
    @test_throws ArgumentError fit_random_regression_reml(y, X, legendre_design(ts, 2), Zinc[:, 1:4], Ainv)  # Z cols ≠ q
    @test_throws ArgumentError fit_random_regression_reml(y, X, legendre_design(ts, 2), Zinc, Ainv;
                                                          initial = (sigma_e2 = -0.5,))  # bad initial
end

@testset "Genetic-GLLVM latent-structure descriptors (#50 slice 1, supplied Λ)" begin
    # 3 traits, 2 latent factors; deterministic loadings (RNG-free)
    Λ = [1.0 0.0; 0.5 0.8; 0.3 0.4]
    Ψ = [0.2, 0.3, 0.5]

    # --- low-rank (no uniqueness): Σ_g = ΛΛ' ---
    d = genetic_gllvm_descriptors(Λ)
    @test propertynames(d) == (:genetic_covariance, :genetic_variances, :genetic_correlation,
                               :communality, :genetic_pca, :g_max, :rank, :n_latent_factors)
    @test d.genetic_covariance ≈ lowrank_covariance(Λ)                  # gate 1 (Ψ = 0): exact
    @test d.genetic_variances ≈ diag(lowrank_covariance(Λ))
    @test d.rank == 2 && d.n_latent_factors == 2
    @test all(d.communality .≈ 1.0)                                     # gate 2: communality == 1 at Ψ = 0
    @test d.genetic_correlation ≈ genetic_correlation(lowrank_covariance(Λ))
    @test d.genetic_pca.values ≈ genetic_pca(lowrank_covariance(Λ)).values
    @test d.g_max.eigenvalue ≈ g_max(lowrank_covariance(Λ)).eigenvalue

    # --- factor-analytic: Σ_g = ΛΛ' + diag(Ψ) ---
    fa = genetic_gllvm_descriptors(Λ; uniqueness = Ψ)
    @test fa.genetic_covariance ≈ factor_analytic_covariance(Λ, Ψ)      # gate 1 (Ψ > 0): exact
    common = vec(sum(abs2, Λ; dims = 2))                                # diag(ΛΛ'), the common part
    @test fa.communality ≈ common ./ (common .+ Ψ)                      # gate 2: matches definition
    @test all(0 .<= fa.communality .<= 1)
    @test all(fa.communality .< 1)                                      # strictly < 1 with positive Ψ

    # --- gate 3: rotation invariance (Λ → ΛQ, Q orthogonal) ---
    θ = 0.7
    Q = [cos(θ) -sin(θ); sin(θ) cos(θ)]
    dR = genetic_gllvm_descriptors(Λ * Q; uniqueness = Ψ)
    @test dR.genetic_covariance ≈ fa.genetic_covariance
    @test dR.genetic_variances ≈ fa.genetic_variances
    @test dR.communality ≈ fa.communality
    @test dR.genetic_correlation ≈ fa.genetic_correlation
    @test dR.genetic_pca.values ≈ fa.genetic_pca.values

    # --- gate 4: reduction K = t, Λ = I, Ψ = 0 → Σ_g = I, communality = 1, eigenvalues all 1 ---
    di = genetic_gllvm_descriptors(Matrix(1.0I, 3, 3))
    @test di.genetic_covariance ≈ Matrix(1.0I, 3, 3)
    @test all(di.communality .≈ 1.0)
    @test di.genetic_pca.values ≈ [1.0, 1.0, 1.0]

    # --- gate 5: guards (delegated to lowrank_/factor_analytic_covariance) ---
    @test_throws ArgumentError genetic_gllvm_descriptors(Λ; uniqueness = [0.2, 0.3])        # Ψ length mismatch
    @test_throws ArgumentError genetic_gllvm_descriptors(Λ; uniqueness = [0.2, 0.3, -0.1])  # non-positive Ψ
    @test_throws ArgumentError genetic_gllvm_descriptors(zeros(3, 2))                        # zero common variance
    @test_throws ArgumentError genetic_gllvm_descriptors(zeros(3, 0))                        # no latent factors
end

@testset "Genetic-GLLVM Gaussian latent solve (#50 slice 2, supplied G_lat)" begin
    # 4-animal pedigree, 2 traits, one balanced record per animal (mirrors the
    # multivariate fixture) — the Gaussian genetic GLLVM == multivariate model at G0 = G_lat
    Ainv = pedigree_inverse([1, 2, 3, 4], [0, 0, 1, 1], [0, 0, 2, 2])
    n = 4; q = 4; t = 2
    Z = Matrix(1.0I, n, q)
    X = ones(n, 1)
    Y = [10.0 50.0; 12.0 47.0; 9.0 53.0; 11.0 49.0]
    R0 = [2.0 0.3; 0.3 1.0]

    # --- factor-analytic G_lat (PD via Ψ): K = 1 < t, defining identity ---
    Λ1 = reshape([0.8, 0.5], 2, 1)
    Ψ = [0.3, 0.5]
    glat = factor_analytic_covariance(Λ1, Ψ)
    g = genetic_gllvm_gaussian_mme(Y, X, Z, Ainv, Λ1, R0; uniqueness = Ψ)
    mv = multivariate_mme(Y, X, Z, Ainv, glat, R0)
    @test g.beta ≈ mv.beta                                             # defining identity (exact)
    @test g.breeding_values.values ≈ mv.breeding_values.values
    @test g.genetic_covariance ≈ glat
    @test g.n_latent_factors == 1
    @test g.latent_structure.communality ≈ genetic_gllvm_descriptors(Λ1; uniqueness = Ψ).communality
    @test propertynames(g) == (:beta, :breeding_values, :genetic_covariance, :residual_covariance,
                               :genetic_correlation, :residual_correlation, :traits,
                               :latent_structure, :n_latent_factors)

    # --- full-rank low-rank G_lat (K = t, PD without uniqueness) ---
    Λ2 = [1.2 0.2; 0.3 1.1]
    g2 = genetic_gllvm_gaussian_mme(Y, X, Z, Ainv, Λ2, R0)
    @test g2.beta ≈ multivariate_mme(Y, X, Z, Ainv, lowrank_covariance(Λ2), R0).beta
    @test g2.n_latent_factors == 2

    # --- rotation invariance: Λ → ΛQ (orthogonal Q) leaves the solve invariant ---
    θ = 0.6; Q = [cos(θ) -sin(θ); sin(θ) cos(θ)]
    gR = genetic_gllvm_gaussian_mme(Y, X, Z, Ainv, Λ2 * Q, R0)
    @test gR.beta ≈ g2.beta
    @test gR.breeding_values.values ≈ g2.breeding_values.values
    @test gR.genetic_covariance ≈ g2.genetic_covariance

    # --- t = 1, K = 1 reduction to the univariate animal model (henderson_mme) ---
    y1 = reshape(Y[:, 1], n, 1)
    λ = 0.9
    spec = animal_model_spec(Y[:, 1], X, sparse(Z), Ainv; ids = [1, 2, 3, 4], method = :REML)
    hm = henderson_mme(spec, λ^2, R0[1, 1])
    g1 = genetic_gllvm_gaussian_mme(y1, X, Z, Ainv, reshape([λ], 1, 1), reshape([R0[1, 1]], 1, 1))
    @test vec(g1.beta) ≈ hm.beta
    @test vec(g1.breeding_values.values) ≈ hm.animal_effects.values

    # --- guards ---
    @test_throws ArgumentError genetic_gllvm_gaussian_mme(Y, X, Z, Ainv, reshape([1.0, 1.0, 1.0], 3, 1), R0; uniqueness = [0.2, 0.3, 0.4])  # 3 traits vs Y's 2
    @test_throws ArgumentError genetic_gllvm_gaussian_mme(Y, X, Z, Ainv, Λ1, R0)  # K=1<t low-rank, no Ψ ⇒ singular G_lat
end

@testset "Genetic-GLLVM descriptors from an estimated FA/lowrank fit (#50)" begin
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    y1 = [2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5]; Y2 = hcat(y1, reverse(y1))
    X = ones(8, 1); Z = Matrix(1.0I, 8, 8)

    # --- factor-analytic fit (real, deterministic — same fixture as the FA REML testset) ---
    fa = fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :factor_analytic, rank = 1,
        initial = (loadings = reshape([0.5, -0.3], 2, 1), uniqueness = [0.4, 0.4], R0 = [1.0 0.0; 0.0 1.0]))
    dfa = genetic_gllvm_descriptors(fa)
    @test propertynames(dfa) == (:genetic_covariance, :genetic_variances, :genetic_correlation,
                                 :communality, :genetic_pca, :g_max, :rank, :n_latent_factors)
    G = fa.genetic_covariance; Ψ = genetic_uniqueness(fa)
    @test dfa.genetic_covariance ≈ G
    @test dfa.communality ≈ 1 .- Ψ ./ diag(G)                    # rotation-invariant: from G & Ψ, not loadings
    @test dfa.communality ≈ (diag(G) .- Ψ) ./ diag(G)
    @test all(0 .< dfa.communality .< 1)
    @test dfa.n_latent_factors == 1 && dfa.rank == 1
    @test dfa.genetic_pca.values ≈ genetic_pca(G).values

    # --- low-rank fit: Ψ = nothing ⇒ communality = 1 (all genetic variance common) ---
    low = fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :lowrank, rank = 1,
        initial = (loadings = reshape([0.7, -0.4], 2, 1), R0 = [1.0 0.0; 0.0 1.0]))
    dlow = genetic_gllvm_descriptors(low)
    @test genetic_uniqueness(low) === nothing
    @test all(dlow.communality .≈ 1.0)
    @test dlow.genetic_covariance ≈ low.genetic_covariance

    # --- explicit communality values via a synthetic structured result ---
    Λ = [1.0 0.2; 0.4 0.9; 0.3 0.5]; ψ = [0.3, 0.4, 0.6]
    Gs = Λ * transpose(Λ) + Diagonal(ψ)
    synth = (genetic_covariance = Gs, residual_covariance = Matrix(1.0I, 3, 3),
             beta = zeros(1, 3), breeding_values = (ids = [1], traits = ["t1", "t2", "t3"], values = zeros(1, 3)),
             genetic_structure = :factor_analytic, genetic_rank = 2,
             genetic_loadings = Λ, genetic_uniqueness = ψ)
    ds = genetic_gllvm_descriptors(synth)
    @test ds.communality ≈ vec(sum(abs2, Λ; dims = 2)) ./ diag(Gs)   # == (ΛΛ')_tt / G_tt
    @test ds.n_latent_factors == 2

    # --- reject rotation-free structures (no latent-factor interpretation) ---
    full = fit_multivariate_reml(Y2, X, Z, Ainv)                      # :unstructured
    @test_throws ArgumentError genetic_gllvm_descriptors(full)
    diagfit = fit_multivariate_reml(Y2, X, Z, Ainv; genetic_structure = :diagonal)
    @test_throws ArgumentError genetic_gllvm_descriptors(diagfit)
end

@testset "Genetic-GLLVM K-factor latent Laplace marginal (#50 slice 2, non-Gaussian)" begin
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = Matrix(pedigree_inverse(ped)); q = 8
    Z = Matrix(1.0I, q, q); X = ones(q, 1)
    gl = HSquared.gllvm_laplace_marginal_loglik
    lap = HSquared.laplace_marginal_loglik

    # --- reduction 1: K=1, T=1 reduces EXACTLY to the single-factor kernel (σ²a = λ²) ---
    λ = 0.8; σe = 1.3
    y1 = reshape([2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5], q, 1)
    g_gauss = gl(y1, Ainv, reshape([λ], 1, 1), HSquared.GaussianResponse(σe); X = X)
    s_gauss = lap(vec(y1), X, Z, Ainv, λ^2, HSquared.GaussianResponse(σe))
    @test g_gauss.loglik ≈ s_gauss.loglik                      # Gaussian: exact
    @test size(g_gauss.beta) == (1, 1) && size(g_gauss.g) == (q, 1)
    yp = reshape(Float64[2, 1, 3, 0, 4, 2, 1, 5], q, 1)
    g_pois = gl(yp, Ainv, reshape([λ], 1, 1), HSquared.PoissonResponse(); X = X)
    s_pois = lap(vec(yp), X, Z, Ainv, λ^2, HSquared.PoissonResponse())
    @test g_pois.loglik ≈ s_pois.loglik rtol = 1e-7            # Poisson: exact (Laplace affine-invariance)
    @test g_pois.converged

    # --- reduction 2: Gaussian, full-rank Λ (K=T=2) == multivariate REML marginal at G0=ΛΛ' ---
    Y2 = [2.0 5.0; 3.0 4.5; 2.5 5.2; 3.5 4.0; 4.0 6.0; 1.5 3.5; 3.0 5.0; 4.5 6.2]
    Λ2 = [1.1 0.3; 0.4 1.2]; σe2 = 0.9
    g2 = gl(Y2, Ainv, Λ2, HSquared.GaussianResponse(σe2); X = X)
    mv = HSquared._multivariate_reml_loglik(Y2, X, Z, Ainv, Λ2 * transpose(Λ2), σe2 * Matrix(1.0I, 2, 2))
    @test g2.loglik ≈ mv rtol = 1e-7
    @test size(g2.beta) == (1, 2) && size(g2.g) == (q, 2)

    # --- non-Gaussian convergence + mode-stationarity (Bernoulli / Binomial) ---
    yb = Float64[1 0; 0 1; 1 1; 0 0; 1 0; 1 1; 0 1; 1 0]
    gb = gl(yb, Ainv, Λ2, HSquared.BernoulliResponse(); X = X)
    @test gb.converged && gb.gradient_norm < 1e-8 && isfinite(gb.loglik)
    ybin = Float64[3 7; 5 4; 6 6; 2 8; 4 5; 7 3; 1 9; 8 2]
    gbin = gl(ybin, Ainv, Λ2, HSquared.BinomialResponse(10); X = X)
    @test gbin.converged && gbin.gradient_norm < 1e-8 && isfinite(gbin.loglik)

    # --- non-Gaussian K>1 VALUE anchor (not just stationarity): a block-diagonal Λ
    #     makes the traits INDEPENDENT, so the K=2 Poisson marginal must equal the SUM
    #     of two single-factor laplace marginals (σ²a = a²/b²). Pins the constant term
    #     (e.g. the 0.5·K·logdet(Ainv) factor) against the trusted single-factor kernel.
    a = 0.7; b = 1.1
    Yp2 = Float64[2 4; 1 3; 3 5; 0 2; 4 6; 2 1; 1 7; 5 0]
    gK2 = gl(Yp2, Ainv, [a 0.0; 0.0 b], HSquared.PoissonResponse(); X = X)
    s_a = lap(Yp2[:, 1], X, Z, Ainv, a^2, HSquared.PoissonResponse())
    s_b = lap(Yp2[:, 2], X, Z, Ainv, b^2, HSquared.PoissonResponse())
    @test gK2.loglik ≈ s_a.loglik + s_b.loglik rtol = 1e-7

    # --- singular G_lat (K<T, no Ψ) and K>T both work — P = I_K⊗Ainv is full-rank
    #     regardless of rank(ΛΛ'), unlike the Gaussian-MME path which rejects a singular
    #     G_lat — and equal the multivariate REML marginal at the same (possibly singular) ΛΛ'.
    Λsing = reshape([1.0, 2.0], 2, 1)               # T=2, K=1 ⇒ ΛΛ' rank-1 (singular)
    gsing = gl(Y2, Ainv, Λsing, HSquared.GaussianResponse(σe2); X = X)
    @test gsing.loglik ≈ HSquared._multivariate_reml_loglik(Y2, X, Z, Ainv,
        Λsing * transpose(Λsing), σe2 * Matrix(1.0I, 2, 2)) rtol = 1e-7
    Λwide = [1.1 0.3 0.2; 0.4 1.2 0.5]              # T=2, K=3 (K>T)
    gwide = gl(Y2, Ainv, Λwide, HSquared.GaussianResponse(σe2); X = X)
    @test gwide.loglik ≈ HSquared._multivariate_reml_loglik(Y2, X, Z, Ainv,
        Λwide * transpose(Λwide), σe2 * Matrix(1.0I, 2, 2)) rtol = 1e-7
    @test size(gwide.g) == (q, 3)

    # --- guards ---
    @test_throws ArgumentError gl(Y2, Ainv, reshape([1.0], 1, 1), HSquared.GaussianResponse(1.0); X = X)  # Λ rows ≠ T
    @test_throws ArgumentError gl(Y2, Matrix(1.0I, 7, 7), Λ2, HSquared.GaussianResponse(1.0); X = X)        # Ainv ≠ q×q
    @test_throws ArgumentError gl(Y2, Ainv, Λ2, HSquared.PoissonResponse(); X = X)                          # non-count Y
end

@testset "Genetic-GLLVM REML over G_lat (#50 slice 3)" begin
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = Matrix(pedigree_inverse(ped)); q = 8
    Z = Matrix(1.0I, q, q); X = ones(q, 1)
    fitr = HSquared.fit_gllvm_laplace_reml
    gl = HSquared.gllvm_laplace_marginal_loglik

    # --- K=1, T=1 Poisson REML reduces to the single-factor fit_laplace_reml (σ²a = λ̂²) ---
    yp = reshape(Float64[2, 1, 3, 0, 4, 2, 1, 5], q, 1)
    gr = fitr(yp, Ainv, HSquared.PoissonResponse(); rank = 1, initial = reshape([1.0], 1, 1))
    fl = fit_laplace_reml(vec(yp), X, Z, Ainv; family = :poisson, initial = (sigma_a2 = 1.0,))
    @test gr.genetic_covariance[1, 1] ≈ variance_components(fl).sigma_a2 rtol = 2e-3
    @test gr.converged
    @test size(gr.genetic_covariance) == (1, 1) && gr.n_latent_factors == 1

    # --- multi-trait Poisson rank-1: the optimum improves over the start (objective maximized) ---
    Yp2 = Float64[2 4; 1 3; 3 5; 0 2; 4 6; 2 1; 1 7; 5 0]
    Λ0 = reshape([0.6, 0.5], 2, 1)
    gr2 = fitr(Yp2, Ainv, HSquared.PoissonResponse(); rank = 1, initial = Λ0)
    @test gr2.converged
    @test gr2.loglik ≥ gl(Yp2, Ainv, Λ0, HSquared.PoissonResponse(); X = X).loglik - 1e-6
    @test size(gr2.genetic_covariance) == (2, 2)
    @test size(gr2.breeding_values) == size(Yp2)
    @test haskey(gr2.latent_structure, :communality)

    # --- Gaussian self-consistency: the marginal at the optimum equals the multivariate
    #     REML marginal at Λ̂Λ̂' (R0 = σ²e·I), confirming the reported G_lat ---
    Yg = [2.0 5.0; 3.0 4.5; 2.5 5.2; 3.5 4.0; 4.0 6.0; 1.5 3.5; 3.0 5.0; 4.5 6.2]; σe = 0.9
    gg = fitr(Yg, Ainv, HSquared.GaussianResponse(σe); rank = 1, initial = reshape([0.8, 0.6], 2, 1))
    @test gg.converged
    @test gg.loglik ≈ HSquared._multivariate_reml_loglik(Yg, X, Z, Ainv,
        gg.genetic_covariance, σe * Matrix(1.0I, 2, 2)) rtol = 1e-7
    @test gg.uniqueness === nothing                                  # low-rank carries no Ψ

    # --- factor-analytic (+Ψ) structure: estimate Λ AND per-trait Ψ via augmented loadings
    #     [Λ | diag(√Ψ)] (so G_lat = Λ̂Λ̂' + diag(Ψ̂)), reusing the marginal unchanged ---
    fa = fitr(Yg, Ainv, HSquared.GaussianResponse(σe); rank = 1, structure = :factor_analytic,
              initial = reshape([0.8, 0.6], 2, 1), initial_uniqueness = [0.3, 0.3])
    # T = 2, K = 1 FA: four parameters for three G_lat entries, an exact ridge (#424)
    @test fa.mode_converged
    @test !fa.converged
    @test fa.uniqueness !== nothing && length(fa.uniqueness) == 2 && all(fa.uniqueness .> 0)
    @test all(0 .< fa.latent_structure.communality .< 1)             # Ψ > 0 ⇒ communality < 1
    @test fa.loglik ≈ HSquared._multivariate_reml_loglik(Yg, X, Z, Ainv,
        fa.genetic_covariance, σe * Matrix(1.0I, 2, 2)) rtol = 1e-7  # Gaussian self-consistency at Ĝ = Λ̂Λ̂' + Ψ̂
    @test fa.loglik ≥ gg.loglik - 1e-4                               # FA nests low-rank (Ψ → 0)
    fap = fitr(Yp2, Ainv, HSquared.PoissonResponse(); rank = 1, structure = :factor_analytic,
               initial = reshape([0.5, 0.4], 2, 1), initial_uniqueness = [0.2, 0.2])
    @test !fap.converged                                             # same T = 2, K = 1 ridge (#424)
    @test all(fap.uniqueness .> 0)

    # --- guards ---
    @test_throws ArgumentError fitr(Yg, Ainv, HSquared.GaussianResponse(1.0); rank = 0)
    @test_throws ArgumentError fitr(Yg, Ainv, HSquared.GaussianResponse(1.0); rank = 1, initial = reshape([1.0], 1, 1))
    @test_throws ArgumentError fitr(Yg, Ainv, HSquared.GaussianResponse(1.0); rank = 1, structure = :bogus)
    @test_throws ArgumentError fitr(Yg, Ainv, HSquared.GaussianResponse(1.0); rank = 1,
        structure = :factor_analytic, initial_uniqueness = [0.1])    # wrong Ψ length
end

@testset "Genetic-GLLVM per-trait response families (#50 slice 2 extension)" begin
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = Matrix(pedigree_inverse(ped)); q = 8
    X = ones(q, 1)
    gl = HSquared.gllvm_laplace_marginal_loglik
    Λ2 = [1.1 0.3; 0.4 1.2]    # 2×2 loadings, T=2 traits

    # --- 1. reduction: Vector of T IDENTICAL families == scalar family (exact equality) ---
    Yp2 = Float64[2 4; 1 3; 3 5; 0 2; 4 6; 2 1; 1 7; 5 0]
    r_scalar = gl(Yp2, Ainv, Λ2, HSquared.PoissonResponse(); X = X)
    r_vector = gl(Yp2, Ainv, Λ2, [HSquared.PoissonResponse(), HSquared.PoissonResponse()]; X = X)
    @test r_scalar.loglik == r_vector.loglik          # EXACT: same per-record family dispatch
    @test r_scalar.converged && r_vector.converged
    @test size(r_vector.beta) == (1, 2) && size(r_vector.g) == (q, 2)

    # --- 2. mixed families: trait 1 Poisson (counts), trait 2 Gaussian (continuous) ---
    #    Y[:, 1] = integer counts (≥ 0), Y[:, 2] = continuous measurements
    Ymix = hcat(Float64[2, 1, 3, 0, 4, 2, 1, 5], Float64[2.1, 3.4, 2.8, 3.1, 4.2, 1.9, 3.0, 4.7])
    σe = 1.2
    families_mix = [HSquared.PoissonResponse(), HSquared.GaussianResponse(σe)]
    r_mix = gl(Ymix, Ainv, Λ2, families_mix; X = X)
    @test r_mix.converged
    @test isfinite(r_mix.loglik)
    @test size(r_mix.beta) == (1, 2) && size(r_mix.g) == (q, 2)

    # --- 3. guard: families vector of wrong length throws ArgumentError ---
    @test_throws ArgumentError gl(Yp2, Ainv, Λ2, [HSquared.PoissonResponse()]; X = X)         # length 1 ≠ T=2
    @test_throws ArgumentError gl(Yp2, Ainv, Λ2,
        [HSquared.PoissonResponse(), HSquared.PoissonResponse(), HSquared.PoissonResponse()];
        X = X)    # length 3 ≠ T=2
end

@testset "Genetic-GLLVM consumability: per-trait families in REML + GeneticGLLVMFit (#50)" begin
    # Shared 8-animal pedigree fixture (same as the other GLLVM REML testsets above).
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = Matrix(pedigree_inverse(ped)); q = 8
    X = ones(q, 1)
    fitr = HSquared.fit_gllvm_laplace_reml

    # Mixed-family response: trait 1 = Poisson counts, trait 2 = Gaussian continuous.
    Ymix = hcat(Float64[2, 1, 3, 0, 4, 2, 1, 5],
                Float64[2.1, 3.4, 2.8, 3.1, 4.2, 1.9, 3.0, 4.7])
    σe = 1.0
    families_mix = [HSquared.PoissonResponse(), HSquared.GaussianResponse(σe)]

    # (a) Per-trait [Poisson, Gaussian] REML fit converges.
    fit_mix = fitr(Ymix, Ainv, families_mix; rank = 1,
                   initial = reshape([0.6, 0.5], 2, 1))
    @test fit_mix.converged
    @test isfinite(fit_mix.loglik)
    @test size(fit_mix.genetic_covariance) == (2, 2)
    @test size(fit_mix.breeding_values) == size(Ymix)

    # (b) Uniform-vector family gives the SAME genetic_covariance as the scalar fit (exact).
    Yp2 = Float64[2 4; 1 3; 3 5; 0 2; 4 6; 2 1; 1 7; 5 0]
    Λ0 = reshape([0.6, 0.5], 2, 1)
    fit_scalar = fitr(Yp2, Ainv, HSquared.PoissonResponse(); rank = 1, initial = Λ0)
    fit_vec    = fitr(Yp2, Ainv, [HSquared.PoissonResponse(), HSquared.PoissonResponse()];
                     rank = 1, initial = Λ0)
    @test fit_scalar.genetic_covariance == fit_vec.genetic_covariance   # exact: same optimizer path

    # (c) GeneticGLLVMFit extractor methods return the expected fields.
    #   genetic_covariance: K×K PSD (rank-1 outer product ⟹ PSD with one positive eigenvalue)
    G = HSquared.genetic_covariance(fit_scalar)
    @test G isa Matrix{Float64}
    @test size(G) == (2, 2)
    @test all(eigvals(Symmetric(G)) .>= -1e-12)      # PSD (rank-1 low-rank, smallest ≈ 0)
    #   breeding_values: q × T trait genetic conditional modes
    bv = HSquared.breeding_values(fit_scalar)
    @test bv isa Matrix{Float64}
    @test size(bv) == size(Yp2)
    #   latent_structure: NamedTuple with communality field
    ls = HSquared.latent_structure(fit_scalar)
    @test haskey(ls, :communality)
    @test all(ls.communality .≈ 1.0)                 # low-rank (no Ψ) ⟹ communality = 1
    #   loglik: finite scalar
    ll = HSquared.loglik(fit_scalar)
    @test isfinite(ll)
    @test ll ≈ fit_scalar.loglik

    # (d) All existing GLLVM REML tests still produce GeneticGLLVMFit (not NamedTuple).
    #     Spot-check the K=1,T=1 Poisson reduction fit (same fixture as slice-3 testset).
    yp = reshape(Float64[2, 1, 3, 0, 4, 2, 1, 5], q, 1)
    gr = fitr(yp, Ainv, HSquared.PoissonResponse(); rank = 1, initial = reshape([1.0], 1, 1))
    @test gr isa HSquared.GeneticGLLVMFit
    @test gr.converged
    @test size(gr.genetic_covariance) == (1, 1)
    @test gr.n_latent_factors == 1
    @test gr.uniqueness === nothing          # low-rank carries no Ψ
end

@testset "breeding_values_plot_data (#54 set B, EBV caterpillar, #93 parity)" begin
    ped = normalize_pedigree(["a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"],
        ["0", "0", "a1", "a1", "a2", "a2", "a3", "a5"],
        ["0", "0", "a2", "a2", "0", "0", "a4", "a6"])
    Ainv = pedigree_inverse(ped)
    spec = animal_model_spec([2.0, 3.0, 2.5, 3.5, 4.0, 1.5, 3.0, 4.5], ones(8, 1),
        sparse(1.0I, 8, 8), Ainv; ids = ped.ids, method = :REML)
    fit = fit_ai_reml(spec; initial = (sigma_a2 = 1.0, sigma_e2 = 1.0))
    pd = breeding_values_plot_data(fit)
    @test propertynames(pd) == (:id, :trait, :value, :pev, :pev_scale)
    @test pd.id == collect(breeding_values(fit).ids)
    @test pd.value ≈ breeding_values(fit).values                       # value == EBV (R column)
    @test pd.pev ≈ prediction_error_variance(fit).values               # pev == validation-scale PEV
    @test pd.pev_scale == "validation"                                 # honest-status flag
    @test all(pd.trait .== 1) && length(pd.value) == 8 && length(pd.pev) == 8
    # trait-label kwarg
    pd2 = breeding_values_plot_data(fit; trait = "weight")
    @test all(pd2.trait .== "weight")
end

@testset "hsquared_figure drawing stub (HSquaredMakieExt weak-dep, #93)" begin
    # `hsquared_figure` is a STUB in /src: the drawing METHOD lives in the
    # `HSquaredMakieExt` package extension, which loads only when a Makie backend
    # and AlgebraOfGraphics are in scope (`using CairoMakie, AlgebraOfGraphics`).
    # Makie/AoG are deliberately kept OUT of the default test/CI environment
    # (heavy plotting stack — cost discipline), so in CI the stub must be a
    # method-less generic function: any call throws `MethodError` until the plotting
    # weak dependencies activate the extension.
    #
    # TRAP — READ THIS BEFORE TRUSTING A GREEN CI RUN. `isempty(methods(...))` passes
    # PRECISELY WHEN THE EXTENSION FAILS TO LOAD. This testset is therefore ZERO evidence
    # that the drawing layer loads, resolves, or draws correctly; it only pins the
    # dependency-free posture. The drawing layer is verified only by a live draw — locally,
    # or via the opt-in `plotting` CI job described below; never by this testset.
    # Raw-Makie draw: after-task report
    # `2026-06-22-l1-makie-figures.md`. AlgebraOfGraphics draw (the current code path for
    # `:variance_components` and `:breeding_values`):
    # `docs/dev-log/check-log.d/2026-07-08-plotting-aog.md`, driver
    # `docs/dev-log/scripts/2026-07-08-plotting-aog-livedraw.jl`.
    #
    # The driver also runs in CI as the OPT-IN `plotting` job (off by default; dispatch the
    # CI workflow with `run_plotting = true`). Run it on any Makie / AlgebraOfGraphics /
    # CairoMakie bump, and on any PR touching `ext/HSquaredMakieExt.jl`. It uploads the
    # rendered PNGs as an artifact, because a green there is still not visual verification.
    @test hsquared_figure isa Function
    @test isempty(methods(hsquared_figure))          # stub: no methods without Makie
    @test_throws MethodError hsquared_figure((term = ["x"], panel = ["heritability"]))
    @test_throws MethodError hsquared_figure((value = [1.0], pev = [0.1], pev_scale = "validation"))
    @test_throws MethodError hsquared_figure((traits = ["a"], genetic_correlations = [1.0;;],
                                              heritabilities = nothing, rotation_invariant = true))
    @test_throws MethodError hsquared_figure((is_eigenstructure_not_loadings = true,
                                              eigenvalues = [1.0], variance_explained = [1.0],
                                              axis_labels = ["PC1"]))
    # set D (markers) + set A (random regression): one representative payload each;
    # all must still throw MethodError in the dependency-free build (no method leaked).
    @test_throws MethodError hsquared_figure((marker_ids = ["m1"], chromosomes = ["1"],
                                              positions = [1.0], plot_positions = [1.0],
                                              p_values = [0.1], neglog10_p_values = [1.0]))
    @test_throws MethodError hsquared_figure((expected_neglog10_p_values = [1.0],
                                              observed_neglog10_p_values = [1.0]))
    @test_throws MethodError hsquared_figure((covariate = [0.0], genetic_variance = [1.0],
                                              heritability = nothing, supplied = true))
    @test_throws MethodError hsquared_figure((covariate = [0.0], surface = [1.0;;],
                                              is_correlation = true, supplied = true))
    @test_throws MethodError hsquared_figure((covariate = [0.0], eigenvalues = [1.0],
                                              eigenfunctions = [1.0;;], variance_explained = [1.0],
                                              rotation_invariant = true, supplied = true))
end

@testset "gpu genomic relationship stubs (HSquaredCUDAExt weak-dep, Wave F G1)" begin
    # `gpu_genomic_relationship_matrix` / `gpu_genomic_relationship_inverse` are STUBS in
    # /src: the GPU METHODS live in the `HSquaredCUDAExt` package extension, which loads
    # only when CUDA is in scope (`using CUDA`). CUDA is deliberately OUT of the default
    # test/CI environment (no GPU on CI — cost discipline, the same posture as Makie), so
    # in CI the stubs must be method-less generic functions: any call throws `MethodError`
    # until the extension activates. The CPU↔GPU agreement + benchmark are verified on a
    # CUDA device via the opt-in cluster script sim/drac/g1_gpu_genomic.jl, never in CI.
    @test gpu_genomic_relationship_matrix isa Function
    @test gpu_genomic_relationship_inverse isa Function
    @test gpu_fit_gblup isa Function
    @test isempty(methods(gpu_genomic_relationship_matrix))   # stub: no methods without CUDA
    @test isempty(methods(gpu_genomic_relationship_inverse))
    @test isempty(methods(gpu_fit_gblup))                     # v0.7 G-A device-resident GBLUP stub
    markers = [0.0 1.0 2.0; 1.0 1.0 0.0; 2.0 0.0 1.0]
    @test_throws MethodError gpu_genomic_relationship_matrix(markers)
    @test_throws MethodError gpu_genomic_relationship_matrix(markers; method = :vanraden2)
    # v0.7 G-B: the opt-in mixed-precision kwarg is still a stub without CUDA (no method leaked).
    @test_throws MethodError gpu_genomic_relationship_matrix(markers; precision = Float32)
    @test_throws MethodError gpu_genomic_relationship_inverse([1.0 0.0; 0.0 1.0])
    @test_throws MethodError gpu_fit_gblup([1.0, 2.0, 3.0], ones(3, 1), sparse(1.0I, 3, 3), markers, 1.0, 1.0)
end

@testset "BLUPF90 multivariate starter packet preflight (#49)" begin
    mktempdir() do dir
        packet = HSquaredBLUPF90MultitraitPacket.generate_blupf90_multitrait_packet(out = dir)
        @test packet.output_dir == dir
        @test packet.n_records == 80
        @test packet.n_pedigree == 20
        @test packet.G0 ≈ [0.603628485824786 0.111950277319089;
                           0.111950277319089 0.270353350669321]
        @test packet.R0 ≈ [0.263112353813569 0.000307890389649347;
                           0.000307890389649347 0.0906582303261327]

        dat = readlines(joinpath(dir, "blupf90_multitrait.dat"))
        ped = readlines(joinpath(dir, "blupf90_multitrait.ped"))
        id_map = readlines(joinpath(dir, "animal_id_map.csv"))
        renum = readlines(joinpath(dir, "renumf90.par"))
        @test length(dat) == packet.n_records
        @test length(ped) == packet.n_pedigree
        @test length(id_map) == packet.n_pedigree + 1
        @test id_map[1] == "animal,code"
        @test all(length(split(line)) == 5 for line in dat)
        @test all(length(split(line)) == 3 for line in ped)
        @test split(dat[1]) == ["4.67680263095412", "7.83574837591004", "1", "-1.5", "1"]
        @test split(ped[1]) == ["1", "0", "0"]
        @test split(ped[7]) == ["7", "1", "4"]
        @test id_map[2] == "f1,1"
        @test id_map[end] == "a14,20"
        @test all(row -> row[3] == "1", split.(dat))
        @test all(row -> all(!isnothing(tryparse(Float64, value)) for value in row), split.(dat))
        @test all(row -> all(!isnothing(tryparse(Int, value)) for value in row), split.(ped))
        @test "DATAFILE" in renum
        @test renum[findfirst(==("DATAFILE"), renum) + 1] == "blupf90_multitrait.dat"
        @test "TRAITS" in renum
        @test renum[findfirst(==("TRAITS"), renum) + 1] == "1 2"
        @test "FIELDS_PASSED TO OUTPUT" in renum
        @test renum[findfirst(==("FIELDS_PASSED TO OUTPUT"), renum) + 1] == ""
        @test "WEIGHT(S)" in renum
        @test renum[findfirst(==("WEIGHT(S)"), renum) + 1] == ""
        @test "3 3 cross alpha" in renum
        @test "4 4 cov" in renum
        @test "5 5 cross alpha" in renum
        @test "FILE_POS" in renum
        @test renum[findfirst(==("FILE_POS"), renum) + 1] == "1 2 3 0 0"
        @test "OPTION method VCE" in renum
        @test !any(startswith(strip(line), "#") for line in dat)
        @test !any(startswith(strip(line), "#") for line in ped)
        @test !any(startswith(strip(line), "#") for line in renum)

        checked = HSquaredBLUPF90MultitraitPacket.validate_blupf90_multitrait_packet(out = dir)
        @test checked.n_records == packet.n_records
        @test checked.n_pedigree == packet.n_pedigree
        @test checked.G0 == packet.G0
        @test checked.R0 == packet.R0
    end

    probe = HSquaredBLUPF90MultitraitPacket.probe_blupf90_executables()
    @test Set(keys(probe)) == Set(HSquaredBLUPF90MultitraitPacket.BLUPF90_EXECUTABLES)
    @test all(path -> isnothing(path) || path isa String, values(probe))
end

# ============================================================================
# P0.3 payload-v2 parser (docs/design/21-payload-v2-multiblock-schema.md §6)
# CONTRACT-ONLY: reuses existing estimators, no new numerics, no covered change.
# this contract-only slice does not change the validation_status() row count or public_covered_count.
# ============================================================================
@testset "payload-v2 parser (P0.3)" begin
    # Shared small pedigree fixture (same as Phase 3 two-effect testset).
    # 4 animals: founders 1,2; offspring 3,4 (parents 1,2).
    ped_ids  = [1, 2, 3, 4]
    ped_sire = [0, 0, 1, 1]
    ped_dam  = [0, 0, 2, 2]
    Ainv_direct = pedigree_inverse(ped_ids, ped_sire, ped_dam)

    # 8 records, 2 per animal.
    Z_animal = zeros(8, 4)
    for (rec, an) in enumerate([1, 1, 2, 2, 3, 3, 4, 4]); Z_animal[rec, an] = 1.0; end
    y_obs = [14.0, 13.0, 6.9, 6.1, 12.1, 11.5, 8.9, 8.5]
    X_int = ones(8, 1)  # intercept

    # Helper: build a pedigree sub-dict suitable for a block.
    pedigree_rows = Dict("id" => ped_ids, "sire" => ped_sire, "dam" => ped_dam)

    # -----------------------------------------------------------------------
    # (a) v0.1 alias: single pedigree block (top-level Z / no payload_version)
    # -----------------------------------------------------------------------
    @testset "(a) v0.1 alias — single pedigree block" begin
        # Legacy flat form: top-level Z, pedigree, ainv_status in metadata.
        legacy_payload = Dict(
            "y"        => y_obs,
            "X"        => X_int,
            "Z"        => Z_animal,
            "pedigree" => pedigree_rows,
            "metadata" => Dict("ainv_status" => "build_in_julia"),
        )

        parsed = parse_payload_v2(legacy_payload)
        @test parsed.dispatch == :animal
        @test length(parsed.blocks) == 1
        b = parsed.blocks[1]
        @test b.name == "animal"
        @test b.type == "pedigree"

        # fit_payload_v2 returns an AnimalModelFit
        fit_via_v2 = fit_payload_v2(legacy_payload)
        @test fit_via_v2 isa HSquared.AnimalModelFit

        # Direct animal-model fit for comparison
        fit_direct = fit_animal_model(y_obs, X_int, sparse(Z_animal), sparse(Matrix(Ainv_direct));
                                      method = :REML)
        @test fit_via_v2.variance_components.sigma_a2 ≈
              fit_direct.variance_components.sigma_a2 atol = 1e-10
        @test fit_via_v2.variance_components.sigma_e2 ≈
              fit_direct.variance_components.sigma_e2 atol = 1e-10

        # result_payload_v2 single-block fast path: legacy flat fields present
        res = result_payload_v2(fit_via_v2, parsed)
        @test hasproperty(res, :variance_components)
        @test hasproperty(res.variance_components, :sigma_a2)
        @test hasproperty(res, :heritability)
        @test hasproperty(res, :random_effects)
        @test hasproperty(res.random_effects, :animal)
        @test res.variance_components.sigma_a2 ≈ fit_direct.variance_components.sigma_a2 atol = 1e-10
        @test res.heritability ≈ fit_direct.variance_components.sigma_a2 /
            (fit_direct.variance_components.sigma_a2 + fit_direct.variance_components.sigma_e2) atol = 1e-10

        # Equivalently: v2 payload with explicit single pedigree block
        v2_payload = Dict(
            "payload_version" => 2,
            "y"              => y_obs,
            "X"              => X_int,
            "random_effects" => [
                Dict(
                    "name"           => "animal",
                    "type"           => "pedigree",
                    "Z"              => Z_animal,
                    "relmat_status"  => "build_in_julia",
                    "pedigree"       => pedigree_rows,
                    "ids"            => ped_ids,
                )
            ],
        )
        parsed2 = parse_payload_v2(v2_payload)
        @test parsed2.dispatch == :animal
        fit2 = fit_payload_v2(v2_payload)
        @test fit2.variance_components.sigma_a2 ≈ fit_direct.variance_components.sigma_a2 atol = 1e-10
        @test fit2.variance_components.sigma_e2 ≈ fit_direct.variance_components.sigma_e2 atol = 1e-10
    end

    # -----------------------------------------------------------------------
    # (b) Two independent blocks [pedigree, iid] → fit_two_effect_reml
    # -----------------------------------------------------------------------
    @testset "(b) two independent blocks (pedigree + iid)" begin
        Z_group = [1.0 0; 1 0; 0 1; 0 1; 1 0; 0 1; 1 0; 0 1]   # 2 common-env groups
        payload_two = Dict(
            "payload_version" => 2,
            "y" => y_obs,
            "X" => X_int,
            "random_effects" => [
                Dict(
                    "name"          => "animal",
                    "type"          => "pedigree",
                    "Z"             => Z_animal,
                    "relmat_status" => "build_in_julia",
                    "pedigree"      => pedigree_rows,
                    "ids"           => ped_ids,
                ),
                Dict(
                    "name"          => "litter",
                    "type"          => "iid",
                    "Z"             => Z_group,
                    "relmat_status" => "identity",
                    "ids"           => [1, 2],
                ),
            ],
        )

        parsed = parse_payload_v2(payload_two)
        @test parsed.dispatch == :two_effect

        fit_v2 = fit_payload_v2(payload_two)
        # Direct fit_two_effect_reml call for parity
        fit_ref = fit_two_effect_reml(y_obs, X_int, Z_animal, Matrix(Ainv_direct),
                                      Z_group, Matrix(I, 2, 2))
        @test fit_v2.variance_components.sigma1 ≈ fit_ref.variance_components.sigma1 atol = 1e-10
        @test fit_v2.variance_components.sigma2 ≈ fit_ref.variance_components.sigma2 atol = 1e-10
        @test fit_v2.variance_components.sigma_e2 ≈ fit_ref.variance_components.sigma_e2 atol = 1e-10

        # result_payload_v2 block-structured shape
        res = result_payload_v2(fit_v2, parsed)
        @test hasproperty(res.variance_components, :residual)
        @test hasproperty(res.variance_components, :blocks)
        @test length(res.variance_components.blocks) == 2
        @test res.variance_components.blocks[1].name == "animal"
        @test res.variance_components.blocks[2].name == "litter"
        @test length(res.random_effects) == 2
    end

    # -----------------------------------------------------------------------
    # (c) Three independent blocks → fit_multi_effect_reml
    # -----------------------------------------------------------------------
    @testset "(c) three independent blocks → fit_multi_effect_reml" begin
        Z_g1 = [1.0 0; 1 0; 0 1; 0 1; 1 0; 0 1; 1 0; 0 1]
        Z_g2 = [1.0 0; 0 1; 1 0; 0 1; 1 0; 0 1; 0 1; 1 0]
        payload_three = Dict(
            "payload_version" => 2,
            "y" => y_obs,
            "X" => X_int,
            "random_effects" => [
                Dict("name" => "animal", "type" => "pedigree",
                     "Z" => Z_animal, "relmat_status" => "build_in_julia",
                     "pedigree" => pedigree_rows, "ids" => ped_ids),
                Dict("name" => "litter",  "type" => "iid",
                     "Z" => Z_g1, "relmat_status" => "identity", "ids" => [1, 2]),
                Dict("name" => "pen",     "type" => "iid",
                     "Z" => Z_g2, "relmat_status" => "identity", "ids" => [1, 2]),
            ],
        )

        parsed = parse_payload_v2(payload_three)
        @test parsed.dispatch == :multi_effect

        fit_v2 = fit_payload_v2(payload_three)
        # Direct fit_multi_effect_reml call for parity
        I2 = Matrix(I, 2, 2)
        fit_ref = fit_multi_effect_reml(y_obs, X_int,
                                        [(Z_animal, Matrix(Ainv_direct)),
                                         (Z_g1, I2),
                                         (Z_g2, I2)])
        @test fit_v2.variance_components.sigmas ≈ fit_ref.variance_components.sigmas atol = 1e-10
        @test fit_v2.variance_components.sigma_e2 ≈ fit_ref.variance_components.sigma_e2 atol = 1e-10

        # result_payload_v2 block list has 3 entries
        res = result_payload_v2(fit_v2, parsed)
        @test length(res.variance_components.blocks) == 3
        @test res.variance_components.blocks[1].name == "animal"
        @test res.variance_components.blocks[2].name == "litter"
        @test res.variance_components.blocks[3].name == "pen"

        # V8.6: scale_method = :auto routes through fit_multi_effect(:auto) and stays
        # bridge-compatible (result_payload_v2 marshals its result — the matrix-free result now
        # carries loglik + boundary via V8.1). Default :dense is byte-identical (tested above).
        # This 8-record fixture is under-identified, so :auto (sparse AI-REML) and :dense
        # (NelderMead) may land on different boundary optima — the dense-vs-auto agreement at
        # proper scale is validated in the R live-bridge test (hsquared test-formula-animal).
        fit_auto = fit_payload_v2(payload_three; scale_method = :auto)
        @test length(fit_auto.variance_components.sigmas) == 3
        @test hasproperty(fit_auto, :loglik) && hasproperty(fit_auto, :boundary)
        res_auto = result_payload_v2(fit_auto, parsed)
        @test length(res_auto.variance_components.blocks) == 3
        @test_throws ArgumentError fit_payload_v2(payload_three; scale_method = :bogus)
    end

    # -----------------------------------------------------------------------
    # (d) correlated block → fit_direct_maternal_reml (frozen slot)
    # -----------------------------------------------------------------------
    @testset "(d) correlated block → fit_direct_maternal_reml" begin
        Zd = Z_animal  # direct: record → animal
        # Zm: record → dam (animals 1,2 are founders, 3,4 are offspring of 1/2)
        Zm = zeros(8, 4)
        for (rec, dm) in enumerate([1, 2, 1, 2, 1, 2, 1, 2]); Zm[rec, dm] = 1.0; end

        payload_dm = Dict(
            "payload_version" => 2,
            "y" => y_obs,
            "X" => X_int,
            "random_effects" => [
                Dict(
                    "name"               => "animal",
                    "type"               => "correlated",
                    "Z"                  => Zd,
                    "relmat_status"      => "build_in_julia",
                    "pedigree"           => pedigree_rows,
                    "ids"                => ped_ids,
                    "partner_incidence"  => Zm,
                    "partner_name"       => "maternal",
                ),
            ],
        )

        parsed = parse_payload_v2(payload_dm)
        @test parsed.dispatch == :direct_maternal
        @test parsed.blocks[1].type == "correlated"

        fit_v2 = fit_payload_v2(payload_dm)
        # Direct fit_direct_maternal_reml call for parity
        fit_ref = fit_direct_maternal_reml(y_obs, X_int, Zd, Zm, Matrix(Ainv_direct))
        @test fit_v2.variance_components.sigma_ad ≈ fit_ref.variance_components.sigma_ad atol = 1e-8
        @test fit_v2.variance_components.sigma_am ≈ fit_ref.variance_components.sigma_am atol = 1e-8
        @test fit_v2.variance_components.sigma_e2 ≈ fit_ref.variance_components.sigma_e2 atol = 1e-8

        # result_payload_v2 correlated shape
        res = result_payload_v2(fit_v2, parsed)
        vb = res.variance_components.blocks
        @test length(vb) == 1
        @test vb[1].type == "correlated"
        @test hasproperty(vb[1], :direct_variance)
        @test hasproperty(vb[1], :partner_variance)
        @test hasproperty(vb[1], :covariance)
        @test length(res.random_effects) == 1
        @test res.random_effects[1].name == "maternal"
        @test res.random_effects[1].ids == fit_v2.direct_effects.ids
        @test res.random_effects[1].direct ≈ fit_v2.direct_effects.values
        @test res.random_effects[1].partner ≈ fit_v2.maternal_effects.values
        @test !hasproperty(res.random_effects[1], :values)
    end

    # -----------------------------------------------------------------------
    # (e) Malformed block errors
    # -----------------------------------------------------------------------
    @testset "(e) malformed block errors" begin
        # Unknown block type
        @test_throws ArgumentError parse_payload_v2(Dict(
            "payload_version" => 2,
            "y" => y_obs, "X" => X_int,
            "random_effects" => [Dict("name" => "x", "type" => "unknown",
                                      "Z" => Z_animal, "relmat_status" => "identity")],
        ))

        # Missing Z incidence matrix
        @test_throws ArgumentError parse_payload_v2(Dict(
            "payload_version" => 2,
            "y" => y_obs, "X" => X_int,
            "random_effects" => [Dict("name" => "a", "type" => "iid",
                                      "relmat_status" => "identity")],
        ))

        # Missing required block envelope key: do not silently default ids.
        @test_throws ArgumentError parse_payload_v2(Dict(
            "payload_version" => 2,
            "y" => y_obs, "X" => X_int,
            "random_effects" => [Dict("name" => "a", "type" => "iid",
                                      "Z" => Z_animal,
                                      "relmat_status" => "identity")],
        ))

        # Dimension mismatch: Z has wrong number of rows
        Z_bad = zeros(5, 4)   # 5 rows vs 8 obs
        @test_throws ArgumentError parse_payload_v2(Dict(
            "payload_version" => 2,
            "y" => y_obs, "X" => X_int,
            "random_effects" => [Dict("name" => "a", "type" => "iid",
                                      "Z" => Z_bad, "relmat_status" => "identity")],
        ))

        # Dimension mismatch: Z cols != relmat_inverse dim (supplied)
        Ainv_wrong = Matrix(I, 3, 3)   # 3×3 but Z has 4 columns
        @test_throws ArgumentError parse_payload_v2(Dict(
            "payload_version" => 2,
            "y" => y_obs, "X" => X_int,
            "random_effects" => [Dict("name" => "a", "type" => "pedigree",
                                      "Z" => Z_animal, "relmat_status" => "supplied",
                                      "relmat_inverse" => Ainv_wrong)],
        ))

        # correlated block missing partner_incidence
        @test_throws ArgumentError parse_payload_v2(Dict(
            "payload_version" => 2,
            "y" => y_obs, "X" => X_int,
            "random_effects" => [Dict(
                "name" => "animal", "type" => "correlated",
                "Z" => Z_animal, "relmat_status" => "build_in_julia",
                "pedigree" => pedigree_rows,
            )],
        ))

        # Duplicate block names
        @test_throws ArgumentError parse_payload_v2(Dict(
            "payload_version" => 2,
            "y" => y_obs, "X" => X_int,
            "random_effects" => [
                Dict("name" => "animal", "type" => "iid",
                     "Z" => Z_animal, "relmat_status" => "identity"),
                Dict("name" => "animal", "type" => "iid",
                     "Z" => Z_animal, "relmat_status" => "identity"),
            ],
        ))

        # Multiple correlated blocks: not supported
        Zm2 = zeros(8, 4); for (r, d) in enumerate([1,2,1,2,1,2,1,2]); Zm2[r,d] = 1.0; end
        @test_throws ArgumentError parse_payload_v2(Dict(
            "payload_version" => 2,
            "y" => y_obs, "X" => X_int,
            "random_effects" => [
                Dict("name" => "a1", "type" => "correlated", "Z" => Z_animal,
                     "relmat_status" => "build_in_julia", "pedigree" => pedigree_rows,
                     "partner_incidence" => Zm2),
                Dict("name" => "a2", "type" => "correlated", "Z" => Z_animal,
                     "relmat_status" => "build_in_julia", "pedigree" => pedigree_rows,
                     "partner_incidence" => Zm2),
            ],
        ))

        # A single coefcov block parses, but its fit route is not wired. Keep
        # the error accurate for this one-block case as well as multi-blocks.
        coefcov_payload = Dict(
            "payload_version" => 2,
            "y" => y_obs,
            "X" => X_int,
            "random_effects" => [Dict(
                "name" => "slope",
                "type" => "coefcov",
                "Z" => Z_animal,
                "relmat_status" => "identity",
                "ids" => ped_ids,
                "basis" => "raw",
                "order" => 2,
                "Phi" => hcat(ones(length(y_obs)), collect(1.0:length(y_obs))),
                "covariate" => "time",
                "cov_structure" => "unstructured",
            )],
        )
        parsed_coefcov = parse_payload_v2(coefcov_payload)
        @test parsed_coefcov.dispatch == :coefcov
        coefcov_error = try
            fit_payload_v2(coefcov_payload)
            nothing
        catch err
            err
        end
        @test coefcov_error isa Phase0NotImplementedError
        coefcov_message = sprint(showerror, coefcov_error)
        @test occursin("no coefcov payload fitting route is currently wired", coefcov_message)
        @test !occursin("multi-block", coefcov_message)
        coefcov_doc = string(Base.Docs.doc(fit_payload_v2))
        @test occursin("no coefcov payload fitting route is currently wired", coefcov_doc)
    end
end

# Frozen coefficient-covariance payload field validation; no fitting route.
include(joinpath(@__DIR__, "test_coefcov_fields.jl"))

# 0.8 S3 FA uniqueness-interior bound + Ledermann covered-flip refuse (not a flip).
include(joinpath(@__DIR__, "test_fa_uniqueness_interior.jl"))

# #331 — covariance_structure_lrt / _mv_nparams FA/low-rank rotational-indeterminacy df fix.
include(joinpath(@__DIR__, "test_331_structured_lrt_df.jl"))

# P0.5 cross-lane payload-v2 round-trip parity (fixtures emitted by R, read by Julia).
include(joinpath(@__DIR__, "test_payload_v2_parity.jl"))

# #436: payload-v2 arms must error when they ignore fit kwargs.
include(joinpath(@__DIR__, "test_payload_v2_ignored_kwargs.jl"))

# hsquared#212 (engine half): initial/iterations threading through payload-v2
# multi_effect/direct_maternal dispatch and single-step/metafounder-single-step fitters.
include(joinpath(@__DIR__, "test_212_engine_controls.jl"))

# #343 (follow-on to hsquared#212 / #337): initial/iterations threading through
# payload-v2 multi_effect dispatch on the opt-in scale_method = :auto route.
include(joinpath(@__DIR__, "test_343_auto_forwarding.jl"))

# A3 ratified non-Gaussian three-field transport contract (private Julia envelope).
include(joinpath(@__DIR__, "a3_three_field.jl"))

# A4-1 scalar Binomial-logit observation scale and varying-trial sentinel.
include(joinpath(@__DIR__, "a4_binomial_observation_scale.jl"))

# #327 NonGaussianFit.boundary honesty flag + three-field payload refusal.
include(joinpath(@__DIR__, "test_327_boundary_flag.jl"))

# Pure-logic kernel for the post-hoc, no-fit repeatability ratio-bias decomposition.
include(joinpath(@__DIR__, "..", "sim", "repeatability_ratio_bias_analysis.jl"))
@testset "Repeatability ratio-bias decomposition kernel" begin
    @test_nowarn RepeatabilityRatioBiasAnalysis._self_test()
end

# max_dense_cells kwarg on the dense-validation fitters (engine half of
# hsquared#214, #217): generalized guard + fit_repeatability_reml now guarded.
include("test_214_217_dense_cells.jl")
include("test_352_multi_effect_se.jl")
include("test_issue_352_pe_recovery.jl")
include("test_multivariate_repeatability.jl")
include("test_multivariate_fa_multistart.jl")
include("test_fa_weak_direction.jl")
include("test_fa_ordinary_start_driver.jl")
include("test_365_loglik_convention.jl")
include("test_post_fit_uncertainty_reuse.jl")
include("test_issue_432_bootstrap_interval.jl")
include("test_issue_422_ridge_se_refused.jl")
include("test_issue_433_plot_interval_errors.jl")
include("test_issue_434_repeatability_interval.jl")
include("test_issue_425_fd_step_scale.jl")
include("test_proposal_cov_fd_step.jl")
include("test_issue_428_heritability_profile_clamping.jl")
include("test_issue_437_nonconverged_uncertainty.jl")
include("test_issue_415_two_effect_sparse_route.jl")
include("test_issue_415_dense_covariance_hoist.jl")
include("test_issue_438_marker_scan_sigma_e2.jl")
include("test_issue_427_mc_reml_status.jl")
include("test_api_docstrings.jl")
include("test_aireml_workspace_reuse.jl")

# #334: docs/make.jl must not dirty docs/src/validation-status.md on a
# no-content-change rebuild (regeneration must be idempotent, no timestamp).
include(joinpath(@__DIR__, "test_334_status_page_idempotent.jl"))

# #350: sparse (Takahashi selected-inverse) defaults for prediction_error_variance
# and the reliability denominator; result_payload / breeding_values_plot_data budget.
include(joinpath(@__DIR__, "test_selinv_defaults_350.jl"))

# 1 + F: the reliability denominator from the inbreeding coefficients pedigree_inverse
# already computes, carried on the spec (Szymek Drobniak, #350 follow-up).
include(joinpath(@__DIR__, "test_relationship_diag_1pF.jl"))

include(joinpath(@__DIR__, "genetic_gllvm_trait_effects.jl"))

include(joinpath(@__DIR__, "fa_independent_dense_reml.jl"))
include(joinpath(@__DIR__, "test_auto_fa_rank.jl"))
include(joinpath(@__DIR__, "arc1_exact_objectives.jl"))
include(joinpath(@__DIR__, "arc1_optimizer_contracts.jl"))
include(joinpath(@__DIR__, "arc1_fa_v2_contracts.jl"))
include(joinpath(@__DIR__, "arc1_fa_factors.jl"))
include(joinpath(@__DIR__, "arc1_profiles.jl"))
include(joinpath(@__DIR__, "arc1_bootstrap.jl"))
include(joinpath(@__DIR__, "arc1_interfaces.jl"))
include(joinpath(@__DIR__, "arc1_fixes_iface.jl"))
include(joinpath(@__DIR__, "arc1_fixes_boot.jl"))
include(joinpath(@__DIR__, "arc1_fixes_fa.jl"))
include(joinpath(@__DIR__, "arc1_fixes_prof.jl"))
include(joinpath(@__DIR__, "arc1_fixes_ratio.jl"))
include(joinpath(@__DIR__, "bootstrap_convergence_contract.jl"))
include(joinpath(@__DIR__, "wave1_numerical_contracts.jl"))
include(joinpath(@__DIR__, "wave1_stationarity_contracts.jl"))
include(joinpath(@__DIR__, "wave1_boundary_score_contracts.jl"))
include(joinpath(@__DIR__, "test_issue_441_keffect_boundary_cap.jl"))
include(joinpath(@__DIR__, "wave1_simd_fit_parity.jl"))
include(joinpath(@__DIR__, "wave1_workspace_pattern_contracts.jl"))
include(joinpath(@__DIR__, "wave2_nongaussian_contracts.jl"))
include(joinpath(@__DIR__, "test_sweep_dense_and_newton.jl"))
# #439: fit_laplace_reml must error when a family does not use a supplied control.
include(joinpath(@__DIR__, "test_laplace_reml_unused_controls.jl"))
# #435: fit_multi_effect must error when the :exact route is given a dropped keyword.
include(joinpath(@__DIR__, "test_fit_multi_effect_exact_unused_keywords.jl"))
include(joinpath(@__DIR__, "wave2_precision_contracts.jl"))
include(joinpath(@__DIR__, "wave3_payload_pedigree_order.jl"))
include(joinpath(@__DIR__, "wave4_covariance_contracts.jl"))
include(joinpath(@__DIR__, "wave4_planned_term_wording.jl"))
include(joinpath(@__DIR__, "test_data_empty_marker_status.jl"))
include(joinpath(@__DIR__, "test_data_dict_id_lengths.jl"))
include(joinpath(@__DIR__, "test_sparse_reml_finite_variances.jl"))
include(joinpath(@__DIR__, "test_evolvability_stability.jl"))
include(joinpath(@__DIR__, "test_fit_snp_blup_reml_options.jl"))
include(joinpath(@__DIR__, "test_pedigree_constructor_contract.jl"))
include(joinpath(@__DIR__, "test_sparse_aireml_input_contracts.jl"))

# Exact-current E1 repairs: keep standalone test scopes independent.
module E1GLLVMInputGuards
    include(joinpath(@__DIR__, "gllvm_input_guard_regression.jl"))
end

module E1GLLVMDescriptorRecord
    include(joinpath(@__DIR__, "gllvm_descriptor_record_regression.jl"))
end

module E1RRDescriptors
    include(joinpath(@__DIR__, "rr_descriptor_scale_regression.jl"))
end

module E1DataDictMissingCount
    include(joinpath(@__DIR__, "data_dict_missing_count_regression.jl"))
end

module E1FlatIntegralEndpoints
    include(joinpath(@__DIR__, "flat_integral_endpoint_regression.jl"))
end

module E1NonGaussianFiniteIngress
    include(joinpath(@__DIR__, "nongaussian_finite_ingress_regression.jl"))
end


module E1NonGaussianH2Descriptors
    include(joinpath(@__DIR__, "nongaussian_h2_descriptor_regression.jl"))
end

module E1GenomicContracts
    include(joinpath(@__DIR__, "test_genomic_summary_contracts.jl"))
    include(joinpath(@__DIR__, "test_genomic_doc_bindings.jl"))
    include(joinpath(@__DIR__, "test_genomic_variance_boundary.jl"))
end

module E1Issue420SpectralGreml
    include(joinpath(@__DIR__, "test_issue_420_spectral_greml.jl"))
end

module E1MultivariateContracts
    include(joinpath(@__DIR__, "multivariate_contract_regression.jl"))
end

module E1LikelihoodInput
    include(joinpath(@__DIR__, "likelihood_input_guard_regression.jl"))
end

module E1LikelihoodUncertainty
    include(joinpath(@__DIR__, "likelihood_uncertainty_contract_regression.jl"))
end

module E1LikelihoodProfilePEV
    include(joinpath(@__DIR__, "likelihood_profile_pev_contracts.jl"))
    include(joinpath(@__DIR__, "likelihood_profile_pev_analytic_controls.jl"))
end

module E1IterativeFinite
    include(joinpath(@__DIR__, "iterative_finite_contracts.jl"))
    include(joinpath(@__DIR__, "iterative_summary_controls.jl"))
end

module E1PedigreeResidual
    include(joinpath(@__DIR__, "pedigree_residual_contracts.jl"))
end

module E1SelinvTraceFinite
    using HSquared
    include(joinpath(@__DIR__, "selinv_trace_finite_regression.jl"))
end

module E1EvolvabilityFinite
    using HSquared
    include(joinpath(@__DIR__, "evolvability_finite_output_regression.jl"))
end

include("test_issue_410_mv_se_hoist.jl")

# Preserve original specification identity while computing validated buffers.
include("likelihood_original_spec_regression.jl")

# Preserve original specification identity while computing validated buffers.
include("likelihood_helper_identity_regression.jl")

# Hosted rounding regression, isolated from existing fixture namespaces.
module HostedGenomicEndpointRoundoff
include("wave4_genomic_endpoint_roundoff.jl")
include("test_genomic_construction_fingerprint.jl")
end

# Hosted true-residual regression, isolated from existing fixture namespaces.
module HostedPCGTrueResidual
include("pcg_true_residual_regression.jl")
end
include(joinpath(@__DIR__, "test_issue_345_payload_boundary_converged.jl"))

# qtl_table marker_spec / HSData / total_variance / trait paths, isolated namespace.
include("test_qtl_table_marker_paths.jl")
include("test_hsdata_idmap_specs_status_rows.jl")

include("test_issue_409_profile_interval_hoist.jl")
include("test_issue_409_profile_h2_closed_form.jl")
include("test_issue_340_lowrank_rotation.jl")
include("test_issue_408_plot_data_single_information.jl")
include("test_issue_408_variance_component_uncertainty.jl")
# Thin-coverage pins: g_max (repeated eigenvalue), legendre_design, diagonal_covariance.
include("test_builders_gmax_legendre.jl")
include("test_metafounder_animal_model_guards.jl")
include("test_status_row_types.jl")
include("test_genetic_gllvm_mme_options.jl")
include(joinpath(@__DIR__, "test_fit_metafounder_single_step_kwargs.jl"))
include(joinpath(@__DIR__, "test_issue_50_genetic_gllvm_export_payload.jl"))
include("test_issue_411_interval_from_fit.jl")
include("test_issue_266_skip_pev_reliability.jl")
include("test_issue_411_409_no_redensify_no_rebuild.jl")
include("test_se_information_switch.jl")
include("test_issue_503_information_kwarg.jl")
include("test_issue_504_ai_reml_start_independent_converged.jl")
include("test_w39_issue_523_pedigree_h2_intervals.jl")
include("test_calibrated_confset.jl")

# HJ1 — src/ tail coverage (tests only).
include("test_coverage_validation_status.jl")
include("test_coverage_likelihood_helpers.jl")
include("test_coverage_bridge_payload_tail.jl")
include("test_coverage_data_show.jl")
include("test_coverage_nongaussian_tail.jl")
include("test_coverage_multivariate_gamma.jl")
include("test_coverage_iterative_mc_helpers.jl")
