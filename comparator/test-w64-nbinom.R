# From the repo root, Rscript comparator/test-w64-nbinom.R checks the fixture.
# Pass --write to regenerate it. R 4.6.2, glmmTMB 1.1.15.2, TMB 1.9.27.
# REML = TRUE integrates the fixed effects as well as the random intercepts.
# Compare only this experimental Laplace objective, without interval claims.
library(glmmTMB)
y <- c(0, 2, 1, 0, 1,
       9, 4, 3, 15, 11, 4, 8,
       3, 0, 2, 9, 4, 11,
       12, 3, 17, 8, 32, 22,
       0, 0, 2, 2, 1,
       9, 15, 1, 4, 7, 14, 8,
       1, 3, 0, 1, 2, 6,
       4, 6, 8, 17, 5, 20)
id <- factor(rep(1:8, c(5, 7, 6, 6, 5, 7, 6, 6)))
x <- rep_len(c(-1, 0, 1, -0.5, 0.5), length(y))
dat <- data.frame(y, x, id)
fit <- glmmTMB(y ~ x + (1 | id), data = dat, family = nbinom2(link = "log"),
               REML = TRUE, control = glmmTMBControl(
                   optimizer = optim, optArgs = list(method = "BFGS"),
                   optCtrl = list(reltol = 1e-13)))
stopifnot(fit$fit$convergence == 0, fit$sdr$pdHess,
          max(abs(fit$obj$gr(fit$fit$par))) < 1e-4)
reference <- c(theta = sigma(fit), sigma_a2 = VarCorr(fit)$cond$id[1, 1],
               loglik = as.numeric(logLik(fit)), unname(fixef(fit)$cond),
               ranef(fit)$cond$id[, 1])
names(reference)[4:13] <- c("intercept", "slope", paste0("u", 1:8))

# Independent dense calculation. Write u = Lz with z standard normal.
# This absorbs |G| into the change of variables. The determinant below
# must include BOTH fixed columns. Profiling them gives a different target.
joint <- function(theta, sigma_a2, A) {
    L <- t(chol(sigma_a2 * A))
    D <- cbind(model.matrix(~ x, dat), model.matrix(~ id - 1, dat) %*% L)
    penalty <- diag(c(0, 0, rep(1, 8)))
    objective <- function(b) {
        -sum(dnbinom(y, size = theta, mu = exp(drop(D %*% b)), log = TRUE)) +
            sum(b[-(1:2)]^2) / 2
    }
    gradient <- function(b) {
        mu <- exp(drop(D %*% b))
        drop(crossprod(D, (mu - y) / (1 + mu / theta)) + penalty %*% b)
    }
    curvature <- function(b) {
        mu <- exp(drop(D %*% b))
        w <- mu * (1 + y / theta) / (1 + mu / theta)^2
        crossprod(D, w * D) + penalty
    }
    opt <- optim(numeric(ncol(D)), objective, gradient, method = "BFGS",
                 control = list(reltol = 1e-13))
    stopifnot(opt$convergence == 0)
    b <- opt$par
    for (i in 1:2) b <- b - solve(curvature(b), gradient(b))
    stopifnot(max(abs(gradient(b))) < 1e-10)
    ll <- -objective(b) + log(2 * pi) - sum(log(diag(chol(curvature(b)))))
    c(theta, sigma_a2, ll, b[1:2], drop(L %*% b[-(1:2)]))
}

dense <- joint(reference[1], reference[2], diag(8))
stopifnot(max(abs(reference - dense)) < 1e-6)
# Four full-sib pairs with unrelated parents, each with repeated measurements.
A <- kronecker(diag(4), matrix(c(1, 0.5, 0.5, 1), 2))
targets <- rbind(glmmTMB = reference, siblings = joint(0.35, 0.7, A),
                 large_size = joint(1e18, 0.7, A))
file <- "test/fixtures/w64_nbinom.csv"
if (identical(commandArgs(trailingOnly = TRUE), "--write")) {
    write.csv(data.frame(case = rownames(targets), targets), file,
              row.names = FALSE, quote = FALSE)
}
expected <- as.matrix(read.csv(file, row.names = 1))
stopifnot(identical(dimnames(expected), dimnames(targets)),
          max(abs(expected[1, ] - targets[1, ])) < 1e-5,
          max(abs(expected[2:3, ] - targets[2:3, ])) < 1e-10)
cat("glmmTMB and dense R, maximum difference", max(abs(reference - dense)), "\n")
print(targets[, 1:5], digits = 12)
