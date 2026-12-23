# R and Julia API parity: answer files and ledger

This page explains the files used to judge a new R-like user API in HSquared.jl
(`hsquared(@hs(y ~ sex + animal(1 | id, pedigree = ped)), dat)` and R's result
functions). R is the judge for the **layer**: which names exist, how a formula
becomes y, X, Z, ids and a pedigree order, and what each result function
returns (columns, order, types, errors). R is **not** the judge for the
statistics. A fitted number in a fixture tells you what R received from the
Julia engine, not whether that number is right.

## What is here

| File | What it is |
| --- | --- |
| `docs/design/60-r-julia-api-parity-ledger.csv` | One row per exported R name (97) and per registered S3 method (157). |
| `docs/design/60-r-julia-api-parity-dispositions.csv` | The answers for the ledger's `disposition` and `test_id` columns, keyed by `r_name`, `kind` and `s3_class`, with a `note` for the reader. `ledger.R` merges it, so a rerun keeps them. |
| `docs/design/60-r-julia-api-parity-targets.csv` | One row per `engine_control$target` (21), plus the default `engine = "fit"` path. |
| `test/fixtures/r_oracle/design/<case>.json` | Design-matrix answers: R's y, X, Z, ids and pedigree order for one small input. 62 cases. |
| `test/fixtures/r_oracle/fit/<case>.json` | Fit answers: every result function called on one fit. 31 cases (30 fits, one refusal). |
| `test/fixtures/r_oracle/fit/_data/*.json` | The six fixed data sets the fit cases use. |
| `test/fixtures/r_oracle/manifest.json` | The list of files that must exist, with hashes. |
| `test/test_r_oracle_files.jl`, `test/r_oracle_utils.jl` | The test that checks the files, and the loader. |
| `tools/r_oracle/*.R` | The scripts that write all of the above. |

## Ledger columns

- `r_name`: the exported R name, or the generic for an S3 method row.
- `kind`: `term` (animal(), genomic(), ...), `fit` (hsquared() and status tables), `control`, `data`, `extractor` (a function whose first argument is `object`), `method` (an S3 registration), `plot`, `other`.
- `s3_class`: blank for an export row; the class for a method row (`hsquared_fit`, `default`, `hs_data`, ...).
- `r_args_and_defaults`: `formals()` of the R function, defaults as R prints them.
- `targets`: for functions on a fit, `works:` and `refuses:` list which of the four fitted routes (`fit_animal_model`, `sparse_reml`, `ai_reml`, `engine_fit`) return a value or stop, read from the fit fixtures. `targets named in source:` lists target names that appear in the function's code. That second list is a lead, not proof.
- `return_columns`: the shape returned on the fixtures: data frame columns with R types, or matrix size, or named-vector names.
- `scale_notes`: up to two sentences from R's help page that mention scale, denominator or latent/observation wording. Blank means the help page has none.
- `julia_name`: the name the Julia API is expected to use. It is the R name, unchanged.
- `julia_exists`: `TRUE` if the name is in `names(HSquared)` (exported).
- `julia_status`: `works` (exported and has at least one method that is not the fail-closed `(args...; kwargs...)` stub), `throws` (exported, only the stub), `missing` (not exported). `works` means "has real methods". It does not mean it accepts an hsquared-style fit. Method rows repeat the generic's status.
- `stage`: the build stage from the plan (3, 4a to 4e, 5).
- `disposition` and `test_id`: filled from the dispositions file. `matches`: Julia gives R's result and `test_id` is text in a `test/*.jl` file that compares it with R's saved answer. `refuses_both`: both refuse (or both only mark a term inside a formula) and a test checks it. `exception`: a deliberate difference with no test. The ten present on 2026-12-23 were accepted by the owner that day; a new one needs the owner's acceptance.

## Targets columns

`r_dispatch` and `payload_function` give file:line in the R source. `julia_fit_call` lists the `HSquared.fit_*` calls the payload function makes. `start_values_*` and `iteration_cap_*` give the default seen in the dispatch code and in the payload function's own formals; a blank means the pattern did not find one, so read the function. `honoured_engine_control_keys` is `hs_engine_control_honoured_keys` for the target. `se_lines`, `interval_lines` and `heritability_source_lines` are lines of `R/julia-bridge.R` that mention standard errors, intervals and heritability, each with its line number. `heritability_returned` states, for the four fitted routes, the data frame `heritability()` returns and checks that its estimate equals sigma_a2 / (sigma_a2 + sigma_e2).

## How the fixtures are written

Design cases call `hsquared(formula, data, control = hs_control(engine = "validate"))`, which builds everything in base R and never calls Julia, then `hs_build_bridge_payload()`. If R stops, the file stores the condition class and the full message. Every input is rebuilt from the JSON before R sees it, so a file says exactly what R was given.

Fit cases need live Julia and record the Julia commit used in the header. They call every exported function whose first argument is `object`, plus `coef`, `fitted`, `residuals`, `predict`, `logLik`, `AIC`, `BIC`, `nobs`, `vcov`, `confint`, `anova`, `profile`, `plot`, `print` and `summary`. To add a target, add one `add_case()` row to `tools/r_oracle/fit_cases.R`.

Numbers are written with 17 significant digits. `null` is R's `NA`. Column `type` fields keep integer, double, character, logical, factor and ordered apart. The header holds the R commit, the hsquared version, and the SHA-256 and MD5 of the `inputs` line. Julia checks the SHA-256 (the standard library has no MD5).

## How to regenerate

```sh
# design cases (no Julia needed)
Rscript tools/r_oracle/design_cases.R

# fit cases (live Julia)
export HSQUARED_JULIA_TESTS=true HSQUARED_REQUIRE_BRIDGE=true NOT_CRAN=true \
  HSQUARED_JULIA_PROJECT=<an HSquared.jl checkout> JULIA_NUM_THREADS=2 OPENBLAS_NUM_THREADS=1
Rscript tools/r_oracle/fit_cases.R            # or name cases to rerun only those

Rscript tools/r_oracle/manifest.R             # lists the files that must exist
Rscript tools/r_oracle/ledger.R               # needs Julia only to read names(HSquared)
```

`HSQUARED_R_REPO` sets the R checkout (required). The `fit/` and `design/` files must come from one R commit; `manifest.R` stops if they do not. Some other files (`route/`, `case_*`) record `cb3168f0`, or `c6a31bbb`, whose files are identical to those at `0df2ffd1`. Against `0df2ffd1`, `cb3168f0` changes only the `gwas()` refusal, the iteration-limit message and their help text. `gwas_cases.json` and `data_print.json` record `03b7c546`, where `gwas(genome_wide = TRUE)` refuses related animals and repeated records and reports the plain `method = "single"` scan's nominal columns.

## Things to know before using the answers

- Character sort order depends on the locale. `character_sort_locale_enUS` and `character_sort_locale_C` give different column order for the same data. The Julia port must pick one on purpose.
- Several things R refuses are easy to assume it accepts: a missing response in a univariate model, an unused factor level (rank deficient), an `offset()` term, `.` in a formula, a Poisson family on the default path. See the design files.
- A genetic variance on the boundary comes back with `converged = FALSE` and a warning that some post-fit quantities could not be computed. See `ai_reml_near_zero_genetic`.

## Known gaps

- `julia_status = works` means that a function of that name exists in HSquared.jl. It does not mean that it accepts a fitted model from the R-like API.
- The targets table is extracted by pattern and has blank cells where the pattern found nothing. R's code is the authority for those routes.
