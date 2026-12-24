# 2026-12-23: Arc 1, a boundary restart no longer needs the convergence flag

## Goal

Repair a failure on GitHub (HSquared.jl#519 at `924e21422`, Julia 1.10 on Ubuntu) in `test/arc1_fixes_fa.jl`: a start stuck on the singular residual boundary was refused and not restarted.

## Cause

The one interior restart needed the optimizer to report convergence at the stuck point. That flag uses the tight gradient limit 1e-8. With the OpenBLAS Haswell and Zen kernels, rounding ended the run with a gradient of 9.3e-8. That passes the final limit of 1e-6 but not 1e-8, so the restart was skipped and the start was refused. No wrong fit was accepted. The same start was restarted and accepted with the SkylakeX and Cooperlake kernels.

The two Windows runs (Julia 1.10 and 1) failed in the same file with the same kind of start: one of six K0 starts was refused where the test expected all six.

## Change

- The restart no longer looks at the flag. It still needs a successful line search, iterations left, a gradient within the final limit and a failed boundary check. The final acceptance rule is unchanged and still needs convergence.
- If the restarted run ends more than 5e-7 log-likelihood units below the stuck point, the stuck point is kept. The start is then refused, and rank selection still sees its likelihood. `boundary_restart.kept` is true when the restarted run is used and false when the stuck point is. Before this, a restart that ended lower could hide a better point from the check that refuses a selection. An independent review of the first repair found this.
- One test counted the accepted K0 starts too strictly. It now asks for at least five of six. The unit-dependent check it guards against left two or three at units 1000 times larger. Every accepted start must still agree, and no refused start may be better.

## Commands and results

Julia 1.10.14 on Linux with bounds checking, `OPENBLAS_CORETYPE` set to the kernel named.

| Check | Result |
| :--- | :--- |
| The four starts of the failing test, code before the change, Haswell and Zen | two refused: `arc1_v1` default at -198.3227 and `arc1_v2` balanced at -198.1135, against -198.0787 |
| The failing test, code before the change, Haswell and Zen | 4 fail, 1 error, as on GitHub |
| The same test set after both repairs, Haswell, Nehalem, Sandybridge, SkylakeX and Zen | 50 pass, 0 fail on each |
| Six K0 starts at nine trait units, both policies, four kernels, after the first repair | 72 settings, all with five or six starts accepted; 64 with six |
| 5,460 starts on 180 simulated data sets, before the change and after both repairs, Haswell (reviewer) | 4,983 accepted before, none changed; 207 others ended higher, 203 of them now accepted |

With every restart cut to three iterations, 49 stuck points were kept on each of two kernels. All 49 stayed visible to rank selection and none was accepted (reviewer).

The new checks hand the optimizer its end points, so they do not depend on the processor.

## Claim boundary

A start that was refused can now be accepted, so an answer can appear where there was none. An accepted start changes only if it had been restarted and ended lower than its stuck point; it is now refused. A newly accepted start can change what rank selection reports, such as `start_sensitive`. A stuck point that is now visible can turn a selection into a refusal; no case was seen. The dependence on the processor is smaller, not gone: a start that stops at a boundary with a gradient above 1e-6, or stops short away from a boundary, is still refused. Some tests still expect particular starts to be accepted, and a processor not tried here could fail them. Arc 1 stays experimental and opt-in, and the covered count stays 7.
