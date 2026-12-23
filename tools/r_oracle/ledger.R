#!/usr/bin/env Rscript
# Write docs/design/60-r-julia-api-parity-ledger.csv and
#       docs/design/60-r-julia-api-parity-targets.csv
# straight from the R source (NAMESPACE, formals, hs_engine_control_honoured_keys,
# hs_validate_julia_target, R/julia-bridge.R, R/hsquared.R) and from the fit
# fixtures written by fit_cases.R. Run fit_cases.R first.
#   Rscript tools/r_oracle/ledger.R
# Needs Julia (to read names(HSquared)); no fit is made here.

args <- commandArgs(FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "common.R"))
oracle_load_hsquared()
root <- normalizePath(file.path(here, "..", ".."))
rrepo <- oracle_r_repo()
ns <- asNamespace("hsquared")
docdir <- file.path(root, "docs", "design")
fitdir <- file.path(root, "test", "fixtures", "r_oracle", "fit")

`%||%` <- function(a, b) if (is.null(a)) b else a
read_json <- function(p) jsonlite::fromJSON(p, simplifyVector = FALSE)

# ---------------- NAMESPACE ----------------
nsl <- readLines(file.path(rrepo, "NAMESPACE"))
exports <- sort(sub("\\)$", "", sub("^export\\(", "", grep("^export\\(", nsl, value = TRUE))))
s3 <- grep("^S3method\\(", nsl, value = TRUE)
s3 <- sub("\\)$", "", sub("^S3method\\(", "", s3))
s3_generic <- sub(",.*$", "", s3); s3_class <- sub("^[^,]*,", "", s3)
s3_generic_bare <- sub("^.*::", "", s3_generic)
stopifnot(length(exports) == 97L)

# ---------------- fit fixtures: what works on which target ----------------
fits <- list()
for (f in list.files(fitdir, "\\.json$", full.names = TRUE)) {
  js <- read_json(f); nm <- sub("\\.json$", "", basename(f))
  fits[[nm]] <- js$answers
}
target_cases <- c(fit_animal_model = "fit_animal_model_interior", sparse_reml = "sparse_reml_interior",
                  ai_reml = "ai_reml_interior", engine_fit = "engine_fit_interior")
fn_outcomes <- function(fn) {
  res <- lapply(target_cases, function(cn) fits[[cn]]$functions[[fn]])
  ok <- vapply(res, function(z) !is.null(z) && identical(z$outcome, "value"), NA)
  er <- vapply(res, function(z) !is.null(z) && identical(z$outcome, "error"), NA)
  list(works = names(target_cases)[ok], refuses = names(target_cases)[er], res = res)
}
describe_value <- function(v) {
  if (is.null(v)) return("")
  k <- v$kind
  if (identical(k, "data.frame")) {
    cols <- vapply(v$columns, function(cc) paste0(cc$name, ":", cc$type), "")
    return(paste0("data.frame(", paste(cols, collapse = ", "), ") rows=", v$nrow))
  }
  if (identical(k, "matrix")) return(paste0("matrix ", v$nrow, "x", v$ncol, " ", v$type,
    if (!is.null(v$colnames)) paste0(" colnames=", paste(unlist(v$colnames), collapse = "|")) else ""))
  if (identical(k, "named_vector")) return(paste0("named ", v$type, "[", v$length, "] names=", paste(utils::head(unlist(v$names), 6), collapse = "|"), if (v$length > 6) "|..." else ""))
  if (identical(k, "vector")) return(paste0(v$type, "[", v$length, "]"))
  if (identical(k, "list")) return(paste0("list(", paste(utils::head(unlist(v$names), 8), collapse = ", "), ")"))
  if (identical(k, "object")) return(paste0("object class=", paste(unlist(v$class), collapse = "/")))
  k
}
fn_return <- function(fn) {
  res <- fn_outcomes(fn)$res
  for (z in res) if (!is.null(z) && identical(z$outcome, "value")) {
    if (fn == "logLik") return(paste0("logLik ", z$class[[1]], " attrs=", paste(unlist(z$attribute_names), collapse = "|")))
    if (fn == "print") return("character lines (print text)")
    if (is.list(z$value)) return(describe_value(z$value))
  }
  ""
}

# ---------------- Rd: sentences that mention scale ----------------
rd_scale_note <- function(name) {
  p <- file.path(rrepo, "man", paste0(name, ".Rd"))
  if (!file.exists(p)) return("")
  tmp <- tempfile()
  ok <- tryCatch({ suppressWarnings(tools::Rd2txt(p, out = tmp, options = list(underline_titles = FALSE))); TRUE }, error = function(e) FALSE)
  if (!ok) return("")
  txt <- paste(gsub("\\s+", " ", readLines(tmp, warn = FALSE)), collapse = " ")
  sents <- unlist(strsplit(txt, "(?<=[.!?]) ", perl = TRUE))
  hit <- grep("\\b(scale|latent|link scale|liability|observation scale|denominator|per cent|proportion of)\\b", sents, ignore.case = TRUE, value = TRUE)
  if (!length(hit)) return("")
  out <- paste(utils::head(hit, 2), collapse = " ")
  if (nchar(out) > 360) out <- paste0(substr(out, 1, 357), "...")
  out
}

# ---------------- classification ----------------
TERMS <- c("animal", "common_env", "cytoplasmic", "dominance", "epistasis", "genomic", "group", "imprinting",
           "inbreeding", "maternal_env", "maternal_genetic", "metafounder", "paternal_env", "paternal_genetic",
           "permanent", "precision", "relmat", "rr", "single_step", "unknown_parent_group", "markers")
CONTROL <- c("hs_control"); DATA <- c("hs_data", "data_status")
FITFN <- c("hsquared", "model_spec", "formula_status", "validation_status", "backend_info")
PLOT <- c("autoplot", "theme_hsquared", "hs_recovery_forest")
kind_of <- function(nm, cls = NA) {
  if (!is.na(cls)) return("method")
  if (nm %in% TERMS) "term" else if (nm %in% FITFN) "fit" else if (nm %in% CONTROL) "control" else
  if (nm %in% DATA) "data" else if (nm %in% PLOT) "plot" else {
    f <- get(nm, ns); if (is.function(f) && identical(names(formals(f))[1], "object")) "extractor" else "other" }
}
STAGE3 <- c("hsquared", "animal", "hs_control", "hs_data", "data_status", "model_spec", "variance_components", "heritability",
  "breeding_values", "BLUP", "EBV", "fixef", "ranef", "fit_diagnostics", "formula_status", "backend_info", "validation_status")
STAGE4A <- c("repeatability", "repeatability_interval", "permanent", "permanent_effects", "common_env", "common_env_effects",
  "common_env_proportion", "common_env_proportion_interval", "maternal_env", "maternal_genetic", "maternal_effects",
  "maternal_proportion", "maternal_proportion_interval", "paternal_env", "paternal_genetic", "direct_heritability",
  "direct_maternal_covariance", "direct_variance", "total_heritability", "partner_variance", "group", "inbreeding",
  "cytoplasmic", "dominance", "epistasis", "imprinting")
STAGE4B <- c("genomic", "single_step", "relmat", "precision", "metafounder", "metafounder_effects", "metafounder_groups",
  "gamma_matrix", "marker_effects", "marker_variance_explained", "unknown_parent_group")
STAGE4C <- c("rr", "rr_correlation", "rr_covariance", "rr_eigenfunctions", "rr_genetic_variance", "rr_heritability",
  "random_coefficients", "G_matrix", "R_matrix", "genetic_correlation", "genetic_covariance", "residual_correlation",
  "residual_covariance", "eigen_G", "g_max", "evolvability", "conditional_evolvability", "mean_evolvability",
  "respondability", "autonomy", "variance_along_gradient", "covariance_standard_errors", "covariance_structure_lrt",
  "specific_variance", "latent_breeding_values", "genetic_loadings")
STAGE4E <- c("gwas", "gwas_table", "lod_scores", "marker_scan", "qtl_scan", "qtl_table", "eqtl_table", "markers")
stage_of <- function(nm) {
  if (nm %in% STAGE3) "3" else if (nm %in% STAGE4A) "4a" else if (nm %in% STAGE4B) "4b" else
  if (nm %in% STAGE4C) "4c" else if (nm %in% STAGE4E) "4e" else "5"
}

# ---------------- formals and Julia probe ----------------
fmt_formals <- function(f) {
  a <- formals(f); if (is.null(a)) return("")
  dv <- vapply(a, function(x) paste(deparse(x, width.cutoff = 500L), collapse = " "), "")
  paste(ifelse(nzchar(dv), paste0(names(a), " = ", dv), names(a)), collapse = ", ")
}
method_fun <- function(generic, cls) {
  nm <- paste(generic, cls, sep = ".")
  tryCatch(get(nm, ns), error = function(e) NULL)
}
all_names <- unique(c(exports, s3_generic_bare))
probe <- system2("julia", c(paste0("--project=", root), file.path(here, "julia_names.jl"), all_names), stdout = TRUE)
pj <- do.call(rbind, lapply(strsplit(probe, "\t"), function(z) data.frame(name = z[1], exported = z[2] == "1", n_methods = as.integer(z[3]), n_specific = as.integer(z[4]))))
rownames(pj) <- pj$name
jl_status <- function(nm) {
  p <- pj[nm, ]
  if (!p$exported) "missing" else if (p$n_specific == 0L) "throws" else "works"
}

# target names appearing in the source of a function (a lead, not proof)
TARGETS21 <- c("fit_animal_model", "henderson_mme", "metafounder", "sparse_reml", "ai_reml", "repeatability", "two_effect",
  "multi_effect", "genomic", "single_step", "single_step_construct", "metafounder_single_step", "snp_blup", "relmat",
  "precision", "multivariate", "multivariate_repeatability", "random_regression", "nongaussian", "genetic_gllvm", "direct_maternal")
named_targets <- function(f) {
  if (is.null(f)) return("")
  src <- paste(deparse(f, width.cutoff = 500L), collapse = " ")
  hit <- TARGETS21[vapply(TARGETS21, function(t) grepl(paste0("target = \\\\?\"", t, "\\\\?\""), src) || grepl(paste0("\"", t, "\""), src, fixed = TRUE), NA)]
  paste(hit, collapse = "|")
}

rows <- list()
add_row <- function(nm, cls, f) {
  fnm <- nm
  fo <- if (fnm %in% c(names(fits[[1]]$functions), "print", "summary", "predict", "logLik")) fn_outcomes(fnm) else list(works = character(), refuses = character())
  isfit_method <- !is.na(cls) && identical(cls, "hsquared_fit")
  isfit_default <- is.na(cls) && fnm %in% exports && identical(kind_of(fnm), "extractor")
  tg <- ""
  if (isfit_method || isfit_default) {
    parts <- c(if (length(fo$works)) paste0("works: ", paste(fo$works, collapse = ",")),
               if (length(fo$refuses)) paste0("refuses: ", paste(fo$refuses, collapse = ",")))
    tg <- paste(parts, collapse = "; ")
  }
  nt <- named_targets(f)
  if (nzchar(nt)) tg <- paste0(tg, if (nzchar(tg)) "; " else "", "targets named in source: ", nt)
  rows[[length(rows) + 1L]] <<- data.frame(
    r_name = nm, kind = kind_of(nm, cls), s3_class = if (is.na(cls)) "" else cls,
    r_args_and_defaults = if (is.null(f)) "" else fmt_formals(f),
    targets = tg,
    return_columns = if (isfit_method || isfit_default) fn_return(fnm) else "",
    scale_notes = if (is.na(cls)) rd_scale_note(nm) else "",
    julia_name = nm, julia_exists = pj[nm, "exported"], julia_status = jl_status(nm),
    stage = stage_of(nm), disposition = "", test_id = "", stringsAsFactors = FALSE)
}
for (nm in exports) add_row(nm, NA_character_, get(nm, ns))
for (i in seq_along(s3)) {
  g <- s3_generic_bare[i]; cl <- s3_class[i]
  add_row(g, cl, method_fun(g, cl))
}
ledger <- do.call(rbind, rows)
# stage of a method row follows its generic's stage, except print/summary on a fit (stage 3)
ledger$stage[ledger$s3_class != "" & ledger$r_name %in% c("print", "summary", "coef", "fitted", "residuals", "predict",
  "logLik", "AIC", "nobs", "BIC", "plot", "autoplot", "vcov", "confint", "anova", "profile")] <-
  ifelse(ledger$r_name[ledger$s3_class != "" & ledger$r_name %in% c("print", "summary", "coef", "fitted", "residuals", "predict",
  "logLik", "AIC", "nobs", "BIC", "plot", "autoplot", "vcov", "confint", "anova", "profile")] %in% c("plot", "autoplot", "vcov", "confint", "anova", "profile"), "5", "3")
# ---------------- dispositions: the answers a person gave, kept apart so a rerun does not erase them ----------------
# docs/design/60-r-julia-api-parity-dispositions.csv is keyed by r_name, kind and s3_class. Only `disposition`
# and `test_id` are merged into the ledger; its `note` column is for the reader. A key that matches no ledger row
# is reported, not dropped silently. Rows with no entry stay blank.
dispo_path <- file.path(docdir, "60-r-julia-api-parity-dispositions.csv")
if (file.exists(dispo_path)) {
  dsp <- utils::read.csv(dispo_path, stringsAsFactors = FALSE, colClasses = "character", na.strings = character())
  need <- c("r_name", "kind", "s3_class", "disposition", "test_id")
  if (!all(need %in% names(dsp))) stop("dispositions file needs the columns: ", paste(need, collapse = ", "), call. = FALSE)
  row_key <- function(d) paste(d$r_name, d$kind, d$s3_class, sep = "\r")
  if (anyDuplicated(row_key(dsp))) stop("dispositions file has a repeated key: ", paste(row_key(dsp)[duplicated(row_key(dsp))], collapse = "; "), call. = FALSE)
  hit <- match(row_key(ledger), row_key(dsp))
  have <- !is.na(hit)
  ledger$disposition[have] <- dsp$disposition[hit[have]]
  ledger$test_id[have] <- dsp$test_id[hit[have]]
  orphan <- setdiff(row_key(dsp), row_key(ledger))
  if (length(orphan)) warning(length(orphan), " disposition row(s) match no ledger row: ", paste(gsub("\r", " / ", orphan), collapse = "; "), call. = FALSE)
  cat(sprintf("dispositions: %d of %d ledger rows filled from %s\n", sum(nzchar(ledger$disposition)), nrow(ledger), basename(dispo_path)))
}
utils::write.csv(ledger, file.path(docdir, "60-r-julia-api-parity-ledger.csv"), row.names = FALSE, na = "")

# ---------------- targets table ----------------
src_files <- list(bridge = file.path(rrepo, "R", "julia-bridge.R"), hsq = file.path(rrepo, "R", "hsquared.R"))
lines <- lapply(src_files, readLines)
fn_span <- function(file, fname) {
  L <- lines[[file]]
  s <- grep(paste0("^", fname, " <- function"), L)
  if (!length(s)) return(NULL)
  nxt <- grep("^[A-Za-z_.][A-Za-z0-9_.]* <- function", L)
  e <- nxt[nxt > s[1]]; e <- if (length(e)) e[1] - 1L else length(L)
  c(s[1], e)
}
loc <- function(file, i) paste0("R/", basename(src_files[[file]]), ":", i)
grep_in <- function(file, span, pat) {
  if (is.null(span)) return(character())
  i <- which(grepl(pat, lines[[file]][span[1]:span[2]], perl = TRUE)) + span[1] - 1L
  vapply(i, function(k) paste0(loc(file, k), " ", trimws(lines[[file]][k])), "")
}
honoured <- get("hs_engine_control_honoured_keys", ns)
REG <- list(  # target -> payload function(s) in R/julia-bridge.R and the dispatch branch in R/hsquared.R
  fit_animal_model = list(fn = "hs_fit_julia_payload", branch = NA),
  henderson_mme = list(fn = "hs_fit_julia_henderson_mme_payload", branch = 'identical\\(target, "henderson_mme"\\)'),
  metafounder = list(fn = "hs_fit_julia_metafounder_payload", branch = 'identical\\(target, "metafounder"\\)'),
  sparse_reml = list(fn = "hs_fit_julia_sparse_reml_payload", branch = 'identical\\(target, "sparse_reml"\\)'),
  ai_reml = list(fn = "hs_fit_julia_ai_reml_payload", branch = 'identical\\(target, "ai_reml"\\)'),
  repeatability = list(fn = "hs_fit_julia_repeatability_payload", branch = 'identical\\(target, "repeatability"\\)'),
  two_effect = list(fn = "hs_fit_julia_two_effect_payload", branch = 'identical\\(target, "two_effect"\\)'),
  multi_effect = list(fn = "hs_fit_julia_n_effect_payload", branch = 'identical\\(target, "multi_effect"\\)'),
  genomic = list(fn = "hs_fit_julia_genomic_payload", branch = 'target %in% c\\("genomic", "single_step"\\)'),
  single_step = list(fn = "hs_fit_julia_genomic_payload", branch = 'target %in% c\\("genomic", "single_step"\\)'),
  single_step_construct = list(fn = "hs_fit_julia_single_step_construct_payload", branch = 'identical\\(target, "single_step_construct"\\)'),
  metafounder_single_step = list(fn = "hs_fit_julia_metafounder_single_step_payload", branch = 'identical\\(target, "metafounder_single_step"\\)'),
  snp_blup = list(fn = c("hs_fit_julia_snp_blup_payload", "hs_fit_julia_snp_blup_reml_payload"), branch = 'identical\\(target, "snp_blup"\\)'),
  relmat = list(fn = "hs_fit_julia_genomic_payload", branch = 'target %in% c\\("relmat", "precision"\\)'),
  precision = list(fn = "hs_fit_julia_genomic_payload", branch = 'target %in% c\\("relmat", "precision"\\)'),
  multivariate = list(fn = "hs_fit_julia_multivariate_payload", branch = NA),
  multivariate_repeatability = list(fn = "hs_fit_julia_multivariate_repeatability_payload", branch = 'identical\\(target, "multivariate_repeatability"\\)'),
  random_regression = list(fn = "hs_fit_julia_random_regression_payload", branch = 'identical\\(target, "random_regression"\\)'),
  nongaussian = list(fn = "hs_fit_julia_nongaussian_payload", branch = 'identical\\(target, "nongaussian"\\)'),
  genetic_gllvm = list(fn = "hs_fit_julia_gllvm_payload", branch = NA),
  direct_maternal = list(fn = "hs_fit_julia_direct_maternal_payload", branch = 'identical\\(target, "direct_maternal"\\)'),
  engine_fit_default = list(fn = "hs_fit_julia_ai_reml_payload", branch = NA))
stopifnot(setequal(setdiff(names(REG), "engine_fit_default"), TARGETS21))

branch_span <- function(pat) {
  if (is.na(pat)) return(NULL)
  L <- lines$hsq
  s <- grep(pat, L)[1]; if (is.na(s)) return(NULL)
  nxt <- grep("^    if \\((identical\\(target|target %in%)", L)
  e <- nxt[nxt > s]; e <- if (length(e)) e[1] - 1L else s + 40L
  c(s, e)
}
defaults_from <- function(span, key) {
  if (is.null(span)) return("")
  txt <- gsub("\\s+", " ", paste(lines$hsq[span[1]:span[2]], collapse = " "))
  start <- gregexpr(paste0('hs_engine_control_value\\( *control, *"', key, '", *'), txt)[[1]]
  if (start[1] < 0) return("")
  out <- vapply(seq_along(start), function(k) {
    i0 <- start[k] + attr(start, "match.length")[k]; depth <- 1L; i <- i0   # one "(" already open
    while (i <= nchar(txt) && depth > 0L) {
      ch <- substr(txt, i, i)
      if (ch == "(") depth <- depth + 1L else if (ch == ")") depth <- depth - 1L
      i <- i + 1L
    }
    trimws(substr(txt, i0, i - 2L))
  }, "")
  paste(unique(out), collapse = " | ")
}
fn_formal_default <- function(fname, key) {
  f <- tryCatch(get(fname, ns), error = function(e) NULL)
  if (is.null(f)) return("")
  a <- formals(f); if (!key %in% names(a)) return("")
  vapply(a[key], function(x) paste(deparse(x, width.cutoff = 500L), collapse = " "), "")[[1]]
}
heri_interp <- function(case) {
  a <- fits[[case]]; if (is.null(a) || !identical(a$fit_outcome, "fit")) return("")
  vc <- a$result_entries$variance_components$columns
  est <- unlist(vc[[2]]$values); h <- unlist(a$result_entries$heritability$columns[[2]]$values)
  hl <- unlist(a$result_entries$heritability$columns[[1]]$values)
  d1 <- est[1] / (est[1] + est[2])
  sprintf("fixture %s: heritability() is data.frame(%s) with term=%s; estimate %.17g; sigma_a2/(sigma_a2+sigma_e2) = %.17g (%s); no fixed-effect variance in the denominator; latent/identity scale (Gaussian)",
    case, paste(vapply(a$result_entries$heritability$columns, function(cc) paste0(cc$name, ":", cc$type), ""), collapse = ", "),
    paste(hl, collapse = "|"), h[1], d1, if (isTRUE(all.equal(h[1], d1, tolerance = 1e-12))) "equal" else "NOT equal")
}

trows <- list()
for (tg in names(REG)) {
  r <- REG[[tg]]
  spans <- lapply(r$fn, function(f) fn_span("bridge", f))
  br <- branch_span(r$branch)
  if (identical(tg, "fit_animal_model")) {  # the fall-through call at the end of the julia branch
    s <- grep("return\\(hs_fit_julia_payload\\(", lines$hsq); br <- c(s[1], s[1] + 20L)
  }
  if (identical(tg, "engine_fit_default")) {
    s <- grep("return\\(hs_fit_julia_ai_reml_payload\\(", lines$hsq); br <- c(s[1], s[1] + 20L)
  }
  if (identical(tg, "multivariate")) {
    s <- grep("return\\(hs_fit_julia_multivariate_payload\\(", lines$hsq)[1]; br <- c(s, s + 18L)
  }
  if (identical(tg, "genetic_gllvm")) {
    s <- grep("return\\(hs_fit_julia_gllvm_payload\\(", lines$hsq)[1]; br <- c(s, s + 6L)
  }
  jl_calls <- unique(unlist(lapply(spans, function(sp) grep_in("bridge", sp, "HSquared\\.[a-z_0-9]+\\("))))
  jl_calls <- jl_calls[grepl("HSquared\\.(fit_|henderson|metafounder_animal)", jl_calls)]
  se_lines <- unique(unlist(lapply(spans, function(sp) grep_in("bridge", sp, "standard_error|_se\\b|_se =|se_method|information"))))
  int_lines <- unique(unlist(lapply(spans, function(sp) grep_in("bridge", sp, "heritability_interval|_interval|profile|bootstrap"))))
  h_lines <- unique(unlist(lapply(spans, function(sp) grep_in("bridge", sp, "heritability|h2"))))
  tol_lines <- unique(unlist(lapply(spans, function(sp) grep_in("bridge", sp, "\\btol\\b"))))
  init_f <- paste(unique(unlist(lapply(r$fn, fn_formal_default, "initial"))), collapse = " | ")
  iter_f <- paste(unique(unlist(lapply(r$fn, fn_formal_default, "iterations"))), collapse = " | ")
  hkeys <- if (identical(tg, "engine_fit_default")) honoured[["ai_reml"]] else honoured[[tg]]
  fixture_target <- c(fit_animal_model = "fit_animal_model_interior", sparse_reml = "sparse_reml_interior",
    ai_reml = "ai_reml_interior", engine_fit_default = "engine_fit_interior")[tg]
  trows[[length(trows) + 1L]] <- data.frame(
    target = tg,
    r_dispatch = if (is.null(br)) "" else loc("hsq", br[1]),
    payload_function = paste(vapply(seq_along(r$fn), function(i) if (is.null(spans[[i]])) r$fn[i] else paste0(r$fn[i], " ", loc("bridge", spans[[i]][1])), ""), collapse = " | "),
    julia_fit_call = paste(jl_calls, collapse = " || "),
    start_values_dispatch = defaults_from(br, "initial"),
    start_values_function_default = init_f,
    iteration_cap_dispatch = defaults_from(br, "iterations"),
    iteration_cap_function_default = iter_f,
    tolerance_lines = paste(tol_lines, collapse = " || "),
    honoured_engine_control_keys = if (is.null(hkeys)) "" else paste(hkeys, collapse = ", "),
    se_lines = paste(se_lines, collapse = " || "),
    interval_lines = paste(int_lines, collapse = " || "),
    heritability_source_lines = paste(utils::head(h_lines, 12), collapse = " || "),
    heritability_returned = if (is.na(fixture_target)) "not fitted by the fixtures; read the source lines" else heri_interp(fixture_target),
    stringsAsFactors = FALSE)
}
targets_tbl <- do.call(rbind, trows)
utils::write.csv(targets_tbl, file.path(docdir, "60-r-julia-api-parity-targets.csv"), row.names = FALSE, na = "")

cat(sprintf("ledger: %d rows (%d exported names + %d S3 registrations); julia: %d of %d exported names exist, %d only throw, %d missing\n",
  nrow(ledger), length(exports), length(s3),
  sum(pj[exports, "exported"]), length(exports),
  sum(vapply(exports, jl_status, "") == "throws"), sum(vapply(exports, jl_status, "") == "missing")))
cat(sprintf("targets: %d rows\n", nrow(targets_tbl)))
