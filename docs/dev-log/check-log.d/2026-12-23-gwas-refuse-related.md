# 2026-12-23: `gwas(genome_wide = true)` refuses related animals and repeated records

## Goal

Stop the genome-wide permutation test running where it reports too many false positives, with the same rule and message as R.

## Commands and results

Targeted test files only, Julia 1.10.12, Linux (Totoro). Afterwards the full suite ran at `1ae656ed2` on Linux: 22,252 pass on Julia 1.10.10 and 22,256 on 1.12.5, 0 failures, 6 old broken tests. The docs build and `tools/preamble_cap.sh` passed on macOS.

| Check | Command | Result |
| :--- | :--- | :--- |
| New tests on the old code | `test/test_hs_gwas.jl` | the refusal, message and printed-text tests failed; the allowed cases passed |
| `test_hs_gwas.jl` on the new code | the same | 1126 pass, with the regenerated R answers |
| `test_hs_data_print.jl` | the same way | 822 pass, with the regenerated R answers |
| `test_r_oracle_files.jl`, `test_issue_438_marker_scan_sigma_e2.jl`, `test_genomic_summary_contracts.jl`, `test_status_row_types.jl` | the same way | all pass |
| The check in R and in Julia on 1,500 random small pedigrees | R's messages against Julia's | 0 differ (866 allowed, 90 refused for repeated records, 544 for relatives) |
| `test_hs_end_to_end.jl`, `test_api_docstrings.jl`, `test_genomic_doc_bindings.jl` | the same way | all pass |
| After the review: `test_hs_gwas.jl` with the new tests on the code before the repair | the same way | 1130 pass, 2 fail |
| `test_hs_gwas.jl`, `test_hs_data_print.jl`, `test_hs_end_to_end.jl` after the repair, with the R answers from `c244889e` | the same way | 1132, 822 and 111 pass |
| `test_r_oracle_files.jl`, `test_api_docstrings.jl`, `test_genomic_doc_bindings.jl`, `test_issue_418_changelog_claims.jl` after the repair | the same way | all pass |
| After the second review (the R commit named in the API parity page, and line wrapping in the `gwas` help and changelog): `test_hs_gwas.jl`, `test_api_docstrings.jl`, `test_issue_418_changelog_claims.jl`, `test_r_oracle_files.jl`, `test_issue_417_api_reference_docs.jl`, `test_hs_ledger_rows.jl` | the same way | 1132, 8, 8, 75, 6 and 1523 pass |
| Time of the check, 100,000 to 150,000 animals | `@elapsed` on the check alone | 0.2 s or less on five pedigree shapes |

`tools/r_oracle/gwas_cases.R` and then `tools/r_oracle/data_print.R` were run against R commit `9d756d48`. Compared with the files on `main`, 64 of the 77 old `gwas` cases are identical, 8 genome-wide cases changed as intended, and 5 differ only in the folder names, line numbers and compiler-made names of a Julia stack trace. All calibration, p-value adjustment, plot and table cases are identical. Seven cases are new.

After the review both generators were run again against R commit `c244889e`. Only the text printed after a plain `single` scan, `validation_reference`, and the commit names in the headers changed; every number and refusal is the same.

The review's simulation of the nominal columns (1,000 datasets, 300 unrelated animals, 20 markers with no effect, 99 permutations, fit variances 0.5 and 0.5) was run again: 0.480 of datasets had a `bonferroni_p` of 0.05 or less beside `genome_wide_p`, 0.052 for plain `single`, 0.047 for `genome_wide_p`. In 10 of 10 founders-only datasets the default fit was refused as not converged.

## What was wrong

The permutation test treats records as interchangeable. In a simulation of 1,000 datasets per case (300 records, 300 markers with no effect, 199 permutations, nominal level 0.05) the share of datasets with a false positive was 0.044 for unrelated animals, 0.509 for full sibs at heritability 0.6, 0.127 for paternal half sibs at heritability 0.6, and 0.955 for unrelated animals with 3 records each at an animal variance share of 0.6.

## Claim boundary

This is a behaviour change: calls that used to run now stop. The status row keeps its status and gets a narrower scope. The covered count stays 7. Nothing is claimed about the calibration, accuracy or speed of the scans that remain.
