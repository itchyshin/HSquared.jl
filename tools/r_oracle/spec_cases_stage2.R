# Stage 2 cases: relationship-matrix terms, metafounders, random regression.
# Sourced by spec_cases.R (shares `add`, `dat`, `ped`, `A`, `pa`, `P`).

gid <- c("c", "d", "e", "f", "g", "h")
mk_spd <- function(ids, seed, off = 0.2) {
  set.seed(seed)
  n <- length(ids)
  M <- crossprod(matrix(rnorm(n * n), n)) / n + diag(n)
  M <- round((M + t(M)) / 2, 6)
  dimnames(M) <- list(ids, ids)
  M
}
Ginv <- mk_spd(gid, 11L)
Ginv_big <- mk_spd(c(gid, "a", "b"), 12L)
Ginv_nonsym <- Ginv; Ginv_nonsym[1, 2] <- Ginv_nonsym[1, 2] + 0.5
Ginv_nodimnames <- unname(Ginv)
Ginv_names_mismatch <- Ginv; colnames(Ginv_names_mismatch) <- rev(gid)
Ginv_indef <- Ginv; Ginv_indef[1, 1] <- -1
Ginv_missing_id <- Ginv[-1L, -1L]
Ginv_nan <- Ginv; Ginv_nan[2, 3] <- NA
Ginv_dupnames <- Ginv; dimnames(Ginv_dupnames) <- list(c("c", "c", gid[-(1:2)]), c("c", "c", gid[-(1:2)]))
Ginv_chr <- matrix(as.character(Ginv), nrow(Ginv), dimnames = dimnames(Ginv))

set.seed(21L)
snp <- function(ids, p = 12L, lo = 0L, hi = 2L) {
  M <- matrix(sample(lo:hi, length(ids) * p, replace = TRUE), length(ids), p,
    dimnames = list(ids, paste0("m", seq_len(p))))
  M
}
M6 <- snp(gid)
M_all <- snp(c("a", "b", "c", "d", "e", "f", "g", "h"))
M_dosage <- M6 + 0; M_dosage[1, 1] <- 0.37; M_dosage[2, 2] <- 1.84
M_01 <- snp(gid, lo = 0L, hi = 1L)
M_centered <- snp(gid, lo = -1L, hi = 1L)
M_mono <- matrix(0L, 6L, 5L, dimnames = list(gid, paste0("m", 1:5)))
M_norows <- unname(M6)
M_dup <- M6; rownames(M_dup)[2] <- "c"
M_na <- M6 + 0; M_na[2, 3] <- NA
M_noname_cols <- M6; colnames(M_noname_cols) <- NULL
M_miss_id <- M6[-1L, ]
M_ped_extra <- rbind(M6, zz = c(0, 1, 2, 0, 1, 2, 0, 1, 2, 0, 1, 2))
M_chr <- matrix(as.character(M6), nrow(M6), dimnames = dimnames(M6))
M_dupcols <- M6; colnames(M_dupcols)[2] <- "m1"

G6df <- data.frame(id = gid, M6, stringsAsFactors = FALSE)

# --- genomic ---------------------------------------------------------
gen <- "genomic(1 | id, Ginv = Ginv)"
G <- list(Ginv = Ginv)
add("ge_ginv", A(gen), dat, G)
add("ge_ginv_fixed", A(paste("sex +", gen)), dat, G)
add("ge_ginv_bigger_than_data", A(gen), dat, list(Ginv = Ginv_big))
add("ger_ginv_with_permanent", A(paste(gen, "+ permanent(1 | id)")), dat, G, keys = "requires an `animal()` primary term, not `genomic()`")
add("ger_ginv_with_common_env", A(paste(gen, "+ common_env(1 | litter)")), dat, G, keys = "requires an `animal()` primary term, not `genomic()`")
add("ger_ginv_with_iid", A(paste(gen, "+ (1 | litter)")), dat, G, keys = "combines only with an `animal(1 | id, pedigree = ped)` primary term, not `genomic()`")
add("ge_markers", A("genomic(1 | id, markers = M)"), dat, list(M = M6))
add("ge_markers_fixed", A("age + genomic(1 | id, markers = M)"), dat, list(M = M6), tol = 1e-12)
add("ge_markers_more_rows", A("genomic(1 | id, markers = M)"), dat, list(M = M_all))
add("ge_markers_dosage", A("genomic(1 | id, markers = M)"), dat, list(M = M_dosage))
add("ge_markers_noname_cols", A("genomic(1 | id, markers = M)"), dat, list(M = M_noname_cols))
add("ge_markers_zero_one_warns", A("genomic(1 | id, markers = M)"), dat, list(M = M_01), warn_keys = "look 0/1 coded")
# In a bundle `markers` is the marker MAP (a data frame), not a dosage matrix.
add("ger_bundle_markers_is_a_map", A("genomic(1 | id, markers = markers)"), NULL, list(),
  bundle = list(phenotypes = dat, markers = data.frame(marker = colnames(M6), chr = 1L, pos = seq_len(ncol(M6)))),
  keys = "must be a numeric marker matrix")
add("ger_data_column_named_Ginv", A(gen), within(dat, Ginv <- 1), G, keys = "`Ginv` must be a numeric matrix")
add("ger_both_args", A("genomic(1 | id, Ginv = Ginv, markers = M)"), dat, list(Ginv = Ginv, M = M6), keys = "takes exactly one of `Ginv` or `markers`")
add("ger_neither_arg", A("genomic(1 | id)"), dat, G, keys = "requires a `Ginv` argument")
add("ger_unknown_arg", A("genomic(1 | id, Ginv = Ginv, foo = 1)"), dat, G, keys = "planned, not implemented")
add("ger_slope", A("genomic(age | id, Ginv = Ginv)"), dat, G, keys = "Only random-intercept syntax")
add("ger_group_not_symbol", A("genomic(1 | paste(id), Ginv = Ginv)"), dat, G, keys = "must be a bare column name")
add("ger_group_missing", A("genomic(1 | nosuch, Ginv = Ginv)"), dat, G, keys = "grouping variable `nosuch` was not found")
add("ger_not_a_bar", A("genomic(id, Ginv = Ginv)"), dat, G, keys = "must be a random-effect expression")
add("ger_ginv_unevaluable", A("genomic(1 | id, Ginv = nosuchmatrix)"), dat, list(), keys = "Could not evaluate")
add("ger_ginv_not_matrix", A("genomic(1 | id, Ginv = 1)"), dat, list(), keys = "must be a numeric matrix")
add("ger_ginv_character", A(gen), dat, list(Ginv = Ginv_chr), keys = "must be a numeric matrix")
add("ger_ginv_nonfinite", A(gen), dat, list(Ginv = Ginv_nan), keys = "must contain only finite")
add("ger_ginv_no_dimnames", A(gen), dat, list(Ginv = Ginv_nodimnames), keys = "row/column names")
add("ger_ginv_dupnames", A(gen), dat, list(Ginv = Ginv_dupnames), keys = "unique, non-missing, nonempty")
add("ger_ginv_names_mismatch", A(gen), dat, list(Ginv = Ginv_names_mismatch), keys = "row and column names must match in order")
add("ger_ginv_nonsymmetric", A(gen), dat, list(Ginv = Ginv_nonsym), keys = "must be symmetric")
add("ger_ginv_indefinite", A(gen), dat, list(Ginv = Ginv_indef), keys = "must be positive definite")
add("ger_ginv_missing_id", A(gen), dat, list(Ginv = Ginv_missing_id), keys = "ids must be present in the `Ginv` dimnames")
add("ger_markers_out_of_range", A("genomic(1 | id, markers = M)"), dat, list(M = M_centered), keys = "closed interval [0, 2]")
add("ger_markers_no_rownames", A("genomic(1 | id, markers = M)"), dat, list(M = M_norows), keys = "row names")
add("ger_markers_dup_rownames", A("genomic(1 | id, markers = M)"), dat, list(M = M_dup), keys = "unique, non-missing, nonempty row names")
add("ger_markers_na", A("genomic(1 | id, markers = M)"), dat, list(M = M_na), keys = "must contain only finite")
add("ger_markers_character", A("genomic(1 | id, markers = M)"), dat, list(M = M_chr), keys = "numeric marker matrix")
add("ger_markers_monomorphic", A("genomic(1 | id, markers = M)"), dat, list(M = M_mono), keys = "polymorphic variation")
add("ger_markers_dup_colnames", A("genomic(1 | id, markers = M)"), dat, list(M = M_dupcols), keys = "column names")
add("ger_markers_missing_id", A("genomic(1 | id, markers = M)"), dat, list(M = M_miss_id), keys = "row names")
add("ger_with_animal", A(paste(animal, "+", gen)), dat, c(P, G), keys = "only one primary effect")
add("ger_with_two_second_effects", A(paste(gen, "+ permanent(1 | id) + common_env(1 | litter)")), dat, G, keys = "requires an `animal()` primary term, not `genomic()`")
add("ger_multivariate", paste("cbind(y, y3) ~ sex +", gen), dat, G, keys = "")

# --- single_step ---------------------------------------------------------
ss <- "single_step(1 | id, Hinv = Hinv)"
H <- list(Hinv = Ginv)
add("ss_hinv", A(ss), dat, H)
add("ss_hinv_fixed", A(paste("sex +", ss)), dat, H)
add("ss_construct", A("single_step(1 | id, pedigree = ped, markers = M)"), dat, list(ped = ped, M = M6))
add("ss_construct_fixed_knobs", A("age + single_step(1 | id, pedigree = ped, markers = M, tau = 1.5, omega = 0.8, blend_weight = 0.1, ridge = 0.01)"),
  dat, list(ped = ped, M = M6), tol = 1e-12)
add("ss_construct_shuffled_pedigree", A("single_step(1 | id, pedigree = ped, markers = M)"), dat, list(ped = ped_shuf, M = M_all[c(8, 3, 1, 5, 2), ]))
add("ss_bundle_shorthand", A("single_step(1 | id)"), NULL, list(),
  bundle = list(phenotypes = dat, pedigree = ped, genotypes = G6df))
add("ss_bundle_markers_override", A("single_step(1 | id, markers = M2)"), NULL, list(M2 = M_all),
  bundle = list(phenotypes = dat, pedigree = ped, genotypes = G6df))
add("ss_bundle_explicit_pedigree", A("single_step(1 | id, pedigree = ped2, markers = M)"), NULL, list(ped2 = ped, M = M6),
  bundle = list(phenotypes = dat, pedigree = ped_shuf))
sgroup <- c(a = "M1", b = "M1", c = NA, d = NA, e = NA, f = NA, g = NA, h = NA)
sgroup2 <- c(a = "M1", b = "M2", c = NA, d = NA, e = NA, f = NA, g = NA, h = NA)
Gam1 <- matrix(1.2, 1L, 1L, dimnames = list("M1", "M1"))
Gam2 <- matrix(c(1.1, 0.3, 0.3, 0.9), 2L, dimnames = list(c("M1", "M2"), c("M1", "M2")))
add("ss_metafounder_construct", A("single_step(1 | id, pedigree = ped, markers = M, group = mfgrp, Gamma = Gam)"), dat,
  list(ped = ped, M = M6, mfgrp = sgroup, Gam = Gam1))
add("ss_metafounder_two_groups", A("single_step(1 | id, pedigree = ped, markers = M, group = mfgrp, Gamma = Gam)"), dat,
  list(ped = ped, M = M6, mfgrp = sgroup2, Gam = Gam2))
add("ssr_hinv_and_markers", A("single_step(1 | id, Hinv = Hinv, markers = M)"), dat, list(Hinv = Ginv, M = M6), keys = "")
add("ssr_neither", A("single_step(1 | id)"), dat, list(), keys = "requires a `Hinv` argument")
add("ssr_group_without_gamma", A("single_step(1 | id, pedigree = ped, markers = M, group = mfgrp)"), dat, list(ped = ped, M = M6, mfgrp = sgroup), keys = "requires both `group` and")
add("ssr_gamma_without_group", A("single_step(1 | id, pedigree = ped, markers = M, Gamma = Gam)"), dat, list(ped = ped, M = M6, Gam = Gam1), keys = "requires both `group` and")
add("ssr_construct_no_markers", A("single_step(1 | id, pedigree = ped)"), dat, list(ped = ped), keys = "requires")
add("ssr_construct_no_pedigree", A("single_step(1 | id, markers = M)"), dat, list(M = M6), keys = "needs a pedigree")
add("ssr_markers_not_in_pedigree", A("single_step(1 | id, pedigree = ped, markers = M)"), dat, list(ped = ped, M = M_ped_extra), keys = "must all be present in the pedigree")
add("ssr_knob_not_number", A("single_step(1 | id, pedigree = ped, markers = M, tau = 'a')"), dat, list(ped = ped, M = M6), keys = "must be a single finite number")
add("ssr_unknown_argument", A("single_step(1 | id, pedigree = ped, markers = M, foo = 1)"), dat, list(ped = ped, M = M6), keys = "planned, not implemented")
add("ssr_hinv_nonsymmetric", A(ss), dat, list(Hinv = Ginv_nonsym), keys = "must be symmetric")
add("ssr_hinv_missing_id", A(ss), dat, list(Hinv = Ginv_missing_id), keys = "ids must be present in the `Hinv` dimnames")
add("ssr_markers_out_of_range", A("single_step(1 | id, pedigree = ped, markers = M)"), dat, list(ped = ped, M = M_centered), keys = "closed interval [0, 2]")

# --- relmat and precision ---------------------------------------------------
Kmat <- mk_spd(gid, 31L)
rm1 <- "relmat(1 | id, K = K)"
add("rm_K", A(rm1), dat, list(K = Kmat), tol = 1e-12)
add("rm_K_fixed", A(paste("sex +", rm1)), dat, list(K = Kmat), tol = 1e-12)
add("rm_Kinv", A("relmat(1 | id, Kinv = K)"), dat, list(K = Kmat))
add("rm_Q", A("relmat(1 | id, Q = K)"), dat, list(K = Kmat))
add("rm_bigger", A(rm1), dat, list(K = mk_spd(c(gid, "a", "b"), 32L)), tol = 1e-12)
add("rmr_with_permanent", A(paste(rm1, "+ permanent(1 | id)")), dat, list(K = Kmat), keys = "not `relmat()`")
add("pr_Q", A("precision(1 | id, Q = Q)"), dat, list(Q = Kmat))
add("pr_Kinv", A("precision(1 | id, Kinv = Q)"), dat, list(Q = Kmat))
add("rmr_none", A("relmat(1 | id)"), dat, list(), keys = "requires a `K` argument")
add("rmr_two", A("relmat(1 | id, K = K, Kinv = K)"), dat, list(K = Kmat), keys = "takes exactly one of")
add("rmr_unknown_arg", A("relmat(1 | id, K = K, foo = 1)"), dat, list(K = Kmat), keys = "planned, not implemented")
add("rmr_slope", A("relmat(age | id, K = K)"), dat, list(K = Kmat), keys = "Only random-intercept syntax")
add("rmr_group_missing", A("relmat(1 | nosuch, K = K)"), dat, list(K = Kmat), keys = "grouping variable `nosuch` was not found")
add("rmr_not_square", A(rm1), dat, list(K = Kmat[, 1:5]), keys = "must be a square matrix")
add("rmr_no_dimnames", A(rm1), dat, list(K = unname(Kmat)), keys = "must have unique, non-missing row/column names")
add("rmr_dimnames_mismatch", A(rm1), dat, list(K = Ginv_names_mismatch), keys = "row and column names must match")
add("rmr_nonsymmetric", A(rm1), dat, list(K = Ginv_nonsym), keys = "must be symmetric")
add("rmr_indefinite", A(rm1), dat, list(K = Ginv_indef), keys = "must be positive definite")
add("rmr_missing_id", A(rm1), dat, list(K = Ginv_missing_id), keys = "ids must be present in the `K` dimnames")
add("rmr_nonfinite", A(rm1), dat, list(K = Ginv_nan), keys = "must contain only finite")
add("rmr_character", A(rm1), dat, list(K = Ginv_chr), keys = "must be a numeric matrix")
add("rmr_unevaluable", A("relmat(1 | id, K = nosuchK)"), dat, list(), keys = "Could not evaluate")
add("prr_K_not_accepted", A("precision(1 | id, K = Q)"), dat, list(Q = Kmat), keys = "planned, not implemented")
add("prr_none", A("precision(1 | id)"), dat, list(), keys = "requires a `Q` argument")

# --- metafounder ---------------------------------------------------------
mf <- "metafounder(1 | id, pedigree = ped, group = mfgrp, Gamma = Gam)"
mfs <- list(ped = ped, mfgrp = sgroup, Gam = Gam1)
add("mf_one_group", A(mf), dat, mfs)
add("mf_one_group_fixed", A(paste("sex +", mf)), dat, mfs)
add("mf_two_groups", A(mf), dat, list(ped = ped, mfgrp = sgroup2, Gam = Gam2))
add("mf_group_data_frame", A(mf), dat, list(ped = ped, mfgrp = data.frame(id = names(sgroup2), group = unname(sgroup2), stringsAsFactors = FALSE), Gam = Gam2))
add("mf_gamma_reordered", A(mf), dat, list(ped = ped, mfgrp = sgroup2, Gam = Gam2[2:1, 2:1]))
add("mf_bundle_pedigree", A("metafounder(1 | id, group = mfgrp, Gamma = Gam)"), NULL, list(mfgrp = sgroup, Gam = Gam1),
  bundle = list(phenotypes = dat, pedigree = ped))
add("mfr_no_group", A("metafounder(1 | id, pedigree = ped, Gamma = Gam)"), dat, list(ped = ped, Gam = Gam1), keys = "requires both `group` and `Gamma`")
add("mfr_no_gamma", A("metafounder(1 | id, pedigree = ped, group = mfgrp)"), dat, list(ped = ped, mfgrp = sgroup), keys = "requires both `group` and `Gamma`")
add("mfr_formula_arg", A("metafounder(formula = 1 | id, pedigree = ped, group = mfgrp, Gamma = Gam)"), dat, mfs, keys = "does not accept `formula =`")
add("mfr_repeated_arg", A("metafounder(1 | id, pedigree = ped, group = mfgrp, group = mfgrp, Gamma = Gam)"), dat, mfs, keys = "supplied more than once")
add("mfr_unknown_arg", A("metafounder(1 | id, pedigree = ped, group = mfgrp, Gamma = Gam, foo = 1)"), dat, mfs, keys = "planned, not implemented")
add("mfr_slope", A("metafounder(age | id, pedigree = ped, group = mfgrp, Gamma = Gam)"), dat, mfs, keys = "Only random-intercept syntax")
add("mfr_group_missing_col", A("metafounder(1 | nosuch, pedigree = ped, group = mfgrp, Gamma = Gam)"), dat, mfs, keys = "grouping variable `nosuch` was not found")
add("mfr_group_unnamed", A(mf), dat, list(ped = ped, mfgrp = unname(sgroup), Gam = Gam1), keys = "must be named by pedigree IDs")
add("mfr_group_missing_ids", A(mf), dat, list(ped = ped, mfgrp = sgroup[1:5], Gam = Gam1), keys = "is missing pedigree id(s)")
add("mfr_group_extra_ids", A(mf), dat, list(ped = ped, mfgrp = c(sgroup, zz = "M1"), Gam = Gam1), keys = "not in the normalized pedigree")
add("mfr_group_dup_ids", A(mf), dat, list(ped = ped, mfgrp = c(sgroup, a = "M1"), Gam = Gam1), keys = "duplicated id")
add("mfr_group_label_missing", A(mf), dat, list(ped = ped, mfgrp = replace(sgroup, "a", NA), Gam = Gam1), keys = "non-missing labels")
# as.matrix() lets a single number stand for a one-group Gamma.
add("mf_gamma_scalar", A(mf), dat, list(ped = ped, mfgrp = sgroup, Gam = 1.2))
add("mfr_gamma_not_numeric", A(mf), dat, list(ped = ped, mfgrp = sgroup, Gam = "a"), keys = "must be a numeric matrix")
add("mfr_gamma_nonsquare", A(mf), dat, list(ped = ped, mfgrp = sgroup2, Gam = Gam2[, 1, drop = FALSE]), keys = "must be square")
add("mfr_gamma_nonfinite", A(mf), dat, list(ped = ped, mfgrp = sgroup, Gam = matrix(NA_real_, 1L, 1L, dimnames = list("M1", "M1"))), keys = "only finite")
add("mfr_gamma_nonsymmetric", A(mf), dat, list(ped = ped, mfgrp = sgroup2, Gam = { g <- Gam2; g[1, 2] <- 0.9; g }), keys = "must be symmetric")
add("mfr_gamma_wrong_size", A(mf), dat, list(ped = ped, mfgrp = sgroup, Gam = Gam2), keys = "one row/column per resolved metafounder group")
add("mfr_gamma_not_psd", A(mf), dat, list(ped = ped, mfgrp = sgroup2, Gam = matrix(c(1, 2, 2, 1), 2L, dimnames = list(c("M1", "M2"), c("M1", "M2")))), keys = "positive semidefinite")
add("mfr_gamma_no_names_two_groups", A(mf), dat, list(ped = ped, mfgrp = sgroup2, Gam = unname(Gam2)), keys = "must have row and column names")
add("mfr_gamma_names_mismatch", A(mf), dat, list(ped = ped, mfgrp = sgroup2, Gam = { g <- Gam2; dimnames(g) <- list(c("M1", "X"), c("M1", "X")); g }), keys = "must match the resolved metafounder group labels")
add("mfr_group_unevaluable", A("metafounder(1 | id, pedigree = ped, group = nosuchgrp, Gamma = Gam)"), dat, list(ped = ped, Gam = Gam1), keys = "Could not evaluate")
add("mfr_gamma_unevaluable", A("metafounder(1 | id, pedigree = ped, group = mfgrp, Gamma = nosuchgam)"), dat, list(ped = ped, mfgrp = sgroup), keys = "Could not evaluate")
add("mfr_pedigree_missing", A("metafounder(1 | id, group = mfgrp, Gamma = Gam)"), dat, list(mfgrp = sgroup, Gam = Gam1), keys = "")

# --- random regression --------------------------------------------------------
rr2 <- "animal(rr(age, order = 2) | id, pedigree = ped)"
add("rr_order2", A(rr2), dat, P)
add("rr_order2_fixed", A(paste("sex +", "animal(rr(age, order = 2) | id, pedigree = ped)")), dat, P)
add("rr_order3", A("animal(rr(age, order = 3) | id, pedigree = ped)"), dat, P)
add("rr_default_order", A("animal(rr(age) | id, pedigree = ped)"), dat, P)
add("rr_covariate_named", A("animal(rr(covariate = age, order = 2) | id, pedigree = ped)"), dat, P)
add("rr_integer_covariate", A("animal(rr(count, order = 2) | id, pedigree = ped)"), dat, P)
add("rr_order1", A("animal(rr(age, order = 1) | id, pedigree = ped)"), dat, P)
add("rrr_unknown_arg", A("animal(rr(age, order = 2, foo = 1) | id, pedigree = ped)"), dat, P, keys = "planned, not implemented")
add("rrr_covariate_missing_col", A("animal(rr(nosuch, order = 2) | id, pedigree = ped)"), dat, P, keys = "was not found in `data`")
add("rrr_covariate_not_numeric", A("animal(rr(sex, order = 2) | id, pedigree = ped)"), dat, P, keys = "must be numeric")
add("rrr_covariate_constant", A("animal(rr(k, order = 2) | id, pedigree = ped)"), within(dat, k <- 3), P, keys = "must vary")
add("rrr_covariate_na", A("animal(rr(age, order = 2) | id, pedigree = ped)"), within(dat, age[3] <- NA), P, keys = "finite, non-missing")
add("rrr_covariate_expression", A("animal(rr(log(age), order = 2) | id, pedigree = ped)"), dat, P, keys = "bare column name")
add("rrr_order_zero", A("animal(rr(age, order = 0) | id, pedigree = ped)"), dat, P, keys = "positive integer")
add("rrr_order_fraction", A("animal(rr(age, order = 1.5) | id, pedigree = ped)"), dat, P, keys = "positive integer")
add("rrr_order_negative", A("animal(rr(age, order = -2) | id, pedigree = ped)"), dat, P, keys = "positive integer")
add("rrr_order_symbol", A("animal(rr(age, order = k) | id, pedigree = ped)"), dat, c(P, list(k = 2)), keys = "literal positive integer")
add("rrr_two_covariates", A("animal(rr(age, z, order = 2) | id, pedigree = ped)"), dat, P, keys = "exactly one covariate")
add("anr_second_effect_needs_animal", A(paste("genomic(1 | id, Ginv = Ginv) + permanent(1 | id)")), dat, G, keys = "")
