# 2026-12-23: Arc 1, one profile method and no default selection policy

## Goal

Carry out two decisions the owner made on 2026-12-23 for draft HSquared.jl#519: keep `arc1_profile_v1` as the only profile method, and refuse `select_fa_rank` without a policy.

## Commands and results

Julia 1.10.10, Linux, a cluster node (Fir). "Old" is `1c3a82d51`, run from an archived copy. "New" is this change.

| Check | Result |
| :--- | :--- |
| 13 Arc 1 and rank-selection test files, plus `test/auto_fa_rank_acceptance.jl` | 3,456 pass, 0 fail, 0 error (`test/test_auto_fa_rank.jl` runs twice in this count) |
| Old against new, 690 profile points on 15 designs, all five targets | identical to the bit |
| Old against new, 72 profile points with one start replaced by a failed one | identical to the bit |
| Old against new, 16 whole `arc1_profile_repeatability` calls, 80 target rows (74 with an interval, 6 withheld) | identical to the bit |
| Old against new, 12 `select_fa_rank` calls for each of `arc1_v1` and `arc1_v2` (8 selected, 4 refused) | identical to the bit |
| Old against new, 4 `arc1_bootstrap` runs with `B = 41`, two for each policy (one formed, one refused) | identical to the bit |
| `bash tools/preamble_cap.sh` | OK |

The comparison covers every returned field except two groups: identities made from the source files (`source_identity`, `reference_source_identity`, `observation_id`), which change with any edit; and eight fields that only described the removed methods, which were empty, zero or false in every old `arc1_profile_v1` result. The full suite is reported below.

One difference is intended and is not in the comparison: for a pedigree in which genetic and residual covariance cannot be told apart, both policies stopped with a `MethodError` in the old code and now return the documented `:unsupported_input`. `test/test_auto_fa_rank.jl` checks this.

## After the independent check

The check led to a longer refusal reason for a confounded pedigree, an internal `point_fit_runner` argument for tests, and new tests of the v1 guards. Same machine and Julia version as above.

| Check | Result |
| :--- | :--- |
| 13 Arc 1 and rank-selection test files, without `test/auto_fa_rank_acceptance.jl` | 3,196 pass, 0 fail, 0 error |
| New code run again and compared with the saved output of the old code, same comparisons and exclusions | identical to the bit |
| Each guard removed alone in a copy of the source | the new tests fail for six of seven |
| `face_centering_tag_mismatch` removed alone | the tests pass, because `invalid_centering_tag_indices` always covers it; they fail when both are removed |
| The old reason text put back | 4 fail in `test/test_auto_fa_rank.jl` |

## The full suite

The first full run of the joined code, `1c3a82d51`, failed in the Arc 1 tests: 2 failures and 1 error on Julia 1.10.10, and 3 failures and 1 error on 1.12.5. The causes were in the tests. `Pkg.test` checks array bounds, which changes rounding: one start in larger units stopped short and was rightly refused, and a matrix that fails only through rounding was not found. On 1.12 a fixed seed gives other data, so a fixed test point was no longer at the sign change. The three tests were corrected, and a separate AI agent confirmed that they still fail on the code before the original fixes.

With these corrections the full suite passed on the code of this change, before the last merge of main and the new guard tests (`771097a71`): 25,420 checks on Julia 1.10.10 and 25,424 on 1.12.5, with 0 failures, 0 errors and 6 tests already marked broken. The result for the final commit is in the text of HSquared.jl#519.

## Claim boundary

This shows that removing code did not move any result of the kept methods on small simulated data. It says nothing about coverage or about how often the selector is right. Arc 1 stays experimental and opt-in. No status word changed and the covered count stays 7.
