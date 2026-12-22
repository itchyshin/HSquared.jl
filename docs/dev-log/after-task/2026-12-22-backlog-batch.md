# After-task: Julia backlog batch (#506 to #512)

## Goal
Land seven reviewed draft PRs in one checked batch, so CI runs once.

## Change
- #509 shares factorizations in the dense two-effect fit; results are identical.
- #510 makes the #421 timing test robust to a slow runner.
- #506 lets `fit_ai_reml` report `converged` at an interior optimum by a Newton-decrement test. Added here: a run stopped after one iteration still reports not converged.
- #507 lets the Nelder-Mead fitters report `converged` at a variance boundary. Changed here: see below.
- #508 adds a regression test for #426. Changed here: see below.
- #511 fixes `NaN` observation-scale h2 at extreme means.
- #512 symmetrizes the input of `genetic_correlation`.

## What changed relative to the original PRs
- **#507.** Its test pinned a log-likelihood of -3.9153, which failed on every CI machine. In 256-bit arithmetic the boundary value is -3.9242286. The pinned value was rounding error in the sparse objective, which divides by a residual variance near 1e-14. The convergence rule compared objectives at that same point with a tolerance of 1e-10. It now compares them at a 1e-6 variance share, where the objective is accurate, and requires a larger boundary variance to be worse.
- **#508.** Its data came from `randn`, and the C estimate differed between Julia versions. The data now come from a fixed generator, and C is on the boundary by a wide margin.

## Checks
See the check-log entry of the same date.

## Tests of the tests
The #508 test was run on the engine at the parent of `37ca95faa`, before the #426 repair (with `verbose = false` removed, which that version does not accept): 5 of 13 assertions fail, with status `boundary_score_unresolved` and a log-likelihood spread of about 17,000. The #507 test includes an objective that prefers a larger variance and must not be certified.

## Review
Each PR was triaged and re-checked by a second reviewer. A separate numerical review (Gauss lens, run as an agent) approved the changes made here.

## Public claims
No status row, covered count, default or public claim changes.

## Known limitations
- The boundary rule certifies a local boundary optimum only.
- Log-likelihood reported by `fit_sparse_reml` at a collapsed residual variance can be wrong by about 1e-2.
- Existing problem, not fixed here: from a start of (1e-94, 1), `fit_sparse_reml` reports `converged = true` at an objective 0.35 worse than the optimum, because the path where Optim itself reports convergence skips the boundary check.

## Next actions
Fix the last limitation in its own PR. #498 (Arc 1) stays on hold.
