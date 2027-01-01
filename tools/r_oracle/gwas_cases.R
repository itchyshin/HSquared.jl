# R oracle for src/hs_gwas.jl: runs R's own marker / QTL code on small data and saves the
# outputs for test/test_hs_gwas.jl. R's CODE is the authority; nothing here is derived from docs.
#
# Run (the live Julia bridge is needed, because R's gwas() calls the Julia engine):
#   HSQUARED_JULIA_TESTS=true HSQUARED_REQUIRE_BRIDGE=true NOT_CRAN=true \
#   HSQUARED_JULIA_PROJECT=<path to an HSquared.jl checkout> JULIA_NUM_THREADS=2 OPENBLAS_NUM_THREADS=1 \
#   HSQUARED_R_SOURCE=<path to the hsquared R checkout> Rscript tools/r_oracle/gwas_cases.R
#
# Conventions in the JSON: every value is an array (so a length-1 value is [x]); NA is the string
# "NA", NaN is "NaN", infinities "Inf" / "-Inf"; numbers carry 17 significant digits.

r_src <- Sys.getenv("HSQUARED_R_SOURCE", unset = NA)
if (is.na(r_src)) stop("set HSQUARED_R_SOURCE to the hsquared R checkout")
out_file <- Sys.getenv("HSQUARED_ORACLE_OUT", unset = "test/fixtures/r_oracle/gwas_cases.json")
suppressMessages(pkgload::load_all(r_src, quiet = TRUE))
suppressMessages(library(Matrix))
r_sha <- system2("git", c("-C", r_src, "rev-parse", "HEAD"), stdout = TRUE)

# ---- small data -------------------------------------------------------------------------------
set.seed(20261222)
ids <- paste0("a", 1:12)
sire <- c(NA, NA, NA, NA, "a1", "a1", "a2", "a5", "a5", "a6", "a8", "a8")
dam <- c(NA, NA, NA, NA, "a2", "a3", "a4", "a6", "a7", "a7", "a9", "a10")
rec_animal <- c(3:12, 5, 8, 9, 12, 1, 2, 6, 7, 10, 11)  # 20 records; animals 3..12 once or more
n_rec <- length(rec_animal)
Z <- sparseMatrix(i = seq_len(n_rec), j = rec_animal, x = 1, dims = c(n_rec, 12))
covariate <- round(rnorm(n_rec), 3)
X_int <- matrix(1, n_rec, 1)
X_cov <- cbind(1, covariate)
y <- round(2 + 0.4 * covariate + rnorm(n_rec), 3)
marker_matrix <- function(m, p = 0.4) {
  matrix(rbinom(12 * m, 2, p), 12, m, dimnames = list(ids, paste0("snp", seq_len(m))))
}
m6 <- marker_matrix(6)
m6[, 3] <- pmin(2, m6[, 3] + c(0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 0, 0))  # a stronger, structured column
perm <- c(7, 3, 12, 1, 9, 5, 2, 11, 4, 8, 10, 6)
m6_shuffled <- m6[perm, , drop = FALSE]  # rows given in a different order from the pedigree
m_one <- m6[, 2, drop = FALSE]
m_tied <- cbind(m6[, 1:3], dup1 = m6[, 1], dup3 = m6[, 3])
m_mono <- m6; m_mono[, 4] <- 1
m_na <- m6; m_na[2, 5] <- NA
m_chr <- matrix(as.character(m6), 12, 6, dimnames = dimnames(m6))
m_norow <- unname(m6)
m_dupnames <- m6; rownames(m_dupnames)[2] <- "a1"
m_wrongnames <- m6; rownames(m_wrongnames)[2] <- "zz"
m_short <- m6[1:11, , drop = FALSE]
m_inf <- m6; m_inf[3, 1] <- Inf
m_nocol <- unname(m6[, 1:4]); rownames(m_nocol) <- ids
m_out <- m6; m_out[1, 1] <- 3  # dosage outside [0, 2]
colnames(m_nocol) <- NULL
markers_all <- list(
  m6 = m6, m6_shuffled = m6_shuffled, m_one = m_one, m_tied = m_tied, m_mono = m_mono, m_na = m_na,
  m_chr = m_chr, m_norow = m_norow, m_dupnames = m_dupnames, m_wrongnames = m_wrongnames,
  m_short = m_short, m_inf = m_inf, m_nocol = m_nocol, m_out = m_out
)

make_fit <- function(
  y, X, family = "gaussian", converged = TRUE, status = "converged", sigma_a2 = 0.6, sigma_e2 = 0.9,
  components = c("animal", "residual"), payload_drop = NULL, Zm = Z, ped_sire = sire, ped_dam = dam
) {
  vc <- data.frame(
    component = components,
    estimate = ifelse(components == "animal", sigma_a2, ifelse(components == "residual", sigma_e2, 0.3)),
    stringsAsFactors = FALSE
  )
  payload <- list(
    y = y, X = X, Z = Zm,
    pedigree = list(id = ids, sire = ped_sire, dam = ped_dam)
  )
  for (nm in payload_drop) payload[[nm]] <- NULL
  structure(
    list(
      spec = list(family = list(family = family), target = "animal"),
      payload = payload,
      result = list(
        variance_components = vc, converged = converged,
        diagnostics = list(optimizer_status = status)
      )
    ),
    class = "hsquared_fit"
  )
}
fits <- list(
  base = make_fit(y, X_int),
  cov = make_fit(y, X_cov),
  perfect = make_fit(rep(4, n_rec), X_int),
  nongauss = make_fit(y, X_int, family = "poisson"),
  notconv = make_fit(y, X_int, converged = FALSE, status = "not_converged"),
  notconv_status = make_fit(y, X_int, status = "not_converged"),
  novc = make_fit(y, X_int, components = "animal"),
  repeatability = make_fit(y, X_int, components = c("animal", "permanent", "residual")),
  two_effect = make_fit(y, X_int, components = c("animal", "common_env", "residual")),
  multi_effect = make_fit(y, X_int, components = c("animal", "g", "residual")),
  two_extras = make_fit(y, X_int, components = c("animal", "permanent", "common_env", "residual")),
  direct_maternal = make_fit(y, X_int, components = c("direct", "maternal", "covariance", "residual")),
  random_regression = make_fit(y, X_int, components = c("K_g_legendre0", "K_g_legendre1", "residual")),
  nopedigree = make_fit(y, X_int, payload_drop = "pedigree"),
  no_residual_df = local({  # 3 records, intercept + covariate + one marker: nothing left for the residual
    f <- make_fit(y[1:3], X_cov[1:3, ])
    f$payload$Z <- Z[1:3, ]
    f
  }),
  noZ = make_fit(y, X_int, payload_drop = "Z")
)

# ---- genome_wide = TRUE needs one record per animal and unrelated animals ----------------------
# `fits$base` has relatives and repeated records, so the genome-wide cases that reach the scan use
# unrelated animals. The other fits pin each refusal.
founder <- rep(NA_character_, 12)
records_of <- function(animals) {
  sparseMatrix(i = seq_along(animals), j = animals, x = 1, dims = c(length(animals), 12))
}
gw_fit <- function(animals, related = FALSE, y_records = y[seq_along(animals)], ped_sire = NULL, ped_dam = NULL) {
  make_fit(
    y_records, matrix(1, length(animals), 1), Zm = records_of(animals),
    ped_sire = if (!is.null(ped_sire)) ped_sire else if (related) sire else founder,
    ped_dam = if (!is.null(ped_dam)) ped_dam else if (related) dam else founder
  )
}
fits <- c(fits, list(
  unrelated = gw_fit(1:12),
  unrelated_perfect = gw_fit(1:12, y_records = rep(4, 12)),
  # a9..a12 are offspring of a1..a8 and have no record
  unrecorded_relatives = gw_fit(
    1:8,
    ped_sire = c(founder[1:8], "a1", "a3", "a5", "a7"), ped_dam = c(founder[1:8], "a2", "a4", "a6", "a8")
  ),
  repeated_records = gw_fit(rec_animal),
  related_animals = gw_fit(1:12, related = TRUE),
  # a2 and a7 are the first related pair by record order (a6 and a1 come first and last)
  related_record_order = gw_fit(c(6, 2, 7, 1), related = TRUE),
  # a5 and a6 share the sire a1, which has no record
  related_unrecorded_ancestor = gw_fit(c(4, 5, 6), related = TRUE)
))

# ---- helpers to run R and record what happened -----------------------------------------------
as_leaf <- function(x) {
  if (is.null(x)) return(list())
  if (is.factor(x)) x <- as.character(x)
  if (is.data.frame(x)) return(lapply(as.list(x), as_leaf))
  if (is.matrix(x)) return(lapply(seq_len(nrow(x)), function(i) as.vector(x[i, ])))
  if (is.data.frame(x)) return(lapply(as.list(x), as_leaf))
  if (is.list(x)) return(lapply(x, as_leaf))
  if (is.logical(x) || is.numeric(x)) return(as.vector(unname(x)))
  as.vector(unname(as.character(x)))
}
table_of <- function(x) {
  out <- list(columns = setNames(lapply(names(x), function(n) as_leaf(x[[n]])), names(x)))
  out$names <- names(x)
  out$scan_method <- attr(x, "scan_method")
  cal <- attr(x, "calibration")
  if (!is.null(cal)) out$calibration <- lapply(cal, as_leaf)
  out
}
run <- function(expr) {
  warnings <- character()
  res <- tryCatch(
    withCallingHandlers(expr, warning = function(w) {
      warnings <<- c(warnings, conditionMessage(w))
      invokeRestart("muffleWarning")
    }),
    error = function(e) structure(list(msg = conditionMessage(e)), class = "oracle_error")
  )
  list(res = res, warnings = warnings)
}
record_gwas <- function(name, fit, markers, ...) {
  r <- run(gwas(fits[[fit]], markers_all[[markers]], ...))
  args <- list(...)
  entry <- list(name = name, kind = "gwas", fit = fit, markers = markers, args = as_leaf(args), warnings = r$warnings)
  if (inherits(r$res, "oracle_error")) {
    entry$error <- r$res$msg
  } else {
    entry$result <- table_of(r$res)
    entry$banner <- capture_banner(r$res)
  }
  entry
}
capture_banner <- function(x) {
  lines <- capture.output(print(x))
  idx <- grep("^ *marker +effect", lines)[1]
  lines[seq_len(idx - 1L)]
}

cases <- list()
add <- function(entry) cases[[length(cases) + 1L]] <<- entry
groups6 <- c("c1", "c1", "c2", "c2", "c3", "c3")

# every method and option, on the given data
add(record_gwas("mixed_default", "base", "m6"))
add(record_gwas("mixed_shuffled_rows", "base", "m6_shuffled", method = "mixed"))
add(record_gwas("mixed_covariate", "cov", "m6", method = "mixed"))
add(record_gwas("mixed_marker_ids", "base", "m6", marker_ids = paste0("rs", 1:6)))
add(record_gwas("mixed_no_colnames", "base", "m_nocol"))
add(record_gwas("mixed_partial_match", "base", "m6", method = "mi"))
add(record_gwas("single_default", "base", "m6", method = "single"))
add(record_gwas("single_covariate", "cov", "m6_shuffled", method = "single"))
add(record_gwas("single_genome_wide", "unrelated", "m6", method = "single", genome_wide = TRUE, n_permutations = 60L, seed = 7L))
add(record_gwas("single_genome_wide_default_seed", "unrelated", "m6", method = "single", genome_wide = TRUE, n_permutations = 25L))
add(record_gwas("single_genome_wide_float_nperm", "unrelated", "m6", method = "single", genome_wide = TRUE, n_permutations = 20.9, seed = 2))
add(record_gwas("single_genome_wide_string_nperm", "unrelated", "m6", method = "single", genome_wide = TRUE, n_permutations = "15", seed = 2L))
add(record_gwas("genome_wide_not_true_is_false", "base", "m6", method = "single", genome_wide = 1))
add(record_gwas("loco", "base", "m6", method = "loco", marker_groups = groups6))
add(record_gwas("loco_covariate_shuffled", "cov", "m6_shuffled", method = "loco", marker_groups = groups6))
add(record_gwas("loco_numeric_groups", "base", "m6", method = "loco", marker_groups = c(1, 1, 2, 2, 3, 3)))
# edge data
add(record_gwas("single_marker_mixed", "base", "m_one"))
add(record_gwas("single_marker_single", "base", "m_one", method = "single"))
add(record_gwas("single_marker_genome_wide", "unrelated", "m_one", method = "single", genome_wide = TRUE, n_permutations = 30L, seed = 1L))
add(record_gwas("tied_p_mixed", "base", "m_tied"))
add(record_gwas("tied_p_single", "base", "m_tied", method = "single"))
add(record_gwas("tied_p_genome_wide", "unrelated", "m_tied", method = "single", genome_wide = TRUE, n_permutations = 30L, seed = 4L))
add(record_gwas("monomorphic_mixed", "base", "m_mono"))
add(record_gwas("monomorphic_single", "base", "m_mono", method = "single"))
add(record_gwas("monomorphic_single_genome_wide", "unrelated", "m_mono", method = "single", genome_wide = TRUE, n_permutations = 10L))
add(record_gwas("monomorphic_loco", "base", "m_mono", method = "loco", marker_groups = groups6))
add(record_gwas("perfect_fit_single", "perfect", "m6", method = "single"))
add(record_gwas("perfect_fit_mixed", "perfect", "m6"))
add(record_gwas("perfect_fit_genome_wide", "unrelated_perfect", "m6", method = "single", genome_wide = TRUE, n_permutations = 12L, seed = 1L))
add(record_gwas("dosage_outside_0_2_mixed", "base", "m_out"))
# faults that must be caught
add(record_gwas("missing_genotype", "base", "m_na"))
add(record_gwas("infinite_genotype", "base", "m_inf"))
add(record_gwas("character_markers", "base", "m_chr"))
add(record_gwas("no_rownames", "base", "m_norow"))
add(record_gwas("duplicate_rownames", "base", "m_dupnames"))
add(record_gwas("wrong_rownames", "base", "m_wrongnames"))
add(record_gwas("too_few_rows", "base", "m_short"))
add(record_gwas("bad_method", "base", "m6", method = "bogus"))
add(record_gwas("marker_ids_numbers", "base", "m6", marker_ids = c(100000, 250000, 1e6, 0.1 + 0.2, 1 / 3, 2.5)))
add(record_gwas("method_null", "base", "m6", method = NULL))
add(record_gwas("nperm_too_large", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = 1e10))
add(record_gwas("nperm_text_too_large", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = "3e9"))
add(record_gwas("nperm_infinite", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = Inf))
add(record_gwas("single_no_residual_df", "no_residual_df", "m6", method = "single"))
add(record_gwas("marker_ids_wrong_length", "base", "m6", marker_ids = c("a", "b")))
add(record_gwas("groups_without_loco", "base", "m6", marker_groups = groups6))
add(record_gwas("loco_without_groups", "base", "m6", method = "loco"))
add(record_gwas("loco_groups_wrong_length", "base", "m6", method = "loco", marker_groups = c("a", "b")))
add(record_gwas("loco_groups_na", "base", "m6", method = "loco", marker_groups = c("a", "a", NA, "b", "b", "b")))
add(record_gwas("loco_groups_empty_label", "base", "m6", method = "loco", marker_groups = c("a", "a", "", "b", "b", "b")))
add(record_gwas("loco_one_group", "base", "m6", method = "loco", marker_groups = rep("a", 6)))
add(record_gwas("genome_wide_mixed", "base", "m6", genome_wide = TRUE))
add(record_gwas("genome_wide_loco", "base", "m6", method = "loco", marker_groups = groups6, genome_wide = TRUE))
add(record_gwas("genome_wide_covariate", "cov", "m6", method = "single", genome_wide = TRUE, n_permutations = 10L))
add(record_gwas("nperm_zero", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = 0L))
add(record_gwas("nperm_na", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = NA))
add(record_gwas("nperm_vector", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = c(5L, 6L)))
add(record_gwas("nperm_text", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = "many"))
add(record_gwas("seed_na", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = 5L, seed = NA))
add(record_gwas("seed_vector", "base", "m6", method = "single", genome_wide = TRUE, n_permutations = 5L, seed = c(1L, 2L)))
add(record_gwas("nperm_ignored_without_genome_wide", "base", "m6", method = "single", n_permutations = 0L, seed = NA))
add(record_gwas("non_gaussian_fit", "nongauss", "m6"))
add(record_gwas("not_converged_fit", "notconv", "m6"))
add(record_gwas("not_converged_status", "notconv_status", "m6"))
add(record_gwas("no_variance_components", "novc", "m6"))
add(record_gwas("repeatability_fit", "repeatability", "m6"))
add(record_gwas("repeatability_fit_single", "repeatability", "m6", method = "single"))
add(record_gwas("repeatability_fit_loco", "repeatability", "m6", method = "loco", marker_groups = groups6))
add(record_gwas("repeatability_fit_genome_wide", "repeatability", "m6", method = "single", genome_wide = TRUE, n_permutations = 20L, seed = 1L))
add(record_gwas("two_effect_fit", "two_effect", "m6"))
add(record_gwas("multi_effect_fit", "multi_effect", "m6"))
add(record_gwas("two_extras_fit", "two_extras", "m6"))
add(record_gwas("direct_maternal_fit", "direct_maternal", "m6"))
add(record_gwas("random_regression_fit", "random_regression", "m6"))
add(record_gwas("no_pedigree", "nopedigree", "m6"))
add(record_gwas("no_Z", "noZ", "m6"))
# the order of the checks: the genome-wide checks come before the fit checks
add(record_gwas("order_genome_wide_before_fit", "nongauss", "m6", genome_wide = TRUE))

# genome_wide = TRUE: each refusal, the order of the checks, and the case that must still run
record_gw <- function(name, fit, markers = "m6") {
  add(record_gwas(name, fit, markers, method = "single", genome_wide = TRUE, n_permutations = 20L, seed = 1L))
}
record_gw("genome_wide_unrecorded_relatives", "unrecorded_relatives")
record_gw("genome_wide_refuses_repeated_records", "repeated_records")
record_gw("genome_wide_refuses_related_animals", "related_animals")
record_gw("genome_wide_refuses_repeated_before_related", "base")
record_gw("genome_wide_refuses_first_pair_by_record", "related_record_order")
record_gw("genome_wide_refuses_unrecorded_ancestor", "related_unrecorded_ancestor")
record_gw("genome_wide_refuses_related_before_markers", "related_animals", "m_na")

# ---- calibration metadata checks (called directly) -------------------------------------------
good_cal <- list(
  calibration_method = "permutation_addone", threshold_scale = "lod", threshold = 1.7,
  alpha = 0.05, empirical_type1 = NA_real_, marker_panel_mode = "fixed", scan_method = "single",
  n_replicates = 60L, seed = 7L, engine = "HSquared.genome_wide_marker_scan", package_version = "0.0.1",
  validation_reference = "gate"
)
mod <- function(...) { x <- good_cal; mods <- list(...); for (n in names(mods)) x[n] <- list(mods[[n]]); x }
drop_fields <- function(...) good_cal[setdiff(names(good_cal), c(...))]
cal_inputs <- list(
  good = good_cal,
  good_no_reference_field = drop_fields("validation_reference"),
  other_method_ok = mod(calibration_method = "fixed_panel_simulation", empirical_type1 = 0.04),
  p_value_scale_ok = mod(threshold_scale = "p_value", threshold = 0.2),
  not_a_list = "oops",
  missing_one = drop_fields("alpha"),
  missing_two = drop_fields("alpha", "seed"),
  method_none = mod(calibration_method = "none"),
  method_na = mod(calibration_method = NA_character_),
  method_empty = mod(calibration_method = ""),
  method_vector = mod(calibration_method = c("a", "b")),
  scale_bad = mod(threshold_scale = "chisq"),
  scale_na = mod(threshold_scale = NA_character_),
  threshold_na = mod(threshold = NA_real_),
  threshold_zero = mod(threshold = 0),
  threshold_negative = mod(threshold = -1),
  threshold_inf = mod(threshold = Inf),
  threshold_vector = mod(threshold = c(1, 2)),
  p_threshold_above_one = mod(threshold_scale = "p_value", threshold = 2),
  alpha_zero = mod(alpha = 0),
  alpha_one = mod(alpha = 1),
  alpha_na = mod(alpha = NA_real_),
  addone_type1_high = mod(empirical_type1 = 2),
  addone_type1_negative = mod(empirical_type1 = -0.1),
  addone_no_reference = mod(validation_reference = NA_character_),
  addone_empty_reference = mod(validation_reference = ""),
  other_method_type1_na = mod(calibration_method = "fixed_panel_simulation", empirical_type1 = NA_real_),
  other_method_type1_high = mod(calibration_method = "fixed_panel_simulation", empirical_type1 = 1.5),
  panel_bad = mod(marker_panel_mode = "random"),
  panel_real_panel = mod(marker_panel_mode = "real_panel"),
  panel_na = mod(marker_panel_mode = NA_character_),
  scan_method_mismatch = mod(scan_method = "mixed"),
  nrep_zero = mod(n_replicates = 0L),
  nrep_fraction = mod(n_replicates = 2.5),
  nrep_na = mod(n_replicates = NA_integer_),
  seed_na = mod(seed = NA_integer_),
  seed_empty = mod(seed = integer(0)),
  seed_vector = mod(seed = c(1L, 2L)),
  engine_empty = mod(engine = ""),
  engine_na = mod(engine = NA_character_),
  version_empty = mod(package_version = ""),
  version_na = mod(package_version = NA_character_)
)
cal_cases <- lapply(names(cal_inputs), function(nm) {
  input <- cal_inputs[[nm]]
  r <- run(hs_validate_gwas_calibration_metadata(input, scan_method = "single"))
  e <- list(name = nm, input = as_leaf(input), scan_method = "single", warnings = r$warnings)
  if (inherits(r$res, "oracle_error")) e$error <- r$res$msg else e$result <- as_leaf(r$res)
  e
})
null_cal <- run(hs_validate_gwas_calibration_metadata(NULL, scan_method = "mixed"))

# ---- p.adjust, tables, LOD and plot data on hs_gwas objects -----------------------------------
p_sets <- list(
  plain = c(0.01, 0.2, 0.03, 0.5, 0.9),
  ties = c(0.04, 0.01, 0.04, 0.5, 0.01, 0.5),
  one = 0.3,
  with_zero_one = c(0, 1, 0.5),
  big = c(1e-300, 1e-20, 0.3, 0.7),
  with_na = c(0.2, NA, 0.01, NaN, 0.05)
)
padj_cases <- lapply(names(p_sets), function(nm) {
  p <- p_sets[[nm]]
  list(
    name = nm, p = as_leaf(p),
    bonferroni = as_leaf(stats::p.adjust(p, method = "bonferroni")),
    bh = as_leaf(stats::p.adjust(p, method = "BH"))
  )
})

make_hs_gwas <- function(p, method = "mixed", drop = NULL) {
  m <- length(p)
  d <- data.frame(
    marker = paste0("m", seq_len(m)), effect = seq_len(m) / 10, se = rep(0.1, m), z = seq_len(m),
    chisq = seq_len(m)^2, p_value = p, bonferroni_p = pmin(1, p * m), bh_qvalue = p,
    lod = seq_len(m)^2 / (2 * log(10)), stringsAsFactors = FALSE
  )
  if (!is.null(drop)) d[[drop]] <- NULL
  class(d) <- c("hs_gwas", "data.frame")
  attr(d, "scan_method") <- method
  d
}
plot_p <- list(
  p10 = c(0.001, 0.2, 0.03, 0.5, 0.9, 0.0004, 0.77, 0.12, 0.05, 0.66),
  p11 = c(0.001, 0.2, 0.03, 0.5, 0.9, 0.0004, 0.77, 0.12, 0.05, 0.66, 0.31),
  tiny_and_one = c(1e-320, 1e-20, 0.3, 1, 0.5),
  with_na = c(0.001, NA, 0.03, 0.5, NaN),
  all_na = c(NA, NaN),
  single = 0.25
)
plot_cases <- list()
for (nm in names(plot_p)) for (ty in c("manhattan", "qq")) for (meth in c("mixed", "single", "loco")) {
  if (meth != "mixed" && nm != "p10") next
  obj <- make_hs_gwas(plot_p[[nm]], meth)
  r <- run(autoplot(obj, type = ty))
  e <- list(name = paste(nm, ty, meth, sep = "|"), p = as_leaf(plot_p[[nm]]), type = ty, method = meth, warnings = r$warnings)
  if (inherits(r$res, "oracle_error")) {
    e$error <- r$res$msg
  } else {
    pl <- r$res
    e$data <- as_leaf(pl$data)
    labs <- ggplot2::get_labs(pl)
    e$title <- labs$title; e$subtitle <- labs$subtitle; e$x <- as.character(labs$x); e$y <- as.character(labs$y)
    meta <- attr(pl, "hsquared_meta")
    e$meta <- lapply(meta, as_leaf)
    if (ty == "manhattan") e$bonferroni_line <- pl$layers[[1]]$data$yintercept
    if (ty == "qq") {
      pp <- plot_p[[nm]]; pp <- pp[is.finite(pp)]; pp <- pmax(pp, .Machine$double.xmin)
      e$lambda_gc <- stats::median(stats::qchisq(1 - pp, df = 1)) / stats::qchisq(0.5, df = 1)
    }
  }
  plot_cases[[length(plot_cases) + 1L]] <- e
}
no_p_col <- run(autoplot(make_hs_gwas(c(0.1, 0.2), "mixed", drop = "p_value"), type = "manhattan"))

# gwas_table / lod_scores on hs_gwas objects
tbl_objs <- list(
  plain = make_hs_gwas(c(0.1, 0.02, 0.5), "single"),
  with_cal = {
    o <- make_hs_gwas(c(0.1, 0.02, 0.5), "single")
    attr(o, "calibration") <- good_cal
    o
  },
  no_lod = make_hs_gwas(c(0.1, 0.2), "mixed", drop = "lod"),
  no_marker = make_hs_gwas(c(0.1, 0.2), "mixed", drop = "marker")
)
tbl_cases <- lapply(names(tbl_objs), function(nm) {
  obj <- tbl_objs[[nm]]
  e <- list(name = nm, scan_method = attr(obj, "scan_method"), names = names(obj),
            columns = setNames(lapply(names(obj), function(n) as_leaf(obj[[n]])), names(obj)))
  cal <- attr(obj, "calibration")
  if (!is.null(cal)) e$calibration <- lapply(cal, as_leaf)
  g <- run(gwas_table(obj)); l <- run(lod_scores(obj))
  e$gwas_table <- if (inherits(g$res, "oracle_error")) list(error = g$res$msg) else table_of(g$res)
  e$lod_scores <- if (inherits(l$res, "oracle_error")) list(error = l$res$msg) else table_of(l$res)
  e
})
default_messages <- lapply(
  c("marker_effects", "marker_variance_explained", "qtl_table", "gwas_table", "eqtl_table", "lod_scores"),
  function(nm) list(name = nm, message = tryCatch(hs_marker_extractor_default(nm), error = function(e) conditionMessage(e)))
)

# ---- marker variance explained (SNP-BLUP post-processing done in R) ---------------------------
mve_markers <- m6 + 0
mve_eff <- c(0.5, -0.2, 0.8, 0.1, 0, -0.4)
mve_in <- list(
  basic = list(effects = mve_eff, markers = mve_markers, labels = NULL, af = NULL),
  with_labels = list(effects = mve_eff, markers = mve_markers, labels = paste0("L", 1:6), af = NULL),
  labels_wrong_length = list(effects = mve_eff, markers = mve_markers, labels = c("a", "b"), af = NULL),
  with_af = list(effects = mve_eff, markers = mve_markers, labels = NULL, af = c(0.2, 0.3, 0.5, 0.4, 0.1, 0.45)),
  zero_total = list(effects = rep(0, 6), markers = mve_markers, labels = NULL, af = NULL),
  no_colnames = list(effects = mve_eff, markers = unname(mve_markers), labels = NULL, af = NULL),
  nonfinite_effect = list(effects = c(mve_eff[1:5], NA), markers = mve_markers, labels = NULL, af = NULL),
  nonfinite_marker = list(effects = mve_eff, markers = { z <- mve_markers; z[1, 1] <- Inf; z }, labels = NULL, af = NULL),
  misaligned = list(effects = mve_eff[1:5], markers = mve_markers, labels = NULL, af = NULL),
  af_length = list(effects = mve_eff, markers = mve_markers, labels = NULL, af = c(0.2, 0.3)),
  af_range = list(effects = mve_eff, markers = mve_markers, labels = NULL, af = c(0.2, 0.3, 1.5, 0.4, 0.1, 0.45)),
  af_na = list(effects = mve_eff, markers = mve_markers, labels = NULL, af = c(0.2, 0.3, NA, 0.4, 0.1, 0.45)),
  empty = list(effects = numeric(0), markers = matrix(0, 0, 0), labels = NULL, af = NULL)
)
mve_cases <- lapply(names(mve_in), function(nm) {
  a <- mve_in[[nm]]
  r <- run(hs_marker_variance_explained_from_snp_blup(a$effects, a$markers, a$labels, a$af))
  e <- list(name = nm, effects = as_leaf(a$effects), markers = as_leaf(a$markers),
            colnames = as_leaf(colnames(a$markers)), labels = as_leaf(a$labels),
            allele_frequencies = as_leaf(a$af), nrow = nrow(a$markers), ncol = ncol(a$markers), warnings = r$warnings)
  if (inherits(r$res, "oracle_error")) e$error <- r$res$msg else e$result <- table_of(r$res)
  e
})

# ---- write ------------------------------------------------------------------------------------
inputs <- list(
  ids = ids, sire = sire, dam = dam, rec_animal = rec_animal,
  y = y, X_int = X_int, X_cov = X_cov, sigma_a2 = 0.6, sigma_e2 = 0.9,
  markers = lapply(markers_all, function(m) list(
    matrix = if (is.character(m)) as_leaf(m) else as_leaf(m + 0),
    rownames = as_leaf(rownames(m)), colnames = as_leaf(colnames(m)), nrow = nrow(m), ncol = ncol(m)
  )),
  fits = lapply(fits, function(f) list(
    family = f$spec$family$family, converged = f$result$converged,
    optimizer_status = f$result$diagnostics$optimizer_status,
    components = f$result$variance_components$component, estimates = f$result$variance_components$estimate,
    y = f$payload$y, X = as_leaf(f$payload$X), has_pedigree = !is.null(f$payload$pedigree), has_Z = !is.null(f$payload$Z),
    sire = as_leaf(f$payload$pedigree$sire), dam = as_leaf(f$payload$pedigree$dam),
    rec_animal = if (!is.null(f$payload$Z)) as.integer(apply(as.matrix(f$payload$Z) != 0, 1, which)) else list()
  ))
)
payload <- list(
  header = list(
    r_commit = r_sha, r_source = "hsquared R package, git commit above", generator = "tools/r_oracle/gwas_cases.R",
    r_version = R.version.string, digits = "17 significant", na_convention = "NA -> \"NA\", NaN -> \"NaN\"",
    julia_engine_branch = system2("git", c("-C", Sys.getenv("HSQUARED_JULIA_PROJECT", "."), "rev-parse", "HEAD"), stdout = TRUE)
  ),
  inputs = inputs,
  gwas_cases = cases,
  calibration_cases = cal_cases,
  calibration_null = if (is.null(null_cal$res)) list(returns_null = TRUE) else list(returns_null = FALSE),
  padjust_cases = padj_cases,
  plot_cases = plot_cases,
  plot_no_p_value = list(error = if (inherits(no_p_col$res, "oracle_error")) no_p_col$res$msg else NA_character_),
  table_cases = tbl_cases,
  default_messages = default_messages,
  mve_cases = mve_cases
)
dir.create(dirname(out_file), showWarnings = FALSE, recursive = TRUE)
writeLines(jsonlite::toJSON(payload, digits = I(17), na = "string", auto_unbox = FALSE, null = "list"), out_file)
cat("wrote", out_file, file.size(out_file), "bytes; R commit", r_sha, "\n")
