# 2026-12-23: finite-difference step for covariance standard errors

## Goal

Give a covariance near zero a usable finite-difference step, and check that nothing else changed.

## Commands and results

Code tested: merge commit `a16d67976` (this branch with main `164b92a25`). Later commits add only these records.

| Check | Command | Result |
| :--- | :--- | :--- |
| Full suite, Julia 1.10.12, Linux (Totoro) | `julia +1.10.12 --project=. -e 'using Pkg; Pkg.test()'` | 22,024 pass, 0 fail, 6 broken |
| Full suite, Julia 1.13.4, Linux (Totoro) | `julia +1.13.4 --project=. -e 'using Pkg; Pkg.test()'` | 22,028 pass, 0 fail, 6 broken |
| New test file alone (Mac) | `test/test_proposal_cov_fd_step.jl` | 40 of 40 pass |

On both Julia versions the whole suite ran inside one outer test set, so every failure would be reported. The 6 broken tests are old and unrelated.

## What was wrong

The step was relative to the covariance itself. A covariance near zero got a step near 1e-7, where rounding noise in the log-likelihood is as large as the curvature. In one two-trait test the standard error was 11% too low. In a direct-maternal test it was 1.32, against 0.629 from the exact formula.

## Claim boundary

Agreement with the exact formula is shown only for the tested cases. It does not hold when a trait's genetic variance is itself near zero relative to its residual variance: errors of 5% to 32% were seen in four simulated datasets, or the function refuses. Standard errors remain asymptotic and uncalibrated. No status row or covered count changes.
