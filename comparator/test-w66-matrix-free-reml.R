# From the repo root, run Rscript --vanilla comparator/test-w66-matrix-free-reml.R
# Pass --write to regenerate the small numerical targets for Julia.
options(digits = 17)

# Work in observation space, independent of Julia's mixed-model equations.
reml <- function(y, X, Z, A, theta) {
    n <- length(y)
    p <- ncol(X)
    kernels <- c(Map(function(z, a) z %*% a %*% t(z), Z, A), list(diag(n)))
    V <- Reduce("+", Map("*", kernels, theta))
    Vi <- solve(V)
    VX <- Vi %*% X
    XtVX <- crossprod(X, VX)
    P <- Vi - VX %*% solve(XtVX, t(VX))
    py <- P %*% y
    W <- vapply(kernels, function(k) drop(k %*% py), numeric(n))
    AI <- crossprod(W, P %*% W) / 2
    beta <- solve(XtVX, crossprod(VX, y))
    u <- Map(function(z, a, s) drop(s * a %*% crossprod(z, py)),
             Z, A, theta[seq_along(A)])
    ld <- function(M) as.numeric(determinant(M, logarithm = TRUE)$modulus)
    quad <- drop(crossprod(y, py))
    ll <- -((n - p) * log(2 * pi) + ld(V) + ld(XtVX) + quad) / 2
    B <- diag(length(theta)) / sum(theta) - theta %o% rep(1, length(theta)) / sum(theta)^2
    se <- sqrt(diag(B %*% solve(AI) %*% t(B)))[seq_along(A)]
    list(beta = drop(beta), u = unlist(u), AI = c(AI), se = se,
         quad = quad, loglik = ll)
}

g <- factor(rep(1:4, each = 3))
x <- rep(-1:1, 4)
X <- cbind(1, x)
Z <- model.matrix(~ g - 1)
h <- factor(c(1, 2, 1, 1, 3, 3, 2, 1, 3, 1, 2, 2))
Q <- diag(c(2, 2, 2, 1))
Q[abs(row(Q) - col(Q)) == 1] <- -0.5
y <- c(3, 1, -1, -3, 4, 2, -1, -3, 1, 4, 5, -1)
crossed <- reml(y, X, list(Z, model.matrix(~ h - 1)),
                list(solve(Q), diag(3)), c(1.5, 0.9, 0.7))

# A separate fitted comparison with R's random-intercept REML. Orthogonal
# group contrasts drop only the grand mean already spanned by the intercept.
dat <- data.frame(g, x, y = c(2, 4, 3, 8, 7, 10, -3, -4, 1, 4, 5, 7))
fit <- nlme::lme(y ~ x, random = ~ 1 | g, data = dat, method = "REML",
                 control = nlme::lmeControl(tolerance = 1e-10, msTol = 1e-10))
theta <- c(as.numeric(nlme::getVarCov(fit)), fit$sigma^2)
balanced <- reml(dat$y, X, list(Z), list(diag(4)), theta)
stopifnot(max(abs(balanced$beta - nlme::fixef(fit))) < 1e-9,
          max(abs(balanced$u - nlme::ranef(fit)[, 1])) < 1e-9,
          abs(balanced$loglik - as.numeric(logLik(fit))) < 1e-9)
balanced$theta <- theta

values <- unlist(list(crossed = crossed, balanced = balanced))
path <- "test/fixtures/w66_matrix_free_reml.csv"
if ("--write" %in% commandArgs(trailingOnly = TRUE)) {
    writeLines(c("quantity,value", sprintf("%s,%.17g", names(values), values)), path)
}
target <- read.csv(path)
stopifnot(identical(target$quantity, names(values)))
for (case in c("crossed", "balanced")) {
    idx <- startsWith(names(values), case)
    err <- max(abs(values[idx] - target$value[idx]) / pmax(1, abs(values[idx])))
    stopifnot(err < if (case == "crossed") 1e-11 else 1e-6)
    cat(case, sum(idx), "targets, max scaled difference", err, "\n")
}
cat(R.version.string, "nlme", as.character(packageVersion("nlme")), "\n")
