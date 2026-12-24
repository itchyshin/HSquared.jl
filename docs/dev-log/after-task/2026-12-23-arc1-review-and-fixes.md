# After-task: Arc 1 numerical review and fixes

Later on 2026-12-23 the profile methods v2 to v4 and the call without a policy were removed; see `docs/dev-log/after-task/2026-12-23-arc1-one-profile-method.md`. What this record says about them describes the earlier code.

## Goal
Check the numerics of the Arc 1 engine in draft HSquared.jl#519 and fix what was confirmed. The owner asked for both on 2026-12-23. Merging #519 is a separate decision.

## What the review found
Seven reviews by separate AI agents, each on one part of the source, gave 41 findings: 5 blocking, 21 important and 15 minor. Some defects were reported by more than one reviewer. The ones that could mislead a user were:

- Wrong fits passed as converged. A start could stop with a genetic variance stuck on its floor, or with a singular residual covariance, while the likelihood still rose. `arc1_v2` could then choose the wrong number of factors. With a singular residual covariance the answer also changed with the order of the traits.
- Heritability of 1 from small units. The variance floor is 0.0001 in the units of the data. A trait recorded in very small units got a heritability near 1 with status `selected`.
- Better fits dropped, warnings never set. `arc1_v1` could drop a better fit because of rounding. `boundary_sensitive` and `start_sensitive` always read `false`.
- Estimates from failed fits. A failed repeatability fit still returned heritability 0 and repeatability 0.
- Estimates the data cannot give. With unrelated animals, or one full-sib family with an intercept, the split between additive and permanent-environment variance is arbitrary. It was reported as a normal estimate.
- Intervals lost for no good reason. A failed start that only tied with the best value removed a whole variance interval. Some covariates and some units of `y` did the same.
- Bootstrap intervals from too few draws. `B = 1` gave a zero-width interval marked as formed. The notes did not say that the lower bound can never be 0, or that failed refits are left out of the bounds.

## What changed in behaviour
Factor selection, `arc1_v1` and `arc1_v2`:

- A constant trait, or a trait with variance below 0.1 in its recorded units, is refused before fitting.
- A start that stops on a boundary while the likelihood still rises is rejected. If a genetic variance is on its floor or the residual covariance is singular, it is first restarted once.
- Selection is unavailable when an attempt that was not accepted is more than 5e-7 log-likelihood units better than the chosen fit.
- Both warning flags are now computed. The optimizer works in scaled coordinates. `max_dense_cells` applies with a policy, and `ledger_sink` without a policy is an error.

Repeatability profiles:

- A failed fit gives no estimates. Two new statuses, `va_vpe_not_identified` and `residual_not_identified`, withhold what the design cannot determine.
- A failed start removes a variance point only if it found a higher likelihood (`arc1_profile_v1` to `arc1_profile_v3`). Two new checks guard this rule: one on the slope at a zero variance, and one that tries fixed values away from the chosen optimum.
- A heritability or repeatability point is refused when a higher likelihood was found at the same value (`higher_evaluation_found`).
- `arc1_profile_v2` and `arc1_profile_v3` now form residual-variance intervals. Before, they were usually refused.
- Limits of a variance are located to a relative width of 1e-6 and checked against the cutoff. `arc1_confint` stops when an interval belongs to another fit or to a failed fit.
- The search with zero residual variance is skipped, because the likelihood does not exist there. On 6,936 compared records the status and likelihood were identical to the bit.

Bootstrap:

- `B` below 41 gives `insufficient_bootstrap_count` and no bounds. Rows now report the usable and requested counts and whether the lower bound sits on the floor.

## Tests of the tests
Each new test file was run on code without the fix. Counts are individual checks.

| File | Without the fix | With the fix |
| :--- | :--- | :--- |
| `test/arc1_fixes_fa.jl`, second-round code | 140 pass, 41 fail, 12 error | 227 pass |
| `test/arc1_fixes_prof.jl`, last-round code | 140 pass, 2 fail, 4 error | 153 pass |
| `test/arc1_fixes_iface.jl` | 25 pass, 20 fail, 4 error | 119 pass (130 with the long option) |
| `test/arc1_fixes_boot.jl` | 23 pass, 26 fail | passes |
| `test/arc1_fixes_ratio.jl`, search guard | 546 pass, 48 fail, 150 error | 744 pass |
| `test/arc1_fixes_ratio.jl`, skipped search | 14 pass, 2 fail | 16 pass |

- For the first two files the row shows the last round only. The tests of earlier rounds failed on the original code. Examples: the selected rank was 1 where 0 is right, and a K0 fit was 2.27 log-likelihood units below the best start.
- Many of the errors only mean that a function or field did not exist yet. The search guard could not be tested on the original code at all, because the test needs a hook that was added later. A separate script showed the defect there: 971 of 1,872 forced cases were wrong.
- These groups are regression checks only. They do not show a defect in the old code:
  - `arc1_fixes_ratio.jl`: the natural points (without the fix they fail only because a new field is missing) and the check that the four method versions share one ratio search.
  - `arc1_fixes_prof.jl`: the recoded two-level factor, and the check that the stored design determinant is still checked in full. The second covers a change to a comment; on the original code it fails only because a new field is missing.
  - `arc1_fixes_iface.jl`: the swapped-point check.
- Three existing test files changed: `arc1_bootstrap.jl`, `arc1_optimizer_contracts.jl` and `arc1_fa_v2_contracts.jl`. Each had checks that required the old behaviour, or data that is now refused. Each change is explained in a comment. No tolerance was loosened.

## Review
Every fix was checked by separate AI agents that did not write it. These were not human reviews.

| Part | Rounds until the checker agreed |
| :--- | :--- |
| Factor-analytic fits and selection | 2 |
| Profile searches | 3 |
| Interface | 2 |
| Bootstrap | 1 |
| Joined code | 1 |

For the fits and the profiles, the checkers used likelihood code written apart from the package. On the joined code, 290 whole heritability and repeatability intervals on small simulated data agreed with the checker's own limits to 5e-6. The checks found further defects in the first fixes, such as a constant trait that was still selected with heritability 1. Those were fixed as well.

The last review raised three minor points. This change answers them in the text: the outdated sentences about K1 selection tests, both counts for the forced search cases, and the refusal caused by one far point.

## Checks
See `docs/dev-log/check-log.d/2026-12-23-arc1-review-and-fixes.md`.

## Public claims
None added. Arc 1 stays experimental and opt-in. No status word changed and the public covered count stays 7. The new changelog entry says that the reliability of selection and the coverage of the intervals are unknown.

## Known limitations
- All evidence comes from small simulated or constructed data: 6 to 46 animals for the profiles and up to 80 for selection. It says nothing about coverage, reliability or refusal rates in real data.
- The profile tests in `arc1_fixes_prof.jl` draw their data from fixed random seeds, and some of their test points were chosen on Julia 1.10.10 on Linux. On another Julia version or machine they may use other data and may not reach the same failing cases. One such point failed on Julia 1.12 and is now found by bisection on each version; other fixed points remain.
- Whether a start converges can depend on the processor, through rounding. One case failed on GitHub and is repaired in `docs/dev-log/check-log.d/2026-12-23-arc1-restart-near-convergence.md`. A start that stops short away from a boundary is still refused.
- The variance floor is still fixed in recorded units, so results depend slightly on units.
- `arc1_v2` has one K0 start. In one of 12 datasets it gave an answer in one trait order and none in the other.
- Two traits that nearly add up to a third are refused a little more often than before.
- A constant such as 0.1 or 1/3 is refused, but with a message about small units. The usage note warns about this.
- One far point can withhold a whole interval. `arc1_profile_v4` still refuses some residual-variance intervals that `arc1_profile_v1` forms, and its status can change with the units of `y`.
- In a variance profile, when the best value of another variance is at or very near zero, the reported log-likelihood can be too low by up to 3.2e-8 and still be `ok`. This is above the 1e-8 comparison tolerance, and the new checks do not catch it. The original code did the same. The figure is the largest observed, not a proved maximum.
- No check proves that an optimum is global. In forced searches of the heritability and repeatability profile, 14 of 1,872 cases (strip at one end) and 183 of 1,920 (strip placed at random) were still wrong and reported as `ok`. No unforced search was.
- By reading only: after a boundary restart, a better point left behind would not be reported under `arc1_v1`. A search of 50 restarts found no case.
- Without `optimizer_policy`, `select_fa_rank` has none of the new checks and returned no answer on 6 of 6 small datasets.

## Next actions
- Bring in current main, then run the full suite and the docs build on the final code.
- The owner decides on the open method choices and on merging. They are listed in the text of #519.
- The R package does not have these routes on main. If it gets them, it needs the new statuses, missing estimates and the new `arc1_confint` errors.
