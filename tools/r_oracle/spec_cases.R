# R oracle for the Julia model-spec builder (src/model_spec.jl, src/spec_frame.jl).
#
# Runs R's hs_build_model_spec() and hs_build_bridge_payload() on a fixed list of
# cases and writes inputs plus R's outputs (or R's error) to JSON, so the Julia
# test compares against what R really did. Numbers are written with 17
# significant digits; R's NA is JSON null and R's NaN/Inf are the strings
# "NaN"/"Inf"/"-Inf", so NA and NaN stay distinct.
#
# Usage (from the HSquared.jl root):
#   Rscript tools/r_oracle/spec_cases.R <path-to-hsquared-R-repo> [out.json]
#
# R's CODE is the authority (not its docs): where R stops, the Julia test
# expects Julia to stop with the same condition class and key phrases.

args <- commandArgs(trailingOnly = TRUE)
r_repo <- if (length(args) >= 1L) normalizePath(args[[1L]]) else stop("give the hsquared R repo path")
out_path <- if (length(args) >= 2L) args[[2L]] else "test/fixtures/r_oracle/spec_cases.json"

suppressMessages(pkgload::load_all(r_repo, quiet = TRUE))
# String sorting (factor levels of character columns) depends on the locale;
# the Julia builder sorts like an ordinary English session, so the oracle runs in one.
stopifnot(nzchar(Sys.setlocale("LC_COLLATE", "en_US.UTF-8")), capabilities("ICU"))

r_commit <- system2("git", c("-C", r_repo, "rev-parse", "HEAD"), stdout = TRUE)

# ------------------------------------------------------------ JSON writer

esc <- function(s) {
  s <- gsub("\\", "\\\\", s, fixed = TRUE)
  s <- gsub("\"", "\\\"", s, fixed = TRUE)
  s <- gsub("\n", "\\n", s, fixed = TRUE)
  s <- gsub("\r", "\\r", s, fixed = TRUE)
  s <- gsub("\t", "\\t", s, fixed = TRUE)
  paste0("\"", s, "\"")
}
num1 <- function(e) {
  if (is.nan(e)) "\"NaN\""
  else if (is.na(e)) "null"
  else if (is.infinite(e)) (if (e > 0) "\"Inf\"" else "\"-Inf\"")
  else sprintf("%.17g", e)
}
arr <- function(items) paste0("[", paste(items, collapse = ","), "]")
obj <- function(nms, items) {
  if (length(nms) == 0L) return("{}")
  paste0("{", paste(paste0(vapply(nms, esc, ""), ":", items), collapse = ","), "}")
}
atomic <- function(x) {
  items <- if (is.logical(x)) vapply(x, function(e) if (is.na(e)) "null" else if (e) "true" else "false", "")
  else if (is.integer(x)) vapply(x, function(e) if (is.na(e)) "null" else as.character(e), "")
  else if (is.numeric(x)) vapply(x, num1, "")
  else if (is.character(x)) vapply(x, function(e) if (is.na(e)) "null" else esc(e), "")
  else stop("cannot encode atomic of class ", class(x)[1L])
  if (length(items) == 1L && is.null(names(x))) items else arr(unname(items))
}
enc <- function(x) {
  if (is.null(x)) return("null")
  if (inherits(x, "Matrix")) {
    tr <- Matrix::summary(Matrix::Matrix(x, sparse = TRUE))
    o <- order(tr$j, tr$i)
    return(obj(c("$t", "nrow", "ncol", "i", "j", "x"), c(
      esc("sparse"), nrow(x), ncol(x), arr(tr$i[o]), arr(tr$j[o]), arr(vapply(tr$x[o], num1, ""))
    )))
  }
  if (is.matrix(x)) {
    return(obj(c("$t", "nrow", "ncol", "data", "rownames", "colnames"), c(
      esc("matrix"), nrow(x), ncol(x),
      arr(unname(if (is.logical(x)) vapply(as.vector(x), function(e) if (is.na(e)) "null" else tolower(e), "")
        else if (is.character(x)) vapply(as.vector(x), function(e) if (is.na(e)) "null" else esc(e), "")
        else vapply(as.vector(x), num1, ""))),
      if (is.null(rownames(x))) "null" else arr(vapply(rownames(x), esc, "")),
      if (is.null(colnames(x))) "null" else arr(vapply(colnames(x), esc, ""))
    )))
  }
  if (is.data.frame(x)) return(enc(as.list(x)))
  if (is.list(x)) {
    if (!is.null(names(x))) return(obj(names(x), vapply(x, enc, "")))
    return(arr(vapply(x, enc, "")))
  }
  if (is.factor(x)) return(enc(as.character(x)))
  atomic(x)
}

# Data columns keep R's type, so the Julia side can rebuild factor/character/logical.
col_json <- function(name, x) {
  type <- if (is.factor(x)) "factor" else if (is.logical(x)) "logical" else if (is.integer(x)) "integer" else
    if (is.numeric(x)) "numeric" else if (is.character(x)) "character" else stop("column type")
  obj(c("name", "type", "values", "levels", "ordered"), c(
    esc(name), esc(type),
    arr(unname(if (is.factor(x)) vapply(as.character(x), function(e) if (is.na(e)) "null" else esc(e), "") else if (length(x)) vapply(seq_along(x), function(i) enc(x[i]), "") else character())),
    if (is.factor(x)) arr(vapply(levels(x), esc, "")) else "null",
    if (is.ordered(x)) "true" else "false"
  ))
}
table_json <- function(df) {
  rn <- if (is.data.frame(df)) NULL else NULL
  obj(c("$t", "columns"), c(esc("table"), arr(vapply(names(df), function(n) col_json(n, df[[n]]), ""))))
}
named_chr_json <- function(x) obj(c("$t", "names", "values"), c(esc("named_chr"), enc(names(x)), arr(unname(vapply(x, function(e) if (is.na(e)) "null" else esc(e), "")))))
value_json <- function(x) {
  if (is.data.frame(x)) table_json(x)
  else if (is.matrix(x)) enc(x)
  else if (is.character(x) && !is.null(names(x))) named_chr_json(x)
  else obj(c("$t", "values"), c(esc("vector"), arr(if (length(x)) vapply(seq_along(x), function(i) enc(x[i]), "") else character())))
}

# Formula AST in the normal form of FORMULA-CONTRACT.md.
ast <- function(x) {
  if (is.symbol(x)) return(obj("s", esc(as.character(x))))
  if (is.call(x)) {
    nm <- names(x)
    head <- if (is.symbol(x[[1L]])) esc(as.character(x[[1L]])) else ast(x[[1L]])
    items <- if (length(x) > 1L) vapply(as.list(x)[-1L], ast, "") else character()
    nms <- if (is.null(nm)) rep("", length(x) - 1L) else nm[-1L]
    return(obj(c("c", "a", "n"), c(head, arr(items), arr(vapply(nms, esc, "")))))
  }
  if (is.null(x)) return(obj("null", "true"))
  if (is.logical(x) && length(x) == 1L && is.na(x)) return(obj("na", "true"))
  if (is.logical(x)) return(obj("b", if (x) "true" else "false"))
  if (is.character(x)) return(obj("str", esc(x)))
  if (is.numeric(x)) {
    if (x == floor(x) && abs(x) < 2^53) return(obj("i", sprintf("%.0f", x)))
    return(obj("f", num1(x)))
  }
  stop("cannot encode AST node of class ", class(x)[1L])
}

# ------------------------------------------------------------ case runner

hs_text <- function(x) paste(deparse(x, width.cutoff = 500L), collapse = " ")

contract_spec <- function(spec) {
  d <- spec$fixed$design
  ctr <- spec$fixed$contrasts
  list(
    fixed_formula_text = hs_text(spec$fixed_formula),
    family = list(family = spec$family$family, link = spec$family$link),
    method = spec$method,
    response = spec$response,
    fixed = list(
      terms = spec$fixed$terms,
      design = unname(d),
      colnames = colnames(d),
      contrasts = if (length(ctr)) lapply(ctr, as.character) else NULL
    ),
    random = spec$random,
    target_text = spec$bridge$target
  )
}

cases <- list()
add <- function(id, f, data = NULL, objects = list(), family = gaussian(), REML = TRUE,
                allow = "gaussian", keys = character(), tol = 1e-14, stage = 1L, bundle = NULL,
                warn_keys = character()) {
  if (id %in% names(cases)) stop("duplicate case id ", id)
  cases[[id]] <<- list(id = id, f = f, data = data, objects = objects, family = family, REML = REML,
    allow = allow, keys = keys, tol = tol, stage = stage, bundle = bundle, warn_keys = warn_keys)
}

problems <- character()
run_case <- function(cs) {
  env <- list2env(cs$objects, parent = globalenv())
  fml <- stats::as.formula(cs$f, env = env)
  data <- if (!is.null(cs$bundle)) do.call(hs_data, cs$bundle) else cs$data
  warns <- list()
  res <- withCallingHandlers(
    tryCatch({
      spec <- hs_build_model_spec(fml, data, cs$family, cs$REML, allow_families = cs$allow)
      payload <- hs_build_bridge_payload(spec)
      list(ok = TRUE, spec = contract_spec(spec), payload = unclass(payload))
    }, error = function(e) {
      cls <- if (inherits(e, "hsquared_unsupported_syntax")) "hsquared_unsupported_syntax" else
        if (inherits(e, "hsquared_out_of_range")) "hsquared_out_of_range" else "error"
      list(ok = FALSE, class = cls, message = conditionMessage(e))
    }),
    warning = function(w) {
      cls <- if (inherits(w, "hsquared_zero_one_markers")) "hsquared_zero_one_markers" else "warning"
      warns[[length(warns) + 1L]] <<- list(class = cls, message = conditionMessage(w))
      invokeRestart("muffleWarning")
    }
  )
  for (k in cs$keys) {
    if (isTRUE(res$ok) || !grepl(k, res$message, fixed = TRUE)) {
      problems <<- c(problems, paste0(cs$id, ": key phrase not found in R's message: ", k,
        if (!isTRUE(res$ok)) paste0("\n    message: ", res$message) else " (R did not stop)"))
    }
  }
  if (length(cs$keys) == 0L && !isTRUE(res$ok)) problems <<- c(problems, paste0(cs$id, ": unexpectedly refused: ", res$message))
  res$warnings <- warns
  for (k in cs$warn_keys) {
    if (!any(vapply(warns, function(w) grepl(k, w$message, fixed = TRUE), NA))) stop("case ", cs$id, ": warning key missing: ", k)
  }
  res
}

# ------------------------------------------------------------- the cases

ped <- data.frame(
  id = c("a", "b", "c", "d", "e", "f", "g", "h"),
  sire = c(NA, NA, "a", "a", "c", "c", "e", "e"),
  dam = c(NA, NA, "b", "b", "d", "b", "f", "d"),
  stringsAsFactors = FALSE
)
ped_shuf <- ped[c(7L, 3L, 1L, 8L, 5L, 2L, 6L, 4L), ]
rownames(ped_shuf) <- NULL

ids12 <- c("c", "d", "e", "f", "g", "h", "e", "f", "g", "h", "c", "d")
dat <- data.frame(
  y = c(4.1, 5.3, 6.2, 5.8, 7.4, 6.9, 6.0, 5.1, 7.7, 7.0, 4.6, 5.5),
  y2 = c(1.2, 2.9, 3.1, NA, 4.4, 3.8, 3.3, 2.7, 4.9, 4.1, 1.9, 2.2),
  y3 = c(0.4, 0.1, 0.8, 0.9, 1.4, 0.7, 1.1, 0.2, 1.5, 1.0, 0.6, 0.3),
  sex = c("f", "m", "f", "m", "f", "m", "f", "m", "f", "m", "f", "m"),
  treat = c("lo", "mid", "hi", "lo", "mid", "hi", "lo", "mid", "hi", "lo", "mid", "hi"),
  age = c(1.5, 2.5, 3.1, 4.2, 2.2, 3.7, 1.9, 4.4, 2.8, 3.3, 4.0, 1.1),
  z = c(0.3, 1.7, 0.9, 2.2, 1.1, 0.5, 2.9, 1.3, 0.7, 1.9, 2.4, 0.8),
  grp = c(1, 2, 3, 1, 2, 3, 1, 2, 3, 1, 2, 3),
  litter = c("L1", "L1", "L2", "L2", "L3", "L3", "L1", "L2", "L3", "L1", "L2", "L3"),
  dam = c("b", "b", "d", "b", "f", "d", "b", "b", "f", "d", "d", "b"),
  count = c(2L, 5L, 3L, 7L, 4L, 6L, 3L, 9L, 5L, 8L, 2L, 4L),
  succ = c(1L, 3L, 2L, 4L, 2L, 5L, 1L, 6L, 3L, 4L, 1L, 2L),
  fail = c(4L, 2L, 3L, 1L, 3L, 0L, 5L, 2L, 4L, 3L, 6L, 2L),
  bin = c(0, 1, 1, 0, 1, 0, 1, 1, 0, 1, 0, 0),
  flag = c(TRUE, FALSE, TRUE, TRUE, FALSE, FALSE, TRUE, FALSE, TRUE, FALSE, TRUE, TRUE),
  id = ids12,
  stringsAsFactors = FALSE
)
dat$dose <- factor(c("L", "M", "H", "X", "L", "M", "H", "X", "L", "M", "H", "X"), levels = c("L", "M", "H", "X"), ordered = TRUE)
dat$dose3 <- factor(rep(c("a", "b", "c"), 4L), levels = c("a", "b", "c"), ordered = TRUE)
dat$dose5 <- factor(rep(c("v1", "v2", "v3", "v4", "v5"), length.out = 12L), levels = c("v1", "v2", "v3", "v4", "v5"), ordered = TRUE)
dat$line <- factor(rep(c("N", "S"), 6L), levels = c("S", "N"))
animal <- "animal(1 | id, pedigree = ped)"
P <- list(ped = ped)
A <- function(rhs, lhs = "y") paste0(lhs, " ~ ", rhs)
pa <- function(fx) if (nzchar(fx)) paste(fx, "+", animal) else animal

# --- fixed effects ---------------------------------------------------
add("fx_intercept", A(animal), dat, P)
add("fx_char_factor", A(pa("sex")), dat, P)
add("fx_numeric", A(pa("age")), dat, P)
add("fx_sex_age", A(pa("sex + age")), dat, P)
add("fx_interaction_star", A(pa("sex * age")), dat, P)
add("fx_age_sex_colon", A(pa("age + sex:age")), dat, P)
add("fx_colon_only_numeric", A(pa("sex:age")), dat, P)
add("fx_two_factors_star", A(pa("sex * treat")), dat, P)
add("fxr_two_factors_colon_only_rank", A(pa("sex:treat")), dat, P, keys = "design matrix is rank deficient")
add("fx_main_plus_colon", A(pa("sex + sex:treat")), dat, P)
add("fx_three_way", A(pa("sex * treat * age")), dat, P)
add("fx_power_two", A(pa("(sex + treat + age)^2")), dat, P)
add("fx_nested_slash", A(pa("sex/age")), dat, P)
add("fx_no_intercept_zero", A(pa("0 + sex")), dat, P)
add("fx_no_intercept_minus1", A(pa("sex + treat - 1")), dat, P)
add("fx_no_intercept_numeric_first", A(pa("0 + age + sex")), dat, P)
add("fx_no_intercept_interaction", A(pa("0 + sex:treat")), dat, P)
add("fx_intercept_explicit_one", A(pa("1 + age")), dat, P)
add("fx_ordered_four", A(pa("dose")), dat, P)
add("fx_ordered_three", A(pa("dose3 + age")), dat, P, tol = 1e-12)
add("fx_ordered_five", A(pa("dose5")), dat, P, tol = 1e-12)
add("fx_ordered_no_intercept", A(pa("0 + dose3")), dat, P, tol = 1e-12)
add("fx_ordered_by_numeric", A(pa("dose3 * age")), dat, P, tol = 1e-12)
add("fx_explicit_level_order", A(pa("line")), dat, P)
add("fx_logical", A(pa("flag")), dat, P)
add("fx_logical_no_intercept", A(pa("0 + flag + age")), dat, P)
add("fx_integer_column", A(pa("count")), dat, P)
add("fx_I_square", A(pa("age + I(age^2)")), dat, P)
add("fx_I_arith", A(pa("I(age * 2 + z)")), dat, P)
add("fx_log", A(pa("log(age)")), dat, P)
add("fx_log_exp_sqrt", A(pa("log(z) + exp(z) + sqrt(age)")), dat, P)
add("fx_poly2", A(pa("poly(age, 2)")), dat, P, tol = 1e-12)
add("fx_poly3_raw", A(pa("poly(age, 3, raw = TRUE)")), dat, P, tol = 1e-12)
local({
  dat3 <- transform(dat, zz = c(2, 7, 1, 8, 2, 8, 1, 8, 2, 8, 4, 5) / 3, ww = c(3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5, 8))
  add("fx_poly_two_vars", A(pa("poly(age, zz, degree = 2)")), dat3, P, tol = 1e-12)
  add("fx_poly_two_vars_raw", A(pa("poly(age, zz, degree = 2, raw = TRUE)")), dat3, P, tol = 1e-12)
  add("fx_poly_two_vars_default_degree", A(pa("poly(age, zz)")), dat3, P, tol = 1e-12)
  add("fx_poly_three_vars", A(pa("poly(age, zz, ww, degree = 2)")), dat3, P, tol = 1e-12)
  add("fxr_poly_two_vars_positional_degree", A(pa("poly(age, zz, 2)")), dat3, P, keys = "arguments must have the same length")
})
add("fx_poly1", A(pa("poly(age, 1)")), dat, P, tol = 1e-12)
add("fx_poly_by_factor", A(pa("sex * poly(age, 2)")), dat, P, tol = 1e-12)
add("fx_scale", A(pa("scale(age)")), dat, P, tol = 1e-12)
add("fx_factor_of_numeric", A(pa("factor(grp)")), dat, P)
add("fx_char_mixed_case_levels", A(pa("tag")), transform(dat, tag = rep(c("b", "B", "a", "A"), 3L)), P)
add("fx_response_log", A(pa("sex"), "log(y)"), dat, P)
add("fx_caller_variable", A(pa("zcaller")), dat, c(P, list(zcaller = c(5, 3, 8, 1, 9, 2, 7, 4, 6, 0.5, 2.5, 3.5))))
add("fx_unused_removed_term", A(pa("sex + age - age")), dat, P)
add("fxr_unused_level_rank", A(pa("sex")), within(dat, sex <- factor(sex, levels = c("f", "m", "u"))), P, keys = "design matrix is rank deficient")
add("fx_ids_numeric_formatting", "y ~ animal(1 | nid, pedigree = nped)",
  data.frame(y = c(1, 2, 3, 4), nid = c(10, 11, 12, 100000)),
  list(nped = data.frame(id = c(10, 11, 12, 100000), sire = c(0, 0, 10, 10), dam = c(0, 0, 11, 11))))

# --- fixed-effect refusals -------------------------------------------
add("fxr_na_fixed", A(pa("age")), within(dat, age[3] <- NA), P, keys = "Missing values in fixed-effect variables are not implemented")
add("fxr_nan_from_log", A(pa("log(z)")), within(dat, z[2] <- -1), P, keys = "Missing values in fixed-effect variables are not implemented")
add("fxr_na_response", A(pa("age")), within(dat, y[2] <- NA), P, keys = "Missing values in the response are not implemented")
add("fxr_inf_response", A(pa("age")), within(dat, y[2] <- Inf), P, keys = "Response values must be finite")
add("fxr_rank_deficient", A(pa("age + I(age * 2)")), dat, P, keys = "design matrix is rank deficient")
add("fxr_collinear_factors", A(pa("sex + sex2")), within(dat, sex2 <- sex), P, keys = "design matrix is rank deficient")
add("fxr_one_level_char", A(pa("one")), within(dat, one <- "k"), P, keys = "only one observed level")
add("fxr_one_observed_level_factor", A(pa("sex")), within(dat, sex <- factor(rep("f", 12L), levels = c("f", "m"))), P, keys = "only one observed level")
add("fxr_dot_term", "y ~ . + animal(1 | id, pedigree = ped)", dat, P, keys = "all-columns shorthand is not supported")
add("fxr_offset", A(pa("age + offset(z)")), dat, P, keys = "Offset terms")
add("fxr_nested_marker_in_fixed", A(pa("sex:dominance(1 | id)")), dat, P, keys = "cannot appear inside an interaction")
add("fxr_response_character", A(pa("age"), "sex"), dat, P, keys = "numeric Gaussian responses only")
add("fxr_response_logical", A(pa("age"), "flag"), dat, P, keys = "numeric Gaussian responses only")
add("fxr_response_matrix_not_cbind", A(pa("age"), "poly(y, 2)"), dat, P, keys = "must use `cbind(trait1")
add("fx_response_scale_one_column", A(pa("age"), "scale(y)"), dat, P, tol = 1e-12)
add("fxr_variable_not_found", A(pa("nosuchvar")), dat, P, keys = "nosuchvar")
add("fxr_bad_formula_number", A(pa("age + 2")), dat, P, keys = "invalid model formula")

# --- responses and families -----------------------------------------
add("rs_multivariate_two", "cbind(y, y3) ~ sex + animal(1 | id, pedigree = ped)", dat, P)
add("rs_multivariate_missing_cell", "cbind(y, y2) ~ sex + animal(1 | id, pedigree = ped)", dat, P)
add("rs_multivariate_three_permanent", "cbind(y, y2, y3) ~ age + animal(1 | id, pedigree = ped) + permanent(1 | id)", dat, P)
add("rs_cbind_single_column_is_univariate", "cbind(y) ~ sex + animal(1 | id, pedigree = ped)", dat, P)
add("rs_multivariate_derived_column", "cbind(y, y + y3) ~ sex + animal(1 | id, pedigree = ped)", dat, P, keys = "require bare trait columns")
add("rs_multivariate_duplicate_names", "cbind(y, y) ~ sex + animal(1 | id, pedigree = ped)", dat, P, keys = "unique, non-empty trait names")
add("rs_multivariate_all_missing_trait", "cbind(y, y2) ~ sex + animal(1 | id, pedigree = ped)", within(dat, y2 <- NA_real_), P, keys = "at least one observed value")
add("rs_multivariate_inf", "cbind(y, y3) ~ sex + animal(1 | id, pedigree = ped)", within(dat, y3[4] <- Inf), P, keys = "Observed multivariate response values must be finite")
add("rs_multivariate_with_common_env", "cbind(y, y3) ~ sex + animal(1 | id, pedigree = ped) + common_env(1 | litter)", dat, P, keys = "The multivariate path currently supports")
add("rs_poisson", A(pa("sex"), "count"), dat, P, family = poisson(), allow = c("gaussian", "poisson", "binomial"))
add("rs_poisson_not_allowed", A(pa("sex"), "count"), dat, P, family = poisson(), keys = "is not fitted on this path")
add("rs_binomial_bernoulli", A(pa("sex"), "bin"), dat, P, family = binomial(), allow = c("gaussian", "poisson", "binomial"))
add("rs_binomial_counts", "cbind(succ, fail) ~ sex + animal(1 | id, pedigree = ped)", dat, P, family = binomial(), allow = c("gaussian", "poisson", "binomial"))
add("rs_binomial_counts_varying_trials", "cbind(succ, fail) ~ age + animal(1 | id, pedigree = ped) + permanent(1 | id)", dat, P, family = binomial(), allow = c("gaussian", "poisson", "binomial"))
add("rs_binomial_counts_negative", "cbind(succ, fail) ~ sex + animal(1 | id, pedigree = ped)", within(dat, succ[2] <- -1L), P, family = binomial(), allow = c("gaussian", "poisson", "binomial"), keys = "non-negative integers")
add("rs_binomial_counts_fraction", "cbind(s, fail) ~ sex + animal(1 | id, pedigree = ped)", within(dat, s <- succ + 0.5), P, family = binomial(), allow = c("gaussian", "poisson", "binomial"), keys = "non-negative integers")
add("rs_binomial_counts_zero_trials", "cbind(succ, fail) ~ sex + animal(1 | id, pedigree = ped)", within(dat, {succ[1] <- 0L; fail[1] <- 0L}), P, family = binomial(), allow = c("gaussian", "poisson", "binomial"), keys = "at least one trial")
add("rs_binomial_counts_na", "cbind(succ, fail) ~ sex + animal(1 | id, pedigree = ped)", within(dat, succ[3] <- NA), P, family = binomial(), allow = c("gaussian", "poisson", "binomial"), keys = "finite (no NA)")
add("rs_binomial_counts_derived", "cbind(succ, fail + 1) ~ sex + animal(1 | id, pedigree = ped)", dat, P, family = binomial(), allow = c("gaussian", "poisson", "binomial"), keys = "require bare trait columns")
add("rs_binomial_probit_refused", A(pa("sex"), "bin"), dat, P, family = binomial(link = "probit"), allow = c("gaussian", "poisson", "binomial"), keys = "is not fitted on this path")
add("rs_ml_method", A(pa("sex")), dat, P, REML = FALSE)
add("rs_reml_not_logical", A(pa("sex")), dat, P, REML = NA, keys = "`REML` must be")

# --- animal, permanent, common_env, maternal_genetic, iid -------------
add("an_pedigree_shuffled", A(animal), dat, list(ped = ped_shuf))
add("an_bundle_pedigree", A("animal(1 | id)"), NULL, list(),
  bundle = list(phenotypes = dat, pedigree = ped_shuf))
add("an_bundle_explicit_pedigree_wins", A("animal(1 | id, pedigree = ped2)"), NULL, list(ped2 = ped),
  bundle = list(phenotypes = dat, pedigree = ped_shuf))
add("an_bundle_component_name", A("animal(1 | id, pedigree = pedigree)"), NULL, list(pedigree = ped),
  bundle = list(phenotypes = dat, pedigree = ped_shuf))
add("an_data_column_shadows_object", A("animal(1 | id, pedigree = ped)"), within(dat, ped <- 1), list(ped = ped),
  keys = "with at least three columns")
add("an_pedigree_columns_by_name", A("animal(1 | id, pedigree = pg)"), dat,
  list(pg = data.frame(dam = ped$dam, junk = 1, sire = ped$sire, animal = ped$id, stringsAsFactors = FALSE)))
add("an_pedigree_positional_columns", A("animal(1 | id, pedigree = pg)"), dat,
  list(pg = data.frame(x = ped$id, y = ped$sire, z = ped$dam, stringsAsFactors = FALSE)))
add("an_pedigree_parent_zero_and_blank", A("animal(1 | id, pedigree = pg)"), dat,
  list(pg = data.frame(id = ped$id, sire = ifelse(is.na(ped$sire), "0", ped$sire), dam = ifelse(is.na(ped$dam), "", ped$dam), stringsAsFactors = FALSE)))
add("an_factor_id_column", A("animal(1 | id, pedigree = ped)"), within(dat, id <- factor(id)), P)
add("an_permanent", A(pa("sex") |> paste("+ permanent(1 | id)")), dat, P)
add("an_common_env", A(pa("sex") |> paste("+ common_env(1 | litter)")), dat, P)
add("an_maternal_genetic", A(pa("sex") |> paste("+ maternal_genetic(1 | dam)")), dat, P)
add("an_iid_one", A(pa("sex") |> paste("+ (1 | litter)")), dat, P)
add("an_iid_two", A(pa("age") |> paste("+ (1 | litter) + (1 | sex)")), dat, P)
add("an_iid_numeric_group", A(pa("age") |> paste("+ (1 | grp)")), dat, P)
add("an_iid_before_animal", A(paste("(1 | litter) +", animal)), dat, P)
add("an_parenthesised_terms", A(paste("(sex + age) +", animal)), dat, P)
add("an_minus_one_before_animal", A(paste("sex - 1 +", animal)), dat, P)

# --- animal-family refusals --------------------------------------------
add("anr_no_primary", A("sex"), dat, P, keys = "must contain exactly one primary term")
add("anr_two_primaries", A(paste(animal, "+ animal(1 | id, pedigree = ped)")), dat, P, keys = "only one primary effect")
add("anr_animal_after_minus", A(paste(animal, "+ sex - 1")), dat, P, keys = "must contain exactly one primary term")
add("anr_planned_dominance", A(pa("sex") |> paste("+ dominance(1 | id)")), dat, P, keys = "`dominance()` is planned, not implemented")
add("anr_planned_inbreeding", A(pa("sex") |> paste("+ inbreeding(1 | id)")), dat, P, keys = "`inbreeding()` is planned")
add("anr_planned_maternal_env", A(pa("sex") |> paste("+ maternal_env(1 | dam)")), dat, P, keys = "`maternal_genetic(1 | dam)`")
add("anr_planned_marker_scan", A(pa("sex") |> paste("+ marker_scan(1 | id)")), dat, P, keys = "`marker_scan()` is planned")
# group() and unknown_parent_group() as R documents them in formula_status() (R/formula-status.R): reserved, so R stops.
add("anr_planned_group", A(pa("sex") |> paste("+ group(1 | genetic_group)")), dat, P, keys = "`group()` is planned, not implemented")
add("anr_planned_unknown_parent_group", A(pa("sex") |> paste("+ unknown_parent_group(1 | upg)")), dat, P, keys = "`unknown_parent_group()` is planned, not implemented")
add("anr_two_second_effects", A(pa("sex") |> paste("+ permanent(1 | id) + common_env(1 | litter)")), dat, P, keys = "at most one additional random effect")
add("anr_iid_with_second", A(pa("sex") |> paste("+ permanent(1 | id) + (1 | litter)")), dat, P, keys = "cannot be combined with `permanent()`")
add("anr_random_slope", A(pa("sex") |> paste("+ (age | litter)")), dat, P, keys = "Unsupported random-effect term")
add("anr_double_bar", A(pa("sex") |> paste("+ (1 + age || litter)")), dat, P, keys = "Unsupported random-effect term")
add("anr_iid_group_missing_column", A(pa("sex") |> paste("+ (1 | nolitter)")), dat, P, keys = "grouping variable `nolitter` was not found")
add("anr_iid_na_group", A(pa("sex") |> paste("+ (1 | litter)")), within(dat, litter[2] <- NA), P, keys = "cannot contain missing values")
add("anr_iid_group_not_symbol", A(pa("sex") |> paste("+ (1 | interaction(litter, sex))")), dat, P, keys = "bare column name")
add("anr_cov_argument", A("animal(1 | id, pedigree = ped, cov = us())"), dat, P, keys = "`animal()` argument `cov` is reserved")
add("anr_unknown_argument", A("animal(1 | id, pedigree = ped, foo = 1)"), dat, P, keys = "`foo` is planned, not implemented in v0.1")
add("anr_formula_argument", A("animal(formula = 1 | id, pedigree = ped)"), dat, P, keys = "does not accept `formula =`")
add("anr_repeated_argument", A("animal(1 | id, pedigree = ped, pedigree = ped)"), dat, P, keys = "was supplied more than once")
add("anr_two_bars", A("animal(1 | id, 1 | id, pedigree = ped)"), dat, P, keys = "must have one random-effect expression")
add("anr_not_a_bar", A("animal(id, pedigree = ped)"), dat, P, keys = "must be a random-effect expression such as `1 | id`")
add("anr_group_not_in_data", A("animal(1 | nosuch, pedigree = ped)"), dat, P, keys = "grouping variable `nosuch` was not found in `data`")
add("anr_group_not_symbol", A("animal(1 | paste(id), pedigree = ped)"), dat, P, keys = "must be a bare column name")
add("anr_zero_plus_slope_lhs", A("animal(0 + age | id, pedigree = ped)"), dat, P, keys = "Only random-intercept syntax")
add("anr_one_plus_slope_lhs", A("animal(1 + age | id, pedigree = ped)"), dat, P, keys = "Only random-intercept syntax")
add("anr_pedigree_missing", A("animal(1 | id)"), dat, list(), keys = "requires `pedigree = ped`")
add("anr_pedigree_unevaluable", A("animal(1 | id, pedigree = nosuchped)"), dat, list(), keys = "Could not evaluate `pedigree = nosuchped`")
add("anr_pedigree_not_table", A("animal(1 | id, pedigree = 1)"), dat, list(), keys = "with at least three columns")
add("anr_pedigree_two_columns", A("animal(1 | id, pedigree = pg)"), dat, list(pg = ped[, 1:2]), keys = "with at least three columns")
add("anr_pedigree_missing_parent", A("animal(1 | id, pedigree = pg)"), dat,
  list(pg = within(ped, sire[3] <- "zz")), keys = "known parent ID not present as individual IDs: zz")
add("anr_pedigree_two_missing_parents", A("animal(1 | id, pedigree = pg)"), dat,
  list(pg = within(ped, {sire[3] <- "zz"; dam[4] <- "yy"})), keys = "known parent IDs not present as individual IDs: zz, yy")
add("anr_pedigree_duplicate_ids", A("animal(1 | id, pedigree = pg)"), dat, list(pg = rbind(ped, ped[1, ])), keys = "duplicate individual IDs")
add("anr_pedigree_id_zero", A("animal(1 | id, pedigree = pg)"), dat, list(pg = within(ped, id[8] <- "0")), keys = "individual IDs cannot be missing, empty, or `0`")
add("anr_pedigree_self_parent", A("animal(1 | id, pedigree = pg)"), dat, list(pg = within(ped, sire[3] <- "c")), keys = "cannot list an individual as its own parent")
add("anr_pedigree_same_sire_dam", A("animal(1 | id, pedigree = pg)"), dat, list(pg = within(ped, dam[3] <- "a")), keys = "same known sire and dam")
add("anr_pedigree_cycle", A("animal(1 | id, pedigree = pg)"), dat,
  list(pg = data.frame(id = c("a", "b", "c", "d", "e", "f", "g", "h"), sire = c("c", NA, "a", "a", "c", "c", "e", "e"), dam = c(NA, NA, "b", "b", "d", "b", "f", "d"), stringsAsFactors = FALSE)),
  keys = "parent-offspring cycle involving ID")
add("anr_data_ids_not_in_pedigree", A("animal(1 | id, pedigree = pg)"), dat, list(pg = ped[1:6, ]), keys = "contains IDs not present in `pedigree`: g, h")
add("anr_data_id_missing", A("animal(1 | id, pedigree = ped)"), within(dat, id[3] <- NA), P, keys = "cannot contain missing, empty, or `0` IDs")
add("anr_permanent_other_group", A(pa("sex") |> paste("+ permanent(1 | litter)")), dat, P, keys = "must use the same grouping variable as `animal()`")
add("anr_permanent_extra_argument", A(pa("sex") |> paste("+ permanent(1 | id, foo = 1)")), dat, P, keys = "takes no extra arguments")
add("anr_permanent_slope", A(pa("sex") |> paste("+ permanent(age | id)")), dat, P, keys = "Only random-intercept syntax `permanent")
add("anr_common_env_group_missing", A(pa("sex") |> paste("+ common_env(1 | nolitter)")), dat, P, keys = "grouping variable `nolitter` was not found")
add("anr_common_env_na_group", A(pa("sex") |> paste("+ common_env(1 | litter)")), within(dat, litter[2] <- NA), P, keys = "cannot contain missing values")
add("anr_common_env_extra_argument", A(pa("sex") |> paste("+ common_env(1 | litter, foo = 1)")), dat, P, keys = "takes no extra arguments")
add("anr_maternal_dam_not_in_pedigree", A(pa("sex") |> paste("+ maternal_genetic(1 | dam)")), within(dat, dam[2] <- "zz"), P, keys = "Dam(s) not in the pedigree: `zz`")
add("anr_maternal_dam_missing", A(pa("sex") |> paste("+ maternal_genetic(1 | dam)")), within(dat, dam[2] <- NA), P, keys = "Dam(s) not in the pedigree: `NA`")
add("anr_maternal_extra_argument", A(pa("sex") |> paste("+ maternal_genetic(1 | dam, pedigree = ped)")), dat, P, keys = "takes no extra arguments")
add("anr_maternal_group_missing", A(pa("sex") |> paste("+ maternal_genetic(1 | nodam)")), dat, P, keys = "grouping variable `nodam` was not found")
add("anr_rr_with_permanent", A("animal(rr(age, order = 2) | id, pedigree = ped) + permanent(1 | id)"), dat, P, keys = "single-effect", stage = 2L)
add("anr_rr_with_iid", A("animal(rr(age, order = 2) | id, pedigree = ped) + (1 | litter)"), dat, P, keys = "does not (yet) combine with an `animal(rr(...) | id)`", stage = 2L)

# --- the empty-bundle comparison data for stage 2 is defined below ----------
stage2_file <- file.path(dirname(sub("--file=", "", grep("--file=", commandArgs(FALSE), value = TRUE)[1L])), "spec_cases_stage2.R")
if (file.exists(stage2_file)) source(stage2_file, local = TRUE)

# ------------------------------------------------------------------ write

problems <- character()
pieces <- character()
# Inputs shared by many cases are written once and referred to by key.
registry <- new.env()
reg <- function(json) {
  key <- paste0("v", substr(digest::digest(json, algo = "md5"), 1L, 10L))
  if (is.null(registry[[key]])) registry[[key]] <- json
  esc(key)
}
for (cs in cases) {
  res <- run_case(cs)
  data_json <- if (!is.null(cs$data)) reg(table_json(cs$data)) else "null"
  bundle_json <- if (!is.null(cs$bundle)) {
    obj(names(cs$bundle), vapply(cs$bundle, function(v) reg(value_json(v)), ""))
  } else "null"
  objects_json <- obj(names(cs$objects), vapply(cs$objects, function(v) reg(value_json(v)), ""))
  fml <- stats::as.formula(cs$f)
  expect <- if (isTRUE(res$ok)) {
    obj(c("ok", "spec", "payload", "warnings"), c("true", enc(res$spec), enc(res$payload), enc(res$warnings)))
  } else {
    obj(c("ok", "class", "message", "warnings"), c("false", esc(res$class), esc(res$message), enc(res$warnings)))
  }
  pieces <- c(pieces, obj(
    c("id", "stage", "formula", "lhs", "rhs", "family", "link", "REML", "allow", "tol", "keys", "data", "bundle", "objects", "expect"),
    c(esc(cs$id), cs$stage, esc(cs$f), ast(fml[[2L]]), ast(fml[[3L]]), esc(cs$family$family), esc(cs$family$link),
      if (is.na(cs$REML)) "null" else tolower(cs$REML), enc(cs$allow), num1(cs$tol), enc(as.character(cs$keys)),
      data_json, bundle_json, objects_json, expect)
  ))
}
if (length(problems)) {
  writeLines(c("oracle cases that did not behave as declared:", problems), stderr())
  stop("oracle cases did not behave as declared", call. = FALSE)
}
header <- obj(
  c("r_commit", "r_version", "package_version", "locale_collate", "digits", "n_cases", "script"),
  c(esc(r_commit), esc(R.version.string), esc(as.character(utils::packageVersion("hsquared"))), esc(Sys.getlocale("LC_COLLATE")),
    17, length(cases), esc("tools/r_oracle/spec_cases.R"))
)
dir.create(dirname(out_path), showWarnings = FALSE, recursive = TRUE)
keys <- sort(ls(registry))
shared <- obj(keys, vapply(keys, function(k) registry[[k]], ""))
writeLines(paste0("{\"header\":", header, ",\"shared\":", shared, ",\"cases\":", arr(pieces), "}"), out_path)
cat("wrote", length(cases), "cases to", out_path, "\n")
