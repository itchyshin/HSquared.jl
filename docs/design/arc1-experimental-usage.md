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

## Repeatability profile intervals

`arc1_profile_v1` profiles five quantities: additive variance (`Va`), permanent-environment variance (`Vpe`), residual variance (`Ve`), heritability (`h2`), and repeatability (`t`). The model is univariate Gaussian, with a pedigree animal effect and a permanent-environment effect. Each observed animal must have exactly two records. The profile route cannot apply the legacy dense-cell cap. The likelihood-ratio cutoff is fixed at 3.841458820694124, the candidate nominal 95% cutoff; coverage remains unvalidated.

The Julia engine entry points are `arc1_profile_repeatability(y, X, Z, pedigree; ids=pedigree.ids)` and `arc1_confint(profile_result)`. Supply a validated `Pedigree`, a finite full-column-rank fixed-effect matrix `X` with fewer columns than response rows, an incidence matrix `Z`, and two responses per observed animal. The interface does not impose an intercept-only design. Measured cost (one Mac, one run, not a benchmark): one `arc1_profile_repeatability` call at N=80 took about 70 s and allocated about 70 GiB in total over the call. That total is not held at once: in a separate N=80 run the whole Julia process peaked at about 1.1 GiB. The scripts and logs are not in this tree. Cost varies with the data; expect longer run times on larger data. The result may retain separate rows for disconnected confidence-set segments. A refused or unresolved target has no interval bounds; formation on a single dataset does not establish repeated-sampling coverage.

### When the profile result gives no number

Read `point_fit_status` before any number in a profile result.

- `ok`: the point fit passed its checks and all three variance components can be told apart. `point_fit` and `point_estimates` are filled.
- `point_fit_unconverged`: no start passed its checks. `point_fit` and `point_estimates` are `nothing`, and every `estimate` in `arc1_confint` is `missing`. The best point the optimizer reached is kept as `point_fit_candidate` for diagnosis. It is not an estimate. The same status is given, with all five rows refused, if the fitted point cannot be evaluated again when the result is assembled; `point_fit_materialization_status` and `point_fit_materialization_reason` then say why. Exactly duplicated records for every animal give this status.
- `va_vpe_not_identified`: the design cannot separate additive from permanent-environment variance, so any split fits equally well. This happens with unrelated animals, and with a single full-sib family when the model has an intercept. `Va`, `Vpe` and `h2` have `missing` estimates and no interval, with this status in their rows. `Ve` is still estimated, and its interval is attempted; that interval can still be refused for its own reasons (seen with `arc1_profile_v2` and `arc1_profile_v4`, which returned `nuisance_unresolved` for `Ve` on both example designs, while `arc1_profile_v1` formed it). `t` is reported only when `Va + Vpe` is itself determined (unrelated animals, yes; one full-sib family, no). `identifiability.identified` lists which of the five quantities are reported, and `point_fit` is `nothing`.
- `residual_not_identified`: the design leaves no information that separates the residual variance (for example a fixed effect for every within-animal difference). Nothing is fitted and no estimate is given, even for a quantity that could in principle be determined.

The check is exact up to rounding: it flags components that cannot be separated at all. It does not flag a design in which they are only weakly separated; that shows as wide intervals.

`arc1_confint` stops with an error if a target's interval was computed against a different point fit than the one the result reports, or if a finite estimate lies outside its own reported confidence set. Results built by hand without the per-target `point_identity` field skip the first of these two checks. It also stops if a result whose `point_fit_status` is a failure carries a formed interval.

Limits for a variance (`Va`, `Vpe`, `Ve`) are now located to a relative width of 1e-6 of the limit itself, and a limit is accepted only if the likelihood-ratio statistic there is within 1e-4 of the cutoff. A limit that cannot meet this is refused as `root_unresolved`. Limits for `h2` and `t` keep the absolute width 1e-6.

## Full-reselection bootstrap intervals

`arc1_bootstrap_v1` targets the four trait heritabilities from the automatic K0/K1 selector. Every bootstrap sample reruns the complete selector. The user supplies a fixed bootstrap budget `B` and exactly `B` distinct UInt64 seeds; no seed schedule is chosen implicitly.

No interval is formed when `B` is below 41. The status is then `:insufficient_bootstrap_count` and the bounds are missing. The refits still run and are kept, so check `B` before a long run. The number 41 is arithmetic: with fewer draws, the 2.5% and 97.5% points are interpolated from the most extreme draw. It does not make 41 draws adequate for estimating useful endpoints or assessing coverage. Use a study budget only after runtime is measured.

At `B=41` or more, at least 99% of the requested refits must be usable. Otherwise the status is `:insufficient_usable_bootstrap` and the bounds are missing. Below `B=100` this means that every refit must succeed.

The bounds are computed from the successful refits only. A failed refit counts against the 99% rule but does not enter the bounds, so an interval with failed refits describes the cases in which the selector succeeded. Each interval row reports `usable_bootstrap_count` and `requested_bootstrap_count`.

The lower bound can never be 0. Every fit holds each genetic variance at or above a fixed floor of 0.0001, in the squared units of the supplied responses, so every refit gives a heritability above 0. Do not read a lower bound above 0 as evidence of genetic variance, and do not use the interval as a test of zero heritability. Each interval row has a field `lower_at_uniqueness_floor`. It is `true` when the lower bound comes only from refits whose genetic variance for that trait is within 1% of the floor, `false` when it does not, and missing when no interval is formed or the fitted covariances were not stored. A value of `false` does not turn the interval into a test of zero heritability: the bound may still be interpolated between a refit at the floor and one above it.

The Julia entry point is `arc1_bootstrap(selection, Y, X, Z, pedigree; selector=:arc1_v1, B, seeds, ids=pedigree.ids, traits)`. Supply one explicit seed per requested bootstrap attempt. Failed inner fits stay in the list of attempts and are not silently replaced. Refused targets remain as rows with missing bounds. Bootstrap intervals use fixed nominal 95% percentile bounds; coverage remains unvalidated.

## Interpretation boundary

These routes are experimental and opt-in. The tests in this tree run them on small synthetic fixtures. Intervals formed on those fixtures, and refusals returned on them, show that the code runs. They do not estimate selection reliability or coverage. Earlier development runs, recorded in HSquared.jl#498 and issue #474 and made on earlier source versions, included failures: 25 of 30 selector attempts were usable in one N=80 no-signal cell; 6 of 16 bootstrap intervals formed at B=19, with 21 of 304 inner selections failing; and 28 of 30 profile targets formed in a six-case check. One N=320 `arc1_profile_v4` attempt reached its 30-minute limit. These counts are not rates for the current source, but expect refusals and failures. Profile refusals, bootstrap failures and disconnected profile segments stay visible in the returned results. `arc1_profile_v1` is the default profile method; `arc1_profile_v2`, `arc1_profile_v3` and `arc1_profile_v4` are selected only by an explicit `method` argument to `arc1_profile_repeatability`. Do not report the Arc1 methods as reliable, calibrated, production-ready, generally supported FA syntax, or part of the default path. No capability has been promoted and `public_covered_count` remains seven.
