# Takahashi selected inverse for sparse positive-definite matrices.
#
# PROVENANCE
# ----------
# Adapted (near-verbatim) from the MIT-licensed sibling package DRM.jl
# (`DRM.jl/src/takahashi_selinv.jl`, Copyright 2026 Shinichi Nakagawa), reused
# here under the MIT License with attribution. HSquared.jl uses it to compute
# the diagonal of the Henderson mixed-model-equation coefficient-matrix inverse
# `C⁻¹` for per-animal prediction error variance (PEV) and reliability.
#
# WHY
# ---
# PEV is `diag` of `C⁻¹` for the random-effect equations. Forming `C⁻¹` densely
# costs O(p³); the Takahashi (1973) / Erisman–Tinney (1975) recursion gives the
# entries of `C⁻¹` at the sparsity pattern of `L + Lᵀ` WITHOUT ever forming the
# dense inverse — a real memory saving. Its own FLOP cost is NOT `O(nnz(L))`:
# the column recursion below (`_selinv_zvals`) is `Θ(Σⱼ |L[:,j]|²)`, the same
# order as the Cholesky factorization itself, not linear in `nnz(L)`. That
# `O(nnz(L))` figure was an unevidenced claim in this file until it was measured
# (Karpinski review, 2026-09); keep this comment in sync with the actual
# inner-loop structure.
#
# The `Θ(Σⱼ|L[:,j]|²)` term is unavoidable for this algorithm, but its CONSTANT
# is not. As first written, each of those pair terms cost a binary search into
# another column — branchy and cache-hostile — which profiling found to be
# ~98.6% of one AI-REML iteration at n=100,000, and 233x-1780x the wall time of
# `cholesky(Symmetric(C))` on the SAME matrix. `6bb10c97` replaced the searches with
# a dense per-clique block, but only for cliques up to 2000 wide (the block is
# `m²` floats); wider cliques kept the searches, and on high-fill pedigrees those are
# most of the work (q=20,000, fill 471: 86.8% of `Σⱼ|L[:,j]|²` sits in cliques wider
# than 2000), so the gain fell from 6.6x-10x at moderate fill to 1.1x at fill 474.
# `_selinv_zvals` scatters both symmetric contributions into a length-`m`
# accumulator. Outside aligned tails, a forward cursor skips rows using CSC
# row bounds and searches only across gaps. The strict path uses the original
# per-entry summation order, with no `m×m` block or width cap.
# A further constant-factor step rides on top: when a clique member's column tail IS the
# clique tail (the dense trailing supernode of a high-fill factor), the merge becomes a
# unit-stride `@simd` loop. That reassociates ONE reduction, so THAT path is gated at a
# stated rtol (1.3e-15 relative, measured at fill 471) rather than bitwise;
# `_selinv_zvals(ch; strict_order = true)` keeps the bit-identical merge, and
# `per_pair = true` the original recursion. Measured on top of the scatter, same machine:
#   q=10,000 fill 262   1.957 s -> 0.946 s  (2.07x, max rel diff 1.2e-15)
#   q=20,000 fill 471  14.825 s -> 5.451 s  (2.72x, max rel diff 1.3e-15)
# so against the capped dense-block kernel the two steps together are 416.8 s -> 5.45 s (76x).
#
# Measured on one thread (Mac Studio M1 Ultra), f0adv adversarial pedigrees, full MME,
# bit-identical output, against the capped dense-block kernel (see the check-log):
#   q=5,000  fill 107-151   1.7x-1.8x
#   q=10,000 fill 262       4.2x
#   q=20,000 fill 471       28x   (416.8 s -> 14.9 s per selected-inverse pass)
#
# IMPORTANT CAVEAT (read before using)
# ------------------------------------
# The selected inverse is EXACT only at entries in the `L + Lᵀ` sparsity
# pattern. Entries of `C⁻¹` outside that pattern are NOT zero in general and are
# NOT computed. The DIAGONAL is always in pattern, so PEV (the diagonal) is
# exact; arbitrary off-pattern covariances are not available from this routine.
#
# THE MATH (column-oriented recursion)
# ------------------------------------
# Let `P C Pᵀ = L Lᵀ` (Julia CHOLMOD convention: `C[ch.p, ch.p] == L * Lᵀ`).
# We compute `Z = (P C Pᵀ)⁻¹` at the symmetric `L + Lᵀ` pattern; `C⁻¹` is then
# recovered by `Z[invperm(ch.p), invperm(ch.p)]`. From `Lᵀ Z = L⁻¹`:
#
#   Z[j, r] = -1/L[j, j] · Σ_{k > j, L[k, j] ≠ 0} L[k, j] · Z[k, r]   (r > j)
#   Z[j, j] = 1/L[j, j]² - 1/L[j, j] · Σ_{k > j, L[k, j] ≠ 0} L[k, j] · Z[k, j].

# Binary search for row `i` in column `j` of a CSC sparse matrix; returns the
# nzval index if found, -1 otherwise. CSC row indices are sorted increasing.
@inline function _csc_rowidx(colptr::Vector{Int}, rowval::Vector{Int},
                              j::Int, i::Int)
    lo = colptr[j]; hi = colptr[j + 1] - 1
    @inbounds while lo <= hi
        m = (lo + hi) >>> 1
        rm = rowval[m]
        if rm == i
            return m
        elseif rm < i
            lo = m + 1
        else
            hi = m - 1
        end
    end
    return -1
end

# Lower bound for a row at or after `a`. The caller first skips positions
# that cannot contain the row using the final row and the remaining length.
# Probe a few adjacent entries before searching, since short gaps are common.
@inline function _selinv_next_row(rows, a, last, row)
    @inbounds begin
        probe = a + 4
        if probe <= last && rows[probe] < row
            a = probe + 1
            while a <= last
                mid = a + ((last - a) >>> 1)
                if rows[mid] < row
                    a = mid + 1
                else
                    last = mid - 1
                end
            end
        else
            while a <= last && rows[a] < row
                a += 1
            end
        end
    end
    return a
end

# Shared Takahashi recursion, reused by takahashi_selinv, takahashi_diag, and
# selinv_trace_against. Returns the selected-inverse values `Zvals` aligned to the
# CSC structure of `L = sparse(ch.L)` (permuted ordering; column `j`'s diagonal is
# at `colptr[j]`, off-diagonals at the following nonzero offsets), plus the CSC
# arrays and permutation to map back to the original ordering. Cost is
# `Θ(Σⱼ|L[:,j]|²)` (see the WHY block above), NOT `O(nnz(L))`; the
# `L + Lᵀ` pattern entries are exact regardless of that cost.
function _selinv_zvals(ch::SparseArrays.CHOLMOD.Factor{Float64}; per_pair::Bool = false,
                       strict_order::Bool = false)
    L = sparse(ch.L)
    perm = ch.p
    n = size(L, 1)
    colptr = L.colptr
    rowval = L.rowval
    Lvals = L.nzval

    all(isfinite, Lvals) ||
        throw(ArgumentError("selected inverse requires a finite Cholesky factor"))
    @inbounds for j in 1:size(L, 2)
        first_entry = colptr[j]
        first_entry < colptr[j + 1] ||
            throw(ArgumentError("selected inverse requires a complete Cholesky factor"))
        diagonal = Lvals[first_entry]
        isfinite(diagonal) && diagonal > 0.0 ||
            throw(ArgumentError("selected inverse requires positive finite Cholesky diagonals"))
    end

    if per_pair
        Zvals = Vector{Float64}(undef, length(Lvals))
        _selinv_zvals_per_pair!(Zvals, colptr, rowval, Lvals, n)
        all(isfinite, Zvals) || throw(ArgumentError(
            "selected inverse values are not finite for this Cholesky factor"))
        return Zvals, colptr, rowval, perm, n
    end

    # PERFORMANCE. Column `j` needs, for each of its clique rows `i_q` (its row pattern
    # below the diagonal, `i_1 < … < i_m`), the sum `s_q = Σ_p L[i_p, j] · Z[i_p, i_q]`
    # over ALL clique members `p`, accumulated in ascending `p`. `Z[i_p, i_q]` with
    # `p < q` is stored in column `i_p` at row `i_q` (entries live at column
    # `min(row, col)`), and by the Cholesky fill-path property every clique row after
    # `i_p` IS in column `i_p`'s pattern. So walk `p = 1…m` once: at step `p`, add the
    # diagonal term to `s_p`, then merge column `i_p`'s rows with the clique tail
    # `i_{p+1}…i_m`; each match `v = Z[i_p, i_q]` contributes `L[i_q, j]·v` to `s_p` and
    # `L[i_p, j]·v` to `s_q`. Every `s_q` therefore receives its terms in exactly
    # ascending `p` — the order of the original per-pair recursion — so the output is
    # BIT-IDENTICAL to it (`test/runtests.jl` pins this). Structurally absent entries
    # (the per-pair path adds `L·0.0`) are skipped: `s + ±0.0 == s` for every `s`
    # reachable here, because an accumulator that starts at `+0.0` can never become
    # `-0.0`. Scratch is one length-`maxm` vector; there is no clique-width cap.
    maxm = 0
    @inbounds for c in 1:n
        mc = colptr[c + 1] - colptr[c] - 1
        mc > maxm && (maxm = mc)
    end
    acc = Vector{Float64}(undef, maxm)

    # sparse(ch.L) owns its values. Once a column is processed, only its
    # inverse entries are needed, so overwrite the factor copy in place.
    Zvals = Lvals
    @inbounds for j in n:-1:1
        cs = colptr[j]; ce = colptr[j + 1] - 1
        invLjj = 1.0 / Lvals[cs]
        m = ce - cs

        if m == 0
            Zvals[cs] = invLjj * invLjj
            continue
        end

        for q in 1:m
            acc[q] = 0.0
        end
        for p in 1:m
            ip = rowval[cs + p]
            lp = Lvals[cs + p]
            pcs = colptr[ip]; pce = colptr[ip + 1] - 1
            sp = acc[p] + lp * Zvals[pcs]               # p == q: Z[i_p, i_p]
            ntail = m - p
            if ntail > 0
                # ALIGNED TAIL. When column `i_p`'s first `ntail` off-diagonal rows ARE the
                # clique tail, the merge degenerates to a unit-stride walk. The three cheap
                # tests below are exact, not heuristic: the tail is a subset of column `i_p`'s
                # pattern (fill-path property), it has `ntail` elements, they lie in
                # `[i_{p+1}, i_m]`, and column `i_p` holds exactly `ntail` rows in that range
                # when its `ntail`-th row is `i_m` — so the two lists coincide. `@simd`
                # reassociates the `sp` reduction, which is why this path is gated at rtol
                # rather than bitwise (measured 1.3e-15 relative on a fill-471 factor);
                # `strict_order = true` keeps the bit-identical merge.
                if !strict_order && (pce - pcs) >= ntail &&
                   rowval[pcs + 1] == rowval[cs + p + 1] && rowval[pcs + ntail] == rowval[cs + m]
                    @simd for t in 1:ntail
                        v = Zvals[pcs + t]
                        sp += Lvals[cs + p + t] * v
                        acc[p + t] = muladd(lp, v, acc[p + t])
                    end
                else
                    a = pcs + 1
                    lastrow = rowval[pce]
                    for q in (p + 1):m
                        iq = rowval[cs + q]
                        # Sorted rows are distinct. At most lastrow - iq entries
                        # can follow iq, so skip directly to the earliest possible slot.
                        a = max(a, pce - (lastrow - iq))
                        a > pce && break
                        if rowval[a] < iq
                            a = _selinv_next_row(rowval, a, pce, iq)
                        end
                        if a <= pce && rowval[a] == iq
                            v = Zvals[a]
                            sp += Lvals[cs + q] * v
                            acc[q] += lp * v
                            a += 1
                        end
                    end
                end
            end
            acc[p] = sp
        end
        s = 0.0
        for q in 1:m
            k = cs + q
            z = -acc[q] * invLjj
            s += Lvals[k] * z
            Zvals[k] = z
        end
        Zvals[cs] = invLjj * invLjj - s * invLjj
    end

    all(isfinite, Zvals) || throw(ArgumentError(
        "selected inverse values are not finite for this Cholesky factor"))
    return Zvals, colptr, rowval, perm, n
end

# The original per-pair recursion (one binary search per clique pair), kept as the
# bitwise reference `_selinv_zvals(ch; per_pair = true)` that the tests pin the
# scatter path against. Not used on any production path.
function _selinv_zvals_per_pair!(Zvals, colptr, rowval, Lvals, n)
    @inbounds for j in n:-1:1
        cs = colptr[j]; ce = colptr[j + 1] - 1
        invLjj = 1.0 / Lvals[cs]
        for off_r in ce:-1:(cs + 1)
            r = rowval[off_r]
            s = 0.0
            for off_k in (cs + 1):ce
                k = rowval[off_k]
                Lkj = Lvals[off_k]
                if k == r
                    z_kr = Zvals[colptr[r]]
                elseif k < r
                    idx = _csc_rowidx(colptr, rowval, k, r)
                    z_kr = idx == -1 ? 0.0 : Zvals[idx]
                else
                    idx = _csc_rowidx(colptr, rowval, r, k)
                    z_kr = idx == -1 ? 0.0 : Zvals[idx]
                end
                s += Lkj * z_kr
            end
            Zvals[off_r] = -s * invLjj
        end
        s = 0.0
        for off_k in (cs + 1):ce
            s += Lvals[off_k] * Zvals[off_k]
        end
        Zvals[cs] = invLjj * invLjj - s * invLjj
    end
    return Zvals
end

"""
    takahashi_selinv(ch::SparseArrays.CHOLMOD.Factor{Float64}) -> SparseMatrixCSC

Compute the Takahashi selected inverse of the matrix `C` whose sparse Cholesky
factor is `ch` (`P · C · Pᵀ = L · Lᵀ`). Returns a `SparseMatrixCSC` holding
`C⁻¹` (in the ORIGINAL un-permuted ordering) at the union sparsity of
`Pᵀ (L + Lᵀ) P`. Entries outside that pattern are NOT computed (and are NOT zero
in general). Adapted from DRM.jl (MIT).
"""
function takahashi_selinv(ch::SparseArrays.CHOLMOD.Factor{Float64})
    Zvals, colptr, rowval, perm, n = _selinv_zvals(ch)

    nnz_out = 2 * length(Zvals) - n
    I_out = Vector{Int}(undef, nnz_out)
    J_out = Vector{Int}(undef, nnz_out)
    V_out = Vector{Float64}(undef, nnz_out)
    idx = 0
    @inbounds for j in 1:n
        cs = colptr[j]; ce = colptr[j + 1] - 1
        idx += 1
        I_out[idx] = perm[j]; J_out[idx] = perm[j]; V_out[idx] = Zvals[cs]
        for off in (cs + 1):ce
            r = rowval[off]
            v = Zvals[off]
            idx += 1
            I_out[idx] = perm[r]; J_out[idx] = perm[j]; V_out[idx] = v
            idx += 1
            I_out[idx] = perm[j]; J_out[idx] = perm[r]; V_out[idx] = v
        end
    end
    return sparse(I_out, J_out, V_out, n, n)
end

"""
    takahashi_diag(ch::SparseArrays.CHOLMOD.Factor{Float64}) -> Vector{Float64}

Return ONLY `diag(C⁻¹)` (length-n, in the ORIGINAL ordering) via the Takahashi
recursion, without materialising the full sparse output (a real memory saving;
the recursion's own FLOP cost is `Θ(Σⱼ|L[:,j]|²)`, comparable to the Cholesky
factorization itself, NOT `O(nnz(L))` — see the file header). The diagonal is
always in the `L + Lᵀ` pattern, so it is exact. Adapted from DRM.jl (MIT).
"""
function takahashi_diag(ch::SparseArrays.CHOLMOD.Factor{Float64})
    Zvals, colptr, _, perm, n = _selinv_zvals(ch)
    d = Vector{Float64}(undef, n)
    @inbounds for j in 1:n
        d[perm[j]] = Zvals[colptr[j]]
    end
    return d
end

# Trace weights and results must be representable in the Float64 engine.
function _selinv_trace_values(Ainv::SparseMatrixCSC{Float64})
    vals = nonzeros(Ainv)
    all(isfinite, vals) || throw(ArgumentError(
        "selected inverse trace weights must be finite real values"))
    return vals
end

function _selinv_trace_values(Ainv::SparseMatrixCSC)
    vals = nonzeros(Ainv)
    all(v -> v isa Real && isfinite(v), vals) || throw(ArgumentError(
        "selected inverse trace weights must be finite real values"))
    converted = Float64.(vals)
    all(isfinite, converted) || throw(ArgumentError(
        "selected inverse trace weights must be finite Float64 values"))
    all(k -> iszero(vals[k]) || !iszero(converted[k]), eachindex(vals)) || throw(ArgumentError(
        "selected inverse trace nonzero weights must not underflow Float64"))
    return converted
end

"""
    selinv_trace_against(ch, Ainv, nfixed) -> Float64

Accumulate `tr(Ainv · C⁻¹[uu]) = Σ Ainv[i,j] · C⁻¹[nfixed+i, nfixed+j]` over the
nonzeros of the random-effect precision `Ainv`, using the Takahashi selected
inverse of the MME coefficient matrix `C` (factor `ch`) WITHOUT materialising the
full selected-inverse sparse matrix. `Ainv`'s sparsity pattern is a subset of the
random block of `C`, hence of the `L + Lᵀ` pattern, so every entry looked up is
in-pattern (exact); the helper checks dimensions and this support condition and
throws `ArgumentError` when either fails. Weights must be finite real values
representable as Float64; trace accumulation outside finite Float64 range also
throws `ArgumentError`. Nonzero weights that convert to zero are refused.
Numerically identical (up to summation order) to
`sum(Ainv .* takahashi_selinv(ch)[(nfixed+1):end, (nfixed+1):end])`, and without
the `O(nnz)` output allocation of materialising that matrix — but this function's
own cost is dominated by `_selinv_zvals`'s `Θ(Σⱼ|L[:,j]|²)` recursion (NOT
`O(nnz(L))`; see the file header), not by the cheap summation loop below. This is
the REML score trace term `tr(A⁻¹ C^uu)` in [`fit_ai_reml`](@ref), called ONCE
PER AI-REML ITERATION, and profiling (Karpinski review, 2026-09) found it to be
the DOMINANT per-iteration cost of `fit_ai_reml` at scale — ≈98.6% of one
iteration's wall time at n=100,000, and 233x-1780x the `cholesky(Symmetric(C))`
factorization it reuses — rather than the sparse assembly or factorization.
`_selinv_zvals`'s clique scatter cut that constant with bit-identical output
(the capped dense-block version of 2026-09-19 took end-to-end `fit_ai_reml` from
56.77 s to 6.87 s at n=8,000; the cap-free scatter removes the clique-width limit that
left high-fill pedigrees on the search path). It remains the largest single term here,
so further work (a blocked/supernodal selected inverse) belongs in `_selinv_zvals`, not
in the summation loop below. Adapted from DRM.jl (MIT).
"""
function selinv_trace_against(ch::SparseArrays.CHOLMOD.Factor{Float64},
                              Ainv::SparseMatrixCSC, nfixed::Integer)
    return _selinv_trace_against(ch, Ainv, nfixed, false)
end

# Private strict-order seam for numerical parity tests. The public trace keeps
# its default SIMD route and its existing positional signature.
function _selinv_trace_against(ch::SparseArrays.CHOLMOD.Factor{Float64},
                               Ainv::SparseMatrixCSC, nfixed::Integer,
                               strict_order::Bool)
    n = size(ch, 1)
    0 <= nfixed <= n && size(Ainv, 1) == n - nfixed && size(Ainv, 2) == size(Ainv, 1) ||
        throw(ArgumentError("Ainv must be square and match the random block after nfixed columns"))
    vals = _selinv_trace_values(Ainv)
    Zvals, colptr, rowval, perm, _ = _selinv_zvals(ch; strict_order = strict_order)
    trace = _selinv_weighted_trace(Ainv, vals, Int(nfixed), Zvals, colptr, rowval, invperm(perm))
    isfinite(trace) || throw(ArgumentError("selected inverse trace is outside finite Float64 range"))
    return trace
end

# Keep the inner loop specialized even if Ainvs is a heterogeneous vector.
function _selinv_weighted_trace(Ainv::SparseMatrixCSC, vals, offset, Zvals, colptr, rowval, iperm)
    rows = rowvals(Ainv)
    trace = 0.0
    @inbounds for jcol in 1:size(Ainv, 2)
        vp = iperm[offset + jcol]
        for k in nzrange(Ainv, jcol)
            up = iperm[offset + rows[k]]
            if up == vp
                z = Zvals[colptr[up]]
            else
                lo = up < vp ? up : vp
                hi = up < vp ? vp : up
                idx = _csc_rowidx(colptr, rowval, lo, hi)
                if idx == -1
                    iszero(vals[k]) || throw(ArgumentError(
                        "Ainv nonzero pattern must be contained in the selected inverse pattern"))
                    z = 0.0
                else
                    z = Zvals[idx]
                end
            end
            trace += vals[k] * z
        end
    end
    return trace
end

"""
    selinv_block_traces(ch, Ainvs, offsets) -> Vector{Float64}

Multi-block generalization of [`selinv_trace_against`](@ref). For each block `b`,
accumulate the REML score trace term `tr(Ainvs[b] · C⁻¹[block_b, block_b]) =
Σ Ainvs[b][i,j] · C⁻¹[offsets[b]+i, offsets[b]+j]`, where block `b` occupies the
contiguous global indices `offsets[b] .+ (1:size(Ainvs[b],1))` in the matrix `C`
whose sparse Cholesky factor is `ch`. `C⁻¹[block_b, block_b]` is the `b`-th diagonal
block of the FULL inverse (it accounts for every other effect jointly), which is
exactly what the K-component REML score for component `b` requires.

Computes the Takahashi selected inverse ONCE (cost `Θ(Σⱼ|L[:,j]|²)`, NOT
`O(nnz(L))`; see the file header) and reuses it across all `K = length(Ainvs)`
blocks, so the whole score-trace sweep pays that dominant cost once rather than
`K` times. Each `Ainvs[b]` pattern is a subset of `C`'s block-`b`
diagonal block, hence of the `L + Lᵀ` pattern, so every entry looked up is
in-pattern (exact); dimensions, offsets, and this support condition are checked
and invalid inputs throw `ArgumentError`. Weights must be finite real values
representable as Float64; nonzero weights that convert to zero and nonfinite
accumulated traces throw `ArgumentError`.
This is the `[tr(A₁⁻¹ C^{u₁u₁}), …, tr(A_K⁻¹ C^{u_Ku_K})]`
vector used by [`fit_sparse_multi_effect_aireml`](@ref).
"""
function selinv_block_traces(ch::SparseArrays.CHOLMOD.Factor{Float64},
                             Ainvs::AbstractVector, offsets::AbstractVector)
    length(Ainvs) == length(offsets) ||
        throw(ArgumentError("Ainvs and offsets must have the same length"))
    n = size(ch, 1)
    K = length(Ainvs)
    checked_offsets = Vector{Int}(undef, K)
    weights = Vector{Vector{Float64}}(undef, K)
    for (b, (Ainv, off)) in enumerate(zip(Ainvs, offsets))
        Ainv isa SparseMatrixCSC || throw(ArgumentError(
            "each Ainv must be a SparseMatrixCSC"))
        off isa Integer && 0 <= off <= n && size(Ainv, 1) == size(Ainv, 2) &&
            size(Ainv, 1) <= n - off ||
            throw(ArgumentError("each Ainv must be square and its integer offset must fit the factor"))
        weights[b] = _selinv_trace_values(Ainv)
        checked_offsets[b] = Int(off)
    end

    Zvals, colptr, rowval, perm, _ = _selinv_zvals(ch)
    iperm = invperm(perm)            # original index -> permuted index
    traces = Vector{Float64}(undef, K)
    for (b, (Ainv, offset, vals)) in enumerate(zip(Ainvs, checked_offsets, weights))
        t = _selinv_weighted_trace(Ainv, vals, offset, Zvals, colptr, rowval, iperm)
        isfinite(t) || throw(ArgumentError("selected inverse block trace is outside finite Float64 range"))
        traces[b] = t
    end
    return traces
end
