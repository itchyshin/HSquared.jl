# Independent base-R reference for the supplied-variance metafounder model.
# Rscript --vanilla comparator/test-w76-metafounder-mme.R [--write]
args <- commandArgs(trailingOnly = TRUE)
if (length(args) && !identical(args, "--write")) stop("Expected only --write or no arguments")
script <- sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE))
fixture <- file.path(dirname(normalizePath(script)), "..", "test", "fixtures",
                     "w76_metafounder_mme.csv")

animals <- letters[1:7]
sire <- c("0", "0", "a", "0", "c", "c", "e")
dam <- c("0", "0", "b", "b", "d", "b", "f")
group_of <- c("West", "East", "0", "West", "0", "0", "0")
groups <- c("West", "East")
ids <- c(groups, animals)
Gamma <- matrix(c(0.52, -0.12, -0.12, 0.34), 2, 2)

# Tabulate the full relationship matrix in pedigree order. Each unknown
# parent is drawn from the animal's group, including both parents of a and b.
A <- matrix(0, length(ids), length(ids), dimnames = list(ids, ids))
A[groups, groups] <- Gamma
for (i in seq_along(animals)) {
    child <- animals[i]
    s <- if (sire[i] == "0") group_of[i] else sire[i]
    d <- if (dam[i] == "0") group_of[i] else dam[i]
    earlier <- ids[seq_len(length(groups) + i - 1L)]
    stopifnot(s %in% earlier, d %in% earlier)
    A[child, earlier] <- A[earlier, child] <- (A[s, earlier] + A[d, earlier]) / 2
    A[child, child] <- 1 + A[s, d] / 2
}

observed <- c("g", "c", "b", "f", "c", "a", "g", "d", "f")
X <- cbind(intercept = 1, x = c(-2, 0, 1, -1, 3, 1, 2, 0, 2))
y <- c(2.4, 0.3, 1.5, 1.7, 2.8, -0.6, 3.1, 0.8, 1.2)
Z <- 1 * outer(observed, ids, "==")
G <- 1.7 * A
sigma_e2 <- 0.65

# GLS projection accounts for estimating both fixed effects in the PEV.
K <- G %*% t(Z)
Vi <- solve(Z %*% K + diag(sigma_e2, length(y)))
ViX <- Vi %*% X
B <- solve(crossprod(X, ViX), t(ViX))
P <- Vi - ViX %*% B
beta <- drop(B %*% y)
effect <- drop(K %*% P %*% y)
pev <- diag(G - K %*% P %*% t(K))
reliability <- 1 - pev / diag(G)
fitted <- drop(X %*% beta + Z %*% effect)

# Cross-check the covariance calculation with Henderson's mixed equations.
W <- cbind(X, Z)
random <- ncol(X) + seq_along(ids)
C <- crossprod(W) / sigma_e2
C[random, random] <- C[random, random] + solve(G)
solution <- solve(C, crossprod(W, y) / sigma_e2)
stopifnot(max(abs(drop(solution) - c(beta, effect))) < 1e-12,
          max(abs(diag(solve(C))[random] - pev)) < 1e-12,
          all(pev > 0), all(reliability >= 0 & reliability <= 1))

rows <- function(metric, id, value) {
    data.frame(metric, id = as.character(id), value = unname(value))
}
reference <- rbind(rows("beta", colnames(X), beta),
                   rows("effect", ids, effect),
                   rows("pev", ids, pev),
                   rows("reliability", ids, reliability),
                   rows("diagonal", ids, diag(A)),
                   rows("fitted", seq_along(y), fitted))
if (identical(args, "--write")) {
    output <- transform(reference, value = sprintf("%.17g", value))
    write.csv(output, fixture, quote = FALSE, row.names = FALSE)
}
saved <- read.csv(fixture, colClasses = c("character", "character", "numeric"))
stopifnot(identical(names(saved), names(reference)),
          identical(saved$metric, reference$metric), identical(saved$id, reference$id),
          all(is.finite(saved$value)), max(abs(saved$value - reference$value)) < 1e-12)
cat("Verified", nrow(reference), "metafounder values and the mixed-equation cross-check.\n")
