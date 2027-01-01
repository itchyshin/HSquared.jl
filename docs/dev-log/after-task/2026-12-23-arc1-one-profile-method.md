# After-task: Arc 1, one profile method and no default selection policy

## 1. Goal
Carry out the owner's decisions of 2026-12-23 on draft HSquared.jl#519:

- Retire the profile methods `arc1_profile_v2`, `arc1_profile_v3` and `arc1_profile_v4`. `arc1_profile_v1` is the only one left.
- `select_fa_rank` must not run without a policy. The user names `"arc1_v1"` or `"arc1_v2"`.

The owner also decided that #519 may be merged once both are done, reviewed and fully tested. None of this code is on main or used by the R package, so there is no deprecation step.

## 2. Implemented
- `src/arc1_profiles.jl` no longer has the code that only v2, v3 or v4 reached. Helpers that v1 shares have names without a version number. Asking for another method is an error that says `arc1_profile_v1` is the only one. `method_version` stays in the results because `arc1_confint` checks it.
- `select_fa_rank` without a policy returns `:unsupported_input`, as an unknown policy does, with a reason that names both policies. The older route, with its Nelder-Mead starts and single retry, is gone.
- One defect fixed on the way. For a pedigree in which genetic and residual covariance cannot be told apart (unrelated animals, or a plain half-sib family), `arc1_v1` and `arc1_v2` stopped with a `MethodError` instead of the documented refusal. A semicolon was missing in one call. Moving the old tests of this refusal to the two policies showed it. They now return `:unsupported_input` with a reason that says the pedigree cannot separate the two and that more varied relatives are needed. This is the only difference in what the kept methods return.

## 3a. Decisions and Rejected Alternatives
- The `method` argument is kept, with one accepted value, so that results and `arc1_confint` keep their identity check.
- Two diagnostic labels of the kept selector are left alone because they are part of what it returns: `strategy = :default_balanced_optional_retry` in the fit made before the policy labels are added, and `retry_index`, which is always 0.
- v2 to v4 had one guard that v1 does not have. On variance profiles that do not use fixed-Ve centring, they refused a point when a start that did converge had passed through a likelihood more than 1e-8 above the best certified value. v1 never had this rule, and adding it would change v1, so it went with the others.

## 4. Files Touched
Source: `src/arc1_profiles.jl`, `src/arc1_interfaces.jl`, `src/fa_rank_selection.jl`. Tests: `test/arc1_profiles.jl` replaces `test/arc1_profiles_v4.jl`; edits in `test/test_auto_fa_rank.jl`, `test/arc1_interfaces.jl`, `test/arc1_fa_v2_contracts.jl`, `test/arc1_fixes_prof.jl`, `test/arc1_fixes_ratio.jl`, `test/arc1_fixes_iface.jl` and `test/runtests.jl`. Text: the Arc 1 and rank-selection notes in `docs/design`, the capability and validation-debt rows, and the changelog.

## 5. Checks Run
See `docs/dev-log/check-log.d/2026-12-23-arc1-one-profile-method.md`. On 762 profile points, 80 interval rows, 24 selector runs and 4 bootstrap runs, the kept methods return the same bits as before. The comparison has no confounded pedigree, where the old code stopped with an error.

## 6. Tests of the Tests
Tests that only described removed code were deleted: the v4 tail bound and its rounding, the candidate histories, the evidence sink, the v3 corner certificate, and the retry of the older selector route. Checks of behaviour that v1 also has were moved to v1: the exact design determinant, the record of where a winning zero boundary came from, the zero-variance models, the refusal of a start whose likelihood does not match, and the search rules. The order, criterion, corrupted-result, interruption and refusal tests of the older selector now run on `arc1_v1`, and the public refusals on both policies. The confounded-pedigree tests failed with an error before the semicolon was added and pass now. No tolerance was loosened.

An independent check then broke seven v1 guards one at a time, and the profile tests still passed. New tests in `test/arc1_profiles.jl` and `test/arc1_fixes_prof.jl` now fail when a guard is removed. Six guards were confirmed one by one. The seventh, `face_centering_tag_mismatch`, cannot be tested alone: a zero face with a wrong tag is always also listed in `invalid_centering_tag_indices`, so either check refuses it. The new test fails when both are removed. To test the point-fit guard, `_arc1_repeatability_profile_intervals` takes an internal `point_fit_runner` argument, whose default is the function it called before.

## 7. Memory Receipt
No earlier lesson was needed beyond the repository rules. No Golden Set case applies.

## 8. Public Claims
None added. Status words and the public covered count of 7 are unchanged.

## 9. Known Limitations
- The comparison uses small simulated data. It shows equality with the earlier code, not correctness.
- The two data files under `test/fixtures/arc1_profile80` and `test/fixtures/auto_fa_rank` are read by no test, before or after this change.
- Four small functions in `src/arc1_profiles.jl` had no caller in the source before this change and still have none: `_arc1_interval_width`, `_arc1_profile_record_maximum!`, `_arc1_profile_score` and `_arc1_profile_centering_constant` (the last is used by a test).

## 10. Not Covered
The full suite and the docs build on the final code, and the independent review, are separate steps.

## 11. Next Actions
- Review this change, then run the full suite and the docs build.
- The other Arc 1 decisions stay open; they are listed in the text of #519.
