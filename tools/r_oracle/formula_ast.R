# Writes test/fixtures/r_oracle/formula_ast.json: every hsquared formula found in the R
# package repo, as source text plus R's own parse tree.  Run from the HSquared.jl root:
#
#   Rscript tools/r_oracle/formula_ast.R <path-to-hsquared-R-repo> test/fixtures/r_oracle/formula_ast.json
#
# Also writes the operator stress formulas defined below (R's own parse of every pair of
# operators, unary operators, `$` and spellings), under "stress".
# A formula is kept when it contains a term hsquared recognises (or a `|`), or sits in an
# hsquared()/model_spec()/formula_status() call.  Where it is found: README.md, vignette
# chunks and inline code, roxygen @examples in R/*.R, tests/testthat/*.R, and string
# constants in that R code.  The text of each formula is its original spelling from the
# file (spaces, line breaks and comments kept); the tree comes from R's parse().
#
# Tree encoding (one JSON object per node):
#   {"s": name}  {"i": "1"}  {"n": "1.5"}  {"str": text}  {"l": true|false}  {"na": true}
#   {"null": true}  {"c": head, "a": [{"v": node, "n": argname?}, ...]}
# Whole numbers written without "." or "e" (or with an L suffix) are "i"; other numbers "n".
suppressPackageStartupMessages(library(jsonlite))
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) == 2L)
repo <- normalizePath(args[1]); out <- args[2]

terms <- c("animal", "genomic", "single_step", "metafounder", "common_env", "maternal_genetic",
           "paternal_genetic", "permanent", "relmat", "precision", "rr", "group", "maternal_env",
           "paternal_env", "cytoplasmic", "dominance", "epistasis", "imprinting", "markers")
hs_calls <- c("hsquared", "model_spec", "formula_status")

# ---- tree encoding -------------------------------------------------------------------
encode <- function(x, consts) {
  if (is.symbol(x)) return(list(s = as.character(x)))
  if (is.call(x)) {
    h <- x[[1L]]
    if (!is.symbol(h)) stop("call head is not a name: ", paste(deparse(x), collapse = " "))
    nms <- names(x); if (is.null(nms)) nms <- rep("", length(x))
    a <- lapply(seq_along(x)[-1L], function(k) {
      node <- list(v = encode(x[[k]], consts))
      if (nzchar(nms[k])) node$n <- nms[k]
      node
    })
    return(list(c = as.character(h), a = a))
  }
  if (is.null(x)) return(list(null = TRUE))
  if (is.character(x)) return(list(str = x))
  if (is.logical(x)) { consts$take(); return(if (is.na(x)) list(na = TRUE) else list(l = x)) }
  if (is.numeric(x)) {
    txt <- consts$take()
    if (grepl("^[0-9]+L?$", txt)) return(list(i = sub("L$", "", txt)))
    if (grepl("L$", txt)) return(list(i = sprintf("%d", as.integer(x))))
    if (is.finite(x)) return(list(n = sprintf("%.17g", x)))
    if (txt %in% c("Inf", "NaN")) return(list(n = txt))
    stop("unsupported constant ", txt)
  }
  stop("unsupported constant")
}
const_queue <- function(pd) {
  tx <- pd$text[pd$token == "NUM_CONST"][order(pd$line1[pd$token == "NUM_CONST"], pd$col1[pd$token == "NUM_CONST"])]
  i <- 0L
  list(take = function() { i <<- i + 1L; tx[i] })
}

# ---- locate formulas in a block of R code ---------------------------------------------
found <- list()
add <- function(txt, origin) {
  txt <- trimws(txt)
  ex <- tryCatch(parse(text = txt, keep.source = TRUE), error = function(e) NULL)
  if (is.null(ex) || length(ex) != 1L) return(invisible())
  e <- ex[[1L]]
  if (!(is.call(e) && identical(e[[1L]], as.name("~")))) return(invisible())
  found[[length(found) + 1L]] <<- list(source = txt, origin = origin, e = e, pd = getParseData(ex))
}
walk_strings <- function(x, origin) {
  if (is.character(x)) { for (s in x[grepl("~", x, fixed = TRUE)]) add(s, origin) }
  else if (is.call(x)) for (k in seq_along(x)) if (!missing(x)) walk_strings(x[[k]], origin)
}
scan_code <- function(code, origin) {
  pd <- tryCatch(getParseData(parse(text = code, keep.source = TRUE)), error = function(e) NULL)
  lines <- strsplit(code, "\n", fixed = TRUE)[[1L]]
  if (!is.null(pd)) {
    for (id in pd$parent[pd$token %in% c("'~'", "'~'")]) {
      row <- pd[pd$id == id, ]
      if (nrow(row) != 1L || row$token != "expr") next
      txt <- if (row$line1 == row$line2) substr(lines[row$line1], row$col1, row$col2) else
        paste(c(substring(lines[row$line1], row$col1), lines[row$line1 + seq_len(row$line2 - row$line1 - 1L)],
                substr(lines[row$line2], 1L, row$col2)), collapse = "\n")
      # ancestors: is the formula inside an hsquared()/model_spec() call?
      in_hs <- FALSE; p <- row$parent
      while (p > 0L) {
        prow <- pd[pd$id == p, ]
        kids <- pd[pd$parent == p & pd$token == "SYMBOL_FUNCTION_CALL", ]
        # the function name sits in an `expr` child of the call node
        for (kid in pd$id[pd$parent == p & pd$token == "expr"]) {
          nm <- pd$text[pd$parent == kid & pd$token == "SYMBOL_FUNCTION_CALL"]
          if (length(nm) && nm %in% hs_calls) in_hs <- TRUE
        }
        p <- prow$parent
      }
      add_if(txt, origin, in_hs)
    }
    ex <- parse(text = code, keep.source = FALSE); for (e in as.list(ex)) walk_strings(e, origin)
  } else {
    # block does not parse as a whole: try each line on its own
    for (ln in lines[grepl("~", lines, fixed = TRUE)]) scan_line(ln, origin)
  }
}
add_if <- function(txt, origin, in_hs) {
  n0 <- length(found); add(txt, origin)
  if (length(found) > n0) {
    f <- found[[length(found)]]
    keep <- in_hs || any(all.names(f$e) %in% c(terms, "|", "||"))
    if (!keep) found[[length(found)]] <<- NULL
  }
}
scan_line <- function(ln, origin) {
  pd <- tryCatch(getParseData(parse(text = ln, keep.source = TRUE)), error = function(e) NULL)
  if (!is.null(pd)) scan_code(ln, origin) else {
    m <- regmatches(ln, gregexpr("`[^`]*~[^`]*`", ln))[[1L]]
    for (s in m) add_if(gsub("^`|`$", "", s), origin, FALSE)
  }
}
inline_code <- function(txt, origin) {
  m <- regmatches(txt, gregexpr("`[^`\n]+`", txt))[[1L]]
  for (s in m[grepl("~", m, fixed = TRUE)]) add_if(gsub("^`|`$", "", s), origin, FALSE)
}

# ---- walk the repo --------------------------------------------------------------------
rel <- function(f) sub(paste0(repo, "/"), "", f, fixed = TRUE)
md_files <- c(file.path(repo, "README.md"),
              list.files(file.path(repo, "vignettes"), "\\.Rmd$", recursive = TRUE, full.names = TRUE))
for (f in md_files) {
  L <- readLines(f, warn = FALSE); inside <- FALSE; buf <- character(); start <- 0L
  for (k in seq_along(L)) {
    if (!inside && grepl("^\\s*```\\{r", L[k])) { inside <- TRUE; buf <- character(); start <- k }
    else if (inside && grepl("^\\s*```\\s*$", L[k])) { inside <- FALSE; scan_code(paste(buf, collapse = "\n"), sprintf("%s:%d", rel(f), start)) }
    else if (inside) buf <- c(buf, L[k])
    else inline_code(L[k], sprintf("%s:%d", rel(f), k))
  }
}
for (f in list.files(file.path(repo, "R"), "\\.R$", full.names = TRUE)) {
  L <- readLines(f, warn = FALSE); ex <- FALSE; buf <- character(); start <- 0L
  flush <- function() if (length(buf)) { scan_code(paste(buf, collapse = "\n"), sprintf("%s:%d", rel(f), start)); buf <<- character() }
  for (k in seq_along(L)) {
    if (!grepl("^#'", L[k])) { flush(); ex <- FALSE; next }
    body <- sub("^#' ?", "", L[k])
    if (grepl("^@examples", body)) { flush(); ex <- TRUE; start <- k; next }
    if (grepl("^@", body)) { flush(); ex <- FALSE }
    if (ex) buf <- c(buf, body) else inline_code(body, sprintf("%s:%d", rel(f), k))
  }
  flush()
}
for (f in list.files(file.path(repo, "tests", "testthat"), "\\.R$", full.names = TRUE))
  scan_code(paste(readLines(f, warn = FALSE), collapse = "\n"), rel(f))

# ---- operator stress formulas: every pair of binary operators, with and without parentheses,
# unary operators, `$`, and spellings.  Not from the R repo: they pin R's own reading of the
# precedence table so the Julia reader is checked against R itself, not against our memory of it.
bin <- c("+", "-", "*", "/", "^", ":", "%in%", "|", "||", "&", "&&", "==", "!=", "<", ">", "<=", ">=")
sp <- function(o) if (o %in% c(":", "^")) o else paste0(" ", o, " ")
stress <- character()
for (o1 in bin) for (o2 in bin) {
  stress <- c(stress, paste0("y ~ a", sp(o1), "b", sp(o2), "c"),
              paste0("y ~ (a", sp(o1), "b)", sp(o2), "c"), paste0("y ~ a", sp(o1), "(b", sp(o2), "c)"))
}
for (o in bin) {
  stress <- c(stress, paste0("~ a", sp(o), "b"), paste0("y ~ -a", sp(o), "b"), paste0("y ~ a", sp(o), "-b"),
              paste0("y ~ +a", sp(o), "b"), paste0("y ~ !a", sp(o), "b"), paste0("y ~ a", sp(o), "!b"),
              paste0("y ~ -(a", sp(o), "b)"), paste0("y ~ !(a", sp(o), "b)"), paste0("y ~ (-a)", sp(o), "b"),
              paste0("y ~ a$b", sp(o), "c"), paste0("y ~ a", sp(o), "b$c"), paste0("y ~ a", sp(o), "b$c", sp(o), "d"))
}
stress <- c(stress, "y ~ a$b$c", "y ~ a$b$c + d", "y ~ a ~ b ~ c", "y ~ (a ~ b) ~ c", "y ~ a ~ (b ~ c)", "~ ~ a",
  "y ~ 1", "y ~ 0 + x", "y ~ -1 + x", "y ~ x - 1", "y ~ .", "y ~ x + .", "y ~ body.mass + age.x + .a",
  "y ~ `a b` + c", "y ~ a %in% b", "y ~ a %in% b %in% c", "y ~ a:b:c", "y ~ 2^-1", "y ~ -2^2", "y ~ (-2)^2",
  "y ~ x**2", "y ~ I(x^2)", "y ~ poly(x, 2)", "y ~ f(a, b = 'q', c = \"d\\n\", \"e\" = 1)",
  "y ~ f(TRUE, FALSE, NULL, NA, Inf, NaN)", "y ~ f(1L, 2.5, .5, 1e3, 1e-3, 1., 0L, 1e3L, 10)",
  "y ~ x # a comment\n", "y ~ a +\n  b", "y ~ f(\n  a,\n  b = 2 # why\n)", "y ~ (a\n + b)",
  "y ~ animal(1 | id, pedigree = fx$ped) + z", "y ~ fx$ped$x", "y ~ fx$'ped'", "y ~ x | id", "y ~ 0 + x | id",
  "y ~ 1 + x | id", "y ~ x || id", "y ~ a:b + c", "y ~ c + a:b", "log(y) ~ x", "cbind(a, b) ~ x",
  "y ~ f(g(h(1)))", "y ~ c(1, 2, 3)", "y ~ f()", "y ~ f(a = (b | c))", "y ~ f(~ x)", "y ~ f(a ~ b, c)",
  "y ~ f(x)(y)")
stress_rows <- list()
for (txt in unique(stress)) {
  ex <- tryCatch(parse(text = txt, keep.source = TRUE), error = function(e) NULL)   # e.g. chained comparisons
  if (is.null(ex)) next
  tree <- tryCatch(encode(ex[[1L]], const_queue(getParseData(ex))), error = function(e) NULL)
  if (!is.null(tree)) stress_rows[[length(stress_rows) + 1L]] <- list(source = txt, origin = "stress", tree = tree)
}

# ---- documented term forms that no repo file writes as a full formula ------------------------------
# R/formula-status.R lists group(1 | genetic_group) and unknown_parent_group(1 | upg) as reserved terms.
# R refuses both (see spec_cases.R), but no README, vignette, example or test writes them inside a formula,
# so they would never reach the oracle.  They are added here in the form R documents, inside an animal model.
status_lines <- readLines(file.path(repo, "R", "formula-status.R"), warn = FALSE)
for (term in c("group(1 | genetic_group)", "unknown_parent_group(1 | upg)")) {
  stopifnot(any(grepl(sprintf("\"%s\"", term), status_lines, fixed = TRUE)))   # still documented in R
  add(paste("y ~ animal(1 | id, pedigree = ped) +", term), "R/formula-status.R (documented form)")
}

# ---- de-duplicate and write -----------------------------------------------------------
seen <- character(); rows <- list()
for (f in found) {
  if (f$source %in% seen) next
  seen <- c(seen, f$source)
  tree <- tryCatch(encode(f$e, const_queue(f$pd)), error = function(e) { message("skipped (", conditionMessage(e), ")"); NULL })
  if (is.null(tree)) next   # other packages' syntax, e.g. sommer::vsr(...); not an hsquared formula
  rows[[length(rows) + 1L]] <- list(source = f$source, origin = f$origin, tree = tree)
}
sha <- system2("git", c("-C", shQuote(repo), "rev-parse", "HEAD"), stdout = TRUE)
writeLines(toJSON(list(r_commit = sha, count = length(rows), formulas = rows,
                       stress_count = length(stress_rows), stress = stress_rows),
                  auto_unbox = TRUE, pretty = FALSE, null = "null"), out)
cat("wrote", length(rows), "formulas and", length(stress_rows), "stress formulas to", out, "\n")
