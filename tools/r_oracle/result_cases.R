# R oracle for the Julia extractors on HSquaredFit (src/hs_extractors.jl).
#
# For every R fit target that can be made to work on tiny data through live Julia,
# this script fits once, then saves
#   * the pieces of the fit the extractors read (spec, result, payload parts),
#   * the value or the error (class, message) and the warnings of EVERY extractor
#     run on it, and
#   * what print() and summary() show,
# as one JSON file per case under test/fixtures/r_oracle/. The Julia tests load the
# saved result into an HSquaredFit, run the Julia extractors and require equal
# columns, labels, order, values (1e-12), missing pattern, warnings and refusals.
# The Julia tests never fit and never call R.
#
# Run (from the repository root):
#   HSQUARED_JULIA_TESTS=true HSQUARED_REQUIRE_BRIDGE=true NOT_CRAN=true \
#   HSQUARED_JULIA_PROJECT=<an HSquared.jl checkout> JULIA_NUM_THREADS=2 OPENBLAS_NUM_THREADS=1 \
#   Rscript tools/r_oracle/result_cases.R <path to the hsquared R checkout> [outdir]
#
# JSON encoding (one tagged object per R value, so nothing is lost):
#   {"t":"dbl|int|lgl|chr","v":[...],"names":[..],"dim":[..],"dimnames":[..],"attrs":{..}}
#   NA is null; NaN, Inf, -Inf are the strings "NaN", "Inf", "-Inf" (doubles only);
#   doubles are written with 17 significant digits.
#   {"t":"df","names":[..],"v":[col..],"rownames":[..]|null,"attrs":{..}}
#   {"t":"list","names":[..]|null,"v":[..]}   {"t":"sym","v":".."}   {"t":"null"}
#   {"t":"error","class":[..],"message":".."}

args <- commandArgs(trailingOnly = TRUE)
r_dir <- normalizePath(if (length(args) >= 1L) args[[1L]] else "../r", mustWork = TRUE)
out_dir <- if (length(args) >= 2L) args[[2L]] else "test/fixtures/r_oracle"
dir.create(out_dir, showWarnings = FALSE, recursive = TRUE)
suppressMessages(pkgload::load_all(r_dir, quiet = TRUE))

r_sha <- trimws(system2("git", c("-C", r_dir, "rev-parse", "HEAD"), stdout = TRUE))
r_dirty <- length(system2("git", c("-C", r_dir, "status", "--porcelain", "R"), stdout = TRUE)) > 0L
stopifnot(nzchar(r_sha))
header <- list(r_commit = r_sha, r_code_modified = r_dirty,
  r_version = R.version.string, hsquared_version = as.character(utils::packageVersion("hsquared")))

# ---------------------------------------------------------------------------
# Encoder
# ---------------------------------------------------------------------------

# An error is saved by its first sentence (the full text is R's own and is long); the Julia
# refusal must carry the same first sentence. Warnings are saved in full.
head_of <- function(msg) {
  h <- sub("^(.{20,220}?[.?!])(\\s.*|$)", "\\1", msg, perl = TRUE)
  if (nchar(h) > 220L) substr(msg, 1L, 220L) else h
}
q <- function(s) {
  s <- gsub("\\", "\\\\", s, fixed = TRUE)
  s <- gsub("\"", "\\\"", s, fixed = TRUE)
  s <- gsub("\n", "\\n", s, fixed = TRUE)
  s <- gsub("\r", "\\r", s, fixed = TRUE)
  s <- gsub("\t", "\\t", s, fixed = TRUE)
  paste0("\"", s, "\"")
}
enc_chr <- function(x) ifelse(is.na(x), "null", vapply(as.character(x), function(e) if (is.na(e)) "null" else q(enc2utf8(e)), ""))
enc_dbl <- function(x) {
  out <- character(length(x))
  for (i in seq_along(x)) {
    v <- x[[i]]
    out[i] <- if (is.na(v) && !is.nan(v)) "null"
    else if (is.nan(v)) "\"NaN\""
    else if (is.infinite(v)) if (v > 0) "\"Inf\"" else "\"-Inf\""
    else sprintf("%.17g", v)
  }
  out
}
enc_attrs <- function(x, skip) {
  a <- attributes(x)
  a <- a[setdiff(names(a), skip)]
  if (!length(a)) return("")
  paste0(",\"attrs\":{", paste0(q(names(a)), ":", vapply(a, enc, ""), collapse = ","), "}")
}
enc <- function(x) {
  if (is.null(x)) return("{\"t\":\"null\"}")
  if (is.symbol(x)) return(paste0("{\"t\":\"sym\",\"v\":", q(as.character(x)), "}"))
  if (inherits(x, "condition")) {
    return(paste0("{\"t\":\"error\",\"class\":[", paste(q(setdiff(class(x), c("simpleError", "error", "condition"))), collapse = ","),
      "],\"message\":", q(head_of(conditionMessage(x))), "}"))
  }
  if (is.data.frame(x)) {
    rn <- if (is.character(attr(x, "row.names"))) paste0("[", paste(enc_chr(attr(x, "row.names")), collapse = ","), "]") else "null"
    cls <- setdiff(class(x), "data.frame")
    a <- attributes(x); a <- a[setdiff(names(a), c("names", "row.names", "class"))]
    if (length(cls)) a$class <- cls
    attr_json <- if (length(a)) paste0(",\"attrs\":{", paste0(q(names(a)), ":", vapply(a, enc, ""), collapse = ","), "}") else ""
    return(paste0("{\"t\":\"df\",\"names\":[", paste(q(names(x)), collapse = ","), "],\"v\":[",
      paste(vapply(unclass(x)[seq_along(x)], function(col) enc(if (is.factor(col)) as.character(col) else col), ""), collapse = ","),
      "],\"rownames\":", rn, attr_json, "}"))
  }
  if (methods::is(x, "Matrix")) x <- as.matrix(x)
  if (is.list(x)) {
    nm <- if (is.null(names(x))) "null" else paste0("[", paste(q(names(x)), collapse = ","), "]")
    return(paste0("{\"t\":\"list\",\"names\":", nm, ",\"v\":[", paste(vapply(x, enc, ""), collapse = ","), "]}"))
  }
  if (is.factor(x)) x <- as.character(x)
  tag <- if (is.logical(x)) "lgl" else if (is.integer(x)) "int" else if (is.numeric(x)) "dbl" else if (is.character(x)) "chr" else
    stop("cannot encode class ", paste(class(x), collapse = "/"))
  v <- switch(tag, lgl = ifelse(is.na(x), "null", ifelse(x, "true", "false")), int = ifelse(is.na(x), "null", as.character(x)),
    dbl = enc_dbl(x), chr = enc_chr(x))
  nm <- names(x)
  dm <- dim(x)
  dn <- dimnames(x)
  paste0("{\"t\":\"", tag, "\",\"v\":[", paste(v, collapse = ","), "]",
    if (!is.null(nm)) paste0(",\"names\":[", paste(enc_chr(nm), collapse = ","), "]") else "",
    if (!is.null(dm)) paste0(",\"dim\":[", paste(dm, collapse = ","), "]") else "",
    if (!is.null(dn)) paste0(",\"dimnames\":[", paste(vapply(dn, function(d) if (is.null(d)) "null" else paste0("[", paste(enc_chr(d), collapse = ","), "]"), ""), collapse = ","), "]") else "",
    enc_attrs(x, c("names", "dim", "dimnames", "class", "levels", "tsp")), "}")
}

# ---------------------------------------------------------------------------
# Running one extractor: value or error, with every warning
# ---------------------------------------------------------------------------

run_call <- function(expr_fun) {
  warns <- character()
  value <- withCallingHandlers(
    tryCatch(list(ok = TRUE, v = expr_fun()), error = function(e) list(ok = FALSE, v = e)),
    warning = function(w) {
      warns <<- c(warns, conditionMessage(w))
      invokeRestart("muffleWarning")
    }
  )
  list(ok = value$ok, v = value$v, warnings = warns)
}
warn_json <- function(r) if (length(r$warnings)) paste0(",\"warnings\":[", paste(q(r$warnings), collapse = ","), "]") else ""
enc_call <- function(r) {
  paste0("{", if (r$ok) paste0("\"value\":", enc(r$v)) else paste0("\"error\":", enc(r$v)), warn_json(r), "}")
}

# A numeric direction for the t traits of a G matrix (1, 2, ..., t).
direction_for <- function(fit) {
  G <- fit$result$genetic_covariance
  if (is.matrix(G)) seq_len(nrow(G)) else c(1, 2)
}

# Every extractor, named as the Julia test calls it.
battery <- function(fit) {
  d <- direction_for(fit)
  t <- length(d)
  list(
    variance_components = function() variance_components(fit),
    heritability = function() heritability(fit),
    breeding_values = function() breeding_values(fit),
    EBV = function() EBV(fit),
    BLUP = function() BLUP(fit),
    prediction_error_variance = function() prediction_error_variance(fit),
    reliability = function() reliability(fit),
    accuracy = function() accuracy(fit),
    genetic_covariance = function() genetic_covariance(fit),
    G_matrix = function() G_matrix(fit),
    residual_covariance = function() residual_covariance(fit),
    R_matrix = function() R_matrix(fit),
    genetic_correlation = function() genetic_correlation(fit),
    residual_correlation = function() residual_correlation(fit),
    gamma_matrix = function() gamma_matrix(fit),
    metafounder_groups = function() metafounder_groups(fit),
    metafounder_effects = function() metafounder_effects(fit),
    genetic_loadings = function() genetic_loadings(fit),
    "genetic_loadings(effect)" = function() genetic_loadings(fit, effect = "maternal"),
    "genetic_loadings(rotate)" = function() genetic_loadings(fit, rotate = "varimax"),
    specific_variance = function() specific_variance(fit),
    "specific_variance(effect)" = function() specific_variance(fit, effect = "maternal"),
    latent_breeding_values = function() latent_breeding_values(fit),
    eigen_G = function() eigen_G(fit),
    repeatability = function() repeatability(fit),
    permanent_effects = function() permanent_effects(fit),
    common_env_effects = function() common_env_effects(fit),
    maternal_effects = function() maternal_effects(fit),
    common_env_proportion = function() common_env_proportion(fit),
    maternal_proportion = function() maternal_proportion(fit),
    heritability_interval = function() heritability_interval(fit),
    "heritability_interval(level)" = function() heritability_interval(fit, level = 0.9),
    variance_component_standard_errors = function() variance_component_standard_errors(fit),
    heritability_standard_error = function() heritability_standard_error(fit),
    repeatability_interval = function() repeatability_interval(fit),
    "repeatability_interval(level)" = function() repeatability_interval(fit, level = 0.9),
    common_env_proportion_interval = function() common_env_proportion_interval(fit),
    maternal_proportion_interval = function() maternal_proportion_interval(fit),
    covariance_standard_errors = function() covariance_standard_errors(fit),
    fit_diagnostics = function() fit_diagnostics(fit),
    marker_effects = function() marker_effects(fit),
    marker_variance_explained = function() marker_variance_explained(fit),
    qtl_table = function() qtl_table(fit),
    gwas_table = function() gwas_table(fit),
    eqtl_table = function() eqtl_table(fit),
    lod_scores = function() lod_scores(fit),
    fixef = function() fixef(fit),
    coef = function() coef(fit),
    ranef = function() ranef(fit),
    logLik = function() {
      ll <- logLik(fit)
      list(value = as.numeric(ll), df = attr(ll, "df"), nobs = attr(ll, "nobs"))
    },
    AIC = function() AIC(fit),
    "AIC(k)" = function() AIC(fit, k = log(nobs(fit))),
    BIC = function() BIC(fit),
    confint = function() confint(fit),
    vcov = function() vcov(fit),
    profile = function() profile(fit),
    anova = function() anova(fit),
    nobs = function() nobs(fit),
    predict = function() predict(fit),
    "predict(newdata)" = function() predict(fit, newdata = data.frame(x = 1)),
    "predict(extra)" = function() predict(fit, junk = 1),
    fitted = function() fitted(fit),
    "fitted(newdata)" = function() fitted(fit, newdata = data.frame(x = 1)),
    residuals = function() residuals(fit),
    "residuals(newdata)" = function() residuals(fit, newdata = data.frame(x = 1)),
    rr_covariance = function() rr_covariance(fit),
    random_coefficients = function() random_coefficients(fit),
    rr_genetic_variance = function() rr_genetic_variance(fit),
    "rr_genetic_variance(at)" = function() rr_genetic_variance(fit, at = c(2, 3.5)),
    "rr_genetic_variance(at,out)" = function() rr_genetic_variance(fit, at = c(-100, 3)),
    rr_heritability = function() rr_heritability(fit),
    "rr_heritability(at)" = function() rr_heritability(fit, at = c(2, 3.5), n = 5),
    rr_correlation = function() rr_correlation(fit, n = 4),
    "rr_correlation(at)" = function() rr_correlation(fit, at = c(2, 3.5, 4)),
    rr_eigenfunctions = function() rr_eigenfunctions(fit, n = 4),
    "rr_eigenfunctions(at)" = function() rr_eigenfunctions(fit, at = c(2, 3.5)),
    direct_heritability = function() direct_heritability(fit),
    direct_variance = function() direct_variance(fit),
    partner_variance = function() partner_variance(fit),
    direct_maternal_covariance = function() direct_maternal_covariance(fit),
    total_heritability = function() total_heritability(fit),
    evolvability = function() evolvability(fit, d),
    "evolvability(bad)" = function() evolvability(fit, c(1, 2, 3, 4, 5, 6, 7)),
    "evolvability(zero)" = function() evolvability(fit, rep(0, t)),
    "evolvability(nonfinite)" = function() evolvability(fit, c(NA, rep(1, t - 1))),
    respondability = function() respondability(fit, d),
    conditional_evolvability = function() conditional_evolvability(fit, d),
    autonomy = function() autonomy(fit, d),
    mean_evolvability = function() mean_evolvability(fit),
    g_max = function() g_max(fit),
    variance_along_gradient = function() variance_along_gradient(fit, d),
    "variance_along_gradient(raw)" = function() variance_along_gradient(fit, d, normalize = FALSE),
    "variance_along_gradient(bad)" = function() variance_along_gradient(fit, c(1, 2, 3, 4, 5, 6, 7), normalize = FALSE)
  )
}

# What the extractors read from a fit. `minimal` keeps only what AIC/BIC/LRT compare.
fit_pieces <- function(fit, minimal = FALSE, keep = c("y", "Y", "gamma_labels", "group_of", "ids", "Gamma")) {
  p <- fit$payload
  pl <- p[intersect(keep, names(p))]
  pl$metadata <- p$metadata[intersect(c("trait_names", "fixed_colnames"), names(p$metadata))]
  if (!is.null(pl$pedigree)) pl$pedigree <- pl$pedigree[c("id", "sire", "dam")]
  if (minimal) {
    res <- fit$result[intersect(c("converged", "loglik", "df", "nobs", "diagnostics", "marginal_method",
      "genetic_structure", "n_genetic_params"), names(fit$result))]
  } else {
    res <- fit$result
  }
  list(
    formula = if (inherits(fit$spec$formula, "formula")) paste(deparse(fit$spec$formula), collapse = " ") else NULL,
    spec = list(method = fit$spec$method, family = fit$spec$family, target = fit$spec$target),
    payload = pl, result = res, engine = fit$engine
  )
}

printed <- function(f) paste(utils::capture.output(f()), collapse = "\n")

# A value that is exactly a field of fit$result is stored as {"t":"ref","path":"field"}; the Julia
# test resolves it against the saved (R) result, so the check is still against R's own value.
enc_call_ref <- function(r, fit) {
  if (r$ok) {
    for (nm in names(fit$result)) {
      if (!is.null(r$v) && identical(r$v, fit$result[[nm]])) {
        return(paste0("{\"value\":{\"t\":\"ref\",\"path\":", q(nm), "}", warn_json(r), "}"))
      }
    }
  }
  enc_call(r)
}

save_case <- function(name, fit, note = "", only = NULL, derived_from = NULL, full_prints = TRUE,
                      keep = c("y", "Y", "gamma_labels", "group_of", "ids", "Gamma")) {
  bat <- battery(fit)
  if (!is.null(only)) bat <- bat[intersect(only, names(bat))]
  calls <- lapply(bat, function(f) run_call(f))
  pr <- run_call(function() printed(function() print(fit)))
  sm <- run_call(function() printed(function() print(summary(fit))))
  parts <- c("\"header\":", enc(header_list()), ",\"name\":", q(name), ",\"note\":", q(note))
  if (is.null(derived_from)) {
    pieces <- fit_pieces(fit, keep = keep)
    parts <- c(parts, ",\"formula\":", enc(pieces$formula), ",\"spec\":", enc(pieces$spec),
      ",\"payload\":", enc(pieces$payload), ",\"result\":", enc(pieces$result), ",\"engine\":", q(pieces$engine))
  } else {
    parts <- c(parts, ",\"base\":", q(derived_from$base), ",\"mutations\":[",
      paste0("{\"path\":[", vapply(derived_from$muts, function(m) paste(q(m$path), collapse = ","), ""), "],\"value\":",
        vapply(derived_from$muts, function(m) enc(m$value), ""), "}", collapse = ","), "]")
  }
  parts <- c(parts, ",\"calls\":{", paste0(q(names(calls)), ":", vapply(calls, enc_call_ref, "", fit = fit), collapse = ","), "}",
    ",\"print\":", enc_call(pr), ",\"summary_print\":", enc_call(sm))
  if (full_prints) {
    dfr <- run_call(function() printed(function() print(fit_diagnostics(fit))))
    parts <- c(parts, ",\"diagnostics_print\":", enc_call(dfr))
  }
  path <- file.path(out_dir, paste0("case_", name, ".json"))
  writeLines(paste0("{", paste(parts, collapse = ""), "}"), path, useBytes = TRUE)
  invisible(path)
}
header_list <- function() header

# ---------------------------------------------------------------------------
# Tiny data
# ---------------------------------------------------------------------------

ped <- utils::read.csv(file.path(r_dir, "tests", "testthat", "fixtures", "animal_model_engine_parity", "pedigree.csv"),
  stringsAsFactors = FALSE, na.strings = "")

genedrop <- function(ped, sigma_a2, seed) {
  set.seed(seed)
  u <- stats::setNames(numeric(nrow(ped)), ped$id)
  for (i in seq_len(nrow(ped))) {
    s <- ped$sire[i]; d <- ped$dam[i]
    pa <- 0; ms <- sigma_a2
    if (!is.na(s) && !is.na(d)) { pa <- 0.5 * (u[[s]] + u[[d]]); ms <- 0.5 * sigma_a2 }
    u[i] <- pa + stats::rnorm(1, 0, sqrt(ms))
  }
  u
}
u1 <- genedrop(ped, 1, 11)
u2 <- genedrop(ped, 0.8, 12)
set.seed(21)
n <- nrow(ped)
dat <- data.frame(
  id = ped$id,
  y = 5 + u1 + stats::rnorm(n, 0, 0.8),
  y2 = 3 + 0.5 * u1 + u2 + stats::rnorm(n, 0, 0.9),
  sex = factor(rep(c("f", "m"), length.out = n)),
  age = rep(1:5, length.out = n),
  grp = paste0("g", rep(1:6, length.out = n)),
  dam = ped$dam,
  stringsAsFactors = FALSE
)
dat$dam[is.na(dat$dam)] <- ped$id[1L]  # founders: a stand-in dam so maternal terms have a pedigree animal
# Two records per animal for repeatability-type models, with a permanent-environment part.
pe <- stats::rnorm(n, 0, 0.7)
rdat <- data.frame(id = rep(ped$id, each = 2), rec = rep(1:2, n), stringsAsFactors = FALSE)
rdat$y <- 5 + rep(u1, each = 2) + rep(pe, each = 2) + stats::rnorm(2 * n, 0, 0.7)
rdat$y2 <- 3 + rep(0.5 * u1 + u2, each = 2) + rep(pe, each = 2) + stats::rnorm(2 * n, 0, 0.8)
rdat$age <- rep(1:5, length.out = 2 * n)
rdat$grp <- paste0("g", rep(1:6, length.out = 2 * n))
# Long data for random regression: 4 records per animal along an age covariate.
ldat <- data.frame(id = rep(ped$id, each = 4), age = rep(c(1, 2.5, 4, 5.5), n), stringsAsFactors = FALSE)
slope <- genedrop(ped, 0.4, 13)
ldat$y <- 5 + rep(u1, each = 4) + rep(slope, each = 4) * (ldat$age - 3.25) / 2 + stats::rnorm(4 * n, 0, 0.7)
set.seed(31)
mrk <- matrix(stats::rbinom(n * 24, 2, 0.4), nrow = n, dimnames = list(ped$id, paste0("snp", 1:24)))
# Poisson and binomial responses driven by the breeding values.
set.seed(41)
cdat <- data.frame(id = ped$id, cnt = stats::rpois(n, exp(1 + 0.5 * u1)), stringsAsFactors = FALSE)
trials <- 8L
bdat <- data.frame(id = ped$id, succ = stats::rbinom(n, trials, stats::plogis(0.3 + 0.7 * u1)), stringsAsFactors = FALSE)
bdat$fail <- trials - bdat$succ
# Numerator relationship matrix (tabular method), for relmat / precision / genomic Ginv.
tabular_A <- function(ped) {
  n <- nrow(ped); A <- matrix(0, n, n)
  si <- match(ped$sire, ped$id); di <- match(ped$dam, ped$id)
  for (i in seq_len(n)) {
    for (j in seq_len(i - 1L)) {
      a <- if (is.na(si[i])) 0 else A[j, si[i]]
      b <- if (is.na(di[i])) 0 else A[j, di[i]]
      A[i, j] <- A[j, i] <- 0.5 * (a + b)
    }
    f <- if (is.na(si[i]) || is.na(di[i])) 0 else A[si[i], di[i]]
    A[i, i] <- 1 + f
  }
  dimnames(A) <- list(ped$id, ped$id)
  A
}
Amat <- tabular_A(ped)

# ---------------------------------------------------------------------------
# Cases: one live Julia fit per R target
# ---------------------------------------------------------------------------

jl <- function(...) hs_control(engine = "julia", engine_control = list(...))
fits <- list()
failures <- character()
mk <- function(name, expr) {
  res <- tryCatch(suppressWarnings(expr), error = function(e) e)
  if (inherits(res, "error")) {
    failures[[name]] <<- conditionMessage(res)
    message("FAILED ", name, ": ", substr(conditionMessage(res), 1, 200))
  } else {
    fits[[name]] <<- res
    message("fitted ", name)
  }
}
vc2 <- c(sigma_a2 = 0.8, sigma_e2 = 0.6)
mf_group <- stats::setNames(ifelse(is.na(ped$sire), "base", ""), ped$id)
Gamma <- matrix(0.25, 1, 1, dimnames = list("base", "base"))
Ginv <- solve(Amat + diag(1e-6, n))

mk("default", hsquared(y ~ sex + animal(1 | id, pedigree = ped), data = dat))
mk("ai_reml", hsquared(y ~ sex + animal(1 | id, pedigree = ped), data = dat, control = jl(target = "ai_reml")))
mk("sparse_reml", hsquared(y ~ sex + animal(1 | id, pedigree = ped), data = dat, control = jl(target = "sparse_reml")))
mk("fit_animal_model", hsquared(y ~ sex + animal(1 | id, pedigree = ped), data = dat, control = jl(target = "fit_animal_model")))
mk("henderson_mme", hsquared(y ~ sex + animal(1 | id, pedigree = ped), data = dat,
  control = jl(target = "henderson_mme", variance_components = vc2)))
mk("metafounder", hsquared(y ~ metafounder(1 | id, pedigree = ped, group = mf_group, Gamma = Gamma), data = dat,
  control = jl(target = "metafounder", variance_components = vc2)))
mk("repeatability", hsquared(y ~ animal(1 | id, pedigree = ped) + permanent(1 | id), data = rdat, control = jl(target = "repeatability")))
mk("two_effect_common_env", hsquared(y ~ animal(1 | id, pedigree = ped) + common_env(1 | grp), data = dat, control = jl(target = "two_effect")))
mk("two_effect_maternal", hsquared(y ~ animal(1 | id, pedigree = ped) + maternal_genetic(1 | dam), data = dat, control = jl(target = "two_effect")))
mk("multi_effect", hsquared(y ~ animal(1 | id, pedigree = ped) + (1 | grp), data = dat, control = jl(target = "multi_effect")))
mk("direct_maternal", hsquared(y ~ animal(1 | id, pedigree = ped) + maternal_genetic(1 | dam), data = dat, control = jl(target = "direct_maternal")))
mk("genomic_Ginv", hsquared(y ~ genomic(1 | id, Ginv = Ginv), data = dat, control = jl(target = "genomic")))
mk("genomic_markers", hsquared(y ~ genomic(1 | id, markers = mrk), data = dat, control = jl(target = "genomic")))
mk("single_step", hsquared(y ~ single_step(1 | id, Hinv = Ginv), data = dat, control = jl(target = "single_step")))
mrk_g <- mrk[11:30, ]  # genotyped subset
mk("single_step_construct", hsquared(y ~ single_step(1 | id, pedigree = ped, markers = mrk_g, ridge = 0.01), data = dat, control = jl(target = "single_step_construct")))
mk("metafounder_single_step", hsquared(y ~ single_step(1 | id, pedigree = ped, markers = mrk_g, group = mf_group, Gamma = Gamma, ridge = 0.01),
  data = dat, control = jl(target = "metafounder_single_step")))
mk("snp_blup", hsquared(y ~ genomic(1 | id, markers = mrk), data = dat, control = jl(target = "snp_blup")))
mk("relmat", hsquared(y ~ relmat(1 | id, K = Amat), data = dat, control = jl(target = "relmat")))
mk("precision", hsquared(y ~ precision(1 | id, Q = solve(Amat)), data = dat, control = jl(target = "precision")))
mk("multivariate", hsquared(cbind(y, y2) ~ animal(1 | id, pedigree = ped), data = dat, control = jl(target = "multivariate")))
mk("multivariate_diagonal", hsquared(cbind(y, y2) ~ animal(1 | id, pedigree = ped), data = dat,
  control = jl(target = "multivariate", genetic_structure = "diagonal")))
mk("multivariate_repeatability", hsquared(cbind(y, y2) ~ animal(1 | id, pedigree = ped) + permanent(1 | id), data = rdat,
  control = jl(target = "multivariate_repeatability")))
mk("random_regression", hsquared(y ~ animal(rr(age, order = 2) | id, pedigree = ped), data = ldat, control = jl(target = "random_regression")))
mk("nongaussian_poisson", hsquared(cnt ~ animal(1 | id, pedigree = ped), data = cdat, family = stats::poisson(),
  control = jl(target = "nongaussian")))
mk("nongaussian_binomial", hsquared(cbind(succ, fail) ~ animal(1 | id, pedigree = ped), data = bdat, family = stats::binomial(),
  control = jl(target = "nongaussian")))
mk("genetic_gllvm", hsquared(cbind(t1, t2, t3) ~ animal(1 | id, pedigree = ped),
  data = data.frame(id = ped$id, t1 = cdat$cnt, t2 = stats::rpois(n, 4), t3 = stats::rpois(n, 6)),
  family = stats::poisson(), control = jl(target = "genetic_gllvm", genetic_structure = "lowrank", rank = 2L, experimental_gllvm = TRUE, iterations = 3000L, julia_project = Sys.getenv("HSQUARED_JULIA_PROJECT"))))
cat("\nfitted:", paste(names(fits), collapse = ", "), "\nfailed:", paste(names(failures), collapse = ", "), "\n")

# ---------------------------------------------------------------------------
# Derived cases: a base fit with a few fields changed, to reach the branches a healthy
# tiny fit cannot (non-convergence, boundaries, skipped PEV, ...). The change is saved as a
# list of mutations; the Julia test applies the same mutations to the loaded base case.
# ---------------------------------------------------------------------------

set_path <- function(x, path, value) {
  if (length(path) == 1L) { x[[path]] <- value; return(x) }
  x[[path[[1L]]]] <- set_path(x[[path[[1L]]]], path[-1L], value)
  x
}
derived <- list()
fit_calls <- c("variance_components", "heritability", "breeding_values", "accuracy", "repeatability", "heritability_interval",
  "variance_component_standard_errors", "heritability_standard_error", "logLik", "AIC", "BIC", "nobs", "confint", "vcov",
  "fit_diagnostics", "prediction_error_variance", "reliability")
mat_calls <- c("genetic_covariance", "genetic_correlation", "heritability", "variance_components", "logLik", "evolvability",
  "respondability", "conditional_evolvability", "autonomy", "mean_evolvability", "g_max", "eigen_G", "variance_along_gradient",
  "variance_along_gradient(raw)", "specific_variance", "genetic_loadings", "latent_breeding_values", "covariance_standard_errors")
derive <- function(name, from, muts, note, calls = fit_calls) {
  if (is.null(fits[[from]])) return(invisible())
  f <- fits[[from]]
  for (m in muts) f <- set_path(f, m$path, m$value)
  fits[[name]] <<- f
  derived[[name]] <<- list(base = from, muts = muts, note = note, calls = calls)
}
mut <- function(path, value = NULL) list(path = path, value = value)
vc_with <- function(fit, component, value) {
  vc <- fit$result$variance_components; vc$estimate[vc$component == component] <- value; vc
}
fd <- fits[["default"]]
if (!is.null(fd)) {
  bad_rel <- fd$result$reliability; bad_rel$value[2] <- 1.2; bad_rel$value[3] <- NA_real_
  derive("default_nonconverged", "default", list(mut(c("result", "converged"), FALSE),
    mut(c("result", "diagnostics", "optimizer_status"), "not_converged")), "converged = FALSE")
  derive("default_boundary_zero", "default", list(mut(c("result", "variance_components"), vc_with(fd, "animal", 1e-7))), "additive variance at zero")
  derive("default_boundary_negative", "default", list(mut(c("result", "variance_components"), vc_with(fd, "animal", -0.2))), "negative variance")
  derive("default_unconverged_boundary", "default", list(mut(c("result", "variance_components"), vc_with(fd, "animal", 1e-7)),
    mut(c("result", "converged"), FALSE), mut(c("result", "diagnostics", "optimizer_status"), "not_converged")), "not converged and at a boundary")
  derive("default_skip_pev", "default", list(mut(c("result", "prediction_error_variance")), mut(c("result", "reliability")),
    mut(c("result", "diagnostics", "skip_pev_reliability"), TRUE)), "PEV skipped by request")
  derive("default_stochastic", "default", list(mut(c("result", "diagnostics", "loglik_stochastic"), TRUE)), "stochastic loglik")
  derive("default_noncomparable", "default", list(mut(c("result", "diagnostics", "loglik_comparable_across_routes"), FALSE),
    mut(c("result", "diagnostics", "loglik_convention"), "x")), "loglik not comparable across routes")
  derive("default_no_nobs_df", "default", list(mut(c("result", "nobs")), mut(c("result", "df"))), "no nobs or df in the result")
  derive("default_empty_result", "default", list(mut(c("result"), list())), "result with no fields")
  derive("default_bad_reliability", "default", list(mut(c("result", "reliability"), bad_rel)), "reliability outside [0, 1] and NA")
  derive("default_se_numeric", "default", list(mut(c("result", "heritability_se"), 0.31)), "bare numeric heritability SE")
  derive("default_search_boundary", "default", list(mut(c("result", "boundary"), TRUE)), "search boundary flag")
  derive("default_diag_extras", "default", list(mut(c("result", "diagnostics", "vec_num"), c(1.5, 2, 1e-5)),
    mut(c("result", "diagnostics", "vec_chr"), c("a", "b")), mut(c("result", "diagnostics", "vec_lgl"), c(TRUE, NA)),
    mut(c("result", "diagnostics", "nested"), list(a = 1)), mut(c("result", "diagnostics", "big"), 123456789),
    mut(c("result", "diagnostics", "empty"), character()), mut(c("result", "diagnostics", "sym"), as.name("REML"))),
    "diagnostics with assorted value types", calls = c("fit_diagnostics"))
}
fg <- fits[["genomic_Ginv"]]
derive("genomic_boundary_lower", "genomic_Ginv", list(mut(c("result", "genomic_boundary"),
  list(status = "boundary_lower", profile_ratio = 0, numerical_ratio = 1.2e-9))), "genomic boundary reported by the engine",
  calls = c(fit_calls, "marker_effects"))
derive("genomic_boundary_interior", "genomic_Ginv", list(mut(c("result", "genomic_boundary"),
  list(status = "interior", profile_ratio = 0.5, numerical_ratio = 0.5))), "genomic boundary status interior", calls = fit_calls)
fm <- fits[["multivariate"]]
if (!is.null(fm)) {
  r <- fm$result$genetic_correlation; r[1, 2] <- r[2, 1] <- 1
  G0 <- fm$result$genetic_covariance
  G_sing <- G0; G_sing[] <- c(1, 1, 1, 1)
  G_asym <- G0; G_asym[1, 2] <- G_asym[1, 2] + 0.5
  G_indef <- G0; G_indef[] <- c(1, 2, 2, 1)
  G_na <- G0; G_na[1, 1] <- NA_real_
  derive("multivariate_nonconverged", "multivariate", list(mut(c("result", "converged"), FALSE), mut(c("result", "diagnostics", "iterations"), 100L),
    mut(c("result", "diagnostics", "optimizer_status"), "not_converged")), "multivariate not converged", calls = c(fit_calls, mat_calls))
  derive("multivariate_rg_boundary", "multivariate", list(mut(c("result", "genetic_correlation"), r)), "genetic correlation on the boundary", calls = mat_calls)
  derive("multivariate_singular_G", "multivariate", list(mut(c("result", "genetic_covariance"), G_sing)), "singular G", calls = mat_calls)
  derive("multivariate_asymmetric_G", "multivariate", list(mut(c("result", "genetic_covariance"), G_asym)), "asymmetric G", calls = mat_calls)
  derive("multivariate_indefinite_G", "multivariate", list(mut(c("result", "genetic_covariance"), G_indef)), "indefinite G", calls = mat_calls)
  derive("multivariate_nonfinite_G", "multivariate", list(mut(c("result", "genetic_covariance"), G_na)), "G with NA", calls = mat_calls)
  derive("multivariate_fa", "multivariate", list(mut(c("result", "genetic_structure"), "factor_analytic"),
    mut(c("result", "genetic_uniqueness"), c(t1 = 0.31, t2 = 0.22))), "factor-analytic structure with uniqueness", calls = mat_calls)
}
fdm <- fits[["direct_maternal"]]
if (!is.null(fdm)) {
  gc <- fdm$result$genetic_correlation; gc$estimate <- -0.995
  derive("direct_maternal_boundary", "direct_maternal", list(mut(c("result", "genetic_correlation"), gc)),
    "direct-maternal correlation at the boundary", calls = c("genetic_correlation", "heritability", "direct_heritability", "total_heritability"))
  derive("direct_maternal_nonconverged", "direct_maternal", list(mut(c("result", "converged"), FALSE),
    mut(c("result", "diagnostics", "optimizer_status"), "not_converged")), "direct-maternal not converged",
    calls = c("heritability", "direct_heritability", "total_heritability", "variance_components", "logLik"))
}
derive("snp_blup_no_mve", "snp_blup", list(mut(c("result", "marker_variance_explained"))), "marker variance derived from effects",
  calls = c("marker_variance_explained", "marker_effects"))
derive("snp_blup_no_mve_nofreq", "snp_blup", list(mut(c("result", "marker_variance_explained")), mut(c("result", "marker_allele_frequencies"))),
  "marker variance derived, no allele frequencies", calls = c("marker_variance_explained"))
derive("snp_blup_no_mve_nomarkers", "snp_blup", list(mut(c("result", "marker_variance_explained")), mut(c("payload", "markers"))),
  "marker variance missing and no markers in the payload", calls = c("marker_variance_explained"))

set.seed(77)
dat_b <- dat; dat_b$y <- dat_b$y + stats::rnorm(n, 0, 1)
mk("default_other_data", hsquared(y ~ sex + animal(1 | id, pedigree = ped), data = dat_b))

for (nm in names(fits)) {
  if (nm == "default_other_data") next
  d <- derived[[nm]]
  if (is.null(d)) {
    save_case(nm, fits[[nm]], note = "live Julia fit",
      keep = if (grepl("^snp_blup", nm)) c("y", "ids", "markers", "Z") else c("y", "Y", "gamma_labels", "group_of", "ids", "Gamma"),
      full_prints = nm %in% c("default", "multivariate"))
  } else {
    save_case(nm, fits[[nm]], note = d$note, only = d$calls, derived_from = d, full_prints = FALSE)
  }
}

# ---------------------------------------------------------------------------
# Several fits at once: AIC() and BIC() comparability guards, and the LRT.
# ---------------------------------------------------------------------------

multi_names <- intersect(c("default", "ai_reml", "sparse_reml", "default_other_data", "default_nonconverged",
  "default_noncomparable", "relmat", "multivariate", "multivariate_diagonal", "multivariate_nonconverged", "default_stochastic"), names(fits))
pairs <- list(
  c("default", "default"), c("default", "ai_reml"), c("default", "sparse_reml"), c("default", "default_other_data"),
  c("default", "default_nonconverged"), c("default", "default_noncomparable"), c("default", "relmat"),
  c("default", "default_stochastic"), c("multivariate", "multivariate_diagonal"),
  c("multivariate", "multivariate"), c("default", "ai_reml", "sparse_reml"))
pairs <- Filter(function(p) all(p %in% multi_names), pairs)
multi_calls <- list()
for (p in pairs) {
  key <- paste(p, collapse = "+")
  fs <- fits[p]
  multi_calls[[paste0("AIC:", key)]] <- list(fits = p, r = run_call(function() do.call(AIC, unname(fs))))
  # BIC() names its rows after the call's arguments, so call it with arguments called model1, model2, ...
  multi_calls[[paste0("BIC:", key)]] <- list(fits = p, r = run_call(function() {
    env <- list2env(setNames(unname(fs), paste0("model", seq_along(fs))))
    eval(parse(text = sprintf("BIC(%s)", paste0("model", seq_along(fs), collapse = ", "))), env)
  }))
}
lrt_pairs <- list(c("multivariate_diagonal", "multivariate"), c("multivariate", "multivariate_diagonal"), c("multivariate", "multivariate"),
  c("multivariate_nonconverged", "multivariate"), c("default", "default"), c("multivariate_diagonal", "multivariate_repeatability"))
lrt_pairs <- Filter(function(p) all(p %in% names(fits)), lrt_pairs)
for (p in lrt_pairs) {
  key <- paste(p, collapse = "+")
  multi_calls[[paste0("LRT:", key)]] <- list(fits = p, r = run_call(function() covariance_structure_lrt(fits[[p[1]]], fits[[p[2]]])))
}
multi_fit_names <- unique(unlist(lapply(multi_calls, `[[`, "fits")))
parts <- c("\"header\":", enc(header), ",\"fits\":{",
  paste0(q(multi_fit_names), ":", vapply(multi_fit_names, function(nm) {
    pc <- fit_pieces(fits[[nm]], minimal = TRUE, keep = c("y", "Y", "X", "pedigree")); enc(pc)
  }, ""), collapse = ","), "},\"calls\":{",
  paste0(q(names(multi_calls)), ":{\"fits\":", vapply(multi_calls, function(x) enc(x$fits), ""), ",\"result\":",
    vapply(multi_calls, function(x) enc_call(x$r), ""), "}", collapse = ","), "}")
writeLines(paste0("{", paste(parts, collapse = ""), "}"), file.path(out_dir, "multi_fit.json"), useBytes = TRUE)

cat("\nwrote", length(fits) - 1L, "case files and multi_fit.json to", out_dir, "\n")
if (length(failures)) cat("targets that could not be fitted:", paste(names(failures), collapse = ", "), "\n")
