# 2026-12-14 genetic_correlation symmetrize (Antigravity lane)

Goal: genetic_correlation(C) used Symmetric, which reads only the upper triangle, so C = [1e-30 0; 1e-13 1] passed the checks and returned the asymmetric matrix [1 0; 1 1], while transpose(C) was rejected.

Branch: antigravity/genetic-correlation-symmetrize-1214 from origin/main. Found by a read-only Gemini audit of HSquared.jl main; reproduced on unpatched main before the fix.

## Change

Average the two triangles after the symmetry check; tests appended to test/wave4_covariance_contracts.jl.

## Results

New tests: unpatched main 3 pass 2 fail; fixed 5 pass 0 fail, on Julia 1.12.6 and 1.13.4, twice each, identical.

Claim boundary: input-validation or numerical-stability bug fix only. No public API, estimand, convergence rule, default, or existing test expectation changed. No merge to main.
