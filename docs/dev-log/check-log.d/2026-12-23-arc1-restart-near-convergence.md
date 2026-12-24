# 2026-12-23: Arc 1, a boundary restart no longer needs the convergence flag

## Goal

Repair a failure on GitHub (HSquared.jl#519 at `924e21422`, Julia 1.10 on Ubuntu) in `test/arc1_fixes_fa.jl`: a start stuck on the singular residual boundary was refused and not restarted.

## Cause

The one interior restart needed the optimizer to report convergence at the stuck point. That flag uses the tight gradient limit 1e-8. With the OpenBLAS Haswell and Zen kernels, rounding ended the run with a gradient of 9.3e-8. That passes the final limit of 1e-6 but not 1e-8, so the restart was skipped and the start was refused. No wrong fit was accepted. The same start was restarted and accepted with the SkylakeX and Cooperlake kernels.

## Change

The restart no longer looks at the flag. It still needs a successful line search, iterations left, a gradient within the final limit and a failed boundary check. The final acceptance rule is unchanged and still needs convergence.

## Commands and results

Julia 1.10.14 on Linux with bounds checking, `OPENBLAS_CORETYPE` set to the kernel named.

| Check | Result |
| :--- | :--- |
| The four starts of the failing test, code before the change, Haswell and Zen | two refused: `arc1_v1` default at -198.3227 and `arc1_v2` balanced at -198.1135, against -198.0787 |
| The failing test, code before the change, Haswell and Zen | 4 fail, 1 error, as on GitHub |
| The same test set with new checks, code before the change, SkylakeX | 6 fail (the new checks) |
| The same test set with new checks, code after the change, Haswell, SkylakeX and Zen | 26 pass, 0 fail on each |

The new checks hand the optimizer the stuck point with the flag off, so they do not depend on the processor.

## Claim boundary

A start that was refused can now be accepted, so an answer can appear where there was none. Results that were accepted before do not change. Rounding can still end a start short of convergence at a point that is not on a boundary, and such a start is still refused. Arc 1 stays experimental and opt-in, and the covered count stays 7.
