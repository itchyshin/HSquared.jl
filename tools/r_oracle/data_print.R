#!/usr/bin/env Rscript
# Write test/fixtures/r_oracle/data_print.json: what R's hs_data() refuses (with R's words), and what R prints for
# hs_data, hs_data_status, summary(hs_data) and hs_gwas objects.
#   HSQUARED_R_REPO=<hsquared checkout> Rscript tools/r_oracle/data_print.R
# Every input is written to the file in a typed form; the script rebuilds each input from the JSON alone and
# stops unless that equals the object R was given. The gwas tables are the saved R scans in gwas_cases.json
# (run gwas_cases.R first) plus tables built here to cover NA, NaN, Inf, tiny and large numbers.
args <- commandArgs(FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "common.R"))
oracle_load_hsquared()
root <- normalizePath(file.path(here, "..", ".."))
out_path <- file.path(root, "test", "fixtures", "r_oracle", "data_print.json")

# ---- typed encoding of an input and its decoding from JSON -------------------------------------------------
enc <- function(x) {
  if (is.null(x)) return(NULL)
  if (is.data.frame(x)) {
    cols <- unname(lapply(seq_along(x), function(i) list(name = names(x)[i], type = r_type(x[[i]]), values = arr(x[[i]]))))
    return(list(kind = "df", nrow = nrow(x), columns = cols))
  }
  if (is.matrix(x)) {
    dn <- dimnames(x)
    return(list(kind = "matrix", type = r_type(as.vector(x)), nrow = nrow(x), ncol = ncol(x),
      rownames = if (is.null(dn) || is.null(dn[[1]])) NULL else arr(dn[[1]]),
      colnames = if (is.null(dn) || is.null(dn[[2]])) NULL else arr(dn[[2]]),
      rows = lapply(seq_len(nrow(x)), function(i) arr(unname(x[i, ])))))
  }
  list(kind = "vector", type = r_type(x), values = arr(x))
}
as_type <- function(v, type) {
  v <- unlist(lapply(v, function(z) if (is.null(z)) NA else z))
  if (is.null(v)) v <- logical()
  switch(type, double = as.double(v), integer = as.integer(v), character = as.character(v), logical = as.logical(v),
         stop("type ", type))
}
dec <- function(j) {
  if (is.null(j)) return(NULL)
  switch(j$kind,
    df = {
      cols <- lapply(j$columns, function(cc) as_type(cc$values, cc$type))
      d <- as.data.frame(cols, stringsAsFactors = FALSE, check.names = FALSE, optional = TRUE)
      names(d) <- vapply(j$columns, function(cc) cc$name, "")
      d
    },
    matrix = {
      v <- as_type(unlist(j$rows, recursive = FALSE), j$type)
      m <- matrix(v, nrow = j$nrow, ncol = j$ncol, byrow = TRUE)
      if (!is.null(j$rownames)) rownames(m) <- unlist(j$rownames)
      if (!is.null(j$colnames)) colnames(m) <- unlist(j$colnames)
      m
    },
    vector = as_type(j$values, j$type),
    stop("kind ", j$kind))
}
same_input <- function(a, b) isTRUE(all.equal(a, b, check.attributes = TRUE)) && identical(class(a), class(b))

D <- function(...) data.frame(..., stringsAsFactors = FALSE, check.names = FALSE)
mat <- function(rows, rn = NULL, cn = NULL) {
  m <- do.call(rbind, lapply(rows, function(r) as.double(r)))
  if (!is.null(rn)) rownames(m) <- rn
  if (!is.null(cn)) colnames(m) <- cn
  m
}

# ---- the hs_data cases ----------------------------------------------------------------------------------------
ped5 <- D(id = c("a", "b", "c", "d", "e"), sire = c(NA, NA, "a", "a", "c"), dam = c(NA, NA, "b", "b", "d"))
ph3 <- D(id = c("c", "d", "e"), y = c(1.5, 2.5, 3.5))
mk3 <- D(marker = c("m1", "m2", "m3"), chr = c("1", "1", "2"), pos = c(10, 20, 5))
geno_m <- mat(list(c(0, 1, 2), c(1, 1, 0), c(2, NA, 1)), rn = c("c", "d", "e"), cn = c("m1", "m2", "m3"))
geno_m_nocol <- mat(list(c(0, 1, 2), c(1, 1, 0), c(2, NA, 1)), rn = c("c", "d", "e"))
geno_df <- D(id = c("c", "d", "e"), m1 = c(0, 1, 2), m2 = c(1, 1, NA), m3 = c(2, 0, 1))
expr_m <- mat(list(c(1.5, 2.5), c(0.5, 0.25), c(3, 4)), rn = c("c", "d", "e"), cn = c("g1", "g2"))
expr_m_nocol <- mat(list(c(1.5, 2.5), c(0.5, 0.25), c(3, 4)), rn = c("c", "d", "e"))
expr_df <- D(id = c("c", "d", "x"), g1 = c(1, 2, 3), g2 = c(4, 5, 6))
annot <- D(gene_id = c("g1", "g2", "g3"), chr = c("1", "1", "2"))
env_ph <- D(id = c("c", "d", "e"), y = c(1, 2, 3), site = c("s1", "s2", "s1"))
env <- D(site = c("s1", "s3"), temp = c(10.5, 12))

ok_cases <- list(
  ped_only = list(phenotypes = ph3, pedigree = ped5),
  phenotypes_only = list(phenotypes = ph3),
  repeated_records = list(phenotypes = D(id = c("c", "d", "e", "f", "c"), y = c(1.5, 2.5, 3.5, 4, 5)),
    pedigree = D(id = c("a", "b", "c", "d", "e", "f"), sire = c(NA, NA, "a", "a", "c", "zz"), dam = c(NA, NA, "b", "b", "d", "b"))),
  duplicate_pedigree_id = list(phenotypes = D(id = "c", y = 1),
    pedigree = D(id = c("a", "b", "c", "c"), sire = c(NA, NA, "a", "a"), dam = c(NA, NA, "b", "b"))),
  self_parent = list(phenotypes = D(id = "c", y = 1),
    pedigree = D(id = c("a", "b", "c"), sire = c(NA, NA, "c"), dam = c(NA, "b", "b"))),
  pedigree_other_names = list(phenotypes = ph3,
    pedigree = D(animal = c("a", "b", "c", "d", "e"), father = c(NA, NA, "a", "a", "c"), mother = c(NA, NA, "b", "b", "d"))),
  pedigree_positional = list(phenotypes = ph3,
    pedigree = D(x = c("a", "b", "c", "d", "e"), y = c(NA, NA, "a", "a", "c"), z = c(NA, NA, "b", "b", "d"))),
  genotypes_matrix_no_markers = list(phenotypes = ph3, genotypes = geno_m),
  genotypes_matrix_no_colnames = list(phenotypes = ph3, genotypes = geno_m_nocol),
  genotypes_df = list(phenotypes = ph3, genotypes = geno_df),
  genotypes_repeated_ids = list(phenotypes = ph3, genotypes = D(id = c("c", "c", "d"), m1 = c(0, 1, 2))),
  expression_repeated_rownames = list(phenotypes = ph3, expression = mat(list(c(1, 2), c(3, 4), c(5, 6)), rn = c("c", "c", "d"), cn = c("g1", "g2"))),
  genotypes_df_other_ids = list(phenotypes = ph3, genotypes = D(id = c("c", "x", "y", "z"), m1 = c(0, 1, 2, 1))),
  genotypes_with_markers = list(phenotypes = ph3, pedigree = ped5, genotypes = geno_m, markers = mk3),
  genotypes_df_with_markers = list(phenotypes = ph3, genotypes = geno_df, markers = mk3),
  markers_alone = list(phenotypes = ph3, markers = mk3),
  markers_alias_columns = list(phenotypes = ph3, markers = D(SNP_ID = c("m1", "m2"), Chrom = c("1", "2"), BP = c(100, 250.5))),
  markers_alias_order = list(phenotypes = ph3, markers = D(pos = c(1, 2), chr = c("1", "2"), id = c("m1", "m2"), marker = c("q1", "q2"))),
  markers_numeric_position_text = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c(1, 2), pos = c("5", "7.25"))),
  expression_matrix = list(phenotypes = ph3, expression = expr_m),
  expression_matrix_no_colnames = list(phenotypes = ph3, expression = expr_m_nocol),
  expression_df = list(phenotypes = ph3, expression = expr_df),
  annotation_with_key = list(phenotypes = ph3, expression = expr_m, annotation = annot, annotation_id = "gene_id"),
  annotation_without_expression = list(phenotypes = ph3, annotation = annot, annotation_id = "gene_id"),
  annotation_without_key = list(phenotypes = ph3, expression = expr_m, annotation = annot),
  annotation_duplicates = list(phenotypes = ph3, expression = expr_df,
    annotation = D(gene_id = c("g1", "g1", "g9"), chr = c("1", "1", "2")), annotation_id = "gene_id"),
  environment_with_key = list(phenotypes = env_ph, environment = env, environment_id = "site"),
  environment_without_key = list(phenotypes = env_ph, environment = env),
  environment_duplicates = list(phenotypes = env_ph, environment = D(site = c("s1", "s1", "s2"), temp = c(1, 2, 3)), environment_id = "site"),
  everything = list(phenotypes = env_ph, pedigree = ped5, genotypes = geno_m, markers = mk3, expression = expr_m,
    annotation = annot, annotation_id = "gene_id", environment = env, environment_id = "site"),
  other_id_column = list(phenotypes = D(animal = c("c", "d"), y = c(1, 2)), pedigree = ped5, id = "animal"),
  numeric_ids = list(phenotypes = D(id = c(1, 2, 3), y = c(1, 2, 3)), pedigree = D(id = c(1, 2, 3, 4), sire = c(NA, NA, 1, 1), dam = c(NA, NA, 2, 2)))
)

bad_cases <- list(
  phenotypes_not_frame = list(phenotypes = 1),
  phenotypes_vector = list(phenotypes = c(1, 2)),
  phenotypes_matrix = list(phenotypes = mat(list(c(1, 2)))),
  id_number = list(phenotypes = ph3, id = 1),
  id_empty = list(phenotypes = ph3, id = ""),
  id_na = list(phenotypes = ph3, id = NA_character_),
  id_two = list(phenotypes = ph3, id = c("id", "y")),
  id_absent = list(phenotypes = ph3, id = "animal"),
  phenotype_ids_missing = list(phenotypes = D(id = c("a", NA), y = c(1, 2))),
  phenotype_ids_empty = list(phenotypes = D(id = c("a", ""), y = c(1, 2))),
  phenotype_ids_zero = list(phenotypes = D(id = c("a", "0"), y = c(1, 2))),
  pedigree_not_frame = list(phenotypes = ph3, pedigree = 1),
  pedigree_matrix = list(phenotypes = ph3, pedigree = mat(list(c(1, 2, 3)))),
  pedigree_two_columns = list(phenotypes = ph3, pedigree = D(id = c("c", "d", "e"), sire = NA_character_)),
  pedigree_ids_bad = list(phenotypes = ph3, pedigree = D(id = c("c", "d", NA), sire = NA_character_, dam = NA_character_)),
  pedigree_lacks_one = list(phenotypes = D(id = c("c", "x"), y = c(1, 2)), pedigree = ped5),
  pedigree_lacks_two = list(phenotypes = D(id = c("c", "x", "y", "x"), y = c(1, 2, 3, 4)), pedigree = ped5),
  genotypes_not_frame = list(phenotypes = ph3, genotypes = 1),
  genotypes_matrix_no_rownames = list(phenotypes = ph3, genotypes = mat(list(c(0, 1), c(1, 2)), cn = c("m1", "m2"))),
  genotypes_df_no_id = list(phenotypes = ph3, genotypes = D(a = c(0, 1), b = c(1, 2))),
  genotype_ids_bad = list(phenotypes = ph3, genotypes = D(id = c("c", "0"), m1 = c(0, 1))),
  genotype_matrix_ids_bad = list(phenotypes = ph3, genotypes = mat(list(c(0, 1), c(1, 2)), rn = c("c", ""), cn = c("m1", "m2"))),
  expression_not_frame = list(phenotypes = ph3, expression = "x"),
  expression_matrix_no_rownames = list(phenotypes = ph3, expression = mat(list(c(1, 2)), cn = c("g1", "g2"))),
  expression_df_no_id = list(phenotypes = ph3, expression = D(g1 = c(1, 2))),
  expression_ids_bad = list(phenotypes = ph3, expression = D(id = c("c", NA), g1 = c(1, 2))),
  markers_not_frame = list(phenotypes = ph3, markers = 1),
  markers_matrix = list(phenotypes = ph3, markers = mat(list(c(1, 2, 3)))),
  markers_no_position = list(phenotypes = ph3, markers = D(marker = "m1", chr = "1")),
  markers_nothing_recognised = list(phenotypes = ph3, markers = D(a = "m1", b = "1", c = 5)),
  markers_ids_bad = list(phenotypes = ph3, markers = D(marker = c("m1", ""), chr = c("1", "1"), pos = c(1, 2))),
  markers_duplicate_ids = list(phenotypes = ph3, markers = D(marker = c("m1", "m1"), chr = c("1", "1"), pos = c(1, 2))),
  markers_chromosome_missing = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", NA), pos = c(1, 2))),
  markers_chromosome_empty = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", ""), pos = c(1, 2))),
  markers_position_negative = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", "1"), pos = c(1, -2))),
  markers_position_missing = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", "1"), pos = c(1, NA))),
  markers_position_text = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", "1"), pos = c("1", "abc"))),
  markers_position_inf = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", "1"), pos = c(1, Inf))),
  alignment_matrix_no_colnames = list(phenotypes = ph3, genotypes = geno_m_nocol, markers = mk3),
  alignment_df_no_marker_columns = list(phenotypes = ph3, genotypes = D(id = c("c", "d", "e")), markers = mk3),
  alignment_duplicate_column = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", "1"), pos = c(1, 2)),
    genotypes = mat(list(c(0, 1, 2), c(1, 1, 1), c(2, 2, 2)), rn = c("c", "d", "e"), cn = c("m1", "m2", "m1"))),
  alignment_two_duplicates = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", "1"), pos = c(1, 2)),
    genotypes = mat(list(c(0, 1, 2, 1), c(1, 1, 1, 1), c(2, 2, 2, 2)), rn = c("c", "d", "e"), cn = c("m1", "m2", "m1", "m2"))),
  alignment_missing_from_map = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", "1"), pos = c(1, 2)), genotypes = geno_df),
  alignment_missing_from_genotypes = list(phenotypes = ph3, markers = D(marker = c("m1", "m2", "m3", "m4", "m5"), chr = "1", pos = 1:5 + 0),
    genotypes = geno_df),
  alignment_both = list(phenotypes = ph3, markers = D(marker = c("m1", "q9"), chr = c("1", "1"), pos = c(1, 2)),
    genotypes = D(id = c("c", "d", "e"), m1 = c(0, 1, 2), m7 = c(1, 1, 1))),
  alignment_marker_names_bad = list(phenotypes = ph3, markers = D(marker = c("m1", "m2"), chr = c("1", "1"), pos = c(1, 2)),
    genotypes = mat(list(c(0, 1), c(1, 2), c(0, 0)), rn = c("c", "d", "e"), cn = c("m1", ""))),
  annotation_not_frame = list(phenotypes = ph3, annotation = 1),
  annotation_matrix = list(phenotypes = ph3, annotation = mat(list(c(1, 2)))),
  annotation_id_without_annotation = list(phenotypes = ph3, annotation_id = "gene_id"),
  annotation_id_number = list(phenotypes = ph3, expression = expr_m, annotation = annot, annotation_id = 1),
  annotation_id_empty = list(phenotypes = ph3, expression = expr_m, annotation = annot, annotation_id = ""),
  annotation_id_absent = list(phenotypes = ph3, expression = expr_m, annotation = annot, annotation_id = "feature"),
  annotation_keys_missing = list(phenotypes = ph3, expression = expr_m,
    annotation = D(gene_id = c("g1", NA), chr = c("1", "2")), annotation_id = "gene_id"),
  annotation_keys_empty = list(phenotypes = ph3, expression = expr_m,
    annotation = D(gene_id = c("g1", ""), chr = c("1", "2")), annotation_id = "gene_id"),
  annotation_expression_matrix_no_colnames = list(phenotypes = ph3, expression = expr_m_nocol, annotation = annot, annotation_id = "gene_id"),
  annotation_expression_df_no_features = list(phenotypes = ph3, expression = D(id = c("c", "d", "e")), annotation = annot, annotation_id = "gene_id"),
  environment_not_frame = list(phenotypes = env_ph, environment = 1),
  environment_matrix = list(phenotypes = env_ph, environment = mat(list(c(1, 2)))),
  environment_id_without_environment = list(phenotypes = env_ph, environment_id = "site"),
  environment_id_number = list(phenotypes = env_ph, environment = env, environment_id = 2),
  environment_id_empty = list(phenotypes = env_ph, environment = env, environment_id = ""),
  environment_id_not_in_phenotypes = list(phenotypes = ph3, environment = env, environment_id = "site"),
  environment_id_not_in_environment = list(phenotypes = env_ph, environment = D(place = c("s1", "s2")), environment_id = "site"),
  environment_keys_missing_phenotypes = list(phenotypes = D(id = c("c", "d"), site = c("s1", NA)), environment = env, environment_id = "site"),
  environment_keys_empty_environment = list(phenotypes = env_ph, environment = D(site = c("s1", ""), temp = c(1, 2)), environment_id = "site"),
  first_refusal_wins = list(phenotypes = D(id = c("a", NA), y = c(1, 2)), pedigree = 1, markers = 1, environment_id = "site")
)

run_case <- function(name, args) {
  inputs <- lapply(args, enc)
  js <- jsonlite::fromJSON(to_js(inputs), simplifyVector = FALSE)
  rebuilt <- lapply(js, dec)
  stopifnot(identical(names(rebuilt), names(args)))
  stopifnot(all(vapply(names(args), function(k) same_input(args[[k]], rebuilt[[k]]), NA)))
  res <- capture(do.call(hs_data, rebuilt))
  out <- list(name = name, args = inputs)
  if (!res$ok) {
    out$ok <- FALSE
    out$error <- res$error$message
    out$error_class <- res$error$class
    return(out)
  }
  x <- res$value
  st <- data_status(x)
  sm <- summary(x)
  out$ok <- TRUE
  out$print_hs_data <- arr(capture.output(print(x)))
  out$print_hs_data_status <- arr(capture.output(print(st)))
  out$print_summary <- arr(capture.output(print(sm)))
  out$summary_class <- arr(class(sm))
  out$summary_names <- arr(names(unclass(sm)))
  out$components <- arr(sm$components)
  out$id_map_names <- arr(names(sm$id_map))
  out$warnings <- res$warnings
  out
}
cases <- c(
  lapply(names(ok_cases), function(n) run_case(n, ok_cases[[n]])),
  lapply(names(bad_cases), function(n) run_case(n, bad_cases[[n]])))
stopifnot(all(vapply(cases[seq_along(ok_cases)], function(z) isTRUE(z$ok), NA)))
bad_ok <- vapply(cases[length(ok_cases) + seq_along(bad_cases)], function(z) isTRUE(z$ok), NA)
if (any(bad_ok)) stop("R did not refuse: ", paste(names(bad_cases)[bad_ok], collapse = ", "))
stopifnot(!any(duplicated(vapply(cases, function(z) z$name, ""))))

# R's `data_status()` on something that is not an hs_data object
not_data <- capture(data_status(1))
stopifnot(!not_data$ok)

# ---- the gwas tables ------------------------------------------------------------------------------------------
gj <- jsonlite::fromJSON(file.path(root, "test", "fixtures", "r_oracle", "gwas_cases.json"), simplifyVector = FALSE)
num <- function(v) vapply(v, function(z) {
  if (is.null(z)) return(NA_real_)
  if (is.character(z)) return(switch(z, "NA" = NA_real_, "NaN" = NaN, "Inf" = Inf, "-Inf" = -Inf, as.numeric(z)))
  as.numeric(z)
}, 1)
gwas_object <- function(columns, method, calibration = NULL) {
  d <- data.frame(marker = as.character(unlist(columns$marker)), stringsAsFactors = FALSE)
  for (nm in setdiff(names(columns), "marker")) d[[nm]] <- num(columns[[nm]])
  class(d) <- c("hs_gwas", "data.frame")
  attr(d, "scan_method") <- method
  if (!is.null(calibration)) attr(d, "calibration") <- calibration
  d
}
gwas_case <- function(name, x) {
  cal <- attr(x, "calibration")
  cols <- unname(lapply(names(x), function(nm) {
    v <- unclass(x)[[nm]]
    list(name = nm, type = r_type(v), values = arr(v))
  }))
  list(name = name, scan_method = attr(x, "scan_method"),
    calibration = if (is.null(cal)) NULL else list(calibration_method = cal$calibration_method, alpha = cal$alpha),
    columns = cols, print = arr(capture.output(print(x))),
    print_n3 = arr(capture.output(print(x, n = 3))))
}
gcases <- list()
for (cs in gj$gwas_cases) {
  if (is.null(cs$result)) next
  nm <- paste0("saved_", unlist(cs$name))
  r <- cs$result
  cols <- r$columns
  cal <- r$calibration
  cal_list <- if (is.null(cal)) NULL else list(calibration_method = unlist(cal$calibration_method), alpha = as.numeric(unlist(cal$alpha)))
  x <- gwas_object(cols, unlist(r$scan_method), cal_list)
  gcases[[length(gcases) + 1L]] <- gwas_case(nm, x)
}
# tables built here: every kind of number the printer must lay out
synth <- list(
  marker = c("snp_1", "snp_22", "s3", "a_very_long_marker_name", "m5", "m6", "m7", "m8", "m9"),
  effect = c(0.123456789, -1.5, 2e-5, 100, NA, 0, 3.14159265358979, 1234567.891, -0.000123),
  se = c(0.1, 0.25, 0.5, 1, 2, 4, 8, 16, 32),
  z = c(1.23456789, NaN, Inf, -Inf, 0, 1e10, -2.5, 1e-10, 7),
  chisq = c(1.5, 2.25, 3.125, 4.0625, 0.5, 1e5, 123456.7, 1e-3, 12),
  p_value = c(0.5, 1e-10, 3.2e-300, 1, NA, 0.04999, 1e-5, 2.5e-8, 0.0123456789),
  bonferroni_p = c(1, 1, 1e-5, 1, NA, 0.5, 0.05, 1e-7, 0.1),
  bh_qvalue = c(0.5, 0.123456789, 0.00001234, 1, NA, 0.2, 0.3, 0.4, 0.9999999),
  lod = c(0.3, 9.87654321, 299.5, 0, NA, 1.3, 4.5, 7.25, 0.001))
gcases[[length(gcases) + 1L]] <- gwas_case("synthetic_mixed", gwas_object(synth, "mixed"))
gcases[[length(gcases) + 1L]] <- gwas_case("synthetic_loco", gwas_object(synth, "loco"))
gcases[[length(gcases) + 1L]] <- gwas_case("synthetic_single", gwas_object(synth, "single"))
synth_gw <- c(synth, list(genome_wide_p = c(0.01, 0.02, 0.5, 1, NA, 0.003, 0.0005, 0.3, 0.25)))
gcases[[length(gcases) + 1L]] <- gwas_case("synthetic_single_genome_wide", gwas_object(synth_gw, "single",
  list(calibration_method = "permutation_addone", alpha = 0.05)))
gcases[[length(gcases) + 1L]] <- gwas_case("synthetic_single_genome_wide_alpha", gwas_object(synth_gw, "single",
  list(calibration_method = "permutation_addone", alpha = 0.01)))
gcases[[length(gcases) + 1L]] <- gwas_case("synthetic_short", gwas_object(
  list(marker = c("a", "b"), effect = c(1, 2), se = c(0.5, 0.5), z = c(2, 4), chisq = c(4, 16), p_value = c(0.0455, 6.3e-5),
       bonferroni_p = c(0.09, 1.2e-4), bh_qvalue = c(0.0455, 1.2e-4), lod = c(0.9, 3.9)), "mixed"))
gcases[[length(gcases) + 1L]] <- gwas_case("synthetic_exact_digits", gwas_object(
  list(marker = c("a", "b", "c"), effect = c(0.1, 0.25, 1/3), se = c(1, 2, 3), z = c(1e-15, 1, 1e15), chisq = c(100000, 1e5 + 0.1, 5),
       p_value = c(1e-4, 1e-5, 1e-6), bonferroni_p = c(123456.5, 0.5, 2), bh_qvalue = c(-1, 1, 10), lod = c(1e-300, 1e300, 1)), "mixed"))

# ---- R's format() of numeric columns: the layout rule the gwas table relies on ---------------------------------
set.seed(20261222)
fmt_vec <- function() {
  n <- sample(1:8, 1)
  scale <- sample(c(-12:-1, 0:12, 0, 0, 1, 2, 3), n, replace = TRUE)
  digs <- sample(0:9, n, replace = TRUE)
  v <- round(runif(n, 0.1, 10) * 10^scale, digs)
  v <- v * sample(c(1, 1, 1, -1), n, replace = TRUE)
  special <- runif(n)
  v[special < 0.04] <- NA
  v[special >= 0.04 & special < 0.06] <- NaN
  v[special >= 0.06 & special < 0.08] <- Inf
  v[special >= 0.08 & special < 0.10] <- -Inf
  v[special >= 0.10 & special < 0.14] <- 0
  v
}
fmt_cases <- lapply(seq_len(400), function(i) { v <- fmt_vec(); list(values = arr(v), format = arr(format(v))) })
fmt_cases <- c(fmt_cases, lapply(list(
  c(0.1, 0.12, 0.123), c(1e5, 1e-5), c(123456.7, 0.00012), c(99999.995, 1), c(0.99999999, 1), c(1e15, 1), c(1e-300, 1), c(1e300, 1e-300),
  c(1234567.5, 1), c(0.15, 0.25, 0.35), c(100, 200, 300), c(1e5), c(1e-5), c(0.0001), c(0.0001234), c(NA_real_), c(NaN, 1), c(-1.5, NA),
  c(5e-324, 1), c(1.7976931348623157e308, 1)), function(v) list(values = arr(v), format = arr(format(v)))))
# values at the edge of the 7th digit: eight digits ending in 5, and just below a power of ten
edge <- function() {
  k <- sample(-6:9, 1)
  kind <- sample(1:3, 1)
  if (kind == 1) round(runif(1, 1, 10), 7) * 10^k + 5 * 10^(k - 7)
  else if (kind == 2) 10^k - sample(c(0.5, 0.05, 0.005, 0.0005, 5e-5, 5e-6), 1) * 10^max(k - 4, -8)
  else round(runif(1, 1, 10), 6) * 10^k
}
edge_cases <- lapply(seq_len(300), function(i) {
  v <- c(edge(), if (runif(1) < 0.5) edge() else c(1, 10)[sample(1:2, 1)])
  list(values = arr(v), format = arr(format(v)))
})
fmt_cases <- c(fmt_cases, edge_cases)

# ---- plot(<hsquared_fit>): the numbers and text R hands to base graphics ------------------------------------------
# The graphics calls are recorded (trace), not drawn: a null device takes the drawing.
.rec <- new.env()
rec_start <- function() .rec$calls <- list()
for (fn in c("axis", "segments", "abline")) {
  suppressMessages(trace(fn, where = asNamespace("graphics"), print = FALSE,
    tracer = substitute({ .rec$calls[[length(.rec$calls) + 1L]] <- list(fn = FN, args = as.list(environment())) },
                        list(FN = fn))))
}
suppressMessages(trace("hs_do_graphics_plot", where = asNamespace("hsquared"), print = FALSE,
  tracer = quote(.rec$calls[[length(.rec$calls) + 1L]] <- list(fn = "plot", args = defaults))))
mk_fit <- function(vc = NULL, se = NULL, y = NULL, fitted = NULL) {
  res <- list()
  if (!is.null(vc)) res$variance_components <- vc
  if (!is.null(se)) res$variance_component_se <- se
  if (!is.null(fitted)) res$predictions <- data.frame(.fitted = fitted)
  structure(list(result = res, payload = if (is.null(y)) list() else list(y = y)), class = "hsquared_fit")
}
VC <- function(comp, est) data.frame(component = comp, estimate = est, stringsAsFactors = FALSE)
SE <- function(comp, se) data.frame(component = comp, se = se, stringsAsFactors = FALSE)
plot_fits <- list(
  variance_with_se = list(fit = mk_fit(VC(c("animal", "residual"), c(0.6, 0.9)), SE(c("animal", "residual"), c(0.2, 0.1))), args = list()),
  variance_without_se = list(fit = mk_fit(VC(c("animal", "residual"), c(0.6, 0.9))), args = list()),
  variance_partial_se = list(fit = mk_fit(VC(c("animal", "permanent", "residual"), c(0.6, -0.1, 0.9)), SE(c("residual", "animal"), c(0.1, 0.3))), args = list()),
  variance_se_na = list(fit = mk_fit(VC(c("animal", "residual"), c(0.6, 0.9)), SE(c("animal", "residual"), c(NA, 0.1))), args = list()),
  variance_se_wrong_columns = list(fit = mk_fit(VC(c("animal", "residual"), c(0.6, 0.9)), data.frame(term = c("animal", "residual"), se = c(1, 2))), args = list()),
  variance_prefix = list(fit = mk_fit(VC(c("a", "b"), c(1, 2))), args = list(type = "var")),
  variance_negative = list(fit = mk_fit(VC(c("a", "b"), c(-3, 2)), SE(c("a", "b"), c(0.5, 0.25))), args = list()),
  residuals = list(fit = mk_fit(y = c(1, 2, 3.5, 4), fitted = c(1.5, 1.5, 3, 4.25)), args = list(type = "residuals")),
  residuals_prefix = list(fit = mk_fit(y = c(1, 2), fitted = c(0.5, 2.5)), args = list(type = "res")),
  residuals_no_fitted = list(fit = mk_fit(y = c(1, 2)), args = list(type = "residuals")),
  residuals_no_y = list(fit = mk_fit(fitted = c(1, 2)), args = list(type = "residuals")),
  residuals_lengths_differ = list(fit = mk_fit(y = c(1, 2, 3), fitted = c(1, 2)), args = list(type = "residuals")),
  variance_none = list(fit = mk_fit(), args = list()),
  variance_wrong_columns = list(fit = mk_fit(data.frame(term = "a", value = 1)), args = list()),
  type_wrong = list(fit = mk_fit(VC("a", 1)), args = list(type = "bogus")),
  type_prefix_ambiguous = list(fit = mk_fit(VC("a", 1)), args = list(type = "")))
plot_cases <- lapply(names(plot_fits), function(nm) {
  pf <- plot_fits[[nm]]
  rec_start()
  pdf(NULL)
  res <- capture(do.call(plot, c(list(pf$fit), pf$args)))
  dev.off()
  out <- list(name = nm, type_arg = if (is.null(pf$args$type)) NULL else pf$args$type,
    fit = list(variance_components = if (is.null(pf$fit$result$variance_components)) NULL else enc(pf$fit$result$variance_components),
               variance_component_se = if (is.null(pf$fit$result$variance_component_se)) NULL else enc(pf$fit$result$variance_component_se),
               y = pf$fit$payload$y, fitted = pf$fit$result$predictions$.fitted))
  if (!res$ok) {
    out$ok <- FALSE; out$error <- res$error$message
    return(out)
  }
  out$ok <- TRUE
  out$returns_fit <- identical(res$value, pf$fit)
  keep <- list()
  for (cl in .rec$calls) {
    a <- cl$args
    if (cl$fn == "plot") keep[[length(keep) + 1L]] <- list(fn = "plot", x = arr(a$x), y = arr(a$y), xlim = if (is.null(a$xlim)) NULL else arr(a$xlim),
        ylim = if (is.null(a$ylim)) NULL else arr(a$ylim), xaxt = a$xaxt, xlab = a$xlab, ylab = a$ylab, main = a$main, pch = a$pch)
    if (cl$fn == "axis" && !is.null(a$at)) keep[[length(keep) + 1L]] <- list(fn = "axis", side = a$side, at = arr(a$at), labels = arr(a$labels))
    if (cl$fn == "segments") keep[[length(keep) + 1L]] <- list(fn = "segments", x0 = arr(a$x0), y0 = arr(a$y0), x1 = arr(a$x1), y1 = arr(a$y1))
    if (cl$fn == "abline") keep[[length(keep) + 1L]] <- list(fn = "abline", h = a$h, col = a$col, lty = a$lty)
  }
  out$calls <- keep
  out
})
for (z in plot_cases) if (!isTRUE(z$ok)) cat(z$name, ":", z$error, "\n")
stopifnot(sum(vapply(plot_cases, function(z) isTRUE(z$ok), NA)) >= 8)

header <- oracle_header()
header$source <- "tools/r_oracle/data_print.R"
header$gwas_source <- "test/fixtures/r_oracle/gwas_cases.json (saved R scans) plus tables built in this script"
header$data_status_not_data <- not_data$error$message
writeLines(paste0("{\n\"header\":", to_js(header), ",\n\"cases\":", to_js(cases), ",\n\"gwas\":", to_js(gcases), ",\n\"format\":", to_js(fmt_cases), ",\n\"plot\":", to_js(plot_cases), "\n}"), out_path)
cat(sprintf("data_print: %d hs_data cases (%d refused), %d gwas tables -> %s\n", length(cases),
  sum(!vapply(cases, function(z) isTRUE(z$ok), NA)), length(gcases), out_path))
