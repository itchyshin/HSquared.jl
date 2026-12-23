#!/usr/bin/env Rscript
# Write test/fixtures/r_oracle/names.json: what R prints for print(model_spec()) and print(summary(model_spec())),
# the tables of summary(model_spec()), and the data behind autoplot() (ggplot data, title, subtitle, labels, meta)
# for an hsquared_fit and for an hs_gwas scan.
#   HSQUARED_R_REPO=<hsquared checkout> HSQUARED_JULIA_PROJECT=<an HSquared.jl checkout> Rscript tools/r_oracle/names.R
# The fits are made by R calling that HSquared.jl checkout (the engine); the plot data are R's own code on top.
# Every input is saved in the file (the simulated data are in `inputs`), so the Julia test rebuilds them from the JSON.
# Two fits are plotted again with the engine's plot payloads removed, which is the path that rebuilds the figure.
args <- commandArgs(FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "common.R"))
oracle_load_hsquared()
suppressMessages(library(ggplot2))
grDevices::pdf(NULL)
root <- normalizePath(file.path(here, "..", ".."))
out_path <- file.path(root, "test", "fixtures", "r_oracle", "names.json")
jl_project <- Sys.getenv("HSQUARED_JULIA_PROJECT", "")
stopifnot(nzchar(jl_project))

# ---- the data: a 300-animal pedigree, one trait, two traits with genetic correlation about 0.5, a random regression
set.seed(20261222)
n <- 300L; nf <- 60L
ids <- paste0("b", seq_len(n))
sire <- c(rep(NA_character_, nf), ids[sample(1:30, n - nf, replace = TRUE)])
dam <- c(rep(NA_character_, nf), ids[sample(31:60, n - nf, replace = TRUE)])
breeding <- function() {
  u <- rnorm(n)
  for (i in (nf + 1L):n) u[i] <- 0.5 * (u[match(sire[i], ids)] + u[match(dam[i], ids)]) + sqrt(0.5) * rnorm(1)
  u
}
u1 <- breeding(); u2 <- breeding()
ped <- data.frame(id = ids, sire = sire, dam = dam, stringsAsFactors = FALSE)
dat <- data.frame(id = ids, sex = rep(c("f", "m"), length.out = n), herd = sample(c("h1", "h2", "h3"), n, replace = TRUE),
  y = 10 + u1 + 1.2 * rnorm(n), t1 = 5 + u1 + rnorm(n), t2 = 3 + 0.5 * u1 + 0.9 * u2 + 1.2 * rnorm(n), stringsAsFactors = FALSE)
n_rr <- 120L
age <- rep(c(1, 3, 5, 7), n_rr)
slope <- rnorm(n_rr)
rrd <- data.frame(id = rep(ids[seq_len(n_rr)], each = 4), age = age,
  y = 10 + 0.3 * age + rep(u1[seq_len(n_rr)], each = 4) + rep(slope, each = 4) * (age - 4) / 3 + 0.5 * rnorm(4 * n_rr),
  stringsAsFactors = FALSE)
K <- matrix(0.3, n, n) + 0.7 * diag(n); dimnames(K) <- list(ids, ids)    # relmat(): compound symmetry

# ---- print(model_spec()) and print(summary(model_spec()))
spec_cases <- list(
  univariate  = list(formula = "y ~ sex + animal(1 | id, pedigree = ped)",    expr = quote(model_spec(y ~ sex + animal(1 | id, pedigree = ped), dat))),
  factor      = list(formula = "y ~ herd + animal(1 | id, pedigree = ped)",   expr = quote(model_spec(y ~ herd + animal(1 | id, pedigree = ped), dat))),
  interaction = list(formula = "y ~ sex * herd + animal(1 | id, pedigree = ped)", expr = quote(model_spec(y ~ sex * herd + animal(1 | id, pedigree = ped), dat))),
  no_intercept = list(formula = "y ~ 0 + sex + animal(1 | id, pedigree = ped)", expr = quote(model_spec(y ~ 0 + sex + animal(1 | id, pedigree = ped), dat))),
  cbind       = list(formula = "cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped)", expr = quote(model_spec(cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped), dat))),
  permanent   = list(formula = "y ~ sex + animal(1 | id, pedigree = ped) + permanent(1 | id)", expr = quote(model_spec(y ~ sex + animal(1 | id, pedigree = ped) + permanent(1 | id), dat))),
  common_env  = list(formula = "y ~ sex + animal(1 | id, pedigree = ped) + common_env(1 | herd)", expr = quote(model_spec(y ~ sex + animal(1 | id, pedigree = ped) + common_env(1 | herd), dat))),
  relmat      = list(formula = "y ~ sex + relmat(1 | id, K = K)",             expr = quote(model_spec(y ~ sex + relmat(1 | id, K = K), dat))),
  ml          = list(formula = "y ~ sex + animal(1 | id, pedigree = ped)",    expr = quote(model_spec(y ~ sex + animal(1 | id, pedigree = ped), dat, REML = FALSE)), REML = FALSE)
)
col_js <- function(x) typed(x)
table_js <- function(d) lapply(names(d), function(nm) c(list(name = nm), typed(d[[nm]])))
specs <- lapply(names(spec_cases), function(nm) {
  cs <- spec_cases[[nm]]
  spec <- tryCatch(eval(cs$expr), error = function(e) e)
  if (inherits(spec, "error")) stop("model_spec failed for ", nm, ": ", conditionMessage(spec))
  sm <- summary(spec)
  list(name = nm, formula = cs$formula, REML = if (is.null(cs$REML)) TRUE else cs$REML,
    print = arr(capture.output(print(spec))), summary_print = arr(capture.output(print(sm))),
    model = table_js(sm$model), fixed = table_js(sm$fixed), animal = table_js(sm$animal), julia = table_js(sm$julia))
})

# ---- autoplot() of fits
fits <- list(
  uni = suppressWarnings(hsquared(y ~ sex + animal(1 | id, pedigree = ped), dat)),
  mv = suppressWarnings(hsquared(cbind(t1, t2) ~ sex + animal(1 | id, pedigree = ped), dat)),
  rr = suppressWarnings(hsquared(y ~ animal(rr(age, order = 2) | id, pedigree = ped), rrd,
    control = hs_control(engine = "julia", engine_control = list(target = "random_regression"))))
)
strip <- function(f) { for (k in grep("_plot_data$", names(f$result), value = TRUE)) f$result[[k]] <- NULL; f }
fits$uni_rebuilt <- strip(fits$uni); fits$mv_rebuilt <- strip(fits$mv); fits$rr_rebuilt <- strip(fits$rr)
lab_text <- function(z) if (is.null(z)) NULL else if (is.language(z)) paste(deparse(z), collapse = "") else as.character(z)
df_js <- function(d) lapply(d, function(cl) arr(if (is.factor(cl)) as.character(cl) else cl))
plot_case <- function(name, expr) {
  w <- character()
  res <- tryCatch(withCallingHandlers(expr, warning = function(x) { w <<- c(w, conditionMessage(x)); invokeRestart("muffleWarning") }),
    error = function(e) e)
  if (inherits(res, "error")) return(list(name = name, ok = FALSE, error = conditionMessage(res), warnings = arr(w)))
  stopifnot(inherits(res, "ggplot"))
  meta <- attr(res, "hsquared_meta")
  list(name = name, ok = TRUE, data = df_js(res$data), columns = arr(names(res$data)), title = lab_text(res$labels$title),
    subtitle = lab_text(res$labels$subtitle), xlabel = lab_text(res$labels$x), ylabel = lab_text(res$labels$y),
    meta = lapply(meta, function(z) if (is.null(z)) NULL else arr(as.character(z))), warnings = arr(w))
}
types <- c("variance", "breeding_values", "g_matrix", "g_geometry", "reaction_norm", "rr_eigenfunctions", "rr_surface")
plots <- list()
for (fn in names(fits)) for (ty in types)
  plots[[length(plots) + 1L]] <- c(list(fit = fn, type = ty, options = list()),
    plot_case(paste0(fn, "/", ty), autoplot(fits[[fn]], type = ty)))
extra <- list(
  list("mv", "g_matrix", list(low_h2 = 0.4), quote(autoplot(fits$mv, type = "g_matrix", low_h2 = 0.4))),
  list("mv_rebuilt", "g_matrix", list(low_h2 = 0.4), quote(autoplot(fits$mv_rebuilt, type = "g_matrix", low_h2 = 0.4))),
  list("rr", "reaction_norm", list(n = 7), quote(autoplot(fits$rr, type = "reaction_norm", n = 7))),
  list("rr", "rr_eigenfunctions", list(at = c(2, 4, 6)), quote(autoplot(fits$rr, type = "rr_eigenfunctions", at = c(2, 4, 6)))),
  list("rr", "rr_surface", list(correlation = TRUE), quote(autoplot(fits$rr, type = "rr_surface", correlation = TRUE))),
  list("rr_rebuilt", "rr_surface", list(correlation = TRUE), quote(autoplot(fits$rr_rebuilt, type = "rr_surface", correlation = TRUE)))
)
for (e in extra)
  plots[[length(plots) + 1L]] <- c(list(fit = e[[1]], type = e[[2]], options = e[[3]]),
    plot_case(paste0(e[[1]], "/", e[[2]], "/", paste0(names(e[[3]]), "=", vapply(e[[3]], paste, "", collapse = " "), collapse = ",")), eval(e[[4]])))
plots[[length(plots) + 1L]] <- c(list(fit = "uni", type = "bogus", options = list()),
  plot_case("uni/bogus", autoplot(fits$uni, type = "bogus")))

# ---- autoplot() of marker scans (hs_gwas); the p-values are fixed numbers, one table has non-finite values
gwas_object <- function(p, method) {
  g <- structure(data.frame(marker = paste0("m", seq_along(p)), p_value = p, stringsAsFactors = FALSE), class = c("hs_gwas", "data.frame"))
  attr(g, "scan_method") <- method
  g
}
gwas_in <- list(mixed = list(p = c(0.5, 0.2, 0.001, 0.04, 0.9, 0.3, 1e-6, 0.7), method = "mixed"),
  single = list(p = c(0.5, 0.2, 0.001, 0.04, 0.9, 0.3, 1e-6, 0.7), method = "single"),
  loco = list(p = c(0.5, 0.2, 0.001, 0.04, 0.9, 0.3, 1e-6, 0.7), method = "loco"),
  nonfinite = list(p = c(0.1, NaN, 0.3, 0, 1), method = "mixed"))
for (nm in names(gwas_in)) for (ty in c("manhattan", "qq"))
  plots[[length(plots) + 1L]] <- c(list(fit = paste0("gwas_", nm), type = ty, options = list()),
    plot_case(paste0("gwas_", nm, "/", ty), autoplot(gwas_object(gwas_in[[nm]]$p, gwas_in[[nm]]$method), type = ty)))
stopifnot(sum(vapply(plots, function(z) isTRUE(z$ok), NA)) >= 30)

header <- oracle_header()
header$source <- "tools/r_oracle/names.R"
header$julia_commit_sha <- tryCatch(system2("git", c("-C", jl_project, "rev-parse", "HEAD"), stdout = TRUE), error = function(e) NA_character_)
header$ggplot2_version <- as.character(utils::packageVersion("ggplot2"))
header$note <- "R's own print, summary and autoplot code; the fits are made by the engine checkout in julia_commit_sha."
inputs <- list(
  ped = df_to_js(ped), dat = df_to_js(dat), rr = df_to_js(rrd),
  relmat_K = list(n = n, off_diagonal = 0.3, diagonal_extra = 0.7),
  gwas = lapply(names(gwas_in), function(nm) list(name = nm, scan_method = gwas_in[[nm]]$method, p_value = arr(gwas_in[[nm]]$p))))
writeLines(paste0("{\n\"header\":", to_js(header), ",\n\"inputs\":", to_js(inputs), ",\n\"specs\":", to_js(specs),
  ",\n\"plots\":", to_js(plots), "\n}"), out_path)
cat(sprintf("names: %d model specs, %d plot cases (%d refused) -> %s\n", length(specs), length(plots),
  sum(!vapply(plots, function(z) isTRUE(z$ok), NA)), out_path))
