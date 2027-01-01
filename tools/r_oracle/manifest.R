#!/usr/bin/env Rscript
# Write test/fixtures/r_oracle/manifest.json: the list of files that MUST exist.
# test/test_r_oracle_files.jl fails if any listed file is missing or changed.
# Run after design_cases.R and fit_cases.R:   Rscript tools/r_oracle/manifest.R
args <- commandArgs(FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "common.R"))
root <- normalizePath(file.path(here, "..", ".."))
base <- file.path(root, "test", "fixtures", "r_oracle")
entry <- function(kind, f) {
  js <- jsonlite::fromJSON(f, simplifyVector = FALSE)
  list(kind = kind, name = sub("\\.json$", "", basename(f)), file = paste0(kind, "/", basename(f)),
       file_sha256 = digest::digest(f, algo = "sha256", file = TRUE),
       input_sha256 = js$header$input_sha256, r_commit_sha = js$header$r_commit_sha)
}
des <- lapply(sort(list.files(file.path(base, "design"), "\\.json$", full.names = TRUE)), function(f) entry("design", f))
fit <- lapply(sort(list.files(file.path(base, "fit"), "\\.json$", full.names = TRUE)), function(f) entry("fit", f))
dat <- lapply(sort(list.files(file.path(base, "fit", "_data"), "\\.json$", full.names = TRUE)), function(f)
  list(kind = "fit_data", name = sub("\\.json$", "", basename(f)), file = paste0("fit/_data/", basename(f)),
       file_sha256 = digest::digest(f, algo = "sha256", file = TRUE)))
shas <- unique(vapply(c(des, fit), function(e) e$r_commit_sha, ""))
stopifnot(length(shas) == 1L)
man <- list(r_commit_sha = shas, n_design = length(des), n_fit = length(fit), n_fit_data = length(dat),
            files = c(des, fit, dat))
txt <- to_js(man)
# one file entry per line so a diff reads well
txt <- gsub("\\},\\{\"kind\"", "},\n{\"kind\"", txt)
con <- file(file.path(base, "manifest.json"), "wb"); writeBin(charToRaw(paste0(txt, "\n")), con); close(con)
cat(sprintf("manifest: %d design, %d fit, %d fit data files; R commit %s\n", length(des), length(fit), length(dat), shas))
