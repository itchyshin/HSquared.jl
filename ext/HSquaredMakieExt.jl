module HSquaredMakieExt

# Makie/AoG drawing extension for HSquared's backend-free `*_plot_data` preparers.
# Loads only when a Makie backend and AlgebraOfGraphics are in scope (`using
# CairoMakie, AlgebraOfGraphics`). AoG handles the tabular/faceted statistical
# figures; bespoke scientific layouts stay raw Makie. The R-twin's honest-status
# behaviors are rendered ON the figure (issue #93): caveats are subtitles, whiskers
# are never clamped, the g-geometry view is a scree (never a loadings biplot), and a
# non-PD G suppresses %-variance labels.

using HSquared
using AlgebraOfGraphics
using Makie
import HSquared: hsquared_figure, _draw_autoplot

function _infer_kind(d::NamedTuple)
    (hasproperty(d, :term) && hasproperty(d, :panel)) && return :variance_components
    hasproperty(d, :pev_scale) && return :breeding_values
    # g_geometry MUST precede rr_eigenfunctions: both carry `eigenvalues` +
    # `variance_explained` + `rotation_invariant`, but only g_geometry is tagged
    # `is_eigenstructure_not_loadings` and only rr_eigenfunctions carries `eigenfunctions`.
    hasproperty(d, :is_eigenstructure_not_loadings) && return :g_geometry
    hasproperty(d, :genetic_correlations) && return :genetic_correlation
    hasproperty(d, :plot_positions) && return :manhattan
    hasproperty(d, :expected_neglog10_p_values) && return :qq
    hasproperty(d, :genetic_variance) && return :rr_variance
    hasproperty(d, :surface) && return :rr_surface
    hasproperty(d, :eigenfunctions) && return :rr_eigenfunctions
    throw(ArgumentError("hsquared_figure: cannot infer the figure kind from this data; pass `kind = :variance_components | :breeding_values | :g_geometry | :genetic_correlation | :manhattan | :qq | :rr_variance | :rr_surface | :rr_eigenfunctions`"))
end

function hsquared_figure(data::NamedTuple; kind::Symbol = _infer_kind(data), kwargs...)
    kind === :variance_components && return _forest(data; kwargs...)
    kind === :breeding_values && return _caterpillar(data; kwargs...)
    kind === :g_geometry && return _scree(data; kwargs...)
    kind === :genetic_correlation && return _heatmap(data; kwargs...)
    kind === :manhattan && return _manhattan(data; kwargs...)
    kind === :qq && return _qq(data; kwargs...)
    kind === :rr_variance && return _reaction_norm(data; kwargs...)
    kind === :rr_surface && return _rr_surface(data; kwargs...)
    kind === :rr_eigenfunctions && return _eigenfunctions(data; kwargs...)
    throw(ArgumentError("hsquared_figure: unknown kind :$kind (supported: :variance_components, :breeding_values, :g_geometry, :genetic_correlation, :manhattan, :qq, :rr_variance, :rr_surface, :rr_eigenfunctions)"))
end

# ── set B: variance-component + heritability forest ──────────────────────────────
# RAW whiskers (never clamped); the [0,1] crossing is annotated on the h² panel ONLY
# (a variance-component whisker crossing 0 is expected/honest, not flagged); NaN → no
# whisker; the supplied/estimated honest-status hinge goes in the subtitle.
function _forest(d::NamedTuple; title = "Variance components & heritability", kwargs...)
    n = length(d.term)
    ys = collect(Float64.(n:-1:1))
    caveat = d.supplied ? "supplied (descriptive)" :
        "estimated; $(d.interval_status) intervals (NOT coverage-calibrated)"
    table = _forest_aog_table(d, ys)
    spec = data(table) *
        mapping(:estimate, :rank, row = :panel) *
        visual(Scatter, markersize = 11, color = :black)
    # `axis = (...)` is applied to EVERY facet axis, so title/subtitle must be FIGURE-level
    # or they render once per panel. `ylabel` is blanked because AoG would otherwise label
    # the y axis with the mapped variable ("rank"), which is an implementation detail.
    # Facet scales are UNLINKED: h² lives on [0,1] while the variance components can span
    # orders of magnitude — a shared x axis crushes the h² panel into an unreadable sliver.
    fg = draw(spec; axis = (; xlabel = "estimate", ylabel = ""),
              facet = (; linkxaxes = :none, linkyaxes = :none),
              figure = (; title = title, subtitle = caveat, size = (760, 420)))
    fig = fg.figure
    axes = _axes_by_panel(fg, d.panel)
    terms = collect(string.(d.term))
    panels = collect(string.(d.panel))
    # AoG's `visual(Scatter, ...)` above is the ONLY marker layer. The whiskers are
    # drawn after it, so they are pushed BEHIND the markers with `translate!` rather
    # than re-scattering the points on top (which would draw every marker twice).
    for i in 1:n
        (isfinite(d.lo[i]) && isfinite(d.hi[i])) || continue   # no fabricated whisker
        w = lines!(axes[panels[i]], [d.lo[i], d.hi[i]], [ys[i], ys[i]]; color = :black)
        translate!(w, 0, 0, -1)
    end
    # Per-facet ticks: each panel labels ONLY the terms it actually contains (`ys` is a
    # rank over ALL terms, so the full term list must never be forced onto every axis).
    for (panel, ax) in axes
        idx = sort(findall(==(panel), panels); by = i -> ys[i])
        ax.yticks[] = (ys[idx], terms[idx])
        # Behind the markers too, so "markers always on top" is an invariant rather than an
        # accident of insertion order (a term with `estimate ≈ 0` otherwise gets the dashed
        # zero line drawn straight through its marker).
        translate!(vlines!(ax, [0.0]; color = :gray, linestyle = :dash), 0, 0, -1)
    end
    # The flag names WHICH boundary the interval crosses, so it must sit at the crossed
    # END. Anchoring every flag at `hi` points the reader at the one end that is fine:
    # for `lo = -0.05, hi = 0.72` the crossing is at the left, and a right-hand label
    # (plus right-hand headroom) is actively misleading. An interval may cross both.
    lo_flagged = Set{String}()
    hi_flagged = Set{String}()
    for i in 1:n
        panels[i] == "heritability" || continue   # boundary flag is h²-panel only
        (isfinite(d.lo[i]) && isfinite(d.hi[i])) || continue
        if d.lo[i] <= 0.0
            text!(axes[panels[i]], d.lo[i], ys[i]; text = "[0,1] boundary ",
                  align = (:right, :center), fontsize = 10, color = :red)
            push!(lo_flagged, panels[i])
        end
        if d.hi[i] >= 1.0
            text!(axes[panels[i]], d.hi[i], ys[i]; text = " [0,1] boundary",
                  align = (:left, :center), fontsize = 10, color = :red)
            push!(hi_flagged, panels[i])
        end
    end
    # Each annotation is anchored exactly at a data limit, and text extent does not enter
    # Makie's autolimits — so it clips without extra margin on THAT side.
    for panel in union(lo_flagged, hi_flagged)
        ax = axes[panel]
        ax.xautolimitmargin[] = (panel in lo_flagged ? 0.35 : 0.05,
                                 panel in hi_flagged ? 0.35 : 0.05)
        autolimits!(ax)
    end
    return fig
end

# ── set B: EBV caterpillar ───────────────────────────────────────────────────────
# Sorted EBV ± √PEV; the validation-scale PEV caveat goes in the subtitle.
function _caterpillar(d::NamedTuple; title = "Estimated breeding values", kwargs...)
    perm = sortperm(Float64.(d.value))
    v = Float64.(d.value)[perm]
    se = sqrt.(max.(Float64.(d.pev)[perm], 0.0))
    xs = collect(1:length(v))
    caveat = d.pev_scale == "validation" ?
        "EBV ± √PEV — PEV is VALIDATION-scale (sparse selected inverse, validated against the dense oracle), not a production reliability claim" :
        "EBV ± √PEV"
    table = (rank = xs, value = v)
    fg = draw(data(table) * mapping(:rank, :value) *
              visual(Scatter, markersize = 6, color = :black);
              axis = (; title = title, subtitle = caveat, xlabel = "rank (sorted)",
                      ylabel = "EBV"),
              figure = (; size = (760, 420)))
    fig = fg.figure
    ax = only(fg.grid).axis
    # As in `_forest`: AoG owns the single marker layer; whiskers go behind it.
    for i in eachindex(xs)
        w = lines!(ax, [xs[i], xs[i]], [v[i] - se[i], v[i] + se[i]]; color = (:black, 0.4))
        translate!(w, 0, 0, -1)
    end
    translate!(hlines!(ax, [0.0]; color = :gray, linestyle = :dash), 0, 0, -1)
    return fig
end

function _forest_aog_table(d::NamedTuple, ys)
    return (term = collect(string.(d.term)),
            estimate = Float64.(d.estimate),
            rank = Float64.(ys),
            panel = collect(string.(d.panel)))
end

# Map each `row = :panel` facet to its `Axis` through AlgebraOfGraphics' SUPPORTED
# `FigureGrid.grid` accessor (a Matrix{AxisEntries}, each carrying `.axis`) — never by
# pattern-matching `Label`s out of `fig.content`, which depends on undocumented
# content ordering and on how AoG happens to render facet labels.
#
# ASSUMPTION: row facets are laid out in the categorical scale's level order, i.e.
# `sort(unique(panels))`. CONFIRMED EMPIRICALLY on AlgebraOfGraphics 0.13.0 (grid[1,1] ==
# "heritability", grid[2,1] == "variance components"); NOT re-verified on any other version.
# The size guard below catches a facet-COUNT mismatch but NOT a RE-ORDERING, which would
# silently swap the two panels' ticks and annotations. RE-RENDER THE FOREST AND CHECK THE
# TICKS ON ANY AoG BUMP — the default CI cannot see this (only the opt-in `plotting` job,
# and only when dispatched). Evidence:
# `docs/dev-log/check-log.d/2026-07-08-plotting-aog.md`.
function _axes_by_panel(fg, panels)
    levels = sort(unique(string.(panels)))
    grid = fg.grid
    size(grid, 1) == length(levels) && size(grid, 2) == 1 || throw(ArgumentError(
        "hsquared_figure: AlgebraOfGraphics returned a $(size(grid)) facet grid for " *
        "$(length(levels)) panel level(s); expected $(length(levels))x1"))
    return Dict(levels[i] => grid[i, 1].axis for i in eachindex(levels))
end

# ── set C: G-geometry scree ──────────────────────────────────────────────────────
# Eigenvalue SCREE only — NEVER a loadings biplot (the FA rotation convention). On a
# non-PD G (a negative eigenvalue) the bar is drawn but %-variance labels are suppressed
# (a ">100% share" is the trap).
function _scree(d::NamedTuple; title = "Genetic eigenstructure (scree)", kwargs...)
    d.is_eigenstructure_not_loadings ||
        throw(ArgumentError("g_geometry requires rotation-invariant eigenstructure; a loadings biplot is forbidden by the FA rotation convention"))
    λ = Float64.(d.eigenvalues)
    k = length(λ)
    nonpd = any(λ .< -1e-10)
    caveat = nonpd ?
        "rotation-invariant eigenvalues — G is NON-positive-definite (negative eigenvalue); %-variance labels suppressed" :
        "rotation-invariant eigenvalues (scree, NOT a loadings biplot)"
    fig = Figure()
    ax = Axis(fig[1, 1]; title = title, subtitle = caveat, xlabel = "genetic axis",
              ylabel = "eigenvalue", xticks = (collect(1:k), collect(string.(d.axis_labels))))
    barplot!(ax, collect(1:k), λ; color = :steelblue)
    if !nonpd && hasproperty(d, :variance_explained)
        ve = Float64.(d.variance_explained)
        for i in 1:k
            text!(ax, i, λ[i]; text = string(round(100 * ve[i]; digits = 1), "%"),
                  align = (:center, :bottom), fontsize = 10)
        end
    end
    return fig
end

# ── set C: genetic-correlation heatmap ───────────────────────────────────────────
# The rotation-INVARIANT genetic correlation `D⁻¹GD⁻¹` (unit diagonal, off-diagonals
# in [-1,1]) — NEVER raw loadings. Cells involving a low-h² trait are imprecise; if
# heritabilities are supplied the low-h² traits are flagged in the subtitle (the #93
# set-C honest-status behavior). Diverging colormap centred at 0.
function _heatmap(d::NamedTuple; title = "Genetic correlations", low_h2 = 0.1, kwargs...)
    d.rotation_invariant ||
        throw(ArgumentError("genetic_correlation requires the rotation-invariant correlation (D⁻¹GD⁻¹); raw loadings are forbidden by the FA rotation convention"))
    R = Matrix{Float64}(d.genetic_correlations)
    labels = collect(string.(d.traits))
    p = length(labels)
    # flag low OR non-finite h² — a missing/NaN h² is maximally imprecise, so it must
    # be flagged too (NaN < low_h2 is false, which would silently drop it otherwise).
    flagged = d.heritabilities === nothing ? String[] :
        labels[findall(h -> !isfinite(h) || h < low_h2, Float64.(d.heritabilities))]
    caveat = isempty(flagged) ?
        "rotation-invariant D⁻¹GD⁻¹ (unit diagonal); NOT raw loadings" :
        "rotation-invariant D⁻¹GD⁻¹; ⚠ low-h² (<$(low_h2), imprecise) trait(s): $(join(flagged, ", "))"
    fig = Figure()
    ax = Axis(fig[1, 1]; title = title, subtitle = caveat,
              xticks = (collect(1:p), labels), yticks = (collect(1:p), labels),
              yreversed = true, xticklabelrotation = π / 4)
    hm = heatmap!(ax, 1:p, 1:p, R; colormap = :RdBu, colorrange = (-1.0, 1.0))
    for i in 1:p, j in 1:p
        text!(ax, i, j; text = string(round(R[i, j]; digits = 2)),
              align = (:center, :center), fontsize = 10,
              color = abs(R[i, j]) > 0.6 ? :white : :black)
    end
    Colorbar(fig[1, 2], hm; label = "genetic correlation")
    return fig
end

# ── set D: Manhattan (genomic scan) ──────────────────────────────────────────────
# Scatter of cumulative `plot_positions` vs −log10(p), chromosome-coloured, with a
# VISUAL-ONLY Bonferroni guide line. The nominal-p / NOT-genome-wide-calibrated caveat
# (#48) is rendered in the subtitle — mirrors the R `hs_autoplot_manhattan`. λGC is NOT
# computed here; the drawing layer carries no /src numerics.
function _manhattan(d::NamedTuple; title = "Marker scan (Manhattan)", kwargs...)
    x = Float64.(d.plot_positions)
    y = Float64.(d.neglog10_p_values)
    chrom = collect(string.(d.chromosomes))
    uchrom = unique(chrom)                                   # distinct chromosomes, carried order
    palette = [:steelblue, :darkorange]
    cidx = Dict(c => i for (i, c) in enumerate(uchrom))
    colors = [palette[((cidx[c] - 1) % length(palette)) + 1] for c in chrom]
    fig = Figure()
    ax = Axis(fig[1, 1]; title = title,
              subtitle = "nominal Wald p-values, NOT genome-wide calibrated (#48); threshold line is visual guidance only",
              xlabel = "genome position (cumulative)", ylabel = "-log10(p)")
    scatter!(ax, x, y; color = colors, markersize = 6)
    bonf = -log10(0.05 / length(d.p_values))                # VISUAL-ONLY Bonferroni guide
    hlines!(ax, [bonf]; color = :gray, linestyle = :dash)
    text!(ax, minimum(x), bonf; text = " Bonferroni 0.05 (visual only)",
          align = (:left, :bottom), fontsize = 10, color = :gray)
    return fig
end

# ── set D: QQ plot ───────────────────────────────────────────────────────────────
# Observed vs expected −log10(p) with the y=x uniform-null line. λGC is INTENTIONALLY
# NOT annotated: the qq preparer carries no χ², and recomputing genomic inflation in the
# drawing layer would both duplicate /src numerics and risk an uncalibrated diagnostic
# being read as calibrated. Mirrors the R `hs_autoplot_qq`.
function _qq(d::NamedTuple; title = "Marker scan (QQ)", kwargs...)
    ex = Float64.(d.expected_neglog10_p_values)
    ob = Float64.(d.observed_neglog10_p_values)
    fig = Figure()
    ax = Axis(fig[1, 1]; title = title,
              subtitle = "nominal Wald p-values, NOT genome-wide calibrated (#48); y=x is the uniform null",
              xlabel = "expected -log10(p)", ylabel = "observed -log10(p)")
    scatter!(ax, ex, ob; markersize = 6, color = :black)
    ablines!(ax, [0.0], [1.0]; color = :gray, linestyle = :dash)   # y = x null
    return fig
end

# ── set A (RR): reaction-norm genetic-variance trajectory ────────────────────────
# v_g(t), plus the h²(t) trajectory ONLY when a residual was supplied (else a single
# panel + a "no residual" note). The supplied-K_g-descriptive + h²-can-overstate-without-
# a-PE-term caveat is in the subtitle — mirrors the R `hs_autoplot_reaction_norm`.
function _reaction_norm(d::NamedTuple; title = "Random-regression genetic variance", kwargs...)
    t = Float64.(d.covariate)
    vg = Float64.(d.genetic_variance)
    has_h2 = d.heritability !== nothing
    caveat = "supplied-K_g descriptive (not REML, not phenotypic)" *
             (has_h2 ? "; h²(t) can overstate without a permanent-environment term" :
                       "; no residual supplied → no h²(t)")
    fig = Figure()
    if has_h2
        ax1 = Axis(fig[1, 1]; title = title, subtitle = caveat, ylabel = "genetic variance v_g(t)")
        lines!(ax1, t, vg; color = :steelblue)
        scatter!(ax1, t, vg; color = :steelblue, markersize = 6)
        ax2 = Axis(fig[2, 1]; xlabel = "covariate t", ylabel = "h²(t)")
        h2 = Float64.(d.heritability)
        lines!(ax2, t, h2; color = :darkorange)
        scatter!(ax2, t, h2; color = :darkorange, markersize = 6)
    else
        ax1 = Axis(fig[1, 1]; title = title, subtitle = caveat,
                   xlabel = "covariate t", ylabel = "genetic variance v_g(t)")
        lines!(ax1, t, vg; color = :steelblue)
        scatter!(ax1, t, vg; color = :steelblue, markersize = 6)
    end
    return fig
end

# ── set A (RR): covariance / correlation surface heatmap ─────────────────────────
# Diverging RdBu centred at 0. The correlation surface is bounded [-1,1] (fixed
# colorrange); the covariance surface uses a data-driven symmetric-about-0 range
# (a fixed (-1,1) would clip a covariance). supplied-K_g descriptive, rotation-invariant.
function _rr_surface(d::NamedTuple; title = "Random-regression genetic surface", kwargs...)
    t = Float64.(d.covariate)
    S = Matrix{Float64}(d.surface)
    if d.is_correlation
        crange = (-1.0, 1.0); cblabel = "genetic correlation"
    else
        M = maximum(abs, S); M = M == 0 ? 1.0 : M           # symmetric-about-0, no clip
        crange = (-M, M); cblabel = "genetic covariance"
    end
    fig = Figure()
    ax = Axis(fig[1, 1]; title = title,
              subtitle = "supplied-K_g descriptive; rotation-invariant; genetic, not phenotypic",
              xlabel = "covariate t", ylabel = "covariate t")
    hm = heatmap!(ax, t, t, S; colormap = :RdBu, colorrange = crange)
    Colorbar(fig[1, 2], hm; label = cblabel)
    return fig
end

# ── set A (RR): covariance-function eigenfunctions ───────────────────────────────
# One line per eigenfunction (column of `eigenfunctions`) vs covariate; the legend
# carries each axis's variance-explained share. Rotation-invariant; signs are arbitrary
# and the span is ambiguous under repeated eigenvalues — stated in the subtitle.
function _eigenfunctions(d::NamedTuple; title = "Random-regression eigenfunctions", kwargs...)
    t = Float64.(d.covariate)
    Φ = Matrix{Float64}(d.eigenfunctions)
    ve = Float64.(d.variance_explained)
    fig = Figure()
    ax = Axis(fig[1, 1]; title = title,
              subtitle = "rotation-invariant covariance-function eigenfunctions; supplied-K_g descriptive; signs arbitrary; span-ambiguous under repeated eigenvalues",
              xlabel = "covariate t", ylabel = "eigenfunction value")
    for j in 1:size(Φ, 2)
        lines!(ax, t, Φ[:, j]; label = "ψ_$(j) ($(round(100 * ve[j]; digits = 1))%)")
    end
    axislegend(ax)
    return fig
end


# ── autoplot(): the R `autoplot()` figures, drawn from `autoplot_data()` ─────────────────────────
# `autoplot_data` (src/hs_plots.jl) holds the plotted columns, titles and caveats; this only draws
# them. The caveat is the subtitle of the figure, as in R. Colours follow R's autoplot.

const _AP_BLUE = Makie.to_color("#2c6fbb")
const _AP_RED = Makie.to_color("#b2182b")
const _AP_DIVERGING = Makie.cgrad([Makie.to_color("#b2182b"), Makie.to_color("white"), Makie.to_color("#2166ac")])

function _ap_figure(spec; size = (760, 460), ncols = 1)
    fig = Figure(; size = size)
    Label(fig[1, 1:ncols], spec.title; fontsize = 16, font = :bold, halign = :left, tellwidth = false)
    if spec.subtitle !== nothing
        Label(fig[2, 1:ncols], spec.subtitle; fontsize = 11, color = :gray35, halign = :left,
              justification = :left, word_wrap = true, tellwidth = false)
    end
    return fig
end

function HSquared._draw_autoplot(spec::NamedTuple)
    t = spec.type
    t == "variance" && return _ap_variance(spec)
    t == "breeding_values" && return _ap_breeding_values(spec)
    t == "g_matrix" && return _ap_g_matrix(spec)
    t == "g_geometry" && return _ap_g_geometry(spec)
    t == "reaction_norm" && return _ap_reaction_norm(spec)
    t == "rr_eigenfunctions" && return _ap_rr_eigenfunctions(spec)
    t == "rr_surface" && return _ap_rr_surface(spec)
    t == "manhattan" && return _ap_manhattan(spec)
    t == "qq" && return _ap_qq(spec)
    throw(ArgumentError("autoplot: unknown figure type $(repr(t))"))
end

# Horizontal forest, one row panel per `panel` value (R: facet_grid(rows = panel), free scales).
function _ap_variance(spec)
    d = spec.data
    panels = sort(unique(d.panel))
    fig = _ap_figure(spec; size = (760, 120 + 110 * length(panels)))
    for (r, panel) in enumerate(panels)
        idx = findall(==(panel), d.panel)
        terms = unique(d.term[idx])                       # first term at the top, as in R
        ypos = Dict(term => length(terms) - i + 1 for (i, term) in enumerate(terms))
        ax = Axis(fig[r + 2, 1]; xlabel = r == length(panels) ? spec.xlabel : "", title = panel, titlealign = :left,
                  yticks = (collect(1:length(terms)), reverse(terms)))
        vlines!(ax, [0.0]; color = :gray70, linestyle = :dot)
        for i in idx
            y = ypos[d.term[i]]
            (isfinite(d.lo[i]) && isfinite(d.hi[i])) || continue          # no whisker where there is no interval
            lines!(ax, [d.lo[i], d.hi[i]], [y, y]; color = :gray45)
        end
        scatter!(ax, d.estimate[idx], [ypos[d.term[i]] for i in idx]; color = _AP_BLUE, markersize = 9)
    end
    return fig
end

function _ap_breeding_values(spec)
    d = spec.data
    traits = haskey(d, :trait) ? unique(d.trait) : [nothing]
    fig = _ap_figure(spec; ncols = length(traits))
    for (c, trait) in enumerate(traits)
        idx = trait === nothing ? collect(eachindex(d.value)) : findall(==(trait), d.trait)
        ax = Axis(fig[3, c]; xlabel = spec.xlabel, ylabel = spec.ylabel, title = trait === nothing ? "" : string(trait))
        hlines!(ax, [0.0]; color = :gray70, linestyle = :dot)
        band_idx = [i for i in idx if isfinite(d.lo[i]) && isfinite(d.hi[i])]
        if !isempty(band_idx)
            band_idx = band_idx[sortperm(d.rank[band_idx])]
            band!(ax, d.rank[band_idx], d.lo[band_idx], d.hi[band_idx]; color = (_AP_BLUE, 0.18))
        end
        scatter!(ax, d.rank[idx], d.value[idx]; color = _AP_BLUE, markersize = 5)
    end
    return fig
end

function _ap_g_matrix(spec)
    traits = collect(string.(spec.traits))
    p = length(traits)
    fig = _ap_figure(spec; size = (620 + 40 * p, 520 + 30 * p), ncols = 2)
    ax = Axis(fig[3, 1]; xticks = (collect(1:p), traits), yticks = (collect(1:p), traits), yreversed = true,
              xticklabelrotation = pi / 4, aspect = DataAspect())
    hm = heatmap!(ax, 1:p, 1:p, Matrix{Float64}(spec.matrix); colormap = _AP_DIVERGING, colorrange = (-1.0, 1.0))
    d = spec.data
    for k in eachindex(d.value)
        text!(ax, findfirst(==(d.row[k]), traits), findfirst(==(d.col[k]), traits); text = d.label[k],
              align = (:center, :center), fontsize = 11, color = abs(d.value[k]) > 0.6 ? :white : :black)
    end
    Colorbar(fig[3, 2], hm; label = "genetic correlation")
    return fig
end

function _ap_g_geometry(spec)
    d = spec.data
    k = length(d.eigenvalue)
    fig = _ap_figure(spec)
    ax = Axis(fig[3, 1]; xlabel = spec.xlabel, ylabel = spec.ylabel, xticks = (collect(1:k), collect(string.(d.axis))))
    barplot!(ax, collect(1:k), Float64.(d.eigenvalue); color = _AP_BLUE, width = 0.7)
    for i in 1:k
        isempty(d.label[i]) || text!(ax, i, d.eigenvalue[i]; text = d.label[i], align = (:center, :bottom), fontsize = 11)
    end
    return fig
end

function _ap_reaction_norm(spec)
    d = spec.data
    panels = ["genetic variance", "heritability"]
    fig = _ap_figure(spec; size = (760, 560))
    for (r, panel) in enumerate(panels)
        idx = findall(==(panel), d.panel)
        ax = Axis(fig[r + 2, 1]; title = panel, titlealign = :left, xlabel = r == 2 ? spec.xlabel : "")
        lines!(ax, d.covariate[idx], d.value[idx]; color = _AP_BLUE, linewidth = 2)
        scatter!(ax, d.covariate[idx], d.value[idx]; color = _AP_BLUE, markersize = 6)
    end
    return fig
end

function _ap_rr_eigenfunctions(spec)
    d = spec.data
    labels = spec.axis_labels
    fig = _ap_figure(spec; size = (760, 160 + 170 * length(labels)))
    for (r, lab) in enumerate(labels)
        idx = findall(==(lab), d.axis_label)
        ax = Axis(fig[r + 2, 1]; title = lab, titlealign = :left, xlabel = r == length(labels) ? spec.xlabel : "",
                  ylabel = spec.ylabel)
        hlines!(ax, [0.0]; color = :gray70, linestyle = :dot)
        lines!(ax, d.covariate[idx], d.value[idx]; color = _AP_BLUE, linewidth = 2)
    end
    return fig
end

function _ap_rr_surface(spec)
    S = Matrix{Float64}(spec.surface)
    cov = Float64.(spec.covariate)
    # a correlation surface is bounded by [-1, 1]; a covariance surface is centred at 0 without clipping
    crange = spec.is_correlation ? (-1.0, 1.0) : (M = maximum(abs, S); M = M == 0 ? 1.0 : M; (-M, M))
    fig = _ap_figure(spec; size = (700, 560), ncols = 2)
    ax = Axis(fig[3, 1]; xlabel = spec.xlabel, ylabel = spec.ylabel, aspect = DataAspect())
    hm = heatmap!(ax, cov, cov, S; colormap = _AP_DIVERGING, colorrange = crange)
    Colorbar(fig[3, 2], hm; label = spec.is_correlation ? "genetic correlation" : "genetic covariance")
    return fig
end

function _ap_manhattan(spec)
    d = spec.data
    fig = _ap_figure(spec)
    ax = Axis(fig[3, 1]; xlabel = spec.xlabel, ylabel = spec.ylabel)
    hlines!(ax, [spec.bonferroni_line]; color = _AP_RED, linestyle = :dash)
    scatter!(ax, Float64.(d.index), Float64.(d.neglog10p); color = _AP_BLUE, markersize = 5)
    text!(ax, 1.0, spec.bonferroni_line; text = "Bonferroni 0.05", align = (:left, :bottom), fontsize = 11, color = _AP_RED)
    return fig
end

function _ap_qq(spec)
    d = spec.data
    fig = _ap_figure(spec)
    ax = Axis(fig[3, 1]; xlabel = spec.xlabel, ylabel = spec.ylabel)
    ablines!(ax, [0.0], [1.0]; color = _AP_RED, linestyle = :dash)
    scatter!(ax, Float64.(d.expected), Float64.(d.observed); color = _AP_BLUE, markersize = 5)
    return fig
end

# ── plot(fit): R's plot.hsquared_fit, drawn from `plot_data()` ───────────────────────────────────
# Extends Makie's own `plot` so `plot(fit)` works once a backend is loaded (HSquared exports no `plot`).
function Makie.plot(fit::HSquared.HSquaredFit; type = nothing, kwargs...)
    d = HSquared.plot_data(fit; type = type)
    fig = Figure(; size = (760, 460))
    ax = Axis(fig[1, 1]; title = d.title, titlesize = 13, xlabel = d.xlabel, ylabel = d.ylabel)
    if d.type == "variance"
        n = length(d.data.estimate)
        ok = findall(i -> isfinite(d.data.lo[i]) && isfinite(d.data.hi[i]), 1:n)
        for i in ok
            lines!(ax, [i, i], [d.data.lo[i], d.data.hi[i]]; color = :black)
        end
        scatter!(ax, collect(1:n), d.data.estimate; color = :black, markersize = 9)
        hlines!(ax, [0.0]; color = :gray70, linestyle = :dot)
        ax.xticks = (collect(1:n), d.data.component)
        xlims!(ax, 0.5, n + 0.5)
    else
        scatter!(ax, d.data.fitted, d.data.residual; color = :black, markersize = 6)
        hlines!(ax, [0.0]; color = :gray70, linestyle = :dot)
    end
    return fig
end

end # module
