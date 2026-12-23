# After-task: `gwas(genome_wide = true)` refuses related animals and repeated records

## Goal
Stop a permutation test that reports too many false positives with related animals or repeated records. The owner approved the change. R has the same change on a branch of the same name.

## Change
- Behaviour change: calls that used to run now stop. `gwas(method = "single", genome_wide = true)` refuses a fit where an animal has more than one record, or where two animals with records share an ancestor or one is an ancestor of the other in the fit's pedigree. The message is R's and names the first such pair in record order.
- The check walks ancestor lines in the pedigree. It needs no relationship matrix and ignores the estimated animal variance. Each animal is walked once.
- The printed result (R's text), the `gwas` and `genome_wide_marker_scan` help, README, status rows, the board and the changelog now say that the calibration is for unrelated animals with one record each.
- `gwas()` without `genome_wide` is unchanged. `genome_wide_marker_scan()` itself is unchanged: it receives no pedigree.

## Checks
See `docs/dev-log/check-log.d/2026-12-23-gwas-refuse-related.md`.

## Tests of the tests
The new tests failed on the old code; the cases that must stay allowed passed there. Two existing tests used this option on related animals with repeated records. They now use 12 unrelated animals with one record each and check the same things.

## Review
None yet by a separate reviewer.

## Public claims
None added. One claim is narrowed.

## Known limitations
- Relatives missing from the pedigree are not detected. There is still no genome-wide calibration for related animals or repeated records.
- The message points to `method = "mixed"`. That method refuses a fit with a `permanent` or other extra variance, which is the usual model for repeated records, so such a user needs an animal-only fit first. The mixed scan was not run in the simulation on repeated records or at estimated variances.
- The saved R answers (`gwas_cases.json`, `data_print.json`) have to be written again; until then the tests that read them fail.

## Next actions
Regenerate `gwas_cases.json` with `tools/r_oracle/gwas_cases.R`, then `data_print.json` with `tools/r_oracle/data_print.R`, and run the full suite.
