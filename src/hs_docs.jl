# Help text for the R-named result functions in hs_extractors.jl. Wording follows
# the matching R help pages, including their cautions.
#
# One deliberate difference: R's extractors silently ignore arguments they do not
# know (`heritability(fit, level = 0.9)`); here such a call is an error.

"""
    G_matrix(fit)

The genetic covariance matrix G of a multivariate fit, with trait names. Another name for `genetic_covariance`. Check `fit_diagnostics(fit)` first: a genetic correlation of +1 or -1 means the estimate lies on the edge of what is possible.
"""
G_matrix

"""
    R_matrix(fit)

The residual covariance matrix of a multivariate fit, with trait names. Another name for `residual_covariance`.
"""
R_matrix

"""
    residual_covariance(fit)

The residual covariance matrix of a multivariate fit, with trait names.
"""
residual_covariance

"""
    residual_correlation(fit)

The residual correlation matrix of a multivariate fit, with trait names.
"""
residual_correlation

"""
    covariance_standard_errors(fit)

Large-sample standard errors for the genetic and residual covariances and correlations, and for each trait's heritability, when an unstructured multivariate fit reports them. They come from finite differences of the REML log-likelihood and are not coverage-calibrated.
"""
covariance_standard_errors

"""
    eigen_G(fit)

Eigenvalues (`values`, largest first) and eigenvectors (`vectors`) of G from a multivariate fit. They describe G itself, so they do not depend on how factor loadings are rotated.
"""
eigen_G

"""
    specific_variance(fit)

The trait-specific genetic variances (Psi) of a factor-analytic multivariate fit.
"""
specific_variance

"""
    latent_breeding_values(fit)

Reserved name. Latent breeding values depend on how factor loadings are rotated, so this stops with an explanation, as R does.
"""
latent_breeding_values

"""
    common_env_effects(fit)

Predicted common-environment effects of a model with a `common_env()` term.
"""
common_env_effects

"""
    common_env_proportion(fit)

The common-environment share of phenotypic variance, c2 = Vc / (Va + Vc + Ve). It is a variance ratio, not a heritability.
"""
common_env_proportion

"""
    common_env_proportion_interval(fit; level = 0.95)

A large-sample (logit delta-method) interval for c2, for a two-effect fit that contains one. It is not coverage-calibrated.
"""
common_env_proportion_interval

"""
    maternal_effects(fit)

Predicted maternal genetic effects of a model with a `maternal_genetic()` term.
"""
maternal_effects

"""
    maternal_proportion(fit)

The maternal genetic share of phenotypic variance, m2. It is a variance ratio, not a heritability. In the two-effect model the direct and maternal effects are taken to be uncorrelated.
"""
maternal_proportion

"""
    maternal_proportion_interval(fit; level = 0.95)

A large-sample (logit delta-method) interval for m2, for a two-effect fit that contains one. It is not coverage-calibrated.
"""
maternal_proportion_interval

"""
    direct_heritability(fit)

Direct heritability, h2_d = Va_direct / Vp, of a correlated direct-maternal fit.
"""
direct_heritability

"""
    total_heritability(fit)

Willham's total heritability, (Vd + 1.5 Cov(d, m) + 0.5 Vm) / Vp, of a correlated direct-maternal fit.
"""
total_heritability

"""
    direct_variance(fit)

The direct additive genetic variance of a correlated direct-maternal fit.
"""
direct_variance

"""
    partner_variance(fit)

The maternal (partner) additive genetic variance of a correlated direct-maternal fit.
"""
partner_variance

"""
    direct_maternal_covariance(fit)

The genetic covariance between direct and maternal effects of a correlated direct-maternal fit.
"""
direct_maternal_covariance

"""
    permanent_effects(fit)

Predicted permanent-environment effects of a repeatability model. Separating them from additive genetic effects needs repeated records.
"""
permanent_effects

"""
    repeatability(fit)

Repeatability, (Va + Vpe) / (Va + Vpe + Ve), of a model with a `permanent()` term. Fixed-effect variance is not in the denominator.
"""
repeatability

"""
    gamma_matrix(fit)

The metafounder relationship matrix (Gamma) that was supplied to the fit. It is not estimated.
"""
gamma_matrix

"""
    metafounder_groups(fit)

The metafounder group supplied for each animal, as a table. The groups are not estimated.
"""
metafounder_groups

"""
    metafounder_effects(fit)

Group labels and predictions from the joint supplied-variance solve
`HSquared.fit_metafounder`. Formula fits still stop here, as R does,
because they return animal predictions only.
"""
metafounder_effects

"""
    rr_covariance(fit)

The genetic covariance matrix among the Legendre coefficients of a random-regression fit.
"""
rr_covariance

"""
    rr_correlation(fit; at = nothing, n = 25)

The genetic correlation between points along the covariate of a random-regression fit. `at` gives the points; otherwise `n` evenly spaced points are used.
"""
rr_correlation

"""
    random_coefficients(fit)

Predicted Legendre coefficients for each animal of a random-regression fit, as a long table.
"""
random_coefficients

"""
    fixef(fit)

Fixed-effect estimates with their names. The same as `coef(fit)`.
"""
fixef

"""
    ranef(fit)

Predicted random effects, one table for each random term.
"""
ranef

"""
    logLik(fit)

The log-likelihood of the fit. The same as `loglikelihood(fit)`. REML log-likelihoods are comparable only between fits with the same fixed effects.
"""
logLik

"""
    coef(fit::HSquaredFit)

Fixed-effect estimates with their names, as in R's `coef(fit)`.
"""
coef(::HSquaredFit)

"""
    nobs(fit::HSquaredFit)

The number of observations used in the fit.
"""
nobs(::HSquaredFit)

"""
    aic(fit::HSquaredFit)

Akaike's information criterion. The same as `AIC(fit)`; it stops where R's `AIC()` refuses the fit.
"""
aic(::HSquaredFit)

"""
    bic(fit::HSquaredFit)

The Bayesian information criterion. The same as `BIC(fit)`. It stops wherever `AIC` does; R's `BIC()` lets some of those fits through.
"""
bic(::HSquaredFit)

"""
    fitted(fit::HSquaredFit)

Fitted values. As in R, new data are refused.
"""
fitted(::HSquaredFit)

"""
    residuals(fit::HSquaredFit)

Response minus fitted values. As in R, new data are refused.
"""
residuals(::HSquaredFit)

"""
    vcov(fit::HSquaredFit)

Not available: stops with R's explanation, because no validated covariance matrix of the estimates exists yet.
"""
vcov(::HSquaredFit)

"""
    confint(fit::HSquaredFit)

Not available: stops with R's explanation. See `heritability_interval` for the experimental interval that does exist.
"""
confint(::HSquaredFit)

"""
    profile(fit::HSquaredFit)

Not available: stops with R's explanation, because profile-likelihood intervals for a fit are planned.
"""
profile(::HSquaredFit)

"""
    anova(fit::HSquaredFit)

Not available: stops with R's explanation, because likelihood-ratio comparison of fits is planned.
"""
anova(::HSquaredFit)
