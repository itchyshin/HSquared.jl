# Regression tests for the heritability and repeatability nuisance search
# (_arc1_ratio_nuisance): the allocation between the two free components at a
# fixed ratio, with the total variance profiled out in closed form.
using Test, LinearAlgebra, SparseArrays, Random, HSquared

module Arc1FixesRatio
using LinearAlgebra, SparseArrays, Random, HSquared
const P = HSquared

# Two records per animal, eight founders and m - 8 offspring. The data are
# built from fixed sine sequences, not from a random number generator, so the
# same numbers arise on every platform and Julia version. `family` scales a
# part shared through the parents, `animal` a part private to each animal and
# `record` a part private to each record.
function data(; m = 20, family = 0.6, animal = 0.5, record = 0.6, X = :int)
    ids = string.(1:m); sire = fill("0", m); dam = fill("0", m)
    for i in 9:m
        sire[i] = string(1 + mod(i, 4)); dam[i] = string(5 + mod(div(i, 4), 4))
    end
    Ainv = pedigree_inverse(normalize_pedigree(ids, sire, dam))
    A = Matrix(Symmetric(inv(Matrix(Ainv))))
    Z = kron(Matrix(1.0I, m, m), ones(2, 1))
    founder = [sin(2.1k + 0.4) for k in 1:8]
    shared = [i <= 8 ? founder[i] :
              (founder[1 + mod(i, 4)] + founder[5 + mod(div(i, 4), 4)]) / 2 +
              0.5 * sin(7.7i) for i in 1:m]
    private = [sin(5.3i + 1.0) for i in 1:m]
    noise = [cos(3.7k + 0.2 * k^2) for k in 1:2m]
    y = 1 .+ Z * (family .* shared .+ animal .* private) .+ record .* noise
    Xm = X === :int ? ones(2m, 1) :
         X === :between ? hcat(ones(2m), Z * [cos(1.9i) for i in 1:m]) :
         hcat(ones(2m), [sin(2.9k) for k in 1:2m])
    return (; y, X = Xm, Z, Ainv, A, m, G = Z * A * Z', ZZ = Z * Z')
end

context(d) = P._arc1_profile_context(d.y, d.X, d.Z, d.Ainv)
s0_of(c) = (r = c.y - c.X * (qr(c.X) \ c.y); dot(r, r) / c.residual_df)

# Unit-total proportions (Va, Vpe, Ve) at allocation u, with v = 1 - u passed
# separately so that a small v keeps its digits.
proportions(target, ratio, u, v) = target === :heritability ?
    (ratio, (1 - ratio) * u, (1 - ratio) * v) : (ratio * u, ratio * v, 1 - ratio)

# Independent REML log-likelihood (2 pi omitted): dense V, no transform. The
# total variance is at its closed-form maximiser q / (n - k), and the
# likelihood is then evaluated in full at the scaled components.
function dense_profile(d, a, p, e)
    e > 0 || return -Inf
    n, k = size(d.X)
    F = cholesky(Symmetric(a * d.G + p * d.ZZ + e * I); check = false)
    issuccess(F) || return -Inf
    FX = F \ d.X; M = Symmetric(d.X' * FX)
    r = d.y - d.X * (M \ (FX' * d.y)); q = dot(r, F \ r); s = q / (n - k)
    return -0.5 * (logdet(F) + n * log(s) + logdet(M) - k * log(s) + q / s)
end

# The same dense likelihood at given components, with no scale profiling.
function dense_profile_at(d, components)
    n, k = size(d.X)
    F = cholesky(Symmetric(components[1] * d.G + components[2] * d.ZZ + components[3] * I))
    FX = F \ d.X; M = Symmetric(d.X' * FX)
    r = d.y - d.X * (M \ (FX' * d.y))
    return -0.5 * (logdet(F) + logdet(M) + dot(r, F \ r))
end

function golden(f, a, b)
    g = (sqrt(5) - 1) / 2; c = b - g * (b - a); e = a + g * (b - a)
    fc = f(c); fe = f(e); best = max(fc, fe)
    for _ in 1:70
        if fc >= fe
            b = e; e = c; fe = fc; c = b - g * (b - a); fc = f(c)
        else
            a = c; c = e; fc = fe; e = a + g * (b - a); fe = f(e)
        end
        best = max(best, fc, fe)
    end
    return best
end

# Reference maximum over the allocation. Three overlapping coordinates (log u,
# u, log v) so that an optimum next to either end is resolved, and the two
# exact ends.
function reference(d, target, ratio)
    f(u, v) = dense_profile(d, proportions(target, ratio, u, v)...)
    target === :repeatability && ratio == 0 && return f(0.5, 0.5)
    coordinates = (p -> (exp(p), 1 - exp(p)), p -> (p, 1 - p), p -> (1 - exp(p), exp(p)))
    grids = (range(log(1e-14), log(2e-2); length = 120),
             range(2.5e-3, 1 - 2.5e-3; length = 300),
             range(log(1e-14), log(2e-2); length = 120))
    best = max(f(0.0, 1.0), f(1.0, 0.0))
    for k in 1:3
        g = p -> f(coordinates[k](p)...); ps = grids[k]; n = length(ps)
        values = [g(p) for p in ps]
        for i in 1:n
            isfinite(values[i]) && (i == 1 || values[i] >= values[i - 1]) &&
                (i == n || values[i] >= values[i + 1]) || continue
            best = max(best, values[i], golden(g, ps[max(i - 1, 1)], ps[min(i + 1, n)]))
        end
    end
    return best
end

ratio_point(c, target, ratio; kwargs...) =
    P._arc1_ratio_nuisance(c, target, Float64(ratio), s0_of(c); kwargs...)

# A real Brent run, but confined to a strip at one end of its bracket whose
# width is `fraction` of the bracket. It converges and certifies inside the
# strip.
strip_runner(side, fraction) = (objective, lower, upper; kwargs...) -> begin
    width = fraction * (upper - lower)
    side === :low ? P._arc1_bounded_brent(objective, lower, lower + width; kwargs...) :
                    P._arc1_bounded_brent(objective, upper - width, upper; kwargs...)
end

const TARGETS = (:heritability, :repeatability)
const RATIOS = (0.0, 1e-6, 1e-3, 0.05, 0.3, 0.6, 0.9, 0.999)
# family signal, no family signal, no private animal signal, strong signal
const DESIGNS = ((; family = 0.6, animal = 0.5, record = 0.6),
                 (; family = 0.0, animal = 0.8, record = 0.5),
                 (; family = 0.9, animal = 0.0, record = 0.5),
                 (; family = 1.5, animal = 1.0, record = 0.2))
end

@testset "Arc1 profile fixes: heritability and repeatability nuisance search" begin
    R = Arc1FixesRatio
    P = HSquared

    @testset "R. natural points equal a dense reference, zero faces included" begin
        # The search has no optimizer start and no log scale: it evaluates a
        # grid in the allocation u that contains u = 0 and u = 1 exactly and
        # refines every grid maximum. So a zero face is compared directly with
        # the points beside it. This testset passes before the guard below; it
        # pins that behaviour.
        boundary = 0; interior = 0; rising = 0
        for design in R.DESIGNS, X in (:int, :within)
            d = R.data(; design..., X); c = R.context(d)
            for target in R.TARGETS, ratio in R.RATIOS
                result = R.ratio_point(c, target, ratio)
                target === :repeatability && ratio == 0 && continue
                expected = R.reference(d, target, ratio)
                @test result.status === :ok
                @test abs(result.loglik - expected) <= 1e-8
                @test result.max_valid_loglik <= result.loglik + 1e-8
                @test !result.nuisance_statuses[1].higher_evaluation_found
                allocation = result.nuisance_statuses[1].best_allocation
                f(u) = R.dense_profile(d, R.proportions(target, ratio, u, 1 - u)...)
                if allocation == 0 || allocation == 1
                    boundary += 1
                    # A reported zero face: the likelihood does not rise off it.
                    step = allocation == 0 ? 1e-4 : 1 - 1e-4
                    @test f(step) <= f(allocation) + 1e-9
                else
                    interior += 1
                    # The likelihood rises off a face that was not reported.
                    f(1e-4) > f(0.0) + 1e-9 && (rising += 1)
                    @test f(allocation) >= max(f(0.0), f(1.0)) - 1e-9
                end
            end
        end
        @test boundary >= 5
        @test interior >= 5
        @test rising >= 5
    end

    @testset "R. the four method versions share one ratio search" begin
        d = R.data(); c = R.context(d); s0 = R.s0_of(c)
        for target in R.TARGETS, ratio in (0.05, 0.6)
            results = map(HSquared._ARC1_PROFILE_METHOD_VERSIONS) do version
                state = P._Arc1ProfileState(merge(c, (; method_version = version)), s0, 0.0,
                    Dict{Symbol,Dict{Float64,Any}}(), Dict{Symbol,Int}(), 0.0, Any[], version)
                P._arc1_profile_at_uncached(state, target, ratio)
            end
            @test all(r -> r.status === :ok && r.loglik === results[1].loglik, results)
            @test [r.method_version for r in results] ==
                  collect(HSquared._ARC1_PROFILE_METHOD_VERSIONS)
        end
    end

    @testset "R. a search that stops in a strip of its bracket must not report a lower value as ok" begin
        # Every one-dimensional search is a real Brent run confined to a thin
        # strip at one end of its bracket. It converges and certifies there,
        # below the grid value in the middle of the same bracket. That grid
        # value is a valid evaluation at the same fixed ratio, so the reported
        # value is not the profile likelihood.
        d = R.data(); c = R.context(d)
        refused = 0
        for target in R.TARGETS, ratio in (0.05, 0.3, 0.6)
            clean = R.ratio_point(c, target, ratio)
            @test clean.status === :ok
            @test !clean.nuisance_statuses[1].higher_evaluation_found
            0 < clean.nuisance_statuses[1].best_allocation < 1 || continue
            for side in (:low, :high), fraction in (1e-2, 1e-6, 1e-9)
                doctored = R.ratio_point(c, target, ratio;
                    brent_runner = R.strip_runner(side, fraction))
                @test doctored.loglik <= clean.loglik + 1e-8
                # Never a value more than the tolerance too low with status ok.
                @test doctored.status === :nuisance_unresolved ||
                      clean.loglik - doctored.loglik <= 1e-8
                if clean.loglik - doctored.loglik > 1e-6
                    refused += 1
                    @test doctored.status === :nuisance_unresolved
                    @test doctored.nuisance_statuses[1].higher_evaluation_found
                    @test doctored.max_valid_loglik > doctored.loglik + 1e-8
                end
            end
        end
        @test refused >= 12
    end
end

@testset "Arc1 profile fixes: the face with zero residual variance is not searched" begin
    R = Arc1FixesRatio
    P = HSquared
    d = R.data(); c = R.context(d); s0 = R.s0_of(c)
    # Additive variance fixed, residual variance held at zero: the likelihood
    # is undefined on the whole face. The seven grid points are evaluated and
    # no bracketed search is run on the constant objective.
    calls = Ref(0)
    counted(components) = (calls[] += 1; P._arc1_loglik_for_components(c, components))
    face = P._arc1_scalar_profile_max(c, value -> [0.3 * s0, value, 0.0], s0;
        physical_zero_component = 2, target_component = 1, held_zero_component = 3,
        profile_loglik_at = counted)
    @test calls[] == 7
    @test face.status === :nuisance_unresolved
    @test face.loglik == -Inf
    @test isempty(face.candidates)
    @test face.max_valid_loglik == -Inf

    # A face on which the likelihood is defined is searched as before.
    calls[] = 0
    other = P._arc1_scalar_profile_max(c, value -> [0.3 * s0, 0.0, value], s0;
        physical_zero_component = 3, target_component = 1, held_zero_component = 2,
        profile_loglik_at = counted)
    @test calls[] > 7
    @test other.status === :ok
    @test isfinite(other.loglik)

    # The whole nuisance point keeps its value and status, and still records
    # the residual face as unresolved.
    for target in (:additive_variance, :permanent_environment_variance)
        result = P._arc1_raw_nuisance(c, target, 0.3 * s0, s0)
        @test result.status === :ok
        faces = result.nuisance_statuses[1].exact_zero_faces
        residual_face = only(filter(f -> f.zero_index == 3, faces))
        @test !residual_face.converged
        @test residual_face.loglik == -Inf
        best = result.nuisance_statuses[1].best_certified.components
        @test abs(result.loglik - R.dense_profile_at(d, best)) <= 1e-8
    end
end
