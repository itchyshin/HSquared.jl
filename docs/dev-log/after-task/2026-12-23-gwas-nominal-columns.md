# After-task: `gwas(genome_wide = true)` reports the plain single scan's nominal columns

## Goal
Correct the ordinary p-values beside `genome_wide_p`. They were far too small. The owner approved the change. R has the same change on a branch of the same name.

## Change
- Behaviour change: `se`, `z`, `chisq`, `lod`, `p_value`, `bonferroni_p` and `bh_qvalue` of a `genome_wide = true` scan now equal those of plain `method = "single"` on the same data. They used the fit's residual variance alone, which leaves out the animal variance. They now use each marker regression's own residual variance.
- `genome_wide_p` does not change in any digit for the same seed. `genome_wide_marker_scan()` itself is unchanged, and so is its parity fixture.
- `calibration.threshold` moves to the scale of the `lod` column. The engine's threshold t is a chi-square at the residual variance s2, so t * s2 is the sum of squares a marker must explain. For an intercept-only model the threshold for the new column is t * s2 * (n - 2) / (SST - t * s2), divided by 2 log(10). This rises with t, so the markers keep their order.
- The `gwas` help, the changelog and the validation-debt row now describe this. The printed text already said that the nominal columns are not genome-wide calibrated, which is still true, so it did not change.

## Edge cases
- Ties: the two calculations can round differently, so a marker exactly at the threshold could change sides. The threshold is moved by the last digit when needed. Where rounding in the engine had split equally associated markers across its threshold, all of them now reach the reported one. The full suite on Julia 1.12 found a case that the first version missed, next to an exact fit; it is fixed, with a test.
- Exact fit: when only a marker that fits the phenotype exactly could reach the threshold, it has no finite value on the new scale. The largest number the computer can hold stands for it.
- A new refusal: two records, or a marker regression with no residual variance at all, stop with the text of the plain scan, because the nominal columns do not exist there. Such a call used to run.
- A constant phenotype and a constant marker are refused with the same text as before. Three records is the smallest number that runs.

## Checks
See `docs/dev-log/check-log.d/2026-12-23-gwas-nominal-columns.md`.

## Tests of the tests
The new tests failed on the old code (482 failed checks, most of them in one loop over random datasets). The checks that `genome_wide_p` equals the engine's passed there. One existing testset said that the residual variance moves the nominal columns; it was replaced by one that says they equal the plain scan's.

## Saved R answers
`gwas_cases.json` and `data_print.json` were written again from R commit `03b7c546`. Of 84 `gwas` cases, 71 are identical, the 6 genome-wide cases with a result changed in the seven columns and the threshold, and 7 differ only in a saved Julia stack trace. `genome_wide_p`, `effect` and the caveat text are the same in all. In `data_print.json` only the printed tables of those 6 scans changed.

## Public claims
None added. The status word and the covered count do not change.

## Known limitations
- The nominal columns are still not genome-wide calibrated.
- `calibration.threshold` is the 95% point of the permutation maxima and is for display. `genome_wide_p` is the decision rule, and the two can disagree close to the limit, as before.

Open for the owner, as before: whether `genome_wide = true` should accept a fit that stopped as `unidentified_ridge`. No reported number depends on how the two variances are split any more, so the case for it is stronger.

## Next actions
Merge after the relatives refusal that this branch is stacked on, this half first, then the R half.
