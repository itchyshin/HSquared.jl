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

# ---- run -------------------------------------------------------------------------------------
payload_js <- function(p) {
  p$call <- NULL
  val_js(unclass(p)[c("y", "X", "Z", "pedigree", "method", "family", "metadata")])
}
run_case <- function(cs) {
  ds <- DATA[[cs$data]]
  env <- new.env(parent = globalenv()); env$ped <- ds$pedigree
  f <- stats::as.formula(cs$formula, env = env)
  ctrl <- do.call(hs_control, c(
    list(engine = cs$control$engine, engine_control = cs$control$engine_control),
    if (!is.null(cs$control$se_method)) list(se_method = cs$control$se_method)))
  res <- capture(hsquared(f, ds$data, family = stats::gaussian(), REML = cs$REML, control = ctrl))
  inputs <- list(target = cs$target, case = cs$case, formula = cs$formula, REML = cs$REML,
    control = cs$control, data = df_to_js(ds$data), pedigree = df_to_js(ds$pedigree))
  ans <- list(outcome = if (res$ok) "fit" else "refused", warnings = res$warnings, messages = res$messages)
  if (res$ok) {
    ans$spec <- val_js(res$value$spec)
    ans$result <- val_js(res$value$result)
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
  ins <- list(); ans <- list()
  for (nm in names(cs)) {
    o <- run_case(cs[[nm]])
    ins[[cs[[nm]]$case]] <- o$inputs; ans[[cs[[nm]]$case]] <- o$answers
    cat(sprintf("%-40s %s\n", nm, o$answers$outcome))
  }
  write_fixture(file.path(outdir, paste0(tg, ".json")), hdr, ins, ans)
}
