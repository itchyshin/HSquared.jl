# 2026-12-23: `gwas(genome_wide = true)` refuses related animals and repeated records

## Goal

Stop the genome-wide permutation test running where it reports too many false positives, with the same rule and message as R.

## Commands and results

Targeted test files only, Julia 1.10.12, Linux (Totoro). The full suite was not run here.

| Check | Command | Result |
| :--- | :--- | :--- |
| New tests on the old code | `test/test_hs_gwas.jl` | the refusal, message and printed-text tests failed; the allowed cases passed |
| `test_hs_gwas.jl` on the new code | the same | 947 pass, 9 fail; the 9 compare with R answers not yet regenerated |
| `test_hs_data_print.jl` | the same way | 804 pass, 14 fail; all are saved R printed text not yet regenerated |
| `test_hs_end_to_end.jl`, `test_api_docstrings.jl`, `test_genomic_doc_bindings.jl` | the same way | all pass |
| Time of the check, 100,000 to 150,000 animals | `@elapsed` on the check alone | 0.2 s or less on five pedigree shapes |

`tools/r_oracle/gwas_cases.R` was edited and parses; it was not run. The outcomes of its new cases were checked in Julia from the saved inputs.

## What was wrong

The permutation test treats records as interchangeable. In a simulation of 1,000 datasets per case (300 records, 300 markers with no effect, 199 permutations, nominal level 0.05) the share of datasets with a false positive was 0.044 for unrelated animals, 0.509 for full sibs at heritability 0.6, 0.127 for paternal half sibs at heritability 0.6, and 0.955 for unrelated animals with 3 records each at an animal variance share of 0.6.

## Claim boundary

This is a behaviour change: calls that used to run now stop. The status row keeps its status and gets a narrower scope. The covered count stays 7. Nothing is claimed about the calibration, accuracy or speed of the scans that remain.
