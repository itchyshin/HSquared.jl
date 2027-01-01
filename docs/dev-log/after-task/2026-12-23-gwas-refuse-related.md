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

## Saved R answers
`gwas_cases.json` and `data_print.json` were written again from R commit `9d756d48`. Apart from the genome-wide cases meant to change, every saved result and refusal is the same. Five saved Julia stack traces differ only in folder names, line numbers and compiler-made function names. `data_print.json` also gains the plain `single` table of the repeatability fit, which was already in `gwas_cases.json`. No file in `fit/`, `design/` or `route/` holds the changed text, so none was rewritten.

After the review both files were written a second time, from R commit `c244889e`. Only three things changed: the text printed after a plain `single` scan, `validation_reference` in the genome-wide results, and the commit names in the headers.

## Review
A separate reviewer found no wrong refusal or pair in 6,000 random pedigrees, and raised four points. All were reproduced.
- With unrelated animals and one record each, the default REML fit cannot separate the two variances, so `gwas()` refuses it as not converged. The help now says so and shows how to supply the variances. A test pins both.
- The nominal columns beside `genome_wide_p` use the fit's residual variance alone (see Known limitations). The help now says not to read significance from them. The numbers are not changed.
- The text printed after a plain `method = "single"` scan recommended `genome_wide = TRUE` without the limit. It now names it, with R's text.
- `validation_reference` in the calibration metadata now names unrelated animals with one record each, as R's does.

The tests for the last two failed before the fix (2 checks). The tests for the first two describe behaviour that did not change, so they passed before it.

## Public claims
None added. One claim is narrowed.

## Known limitations
- Relatives missing from the pedigree are not detected. There is still no genome-wide calibration for related animals or repeated records.
- The message points to `method = "mixed"`. That method refuses a fit with a `permanent` or other extra variance, which is the usual model for repeated records, so such a user needs an animal-only fit first. The mixed scan was not run in the simulation on repeated records or at estimated variances.
- Open for the owner: whether `genome_wide = true` should accept a fit that stopped as `unidentified_ridge`. `genome_wide_p` does not depend on the residual variance, but the default fit of the only allowed kind of data is refused today unless the variances are supplied.
- Open for the owner: whether the nominal columns of a `genome_wide = true` scan should use each marker regression's own residual variance, as plain `method = "single"` does. In 1,000 datasets with no effect (300 unrelated animals, 20 markers, variance split 0.5/0.5 in the fit), 0.480 had a `bonferroni_p` of 0.05 or less, against 0.052 for the plain scan and 0.047 for `genome_wide_p`. This defect is older than this change.

## Next actions
Merge this half first, then the R half. The full suite has passed (see the check log).
