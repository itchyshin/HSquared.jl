# Experimental Arc1 Gaussian routes

Status: Arc1 is an opt-in experimental Julia implementation. The tests in this tree exercise its mechanics on small engineering fixtures. No development, pilot or confirmation study is evidenced here, and no selection-reliability or interval-calibration result exists. The public covered count remains seven.

This note describes narrow expert routes in the Julia engine. It does not change the default fit path or enable general factor-analytic formula syntax. R syntax for these routes is not on the R package main branch, so none is shown. Read the [capability status](capability-status.md) for current scope and the [Arc1 design record](arc1-gaussian-reliability-20261002.md) for the frozen study plan.

## Automatic K0/K1 selection

The automatic selector compares a diagonal genetic covariance (K0) with a one-factor genetic covariance (K1) for four complete Gaussian traits. The supported design uses a validated pedigree, one record per observed animal, trait intercepts, and an unstructured residual covariance. Other numbers of traits, missing responses, repeated records, other fixed effects, and genomic or custom relationship inputs are outside this route.

In Julia, `select_fa_rank` accepts the optional `optimizer_policy="arc1_v1"` with a validated `Pedigree`. `optimizer_policy="arc1_v2"` is an explicit alternative with the same call shape; it uses a different covariance representation and optimizer start schedule. Neither is the default:

```julia
selection = select_fa_rank(Y, X, Z, pedigree;
    ids=pedigree.ids,
    traits=["trait1", "trait2", "trait3", "trait4"],
    optimizer_policy="arc1_v1")
```

Without `optimizer_policy`, the earlier bounded route applies. In a check of 6 small simulated datasets (a one-off check, not a study; its script and data are not in this tree), the call without `optimizer_policy` returned `:unavailable` every time, while `arc1_v1` and `arc1_v2` returned a selection. Six selections out of six is not a success rate; earlier development runs of this programme included failed selections (see Interpretation boundary). The `arc1_v1` policy uses a frozen 2,000-iteration budget per start, retains attempted and unfinished starts, and reports optimizer diagnostics. Supplying a different iteration count is refused. A completed eligible fit or a selected rank is not evidence that selection will be reliable across datasets.

Automatic selection remains distinct from a fixed-rank call. It does not open `cov = fa()` formula syntax, other ranks, or default activation. The earlier [automatic-rank note](auto-fa-rank-experimental-usage.md) documents a separate bounded selector route.

Measured cost (one Mac, one run each, not a benchmark): one `select_fa_rank` call at N=160 took 6 to 18 s and allocated about 10 GiB in total over the call. The script and log are not in this tree. Cost varies with the data and the policy.

### Units, the floor and refusals you may see

The uniqueness floor of the factor-analytic model is a fixed 1e-4 in the squared units of each trait as recorded. The model is not standardised behind the scenes, so the same data in different units is a slightly different model. Two things follow.

- A trait that is constant (zero variance) is refused before fitting with the same status and error, and the message names the trait. It carries no information about heritability; remove it or correct the column.
- If any trait has a phenotypic variance below 0.1 in its recorded units (a standard deviation below about 0.32), `arc1_v1` and `arc1_v2` refuse before fitting. `select_fa_rank` returns `selection_status = :unsupported_input` and `fit_multivariate_reml` throws an `ArgumentError`. The message names the trait, its variance and the floor, and tells you to rescale. Multiply the trait by a constant so that its standard deviation is near 1, fit, and convert the estimates back: variances scale with the square of the constant, heritabilities do not change.
- Large units are accepted. The optimiser works in coordinates scaled by each trait's standard deviation, and the limits that accept or reject a start are applied in those coordinates. Because the floor is fixed in recorded units, the same data in other units is still a slightly different model, and which starts are accepted, and so whether you get a fit or `:unavailable`, can still differ between units or between orders of the trait columns. Diagnostics such as `final_gradient_inf_norm` and the finite-difference discrepancies are reported in those coordinates.

A start is now rejected, with `optimizer_assessment_status = :boundary_optimality_failure`, when it stops on a boundary while the likelihood still rises away from it: a uniqueness on its floor, zero loadings, or a singular residual covariance. A start that stops with a uniqueness on its floor or with a singular residual covariance is first restarted once from the interior; `boundary_restart` on the optimizer record says whether that happened and for which of the two. A start that stops at zero loadings is not restarted.

Under `arc1_v1`, a uniqueness whose best value is the floor itself is reported at 1e-16 above the floor (1e-12 times the floor), and `floor_projection` on the optimizer record lists the traits concerned. `arc1_v2` reports the excess the optimiser reached, which can be smaller.

Selection is `:unavailable` when any attempt that was not accepted reaches a log-likelihood more than 5e-7 above the chosen fit of its rank (half the 1e-6 tie band of the criterion). This now holds for both ranks and both policies, including attempts dropped because a recheck missed its tolerance or a rounded covariance failed a positive-definiteness test.

`boundary_sensitive` and `start_sensitive` are now computed on these routes. `boundary_sensitive = true` means a chosen K0 or K1 fit has a uniqueness within 1e-6 of the trait's phenotypic variance above its floor. `start_sensitive = true` means completed starts of one rank reached log-likelihoods more than 5e-7 apart, or a better attempt was not accepted. Both are warnings to read the attempts, not verdicts.

A refusal for a constant trait or for small units is returned with the planned start schedule and the design and relationship fingerprints, and no start is run. A bootstrap whose simulated data fall below the variance limit therefore reports the replicate as a failed selection with the unit message. A trait whose variance is only just above 0.1 can lose replicates this way; rescale it before bootstrapping.

With `arc1_v2`, a K1 fit reports `genetic_loadings` as a vector with the optimiser's sign, and `genetic_loadings_canonical` as a 4 by 1 matrix whose largest loading is positive, the form `arc1_v1` reports.

With a policy, `fit_multivariate_reml` applies `max_dense_cells` as the default route does. `ledger_sink` without a policy is an error, because nothing would be written to it.

## Repeatability profile intervals

`arc1_profile_v1` profiles five quantities: additive variance (`Va`), permanent-environment variance (`Vpe`), residual variance (`Ve`), heritability (`h2`), and repeatability (`t`). The model is univariate Gaussian, with a pedigree animal effect and a permanent-environment effect. Each observed animal must have exactly two records. The profile route cannot apply the legacy dense-cell cap. The likelihood-ratio cutoff is fixed at 3.841458820694124, the candidate nominal 95% cutoff; coverage remains unvalidated.

The Julia engine entry points are `arc1_profile_repeatability(y, X, Z, pedigree; ids=pedigree.ids)` and `arc1_confint(profile_result)`. Supply a validated `Pedigree`, a finite full-column-rank fixed-effect matrix `X` with fewer columns than response rows, an incidence matrix `Z`, and two responses per observed animal. The interface does not impose an intercept-only design. Measured cost (one Mac, one run, not a benchmark): one `arc1_profile_repeatability` call at N=80 took about 70 s and allocated about 70 GiB in total over the call. That total is not held at once: in a separate N=80 run the whole Julia process peaked at about 1.1 GiB. The scripts and logs are not in this tree. Cost varies with the data; expect longer run times on larger data. The result may retain separate rows for disconnected confidence-set segments. A refused or unresolved target has no interval bounds; formation on a single dataset does not establish repeated-sampling coverage.

### When the profile result gives no number

Read `point_fit_status` before any number in a profile result.

- `ok`: the point fit passed its checks and all three variance components can be told apart. `point_fit` and `point_estimates` are filled.
- `point_fit_unconverged`: no start passed its checks. `point_fit` and `point_estimates` are `nothing`, and every `estimate` in `arc1_confint` is `missing`. The best point the optimizer reached is kept as `point_fit_candidate` for diagnosis. It is not an estimate. The same status is given, with all five rows refused, if the fitted point cannot be evaluated again when the result is assembled; `point_fit_materialization_status` and `point_fit_materialization_reason` then say why. Exactly duplicated records for every animal give this status.
- `va_vpe_not_identified`: the design cannot separate additive from permanent-environment variance, so any split fits equally well. This happens with unrelated animals, and with a single full-sib family when the model has an intercept. `Va`, `Vpe` and `h2` have `missing` estimates and no interval, with this status in their rows. `Ve` is still estimated, and its interval is attempted; that interval can still be refused for its own reasons (seen with `arc1_profile_v4`, which returned `nuisance_unresolved` for `Ve` on both example designs, while `arc1_profile_v1`, `arc1_profile_v2` and `arc1_profile_v3` formed it). `t` is reported only when `Va + Vpe` is itself determined (unrelated animals, yes; one full-sib family, no). `identifiability.identified` lists which of the five quantities are reported, and `point_fit` is `nothing`.
- `residual_not_identified`: the design leaves no information that separates the residual variance (for example a fixed effect for every within-animal difference). Nothing is fitted and no estimate is given, even for a quantity that could in principle be determined.

The check is exact up to rounding: it flags components that cannot be separated at all. It does not flag a design in which they are only weakly separated; that shows as wide intervals.

`arc1_confint` stops with an error if a target's interval was computed against a different point fit than the one the result reports, or if a finite estimate lies outside its own reported confidence set. Results built by hand without the per-target `point_identity` field skip the first of these two checks. It also stops if a result whose `point_fit_status` is a failure carries a formed interval.

Limits for a variance (`Va`, `Vpe`, `Ve`) are now located to a relative width of 1e-6 of the limit itself, and a limit is accepted only if the likelihood-ratio statistic there is within 1e-4 of the cutoff. A limit that cannot meet this is refused as `root_unresolved`. Limits for `h2` and `t` keep the absolute width 1e-6.

### Covariates, recoding and refusals in the profile methods

A fixed-effect column that is constant within each animal (sex, cohort, birth year) is recognised as such whatever numbers code it. Such a column does not change which route the residual-variance profile takes. A column that differs between the two records of an animal still uses the general route.

The columns of `X` may be recoded without changing the estimates or the limits. An uncentred polynomial, such as year and year squared, does not need centring by the user. A recoding changes the reported log-likelihood only by the usual restricted-likelihood constant: for `X` replaced by `X * T` it is minus the log of the absolute determinant of `T`. `X` must still have full column rank.

For the three variance targets (additive, permanent environment, residual), a failed optimizer start causes a refusal (`nuisance_unresolved`) only when it found a likelihood more than 1e-8 above the best certified optimum. A failed start that stays at or below the best certified value does not cause a refusal on its own. This holds for `arc1_profile_v1`, `arc1_profile_v2` and `arc1_profile_v3`. The other searches keep the stricter tie rule: the heritability and repeatability targets, and the one-dimensional searches along a zero boundary that the variance targets use, still refuse when an unresolved search comes within 1e-8 below the best value. `arc1_profile_v4` also keeps its own stricter rule for the residual-variance target when every covariate is constant within animal: there a failed start that ties the best certified value is still refused.

A variance profile point is also refused when the best certified optimum has a nuisance component at exactly zero and the likelihood still rises as that component is released (the scaled derivative is beyond 5e-6 in the rising direction, or cannot be computed). The diagnostic field `winner_zero_face_not_stationary` of the nuisance status is then `true`. After the best certified optimum is chosen, each nuisance component in turn is also raised to ten fixed values between 1e-8 and 10 times the scale `s0` (only values above its own), with the other component held, and the likelihood is evaluated there. If any of these evaluations is more than 1e-8 above the best certified value, the point is refused and the diagnostic field `winner_probe_found_higher` is `true`. This catches an optimizer start that stopped just beside a zero boundary while the likelihood still rises away from it. The probe moves one component at a time on a fixed grid, so finding nothing does not show that the optimum is global. Both checks apply to all four method versions. Refusals remain possible with every method, and a refused target has no limits.

The heritability and repeatability targets use a different nuisance search, and it is the same for all four method versions. At a fixed ratio it searches the split between the two free components directly, on a grid that contains both exact ends and with a bracketed search around every grid maximum. It has no optimizer start and does not work on a log scale, so a zero boundary is compared directly with the points beside it. A point is refused (`nuisance_unresolved`) when an unresolved search comes within 1e-8 below the best value, as stated above. It is also refused when some valid evaluation at the same ratio is more than 1e-8 above the reported value; the diagnostic field `higher_evaluation_found` of the nuisance status is then `true`. This second rule only fires when a higher evaluation is in hand. It does not see a maximum that no evaluation came near, so finding nothing does not show that the optimum is global.

Variance estimates and limits are in the squared units of `y`; heritability and repeatability have no units. The search itself runs in the units of `y`, and a status can differ between two unit choices for the same data. This has been seen with `arc1_profile_v4`: on one intercept-only fixture with 14 animals the residual-variance interval formed for `y` and was refused (`nuisance_unresolved`) for `y * 1000`, `y / 1000` and `y * 1024`, while `arc1_profile_v1` formed the same interval at every scaling. The refusals of `arc1_profile_v4` are not only a matter of units: on the same 14 animals with an intercept and a 0/1 sex column, its residual-variance interval was refused in the original units of `y` as well, while `arc1_profile_v1` formed an interval.

## Full-reselection bootstrap intervals

`arc1_bootstrap_v1` targets the four trait heritabilities from the automatic K0/K1 selector. Every bootstrap sample reruns the complete selector. The user supplies a fixed bootstrap budget `B` and exactly `B` distinct UInt64 seeds; no seed schedule is chosen implicitly.

No interval is formed when `B` is below 41. The status is then `:insufficient_bootstrap_count` and the bounds are missing. The refits still run and are kept, so check `B` before a long run. The number 41 is arithmetic: with fewer draws, the 2.5% and 97.5% points are interpolated from the most extreme draw. It does not make 41 draws adequate for estimating useful endpoints or assessing coverage. Use a study budget only after runtime is measured.

At `B=41` or more, at least 99% of the requested refits must be usable. Otherwise the status is `:insufficient_usable_bootstrap` and the bounds are missing. Below `B=100` this means that every refit must succeed.

The bounds are computed from the successful refits only. A failed refit counts against the 99% rule but does not enter the bounds, so an interval with failed refits describes the cases in which the selector succeeded. Each interval row reports `usable_bootstrap_count` and `requested_bootstrap_count`.

The lower bound can never be 0. Every fit holds each genetic variance at or above a fixed floor of 0.0001, in the squared units of the supplied responses, so every refit gives a heritability above 0. Do not read a lower bound above 0 as evidence of genetic variance, and do not use the interval as a test of zero heritability. Each interval row has a field `lower_at_uniqueness_floor`. It is `true` when the lower bound comes only from refits whose genetic variance for that trait is within 1% of the floor, `false` when it does not, and missing when no interval is formed or the fitted covariances were not stored. A value of `false` does not turn the interval into a test of zero heritability: the bound may still be interpolated between a refit at the floor and one above it.

The Julia entry point is `arc1_bootstrap(selection, Y, X, Z, pedigree; selector=:arc1_v1, B, seeds, ids=pedigree.ids, traits)`. Supply one explicit seed per requested bootstrap attempt. Failed inner fits stay in the list of attempts and are not silently replaced. Refused targets remain as rows with missing bounds. Bootstrap intervals use fixed nominal 95% percentile bounds; coverage remains unvalidated.

## Interpretation boundary

These routes are experimental and opt-in. The tests in this tree run them on small synthetic fixtures. Intervals formed on those fixtures, and refusals returned on them, show that the code runs. They do not estimate selection reliability or coverage. Earlier development runs, recorded in HSquared.jl#498 and issue #474 and made on earlier source versions, included failures: 25 of 30 selector attempts were usable in one N=80 no-signal cell; 6 of 16 bootstrap intervals formed at B=19, with 21 of 304 inner selections failing; and 28 of 30 profile targets formed in a six-case check. One N=320 `arc1_profile_v4` attempt reached its 30-minute limit. These counts are not rates for the current source, but expect refusals and failures. Profile refusals, bootstrap failures and disconnected profile segments stay visible in the returned results. `arc1_profile_v1` is the default profile method; `arc1_profile_v2`, `arc1_profile_v3` and `arc1_profile_v4` are selected only by an explicit `method` argument to `arc1_profile_repeatability`. Do not report the Arc1 methods as reliable, calibrated, production-ready, generally supported FA syntax, or part of the default path. No capability has been promoted and `public_covered_count` remains seven.
