using Test
using LinearAlgebra
using HSquared

# Fixtures (_bootstrap_test_selection, _BOOT_*) come from arc1_bootstrap.jl,
# which runtests.jl includes first; include it here for a standalone run.
isdefined(@__MODULE__, :_bootstrap_test_selection) ||
    include(joinpath(@__DIR__, "arc1_bootstrap.jl"))

# One stored attempt with genetic variance g[i] and residual variance 1 for each trait.
function _fixes_boot_attempt(g; status = :ok)
    status == :ok || return (; status, h2 = Float64[], selected_rank = nothing,
        failure_reason = "controlled failure", selected_fit_summary = nothing)
    return (; status, h2 = g ./ (g .+ 1), selected_rank = 0, failure_reason = nothing,
        selected_fit_summary = (; genetic_covariance = Matrix(Diagonal(g)),
            residual_covariance = Matrix{Float64}(I, 4, 4)))
end

_fixes_boot_summary(attempts) = HSquared._arc1_bootstrap_summary(
    (; attempts, traits = _BOOT_TRAITS, point_estimates = fill(0.5, 4)), length(attempts))

_fixes_boot_spread(n) = [_fixes_boot_attempt(fill(0.01 * i, 4)) for i in 1:n]

@testset "ARC1 bootstrap refuses B below the type-7 tail minimum" begin
    # Type 7 reads position h = (n - 1)p + 1. At p = 1/40 the lower endpoint
    # stops depending on the most extreme draw once h >= 2, so n >= 41.
    # The upper endpoint at p = 39/40 gives the same n by symmetry.
    lower_position(n) = (n - 1) * (1 // 40) + 1
    upper_position(n) = (n - 1) * (39 // 40) + 1
    @test findfirst(n -> lower_position(n) >= 2, 1:1000) == 41
    @test findfirst(n -> n >= 2 && upper_position(n) <= n - 1, 1:1000) == 41
    # From B = 41 the 99% rule alone keeps the usable count at 41 or more.
    @test all(B -> cld(99B, 100) >= 41, 41:5000)

    for B in (1, 2, 3, 19, 40)
        refused = _fixes_boot_summary(_fixes_boot_spread(B))
        @test refused.usable_bootstrap_count == B
        @test !refused.formed
        @test refused.status == :insufficient_bootstrap_count
        @test all(row -> !row.formed && row.status == :insufficient_bootstrap_count &&
            ismissing(row.lower) && ismissing(row.upper), refused.intervals)
    end

    formed = _fixes_boot_summary(_fixes_boot_spread(41))
    @test formed.formed && formed.status == :formed
    # Second smallest and second largest of the 41 draws.
    @test formed.intervals[1].lower ≈ 0.02 / 1.02
    @test formed.intervals[1].upper ≈ 0.40 / 1.40

    # At B = 41 one failure leaves 40 usable, which the 99% rule still refuses.
    attempts = _fixes_boot_spread(41)
    attempts = Any[attempts[1:40]; _fixes_boot_attempt(zeros(4); status = :failed)]
    short = _fixes_boot_summary(attempts)
    @test !short.formed && short.status == :insufficient_usable_bootstrap

    # A prefix is held to the same minimum as a full run.
    prefix = HSquared._arc1_bootstrap_prefix(formed, 40)
    @test !prefix.formed && prefix.status == :insufficient_bootstrap_count

    # The whole route, from seeds to rows, at one below and at the minimum.
    for (B, status) in ((40, :insufficient_bootstrap_count), (41, :formed))
        counter = Ref(0)
        selector = function (Y, X, Z, pedigree; kwargs...)
            counter[] += 1
            base = _bootstrap_test_selection(Y)
            G = Matrix(Diagonal(fill(0.01 * counter[], 4)))
            return merge(base, (; selected_fit =
                merge(base.selected_fit, (; genetic_covariance = G))))
        end
        result = HSquared._arc1_bootstrap(_bootstrap_test_selection(), _BOOT_Y,
            _BOOT_X, _BOOT_Z, _BOOT_PED; seeds = UInt64.(1:B), ids = _BOOT_PED.ids,
            traits = _BOOT_TRAITS, selector)
        @test counter[] == B
        @test result.usable_bootstrap_count == B
        @test result.status == status
        @test all(row -> row.status == status, result.intervals)
    end
end

@testset "ARC1 bootstrap interval rows carry usable and requested counts" begin
    attempts = Any[_fixes_boot_spread(99); _fixes_boot_attempt(zeros(4); status = :failed)]
    result = _fixes_boot_summary(attempts)
    @test result.formed
    @test all(row -> hasproperty(row, :usable_bootstrap_count) &&
        row.usable_bootstrap_count == 99, result.intervals)
    @test all(row -> hasproperty(row, :requested_bootstrap_count) &&
        row.requested_bootstrap_count == 100, result.intervals)
    # The bounds come from the 99 successful refits only.
    @test result.intervals[1].lower ==
        HSquared._arc1_bootstrap_type7([a.h2[1] for a in attempts[1:99]], 0.025)
    refused = _fixes_boot_summary(_fixes_boot_spread(3))
    @test all(row -> hasproperty(row, :usable_bootstrap_count) &&
        row.usable_bootstrap_count == 3, refused.intervals)
end

@testset "ARC1 bootstrap flags a lower endpoint at the uniqueness floor" begin
    c = HSquared.FA_UNIQUENESS_FLOOR
    flag(row) = hasproperty(row, :lower_at_uniqueness_floor) ?
        row.lower_at_uniqueness_floor : :absent
    # n = 41: the lower endpoint is the second smallest draw. Trait 1 has two
    # draws at the floor, trait 2 has one, trait 3 has none, and trait 4 has
    # two draws at twice the floor, which are small but not at the floor.
    attempts = map(1:41) do i
        g = fill(0.01 * i, 4)
        i <= 2 && (g[1] = c * (1 + 1e-9); g[4] = 2c)
        i == 1 && (g[2] = c)
        _fixes_boot_attempt(g)
    end
    result = _fixes_boot_summary(attempts)
    @test [flag(row) for row in result.intervals] == [true, false, false, false]
    # The bound itself is unchanged, and is above zero even at the floor.
    @test all(i -> result.intervals[i].lower ==
        HSquared._arc1_bootstrap_type7([a.h2[i] for a in attempts], 0.025), 1:4)
    @test 0 < result.intervals[1].lower < 1.01 * c

    # n = 60: the endpoint lies between draws 2 and 3, so both must be at the floor.
    for (at_floor, expected) in ((2, false), (3, true))
        draws = [_fixes_boot_attempt(fill(i <= at_floor ? c : 0.01 * i, 4)) for i in 1:60]
        @test all(row -> flag(row) === expected, _fixes_boot_summary(draws).intervals)
    end

    # No endpoint, no flag value.
    @test all(row -> flag(row) === missing,
        _fixes_boot_summary(_fixes_boot_spread(3)).intervals)
end

@testset "ARC1 bootstrap docstring documents the function" begin
    documented(name) = haskey(Base.Docs.meta(HSquared), Base.Docs.Binding(HSquared, name))
    @test !documented(:_ARC1_BOOTSTRAP_METHOD)
    @test documented(:_arc1_bootstrap)
end
