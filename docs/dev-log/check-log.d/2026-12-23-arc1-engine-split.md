# 2026-12-23: Arc 1 engine and tests, split from HSquared.jl#498

## Goal

Bring the engine and tests of HSquared.jl#498 to current main as experimental code, without its study tools.

## Commands and results

Code tested: `c89d16b7c` (this branch with main `164b92a25`). The later commits of the split added only these records. The source then changed after a numerical review on the same day, so the two suite results below do not cover the current code. See `docs/dev-log/check-log.d/2026-12-23-arc1-review-and-fixes.md`.

| Check | Command | Result |
| :--- | :--- | :--- |
| Full suite, Julia 1.10.12, Linux (Totoro) | `julia +1.10.12 --project=. -e 'using Pkg; Pkg.test()'` | 23,977 pass, 0 fail, 6 broken |
| Full suite, Julia 1.13.4, Linux (Totoro) | `julia +1.13.4 --project=. -e 'using Pkg; Pkg.test()'` | 23,981 pass, 0 fail, 6 broken |

The 6 broken tests are old and unrelated.

## Claim boundary

Passing tests show that the code runs on small fixtures. They say nothing about how often the selector picks the right rank or whether the intervals cover. Earlier development runs included failed selections and intervals that did not form; `docs/design/arc1-experimental-usage.md` gives the counts. No study was run here. The covered count stays 7.
