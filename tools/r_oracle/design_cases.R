#!/usr/bin/env Rscript
# Write test/fixtures/r_oracle/design/<case>.json
#
# Run from the HSquared.jl repo root:
#   Rscript tools/r_oracle/design_cases.R
# Environment: HSQUARED_R_REPO (default: the pinned R worktree).
#
# Each case is one row of the table built by add_case() below. To add a case,
# add one add_case() call. The script rebuilds every input from its own JSON
# before running R on it, so the file always says exactly what R was given.
#
# What R is asked: hsquared(formula, data, control = hs_control(engine = "validate")),
# which parses the formula, builds y, X, Z, ids and the pedigree order in base R,
# and never calls Julia. Then hs_build_bridge_payload() on the validated spec.

args <- commandArgs(FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "common.R"))
oracle_load_hsquared()
root <- normalizePath(file.path(here, "..", ".."))
outdir <- file.path(root, "test", "fixtures", "r_oracle", "design")
dir.create(outdir, recursive = TRUE, showWarnings = FALSE)
hdr <- oracle_header()

CASES <- list()
add_case <- function(name, formula, data, ped = NULL, family = "gaussian",
                     REML = TRUE, mode = "data.frame", caller_vars = list(),
                     collate = NULL, note = "") {
  stopifnot(!name %in% names(CASES))
  CASES[[name]] <<- list(name = name, formula = formula, data = data, ped = ped,
    family = family, REML = REML, mode = mode, caller_vars = caller_vars,
    collate = collate, note = note)
}

# ---- shared small inputs -------------------------------------------------
ids8 <- c("a", "b", "c", "d", "e", "f", "g", "h")
bped <- function() data.frame(
  id = ids8,
  sire = c(NA, NA, NA, NA, "a", "a", "c", "e"),
  dam  = c(NA, NA, NA, NA, "b", "b", "d", "g"),
  stringsAsFactors = FALSE)
bdat <- function() data.frame(
  id = ids8,
  y = c(10.2, 11.5, 9.8, 12.1, 10.9, 11.2, 9.5, 12.4),
  sex = rep(c("f", "m"), 4),
  age = c(1, 2, 3, 5, 4, 6, 8, 7),
  stringsAsFactors = FALSE)
F0 <- "y ~ sex + animal(1 | id, pedigree = ped)"
Fa <- function(fixed) paste0("y ~ ", fixed, " + animal(1 | id, pedigree = ped)")

# ---- fixed-effect cases ----------------------------------------------------
d <- bdat(); d$grp <- factor(rep(c("low", "mid", "high", "mid"), 2), levels = c("low", "mid", "high"))
add_case("factor3_level_order_not_alpha", Fa("grp"), d, bped(),
  note = "levels low, mid, high are not alphabetical; the reference level is the first level.")

d <- bdat(); d$sex <- relevel(factor(d$sex), ref = "m")
add_case("factor_releveled", Fa("sex"), d, bped(),
  note = "relevel() makes m the reference; the dummy column should be sexf.")

d <- bdat(); d$grp <- c("b", "B", "a", "A", "b", "B", "a", "A")
add_case("character_sort_locale_enUS", Fa("grp"), d, bped(), collate = "en_US.UTF-8",
  note = "character column becomes a factor with sort(); order depends on LC_COLLATE.")
add_case("character_sort_locale_C", Fa("grp"), d, bped(), collate = "C",
  note = "same data under the C locale (upper case before lower case).")

d <- bdat(); d$flag <- c(TRUE, FALSE, TRUE, TRUE, FALSE, FALSE, TRUE, FALSE)
add_case("logical_column", Fa("flag"), d, bped(),
  note = "logical covariate gives a flagTRUE column.")

d <- bdat(); d$sz <- factor(rep(c("small", "medium", "large"), length.out = 8),
  levels = c("small", "medium", "large"), ordered = TRUE)
add_case("ordered_factor", Fa("sz"), d, bped(),
  note = "ordered factor uses polynomial contrasts (.L, .Q).")

d <- bdat(); d$grp <- factor(rep(c("x", "y"), 4), levels = c("x", "y", "z_unused"))
add_case("unused_level", Fa("grp"), d, bped(),
  note = "level z_unused has no records; drop.unused.levels = FALSE in R.")

d <- bdat(); d$f2 <- rep(c("u", "u", "v", "v"), 2)
add_case("two_factors_interaction", Fa("sex * f2"), d, bped(),
  note = "2 x 2 fully crossed, two records per cell: full rank.")
d3 <- bdat(); d3$f3 <- rep(c("p", "q", "r", "p"), 2)
add_case("two_factors_interaction_sparse_cells", Fa("sex * f3"), d3, bped(),
  note = "2 x 3 with empty cells and 8 records: R refuses as rank deficient.")
add_case("factor_by_factor_colon", Fa("sex:f2"), d, bped(),
  note = "interaction without main effects.")

add_case("sex_star_age", Fa("sex * age"), bdat(), bped())
add_case("age_colon_sex", Fa("age:sex"), bdat(), bped(),
  note = "interaction without main effects.")
add_case("poly_age_2", Fa("poly(age, 2)"), bdat(), bped(),
  note = "orthogonal polynomial; column names poly(age, 2)1 and poly(age, 2)2.")
add_case("I_age_squared", Fa("age + I(age^2)"), bdat(), bped())
add_case("log_age", Fa("log(age)"), bdat(), bped())
add_case("no_intercept_zero", Fa("0 + sex"), bdat(), bped(),
  note = "0 + factor gives one dummy per level.")
add_case("no_intercept_minus1", Fa("sex - 1"), bdat(), bped())
add_case("no_intercept_zero_numeric", Fa("0 + age"), bdat(), bped())

d <- bdat(); names(d)[names(d) == "age"] <- "body.mass"
add_case("dotted_column_name", Fa("body.mass"), d, bped())
d <- bdat(); names(d)[names(d) == "age"] <- "body mass"
add_case("space_in_column_name_backtick", Fa("`body mass`"), d, bped())

add_case("intercept_only", "y ~ 1 + animal(1 | id, pedigree = ped)", bdat(), bped())
add_case("intercept_only_implicit", "y ~ animal(1 | id, pedigree = ped)", bdat(), bped(),
  note = "no fixed term written at all; R keeps the implicit intercept.")

# ---- missing data ---------------------------------------------------------
d <- bdat(); d$y[c(2, 6)] <- NA
add_case("na_in_response_only", F0, d, bped(),
  note = "R's own comments say NA is kept (na.pass), but the univariate path then refuses it; only cbind() traits may hold NA.")
d <- bdat(); d$sex[3] <- NA
add_case("na_in_fixed_effect", F0, d, bped())
d <- bdat(); d$age[4] <- NA
add_case("na_in_numeric_fixed_effect", Fa("age"), d, bped())
d <- bdat(); d$id[5] <- NA
add_case("na_in_id", F0, d, bped())
d <- bdat(); d$y <- NA_real_
add_case("all_na_response", F0, d, bped())
d <- bdat(); d$y <- NA
add_case("all_na_response_logical", F0, d, bped(),
  note = "NA with no numeric type (logical NA column).")

# ---- pedigree coding and ordering ------------------------------------------
p <- bped(); add_case("parents_coded_NA", F0, bdat(), p)
p <- bped(); p$sire[is.na(p$sire)] <- "0"; p$dam[is.na(p$dam)] <- "0"
add_case("parents_coded_string_0", F0, bdat(), p,
  note = "\"0\" as unknown parent: is it treated as missing, or as an animal called 0?")
p <- bped(); p$sire[is.na(p$sire)] <- ""; p$dam[is.na(p$dam)] <- ""
add_case("parents_coded_empty_string", F0, bdat(), p)
p <- bped()
p <- p[p$id != "g", ]; p$dam[p$id == "h"] <- "g"; p$sire[p$id == "h"] <- "e"
add_case("parent_not_listed_as_individual", F0, bdat()[bdat()$id != "g", ], p,
  note = "dam g appears only as a parent, not as a row of the pedigree.")
p <- bped()[c(8, 7, 6, 5, 4, 3, 2, 1), ]; rownames(p) <- NULL
add_case("pedigree_shuffled_offspring_first", F0, bdat(), p,
  note = "offspring listed before parents; R sorts parents first and records original_order.")
p <- bped(); p <- rbind(p, data.frame(id = "a", sire = NA, dam = NA))
add_case("pedigree_duplicated_id", F0, bdat(), p)
p <- bped(); p$sire[p$id == "a"] <- "e"; p$dam[p$id == "a"] <- "f"
add_case("pedigree_loop", F0, bdat(), p, note = "a is a child of e and f, which descend from a.")
p <- bped(); p$sire[p$id == "e"] <- "e"
add_case("pedigree_self_parent", F0, bdat(), p)
p <- bped(); p$sire[p$id == "e"] <- "e"; p$dam[p$id == "e"] <- "e"
add_case("pedigree_self_both_parents", F0, bdat(), p)

pz <- data.frame(id = 1:8 + 0, sire = c(0, 0, 0, 0, 1, 1, 3, 5) + 0, dam = c(0, 0, 0, 0, 2, 2, 4, 7) + 0)
d <- bdat(); d$id <- 1:8 + 0
add_case("numeric_ids_zero_for_unknown_parent", F0, d, pz,
  note = "numeric 0 as the unknown-parent code in a numeric pedigree.")

# ---- id coding -------------------------------------------------------------
pn <- data.frame(id = 1:8 + 0, sire = c(NA, NA, NA, NA, 1, 1, 3, 5) + 0,
                 dam = c(NA, NA, NA, NA, 2, 2, 4, 7) + 0)
d <- bdat(); d$id <- 1:8 + 0
add_case("numeric_ids_double", F0, d, pn, note = "ids are doubles in data and pedigree.")
pi <- data.frame(id = 1:8, sire = c(NA, NA, NA, NA, 1L, 1L, 3L, 5L),
                 dam = c(NA, NA, NA, NA, 2L, 2L, 4L, 7L))
d <- bdat(); d$id <- 1:8
add_case("numeric_ids_integer", F0, d, pi, note = "ids are integers in data and pedigree.")
d <- bdat(); d$id <- 1:8
add_case("ids_integer_data_double_ped", F0, d, pn, note = "type mismatch between data and pedigree id columns.")
d <- bdat(); d$id <- 1:8 + 0
add_case("ids_double_data_integer_ped", F0, d, pi)
pn2 <- pn; pn2$id <- c(10, 2, 3, 4, 5, 6, 7, 8); pn2$sire[pn2$sire == 1] <- 10
d <- bdat(); d$id <- c(10, 2:8) + 0
add_case("numeric_ids_ten_vs_two_sort", F0, d, pn2,
  note = "id 10 sorts before 2 as text; checks that order is not by character.")
d <- bdat(); d$id <- factor(ids8)
add_case("factor_id_column", F0, d, bped(), note = "id column is a factor, pedigree is character.")

# ---- records and coverage ---------------------------------------------------
d <- data.frame(id = rep(c("e", "f", "g", "h"), each = 3),
  y = c(10.1, 10.4, 10.3, 11.2, 11.0, 11.5, 9.6, 9.9, 9.4, 12.2, 12.5, 12.0),
  sex = rep(c("f", "m"), 6), age = rep(1:3, 4), stringsAsFactors = FALSE)
add_case("repeated_records_per_animal", F0, d, bped(),
  note = "three records per animal; no permanent() term, so R warns that repeats are unmodelled.")
d <- bdat(); d$id[8] <- "zz"
add_case("animal_in_data_not_in_pedigree", F0, d, bped())
p <- bped(); names(p) <- c("animal", "father", "mother")
add_case("pedigree_other_column_names", F0, bdat(), p)
p <- bped(); names(p) <- c("ID", "Sire", "Dam")
add_case("pedigree_capitalised_column_names", F0, bdat(), p)

# ---- design shape ------------------------------------------------------------
d <- bdat(); d$age2 <- 2 * d$age
add_case("rank_deficient_X", Fa("age + age2"), d, bped())
d <- bdat(); d$one <- "only"
add_case("single_level_factor", Fa("one"), d, bped())
d <- bdat(); d$one <- "only"
add_case("single_level_factor_with_other", Fa("sex + one"), d, bped())
add_case("offset_term", Fa("sex + offset(age)"), bdat(), bped())
add_case("dot_in_formula", "y ~ . + animal(1 | id, pedigree = ped)", bdat()[c("id", "y", "sex", "age")], bped(),
  note = "`.` means every other column of data, which includes id.")

# ---- hs_data bundles ----------------------------------------------------------
add_case("hs_data_bundle_supplies_pedigree", "y ~ sex + animal(1 | id, pedigree = pedigree)",
  bdat(), bped(), mode = "hs_data",
  note = "pedigree = pedigree names the bundle component.")
add_case("hs_data_bundle_pedigree_implicit", "y ~ sex + animal(1 | id)",
  bdat(), bped(), mode = "hs_data",
  note = "animal(1 | id) with no pedigree argument; the bundle supplies it.")
cp <- bped(); cp$sire[cp$id == "h"] <- "f"   # caller variable differs from bundle
add_case("hs_data_bundle_name_clash_with_caller", "y ~ sex + animal(1 | id, pedigree = pedigree)",
  bdat(), bped(), mode = "hs_data", caller_vars = list(pedigree = cp),
  note = "bundle has pedigree (h has sire e); a caller variable pedigree has h with sire f. The recorded pedigree order shows which one R used.")
add_case("data_frame_pedigree_caller_only", F0, bdat(), bped(),
  note = "plain data frame; pedigree comes from the caller's variable ped.")

# ---- multivariate responses ---------------------------------------------------
d <- bdat(); d$y2 <- c(5.1, 5.9, 4.8, 6.3, 5.5, 5.6, 4.9, 6.1); d$y2[3] <- NA
add_case("two_traits_cbind_na_in_one", "cbind(y, y2) ~ sex + animal(1 | id, pedigree = ped)", d, bped(),
  note = "NA in one trait only.")
d <- bdat(); d$y2 <- c(5.1, 5.9, 4.8, 6.3, 5.5, 5.6, 4.9, 6.1)
d$y3 <- c(0.1, 0.4, 0.3, 0.9, 0.2, 0.5, 0.7, 0.6); d$y2[3] <- NA
add_case("three_traits_cbind_na_in_one", "cbind(y, y2, y3) ~ sex + animal(1 | id, pedigree = ped)", d, bped())
add_case("two_traits_cbind_no_na", "cbind(y, y2) ~ sex + animal(1 | id, pedigree = ped)",
  transform(bdat(), y2 = c(5.1, 5.9, 4.8, 6.3, 5.5, 5.6, 4.9, 6.1)), bped())

# ---- family and method -------------------------------------------------------
add_case("family_poisson_refused_default", "y ~ sex + animal(1 | id, pedigree = ped)",
  transform(bdat(), y = c(1, 0, 3, 2, 4, 1, 0, 2)), bped(), family = "poisson")
add_case("reml_false", F0, bdat(), bped(), REML = FALSE)

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------
mat_js <- function(m) {
  m <- as.matrix(m); at <- attributes(m)
  rows <- lapply(seq_len(nrow(m)), function(i) arr(unname(as.vector(m[i, , drop = TRUE]))))
  list(type = r_type(as.vector(m)[0]), nrow = nrow(m), ncol = ncol(m),
       colnames = if (is.null(colnames(m))) NULL else arr(colnames(m)),
       rownames = if (is.null(rownames(m))) NULL else arr(rownames(m)),
       rows = rows)
}
sparse_js <- function(Z) {
  s <- Matrix::summary(Matrix::Matrix(Z, sparse = TRUE))
  ord <- order(s$j, s$i)
  list(nrow = nrow(Z), ncol = ncol(Z), nnz = nrow(s),
       i = arr(as.integer(s$i[ord])), j = arr(as.integer(s$j[ord])),
       x = arr(as.double(s$x[ord])),
       colnames = if (is.null(colnames(Z))) NULL else arr(colnames(Z)),
       note = "triplets sorted by column then row; i and j are 1-based")
}
ped_js <- function(p) {
  if (is.null(p)) return(NULL)
  out <- list()
  for (nm in names(p)) {
    v <- p[[nm]]
    out[[nm]] <- if (is.null(v)) NULL else typed(v)
  }
  out
}

run_case <- function(cs) {
  old_col <- Sys.getlocale("LC_COLLATE")
  if (!is.null(cs$collate)) {
    ok <- suppressWarnings(Sys.setlocale("LC_COLLATE", cs$collate))
    if (!nzchar(ok)) stop("cannot set locale ", cs$collate)
  }
  on.exit(Sys.setlocale("LC_COLLATE", old_col), add = TRUE)
  used_locale <- Sys.getlocale("LC_COLLATE")

  data_js <- df_to_js(cs$data)
  ped_in <- if (is.null(cs$ped)) NULL else df_to_js(cs$ped)
  caller_js <- lapply(cs$caller_vars, df_to_js)
  inputs <- list(
    formula = cs$formula, mode = cs$mode, family = cs$family, REML = cs$REML,
    data = data_js, pedigree = ped_in, caller_variables = caller_js,
    lc_collate = used_locale, note = cs$note)

  # rebuild everything from the JSON-ready structure
  dat <- js_to_df(data_js)
  env <- new.env(parent = globalenv())
  ped <- if (is.null(ped_in)) NULL else js_to_df(ped_in)
  if (cs$mode == "data.frame") env$ped <- ped
  for (nm in names(caller_js)) assign(nm, js_to_df(caller_js[[nm]]), envir = env)
  f <- stats::as.formula(cs$formula, env = env)
  data_arg <- if (cs$mode == "hs_data") hs_data(phenotypes = dat, pedigree = ped) else dat
  fam <- switch(cs$family, gaussian = stats::gaussian(), poisson = stats::poisson(),
                binomial = stats::binomial())

  res <- capture(hsquared(f, data_arg, family = fam, REML = cs$REML,
                          control = hs_control(engine = "validate")))
  ans <- list(
    outcome = if (res$ok) "accepted" else "refused",
    warnings = res$warnings, messages = res$messages)
  if (!res$ok) { ans$error <- res$error; return(list(inputs = inputs, answers = ans)) }

  spec <- res$value
  pl <- capture(hs_build_bridge_payload(spec))
  ans$payload_outcome <- if (pl$ok) "built" else "refused"
  if (!pl$ok) ans$payload_error <- pl$error
  ans$spec <- list(
    response_name = spec$response$name,
    multivariate = spec$response$multivariate,
    trait_names = if (is.null(spec$response$trait_names)) NULL else arr(spec$response$trait_names),
    response_values = if (is.matrix(spec$response$values)) mat_js(spec$response$values) else typed(as.numeric(spec$response$values)),
    fixed_terms = arr(spec$fixed$terms),
    X = mat_js(spec$fixed$design),
    X_assign = arr(attr(spec$fixed$design, "assign")),
    contrasts = if (length(spec$fixed$contrasts)) lapply(spec$fixed$contrasts, function(z) arr(as.character(z))) else NULL,
    family = spec$family$family, link = spec$family$link, method = spec$method,
    animal = list(group = spec$random$animal$group,
                  values = typed(spec$random$animal$values),
                  pedigree_source = spec$random$animal$pedigree_source,
                  relationship = spec$random$animal$relationship,
                  design = spec$random$animal$design))
  if (pl$ok) {
    p <- pl$value
    ans$payload <- list(
      payload_version = p$payload_version, method = p$method, family = p$family,
      y = if (is.null(p$y)) NULL else typed(as.numeric(p$y)),
      Y = if (is.null(p$Y)) NULL else mat_js(p$Y),
      X = mat_js(p$X), Z = sparse_js(p$Z),
      ids = typed(p$ids),
      pedigree = list(
        id = typed(p$pedigree$id), sire = typed(p$pedigree$sire), dam = typed(p$pedigree$dam),
        sire_index = typed(p$pedigree$sire_index), dam_index = typed(p$pedigree$dam_index),
        original_order = typed(p$pedigree$original_order)),
      fixed_colnames = arr(p$metadata$fixed_colnames),
      observed_ids = typed(p$metadata$observed_ids),
      observed_id_index = typed(p$metadata$observed_id_index),
      animal_id_column = p$metadata$animal_id_column,
      response_type = p$metadata$response_type,
      relationship_source = p$relationship_source,
      julia_fit_target = p$metadata$julia_fit_target)
  }
  list(inputs = inputs, answers = ans)
}

n_acc <- 0L; n_ref <- 0L
for (nm in names(CASES)) {
  out <- run_case(CASES[[nm]])
  write_fixture(file.path(outdir, paste0(nm, ".json")), hdr, out$inputs, out$answers)
  if (out$answers$outcome == "accepted" && !identical(out$answers$payload_outcome, "refused")) n_acc <- n_acc + 1L else n_ref <- n_ref + 1L
  cat(sprintf("%-45s %s\n", nm, if (out$answers$outcome == "refused") paste0("REFUSED: ", sub("\n.*", "", substr(out$answers$error$message, 1, 90))) else "accepted"))
}
cat(sprintf("\n%d cases written (%d accepted, %d refused) to %s\n", length(CASES), n_acc, n_ref, outdir))
