# 2026-12-23: `gwas()` refuses a fit with an ignored variance

## Goal

Stop `gwas()` scanning a fit whose extra variance it would ignore, with the same message as R.

## Commands and results

Code tested: merge commit `9016a2e6e` (this branch with main `164b92a25`). Later commits add only records and documentation.

| Check | Command | Result |
| :--- | :--- | :--- |
| Full suite, Julia 1.10.12, Linux (Totoro) | `julia +1.10.12 --project=. -e 'using Pkg; Pkg.test()'` | 22,060 pass, 0 fail, 6 broken |
| Full suite, Julia 1.13.4, Linux (Totoro) | `julia +1.13.4 --project=. -e 'using Pkg; Pkg.test()'` | 22,064 pass, 0 fail, 6 broken |
| R's `test-gwas.R`, live with this engine (Mac) | `testthat::test_file()` with `HSQUARED_JULIA_PROJECT` set | 151 expectations, 0 failed, 0 errors, 0 skipped |

The 55 files of saved R answers that hold result or scan output were written again from hsquared `cb3168f0`, because the messages changed. The later R commits change help text only.

## What was wrong

`gwas()` read only the `animal` and `residual` variances. On one simulated repeatability fit (60 animals, 180 records) the standard errors were about one third of those from the animal-only fit, and a marker with no effect scored p = 5e-8.

## Claim boundary

This is a refusal and a clearer message. No estimate changes, no status row or covered count changes, and nothing is claimed about the calibration of the scans that remain.
