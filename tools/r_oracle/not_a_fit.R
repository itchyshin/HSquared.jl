#!/usr/bin/env Rscript
# Write test/fixtures/r_oracle/not_a_fit.json: what each R `.default` method says when the object is not a fit.
#   HSQUARED_R_REPO=<hsquared checkout> Rscript tools/r_oracle/not_a_fit.R
args <- commandArgs(FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "common.R"))
oracle_load_hsquared()
ns <- readLines(file.path(oracle_r_repo(), "NAMESPACE"))
generics <- sub("^S3method\\((.*),default\\)$", "\\1", grep(",default\\)$", ns, value = TRUE))
messages <- lapply(setNames(generics, generics), function(name)
  tryCatch({ do.call(name, list(1)); stop("no refusal from ", name) }, error = conditionMessage))
writeLines(jsonlite::toJSON(messages, auto_unbox = TRUE, pretty = 1),
           file.path(here, "..", "..", "test", "fixtures", "r_oracle", "not_a_fit.json"))
