# Wave 71 payload check. The Julia regression writes the input and fitted
# covariance matrices to a temporary directory with HSQUARED_W71_RSCRIPT set.
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) == 1L)
read <- function(name) {
  as.matrix(read.csv(file.path(args[[1L]], paste0(name, ".csv")), header = FALSE))
}
Y <- read("Y")
X <- read("X")
Z <- read("Z")
A <- read("A")
G <- read("G")
P <- read("P")
R <- read("R")

# Pick observed cells in trait-major order. This also drops the record with
# both traits missing and keeps the matched rows of all covariance terms.
cells <- which(!is.na(Y), arr.ind = TRUE)
record <- cells[, 1L]
trait <- cells[, 2L]
Xobs <- kronecker(diag(ncol(Y)), X)[!is.na(c(Y)), , drop = FALSE]
yobs <- Y[cells]
ZA <- (Z %*% A %*% t(Z))[record, record]
ZP <- tcrossprod(Z)[record, record]
V <- ZA * G[trait, trait] + ZP * P[trait, trait] +
  outer(record, record, `==`) * R[trait, trait]

# Use an orthonormal error contrast for the likelihood. The design determinant
# changes the contrast density to the engine's full-constant REML convention.
Xqr <- qr(Xobs)
N <- length(yobs)
p <- ncol(Xobs)
Q <- qr.Q(Xqr, complete = TRUE)[, seq.int(p + 1L, N), drop = FALSE]
Qchol <- chol(crossprod(Q, V %*% Q))
contrasts <- forwardsolve(t(Qchol), crossprod(Q, yobs))
loglik <- -0.5 * (length(contrasts) * log(2 * pi) + sum(contrasts^2) +
  2 * sum(log(diag(Qchol))) + 2 * sum(log(abs(diag(qr.R(Xqr))))))

# Henderson's penalized equations use only the within-record residual matrix
# as weights. This is independent of the marginal prediction in Julia.
Zobs <- kronecker(diag(ncol(Y)), Z)[!is.na(c(Y)), , drop = FALSE]
E <- outer(record, record, `==`) * R[trait, trait]
design <- cbind(Xobs, Zobs, Zobs)
penalty <- matrix(0, ncol(design), ncol(design))
k <- ncol(Zobs)
g <- seq.int(p + 1L, p + k)
pe <- g + k
penalty[g, g] <- solve(kronecker(G, A))
penalty[pe, pe] <- solve(kronecker(P, diag(ncol(Z))))
estimates <- solve(crossprod(design, solve(E, design)) + penalty,
                   crossprod(design, solve(E, yobs)))
total <- diag(G + P + R)
errors <- c(
  loglik = abs(loglik - read("statistics")[1L]),
  fixed = max(abs(estimates[seq_len(p)] - c(read("beta")))),
  additive = max(abs(estimates[g] - c(read("additive")))),
  permanent = max(abs(estimates[pe] - c(read("permanent")))),
  ratios = max(abs(c(diag(G) / total, diag(G + P) / total) - read("statistics")[-1L]))
)
print(errors)
stopifnot(all(errors < 1e-9))
