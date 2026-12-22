# Print, for each name given on the command line, whether HSquared exports it and
# how many methods besides the fail-closed `(args...; kwargs...)` stub it has.
# Output: tab-separated  name  exported  n_methods  n_specific
# Run:  julia --project=. tools/r_oracle/julia_names.jl name1 name2 ...
using HSquared
exported = Set(string.(names(HSquared)))
for nm in ARGS
    s = Symbol(nm)
    if !(nm in exported)
        println(nm, "\t0\t0\t0")
        continue
    end
    f = getfield(HSquared, s)
    if f isa Function
        ms = collect(methods(f))
        stub = Tuple{typeof(f), Vararg{Any}}
        nspec = count(m -> m.sig != stub, ms)
        println(nm, "\t1\t", length(ms), "\t", nspec)
    else
        println(nm, "\t1\t0\t0")   # exported, but a type or constant, not a function
    end
end
