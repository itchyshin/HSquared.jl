# 2026-12-23: `gwas(genome_wide = true)` reports the plain single scan's nominal columns

## Goal

Make the nominal columns beside `genome_wide_p` equal those of plain `method = "single"`, with the same numbers as R, and keep the calibration threshold on the scale of the `lod` column.

## Commands and results

Targeted test files only, Julia 1.10.12, Linux (Totoro). The full suite and the docs build were not run.

| Check | Command | Result |
| :--- | :--- | :--- |
| New tests on the old code | `test/test_hs_gwas.jl` | 1643 pass, 482 fail, all in the new testsets |
| `test_hs_gwas.jl` on the new code, with the regenerated R answers | the same | 2134 pass |
| `test_hs_data_print.jl`, `test_hs_end_to_end.jl`, `test_r_oracle_files.jl`, `test_parity_spec.jl` | the same way | 822, 111, 75 and 888 pass |
| `test_issue_438_marker_scan_sigma_e2.jl`, `test_genomic_summary_contracts.jl`, `test_status_row_types.jl`, `test_hs_ledger_rows.jl` | the same way | 24, 76, 773 and 1523 pass |
| `test_api_docstrings.jl`, `test_genomic_doc_bindings.jl`, `test_issue_418_changelog_claims.jl`, `test_issue_417_api_reference_docs.jl` | the same way | 8, 18, 8 and 6 pass |
| The threshold in R and in Julia on 2,997 random inputs, with ties and exact fits | `_gwas_lod_threshold` against R's `hs_gwas_lod_threshold()` | largest relative difference 3e-12; the same markers at or above it in all |

`tools/r_oracle/gwas_cases.R` and then `tools/r_oracle/data_print.R` were run against R commit `03b7c546`. The after-task report lists what changed.

## What was wrong

The nominal columns used the fit's residual variance alone and left out the animal variance. A simulation through the public `gwas()` used 1,000 datasets with no effect (300 unrelated animals, 20 markers, a variance of 1 split in the fit as 0.5 animal and 0.5 residual, 99 permutations). The "before" column is the engine scan at the fit's residual variance, which is where the old columns came from.

| Column | Share of datasets at or below 0.05 |
| :--- | :--- |
| `bonferroni_p`, genome-wide scan, before | 0.492 |
| `bonferroni_p`, genome-wide scan, after | 0.057 |
| `bonferroni_p`, plain `single` scan | 0.057 |
| `genome_wide_p` | 0.059 |

The Monte Carlo standard error near 0.05 is 0.007. In all 1,000 datasets `genome_wide_p` was the engine's, the nominal columns were the plain scan's, and the same markers were at or above the threshold before and after. These are new datasets, so the first number differs a little from the 0.480 recorded earlier.

## Claim boundary

This is a behaviour change: seven columns and the calibration threshold of `genome_wide = true` scans have new values. `genome_wide_p`, `genome_wide_marker_scan()` and all other scans keep theirs. The status row keeps its status and the covered count stays 7. Nothing new is claimed about accuracy.
