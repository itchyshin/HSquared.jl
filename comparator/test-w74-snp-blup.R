# From the repo root, run Rscript comparator/test-w74-snp-blup.R
# Add --write to regenerate the Julia fixture. Requires rrBLUP (tested with 4.6.3).
# The reference uses marginal GLS in R. rrBLUP checks the same marker and
# relationship predictions independently. No Julia installation is needed.
library(rrBLUP)
cat("R", as.character(getRversion()), "rrBLUP", as.character(packageVersion("rrBLUP")), "\n")

check <- function(x, y, tol = 1e-10) {
  stopifnot(length(x) == length(y), all(is.finite(x)), all(is.finite(y)))
  gap <- max(abs(as.numeric(x) - as.numeric(y)))
  if (gap > tol) stop(deparse(substitute(x)), " max error ", gap, " > ", tol)
  gap
}

# For supplied variances only the ratio matters for beta and BLUPs. rrBLUP
# estimates a scale even within these bounds, so never compare that scale.
fixed_ratio <- function(ratio) ratio * c(1 - 1e-13, 1 + 1e-13)
denom <- function(p) 2 * sum(p * (1 - p))
center <- function(M, p) sweep(M, 2, 2 * p)

# Original #49 target uses supplied frequencies, unlike the R formula.
original <- function() {
  read_target <- function(name) {
    read.csv(file.path("test/fixtures/genomic_gblup_snpblup_target",
                       paste0(name, ".csv")), row.names = 1, check.names = FALSE)
  }
  M <- as.matrix(read_target("markers"))
  y <- read_target("phenotypes")[rownames(M), "y"]
  p <- read_target("allele_frequencies")[colnames(M), "frequency"]
  W <- center(M, p)
  K <- tcrossprod(W) / denom(p)
  v <- read_target("expected_metadata")
  ratio <- as.numeric(v["sigma_e2", "value"]) / as.numeric(v["sigma_g2", "value"])
  g <- mixed.solve(y, K = K, bounds = fixed_ratio(ratio))
  a <- mixed.solve(y, Z = W, bounds = fixed_ratio(ratio * denom(p)))
  beta <- read_target("expected_beta")$value
  bv <- read_target("expected_gebv")[rownames(M), ]
  effects <- read_target("expected_marker_effects")[colnames(M), "effect"]
  gaps <- c(check(g$beta, beta), check(a$beta, beta), check(g$u, bv$gblup),
            check(W %*% a$u, bv$snp_blup), check(a$u, effects))
  cat("Original #49 target, largest absolute error", max(gaps), "\n")
}
original()

# Eight recorded animals with 1 to 4 records and a ninth with no phenotype.
# The row order, record order and alphabetical order all differ.
M <- rbind(b = c(0,1,0,2,1,1), f = c(1,0,2,1,1,0), k = c(2,0,1,0,1,2),
           d = c(1,1,1,0.5,0,1), g = c(0,2,1,1,2,1), h = c(2,1,2,0,2,0),
           i = c(1,0,0,2,0,2), c = c(0.5,2,0,0,0,1), a = c(2,2,1,1,0,2))
colnames(M) <- c("Z", "A", "Q", "B", "T", "G")
id <- c("k","f","i","d","k","d","g","c","b","h","h","d","k","f","f","i","i","b","h","d","f")
n <- length(id)
x <- seq_len(n) %% 5 - 2
X <- model.matrix(~ x)
y <- 5 + 0.3 * x + drop(M[id, ] %*% c(1.25,-0.9,0.7,0.9,-0.8,-0.3)) +
  c(0.1,1,-0.4,1.4,-0.2,-0.8,0.6,0.5,-0.8,0.2,1,-1,1.3,-0.7,0.9,0.6,0.1,-1.3,0.4,0.8,0.2)
p <- colMeans(M[id, ]) / 2
W <- center(M, p)
k <- denom(p)
K <- tcrossprod(W) / k
# GBLUP uses animal frequencies and the 0.01 ridge on animals, before
# expanding to records. Replacing this ridge with residual noise is wrong.
pa <- colMeans(M) / 2
G <- tcrossprod(center(M, pa)) / denom(pa) + 0.01 * diag(nrow(M))
stopifnot(max(abs(p - pa)) > 0.05)
cmv <- colMeans(W[id, ]^2)

# Profile out the residual variance. Retain log|X'V^-1 X| in the likelihood.
profile <- function(kernel) {
  df <- n - ncol(X)
  objective <- function(log_ratio, components = FALSE) {
    H <- diag(n) + exp(log_ratio) * kernel[id, id]
    L <- chol(H)
    Xw <- forwardsolve(t(L), X)
    yw <- forwardsolve(t(L), y)
    e <- sum(qr.resid(qr(Xw), yw)^2) / df
    if (components) return(c(genomic = exp(log_ratio) * e, residual = e))
    df * (1 + log(2 * pi * e)) + 2 * sum(log(diag(L))) +
      2 * sum(log(abs(diag(qr.R(qr(Xw))))))
  }
  opt <- optimize(objective, c(-16, 16), tol = 1e-10)
  stopifnot(abs(opt$minimum) < 15)
  list(vc = objective(opt$minimum, TRUE), ll = -opt$objective / 2)
}

rows <- function(field, values, keys = names(values)) {
  if (is.null(keys)) keys <- seq_along(values)
  data.frame(field, key = as.character(keys), value = as.numeric(values))
}
reference <- function(mode, kernel, fit) {
  field <- function(name, ...) rows(paste(mode, name, sep = "."), ...)
  vg <- fit$vc[[1]]
  ve <- fit$vc[[2]]
  V <- vg * kernel[id, id] + ve * diag(n)
  beta <- drop(solve(crossprod(X, solve(V, X)), crossprod(X, solve(V, y))))
  u <- solve(V, y - X %*% beta)
  bv <- drop(vg * kernel[, id] %*% u)
  prediction <- drop(X %*% beta) + bv[id]
  ans <- rbind(field("vc", fit$vc), field("beta", beta), field("bv", bv),
               field("fitted", prediction, seq_len(n)))
  if (!is.null(fit$ll)) ans <- rbind(ans, field("loglik", fit$ll))

  # In record space rrBLUP uses the eigen solver, avoiding its small
  # diagonal adjustment on the Cholesky path with a supplied K.
  supplied <- mode == "supplied"
  bounds <- function(ratio) if (supplied) fixed_ratio(ratio) else c(1e-6, 100)
  tol <- if (supplied) 1e-10 else 2e-4 # optimize() in mixed.solve uses its default tolerance
  g <- mixed.solve(y, X = X, K = kernel[id, id], bounds = bounds(ve / vg))
  gaps <- c(check(g$beta, beta, tol), check(g$u, bv[id], tol))
  if (!supplied) gaps <- c(gaps, check(c(g$Vu, g$Ve), fit$vc, tol))
  if (mode != "genomic") {
    a <- drop(vg / k * crossprod(W[id, ], u))
    contrib <- cmv * a^2
    ans <- rbind(ans, field("effect", a), field("contribution", contrib),
                 field("share", contrib / sum(contrib)))
    b <- mixed.solve(y, X = X, Z = W[id, ], bounds = bounds(ve * k / vg))
    gaps <- c(gaps, check(b$beta, beta, tol), check(b$u, a, tol),
              check(W %*% b$u, bv, tol))
    if (!supplied) gaps <- c(gaps, check(c(k * b$Vu, b$Ve), fit$vc, tol))
  }
  cat(mode, "rrBLUP vs marginal GLS, largest absolute error", max(gaps), "\n")
  ans
}
out <- rbind(do.call(rbind, lapply(colnames(M), function(j) rows(paste0("M.", j), M[, j]))),
             rows("x", x), rows("y", y, id), rows("p", p), rows("cmv", cmv),
             reference("supplied", K, list(vc = c(genomic = 1.6, residual = 0.64))),
             reference("reml", K, profile(K)), reference("genomic", G, profile(G)))
path <- "test/fixtures/w74_snp_blup.csv"
if (identical(commandArgs(TRUE), "--write")) {
  write.csv(out, path, row.names = FALSE, quote = FALSE)
}
saved <- read.csv(path, colClasses = c("character", "character", "numeric"))
stopifnot(identical(saved$key, out$key), identical(saved$field, out$field))
# Only the independently optimized REML columns need optimizer tolerance.
estimated <- grepl("^(reml|genomic)[.]", out$field)
gap <- max(check(saved$value[estimated], out$value[estimated], 1e-6),
           check(saved$value[!estimated], out$value[!estimated], 1e-10))
cat(nrow(out), "fixture entries, largest absolute error", gap, "\n")
