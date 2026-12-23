# After-task: `gwas()` refuses a fit with an ignored variance

## Goal
Stop a scan that gave wrong p-values without a warning. The owner approved the change on 2026-12-23. R has the same change on a branch of the same name.

## Change
- `gwas()` refuses a fit with any variance besides `animal` and `residual` for `method = "mixed"`, `"loco"`, and `"single"` with `genome_wide = true`.
- Plain `method = "single"` reads neither variance, so it still works on such a fit.
- The warning for a multivariate fit that stopped at its iteration limit now says so and shows how to raise the limit without changing the model.

## Checks
See `docs/dev-log/check-log.d/2026-12-23-gwas-extra-variance.md`.

## Tests of the tests
The refusal is compared with R's saved refusal, for each method. The case that must still work is compared with the scan from the animal-only fit.

## Review
Reviews by separate AI agents found that plain `single` should not be refused and that the first iteration advice could make a user refit a different model. Both are fixed. The last verdict was ready for the owner.

## Public claims
None added.

## Known limitations
A user who wants a marker scan that accounts for a permanent or common environment effect has no route in either package yet.

## Next actions
None for this change.
