# Experimental automatic genetic FA rank selection

Status: experimental Julia route. The tests in this tree exercise its mechanics. No selection-reliability or coverage study exists. One test shows an ordinary optimizer-driven K1 selection, on one stored dataset of 40 animals, under the two opt-in Arc1 policies. The route without `optimizer_policy` has no such test. This note covers the Julia engine only; no R syntax for this route is on the R package main branch, so none is shown. Public covered count remains seven.

This comparison asks whether four traits are better described by separate genetic variances or by those variances plus one shared genetic factor. It compares K0 and K1 on the same observations. K0 still estimates a genetic variance for each trait. K counts shared factors; positive uniqueness variances keep the full genetic covariance matrix of full rank.

The supported input is complete four-trait Gaussian data, a pedigree, an intercept for each trait, and one observation per observed animal. Both candidates estimate an unstructured residual covariance. Missing responses, repeated observations, other trait counts, other fixed effects and genomic/custom relationships are outside this route.

## Julia

```julia
selection = select_fa_rank(Y, X, Z, pedigree; ids=pedigree.ids,
                         traits=["t1", "t2", "t3", "t4"])
selection.selection_status
selection.candidate_summary
selection.attempts
selection.selected_fit
```

The experimental `reml_aic_covariance` score is minus twice the restricted log likelihood plus twice the nominal covariance parameter count. K0 has 14 parameters and K1 has 18. The reported difference is K1 minus K0, so a negative difference favors K1. Differences within 1e-6 are numerical ties and choose K0.

Both candidates need an eligible converged fit. If either lacks one after the bounded start budget, selection is unavailable and there is no selected fit. Genetic and residual covariance must also be distinguishable after removing the trait intercepts. An identity relationship matrix and the stated all-half-sib design are refusal cases.

## What was seen on small data

In a check of 6 small simulated datasets, the call above (no `optimizer_policy`) returned `:unavailable` every time, while `optimizer_policy="arc1_v1"` and `optimizer_policy="arc1_v2"` each returned a selection. This was a one-off check, not a study. Its script and data are not in this tree. It does not show that the Arc1 policies always return a selection; earlier development runs included failures (see the [Arc1 usage note](arc1-experimental-usage.md)). Do not read the default call as a working selector on small data.

## Iteration budget

The default iteration budget is 2000. In the retained eight-animal execution witness, both ranks were unavailable at that budget because all three starts were unconverged. The same ordinary starts converged at 10000 iterations and selected K0. Increasing the budget can help a particular fit; it does not guarantee convergence or reliable rank selection. Use `iterations = 10000` in Julia when inspecting that retained fixture.

## Reading the result

Both candidate-summary rows remain visible, including refused or unattempted candidates. The attempt table retains actual optimizer starts and their failure reasons. Its `optimizer_objective` column stores the raw negative log likelihood reported by the optimizer for troubleshooting. The comparison fields `loglik` and `criterion` are populated only after the independent same-covariance check passes; rejected or unfinished scores remain missing. The independently reevaluated likelihood and discrepancy can remain visible on a rejected attempt as diagnostics. Candidate ranges, covariance disagreement and start sensitivity use completed, verified attempts, including verified attempts that did not converge. Cancellation propagates and retains a partial ledger with no completed winner.

The uniqueness floor is 1e-4 in each trait's squared units, so changes in trait units can affect the admissible candidates. Near-floor and start-sensitivity flags are visible. The score is an experimental comparison rule for this singular covariance family. It does not give a probability that a biological rank is true. Fit uncertainty is conditional on the selected rank; selection reliability and selection-adjusted interval coverage require separate evidence.

For the route without `optimizer_policy`, the retained ordinary optimizer fixtures select K0. Its selected-K1 results are tested only with controlled witnesses built around eligible K1 fits. For `arc1_v1` and `arc1_v2`, `test/arc1_fixes_fa.jl` runs the full selector with its normal starts on one stored dataset and requires K1. It repeats this with the data multiplied by 30 (`arc1_v2`) and in another trait order (`arc1_v1`). One dataset says nothing about how often the right rank is chosen. Rank-recovery and reliability studies remain separate work.

## Separate Arc1 optimizer policy

The `optimizer_policy = "arc1_v1"` control is a separate opt-in optimizer policy introduced by the Arc1 Gaussian reliability programme. The examples above document the earlier bounded selector route and retain their original meaning. The Julia call below selects the newer policy and supplies a validated `Pedigree`:

```julia
selection = select_fa_rank(Y, X, Z, pedigree;
    ids=pedigree.ids, traits=["t1", "t2", "t3", "t4"],
    optimizer_policy="arc1_v1")
```

This policy fixes the per-start iteration budget at 2,000; do not also supply an `iterations` override. Omitting the policy preserves the earlier route, which does not have the refusal for small trait variances or the boundary checks that the Arc1 policies have. The [Arc1 Gaussian usage note](arc1-experimental-usage.md) documents the profile and bootstrap functions. No Arc1 study or campaign is evidenced here, and selection reliability and interval calibration remain unestablished.
