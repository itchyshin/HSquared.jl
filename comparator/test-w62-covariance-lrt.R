# From the HSquared.jl root, run Rscript comparator/test-w62-covariance-lrt.R
# [path/to/hsquared] [output.csv]. With no output path, check the saved targets.
# Reference run: R 4.6.2, nlme 3.1-171, hsquared 9f5126d85094.
library(nlme)
args <- commandArgs(trailingOnly = TRUE)
root <- "test/fixtures/structured_covariance_parity"
ped <- read.csv(file.path(root, "pedigree.csv"))
obs <- read.csv(file.path(root, "phenotypes.csv"))
q <- nrow(ped)
stopifnot(identical(obs$animal, rep(ped$animal, each = 4L)))

# Numerator relationship matrix, with parents preceding offspring on this fixture.
A <- matrix(0, q, q)
for (i in seq_len(q)) {
    if (ped$sire[i] == "0" && ped$dam[i] == "0") {
        A[i, i] <- 1
    } else {
        s <- match(ped$sire[i], ped$animal)
        m <- match(ped$dam[i], ped$animal)
        stopifnot(s < i, m < i)
        A[i, ] <- A[, i] <- (A[s, ] + A[m, ]) / 2
        A[i, i] <- 1 + A[s, m] / 2
    }
}

# A = U D U'. Rotate the animals by U' separately at each visit, including
# both fixed columns. This preserves the REML determinant and residual blocks.
# nlme can now use independent groups with random design sqrt(D) and covariance G.
# Dropping one trait at a visit commutes with U' only because the mask is
# the same for every animal. This is not a recipe for arbitrary missingness.
e <- eigen(A, symmetric = TRUE)
rotate <- function(x) as.vector(crossprod(e$vectors, matrix(x, q, byrow = TRUE)))
X <- cbind(intercept = 1, x = obs$x)
Y <- as.matrix(obs[c("trait1", "trait2")])
dat <- data.frame(y = c(rotate(Y[, 1]), rotate(Y[, 2])),
                  intercept = rep(rotate(X[, 1]), 2), x = rep(rotate(X[, 2]), 2),
                  b = rep(sqrt(e$values), 8), group = factor(rep(seq_len(q), 8)),
                  visit = factor(rep(1:4, each = q, times = 2)),
                  trait = factor(rep(1:2, each = nrow(Y))))
dat <- dat[order(dat$group, dat$visit, dat$trait), ]

# Independent observed information on the original record axis. In raw
# covariance coordinates V is linear, so there are no second derivatives of V.
observed_se <- function(response, G, R) {
    keep <- !is.na(c(response))
    y <- c(response)[keep]
    design <- kronecker(diag(2), X)[keep, ]
    id <- match(obs$animal, ped$animal)
    K <- A[id, id]
    I <- diag(nrow(Y))
    V <- (kronecker(G, K) + kronecker(R, I))[keep, keep]
    W <- solve(V)
    WX <- W %*% design
    P <- W - WX %*% solve(crossprod(design, WX), t(WX))
    Py <- P %*% y
    basis <- list(diag(c(1, 0)), matrix(c(0, 1, 1, 0), 2), diag(c(0, 1)))
    deriv <- function(M) lapply(basis, function(B) kronecker(B, M)[keep, keep])
    D <- c(deriv(K), deriv(I))
    PD <- lapply(D, function(d) P %*% d)
    info <- matrix(0, 6, 6)
    for (i in 1:6) for (j in 1:6) {
        info[i, j] <- crossprod(Py, D[[i]] %*% PD[[j]] %*% Py) -
                      sum(PD[[i]] * t(PD[[j]])) / 2
    }
    C <- chol2inv(chol(info))
    rg <- cov2cor(G)[2, 1]
    dr <- c(-rg / (2 * G[1, 1]), 1 / sqrt(prod(diag(G))), -rg / (2 * G[2, 2]), 0, 0, 0)
    dh <- matrix(0, 2, 6)
    for (i in 1:2) {
        dh[i, c(1, 4) + 2 * (i - 1)] <- c(R[i, i], -G[i, i]) / (G[i, i] + R[i, i])^2
    }
    J <- rbind(diag(6), dr, dh)
    sqrt(diag(J %*% C %*% t(J)))
}

fit_one <- function(d, diagonal) {
    pd <- if (diagonal) pdDiag(~ 0 + trait:b) else pdSymm(~ 0 + trait:b)
    fit <- lme(y ~ 0 + trait:intercept + trait:x, random = list(group = pd),
               data = d, correlation = corSymm(form = ~ 1 | group/visit),
               weights = varIdent(form = ~ 1 | trait), method = "REML",
               control = lmeControl(opt = "optim", msMaxIter = 400,
                                    tolerance = 1e-9, reltol = 1e-13))
    G <- as.matrix(getVarCov(fit))
    sd <- sigma(fit) * coef(fit$modelStruct$varStruct, unconstrained = FALSE,
                            allCoef = TRUE)[c("1", "2")]
    r <- coef(fit$modelStruct$corStruct, unconstrained = FALSE)
    R <- outer(sd, sd) * matrix(c(1, r, r, 1), 2)
    re <- as.matrix(ranef(fit)[as.character(seq_len(q)), ])
    ebv <- e$vectors %*% (sqrt(e$values) * re)
    list(fit = fit, G = G, R = R, values = c(as.numeric(logLik(fit)), G[lower.tri(G, TRUE)],
         R[lower.tri(R, TRUE)], unname(fixef(fit)), diag(G) / diag(G + R), c(ebv)))
}

# Exercise the R twin's actual comparison on these independent REML results
# if a checkout is supplied. Only the extractor and its null helper are needed.
if (length(args)) {
    twin <- new.env()
    sys.source(file.path(args[1], "R", "fit-object.R"), envir = twin)
    sys.source(file.path(args[1], "R", "extractors.R"), envir = twin)
}
compare <- function(masked) {
    d <- dat
    response <- Y
    if (masked) {
        d <- subset(dat, !(visit == 1 & trait == 2))
        response[seq(1, nrow(Y), 4), 2] <- NA_real_
    }
    null <- fit_one(d, TRUE)
    full <- fit_one(d, FALSE)
    tab <- anova(null$fit, full$fit)
    df <- diff(tab$df)
    stat <- tab[["L.Ratio"]][2]
    p <- tab[["p-value"]][2]
    stopifnot(df == 1, stat > 0, abs(p - pchisq(stat, df, lower.tail = FALSE)) < 1e-12)
    if (length(args)) {
        wrap <- function(fit, model, np) {
            structure(list(spec = list(method = "REML", family = "gaussian"),
                payload = list(Y = response, X = X, pedigree = ped,
                               metadata = list(trait_names = colnames(Y), fixed_colnames = colnames(X))),
                result = list(loglik = fit$values[1], nobs = nrow(d), converged = TRUE,
                              genetic_structure = model, n_genetic_params = np)),
                      class = "hsquared_fit")
        }
        a <- wrap(null, "diagonal", 2L)
        b <- wrap(full, "unstructured", 3L)
        ans <- twin$covariance_structure_lrt(a, b)
        stopifnot(ans$df == df, !ans$boundary, abs(ans$statistic - stat) < 1e-12,
                  abs(ans$pvalue - p) < 1e-12)
        bad <- b
        bad$payload$Y[1, 1] <- bad$payload$Y[1, 1] + 1
        stopifnot(inherits(try(twin$covariance_structure_lrt(a, bad), silent = TRUE), "try-error"))
        b$result$loglik <- a$result$loglik - 1e-9
        worse <- suppressWarnings(twin$covariance_structure_lrt(a, b))
        stopifnot(worse$statistic < 0, is.na(worse$pvalue))
    }
    c(nobs = nrow(d), df = df, statistic = stat, pvalue = p, null$values, full$values,
      observed_se(response, full$G, full$R))
}
fields <- c("loglik", "G11", "G21", "G22", "R11", "R21", "R22",
            "intercept1", "intercept2", "slope1", "slope2", "h2_1", "h2_2",
            paste0("ebv", rep(1:2, each = q), "_", ped$animal))
out <- data.frame(quantity = c("nobs", "df", "statistic", "pvalue",
                              paste0("diagonal_", fields), paste0("unstructured_", fields),
                              paste0("se_", c(fields[2:7], "rg", "h2_1", "h2_2"))),
                  complete = unname(compare(FALSE)), missing = unname(compare(TRUE)))
if (length(args) >= 2L) {
    write.csv(out, args[2], row.names = FALSE, quote = FALSE)
} else {
    expected <- read.csv("test/fixtures/w62_covariance_lrt.csv")
    stopifnot(identical(out$quantity, expected$quantity),
              max(abs(out[-1] - expected[-1])) < 1e-5)
}
print(head(out, 5))
message(R.version.string, ", nlme ", packageVersion("nlme"),
        if (length(args)) ", hsquared extractor checked" else ", nlme only")
