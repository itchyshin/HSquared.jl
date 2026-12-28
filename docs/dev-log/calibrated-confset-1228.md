# Experimental calibrated pedigree covariance targets in Julia

Use `calibrated_confset(y, X, A)` for a small univariate Gaussian pedigree
design fitted by REML with one record per animal. Arrange the rows of the
response, the design, and the additive relationship covariance in the same
order. The existing fitted-model interval functions retain their defaults.

The covariance for the records is Va A + Ve I. Heritability is Va / (Va + Ve).
The fixed candidate ties both components to one total variance. The REML
likelihood on orthonormal error contrasts gives its exact scale at each
candidate. For additive variance the candidate fixes Va directly. The method refits
Ve on a bracket above which the likelihood decreases. The unrestricted
fit and the additive-variance nuisance fit use finite numerical searches.
A finite additive-variance grid leaves the upper tail untested. Each grid
candidate with a valid fit supplies its own Gaussian simulation model.
Refits that fail stay in the denominator and widen the plus-one p-value
bounds. Confidence-set components summarize retained points on the supplied
grid. The return identifies unresolved runs separately.

```julia
using HSquared
# y and X are in the same animal order as A.
result = calibrated_confset(y, X, A; grid=0:.25:1, nsim=39)
result.components
result_variance = calibrated_confset(y, X, A; target=:additive_variance,
                                     grid=[0., .25, .5, 1.], nsim=39)
```

The new standalone tests run with
`julia --project=. test/test_calibrated_confset.jl`.
The private test lane includes independent observation-space REML checks and
shared response panels. The 12-record comparison used five heritability candidates including exact
0 and 1, and five additive-variance candidates including zero and one with
residual variance zero. Each panel contained 39 shared responses. Two
deliberately failed responses were included at one candidate for each
target. R and Julia agreed on all candidate decisions. The largest
difference across both targets’ per-draw likelihoods and their ratios is below 1e-12.

An identified ratio can reach either endpoint when the corresponding
covariance is positive definite. An inadmissible singular covariance at
one remains unresolved. A zero total or a relationship matrix indistinguishable
from residual variance on the contrast space leaves the estimate undefined.

The comparison measures behavior on supplied inputs. Interval coverage and
width require separate studies. Repeated observations, permanent-environment
effects, fixed observation sampling variances, and genetic correlation
require separate constrained refits.
