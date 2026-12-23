#!/usr/bin/env Rscript
# Write test/fixtures/r_oracle/fit/<case>.json
#
# Needs live Julia. Set, before running:
#   HSQUARED_JULIA_TESTS=true HSQUARED_REQUIRE_BRIDGE=true NOT_CRAN=true
#   HSQUARED_JULIA_PROJECT=<path to an HSquared.jl checkout>
#   JULIA_NUM_THREADS=2 OPENBLAS_NUM_THREADS=1
# Run from the HSquared.jl repo root:  Rscript tools/r_oracle/fit_cases.R [case ...]
# With case names as arguments only those cases are rerun.
#
# To add a target: add one row to the CASES table below (name, formula, data,
# control). Nothing else changes; every exported result function that applies
# to an hsquared_fit is called on the new fit automatically.
#
# These files judge the LAYER (which functions work, what they return, in what
# column order and scale), not the statistics.

args <- commandArgs(FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "common.R"))
oracle_load_hsquared()
grDevices::pdf(NULL)   # plot(fit) must not write Rplots.pdf
root <- normalizePath(file.path(here, "..", ".."))
outdir <- file.path(root, "test", "fixtures", "r_oracle", "fit")
datadir <- file.path(outdir, "_data")
dir.create(datadir, recursive = TRUE, showWarnings = FALSE)
only <- commandArgs(TRUE)

jl_project <- Sys.getenv("HSQUARED_JULIA_PROJECT", "")
stopifnot(nzchar(jl_project))
hdr <- oracle_header()
hdr$julia_commit_sha <- tryCatch(system2("git", c("-C", jl_project, "rev-parse", "HEAD"), stdout = TRUE), error = function(e) NA_character_)
hdr$julia_note <- "Fits were made by the R package calling this HSquared.jl checkout; answers describe the layer, not the statistics."

# ---------------------------------------------------------------------------
# Data sets (fixed, committed). Created once by the seeded recipe, then read back.
# ---------------------------------------------------------------------------
simulate_animal <- function(seed, sigma_a2, sigma_e2 = 0.6, n = 200L, n_founders = 40L) {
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
  age <- round(runif(n, 1, 5), 2)
  y <- 10 + 1.0 * (sex == "m") + 0.3 * age + a + rnorm(n, 0, sqrt(sigma_e2))
  list(data = data.frame(id = ids, y = round(y, 6), sex = sex, age = age, stringsAsFactors = FALSE),
       pedigree = data.frame(id = ids, sire = sire, dam = dam, stringsAsFactors = FALSE))
}
# Family data for the models with a second effect or two traits: 90 animals, `records` rows each,
# with dam, litter and cage columns, one trait y and a correlated pair t1, t2.
simulate_family <- function(seed, sigma_a2 = 0.5, records = 1L, n = 90L, n_founders = 24L) {
  set.seed(seed)
  ids <- sprintf("f%02d", seq_len(n))
  sire <- dam <- rep(NA_character_, n)
  half <- n_founders / 2L
  for (i in (n_founders + 1L):n) {
    young <- i > n_founders + 33L                       # a third generation, so dams have records
    pool <- if (young) (n_founders + 1L):(n_founders + 33L) else seq_len(n_founders)
    males <- pool[pool %% 2L == 1L]; females <- pool[pool %% 2L == 0L]
    sire[i] <- ids[sample(males, 1L)]; dam[i] <- ids[sample(females, 1L)]
  }
  genetic <- function(v) {
    a <- numeric(n); a[seq_len(n_founders)] <- rnorm(n_founders, 0, sqrt(v))
    for (i in (n_founders + 1L):n)
      a[i] <- 0.5 * (a[match(sire[i], ids)] + a[match(dam[i], ids)]) + rnorm(1L, 0, sqrt(0.5 * v))
    a
  }
  a1 <- genetic(sigma_a2); a2 <- 0.5 * a1 + genetic(0.5 * sigma_a2); am <- genetic(0.3)
  pe1 <- rnorm(n, 0, 0.5); pe2 <- 0.4 * pe1 + rnorm(n, 0, 0.4)
  row <- rep(seq_len(n), each = records)
  m <- length(row)
  sex <- factor(rep(sample(c("f", "m"), n, TRUE), each = records), levels = c("f", "m"))
  known <- !is.na(dam[row])
  dam_col <- ifelse(known, dam[row], ids[row %% n_founders + 1L])  # founders get a stand-in dam label
  litter <- paste0("L", (row - 1L) %/% 5L + 1L); cage <- paste0("C", sample.int(12L, m, TRUE))
  lit <- rnorm(length(unique(litter)), 0, 0.5); cg <- rnorm(12L, 0, 0.5)
  shared <- (sex == "m") + lit[match(litter, unique(litter))] + cg[as.integer(sub("C", "", cage))] + am[match(dam_col, ids)]
  t1 <- 5 + (sex == "m") + a1[row] + pe1[row] + rnorm(m, 0, 0.7)
  t2 <- 8 - 0.5 * (sex == "m") + a2[row] + pe2[row] + rnorm(m, 0, 0.7)
  y <- 10 + shared + a1[row] + pe1[row] + rnorm(m, 0, 0.7)
  # age for random regression; counts for Poisson, binomial and GLLVM (genetic effect a1 on the link scale)
  age <- round(runif(m, 1, 5), 2); slope <- genetic(0.2)
  growth <- round(y + slope[row] * (age - 3), 6)
  count <- rpois(m, exp(1 + a1[row])); trials <- sample(8:12, m, TRUE)
  success <- rbinom(m, trials, plogis(1.2 * a1[row])); failure <- trials - success
  c1 <- rpois(m, exp(1 + a1[row])); c2 <- rpois(m, exp(0.8 + 0.7 * a1[row])); c3 <- rpois(m, exp(1.2 - 0.6 * a1[row]))
  list(data = data.frame(id = ids[row], y = round(y, 6), t1 = round(t1, 6), t2 = round(t2, 6), sex = sex,
                         dam = dam_col, litter = litter, cage = cage, age = age, growth = growth, count = count,
                         success = success, failure = failure, c1 = c1, c2 = c2, c3 = c3, stringsAsFactors = FALSE),
       pedigree = data.frame(id = ids, sire = sire, dam = dam, stringsAsFactors = FALSE))
}
# Two correlated traits and three counts whose estimates are well determined: genetic and residual
# covariances away from zero (the finite-difference standard errors are rounding noise at zero), and
# counts driven by two genetic factors, so a rank-2 fit has two clear eigenvalues.
simulate_traits <- function(seed, sigma_a2 = 1, n = 120L, n_founders = 30L) {
  set.seed(seed)
  ids <- sprintf("p%03d", seq_len(n))
  sire <- dam <- rep(NA_character_, n)
  half <- n_founders / 2L
  for (i in (n_founders + 1L):n) { sire[i] <- ids[sample.int(half, 1L)]; dam[i] <- ids[half + sample.int(half, 1L)] }
  factor_scores <- function() {
    f <- numeric(n); f[seq_len(n_founders)] <- rnorm(n_founders, 0, sqrt(sigma_a2))
    for (i in (n_founders + 1L):n)
      f[i] <- 0.5 * (f[match(sire[i], ids)] + f[match(dam[i], ids)]) + rnorm(1L, 0, sqrt(0.5 * sigma_a2))
    f
  }
  f1 <- factor_scores(); f2 <- factor_scores()
  sex <- factor(sample(c("f", "m"), n, TRUE), levels = c("f", "m"))
  e1 <- rnorm(n, 0, 0.7); e2 <- 0.5 * e1 + rnorm(n, 0, 0.6)
  t1 <- 5 + (sex == "m") + 0.8 * f1 + e1
  t2 <- 8 - 0.5 * (sex == "m") + 0.4 * f1 + 0.7 * f2 + e2
  c1 <- rpois(n, exp(1.5 + 0.7 * f1)); c2 <- rpois(n, exp(1.4 + 0.5 * f1 + 0.5 * f2)); c3 <- rpois(n, exp(1.5 - 0.3 * f1 + 0.6 * f2))
  list(data = data.frame(id = ids, t1 = round(t1, 6), t2 = round(t2, 6), sex = sex, c1 = c1, c2 = c2, c3 = c3,
                         stringsAsFactors = FALSE),
       pedigree = data.frame(id = ids, sire = sire, dam = dam, stringsAsFactors = FALSE))
}
DATASETS <- list(
  traits = list(seed = 20261240L, sigma_a2 = 1, make = "simulate_traits",
    note = "120 animals, one record each; two traits with clear genetic and residual covariance; three counts driven by two genetic factors."),
  family = list(seed = 20261230L, sigma_a2 = 0.5, make = "simulate_family", records = 1L,
    note = "90 animals over three generations, one record each; dam, litter and cage effects; correlated traits t1 and t2."),
  family_repeated = list(seed = 20261231L, sigma_a2 = 0.5, make = "simulate_family", records = 3L,
    note = "same layout with three records per animal, for the permanent-environment models."),
  sim200 = list(seed = 20261222L, sigma_a2 = 0.4,
    note = "200 animals (40 founders, 160 offspring of founder pairs); true h2 = 0.4 on the residual scale (0.4 / (0.4 + 0.6)); fixed effects sex (m = +1) and age (+0.3)."),
  sim200_h0 = list(seed = 20261224L, sigma_a2 = 1e-8,
    note = "same layout, no real genetic variance (true sigma_a2 = 1e-8). Seed chosen so the REML estimate of the genetic variance lands on the boundary (about 1e-21); R then reports converged = FALSE."),
  sim200_h0_small = list(seed = 20261223L, sigma_a2 = 1e-8,
    note = "same layout, no real genetic variance (true sigma_a2 = 1e-8). Seed chosen so the estimate is small but positive (about 0.08) and converged = TRUE."))
load_dataset <- function(name) {
  path <- file.path(datadir, paste0(name, ".json"))
  spec <- DATASETS[[name]]
  if (!file.exists(path)) {
    maker <- if (is.null(spec$make)) "simulate_animal" else spec$make
    s <- do.call(maker, c(list(spec$seed, spec$sigma_a2), if (!is.null(spec$records)) list(records = spec$records)))
    txt <- to_js(list(name = name, recipe = paste0(maker, "() in tools/r_oracle/fit_cases.R"),
      seed = spec$seed, sigma_a2 = spec$sigma_a2, sigma_e2 = 0.6, note = spec$note,
      data = df_to_js(s$data), pedigree = df_to_js(s$pedigree)))
    con <- file(path, "wb"); writeBin(charToRaw(paste0(txt, "\n")), con); close(con)
  }
  bytes <- readBin(path, "raw", file.size(path))
  js <- jsonlite::fromJSON(rawToChar(bytes), simplifyVector = FALSE)
  flat <- function(d) { d$columns <- lapply(d$columns, function(cc) { cc$values <- unlist(lapply(cc$values, function(z) if (is.null(z)) NA else z)); cc }); d }
  list(name = name, sha256 = digest::digest(path, algo = "sha256", file = TRUE),
       data = js_to_df(flat(js$data)), pedigree = js_to_df(flat(js$pedigree)))
}

# ---------------------------------------------------------------------------
# The table. One row per fit. control$engine_control holds target, iterations ...
# ---------------------------------------------------------------------------
CASES <- list()
add_case <- function(name, data, control, formula = "y ~ sex + age + animal(1 | id, pedigree = ped)",
                     family = "gaussian", REML = TRUE, note = "") {
  stopifnot(!name %in% names(CASES))
  CASES[[name]] <<- list(name = name, formula = formula, data = data, control = control,
                         family = family, REML = REML, note = note)
}
ctl <- function(engine = "julia", target = NULL, se_method = NULL, ...) {
  ec <- list(...); if (!is.null(target)) ec <- c(list(target = target), ec)
  c(list(engine = engine), if (!is.null(se_method)) list(se_method = se_method), list(engine_control = ec))
}
targets <- list(
  fit_animal_model = function(...) ctl("julia", "fit_animal_model", ...),
  sparse_reml      = function(...) ctl("julia", "sparse_reml", ...),
  ai_reml          = function(...) ctl("julia", "ai_reml", ...),
  engine_fit       = function(...) ctl("fit", NULL, ...))
for (tg in names(targets)) {
  add_case(paste0(tg, "_interior"), "sim200", targets[[tg]](), note = "h2 about 0.4, genetic variance well inside the parameter space.")
  add_case(paste0(tg, "_near_zero_genetic"), "sim200_h0", targets[[tg]](), note = "no real genetic variance; estimate lands on the boundary.")
}
for (tg in c("ai_reml", "engine_fit"))
  add_case(paste0(tg, "_small_genetic"), "sim200_h0_small", targets[[tg]](), note = "small positive genetic variance, converged.")
add_case("sparse_reml_not_converged", "sim200", ctl("julia", "sparse_reml", iterations = 1L), note = "iterations = 1 forces non-convergence.")
add_case("ai_reml_not_converged", "sim200", ctl("julia", "ai_reml", iterations = 1L), note = "iterations = 1 forces non-convergence.")
add_case("engine_fit_not_converged", "sim200", ctl("fit", NULL, iterations = 1L), note = "iterations = 1 forces non-convergence.")
add_case("fit_animal_model_iterations_refused", "sim200", ctl("julia", "fit_animal_model", iterations = 1L),
         note = "fit_animal_model does not honour iterations: R should refuse the key.")
add_case("engine_fit_se_ai", "sim200", ctl("fit", NULL, se_method = "ai"))
add_case("engine_fit_se_observed", "sim200", ctl("fit", NULL, se_method = "observed"))
add_case("ai_reml_se_observed", "sim200", ctl("julia", "ai_reml", se_method = "observed"))
add_case("sparse_reml_se_observed", "sim200", ctl("julia", "sparse_reml", se_method = "observed"))

# Models with a second effect, and two traits.
A <- "animal(1 | id, pedigree = ped)"
add_case("repeatability", "family_repeated", ctl("julia", "repeatability"), paste("y ~ sex +", A, "+ permanent(1 | id)"))
add_case("two_effect_common_env", "family", ctl("julia", "two_effect"), paste("y ~ sex +", A, "+ common_env(1 | litter)"))
add_case("two_effect_maternal", "family", ctl("julia", "two_effect"), paste("y ~ sex +", A, "+ maternal_genetic(1 | dam)"))
add_case("multi_effect", "family_repeated", ctl("julia", "multi_effect"), paste("y ~ sex +", A, "+ (1 | litter) + (1 | cage)"))
add_case("direct_maternal", "family", ctl("julia", "direct_maternal"), paste("y ~ sex +", A, "+ maternal_genetic(1 | dam)"))
add_case("multivariate_default", "traits", ctl("fit"), paste("cbind(t1, t2) ~ sex +", A))
add_case("multivariate_diagonal", "family", ctl("julia", "multivariate", genetic_structure = "diagonal"), paste("cbind(t1, t2) ~ sex +", A))
add_case("multivariate_repeatability", "family_repeated", ctl("julia", "multivariate_repeatability"),
         paste("cbind(t1, t2) ~ sex +", A, "+ permanent(1 | id)"))
add_case("random_regression", "family_repeated", ctl("julia", "random_regression"),
         "growth ~ sex + animal(rr(age, order = 2) | id, pedigree = ped)")
add_case("poisson", "family_repeated", ctl("julia", "nongaussian"), paste("count ~ 1 +", A), family = "poisson")
add_case("poisson_variational", "family_repeated", ctl("julia", "nongaussian", marginal = "variational"), paste("count ~ 1 +", A), family = "poisson")
add_case("binomial", "family_repeated", ctl("julia", "nongaussian"), paste("cbind(success, failure) ~ 1 +", A), family = "binomial")
add_case("genetic_gllvm", "traits", ctl("julia", "genetic_gllvm", genetic_structure = "lowrank", rank = 2L,
         experimental_gllvm = TRUE, julia_project = "<HSquared.jl>"), paste("cbind(c1, c2, c3) ~ 1 +", A), family = "poisson")

# ---------------------------------------------------------------------------
# Which functions are called on every fit
# ---------------------------------------------------------------------------
ns <- asNamespace("hsquared")
nsl <- readLines(file.path(oracle_r_repo(), "NAMESPACE"))
exports <- sub("\\)$", "", sub("^export\\(", "", grep("^export\\(", nsl, value = TRUE)))
s3_fit <- sub("^S3method\\((.*),hsquared_fit\\)$", "\\1", grep("^S3method\\(.*,hsquared_fit\\)$", nsl, value = TRUE))
s3_fit <- sub("^ggplot2::", "", s3_fit)
first_formal <- function(n) { f <- get(n, ns); if (is.function(f)) names(formals(f))[1] else NA_character_ }
result_exports <- exports[vapply(exports, function(n) identical(first_formal(n), "object"), NA)]
RESULT_FUNS <- sort(unique(c(result_exports, s3_fit, "BIC")))
RESULT_FUNS <- setdiff(RESULT_FUNS, c("print", "summary", "predict", "logLik"))  # handled explicitly below

call_one <- function(fn, fit) {
  r <- capture({
    setTimeLimit(elapsed = 180, transient = TRUE)
    FUN <- tryCatch(get(fn, ns), error = function(e) match.fun(fn))
    FUN(fit)
  })
  setTimeLimit(elapsed = Inf)
  out <- list(call = paste0(fn, "(fit)"), outcome = if (r$ok) "value" else "error",
              warnings = r$warnings, messages = r$messages)
  if (r$ok) {
    # plot-like results are large and not tabular: keep class and top-level names only
    out$value <- if (fn %in% c("plot", "autoplot")) {
      list(kind = "object", class = arr(class(r$value)), typeof = typeof(r$value),
           names = if (is.list(r$value)) arr(names(r$value)) else NULL,
           note = "recorded as class and names only; not tabular")
    } else val_js(r$value)
  } else out$error <- r$error
  out
}

run_case <- function(cs, ds) {
  inputs <- list(formula = cs$formula, family = cs$family, REML = cs$REML,
    data_ref = ds$name, data_sha256 = ds$sha256, control = cs$control, note = cs$note)
  # the saved file must not carry this machine's path
  if (!is.null(cs$control$engine_control$julia_project)) cs$control$engine_control$julia_project <- jl_project
  env <- new.env(parent = globalenv()); env$ped <- ds$pedigree
  f <- stats::as.formula(cs$formula, env = env)
  ctrl <- do.call(hs_control, c(
    list(engine = cs$control$engine, engine_control = cs$control$engine_control),
    if (!is.null(cs$control$se_method)) list(se_method = cs$control$se_method)))
  t0 <- Sys.time()
  fam <- switch(cs$family, gaussian = stats::gaussian(), poisson = stats::poisson(), binomial = stats::binomial())
  res <- capture(hsquared(f, ds$data, family = fam, REML = cs$REML, control = ctrl))
  secs <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
  ans <- list(fit_outcome = if (res$ok) "fit" else "refused", seconds = round(secs, 1),
              warnings = res$warnings, messages = res$messages)
  if (!res$ok) { ans$error <- res$error; return(list(inputs = inputs, answers = ans)) }
  fit <- res$value
  ans$class <- arr(class(fit))
  ans$names_fit <- arr(names(fit))
  ans$names_result <- arr(names(fit$result))
  ans$result_entries <- lapply(fit$result, val_js)
  for (nm in grep("_plot_data$", names(fit$result), value = TRUE))
    ans$result_entries[[nm]] <- list(kind = "object", class = arr(class(fit$result[[nm]])),
      names = if (is.list(fit$result[[nm]])) arr(names(fit$result[[nm]])) else NULL,
      note = "plot data: class and names only")
  ans$engine <- val_js(fit$engine); ans$version <- val_js(fit$version)
  ans$functions <- list()
  for (fn in RESULT_FUNS) ans$functions[[fn]] <- call_one(fn, fit)
  # explicit ones
  ans$functions$print <- {
    r <- capture(utils::capture.output(print(fit)))
    list(call = "print(fit)", outcome = if (r$ok) "value" else "error", text = if (r$ok) arr(r$value) else NULL,
         error = if (r$ok) NULL else r$error, warnings = r$warnings)
  }
  sm <- capture(summary(fit))
  ans$functions$summary <- if (sm$ok) {
    tx <- capture(utils::capture.output(print(sm$value)))
    list(call = "summary(fit)", outcome = "value", class = arr(class(sm$value)),
         names = if (is.list(sm$value)) arr(names(sm$value)) else NULL,
         value = val_js(sm$value), print_text = if (tx$ok) arr(tx$value) else NULL,
         warnings = sm$warnings)
  } else list(call = "summary(fit)", outcome = "error", error = sm$error)
  ll <- capture(stats::logLik(fit))
  ans$functions$logLik <- if (ll$ok) {
    v <- ll$value
    list(call = "logLik(fit)", outcome = "value", class = arr(class(v)), value = as.numeric(v),
         df = attr(v, "df"), nobs = attr(v, "nobs"),
         attribute_names = arr(names(attributes(v))), warnings = ll$warnings)
  } else list(call = "logLik(fit)", outcome = "error", error = ll$error)
  pr <- capture(stats::predict(fit))
  ans$functions$predict <- if (pr$ok) list(call = "predict(fit)", outcome = "value", value = val_js(pr$value), warnings = pr$warnings)
    else list(call = "predict(fit)", outcome = "error", error = pr$error)
  list(inputs = inputs, answers = ans)
}

todo <- if (length(only)) only else names(CASES)
stopifnot(all(todo %in% names(CASES)))
dsc <- list()
for (nm in todo) {
  cs <- CASES[[nm]]
  if (is.null(dsc[[cs$data]])) dsc[[cs$data]] <- load_dataset(cs$data)
  out <- run_case(cs, dsc[[cs$data]])
  write_fixture(file.path(outdir, paste0(nm, ".json")), hdr, out$inputs, out$answers)
  a <- out$answers
  cat(sprintf("%-38s %-8s %5.1fs %s\n", nm, a$fit_outcome, a$seconds,
    if (a$fit_outcome == "refused") substr(gsub("\n", " ", a$error$message), 1, 80) else {
      okc <- sum(vapply(a$functions, function(z) identical(z$outcome, "value"), NA))
      sprintf("%d/%d functions return a value", okc, length(a$functions)) }))
}
