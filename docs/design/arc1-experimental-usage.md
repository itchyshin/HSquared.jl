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

### Covariates, recoding and refusals in the profile methods

A fixed-effect column that is constant within each animal (sex, cohort, birth year) is recognised as such whatever numbers code it. Such a column does not change which route the residual-variance profile takes. A column that differs between the two records of an animal still uses the general route.

The columns of `X` may be recoded without changing the estimates or the limits. An uncentred polynomial, such as year and year squared, does not need centring by the user. A recoding changes the reported log-likelihood only by the usual restricted-likelihood constant: for `X` replaced by `X * T` it is minus the log of the absolute determinant of `T`. `X` must still have full column rank.

For the three variance targets (additive, permanent environment, residual), a failed optimizer start causes a refusal (`nuisance_unresolved`) only when it found a likelihood more than 1e-8 above the best certified optimum. A failed start that stays at or below the best certified value does not cause a refusal on its own. This holds for `arc1_profile_v1`, `arc1_profile_v2` and `arc1_profile_v3`. The other searches keep the stricter tie rule: the heritability and repeatability targets, and the one-dimensional searches along a zero boundary that the variance targets use, still refuse when an unresolved search comes within 1e-8 below the best value. `arc1_profile_v4` also keeps its own stricter rule for the residual-variance target when every covariate is constant within animal: there a failed start that ties the best certified value is still refused.

A variance profile point is also refused when the best certified optimum has a nuisance component at exactly zero and the likelihood still rises as that component is released (the scaled derivative is beyond 5e-6 in the rising direction, or cannot be computed). The diagnostic field `winner_zero_face_not_stationary` of the nuisance status is then `true`. After the best certified optimum is chosen, each nuisance component in turn is also raised to ten fixed values between 1e-8 and 10 times the scale `s0` (only values above its own), with the other component held, and the likelihood is evaluated there. If any of these evaluations is more than 1e-8 above the best certified value, the point is refused and the diagnostic field `winner_probe_found_higher` is `true`. This catches an optimizer start that stopped just beside a zero boundary while the likelihood still rises away from it. The probe moves one component at a time on a fixed grid, so finding nothing does not show that the optimum is global. Both checks apply to all four method versions. Refusals remain possible with every method, and a refused target has no limits.

Variance estimates and limits are in the squared units of `y`; heritability and repeatability have no units. The search itself runs in the units of `y`, and a status can differ between two unit choices for the same data. This has been seen with `arc1_profile_v4`: on one intercept-only fixture with 14 animals the residual-variance interval formed for `y` and was refused (`nuisance_unresolved`) for `y * 1000`, `y / 1000` and `y * 1024`, while `arc1_profile_v1` formed the same interval at every scaling. The refusals of `arc1_profile_v4` are not only a matter of units: on the same 14 animals with an intercept and a 0/1 sex column, its residual-variance interval was refused in the original units of `y` as well, while `arc1_profile_v1` formed an interval.

## Full-reselection bootstrap intervals

`arc1_bootstrap_v1` targets the four trait heritabilities from the automatic K0/K1 selector. Every bootstrap sample reruns the complete selector. The user supplies a fixed bootstrap budget `B` and exactly `B` distinct UInt64 seeds; no seed schedule is chosen implicitly.

The current formation rule requires at least 99% usable fits, so every attempt would have to succeed at `B=3`; that arithmetic threshold does not make three replicates adequate for estimating useful endpoints or assessing coverage. Use a study budget only after runtime is measured.

The Julia entry point is `arc1_bootstrap(selection, Y, X, Z, pedigree; selector=:arc1_v1, B, seeds, ids=pedigree.ids, traits)`. Supply one explicit seed per requested bootstrap attempt. Failed inner fits remain part of the retained attempts and are not silently replaced. Refused targets remain as rows with missing bounds. Bootstrap intervals use fixed nominal 95% percentile bounds; coverage remains unvalidated.

## Interpretation boundary

These routes are experimental and opt-in. The tests in this tree run them on small synthetic fixtures. Intervals formed on those fixtures, and refusals returned on them, show that the code runs. They do not estimate selection reliability or coverage. Earlier development runs, recorded in HSquared.jl#498 and issue #474 and made on earlier source versions, included failures: 25 of 30 selector attempts were usable in one N=80 no-signal cell; 6 of 16 bootstrap intervals formed at B=19, with 21 of 304 inner selections failing; and 28 of 30 profile targets formed in a six-case check. One N=320 `arc1_profile_v4` attempt reached its 30-minute limit. These counts are not rates for the current source, but expect refusals and failures. Profile refusals, bootstrap failures and disconnected profile segments stay visible in the returned results. `arc1_profile_v1` is the default profile method; `arc1_profile_v2`, `arc1_profile_v3` and `arc1_profile_v4` are selected only by an explicit `method` argument to `arc1_profile_repeatability`. Do not report the Arc1 methods as reliable, calibrated, production-ready, generally supported FA syntax, or part of the default path. No capability has been promoted and `public_covered_count` remains seven.
