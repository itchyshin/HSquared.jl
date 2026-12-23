# 2026-12-23: Arc 1 numerical review and fixes

Later on 2026-12-23 the profile methods v2 to v4 and the call without a policy were removed; see `docs/dev-log/after-task/2026-12-23-arc1-one-profile-method.md`. What this record says about them describes the earlier code.

## Goal

Record the checks behind the fixes that followed the numerical review of the Arc 1 engine (draft HSquared.jl#519).

## Commands and results

Source tested: `8715c3652`. Later commits on this branch up to this entry change only documents. All runs used Julia 1.10.10 on a Linux cluster node (Fir) with two cores. Each row of the table is one Julia session that included the named test files; `Pkg.test()` was not used.

| Test files | Result |
| :--- | :--- |
| `arc1_fixes_prof`, `arc1_profiles_v4` | 414 pass, 0 fail |
| `arc1_interfaces`, `arc1_fixes_iface`, `arc1_fixes_ratio` | 949 pass, 0 fail |
| `arc1_fixes_fa`, `arc1_fixes_boot`, `arc1_bootstrap` | 874 pass, 0 fail |
| `arc1_exact_objectives`, `arc1_optimizer_contracts`, `arc1_fa_v2_contracts`, `arc1_fa_factors`, `test_auto_fa_rank` | 1,369 pass, 0 fail |

The checker of the joined code ran `arc1_fixes_ratio`, `arc1_fixes_prof` and `arc1_interfaces` again (983 pass) and the long option of `arc1_fixes_iface` (130 pass).

Checks of the documents, run with this entry:

| Command | Result |
| :--- | :--- |
| `python3 tools/check_capability_citations.py` | OK, 87 citations |
| `bash tools/preamble_cap.sh` | OK |
| `bash tools/build_check_log.sh --check` | OK |

`src/validation_status.jl` has no Arc 1 row, so `docs/src/validation-status.md` was not regenerated.

## Not run

- The full `Pkg.test()` on this source. The two full-suite results in `2026-12-23-arc1-engine-split.md` are for the code before the fixes.
- `docs/make.jl`.
- Any Arc 1 test on a newer Julia than 1.10, or on macOS or Windows, since the fixes.

## Failures before the fixes

The counts for each new test file on code without the fix are in `docs/dev-log/after-task/2026-12-23-arc1-review-and-fixes.md`. The first reviewers' random seeds gave other data on Julia 1.10.10, so some of their examples could not be repeated exactly. The defects were then reproduced on other data.

The factor-analytic tests store their data. The interface and ratio tests use data built without random numbers. The profile tests (`arc1_fixes_prof`) draw theirs from fixed random seeds, and some of their test points were chosen on Julia 1.10.10 on Linux. On another Julia version or machine they may use other data and may not reach the same failing cases. A pass there is weaker evidence that the old defects are gone.

## Claim boundary

The tests and reviews show that known defects are gone on small data, except that `arc1_profile_v4` still refuses some residual-variance intervals. They do not show how often the selector picks the right rank or whether the intervals cover. The reviews were done by separate AI agents. No study was run, no status word changed, and the covered count stays 7.
