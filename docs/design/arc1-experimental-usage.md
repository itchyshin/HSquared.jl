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

Without `optimizer_policy`, the existing selector behavior applies. In a check of 6 small simulated datasets (a one-off check, not a study; its script and data are not in this tree), the call without `optimizer_policy` returned `:unavailable` every time, while `arc1_v1` and `arc1_v2` returned a selection. The `arc1_v1` policy uses a frozen 2,000-iteration budget per start, retains attempted and unfinished starts, and reports optimizer diagnostics. Supplying a different iteration count is refused. A completed eligible fit or a selected rank is not evidence that selection will be reliable across datasets.

Automatic selection remains distinct from a fixed-rank call. It does not open `cov = fa()` formula syntax, other ranks, or default activation. The earlier [automatic-rank note](auto-fa-rank-experimental-usage.md) documents a separate bounded selector route.

Measured cost (one Mac, one run each, not a benchmark): one `select_fa_rank` call at N=160 took 6 to 18 s and allocated about 10 GiB in total over the call. Cost varies with the data and the policy.

## Repeatability profile intervals

`arc1_profile_v1` profiles five quantities: additive variance (`Va`), permanent-environment variance (`Vpe`), residual variance (`Ve`), heritability (`h2`), and repeatability (`t`). The model is univariate Gaussian, with a pedigree animal effect and a permanent-environment effect. Each observed animal must have exactly two records. The profile route cannot apply the legacy dense-cell cap. The likelihood-ratio cutoff is fixed at 3.841458820694124, the candidate nominal 95% cutoff; coverage remains unvalidated.

The Julia engine entry points are `arc1_profile_repeatability(y, X, Z, pedigree; ids=pedigree.ids)` and `arc1_confint(profile_result)`. Supply a validated `Pedigree`, a finite full-column-rank fixed-effect matrix `X` with fewer columns than response rows, an incidence matrix `Z`, and two responses per observed animal. The interface does not impose an intercept-only design. Measured cost (one Mac, one run, not a benchmark): one `arc1_profile_repeatability` call at N=80 took about 70 s and allocated about 70 GiB in total over the call. That total is not held at once: in a separate N=80 run the whole Julia process peaked at about 1.1 GiB. Cost varies with the data; expect longer run times on larger data. The result may retain separate rows for disconnected confidence-set segments. A refused or unresolved target has no interval bounds; formation on a single dataset does not establish repeated-sampling coverage.

## Full-reselection bootstrap intervals

`arc1_bootstrap_v1` targets the four trait heritabilities from the automatic K0/K1 selector. Every bootstrap sample reruns the complete selector. The user supplies a fixed bootstrap budget `B` and exactly `B` distinct UInt64 seeds; no seed schedule is chosen implicitly. 

The current formation rule requires at least 99% usable fits, so every attempt would have to succeed at `B=3`; that arithmetic threshold does not make three replicates adequate for estimating useful endpoints or assessing coverage. Use a study budget only after runtime is measured.

The Julia entry point is `arc1_bootstrap(selection, Y, X, Z, pedigree; selector=:arc1_v1, B, seeds, ids=pedigree.ids, traits)`. Supply one explicit seed per requested bootstrap attempt. Failed inner fits remain part of the retained attempts and are not silently replaced. Refused targets remain as rows with missing bounds. Bootstrap intervals use fixed nominal 95% percentile bounds; coverage remains unvalidated.

## Interpretation boundary

These routes are experimental and opt-in. The tests in this tree run them on small synthetic fixtures. Intervals formed on those fixtures, and refusals returned on them, show that the code runs. They do not estimate selection reliability or coverage. Profile refusals, bootstrap failures and disconnected profile segments stay visible in the returned results. `arc1_profile_v1` is the default profile method; `arc1_profile_v2`, `arc1_profile_v3` and `arc1_profile_v4` are selected only by an explicit `method` argument to `arc1_profile_repeatability`. Do not report the Arc1 methods as reliable, calibrated, production-ready, generally supported FA syntax, or part of the default path. No capability has been promoted and `public_covered_count` remains seven.
