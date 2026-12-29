# Reproduce the Gaussian meta-regressions in test/fixtures/w68_meta.csv.
# Run from the repository root with R 4.6.2 and metafor 5.2-1:
#   Rscript --vanilla comparator/test-w68-meta.R           # verify
#   Rscript --vanilla comparator/test-w68-meta.R --write   # regenerate
args <- commandArgs(trailingOnly = TRUE)
if (length(args) && !identical(args, "--write")) stop("Expected no arguments or --write")
path <- "test/fixtures/w68_meta.csv"
message(R.version.string, ", metafor ", packageDescription("metafor")$Version)

# Fixed synthetic effects with unequal known sampling variances. In the
# related models each group contributes two observations, Cov(u) = sigma2 * R.
# The last model also has sampling correlations in observation order.
d <- data.frame(
    yi = c(-.26, .76, .73, -.16, .62, 1.08, .45, .42, .58, .2, -.11, .91),
    vi = c(.025, .07, .018, .03, .042, .05, .026, .056, .022, .04, .017, .031),
    x = c(-1, 0, 1, -.5, 1.5, .5, 1.2, -1.3, .2, 1, -1, -.4),
    group = rep(1:6, 2)
)
rho <- .35
id <- sort(unique(d$group))
R <- rho^abs(outer(id, id, "-"))
dimnames(R) <- list(id, id)
sampling_rho <- 0.25
obs <- seq_len(nrow(d))
sampling <- outer(sqrt(d$vi), sqrt(d$vi)) * sampling_rho^abs(outer(obs, obs, "-"))

# One-based indices, column-major covariance and 17 digits for a Float64 round trip.
rows <- function(model, method, values) {
    do.call(rbind, lapply(names(values), function(key) {
        v <- as.numeric(values[[key]])
        stopifnot(length(v) > 0L, all(is.finite(v)))
        data.frame(model = model, method = method, quantity = key,
                   index = seq_along(v), value = sprintf("%.17g", v))
    }))
}

# Full REML adds log(det(X'X))/2. All models return normal 95% intervals
# for the intercept and slope. QE uses only the known sampling variances.
fixed <- function(fit) {
    list(beta = coef(fit), vcov = vcov(fit), ci_lb = fit$ci.lb, ci_ub = fit$ci.ub,
         loglik = logLik(fit), QE = fit$QE, QEp = fit$QEp, pvalue = fit$pval)
}

reference <- rows("data", "both", c(as.list(d), list(rho = rho, sampling_rho = sampling_rho)))
for (method in c("REML", "ML")) {
    uni <- metafor::rma.uni(yi, vi, mods = ~ x, data = d, method = method,
                            test = "z", control = list(threshold = 1e-12, REMLf = TRUE))
    stopifnot(uni$tau2 > 0)
    reference <- rbind(reference, rows("uni", method, c(fixed(uni), list(
        tau2 = uni$tau2, tau2_se = uni$se.tau2, I2 = uni$I2,
        blup = metafor::ranef(uni)$pred))))
    for (model in c("mv", "correlated")) {
        known <- if (model == "mv") d$vi else sampling
        mv <- metafor::rma.mv(yi, V = known, mods = ~ x, data = d, method = method,
                              test = "z", random = ~ 1 | group, R = list(group = R),
                              Rscale = FALSE, control = list(
                                  REMLf = TRUE, optimizer = "optim", optmethod = "BFGS",
                                  # metafor 5.2-1 passes five parameter slots to optim.
                                  reltol = 1e-13, ndeps = rep(1e-5, 5)))
        u <- metafor::ranef(mv)$group
        stopifnot(mv$sigma2 > 0, identical(rownames(u), as.character(id)))
        reference <- rbind(reference, rows(model, method, c(fixed(mv), list(
            tau2 = mv$sigma2, blup = u$intrcpt))))
    }
}

if (identical(args, "--write")) {
    write.table(reference, path, sep = ",", quote = FALSE, row.names = FALSE)
}
saved <- read.csv(path, stringsAsFactors = FALSE)
stopifnot(identical(saved[1:4], reference[1:4]))
# Allow small differences in optimizers across platforms only on fitted values.
delta <- abs(saved$value - as.numeric(reference$value))
stopifnot(all(delta[saved$model == "data"] == 0), max(delta) < 1e-7)
message("Verified ", nrow(saved), " rows. Largest absolute difference = ", max(delta))
