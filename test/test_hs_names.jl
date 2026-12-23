# The R names Julia now has: the formula-term markers, model_spec() and autoplot().
# R's own code (R/animal.R, R/qg-effects.R, R/model-spec-inspect.R, R/autoplot.R) is the authority.
# Drawing needs Makie, which is not a test dependency; autoplot_data() holds what is drawn.
using Test, HSquared, Logging, Random, LinearAlgebra
using HSquared: HSquaredError, HSGwas, HSMatrix, HSModelSpec

hn_quiet(f) = with_logger(f, NullLogger())
hn_error(f) = try (hn_quiet(f); nothing) catch e; e end
hn_text(e) = e === nothing ? "" : sprint(showerror, e)

# A small pedigree and its phenotypes, built once.
hn_n, hn_founders = 100, 20
hn_ids = string.("a", 1:hn_n)
hn_rng = MersenneTwister(20261222)
hn_ped = (id = hn_ids,
    sire = Union{Missing,String}[i <= hn_founders ? missing : hn_ids[rand(hn_rng, 1:10)] for i in 1:hn_n],
    dam = Union{Missing,String}[i <= hn_founders ? missing : hn_ids[rand(hn_rng, 11:20)] for i in 1:hn_n])
# true breeding values through the pedigree (founders N(0, 1); offspring half the parents plus Mendelian noise)
hn_u1 = randn(hn_rng, hn_n)
for i in (hn_founders + 1):hn_n
    hn_u1[i] = 0.5 * (hn_u1[findfirst(==(hn_ped.sire[i]), hn_ids)] + hn_u1[findfirst(==(hn_ped.dam[i]), hn_ids)]) +
        sqrt(0.5) * randn(hn_rng)
end
hn_dat = (id = hn_ids, sex = repeat(["f", "m"], hn_n ÷ 2),
    y = 10 .+ hn_u1 .+ 1.2 .* randn(hn_rng, hn_n),
    t1 = hn_u1 .+ 1.2 .* randn(hn_rng, hn_n), t2 = 0.5 .* hn_u1 .+ 1.5 .* randn(hn_rng, hn_n))
hn_rr_ids = repeat(hn_ids, inner = 4)
hn_age = repeat([1.0, 3.0, 5.0, 7.0], hn_n)
hn_slope = randn(hn_rng, hn_n)
hn_rr_dat = (id = hn_rr_ids, age = hn_age,
    y = 10 .+ 0.3 .* hn_age .+ repeat(hn_u1, inner = 4) .+ repeat(hn_slope, inner = 4) .* (hn_age .- 4) ./ 3 .+
        0.5 .* randn(hn_rng, 4 * hn_n))
hn_F = @hs(y ~ sex + animal(1 | id, pedigree = hn_ped))

@testset "the six formula markers are exported and refuse a bare call" begin
    for (name, fn) in ((:animal, animal), (:group, group), (:rr, rr), (:metafounder, metafounder),
                       (:unknown_parent_group, unknown_parent_group), (:inbreeding, inbreeding))
        @test name in names(HSquared)
        err = hn_error(() -> fn(1 | 2; pedigree = nothing))
        @test err isa ArgumentError
        msg = hn_text(err)
        @test occursin("`$(name)()`", msg)
        if name in (:animal, :rr, :metafounder)
            @test occursin("not a function to call on its own", msg)
        else
            @test occursin("reserved formula term", msg)
            @test occursin("formula-term route is not implemented", msg)
        end
    end
    # the pointers are to code that runs
    @test occursin("target = \"random_regression\"", hn_text(hn_error(() -> rr())))
    @test occursin("target = \"metafounder\"", hn_text(hn_error(() -> metafounder())))
    @test occursin("(1 | group)", hn_text(hn_error(() -> group())))
    @test occursin("(1 | group)", hn_text(hn_error(() -> unknown_parent_group())))
end

@testset "the markers agree with the formula parser and formula_status()" begin
    # animal and rr work in a formula; group, unknown_parent_group and inbreeding are refused
    @test model_spec(hn_F, hn_dat) isa HSModelSpec
    refused = (group = @hs(y ~ sex + animal(1 | id, pedigree = hn_ped) + group(1 | id)),
        unknown_parent_group = @hs(y ~ sex + animal(1 | id, pedigree = hn_ped) + unknown_parent_group(1 | id)),
        inbreeding = @hs(y ~ sex + animal(1 | id, pedigree = hn_ped) + inbreeding(1 | id)))
    for term in keys(refused)
        e = hn_error(() -> model_spec(refused[term], hn_dat))
        @test e isa HSquaredError && e.class === :hsquared_unsupported_syntax
        @test occursin("`$(term)()` is planned, not implemented", e.message)
        @test term in planned_model_terms()
        @test term in planned_quantgen_terms()
    end
    # rr works inside an animal term
    @test model_spec(@hs(y ~ animal(rr(age, order = 2) | id, pedigree = hn_ped)), hn_rr_dat) isa HSModelSpec
    for term in (:animal, :rr, :metafounder)
        @test !(term in planned_model_terms())
    end
    # the status table is unchanged: it lists what the engine does, not R's whole inventory
    grammar = formula_status()
    @test length(grammar) == 20
    @test all(row.fitting_status == "not available" for row in grammar if row.syntax_status in ("reserved", "planned"))
    for term in (:group, :unknown_parent_group, :inbreeding)
        @test !any(startswith(row.term, string(term, "(")) for row in grammar)
    end
    # a name that works in a formula is not called "reserved"
    @test :animal in HSquared.FITTED_FORMULA_TERMS
    @test !(:rr in HSquared.FITTED_FORMULA_TERMS) && !(:metafounder in HSquared.FITTED_FORMULA_TERMS)
end

@testset "no new name shadows Base, and precision stays unexported" begin
    for name in (:animal, :group, :rr, :metafounder, :unknown_parent_group, :inbreeding, :model_spec, :autoplot)
        @test !isdefined(Base, name)
    end
    @test !(:precision in names(HSquared))
    @test HSquared.precision isa Function && HSquared.precision !== Base.precision
    e = hn_error(() -> HSquared.precision(1 | 2))
    @test e isa ArgumentError && occursin("`precision()` is a formula term", hn_text(e))
    @test Base.precision(Float64) == 53     # Base.precision is untouched
end

@testset "model_spec() checks as R does and returns what engine = \"validate\" returns" begin
    spec = model_spec(hn_F, hn_dat)
    same = hsquared(hn_F, hn_dat; control = hs_control(engine = "validate"))
    @test spec isa HSModelSpec && typeof(spec) == typeof(same)
    @test spec.fixed.colnames == same.fixed.colnames && spec.response.name == same.response.name
    @test spec.method == "REML" && spec.family == (family = "gaussian", link = "identity")
    @test model_spec(hn_F, hn_dat; REML = false).method == "ML"
    @test model_spec(hn_F, hn_dat; family = :gaussian) isa HSModelSpec

    # R: `formula` is required; `data` is required
    @test hn_error(() -> model_spec()).message == "`formula` is required."
    @test hn_error(() -> model_spec(hn_F)).message == "`data` is required."
    @test occursin("second argument", hn_error(() -> model_spec(hn_F; data = hn_dat)).message)
    @test occursin("goes inside the formula", hn_error(() -> model_spec(hn_F, hn_dat; pedigree = hn_ped)).message)
    e = hn_error(() -> model_spec(hn_F, hn_dat; extra = 1))
    @test e isa HSquaredError && occursin("`extra`", e.message) && occursin("reserved", e.message)
    @test occursin("@hs(", hn_error(() -> model_spec("y ~ sex", hn_dat)).message)
    # the same grammar checks as hsquared()
    e = hn_error(() -> model_spec(hn_F, hn_dat; family = :poisson))
    @test e isa HSquaredError && occursin("is not fitted on this path", e.message)
    e = hn_error(() -> model_spec(@hs(y ~ sex), hn_dat))
    @test e isa HSquaredError
    # R refuses genomic and single_step in model_spec(), and names the call that fits them
    ginv = HSMatrix(Matrix(1.0I, hn_n, hn_n); rownames = hn_ids, colnames = hn_ids)
    for (term, f) in (("genomic", @hs(y ~ genomic(1 | id, Ginv = ginv))), ("single_step", @hs(y ~ single_step(1 | id, Hinv = ginv))))
        e = hn_error(() -> model_spec(f, hn_dat))
        @test e isa HSquaredError && e.class === :hsquared_unsupported_syntax
        @test occursin("previews the pedigree animal-model grammar only", e.message)
        @test occursin("target = \"$(term)\"", e.message)
        @test !occursin("list(", e.message)           # Julia syntax, not R
    end
end

@testset "model_spec() prints R's content" begin
    spec = model_spec(hn_F, hn_dat)
    out = sprint(show, MIME("text/plain"), spec)
    lines = split(out, '\n')
    @test lines[1] == "<hs_model_spec>"
    @test lines[2] == "  response: y"
    @test lines[3] == "  family: gaussian(identity)"
    @test lines[4] == "  method: REML"
    @test lines[5] == "  observations: $(hn_n); fixed columns: 2; animal IDs: $(hn_n)"
    @test lines[6] == "  animal term: animal(1 | id, pedigree = hn_ped); group: id"
    @test lines[7] == "  random design: sparse Z with $(hn_n) nonzero entries"
    @test lines[8] == "  Ainv: build_in_julia"
    @test lines[9] == "  fitting: not run by `model_spec()`"
    @test length(lines) == 9
    @test sprint(show, spec) == "HSModelSpec(y ~ sex; random: animal)"     # the one-line form is unchanged
end

# ---- autoplot_data -------------------------------------------------------------------------------

hn_fit = hn_quiet(() -> hsquared(hn_F, hn_dat))
hn_mv = hn_quiet(() -> hsquared(@hs(cbind(t1, t2) ~ sex + animal(1 | id, pedigree = hn_ped)), hn_dat))
hn_rr = hn_quiet(() -> hsquared(@hs(y ~ animal(rr(age, order = 2) | id, pedigree = hn_ped)), hn_rr_dat;
    control = hs_control(engine_control = (target = "random_regression",))))

hn_shape = (:type, :data, :title, :subtitle, :xlabel, :ylabel, :meta)

@testset "autoplot_data: types, matching and the refusal for a wrong type" begin
    d = autoplot_data(hn_fit)
    @test d.type == "variance" && all(k -> haskey(d, k), hn_shape)
    @test autoplot_data(hn_fit; type = "v").type == "variance"          # a unique start, as match.arg
    @test autoplot_data(hn_fit; type = :breeding_values).type == "breeding_values"
    @test autoplot_data(hn_fit, "breeding_values").type == "breeding_values"     # R: autoplot(fit, "breeding_values")
    e = hn_error(() -> autoplot_data(hn_fit; type = "bogus"))
    @test e isa HSquaredError && occursin("'arg' should be one of", e.message) && occursin("\u201crr_surface\u201d", e.message)
    @test occursin("'arg' should be one of", hn_error(() -> autoplot_data(hn_fit; type = "")).message)
    # R refuses a type the fit cannot support, with the extractor's message
    for ty in ("g_matrix", "g_geometry")
        @test hn_error(() -> autoplot_data(hn_fit; type = ty)) isa HSquaredError
    end
    for ty in ("reaction_norm", "rr_eigenfunctions", "rr_surface")
        e = hn_error(() -> autoplot_data(hn_fit; type = ty))
        @test e isa HSquaredError && occursin("random-regression", e.message)
    end
    # a correlation matrix or G with one trait: R's message, with Julia syntax in the hint
    one = deepcopy(hn_mv)
    delete!(one.result.data, :genetic_correlation_plot_data); delete!(one.result.data, :genetic_pca_plot_data)
    one.result[:genetic_correlation] = HSMatrix([1.0;;], ["t1"], ["t1"])
    one.result[:genetic_covariance] = HSMatrix([0.5;;], ["t1"], ["t1"])
    for ty in ("g_matrix", "g_geometry")
        e = hn_error(() -> autoplot_data(one; type = ty))
        @test e isa HSquaredError && occursin("needs a multivariate fit with a genetic", e.message)
        @test occursin("engine_control = (target = \"multivariate\",)", e.message) && !occursin("list(", e.message)
    end
end

@testset "autoplot_data: variance components, from the payload and rebuilt" begin
    d = autoplot_data(hn_fit)
    @test d.title == "Variance components and heritability" && d.xlabel == "estimate"
    @test d.data.term == ["sigma_a2", "sigma_e2", "h2"] && d.data.panel == ["variance components", "variance components", "heritability"]
    @test all(isfinite, d.data.lo) && all(d.data.lo .<= d.data.estimate .<= d.data.hi)
    @test d.subtitle == "experimental +/- 1.96 SE (asymptotic, REML, not coverage-calibrated)"
    @test d.meta == (type = "variance", source = "fit", interval_status = "experimental_asymptotic",
        rotation_status = "not_applicable",
        notes = "variance components + per-trait h^2; SEs asymptotic/REML, not coverage-calibrated")
    # rebuilt from the extractors: 1.96 * SE on the raw scale, and the boundary note for h^2
    rebuilt = deepcopy(hn_fit)
    delete!(rebuilt.result.data, :variance_components_plot_data)
    r = autoplot_data(rebuilt)
    vc = rebuilt.result[:variance_components]
    se = rebuilt.result[:variance_component_se]
    @test r.data.term[1:2] == string.(vc[:component]) && r.data.term[3] == "h\u00b2[" * string(rebuilt.result[:heritability][:term][1]) * "]"
    @test r.data.lo[1:2] ≈ vc[:estimate] .- 1.96 .* se[:se] && r.data.hi[1:2] ≈ vc[:estimate] .+ 1.96 .* se[:se]
    h, hse = only(rebuilt.result[:heritability][:estimate]), rebuilt.result[:heritability_se]
    @test r.data.lo[3] ≈ h - 1.96 * hse && r.data.hi[3] ≈ h + 1.96 * hse
    @test r.subtitle == "experimental +/- 1.96 SE (asymptotic, REML, not coverage-calibrated)" *
        ((h - 1.96 * hse < 0 || h + 1.96 * hse > 1) ? "; h^2 CI crosses the [0,1] boundary" : "")
    # without standard errors: no whiskers and no subtitle, status "none"
    bare = deepcopy(rebuilt)
    delete!(bare.result.data, :variance_component_se); delete!(bare.result.data, :heritability_se)
    b = autoplot_data(bare)
    @test all(isnan, b.data.lo) && all(isnan, b.data.hi) && b.subtitle === nothing && b.meta.interval_status == "none"
    # a fit with no estimates at all
    empty = deepcopy(bare)
    delete!(empty.result.data, :variance_components)
    @test occursin("no variance-component estimates to plot", hn_error(() -> autoplot_data(empty)).message)
end

@testset "autoplot_data: breeding values, bands, warning and ranks" begin
    d = autoplot_data(hn_fit; type = "breeding_values")
    @test d.title == "Estimated breeding values" && d.xlabel == "rank" && d.ylabel == "breeding value"
    @test d.subtitle == "sorted EBVs with +/- 1.96 sqrt(PEV) bands" && d.meta.interval_status == "pev_band"
    @test sort(d.data.rank) == 1:hn_n && length(d.data.id) == hn_n
    @test all(d.data.lo .< d.data.value .< d.data.hi)
    @test d.data.lo ≈ d.data.value .- 1.96 .* sqrt.(d.data.pev)
    @test d.data.rank[argmax(d.data.value)] == hn_n && d.data.rank[argmin(d.data.value)] == 1
    # one non-finite value is dropped, with R's warning
    odd = deepcopy(hn_fit)
    odd.result[:breeding_values_plot_data][:value][3] = NaN
    @test_logs (:warn, "Dropped 1 non-finite breeding value from the plot.") autoplot_data(odd; type = "breeding_values")
    @test length(autoplot_data(odd; type = "breeding_values").data.id) == hn_n - 1
    odd.result[:breeding_values_plot_data][:value][[4, 5]] .= Inf
    @test_logs (:warn, "Dropped 3 non-finite breeding values from the plot.") autoplot_data(odd; type = "breeding_values")
    # rebuilt from the extractors: the same figure
    rebuilt = deepcopy(hn_fit)
    delete!(rebuilt.result.data, :breeding_values_plot_data)
    r = autoplot_data(rebuilt; type = "breeding_values")
    @test r.data.value ≈ d.data.value && r.data.pev ≈ d.data.pev && r.data.rank == d.data.rank
    # no PEV: points only, and the subtitle says so
    nopev = deepcopy(rebuilt)
    delete!(nopev.result.data, :prediction_error_variance)
    n = autoplot_data(nopev; type = "breeding_values")
    @test n.subtitle == "sorted EBVs (no prediction error variances available)" && n.meta.interval_status == "none"
    @test all(isnan, n.data.lo)
end

@testset "autoplot_data: the multivariate figures" begin
    d = autoplot_data(hn_mv; type = "g_matrix")
    @test d.title == "Genetic correlation (G)" && d.traits == ["t1", "t2"]
    @test size(d.matrix) == (2, 2) && d.matrix ≈ d.matrix' && all(diag(d.matrix) .≈ 1)
    @test d.data.row == ["t1", "t2", "t1", "t2"] && d.data.col == ["t1", "t1", "t2", "t2"]   # R's expand.grid order
    @test d.meta.rotation_status == "rotation_invariant" && startswith(d.subtitle, "rotation-invariant; raw loadings are never plotted")
    # the low-h2 flag: an off-diagonal cell involving a trait below `low_h2`, never the diagonal
    h2 = Float64.(hn_mv.result[:heritability][:estimate])
    hi_cut = 0.9
    @test maximum(h2) < hi_cut
    flagged = autoplot_data(hn_mv; type = "g_matrix", low_h2 = hi_cut)
    @test flagged.data.low == [false, true, true, false]
    @test all(endswith(l, "\u2020") for l in flagged.data.label[flagged.data.low])
    @test occursin("\u2020 involves a low-h\u00b2 (< $(hi_cut)) trait", flagged.subtitle)
    @test occursin("low-h2 cells flagged (imprecise)", flagged.meta.notes)
    clear = autoplot_data(hn_mv; type = "g_matrix", low_h2 = 0.0)
    @test !any(clear.data.low) && clear.subtitle == "rotation-invariant; raw loadings are never plotted"
    # a payload that does not claim rotation invariance is not used: the figure is rebuilt
    liar = deepcopy(hn_mv)
    liar.result[:genetic_correlation_plot_data][:rotation_invariant] = false
    liar.result[:genetic_correlation_plot_data][:genetic_correlations] = [1.0 0.123; 0.123 1.0]
    @test autoplot_data(liar; type = "g_matrix").matrix ≈ d.matrix

    g = autoplot_data(hn_mv; type = "g_geometry")
    @test g.data.axis == ["PC1", "PC2"] && g.data.eigenvalue[1] >= g.data.eigenvalue[2]
    @test sum(g.data.variance_explained) ≈ 1 && g.xlabel == "genetic axis" && g.ylabel == "eigenvalue (variance)"
    @test g.data.label == [HSquared._fixed(100 * v, 0) * "%" for v in g.data.variance_explained]
    @test occursin("axis directions / loadings are never shown", g.subtitle)
    # a payload that carries loadings is not drawn as a scree; the scree is rebuilt from G
    loads = deepcopy(hn_mv)
    loads.result[:genetic_pca_plot_data][:is_eigenstructure_not_loadings] = false
    loads.result[:genetic_pca_plot_data][:eigenvalues] = [9.0, 8.0]
    @test autoplot_data(loads; type = "g_geometry").data.eigenvalue ≈ g.data.eigenvalue
    # a negative eigenvalue: no percentage labels, and the subtitle says G is not positive definite
    neg = deepcopy(hn_mv)
    neg.result[:genetic_pca_plot_data][:eigenvalues] = [1.2, -0.2]
    neg.result[:genetic_pca_plot_data][:variance_explained] = [1.2, -0.2]
    n = autoplot_data(neg; type = "g_geometry")
    @test n.data.label == ["", ""] && occursin("non-positive-definite", n.subtitle) && occursin("non-positive-definite G", n.meta.notes)
    # the per-trait variance and breeding-value figures take the trait column
    @test autoplot_data(hn_mv; type = "breeding_values").data.trait |> unique |> sort == ["t1", "t2"]
    @test autoplot_data(hn_mv).type == "variance"
end

@testset "autoplot_data: the random-regression figures" begin
    rn = autoplot_data(hn_rr; type = "reaction_norm")
    @test rn.title == "Reaction norm (random regression)" && rn.meta.interval_status == "descriptive"
    @test unique(rn.data.panel) == ["genetic variance", "heritability"] && length(rn.data.value) == 50
    vg = rr_genetic_variance(hn_rr); h2 = rr_heritability(hn_rr)
    @test rn.data.value[1:25] ≈ vg[:value] && rn.data.value[26:50] ≈ h2[:value]
    @test rn.data.covariate[1:25] ≈ vg[:covariate]
    # a custom grid is rebuilt from the extractors, and the payload is not used
    c3 = autoplot_data(hn_rr; type = "reaction_norm", n = 3)
    @test length(c3.data.value) == 6 && c3.data.covariate[1:3] == [1.0, 4.0, 7.0]
    @test autoplot_data(hn_rr; type = "reaction_norm", at = [2.0, 6.0]).data.covariate[1:2] == [2.0, 6.0]
    @test occursin("fitted covariate range", hn_error(() -> autoplot_data(hn_rr; type = "reaction_norm", at = [100.0])).message)

    ef = autoplot_data(hn_rr; type = "rr_eigenfunctions")
    @test ef.meta.rotation_status == "rotation_invariant" && ef.ylabel == "psi_j(t)"
    @test sort(unique(ef.data.axis)) == [1, 2] && all(startswith(l, "axis ") for l in ef.axis_labels)
    @test occursin("signs are arbitrary", ef.subtitle) || occursin("signs are arbitrary", ef.meta.notes)
    ref = rr_eigenfunctions(hn_rr)
    @test ef.data.value ≈ ref[:eigenfunctions][:value]
    @test ef.axis_labels[1] == "axis 1 ($(HSquared._fixed(100 * ref[:variance_explained][1], 0))%)"

    sf = autoplot_data(hn_rr; type = "rr_surface")
    @test sf.title == "Reaction-norm genetic covariance surface" && sf.is_correlation === false
    @test size(sf.surface) == (25, 25) && sf.surface ≈ sf.surface' && length(sf.data.value) == 625
    @test sf.data.value[1:25] ≈ sf.surface[:, 1]                              # R's expand.grid order
    @test diag(sf.surface) ≈ rr_genetic_variance(hn_rr)[:value] atol = 1e-8
    cs = autoplot_data(hn_rr; type = "rr_surface", correlation = true)
    @test cs.title == "Reaction-norm genetic correlation surface" && cs.is_correlation === true
    @test all(abs.(cs.surface) .<= 1 + 1e-8) && all(diag(cs.surface) .≈ 1)
    # the payload and the rebuild agree
    bare = deepcopy(hn_rr)
    for k in (:rr_genetic_variance_plot_data, :rr_eigenfunctions_plot_data, :rr_covariance_surface_plot_data)
        delete!(bare.result.data, k)
    end
    @test autoplot_data(bare; type = "reaction_norm").data.value ≈ rn.data.value
    @test autoplot_data(bare; type = "rr_surface").surface ≈ sf.surface
    @test autoplot_data(bare; type = "rr_eigenfunctions").data.value ≈ ef.data.value
end

@testset "autoplot_data: marker scans" begin
    p = [0.5, 0.2, 0.001, 0.04, 0.9, 0.3, 1e-6, 0.7]
    scan = HSGwas((marker = string.("m", 1:8), p_value = p), "mixed", nothing)
    m = autoplot_data(scan)
    @test m.type == "manhattan" && m.data.index == 1:8 && m.data.neglog10p ≈ -log10.(p)
    @test m.bonferroni_line ≈ -log10(0.05 / 8) && m.title == "Marker scan (Manhattan)"
    @test occursin("NOT genome-wide calibrated", m.subtitle) && m.meta.interval_status == "uncalibrated"
    q = autoplot_data(scan; type = "qq")
    @test q.type == "qq" && q.data.observed ≈ -log10.(sort(p)) && length(q.data.expected) == 8
    @test occursin("lambda_GC = ", q.subtitle) && isfinite(q.lambda_gc)
    @test autoplot_data(scan; type = "q").type == "qq"
    @test occursin("'arg' should be one of", hn_error(() -> autoplot_data(scan; type = "zz")).message)
    # the single-marker scan says it ignores relatedness
    @test occursin("relatedness-UNcorrected", autoplot_data(HSGwas((marker = ["a", "b"], p_value = [0.1, 0.2]), "single", nothing)).subtitle)
    # non-finite p-values are dropped with a warning; none finite is an error
    odd = HSGwas((marker = ["a", "b", "c"], p_value = [0.1, NaN, 0.3]), "mixed", nothing)
    @test_logs (:warn, "Dropped 1 non-finite `p_value` value before plotting.") autoplot_data(odd)
    @test occursin("at least one finite value", hn_error(() -> autoplot_data(HSGwas((marker = ["a"], p_value = [NaN]), "mixed", nothing))).message)
    @test occursin("no `p_value` column", hn_error(() -> autoplot_data(HSGwas((marker = ["a"], lod = [1.0]), "mixed", nothing))).message)
end

@testset "autoplot() without Makie says what to load" begin
    if Base.get_extension(HSquared, :HSquaredMakieExt) === nothing
        for x in (hn_fit, HSGwas((marker = ["a"], p_value = [0.1]), "mixed", nothing))
            e = hn_error(() -> autoplot(x))
            @test e isa HSquaredError
            @test occursin("using CairoMakie, AlgebraOfGraphics", e.message)
        end
        # the wrong type is still reported once Makie is there; here the Makie error comes first, as in R
        @test occursin("Makie", hn_error(() -> autoplot(hn_fit; type = "bogus")).message)
    else
        @test autoplot(hn_fit) isa Any
    end
    @test hn_error(() -> autoplot(1)) isa MethodError
end

@testset "R names that stay out" begin
    for name in (:theme_hsquared, :hs_recovery_forest)
        @test !(name in names(HSquared)) && !isdefined(HSquared, name)
    end
end
