# Experimental automatic genetic FA rank selection

Status: experimental Julia route. The tests in this tree exercise its mechanics. No selection-reliability or coverage study exists. One test shows an ordinary optimizer-driven K1 selection, on one stored dataset of 40 animals, under both optimizer policies. This note covers the Julia engine only; no R syntax for this route is on the R package main branch, so none is shown. Public covered count remains seven.

This comparison asks whether four traits are better described by separate genetic variances or by those variances plus one shared genetic factor. It compares K0 and K1 on the same observations. K0 still estimates a genetic variance for each trait. K counts shared factors; positive uniqueness variances keep the full genetic covariance matrix of full rank.

The supported input is complete four-trait Gaussian data, a pedigree, an intercept for each trait, and one observation per observed animal. Both candidates estimate an unstructured residual covariance. Missing responses, repeated observations, other trait counts, other fixed effects and genomic/custom relationships are outside this route.

## Julia

```julia
selection = select_fa_rank(Y, X, Z, pedigree; ids=pedigree.ids,
                         traits=["t1", "t2", "t3", "t4"],
                         optimizer_policy="arc1_v1")
selection.selection_status
selection.candidate_summary
selection.attempts
selection.selected_fit
```

You must name the optimizer policy, `"arc1_v1"` or `"arc1_v2"`. There is no default. A call without it, or with another name, fits nothing and returns `selection_status = :unsupported_input` with a reason that names the two policies. The [Arc1 Gaussian usage note](arc1-experimental-usage.md) describes the policies, their refusals, and the profile and bootstrap functions.

The experimental `reml_aic_covariance` score is minus twice the restricted log likelihood plus twice the nominal covariance parameter count. K0 has 14 parameters and K1 has 18. The reported difference is K1 minus K0, so a negative difference favors K1. Differences within 1e-6 are numerical ties and choose K0.

Both candidates need an eligible converged fit. If either lacks one after the bounded start budget, selection is unavailable and there is no selected fit. Genetic and residual covariance must also be distinguishable after removing the trait intercepts. An identity relationship matrix and the stated all-half-sib design are refusal cases.

## What was seen on small data

In a check of 6 small simulated datasets, `optimizer_policy="arc1_v1"` and `optimizer_policy="arc1_v2"` each returned a selection every time. This was a one-off check, not a study. Its script and data are not in this tree. It does not show that the policies always return a selection; earlier development runs included failures (see the [Arc1 usage note](arc1-experimental-usage.md)).

## Iteration budget

Both policies fix the budget at 2,000 iterations per start. Do not also supply `iterations`; any other value is refused.

## Reading the result

Both candidate-summary rows remain visible, including refused or unattempted candidates. The attempt table retains actual optimizer starts and their failure reasons. Its `optimizer_objective` column stores the raw negative log likelihood reported by the optimizer for troubleshooting. The comparison fields `loglik` and `criterion` are populated only after the independent same-covariance check passes; rejected or unfinished scores remain missing. The independently reevaluated likelihood and discrepancy can remain visible on a rejected attempt as diagnostics. Candidate ranges, covariance disagreement and start sensitivity use completed, verified attempts, including verified attempts that did not converge. Cancellation propagates and retains a partial ledger with no completed winner.

The uniqueness floor is 1e-4 in each trait's squared units, so changes in trait units can affect the admissible candidates. Near-floor and start-sensitivity flags are visible. The score is an experimental comparison rule for this singular covariance family. It does not give a probability that a biological rank is true. Fit uncertainty is conditional on the selected rank; selection reliability and selection-adjusted interval coverage require separate evidence.

`test/arc1_fixes_fa.jl` runs the full selector with its normal starts on one stored dataset and requires K1. It repeats this with the data multiplied by 30 (`arc1_v2`) and in another trait order (`arc1_v1`). One dataset says nothing about how often the right rank is chosen. Rank-recovery and reliability studies remain separate work.

No Arc1 study or campaign is evidenced here, and selection reliability and interval calibration remain unestablished.
