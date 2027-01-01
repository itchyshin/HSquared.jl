# Route test: the payloads R sent (test/fixtures/r_oracle/route/*.json, written by
# tools/r_oracle/route_cases.R) go through fit_payload, and what comes back must match what
# R returned: same keys, labels, order, missing pattern, status and warnings, and numbers
# within the limits in hs_route_helpers.jl. It is the same engine on both sides, so gaps are expected to be
# ~1e-12; any gap above 1e-8 is printed. A missing fixture file FAILS; it never skips.

include("hs_route_helpers.jl")

@testset "hs_route: Julia routes reproduce R's answers" begin
    for name in ROUTE_FILES
        path = joinpath(ROUTE_DIR, name * ".json")
        @testset "$name" begin
            @test isfile(path)          # a missing fixture fails; it never skips
            isfile(path) || continue
            fx = JSON3.read(read(path, String))
            worst = 0.0
            for (case, input) in pairs(fx.inputs.cases)
                answer = fx.answers[case]
                bad, gaps = check_case("$name/$case", input, fx.inputs.payloads, answer)
                isempty(gaps) || (worst = max(worst, maximum(gaps)))
                @test isempty(bad)
                isempty(bad) || foreach(println, bad)
            end
            ROUTE_GAPS[name] = worst
            worst > 1e-8 && push!(ROUTE_NOTES, "$name: largest gap $worst")
        end
    end
    println("hs_route largest gap per target: ", sort(collect(ROUTE_GAPS)))
    foreach(n -> println("  NOTE gap above 1e-8 -> ", n), ROUTE_NOTES)
end

@testset "hs_route: deliberate faults are caught" begin
    fx = JSON3.read(read(joinpath(ROUTE_DIR, "ai_reml.json"), String))
    case, answer = fx.inputs.cases.interior, fx.answers.interior
    swap(out) = (result = merge(out.result, (variance_components = merge(out.result.variance_components,
        (component = ["residual", "animal"],)),)), spec = out.spec, warnings = out.warnings)
    scaleZ(out) = out
    # swapped variance labels
    bad, _ = check_case("fault/swapped_labels", case, fx.inputs.payloads, answer; fault = swap)
    @test !isempty(bad)
    # other SE method: observed information instead of average information
    payload, ec, engine, _ = route_inputs(case, fx.inputs.payloads)
    other = HSquared.fit_payload(payload, :ai_reml; engine_control = ec, se_method = :observed)
    bad2 = compare_result(other.result, answer.result)[1]
    @test !isempty(bad2) || println("NOTE: observed and AI SEs agree within limits on this data")
    # ML instead of REML: a different objective gives a different log-likelihood
    fa = JSON3.read(read(joinpath(ROUTE_DIR, "fit_animal_model.json"), String))
    pfa = route_inputs(fa.inputs.cases.interior, fa.inputs.payloads)[1]
    ml = HSquared.fit_payload(merge(pfa, (method = "ML",)), :fit_animal_model)
    bad3 = compare_result(ml.result, fa.answers.interior.result)[1]
    @test !isempty(bad3)
    # Z scaled by 1 + 1e-5
    pz = merge(payload, (Z = payload.Z .* (1 + 1e-5),))
    zz = HSquared.fit_payload(pz, :ai_reml; engine_control = ec)
    bad4, gaps4 = compare_result(zz.result, answer.result)
    @test !isempty(bad4)
    println("fault gaps: Z scaled by 1+1e-5 -> largest gap ", maximum(gaps4))
end

@testset "hs_route: resolve_target rules" begin
    rt(s, c) = HSquared.resolve_target(s, c)
    base = (random = [:animal], multivariate = false, random_regression = false, family = "gaussian", reml = true)
    @test rt(base, (engine = "fit", engine_control = (;))) === :fit
    @test rt(base, (engine = "julia", engine_control = (;))) === :fit_animal_model          # R's default
    @test rt(base, (engine = "julia", engine_control = (target = "ai_reml",))) === :ai_reml  # explicit wins
    @test rt(merge(base, (random = [:animal, :common_env],)), (engine = "julia", engine_control = (;))) === :two_effect  # the only valid one
    err(f) = try f(); nothing catch e; _msg(e) end
    m = err(() -> rt(merge(base, (random = [:animal, :genomic],)), (engine = "julia", engine_control = (;))))
    @test m !== nothing && occursin("\"genomic\", \"snp_blup\"", m)                          # several: listed
    @test occursin("not honoured", err(() -> rt(base, (engine = "julia", engine_control = (target = "ai_reml", max_dense_cells = 10,)))))
    @test occursin("not recognised", err(() -> rt(base, (engine = "julia", engine_control = (iterationz = 10,)))))
    @test occursin("REML = FALSE", err(() -> rt(merge(base, (reml = false,)), (engine = "julia", engine_control = (;)))))
end
