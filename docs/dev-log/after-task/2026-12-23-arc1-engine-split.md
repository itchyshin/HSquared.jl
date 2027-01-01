# After-task: Arc 1 engine and tests, split from HSquared.jl#498

Later on 2026-12-23 the profile methods v2 to v4 and the call without a policy were removed; see `docs/dev-log/after-task/2026-12-23-arc1-one-profile-method.md`. What this record says about them describes the earlier code.

## Goal
Make the engine part of HSquared.jl#498 readable and testable on its own. The owner approved opening it as a draft on 2026-12-23. Merging it is a separate decision.

## Change
- `select_fa_rank` compares no genetic factor with one genetic factor for four traits.
- `arc1_profile_repeatability` gives profile intervals for five repeatability quantities.
- `arc1_bootstrap` gives bootstrap intervals that repeat the whole selection.
- Unit tests, small fixtures, design notes and experimental status rows come with them.

## Left in #498
Study runners, gate records, result bundles and session files.

## Checks
See `docs/dev-log/check-log.d/2026-12-23-arc1-engine-split.md`.

## Review
Reviews by separate AI agents removed gate-passed claims and R syntax that does not exist on the R main branch. A claims review on 2026-12-23 found that known failures from #498 had been left out; they are now stated. The numerics had not been reviewed when this report was first written. Separate AI agents reviewed them later the same day and found real defects, which were then fixed. See `docs/dev-log/after-task/2026-12-23-arc1-review-and-fixes.md`. This report describes the code before those fixes.

## Public claims
Experimental only. No capability moved and the covered count stays 7.

## Known limitations
- Without `optimizer_policy`, `select_fa_rank` returned no answer on 6 of 6 small simulated datasets.
- One call at N=160 took 6 to 18 seconds. One earlier N=320 profile attempt reached its 30-minute limit.
- Selection reliability and interval coverage are unknown.

## Next actions
The owner decides whether to merge. The numerical review owed here has been done; what it left open is in the later report. A reliability study needs its own plan and approval.
