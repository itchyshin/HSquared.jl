# Experimental calibrated pedigree heritability in Julia

Use `calibrated_confset(y, X, A)` for a small univariate Gaussian pedigree
design fitted by REML with one record per animal. Arrange the rows of the
response, the design, and the additive relationship covariance in the same
order. The existing fitted-model interval functions retain their defaults.

The covariance for the records is Va A + Ve I. The target is Va / (Va + Ve).
The fixed candidate ties both components to one total variance. The REML
likelihood on orthonormal error contrasts gives its exact scale at each
candidate. The unrestricted fit uses a finite numerical search. Each grid
candidate with a valid fit supplies its own Gaussian simulation model.
Refits that fail stay in the denominator and widen the plus-one p-value
bounds. Confidence-set components summarize retained points on the supplied
grid. The return identifies unresolved runs separately.

```julia
using HSquared
# y and X are in the same animal order as A.
result = calibrated_confset(y, X, A; grid=0:.25:1, nsim=39)
result.components
result.unresolved
```

The new standalone tests run with
`julia --project=. test/test_calibrated_confset.jl`.
The private test lane includes independent observation-space REML checks and
shared response panels. The 12-record comparison tests exact 0 and 1,
candidates at .02 and .98, and two deliberately failed responses at one
candidate. R and Julia agree on the resulting candidate decisions. The largest
difference across per-draw likelihoods and their ratios is below 4e-13.

An identified ratio can reach either endpoint when the corresponding
covariance is positive definite. An inadmissible singular covariance at
one remains unresolved. A zero total or a relationship matrix indistinguishable
from residual variance on the contrast space leaves the estimate undefined.

The comparison measures behavior on supplied inputs. Interval coverage and
width require separate studies. Repeated observations, permanent-environment
effects, fixed observation sampling variances, and genetic correlation
require separate constrained refits.
