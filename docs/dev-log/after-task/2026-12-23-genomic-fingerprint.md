# After-task: a fingerprint of the genomic inputs

## Goal
The digests of the relationship matrix and its inverse differ between computers even when the matrices agree to rounding, so they cannot compare fits made on two computers. The owner approved a fingerprint of the inputs with a tolerance check on the matrix on 2026-12-23.

## Change
- A fit from markers has a `construction_fingerprint`: a digest of the individuals and their order, the marker values and names, the method, the allele-frequency source, the ridge and a recipe version. No computed matrix goes into it.
- An internal check rebuilds the matrices from the markers and compares them within a relative tolerance of 1e-10.
- The genomic boundary check can use it when a caller supplies the markers. Without markers it refuses as before.
- The old digests stay as records of one run.

## Checks
See `docs/dev-log/check-log.d/2026-12-23-genomic-fingerprint.md`. The first full run stopped with an error, because the new test file loaded a library that is not a declared test dependency. The single-file runs had missed it. The test no longer uses that library.

## Tests of the tests
The tests compare the fingerprint with a value computed separately in Python. They require a changed marker, name, order, ridge or method to change it, and a 1e-4 change in the matrix or swapped individuals to be refused.

## Review
A separate AI agent reviewed both repos and agreed to merge. It recomputed the fingerprint in Python, confirmed that wrong matrices are refused and right ones accepted for up to 2,000 animals, and confirmed that no number in the saved answers changed. Its wording corrections are applied.

## Public claims
None added.

## Known limitations
- Two frozen simulation scripts, `sim/phase2_v07_genomic_activation_recovery.jl` and `sim/phase2_v07_genomic_optimizer_localization.jl`, still stop when a saved matrix digest differs. They are pinned by hash or by their preregistration, so they were left alone. Their saved results can only be checked again on a matching computer.
- A relative change in a very small matrix entry can pass the check, because the scale is the largest entry.

## Next actions
None planned. Changing the two frozen scripts would need the owner's decision.
