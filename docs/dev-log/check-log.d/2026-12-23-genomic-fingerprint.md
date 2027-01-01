# 2026-12-23: a fingerprint of the genomic inputs

## Goal

Give a genomic fit from markers a fingerprint that is the same on every computer.

## Commands and results

| Check | Command | Result |
| :--- | :--- | :--- |
| Full suite, Julia 1.10.12, Linux (Totoro) | `julia +1.10.12 --project=. -e 'using Pkg; Pkg.test()'` | 22,150 pass, 0 fail, 0 error, 6 broken |
| Full suite, Julia 1.13.4, Linux (Totoro) | `julia +1.13.4 --project=. -e 'using Pkg; Pkg.test()'` | 22,154 pass, 0 fail, 0 error, 6 broken |
| Docs build (Mac) | `julia --project=docs docs/make.jl` | exit status 0 |
| New test file (Mac, Julia 1.13.4) | `test/test_genomic_construction_fingerprint.jl` | 50 of 50 pass |
| R's `test-genomic.R`, live with this engine (Mac) | `testthat::test_file()` | 228 checks, 0 failed, 0 errors, 0 skipped |

The suites ran at `cf0d9e703`. The 6 broken tests are old and unrelated.

The largest difference between two processor code paths on one Mac was 1.5e-15 for the relationship matrix and 4.1e-13 for its inverse, relative to the largest entry. That covered seven marker sets with 60 to 2,000 animals. The tolerance is 1e-10. It is a rule of thumb from the condition number, and not a proven bound.

The saved R answers were written again from hsquared `9bed51ff`. No number in them changed.

Three saved R answer files in `test/fixtures/r_oracle/route/` (direct-maternal, multivariate, and multivariate with permanent effects) had been made before the change to the covariance step in HSquared.jl#517. They were made again. Apart from commit labels and the example data of one refused case, only standard errors and intervals moved, by at most 6.3e-6 relative. The largest gap between Julia and these answers in `test_hs_route.jl` is now 0. The answers in `test/fixtures/r_oracle/fit/` must all come from one R commit, so they were left as they were; their standard errors for these models differ by about 2e-6 relative, inside the test limit. This was done after the full suites above.

## Claim boundary

No estimate changes. No user route passes markers to the boundary check, so nothing a user runs today is newly accepted. No status row or covered count changes.
