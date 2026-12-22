#!/usr/bin/env Rscript
# Write test/fixtures/r_oracle/route/<target>.json: for each routing target, the smallest
# realistic fit made by R through live Julia, with the payload R sent (inputs) and the full
# fit$result, fit$spec and warnings R returned (answers), numbers at 17 significant digits.
#
#   HSQUARED_R_REPO=<path to the hsquared checkout> \
#   HSQUARED_JULIA_TESTS=true HSQUARED_REQUIRE_BRIDGE=true NOT_CRAN=true \
#   HSQUARED_JULIA_PROJECT=<path to an HSquared.jl checkout> \
#   JULIA_NUM_THREADS=2 OPENBLAS_NUM_THREADS=1 \
#   Rscript tools/r_oracle/route_cases.R [target ...]
#
# To add a case: add a row with add_case(). A refused call keeps the class and message.
# These files judge the ROUTE (same call, same shapes, same refusals), not the statistics.

args <- commandArgs(FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "common.R"))
oracle_load_hsquared()
root <- normalizePath(file.path(here, "..", ".."))
outdir <- file.path(root, "test", "fixtures", "r_oracle", "route")
dir.create(outdir, recursive = TRUE, showWarnings = FALSE)
only <- commandArgs(TRUE)
jl_project <- Sys.getenv("HSQUARED_JULIA_PROJECT", "")
stopifnot(nzchar(jl_project))
hdr <- oracle_header()
hdr$julia_commit_sha <- tryCatch(system2("git", c("-C", jl_project, "rev-parse", "HEAD"), stdout = TRUE), error = function(e) NA_character_)

# ---- small fixed data (seeded, so the committed payload is the record) -----------------
simulate_animal <- function(seed, sigma_a2, sigma_e2 = 0.6, n = 40L, n_founders = 12L) {
  set.seed(seed)
  ids <- sprintf("a%03d", seq_len(n))
  sire <- dam <- rep(NA_character_, n)
  for (i in (n_founders + 1L):n) {
    sire[i] <- ids[sample.int(n_founders / 2L, 1L)]
    dam[i] <- ids[n_founders / 2L + sample.int(n_founders / 2L, 1L)]
  }
  a <- numeric(n)
  a[seq_len(n_founders)] <- rnorm(n_founders, 0, sqrt(sigma_a2))
  for (i in (n_founders + 1L):n)
    a[i] <- 0.5 * (a[match(sire[i], ids)] + a[match(dam[i], ids)]) + rnorm(1L, 0, sqrt(0.5 * sigma_a2))
  sex <- factor(sample(c("f", "m"), n, TRUE), levels = c("f", "m"))
  y <- 10 + 1.0 * (sex == "m") + a + rnorm(n, 0, sqrt(sigma_e2))
  list(data = data.frame(id = ids, y = round(y, 6), sex = sex, stringsAsFactors = FALSE),
       pedigree = data.frame(id = ids, sire = sire, dam = dam, stringsAsFactors = FALSE))
}
DATA <- list(
  interior = simulate_animal(20261301L, 0.8),
  boundary = simulate_animal(20261302L, 1e-8))

# Repeated records on the offspring, with a litter factor and the dam (for the second-effect models).
simulate_repeated <- function(seed, sigma_a2 = 0.8, sigma_pe2 = 0.5, sigma_c2 = 0.5, sigma_e2 = 0.6, n_rep = 2L) {
  base <- simulate_animal(seed, sigma_a2)
  ped <- base$pedigree; n <- nrow(ped)
  set.seed(seed + 1L)
  kids <- ped$id[!is.na(ped$dam)]
  litter <- sample(sprintf("L%d", 1:6), length(kids), TRUE); names(litter) <- kids
  lit_eff <- rnorm(6, 0, sqrt(sigma_c2)); names(lit_eff) <- sprintf("L%d", 1:6)
  pe <- rnorm(length(kids), 0, sqrt(sigma_pe2)); names(pe) <- kids
  a <- (base$data$y - 10 - 1.0 * (base$data$sex == "m")); names(a) <- base$data$id  # includes noise; fine as a signal
  rows <- do.call(rbind, lapply(kids, function(k) data.frame(id = k, sex = base$data$sex[match(k, base$data$id)],
    litter = litter[[k]], dam = ped$dam[match(k, ped$id)], stringsAsFactors = FALSE)[rep(1L, n_rep), ]))
  rows$y <- round(10 + 1.0 * (rows$sex == "m") + 0.7 * a[rows$id] + pe[rows$id] + lit_eff[rows$litter] + rnorm(nrow(rows), 0, sqrt(sigma_e2)), 6)
  rows <- rows[, c("id", "y", "sex", "litter", "dam")]
  rownames(rows) <- NULL
  list(data = rows, pedigree = ped)
}
DATA$rep <- simulate_repeated(20261303L)
DATA$rep_boundary <- simulate_repeated(20261304L, sigma_pe2 = 1e-8, sigma_c2 = 1e-8)

# Marker data for the relationship routes: 30 animals, 80 markers, a kernel, its inverse.
simulate_genomic <- function(seed, sigma_a2 = 0.8, n = 30L, m = 80L) {
  set.seed(seed)
  ids <- sprintf("g%03d", seq_len(n))
  M <- matrix(rbinom(n * m, 2L, 0.4), n, m, dimnames = list(ids, sprintf("m%03d", seq_len(m))))
  p <- colMeans(M) / 2
  W <- sweep(M, 2, 2 * p)
  K <- tcrossprod(W) / (2 * sum(p * (1 - p))) + 0.01 * diag(n)
  dimnames(K) <- list(ids, ids)
  u <- drop(t(chol(K)) %*% rnorm(n)) * sqrt(sigma_a2)
  sex <- factor(sample(c("f", "m"), n, TRUE), levels = c("f", "m"))
  y <- round(10 + 1.0 * (sex == "m") + u + rnorm(n, 0, sqrt(0.6)), 6)
  Q <- solve(K); dimnames(Q) <- list(ids, ids)
  list(data = data.frame(id = ids, y = y, sex = sex, stringsAsFactors = FALSE), pedigree = NULL,
       extra = list(mrk = M, Kmat = K, Qmat = Q, Ginv = Q, Hinv = Q))
}
DATA$gen <- simulate_genomic(20261305L)
DATA$gen_h0 <- simulate_genomic(20261306L, sigma_a2 = 1e-8)

# Pedigree data with metafounder groups and markers for the genotyped animals.
DATA$ss <- local({
  d <- DATA$interior; ids <- d$pedigree$id
  geno <- ids[21:40]
  set.seed(20261307L)
  M <- matrix(rbinom(length(geno) * 60L, 2L, 0.4), length(geno), 60L, dimnames = list(geno, sprintf("m%03d", 1:60)))
  mf <- ifelse(is.na(d$pedigree$dam), "base", ""); names(mf) <- ids
  d$extra <- list(M = M, mf_group = mf, Gamma = matrix(0.25, 1, 1, dimnames = list("base", "base")))
  d
})

CASES <- list()
add_case <- function(target, case, data, control, formula = "y ~ sex + animal(1 | id, pedigree = ped)",
                     family = "gaussian", REML = TRUE) {
  CASES[[paste(target, case, sep = "/")]] <<- list(target = target, case = case, data = data,
    control = control, formula = formula, family = family, REML = REML)
}
ctl <- function(engine = "julia", target = NULL, se_method = NULL, ...) {
  ec <- list(...); if (!is.null(target)) ec <- c(list(target = target), ec)
  c(list(engine = engine), if (!is.null(se_method)) list(se_method = se_method), list(engine_control = ec))
}

# --- group 1: animal-model routes ---------------------------------------------------------
add_case("fit_animal_model", "interior", "interior", ctl("julia", "fit_animal_model"))
add_case("fit_animal_model", "boundary", "boundary", ctl("julia", "fit_animal_model"))
add_case("fit_animal_model", "skip_pev", "interior", ctl("julia", "fit_animal_model", skip_pev_reliability = TRUE))
add_case("fit_animal_model", "iterations_refused", "interior", ctl("julia", "fit_animal_model", iterations = 1L))
add_case("fit_animal_model", "reml_false_refused", "interior", ctl("julia", "fit_animal_model"), REML = FALSE)
for (tg in c("sparse_reml", "ai_reml")) {
  add_case(tg, "interior", "interior", ctl("julia", tg))
  add_case(tg, "boundary", "boundary", ctl("julia", tg))
  add_case(tg, "iterations_1", "interior", ctl("julia", tg, iterations = 1L))
  add_case(tg, "se_observed", "interior", ctl("julia", tg, se_method = "observed"))
  add_case(tg, "bad_key", "interior", ctl("julia", tg, max_dense_cells = 1000))
}
add_case("ai_reml", "em_warmup", "interior", ctl("julia", "ai_reml", em_warmup = 2L))
add_case("fit", "interior", "interior", ctl("fit"))
add_case("fit", "boundary", "boundary", ctl("fit"))
add_case("fit", "iterations_1", "interior", ctl("fit", iterations = 1L))
add_case("fit", "se_observed", "interior", ctl("fit", se_method = "observed"))
add_case("fit", "target_refused", "interior", ctl("fit", target = "ai_reml"))

# --- group 2: repeatability, two_effect ---------------------------------------------------------
F_PE <- "y ~ sex + animal(1 | id, pedigree = ped) + permanent(1 | id)"
add_case("repeatability", "interior", "rep", ctl("julia", "repeatability"), formula = F_PE)
add_case("repeatability", "boundary", "rep_boundary", ctl("julia", "repeatability"), formula = F_PE)
add_case("repeatability", "iterations_1", "rep", ctl("julia", "repeatability", iterations = 1L), formula = F_PE)
add_case("repeatability", "auto", "rep", ctl("julia", "repeatability", scale_method = "auto"), formula = F_PE)
add_case("repeatability", "auto_se_observed", "rep", ctl("julia", "repeatability", scale_method = "auto", se_method = "observed"), formula = F_PE)
add_case("repeatability", "auto_initial_warns", "rep", ctl("julia", "repeatability", scale_method = "auto", initial = c(sigma_a2 = 1, sigma_pe2 = 1, sigma_e2 = 1)), formula = F_PE)
add_case("repeatability", "bad_key", "rep", ctl("julia", "repeatability", em_warmup = 1L), formula = F_PE)
add_case("repeatability", "bad_initial", "rep", ctl("julia", "repeatability", initial = c(sigma_a2 = 1, sigma_e2 = 1)), formula = F_PE)
F_CE <- "y ~ sex + animal(1 | id, pedigree = ped) + common_env(1 | litter)"
F_MAT <- "y ~ sex + animal(1 | id, pedigree = ped) + maternal_genetic(1 | dam)"
add_case("two_effect", "common_env", "rep", ctl("julia", "two_effect"), formula = F_CE)
add_case("two_effect", "common_env_boundary", "rep_boundary", ctl("julia", "two_effect"), formula = F_CE)
add_case("two_effect", "iterations_1", "rep", ctl("julia", "two_effect", iterations = 1L), formula = F_CE)
add_case("two_effect", "maternal", "rep", ctl("julia", "two_effect"), formula = F_MAT)
add_case("two_effect", "bad_key", "rep", ctl("julia", "two_effect", scale_method = "auto"), formula = F_CE)
add_case("two_effect", "bad_initial", "rep", ctl("julia", "two_effect", initial = c(sigma_a2 = -1, sigma_c2 = 1, sigma_e2 = 1)), formula = F_CE)

# --- group 2b: multi_effect, direct_maternal (payload v2) ---------------------------------------
F_IID <- "y ~ sex + animal(1 | id, pedigree = ped) + (1 | litter)"
add_case("multi_effect", "interior", "rep", ctl("julia", "multi_effect"), formula = F_IID)
add_case("multi_effect", "boundary", "rep_boundary", ctl("julia", "multi_effect"), formula = F_IID)
F_IID2 <- "y ~ sex + animal(1 | id, pedigree = ped) + (1 | litter) + (1 | dam)"
add_case("multi_effect", "iterations_1", "rep", ctl("julia", "multi_effect", iterations = 1L), formula = F_IID2)
add_case("multi_effect", "iterations_refused_by_engine", "rep", ctl("julia", "multi_effect", iterations = 5L), formula = F_IID)
add_case("multi_effect", "auto", "rep", ctl("julia", "multi_effect", scale_method = "auto"), formula = F_IID)
add_case("multi_effect", "initial", "rep", ctl("julia", "multi_effect", initial = c(0.5, 0.5, 0.5, 0.5)), formula = F_IID2)
add_case("multi_effect", "bad_key", "rep", ctl("julia", "multi_effect", max_dense_cells = 10), formula = F_IID)
add_case("multi_effect", "bad_initial", "rep", ctl("julia", "multi_effect", initial = c(1, 1)), formula = F_IID2)
add_case("direct_maternal", "interior", "rep", ctl("julia", "direct_maternal"), formula = F_MAT)
add_case("direct_maternal", "boundary", "rep_boundary", ctl("julia", "direct_maternal"), formula = F_MAT)
add_case("direct_maternal", "iterations_1", "rep", ctl("julia", "direct_maternal", iterations = 1L), formula = F_MAT)
add_case("direct_maternal", "bad_key", "rep", ctl("julia", "direct_maternal", scale_method = "auto"), formula = F_MAT)

# --- group 3: relationship targets -------------------------------------------------------------
F_GM <- "y ~ sex + genomic(1 | id, markers = mrk)"
F_GG <- "y ~ sex + genomic(1 | id, Ginv = Ginv)"
add_case("genomic", "markers_interior", "gen", ctl("julia", "genomic"), formula = F_GM)
add_case("genomic", "markers_boundary", "gen_h0", ctl("julia", "genomic"), formula = F_GM)
add_case("genomic", "ginv_interior", "gen", ctl("julia", "genomic"), formula = F_GG)
add_case("genomic", "iterations_1", "gen", ctl("julia", "genomic", iterations = 1L), formula = F_GG)
add_case("genomic", "se_observed", "gen", ctl("julia", "genomic", se_method = "observed"), formula = F_GG)
add_case("genomic", "bad_key", "gen", ctl("julia", "genomic", skip_pev_reliability = TRUE), formula = F_GG)
add_case("relmat", "interior", "gen", ctl("julia", "relmat"), formula = "y ~ sex + relmat(1 | id, K = Kmat)")
add_case("relmat", "boundary", "gen_h0", ctl("julia", "relmat"), formula = "y ~ sex + relmat(1 | id, K = Kmat)")
add_case("relmat", "se_observed", "gen", ctl("julia", "relmat", se_method = "observed"), formula = "y ~ sex + relmat(1 | id, K = Kmat)")
add_case("relmat", "bad_key", "gen", ctl("julia", "relmat", em_warmup = 1L), formula = "y ~ sex + relmat(1 | id, K = Kmat)")
add_case("precision", "interior", "gen", ctl("julia", "precision"), formula = "y ~ sex + precision(1 | id, Q = Qmat)")
add_case("precision", "iterations_1", "gen", ctl("julia", "precision", iterations = 1L), formula = "y ~ sex + precision(1 | id, Q = Qmat)")
add_case("single_step", "interior", "gen", ctl("julia", "single_step"), formula = "y ~ sex + single_step(1 | id, Hinv = Hinv)")
add_case("single_step", "bad_key", "gen", ctl("julia", "single_step", variance_components = c(sigma_a2 = 1, sigma_e2 = 1)), formula = "y ~ sex + single_step(1 | id, Hinv = Hinv)")

# --- group 3b: supplied-variance and construction routes ---------------------------------------------
VC <- c(sigma_a2 = 0.8, sigma_e2 = 0.6)
add_case("henderson_mme", "interior", "interior", ctl("julia", "henderson_mme", variance_components = VC))
add_case("henderson_mme", "ml_allowed", "interior", ctl("julia", "henderson_mme", variance_components = VC), REML = FALSE)
add_case("henderson_mme", "missing_variances", "interior", ctl("julia", "henderson_mme"))
add_case("henderson_mme", "bad_variances", "interior", ctl("julia", "henderson_mme", variance_components = c(sigma_a2 = -1, sigma_e2 = 1)))
add_case("henderson_mme", "bad_key", "interior", ctl("julia", "henderson_mme", initial = VC))
F_MF <- "y ~ sex + metafounder(1 | id, pedigree = ped, group = mf_group, Gamma = Gamma)"
add_case("metafounder", "interior", "ss", ctl("julia", "metafounder", variance_components = VC), formula = F_MF)
add_case("metafounder", "bad_key", "ss", ctl("julia", "metafounder", iterations = 5L), formula = F_MF)
F_SC <- "y ~ sex + single_step(1 | id, pedigree = ped, markers = M)"
add_case("single_step_construct", "interior", "ss", ctl("julia", "single_step_construct"), formula = F_SC)
add_case("single_step_construct", "iterations_1", "ss", ctl("julia", "single_step_construct", iterations = 1L), formula = F_SC)
add_case("single_step_construct", "bad_key", "ss", ctl("julia", "single_step_construct", em_warmup = 1L), formula = F_SC)
F_MS <- "y ~ sex + single_step(1 | id, pedigree = ped, markers = M, group = mf_group, Gamma = Gamma)"
add_case("metafounder_single_step", "interior", "ss", ctl("julia", "metafounder_single_step"), formula = F_MS)
add_case("snp_blup", "supplied", "gen", ctl("julia", "snp_blup", variance_components = c(sigma_g2 = 0.8, sigma_e2 = 0.6)), formula = F_GM)
add_case("snp_blup", "reml", "gen", ctl("julia", "snp_blup"), formula = F_GM)
add_case("snp_blup", "reml_ml_refused", "gen", ctl("julia", "snp_blup"), formula = F_GM, REML = FALSE)
add_case("snp_blup", "bad_key", "gen", ctl("julia", "snp_blup", iterations = 5L), formula = F_GM)
add_case("snp_blup", "bad_variance_names", "gen", ctl("julia", "snp_blup", variance_components = c(sigma_a2 = 1, sigma_e2 = 1)), formula = F_GM)

# ---- run -------------------------------------------------------------------------------------
payload_js <- function(p) {
  p <- unclass(p)
  p <- p[!vapply(p, is.null, NA)]
  p$relationship_provenance <- NULL
  compact(val_js(p))
}
# Keep the files small: drop descriptive fields the Julia test does not read.
compact <- function(x) {
  if (!is.list(x)) return(x)
  if (identical(x[["kind"]], "object")) return(x)
  drop <- c("extra_attrs", "length", "row_names_automatic", "row_names", "levels", "class", "dimnames", "dimnames_names", "rownames", "colnames")
  if (!is.null(names(x)) && !is.null(x[["kind"]])) x <- x[setdiff(names(x), drop)]
  lapply(x, compact)
}
# to_js drops the names of a named numeric vector; write it as a named list so `initial` keeps them.
jsonable <- function(x) {
  if (is.list(x)) return(lapply(x, jsonable))
  if (is.atomic(x) && !is.null(names(x)) && length(x) > 1L) return(as.list(x))
  x
}
run_case <- function(cs) {
  ds <- DATA[[cs$data]]
  env <- new.env(parent = globalenv()); env$ped <- ds$pedigree
  for (nm in names(ds$extra)) assign(nm, ds$extra[[nm]], envir = env)
  f <- stats::as.formula(cs$formula, env = env)
  ctrl <- do.call(hs_control, c(
    list(engine = cs$control$engine, engine_control = cs$control$engine_control),
    if (!is.null(cs$control$se_method)) list(se_method = cs$control$se_method)))
  res <- capture(hsquared(f, ds$data, family = stats::gaussian(), REML = cs$REML, control = ctrl))
  # the dataset holds every column; the formula picks what it needs
  inputs <- list(target = cs$target, case = cs$case, formula = cs$formula, REML = cs$REML,
    control = jsonable(cs$control))
  ans <- list(outcome = if (res$ok) "fit" else "refused", warnings = res$warnings, messages = res$messages)
  if (res$ok) {
    ans$spec <- compact(val_js(res$value$spec))
    ans$result <- compact(val_js(res$value$result))
    inputs$payload <- payload_js(res$value$payload)
  } else {
    ans$error <- res$error
    # The payload R would have sent, so Julia can be asked the same question.
    sp <- hs_build_model_spec(f, ds$data, family = stats::gaussian(), REML = TRUE, allow_families = "gaussian")
    inputs$payload <- payload_js(hs_build_bridge_payload(sp))
  }
  list(inputs = inputs, answers = ans)
}

targets <- unique(vapply(CASES, `[[`, "", "target"))
if (length(only)) targets <- intersect(targets, only)
for (tg in targets) {
  cs <- Filter(function(z) z$target == tg, CASES)
  ins <- list(); ans <- list(); payloads <- list()
  for (nm in names(cs)) {
    o <- run_case(cs[[nm]])
    # the payload R sent depends on data and formula only: store it once and refer to it
    key <- paste(cs[[nm]]$data, substr(digest::digest(paste(cs[[nm]]$formula, cs[[nm]]$REML), algo = "md5"), 1, 8), sep = "_")
    if (is.null(payloads[[key]])) payloads[[key]] <- o$inputs$payload
    o$inputs$payload <- NULL; o$inputs$payload_ref <- key
    ins[[cs[[nm]]$case]] <- o$inputs; ans[[cs[[nm]]$case]] <- o$answers
    cat(sprintf("%-40s %s\n", nm, o$answers$outcome))
  }
  write_fixture(file.path(outdir, paste0(tg, ".json")), hdr, list(payloads = payloads, cases = ins), ans)
}
