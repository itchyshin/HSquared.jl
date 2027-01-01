# Writes test/fixtures/r_oracle/formula_rejects.json: formula texts that R's parser REJECTS.
# The reader in src/formula.jl must refuse each one with an HSFormulaError (it must not read
# more than R reads).  Each text is checked here: the script stops if R accepts one.
#
#   Rscript tools/r_oracle/formula_rejects.R test/fixtures/r_oracle/formula_rejects.json
suppressPackageStartupMessages(library(jsonlite))
out <- commandArgs(trailingOnly = TRUE)
stopifnot(length(out) == 1L)
texts <- c(
  "y ~ a < b < c", "y ~ a != b != c", "y ~ a == b == c", "y ~ a %in%\n% b", "y ~ a %in",
  "y ~ f(TRUE = 1)", "y ~ f(1_0)", "y ~ x\u00a0+ z", "y ~ f(\"\\0\")", "y ~ f(\"\\400\")",
  "y ~ f(2x)", "y ~ 1.5e", "y ~ (a + b", "y ~ a + b)", "y ~ f(a b)", "y ~ 1.2.3", "y ~ f('a)",
  "y ~ `a", "y ~ a +", "~", "y ~ * x", "y ~ a $ 1", "y ~ f(= 1)", "y ~ f(\"\\q\")",
  "y ~ 100000000000000000000L2"
)
bad <- character()
keep <- character()
for (t in texts) {
  r <- tryCatch({ parse(text = t, keep.source = FALSE); "ok" }, error = function(e) "error")
  if (r == "ok") bad <- c(bad, t) else keep <- c(keep, t)
}
if (length(bad)) stop("R accepts: ", paste(deparse(bad), collapse = ", "))
writeLines(toJSON(list(r_version = R.version.string, count = length(keep), rejected = keep),
                  auto_unbox = TRUE, pretty = TRUE), out)
