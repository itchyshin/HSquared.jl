# 2026-12-14 nongaussian observation h2 overflow (Antigravity lane)

Goal: nongaussian_heritability() returned NaN for Poisson and Gamma observation-scale h2 at extreme mu (e.g. mu = 400; Gamma mu = -400) because intermediate lambda^2 overflowed (Inf/Inf) or underflowed (0/0).

Branch: antigravity/nongaussian-h2-observation-overflow-1214 from origin/main. Found by a read-only Gemini audit of HSquared.jl main; reproduced on unpatched main before the fix.

## Change

Use the algebraically equal cancelled forms V_A / (expm1(V_pred) + exp(-(mu + V_pred/2))) for Poisson and V_A / (expm1(V_pred) + exp(V_pred)/shape) for Gamma; tests appended to test/nongaussian_h2_descriptor_regression.jl.

## Results

New tests: unpatched main 6 pass 9 fail; fixed 15 pass 0 fail, on Julia 1.12.6 and 1.13.4, twice each, identical.

Claim boundary: input-validation or numerical-stability bug fix only. No public API, estimand, convergence rule, default, or existing test expectation changed. No merge to main.
