# Rscript comparator/test-w75-factor-design.R test/fixtures/w75_factor_design.toml [path-to-hsquared]
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) %in% 1:2)
options(contrasts = c("contr.treatment", "contr.poly"))
if (length(args) == 2L) {
  for (file in c("conditions", "model-spec", "model-spec-inspect", "hs_data", "animal", "bridge-payload", "qg-effects")) {
    source(file.path(args[2L], "R", paste0(file, ".R")))
  }
}

ped <- data.frame(id = paste0("a", 1:12),
                  sire = c(rep("0", 4), "a1", "a1", "a2", "a2", "a5", "a5", "a6", "a6"),
                  dam = c(rep("0", 4), "a3", "a4", "a3", "a4", "a7", "a8", "a7", "a8"))
# Tabular additive relationships from the original pedigree, independent of Julia.
A <- diag(nrow(ped))
for (i in 5:nrow(ped)) {
  s <- match(ped$sire[i], ped$id)
  d <- match(ped$dam[i], ped$id)
  earlier <- seq_len(i - 1L)
  A[i, earlier] <- A[earlier, i] <- (A[s, earlier] + A[d, earlier]) / 2
  A[i, i] <- 1 + A[s, d] / 2
}
animal <- rep(seq_len(nrow(ped)), each = 4L)
group <- rep(c("lo", "med", "hi", "top"), nrow(ped))
age <- (seq_along(animal) %% 7L - 3L) / 2
base_order <- c("hi", "med", "lo", "top")
batch <- ordered(group, levels = c("hi", "unused", "med", "lo", "top"))
ordered_batch <- ordered(group, levels = base_order)
code <- c(-1, 2, 10, Inf)[match(group, c("lo", "med", "hi", "top"))]
set.seed(7505)
u <- drop(t(chol(A)) %*% rnorm(nrow(A), sd = 1.5))
y <- 3 + c(0, -0.5, 2, 1)[match(group, base_order)] + 0.7 * age +
  u[animal] + rnorm(length(animal), sd = 0.9)
dat <- data.frame(y, id = ped$id[animal], group, age, batch, ordered_batch, code)
K <- A[animal, animal]

# Concentrate out the total variance and optimize the fraction of additive variance.
likelihood <- function(X, h, reml) {
  C <- chol(h * K + (1 - h) * diag(nrow(dat)))
  Xw <- forwardsolve(t(C), X)
  yw <- forwardsolve(t(C), y)
  q <- qr(Xw)
  df <- if (reml) length(y) - ncol(X) else length(y)
  s2 <- sum(qr.resid(q, yw)^2) / df
  beta <- qr.coef(q, yw)
  loglik <- -sum(log(diag(C))) - df / 2 * (1 + log(2 * pi * s2))
  if (reml) loglik <- loglik - sum(log(abs(diag(qr.R(q)))))
  ebv <- h * A[, animal, drop = FALSE] %*%
    backsolve(C, yw - Xw %*% beta)
  list(loglik = loglik, beta = beta, ebv = drop(ebv), va = h * s2, ve = (1 - h) * s2)
}

rhs <- c(
  treatment = 'factor(group, levels = c("hi", "med", "lo", "top")) * age',
  ordered = 'ordered(group, levels = base_order) * age',
  collapsed = '0 + factor(labels = c("upper", "middle", "lower", "upper"), group, base_order)',
  prefixed = 'factor(code, c(10, Inf, -1, 2), "G", exclude = NULL)',
  refactor = 'factor(batch)',
  unordered = 'factor(ordered_batch, ordered = 0)',
  as_factor = 'as.factor(ordered_batch)',
  exclude = 'factor(group, levels = c("unused", base_order), exclude = "unused", labels = "G")',
  partial = 'factor(group, l = "G", levels = base_order)'
)

fixture_lines <- "# Generated with comparator/test-w75-factor-design.R using R stats."
emit <- function(key, value) {
  scalar <- function(x) {
    if (is.character(x)) return(encodeString(x, quote = '"'))
    if (is.infinite(x)) return(if (x > 0) "inf" else "-inf")
    sprintf("%.15g", x)
  }
  values <- vapply(value, scalar, character(1L))
  fixture_lines <<- c(fixture_lines, paste0(key, " = [", paste(values, collapse = ", "), "]"))
}
for (name in names(dat)) if (!is.factor(dat[[name]])) emit(name, dat[[name]])
emit("animal_ids", ped$id)
emit("sire", ped$sire)
emit("dam", ped$dam)
emit("base_order", base_order)
emit("batch_levels", levels(batch))
rhs["ordered_ml"] <- rhs["ordered"]
for (name in names(rhs)) {
  reml <- name != "ordered_ml"
  X <- model.matrix(as.formula(paste("y ~", rhs[[name]])), dat)
  stopifnot(qr(X)$rank == ncol(X))
  if (length(args) == 2L && reml) {
    formula <- as.formula(paste("y ~", rhs[[name]], "+ animal(1 | id, pedigree = ped)"))
    twin <- hs_build_model_spec(formula, dat, gaussian(), reml)
    payload <- hs_build_bridge_payload(twin)
    stopifnot(identical(X, twin$fixed$design),
              identical(as.vector(X), as.vector(payload$X)),
              identical(colnames(X), payload$metadata$fixed_colnames))
  }
  fixture_lines <- c(fixture_lines, "", paste0("[", name, "]"))
  emit("rhs", rhs[[name]])
  emit("columns", colnames(X))
  emit("design", as.vector(X))
  emit("contrast_terms", names(attr(X, "contrasts")))
  emit("contrast_families", unlist(attr(X, "contrasts")))
  if (name %in% c("treatment", "ordered", "ordered_ml")) {
    opt <- optimize(function(h) likelihood(X, h, reml)$loglik, c(0, 1 - 1e-8), maximum = TRUE, tol = 1e-12)
    stopifnot(opt$maximum > 0.1, opt$maximum < 0.9)
    result <- likelihood(X, opt$maximum, reml)
    for (key in names(result)) emit(key, result[[key]])
  }
}
writeLines(fixture_lines, args[1L])
