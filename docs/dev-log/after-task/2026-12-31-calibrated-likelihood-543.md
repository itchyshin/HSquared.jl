# Calibrated pedigree confidence sets in Julia

## Implementation and scope

`calibrated_confset` constrains additive variance or heritability in a
Gaussian pedigree REML model. For an additive variance candidate it
re-estimates residual variance. For a heritability candidate it estimates
the total variance at the proposed ratio. `calibrated_correlation_set`
fits two traits with a common design. The module exports both functions
as experimental options. Neither changes the default interval calculation.

## Checks and controls

The [check log](../check-log.d/2026-12-31-calibrated-likelihood-543.md)
records the package results. `test/test_calibrated_confset.jl` checks the
univariate likelihood against a separate calculation. The two-trait test
uses four independent pairs. It checks for a likelihood ratio near zero
at the known optimum, then removes one trait's structured variance and
checks that the correlation becomes undefined.

The R and Julia results agreed on ten univariate candidates and five
correlations using matched simulated responses. Matching seeds alone
does not ensure the same responses in the two languages.

## Capability and validation debt

| Route | Evidence | Remaining work |
| --- | --- | --- |
| Additive variance and heritability | One record per animal, Gaussian REML, supplied relationship matrix | Coverage, width and the frequency of incomplete sets near the boundaries |
| Genetic correlation | Complete paired traits with a shared design, REML | Coverage near −1 and 1 and with weak variance components |

Both routes remain experimental under #543. The comparisons check the
implementation under a fixed model. They do not establish 95% coverage
or account for model selection. The package reference lists both entry
points.
