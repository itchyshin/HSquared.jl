# Shared helpers for the R "answer file" scripts (design_cases.R, fit_cases.R, ledger.R).
# Source with: source(file.path(dirname(<this script>), "common.R")).
#
# R is the judge for the DESIGN-MATRIX layer and for the shape of results.
# It is not the judge of the statistics.

oracle_r_repo <- function() {
  p <- Sys.getenv("HSQUARED_R_REPO")
  if (!nzchar(p)) stop("Set HSQUARED_R_REPO to an hsquared checkout.", call. = FALSE)
  normalizePath(p, mustWork = TRUE)
}

oracle_load_hsquared <- function() {
  suppressMessages(pkgload::load_all(oracle_r_repo(), quiet = TRUE))
}

oracle_header <- function() {
  sha <- system2("git", c("-C", oracle_r_repo(), "rev-parse", "HEAD"), stdout = TRUE)
  list(
    r_commit_sha = sha,
    hsquared_version = as.character(utils::packageVersion("hsquared")),
    r_version = R.version.string,
    platform = R.version$platform,
    lc_collate_at_start = Sys.getlocale("LC_COLLATE"),
    note = paste("R is the judge for the design-matrix layer and result shapes,",
                 "not for the statistics.")
  )
}

# ---- JSON writer (own, so numbers keep 17 digits and NA/integer stay distinct) ----
# Rules: length-1 atomic -> scalar unless wrapped in I(); longer -> array.
# NA -> null. NaN/Inf -> the strings "NaN", "Inf", "-Inf".
# Doubles use %.17g; integers use %d. Column "type" fields carry the R type.
js_str <- function(s) {
  s <- enc2utf8(s)
  s <- gsub("\\", "\\\\", s, fixed = TRUE)
  s <- gsub("\"", "\\\"", s, fixed = TRUE)
  s <- gsub("\n", "\\n", s, fixed = TRUE)
  s <- gsub("\r", "\\r", s, fixed = TRUE)
  s <- gsub("\t", "\\t", s, fixed = TRUE)
  # control characters
  s <- vapply(s, function(z) {
    ch <- utf8ToInt(z)
    if (any(ch < 32L)) {
      paste(vapply(ch, function(k) if (k < 32L && !k %in% c(9L, 10L, 13L)) sprintf("\\u%04x", k) else intToUtf8(k), ""), collapse = "")
    } else z
  }, "", USE.NAMES = FALSE)
  paste0("\"", s, "\"")
}
js_elt <- function(x) {
  if (is.na(x) && !is.nan(x)) return("null")
  if (is.character(x)) return(js_str(x))
  if (is.logical(x)) return(if (x) "true" else "false")
  if (is.integer(x)) return(sprintf("%d", x))
  if (is.numeric(x)) {
    if (is.nan(x)) return("\"NaN\"")
    if (is.infinite(x)) return(if (x > 0) "\"Inf\"" else "\"-Inf\"")
    return(sprintf("%.17g", x))
  }
  stop("js_elt: unsupported type ", class(x)[1])
}
to_js <- function(x) {
  if (is.null(x)) return("null")
  if (inherits(x, "factor")) x <- as.character(x)
  if (is.list(x)) {
    if (length(x) == 0L) return(if (is.null(names(x))) "[]" else "{}")
    if (!is.null(names(x)) && all(nzchar(names(x)))) {
      return(paste0("{", paste0(vapply(names(x), js_str, ""), ":",
        vapply(x, to_js, ""), collapse = ","), "}"))
    }
    return(paste0("[", paste(vapply(x, to_js, ""), collapse = ","), "]"))
  }
  if (is.atomic(x)) {
    as_arr <- inherits(x, "AsIs") || length(x) != 1L
    x <- unclass(x)
    attributes(x) <- NULL
    el <- vapply(seq_along(x), function(i) js_elt(x[i]), "")
    if (!as_arr) return(el)
    return(paste0("[", paste(el, collapse = ","), "]"))
  }
  stop("to_js: unsupported object ", class(x)[1])
}
arr <- function(x) I(x)   # force an array even for length 1
r_type <- function(x) {
  if (is.ordered(x)) "ordered" else if (is.factor(x)) "factor" else
  if (is.integer(x)) "integer" else if (is.double(x)) "double" else
  if (is.character(x)) "character" else if (is.logical(x)) "logical" else class(x)[1]
}
typed <- function(x) {
  list(type = r_type(x), values = arr(if (is.factor(x)) as.character(x) else x))
}

# Data frame <-> JSON-ready list. Values keep NA (null) and exact type.
df_to_js <- function(df) {
  cols <- lapply(names(df), function(nm) {
    v <- df[[nm]]
    out <- list(name = nm, type = r_type(v))
    if (is.factor(v)) out$levels <- arr(levels(v))
    out$values <- arr(if (is.factor(v)) as.character(v) else v)
    out
  })
  list(nrow = nrow(df), columns = cols)
}
# Rebuild a data frame from the very structure we wrote, so the evaluated input
# is exactly what the JSON says (checked by round trip in the callers).
js_to_df <- function(js) {
  cols <- lapply(js$columns, function(cc) {
    v <- cc$values
    switch(cc$type,
      double = as.double(v), integer = as.integer(v), character = as.character(v),
      logical = as.logical(v),
      factor = factor(as.character(v), levels = cc$levels),
      ordered = factor(as.character(v), levels = cc$levels, ordered = TRUE),
      stop("unknown type ", cc$type))
  })
  names(cols) <- vapply(js$columns, function(cc) cc$name, "")
  as.data.frame(cols, stringsAsFactors = FALSE, check.names = FALSE)
}

# ---- run an expression and record value, warnings, messages, or the condition ----
capture <- function(expr) {
  warns <- character(); msgs <- character()
  val <- withCallingHandlers(
    tryCatch(list(ok = TRUE, value = expr), error = function(e) {
      list(ok = FALSE, error = list(
        class = arr(class(e)), message = conditionMessage(e),
        call = if (is.null(conditionCall(e))) NULL else paste(deparse(conditionCall(e)), collapse = " ")))
    }),
    warning = function(w) { warns <<- c(warns, conditionMessage(w)); invokeRestart("muffleWarning") },
    message = function(m) { msgs <<- c(msgs, conditionMessage(m)); invokeRestart("muffleMessage") })
  val$warnings <- arr(warns); val$messages <- arr(msgs)
  val
}

# ---- write one fixture with a byte-exact "inputs" line that Julia can hash ----
# File layout: one top-level key per line. The line that starts with  "inputs":
# holds compact JSON; input_sha256 in the header is the SHA-256 of exactly that
# JSON text (without the key and without the trailing comma).
sha256_text <- function(s) digest::digest(s, algo = "sha256", serialize = FALSE)
md5_text <- function(s) digest::digest(s, algo = "md5", serialize = FALSE)
write_fixture <- function(path, header, inputs, answers) {
  in_txt <- to_js(inputs)
  header$input_sha256 <- sha256_text(in_txt)
  header$input_md5 <- md5_text(in_txt)
  parts <- c(
    paste0("\"header\":", to_js(header)),
    paste0("\"inputs\":", in_txt),
    paste0("\"answers\":", to_js(answers)))
  txt <- paste0("{\n", paste(parts, collapse = ",\n"), "\n}\n")
  con <- file(path, "wb"); writeBin(charToRaw(enc2utf8(txt)), con); close(con)
  invisible(header)
}

# ---- typed dump of any R value (used for result-function answers) ---------
# kinds: null, vector, named_vector (names kept), matrix, data.frame, list,
# sparse, object (anything else: only the class is recorded).
# Every node records class (all classes) and the names of other attributes, so
# a test can see that logLik carries df and nobs, for example.
extra_attrs <- function(x) {
  a <- setdiff(names(attributes(x)), c("names", "dim", "dimnames", "class", "row.names", "levels", "tsp"))
  if (length(a)) arr(a) else NULL
}
val_js <- function(x, depth = 0L, max_depth = 6L) {
  cls <- arr(class(x))
  if (is.null(x)) return(list(kind = "null"))
  if (depth > max_depth) return(list(kind = "truncated", class = cls))
  if (inherits(x, "Matrix")) {
    s <- Matrix::summary(Matrix::Matrix(x, sparse = TRUE))
    return(list(kind = "sparse", class = cls, nrow = nrow(x), ncol = ncol(x),
      i = arr(as.integer(s$i)), j = arr(as.integer(s$j)), x = arr(as.double(s$x)),
      dimnames = if (is.null(dimnames(x))) NULL else lapply(dimnames(x), function(z) if (is.null(z)) NULL else arr(z))))
  }
  if (is.data.frame(x)) {
    rn <- attr(x, "row.names")
    auto <- is.integer(rn) && identical(rn, seq_len(nrow(x)))
    cols <- lapply(names(x), function(nm) {
      v <- x[[nm]]
      if (is.atomic(v) || is.factor(v)) {
        o <- list(name = nm, type = r_type(v), extra_attrs = extra_attrs(v))
        if (is.factor(v)) o$levels <- arr(levels(v))
        o$values <- arr(if (is.factor(v)) as.character(v) else v)
        o
      } else list(name = nm, type = "nested", value = val_js(v, depth + 1L, max_depth))
    })
    return(list(kind = "data.frame", class = cls, nrow = nrow(x), ncol = ncol(x),
      row_names_automatic = auto, row_names = if (auto) NULL else arr(as.character(rn)),
      extra_attrs = extra_attrs(x), columns = cols))
  }
  if (is.matrix(x) || is.array(x)) {
    dn <- dimnames(x)
    if (length(dim(x)) == 2L) {
      rows <- lapply(seq_len(nrow(x)), function(i) arr(unname(as.vector(x[i, ]))))
      return(list(kind = "matrix", class = cls, type = r_type(as.vector(x)[0]),
        nrow = nrow(x), ncol = ncol(x),
        rownames = if (is.null(dn) || is.null(dn[[1]])) NULL else arr(dn[[1]]),
        colnames = if (is.null(dn) || is.null(dn[[2]])) NULL else arr(dn[[2]]),
        dimnames_names = if (is.null(names(dn))) NULL else arr(names(dn)),
        extra_attrs = extra_attrs(x), rows = rows))
    }
    return(list(kind = "array", class = cls, dim = arr(dim(x)), values = arr(as.vector(x))))
  }
  if (is.list(x)) {
    el <- lapply(x, function(z) val_js(z, depth + 1L, max_depth))
    return(list(kind = "list", class = cls, length = length(x),
      names = if (is.null(names(x))) NULL else arr(names(x)),
      extra_attrs = extra_attrs(x), elements = unname(el)))
  }
  if (is.atomic(x)) {
    v <- if (is.factor(x)) as.character(x) else x
    base <- list(class = cls, type = r_type(x), length = length(x),
      extra_attrs = extra_attrs(x),
      levels = if (is.factor(x)) arr(levels(x)) else NULL)
    attributes(v) <- NULL
    if (!is.null(names(x))) {
      return(c(list(kind = "named_vector", names = arr(names(x)), values = arr(v)), base))
    }
    return(c(list(kind = "vector", values = arr(v)), base))
  }
  list(kind = "object", class = cls, typeof = typeof(x))
}
