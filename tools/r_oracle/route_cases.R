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

# Multivariate data on the same pedigree: t traits with a genetic covariance G and a residual R.
simulate_mv <- function(seed, G, R, n = 40L, n_founders = 12L, na_rows = integer(), reps = 1L, PE = NULL) {
  base <- simulate_animal(seed, 1, n = n, n_founders = n_founders)
  ped <- base$pedigree; ids <- ped$id; tt <- ncol(G)
  set.seed(seed + 7L)
  LG <- t(chol(G)); LR <- t(chol(R))
  a <- matrix(0, n, tt)
  for (i in seq_len(n)) {
    if (i <= n_founders) a[i, ] <- LG %*% rnorm(tt)
    else a[i, ] <- 0.5 * (a[match(ped$sire[i], ids), ] + a[match(ped$dam[i], ids), ]) + sqrt(0.5) * (LG %*% rnorm(tt))
  }
  sex <- base$data$sex
  idx <- rep(seq_len(n), each = reps)
  pe <- if (is.null(PE)) matrix(0, n, tt) else t(apply(matrix(rnorm(n * tt), n, tt), 1, function(z) t(chol(PE)) %*% z))
  Y <- sapply(seq_len(tt), function(k) 10 + 0.5 * k * (sex[idx] == "m") + a[idx, k] + pe[idx, k] + (LR %*% t(matrix(rnorm(length(idx) * tt), length(idx), tt)))[k, ])
  Y <- round(matrix(Y, length(idx), tt), 6)
  for (r in na_rows) Y[r, tt] <- NA
  d <- data.frame(id = ids[idx], sex = sex[idx], stringsAsFactors = FALSE)
  for (k in seq_len(tt)) d[[paste0("t", k)]] <- Y[, k]
  list(data = d, pedigree = ped)
}
G2 <- matrix(c(0.8, 0.4, 0.4, 0.6), 2); R2 <- matrix(c(0.6, 0.1, 0.1, 0.5), 2)
# The SEs come from finite differences with a step relative to each component. Small estimated components (below
# about 0.05) make that step tiny and the SEs round-off limited, so Julia 1.10 and 1.13 disagree at 1e-4 relative.
# These data are simulated with a strong genetic part (all estimated components above 0.3) so the SEs are stable.
G2s <- matrix(c(1.6, 0.9, 0.9, 1.3), 2); R2s <- matrix(c(0.5, 0.1, 0.1, 0.4), 2)
DATA$mv <- simulate_mv(20261401L, G2s, R2s, n = 50L, n_founders = 16L)
DATA$mv_na <- simulate_mv(20261402L, G2s, R2s, n = 50L, n_founders = 16L, na_rows = c(3L, 17L, 30L))
DATA$mv_boundary <- simulate_mv(20261507L, diag(c(1e-8, 1e-8)), R2)   # trait 1 genetic variance estimated at exactly 0
DATA$mv4 <- simulate_mv(20261404L, 0.6 * (matrix(0.5, 4, 4) + diag(0.5, 4)) + diag(c(0.3, 0.2, 0.4, 0.3)), 0.5 * diag(4) + 0.1, n = 60L, n_founders = 20L)

# Repeated multivariate records (3 per animal) with a permanent-environment covariance.
DATA$mvr <- simulate_mv(20261802L, G2, R2, reps = 3L, PE = matrix(c(0.5, 0.2, 0.2, 0.4), 2))
DATA$mvr_boundary <- simulate_mv(20261702L, G2, R2, reps = 3L, PE = diag(c(1e-8, 1e-8)))
DATA$mvr_na <- simulate_mv(20261703L, G2, R2, reps = 3L, PE = matrix(c(0.5, 0.2, 0.2, 0.4), 2), na_rows = c(4L, 50L, 77L))

# Random-regression data: each animal measured at four ages; intercept and slope both vary genetically.
simulate_rr <- function(seed, K = matrix(c(0.8, 0.2, 0.2, 0.3), 2), sigma_e2 = 0.5, scale = 1, n = 40L, n_founders = 12L, reps = 3L) {
  base <- simulate_animal(seed, 1, n = n, n_founders = n_founders)
  ped <- base$pedigree; ids <- ped$id
  set.seed(seed + 11L)
  LK <- t(chol(K)); a <- matrix(0, n, 2)
  for (i in seq_len(n)) {
    if (i <= n_founders) a[i, ] <- LK %*% rnorm(2)
    else a[i, ] <- 0.5 * (a[match(ped$sire[i], ids), ] + a[match(ped$dam[i], ids), ]) + sqrt(0.5) * (LK %*% rnorm(2))
  }
  idx <- rep(seq_len(n), each = reps)
  age <- rep(seq_len(reps), n) + round(runif(n * reps, -0.2, 0.2), 2)
  tt <- 2 * (age - min(age)) / (max(age) - min(age)) - 1
  y <- scale * (10 + 0.5 * (base$data$sex[idx] == "m") + 0.4 * age + a[idx, 1] * sqrt(1 / 2) + a[idx, 2] * sqrt(3 / 2) * tt + rnorm(n * reps, 0, sqrt(sigma_e2)))
  list(data = data.frame(id = ids[idx], sex = base$data$sex[idx], age = age, y = round(y, 6), stringsAsFactors = FALSE), pedigree = ped)
}
DATA$rr <- simulate_rr(20261901L)
DATA$rr_scaled <- simulate_rr(20261901L, scale = 1000)
DATA$rr_boundary <- simulate_rr(20261903L, K = diag(c(1e-8, 1e-8)))

# Three Poisson traits on every pedigree animal, driven by two genetic factors.
simulate_counts <- function(seed, n = 40L, n_founders = 12L) {
  base <- simulate_animal(seed, 1, n = n, n_founders = n_founders)
  ped <- base$pedigree; ids <- ped$id
  set.seed(seed + 5L)
  L <- matrix(c(0.7, 0.5, 0.3, 0.0, 0.4, 0.5), 3, 2)
  f <- matrix(0, n, 2)
  for (i in seq_len(n)) f[i, ] <- if (i <= n_founders) rnorm(2) else 0.5 * (f[match(ped$sire[i], ids), ] + f[match(ped$dam[i], ids), ]) + sqrt(0.5) * rnorm(2)
  eta <- sweep(f %*% t(L), 2, c(1.2, 0.8, 1.0), "+")
  d <- data.frame(id = ids, sex = base$data$sex, c1 = rpois(n, exp(eta[, 1])), c2 = rpois(n, exp(eta[, 2])), c3 = rpois(n, exp(eta[, 3])), stringsAsFactors = FALSE)
  list(data = d, pedigree = ped)
}
DATA$gl <- simulate_counts(20262001L)
DATA$gl_zero <- local({ d <- DATA$gl; d$data$c3 <- 0L; d })
DATA$gl_rep <- local({ d <- DATA$gl; d$data <- rbind(d$data, d$data[1:10, ]); d })

# Count, binary and binomial responses on the pedigree animals (latent additive effect, intercept only).
simulate_ng <- function(seed, sigma_a2 = 0.8, n = 60L, n_founders = 16L) {
  base <- simulate_animal(seed, 1, n = n, n_founders = n_founders)
  ped <- base$pedigree; ids <- ped$id
  set.seed(seed + 3L)
  a <- numeric(n)
  for (i in seq_len(n)) a[i] <- if (i <= n_founders) rnorm(1, 0, sqrt(sigma_a2)) else 0.5 * (a[match(ped$sire[i], ids)] + a[match(ped$dam[i], ids)]) + rnorm(1, 0, sqrt(0.5 * sigma_a2))
  nt <- sample(4:8, n, TRUE)
  p <- plogis(0.3 + a)
  s2 <- rbinom(n, nt, p)
  d <- data.frame(id = ids, sex = base$data$sex, y = rpois(n, exp(0.8 + a)), b = rbinom(n, 1, p),
                  s = rbinom(n, 6, p), f = 0L, s2 = s2, f2 = nt - s2, stringsAsFactors = FALSE)
  d$f <- 6L - d$s
  list(data = d, pedigree = ped)
}
DATA$ng <- simulate_ng(20262101L)
DATA$ng_big <- simulate_ng(20262103L, sigma_a2 = 1.5, n = 150L, n_founders = 40L)
DATA$ng_boundary <- simulate_ng(20262102L, sigma_a2 = 1e-8)

# Direct-maternal data with a real maternal-genetic effect: 8 sires, 24 dams, many offspring per dam, so the
# direct, maternal and covariance parts all have curvature (the repeated-record data above leave the covariance flat).
simulate_dm <- function(seed, n_sire = 6L, n_dam = 14L, per_dam = 5L, sa = 0.8, sm = 0.5, rdm = -0.3, se = 0.6) {
  set.seed(seed)
  nf <- n_sire + n_dam; nk <- n_dam * per_dam; n <- nf + nk
  ids <- sprintf("a%03d", seq_len(n))
  sire <- dam <- rep(NA_character_, n)
  par <- rep(seq_len(n_dam), each = per_dam)
  sire[(nf + 1L):n] <- ids[sample.int(n_sire, nk, TRUE)]
  dam[(nf + 1L):n] <- ids[n_sire + par]
  Gm <- matrix(c(sa, rdm * sqrt(sa * sm), rdm * sqrt(sa * sm), sm), 2)
  Lg <- t(chol(Gm)); A <- M <- numeric(n)
  for (i in seq_len(n)) {
    if (i <= nf) { v <- Lg %*% rnorm(2) }
    else { v <- 0.5 * c(A[match(sire[i], ids)] + A[match(dam[i], ids)], M[match(sire[i], ids)] + M[match(dam[i], ids)]) + sqrt(0.5) * Lg %*% rnorm(2) }
    A[i] <- v[1]; M[i] <- v[2]
  }
  sex <- factor(sample(c("f", "m"), n, TRUE), levels = c("f", "m"))
  y <- 10 + 1.0 * (sex == "m") + A + ifelse(is.na(dam), 0, M[match(dam, ids)]) + rnorm(n, 0, sqrt(se))
  list(data = data.frame(id = ids, y = round(y, 6), sex = sex, dam = ifelse(is.na(dam), ids[n_sire + 1L], dam), stringsAsFactors = FALSE),
       pedigree = data.frame(id = ids, sire = sire, dam = dam, stringsAsFactors = FALSE))
}
DATA$dm <- simulate_dm(20262201L)
DATA$dm_boundary <- simulate_dm(20262202L, sm = 1e-8, rdm = 0)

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
add_case("direct_maternal", "interior", "dm", ctl("julia", "direct_maternal"), formula = F_MAT)
add_case("direct_maternal", "boundary", "dm_boundary", ctl("julia", "direct_maternal"), formula = F_MAT)
# The start value carries a clearly non-zero direct-maternal covariance: the engine's finite-difference step is
# relative to each component, so a start near zero (the default) makes the covariance step tiny and the SEs
# round-off limited (1e-2 relative, differs between Julia 1.10 and 1.13).
add_case("direct_maternal", "iterations_1", "dm", ctl("julia", "direct_maternal", iterations = 1L, initial = list(G_dm = matrix(c(0.8, -0.2, -0.2, 0.5), 2), sigma_e2 = 0.6)), formula = F_MAT)
add_case("direct_maternal", "bad_key", "rep", ctl("julia", "direct_maternal", scale_method = "auto"), formula = F_MAT)

# --- group 3: relationship targets -------------------------------------------------------------
F_GM <- "y ~ sex + genomic(1 | id, markers = mrk)"
F_GG <- "y ~ sex + genomic(1 | id, Ginv = Ginv)"
add_case("genomic", "markers_interior", "gen", ctl("julia", "genomic"), formula = F_GM)
add_case("genomic", "markers_boundary", "gen_h0", ctl("julia", "genomic"), formula = F_GM)
add_case("genomic", "ginv_interior", "gen", ctl("julia", "genomic"), formula = F_GG)
add_case("genomic", "iterations_1", "gen", ctl("julia", "genomic", iterations = 1L), formula = F_GG)
add_case("genomic", "se_observed", "gen", ctl("julia", "genomic", se_method = "observed"), formula = F_GG)
# genomic_solver (hsquared#399): spectral is the default for these eligible fits; iterations_1
# above selects AI-REML by supplying an AI-REML control, and these two name the solver.
add_case("genomic", "solver_ai_reml", "gen", ctl("julia", "genomic", genomic_solver = "ai_reml"), formula = F_GM)
add_case("genomic", "solver_spectral_iterations", "gen", ctl("julia", "genomic", genomic_solver = "spectral", iterations = 50L), formula = F_GG)
add_case("genomic", "bad_solver", "gen", ctl("julia", "genomic", genomic_solver = "dense"), formula = F_GG)
add_case("genomic", "bad_key", "gen", ctl("julia", "genomic", skip_pev_reliability = TRUE), formula = F_GG)
add_case("relmat", "interior", "gen", ctl("julia", "relmat"), formula = "y ~ sex + relmat(1 | id, K = Kmat)")
add_case("relmat", "boundary", "gen_h0", ctl("julia", "relmat"), formula = "y ~ sex + relmat(1 | id, K = Kmat)")
add_case("relmat", "se_observed", "gen", ctl("julia", "relmat", se_method = "observed"), formula = "y ~ sex + relmat(1 | id, K = Kmat)")
add_case("relmat", "bad_key", "gen", ctl("julia", "relmat", em_warmup = 1L), formula = "y ~ sex + relmat(1 | id, K = Kmat)")
add_case("precision", "interior", "gen", ctl("julia", "precision"), formula = "y ~ sex + precision(1 | id, Q = Qmat)")
add_case("precision", "iterations_1", "gen", ctl("julia", "precision", iterations = 1L), formula = "y ~ sex + precision(1 | id, Q = Qmat)")
add_case("precision", "bad_key", "gen", ctl("julia", "precision", em_warmup = 1L), formula = "y ~ sex + precision(1 | id, Q = Qmat)")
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
# 20 genotyped animals and 60 markers give a rank-19 G; with the default ridge = 0 its inverse is rounding noise
# (cond(G) ~ 1e17, smallest eigenvalue +/-1e-16 depending on the OpenBLAS build), and the fit then differs by up to 0.27
# between Julia 1.10 and 1.13. A small ridge makes G invertible, so the answer is a property of the data.
F_SC <- "y ~ sex + single_step(1 | id, pedigree = ped, markers = M, ridge = 0.05)"
add_case("single_step_construct", "interior", "ss", ctl("julia", "single_step_construct"), formula = F_SC)
add_case("single_step_construct", "iterations_1", "ss", ctl("julia", "single_step_construct", iterations = 1L), formula = F_SC)
add_case("single_step_construct", "bad_key", "ss", ctl("julia", "single_step_construct", em_warmup = 1L), formula = F_SC)
F_MS <- "y ~ sex + single_step(1 | id, pedigree = ped, markers = M, ridge = 0.05, group = mf_group, Gamma = Gamma)"
add_case("metafounder_single_step", "interior", "ss", ctl("julia", "metafounder_single_step"), formula = F_MS)
add_case("metafounder_single_step", "bad_key", "ss", ctl("julia", "metafounder_single_step", em_warmup = 1L), formula = F_MS)
add_case("snp_blup", "supplied", "gen", ctl("julia", "snp_blup", variance_components = c(sigma_g2 = 0.8, sigma_e2 = 0.6)), formula = F_GM)
add_case("snp_blup", "reml", "gen", ctl("julia", "snp_blup"), formula = F_GM)
add_case("snp_blup", "reml_ml_refused", "gen", ctl("julia", "snp_blup"), formula = F_GM, REML = FALSE)
add_case("snp_blup", "bad_key", "gen", ctl("julia", "snp_blup", iterations = 5L), formula = F_GM)
add_case("snp_blup", "bad_variance_names", "gen", ctl("julia", "snp_blup", variance_components = c(sigma_a2 = 1, sigma_e2 = 1)), formula = F_GM)

# --- group 4: multivariate ------------------------------------------------------------------------
F_MV <- "cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped)"
F_MV4 <- "cbind(t1, t2, t3, t4) ~ 1 + animal(1 | id, pedigree = ped)"
add_case("multivariate", "default_fit", "mv", ctl("fit"), formula = F_MV)
add_case("multivariate", "default_fit_missing_trait", "mv_na", ctl("fit"), formula = F_MV)
add_case("multivariate", "boundary", "mv_boundary", ctl("julia", "multivariate"), formula = F_MV)
add_case("multivariate", "iterations_1", "mv", ctl("julia", "multivariate", iterations = 1L), formula = F_MV)
add_case("multivariate", "diagonal", "mv", ctl("julia", "multivariate", genetic_structure = "diagonal"), formula = F_MV)
add_case("multivariate", "initial", "mv", ctl("julia", "multivariate", initial = list(G0 = diag(2) * 0.5, R0 = diag(2) * 0.5)), formula = F_MV)
add_case("multivariate", "factor_analytic", "mv4", ctl("julia", "multivariate", genetic_structure = "factor_analytic", rank = 1L,
  julia_project = jl_project, iterations = 300L), formula = F_MV4)   # does not converge in 300 iterations; labelled so
add_case("multivariate", "fa_wrong_traits", "mv", ctl("julia", "multivariate", genetic_structure = "factor_analytic", rank = 1L,
  julia_project = jl_project), formula = F_MV)
add_case("multivariate", "fa_no_project", "mv4", ctl("julia", "multivariate", genetic_structure = "factor_analytic", rank = 1L), formula = F_MV4)
add_case("multivariate", "fa_rank_2", "mv4", ctl("julia", "multivariate", genetic_structure = "factor_analytic", rank = 2L,
  julia_project = jl_project), formula = F_MV4)
add_case("multivariate", "lowrank_refused", "mv", ctl("julia", "multivariate", genetic_structure = "lowrank"), formula = F_MV)
add_case("multivariate", "structure_unknown", "mv", ctl("julia", "multivariate", genetic_structure = "banded"), formula = F_MV)
add_case("multivariate", "rank_without_fa", "mv", ctl("julia", "multivariate", genetic_structure = "diagonal", rank = 1L), formula = F_MV)
add_case("multivariate", "structure_on_other_target", "mv", ctl("julia", "ai_reml", genetic_structure = "diagonal"), formula = F_MV)
add_case("multivariate", "bad_key", "mv", ctl("julia", "multivariate", scale_method = "auto"), formula = F_MV)
add_case("multivariate", "bad_initial", "mv", ctl("julia", "multivariate", initial = list(G0 = diag(2))), formula = F_MV)
add_case("multivariate", "bad_initial_pd", "mv", ctl("julia", "multivariate", initial = list(G0 = matrix(c(1, 2, 2, 1), 2), R0 = diag(2))), formula = F_MV)
add_case("multivariate", "univariate_target_refused", "mv", ctl("julia", "ai_reml"), formula = F_MV)
add_case("multivariate", "target_on_univariate_refused", "interior", ctl("julia", "multivariate"))
add_case("multivariate", "max_dense_cells_small", "mv", ctl("julia", "multivariate", max_dense_cells = 100), formula = F_MV)
add_case("multivariate", "fit_target_refused", "mv", ctl("fit", target = "multivariate"), formula = F_MV)

# --- group 4b: multivariate_repeatability -------------------------------------------------------------
F_MVR <- "cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped) + permanent(1 | id)"
add_case("multivariate_repeatability", "default_fit", "mvr", ctl("fit"), formula = F_MVR)
add_case("multivariate_repeatability", "boundary", "mvr_boundary", ctl("julia", "multivariate_repeatability"), formula = F_MVR)
add_case("multivariate_repeatability", "missing_trait", "mvr_na", ctl("julia", "multivariate_repeatability"), formula = F_MVR)
add_case("multivariate_repeatability", "iterations_1", "mvr", ctl("julia", "multivariate_repeatability", iterations = 1L), formula = F_MVR)
add_case("multivariate_repeatability", "bad_initial", "mvr", ctl("julia", "multivariate_repeatability", initial = list(G0 = diag(2))), formula = F_MVR)
add_case("multivariate_repeatability", "bad_key", "mvr", ctl("julia", "multivariate_repeatability", genetic_structure = "diagonal"), formula = F_MVR)
add_case("multivariate_repeatability", "bad_key_scale", "mvr", ctl("julia", "multivariate_repeatability", scale_method = "auto"), formula = F_MVR)
add_case("multivariate_repeatability", "no_permanent_refused", "mv", ctl("julia", "multivariate_repeatability"), formula = "cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped)")
add_case("multivariate_repeatability", "univariate_refused", "rep", ctl("julia", "multivariate_repeatability"), formula = "y ~ sex + animal(1 | id, pedigree = ped) + permanent(1 | id)")
add_case("multivariate_repeatability", "repeated_without_permanent_warns", "mvr", ctl("julia", "multivariate"), formula = F_MV)
add_case("multivariate_repeatability", "univariate_repeated_warns", "rep", ctl("julia", "ai_reml"), formula = "y ~ sex + animal(1 | id, pedigree = ped)")
add_case("multivariate_repeatability", "default_path_effect_refused", "rep", ctl("fit"), formula = "y ~ sex + animal(1 | id, pedigree = ped) + common_env(1 | litter)")
add_case("multivariate_repeatability", "wrong_target_closest_call", "rep", ctl("julia", "ai_reml"), formula = "y ~ sex + animal(1 | id, pedigree = ped) + maternal_genetic(1 | dam)")

# --- group 5: random_regression ----------------------------------------------------------------------
F_RR <- "y ~ sex + animal(rr(age, order = 2) | id, pedigree = ped)"
add_case("random_regression", "interior", "rr", ctl("julia", "random_regression"), formula = F_RR)
add_case("random_regression", "boundary", "rr_boundary", ctl("julia", "random_regression"), formula = F_RR)
add_case("random_regression", "iterations_1", "rr", ctl("julia", "random_regression", iterations = 1L), formula = F_RR)
add_case("random_regression", "response_scale_warns", "rr_scaled", ctl("julia", "random_regression"), formula = F_RR)
add_case("random_regression", "bad_key", "rr", ctl("julia", "random_regression", initial = c(sigma_a2 = 1, sigma_e2 = 1)), formula = F_RR)
add_case("random_regression", "bad_iterations", "rr", ctl("julia", "random_regression", iterations = 0L), formula = F_RR)
add_case("random_regression", "wrong_target_refused", "rr", ctl("julia", "ai_reml"), formula = F_RR)
add_case("random_regression", "default_path_refused", "rr", ctl("fit"), formula = F_RR)
add_case("random_regression", "target_without_rr_refused", "interior", ctl("julia", "random_regression"))

# --- group 6: genetic_gllvm ----------------------------------------------------------------------------
F_GL <- "cbind(c1, c2, c3) ~ 1 + animal(1 | id, pedigree = ped)"
GLC <- list(genetic_structure = "lowrank", rank = 2L, experimental_gllvm = TRUE, julia_project = jl_project)
glc <- function(..., drop = NULL) { a <- modifyList(GLC, list(...)); a[drop] <- NULL; do.call(ctl, c(list("julia", "genetic_gllvm"), a)) }
add_case("genetic_gllvm", "interior", "gl", glc(), formula = F_GL, family = "poisson")
add_case("genetic_gllvm", "iterations_1", "gl", glc(iterations = 1L), formula = F_GL, family = "poisson")
add_case("genetic_gllvm", "missing_opt_in_refused", "gl", glc(drop = "experimental_gllvm"), formula = F_GL, family = "poisson")
add_case("genetic_gllvm", "no_project_refused", "gl", glc(drop = "julia_project"), formula = F_GL, family = "poisson")
add_case("genetic_gllvm", "rank_3_refused", "gl", glc(rank = 3L), formula = F_GL, family = "poisson")
add_case("genetic_gllvm", "bad_key", "gl", glc(initial = c(sigma_a2 = 1, sigma_e2 = 1)), formula = F_GL, family = "poisson")
add_case("genetic_gllvm", "fixed_effect_refused", "gl", glc(), formula = "cbind(c1, c2, c3) ~ sex + animal(1 | id, pedigree = ped)", family = "poisson")
add_case("genetic_gllvm", "two_traits_refused", "gl", glc(), formula = "cbind(c1, c2) ~ 1 + animal(1 | id, pedigree = ped)", family = "poisson")
add_case("genetic_gllvm", "all_zero_trait_refused", "gl_zero", glc(), formula = F_GL, family = "poisson")
add_case("genetic_gllvm", "repeated_rows_refused", "gl_rep", glc(), formula = F_GL, family = "poisson")
add_case("genetic_gllvm", "fit_engine_refused", "gl", ctl("fit", target = "genetic_gllvm"), formula = F_GL, family = "poisson")

# --- group 7: nongaussian ------------------------------------------------------------------------------
NG <- function(f, ...) ctl("julia", "nongaussian", ...)
F_P <- "y ~ 1 + animal(1 | id, pedigree = ped)"
F_B <- "b ~ 1 + animal(1 | id, pedigree = ped)"
F_N <- "cbind(s, f) ~ 1 + animal(1 | id, pedigree = ped)"
F_NV <- "cbind(s2, f2) ~ 1 + animal(1 | id, pedigree = ped)"
add_case("nongaussian", "poisson", "ng", NG(), formula = F_P, family = "poisson")
add_case("nongaussian", "poisson_variational", "ng", NG(marginal = "variational"), formula = F_P, family = "poisson")
add_case("nongaussian", "poisson_alias_va", "ng", NG(marginal = "VA"), formula = F_P, family = "poisson")
add_case("nongaussian", "poisson_initial", "ng", NG(initial = list(sigma_a2 = 0.5)), formula = F_P, family = "poisson")
add_case("nongaussian", "poisson_restart_check", "ng", NG(restart_check = TRUE), formula = F_P, family = "poisson")
add_case("nongaussian", "poisson_boundary_refused", "ng_boundary", NG(), formula = F_P, family = "poisson")
add_case("nongaussian", "poisson_iterations_1_refused", "ng", NG(iterations = 1L), formula = F_P, family = "poisson")
add_case("nongaussian", "bernoulli", "ng_big", NG(), formula = F_B, family = "binomial")
add_case("nongaussian", "bernoulli_boundary_refused", "ng", NG(), formula = F_B, family = "binomial")
add_case("nongaussian", "binomial_common_trials", "ng", NG(), formula = F_N, family = "binomial")
add_case("nongaussian", "binomial_varying_trials", "ng", NG(), formula = F_NV, family = "binomial")
add_case("nongaussian", "binomial_varying_variational", "ng", NG(marginal = "variational"), formula = F_NV, family = "binomial")
add_case("nongaussian", "bad_marginal", "ng", NG(marginal = "pql"), formula = F_P, family = "poisson")
add_case("nongaussian", "bad_initial", "ng", NG(initial = list(sigma_e2 = 1)), formula = F_P, family = "poisson")
add_case("nongaussian", "bad_initial_value", "ng", NG(initial = list(sigma_a2 = -1)), formula = F_P, family = "poisson")
add_case("nongaussian", "bad_restart_check", "ng", NG(restart_check = "yes"), formula = F_P, family = "poisson")
add_case("nongaussian", "bad_key", "ng", NG(scale_method = "auto"), formula = F_P, family = "poisson")
add_case("nongaussian", "fixed_effect_refused", "ng", NG(), formula = "y ~ sex + animal(1 | id, pedigree = ped)", family = "poisson")
add_case("nongaussian", "proportions_refused", "ng", NG(), formula = "y ~ 1 + animal(1 | id, pedigree = ped)", family = "binomial")
add_case("nongaussian", "gaussian_refused", "ng", NG(), formula = F_P, family = "gaussian")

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
  if (identical(x[["kind"]], "matrix")) drop <- setdiff(drop, c("rownames", "colnames"))
  if (!is.null(names(x)) && !is.null(x[["kind"]])) x <- x[setdiff(names(x), drop)]
  lapply(x, compact)
}
# to_js drops the names of a named numeric vector; write it as a named list so `initial` keeps them.
jsonable <- function(x) {
  if (is.matrix(x)) return(val_js(x))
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
  fam <- switch(cs$family, gaussian = stats::gaussian(), poisson = stats::poisson(), binomial = stats::binomial(), stop("family"))
  # "once per session" warnings are reset so that every case records its own warning list
  rm(list = ls(envir = hsquared:::hs_session_flags), envir = hsquared:::hs_session_flags)
  res <- capture(hsquared(f, ds$data, family = fam, REML = cs$REML, control = ctrl))
  # the dataset holds every column; the formula picks what it needs
  inputs <- list(target = cs$target, case = cs$case, formula = cs$formula, REML = cs$REML, family = cs$family,
    control = rapply(jsonable(cs$control), function(z) if (identical(z, jl_project)) "<julia_project>" else z, how = "replace"))
  ans <- list(outcome = if (res$ok) "fit" else "refused", warnings = res$warnings, messages = res$messages)
  if (res$ok) {
    ans$spec <- compact(val_js(res$value$spec))
    ans$result <- compact(val_js(res$value$result))
    inputs$payload <- payload_js(res$value$payload)
    if (identical(cs$target, "genetic_gllvm")) {   # R relabels `method` after its checks; keep the payload R was sent
      sp <- hs_build_model_spec(f, ds$data, family = fam, REML = TRUE, allow_families = "poisson")
      inputs$payload <- payload_js(hs_build_bridge_payload(sp))
    }
  } else {
    ans$error <- res$error
    # The payload R would have sent, so Julia can be asked the same question.
    sp <- hs_build_model_spec(f, ds$data, family = fam, REML = TRUE, allow_families = c("gaussian", "poisson", "binomial"))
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
    key <- paste(cs[[nm]]$data, substr(digest::digest(paste(cs[[nm]]$formula, cs[[nm]]$REML, cs[[nm]]$family), algo = "md5"), 1, 8), sep = "_")
    if (is.null(payloads[[key]])) payloads[[key]] <- o$inputs$payload
    o$inputs$payload <- NULL; o$inputs$payload_ref <- key
    ins[[cs[[nm]]$case]] <- o$inputs; ans[[cs[[nm]]$case]] <- o$answers
    cat(sprintf("%-40s %s\n", nm, o$answers$outcome))
  }
  write_fixture(file.path(outdir, paste0(tg, ".json")), hdr, list(payloads = payloads, cases = ins), ans)
}
