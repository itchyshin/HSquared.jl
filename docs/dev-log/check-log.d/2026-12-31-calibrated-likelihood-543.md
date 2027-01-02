# Gaussian pedigree calibration

Julia 1.13.5 on Linux ran the native package suite using
`julia --startup-file=no --project=. -e 'using Pkg; Pkg.test()'`.
The run reported 26,752 passes, no unexpected failures and six existing
broken assertions concerning trait labels and data constructor guards.
`bash tools/preamble_cap.sh` passed.

The matching R bridge check ran with this implementation and recorded
7,330 expectations across 158 files, no failures or errors and eight
allowed skips. These checks establish agreement on the tested examples.
Coverage of confidence sets under repeated sampling remains open in #543.
