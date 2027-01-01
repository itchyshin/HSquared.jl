# After-task: finite-difference step for covariance standard errors

## Goal
Correct standard errors that were badly wrong when a covariance is near zero. The owner approved the change on 2026-12-23.

## Change
- The step for a covariance is ten times `fd_step` times the own-trait standard deviation. For a direct-maternal fit it is ten times `fd_step` times the square root of the product of the two variances.
- It applies to `multivariate_covariance_standard_errors()` and `direct_maternal_interval()`. Variance steps are unchanged.
- `test_issue_425_fd_step_scale.jl` pinned the old covariance rule; those lines changed on purpose.

## Checks
See `docs/dev-log/check-log.d/2026-12-23-covariance-se-step.md`.

## Tests of the tests
The new tests compare with standard errors from the exact information formula, for two traits, three traits and a direct-maternal fit. Run against the old code (main `164b92a25`), 14 checks pass, 23 fail and 1 stops with an error; all three exact-formula comparisons fail.

## Review
Two reviews by separate AI agents. The first found that the stated limits were too broad; the text now gives the tested cases and the measured errors. The second returned ready for the owner.

## Public claims
None added. The changelog says that standard errors change and where they stay unreliable.

## Known limitations
- A genetic variance near zero relative to its own residual variance can still give a standard error that is 5% to 32% off, or a refusal.
- An `fd_step` above about 1e-3 makes covariance standard errors worse.
- A direct-maternal fit with a correlation very close to 1 or -1 can be reported as undefined at the larger step.

## Next actions
The R help text is updated in the R package. An exact information formula in place of finite differences would remove the remaining weakness; it is not started.
