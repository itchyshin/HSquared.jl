# Experimental calibrated correlation in Gaussian pedigree models

Use `calibrated_correlation_set(Y, X, K)` for two complete Gaussian
responses that share a fixed-effect design. Supply the additive relationship
covariance on observation rows in the same order as both responses and
the design. This dense interface fits two arbitrary symmetric positive
semidefinite trait covariance matrices by REML.

The target is the off-diagonal additive covariance divided by the two
additive standard deviations. Either additive variance at zero leaves that
correlation undefined. The endpoints at -1 and +1 are allowed when the
total observation covariance supports a Gaussian likelihood and both
additive variances are positive.

```julia
using HSquared
result = calibrated_correlation_set(Y, X, K; grid=-1:.25:1, nsim=39)
result.tests
result.components
```

The function refits the model at every candidate and simulates from that
candidate's fitted model. Failed refits widen the Monte Carlo p-value
bounds. The returned components approximate a confidence set on the supplied
grid. Empirical coverage needs a separate study. Existing interval methods
retain their current defaults.
