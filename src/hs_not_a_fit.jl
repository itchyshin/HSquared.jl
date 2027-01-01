# What a result function says when it is given something that is not a fitted model: the text of R's
# `.default` methods, one line per message, with `@` for the function's name.

const _NOT_A_FIT = [
    (:BLUP, :EBV, :breeding_values, :heritability, :heritability_interval, :heritability_standard_error, :prediction_error_variance, :reliability, :variance_component_standard_errors, :variance_components) =>
        "`@()` requires an `hsquared_fit` object. The current package only returns these from fitted `hsquared_fit` results.",
    (:G_matrix, :R_matrix, :genetic_correlation, :genetic_covariance, :residual_correlation, :residual_covariance) =>
        "`@()` requires an `hsquared_fit` object from the multivariate model (a `cbind(trait1, trait2, ...)` response with `animal(1 | id, pedigree = ped)`, dense and validation-scale, capped by `max_dense_cells`) or the opt-in direct-maternal correlated model (`target = \"direct_maternal\"`).",
    (:accuracy,) =>
        "`@()` requires an `hsquared_fit` object with reliability estimates.",
    (:autonomy, :conditional_evolvability, :eigen_G, :evolvability, :fit_diagnostics, :g_max, :mean_evolvability, :respondability, :variance_along_gradient) =>
        "`@()` requires an `hsquared_fit` object.",
    (:common_env_effects, :common_env_proportion) =>
        "`@()` requires an `hsquared_fit` object from the opt-in two-effect (common-environment) model (`target = \"two_effect\"`).",
    (:common_env_proportion_interval,) =>
        "`@()` requires an `hsquared_fit` object from the opt-in two-effect (common-environment) model.",
    (:covariance_standard_errors,) =>
        "`@()` requires an `hsquared_fit` object from the unstructured multivariate model. The current package only returns these from fitted `hsquared_fit` results.",
    (:data_status,) =>
        "`@()` currently supports `hs_data()` objects.",
    (:direct_heritability, :total_heritability) =>
        "`@()` requires an `hsquared_fit` object from the opt-in direct-maternal correlated model (`target = \"direct_maternal\"`).",
    (:direct_maternal_covariance, :direct_variance, :partner_variance) =>
        "`@()` requires an `hsquared_fit` from the opt-in direct-maternal correlated model (`target = \"direct_maternal\"`).",
    (:eqtl_table, :gwas_table, :lod_scores, :marker_effects, :marker_variance_explained, :qtl_table) =>
        "`@()` requires an `hsquared_fit` object with marker/QTL/eQTL results. `marker_effects()` and `marker_variance_explained()` are populated only by opt-in SNP-BLUP fits. For a relatedness-corrected post-fit marker scan, use `gwas(fit, markers)` (experimental; nominal / Bonferroni / BH p-values, NOT genome-wide calibrated), then call `gwas_table(scan)` or `lod_scores(scan)` on the returned `hs_gwas` object. Fit-level `gwas_table()` plus `qtl_table()` / `eqtl_table()` remain reserved for the planned map-annotated scan API and any future calibrated-threshold activation.",
    (:fixef,) =>
        "`@()` requires an `hsquared_fit` object. The current package does not provide fixed effects for this object.",
    (:gamma_matrix, :metafounder_groups) =>
        "`@()` requires an `hsquared_fit` object from an opt-in metafounder or `H^Gamma` model.",
    (:genetic_loadings, :latent_breeding_values, :specific_variance) =>
        "`@()` requires an `hsquared_fit` object from a future validated factor-analytic or G-matrix result. The current package reserves this extractor name but does not expose interpreted factor-analytic G-matrix outputs yet.",
    (:gwas,) =>
        "`@()` requires a fitted Gaussian animal model (`hsquared_fit`).",
    (:maternal_effects, :maternal_proportion) =>
        "`@()` requires an `hsquared_fit` object from the opt-in maternal two-effect model (`target = \"two_effect\"` with a `maternal_genetic()` term).",
    (:maternal_proportion_interval,) =>
        "`@()` requires an `hsquared_fit` object from the opt-in maternal two-effect model.",
    (:metafounder_effects,) =>
        "`@()` requires an `hsquared_fit` object from a future metafounder result that returns explicit metafounder solutions.",
    (:permanent_effects, :repeatability) =>
        "`@()` requires an `hsquared_fit` object from the opt-in repeatability model (`target = \"repeatability\"`).",
    (:random_coefficients, :rr_correlation, :rr_covariance, :rr_eigenfunctions, :rr_genetic_variance, :rr_heritability) =>
        "`@()` requires an `hsquared_fit` object from the opt-in random-regression model (`target = \"random_regression\"`).",
    (:ranef,) =>
        "`@()` requires an `hsquared_fit` object. The current package does not provide random effects for this object.",
    (:repeatability_interval,) =>
        "`@()` requires an `hsquared_fit` object from the opt-in repeatability model. The current package only returns these from fitted `hsquared_fit` results.",
]

# These accept any engine result that has the right fields, so only values that cannot be one are refused.
const _FIELD_READERS = (:BLUP, :EBV, :accuracy, :g_max, :mean_evolvability)
const _SCAN_READERS = (:eqtl_table, :gwas_table, :marker_effects, :marker_variance_explained, :qtl_table)
const _NotAResult = Union{Number,AbstractString,Symbol,Nothing,Missing,AbstractVector,HSFormula,HSModelSpec,HSData}

for (names, text) in _NOT_A_FIT, name in names
    message = replace(text, "@" => string(name), "`hsquared_fit`" => "`HSquaredFit`", "`hs_gwas`" => "`HSGwas`")
    if name in _FIELD_READERS
        @eval $name(::_NotAResult; kwargs...) = throw(HSquaredError(:error, $message))
    elseif name in _SCAN_READERS
        @eval $name(::Union{_NotAResult,AbstractMatrix}; kwargs...) = throw(HSquaredError(:error, $message))
    else
        @eval function $name(object, args...; kwargs...)
            object isa HSquaredFit && throw(MethodError($name, (object, args...)))      # a wrong extra argument
            throw(HSquaredError(:error, $message))
        end
    end
end
gwas_inputs(object) = gwas(object)   # `gwas(object, markers)` reaches this first
