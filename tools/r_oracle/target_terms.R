# R's answer when a target is named but the formula lacks its term.
# Usage: HSQUARED_R_REPO=<hsquared> HSQUARED_JULIA_PROJECT=<HSquared.jl> Rscript tools/r_oracle/target_terms.R
repo <- Sys.getenv("HSQUARED_R_REPO")
suppressMessages(devtools::load_all(repo, quiet = TRUE))
ped <- data.frame(id = c("a", "b", "c", "d"), sire = c(NA, NA, "a", "a"), dam = c(NA, NA, "b", "b"))
dat <- data.frame(id = ped$id, y = c(1, 3, 2, 5))
targets <- c("repeatability", "two_effect", "multi_effect", "direct_maternal", "snp_blup", "single_step_construct",
  "metafounder_single_step", "relmat", "precision", "genomic", "single_step", "metafounder", "random_regression",
  "multivariate", "multivariate_repeatability")
answers <- lapply(stats::setNames(targets, targets), function(target) tryCatch({
  hsquared(y ~ animal(1 | id, pedigree = ped), data = dat,
    control = hs_control(engine = "julia", engine_control = list(target = target)))
  stop("R fitted this model; it should refuse")
}, error = conditionMessage))
commit <- system2("git", c("-C", shQuote(repo), "rev-parse", "HEAD"), stdout = TRUE)
writeLines(jsonlite::toJSON(list(r_commit = commit, answers = answers), auto_unbox = TRUE, pretty = TRUE),
  file.path("test", "fixtures", "r_oracle", "target_terms.json"))
