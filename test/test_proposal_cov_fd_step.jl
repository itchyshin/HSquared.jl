# Proposal: finite-difference steps for covariance parameters use the own-trait
# scale, so a covariance near zero no longer gets a step near 1e-7.
# Standalone: julia --project=. -e 'include("test/test_proposal_cov_fd_step.jl")'

using HSquared
using LinearAlgebra
using Random
using Test

# Exact observed REML information for a model whose covariance is linear in the
# parameters: I_ij = -tr(P Vi P Vj)/2 + y' P Vi P Vj P y.
function _exact_reml_information(y, X, V, dVs)
    Vi = inv(Symmetric(V))
    P = Vi - Vi * X * inv(Symmetric(X' * Vi * X)) * X' * Vi
    P = (P + P') / 2
    m = length(dVs)
    PV = [P * dV for dV in dVs]
    Py = P * y
    info = zeros(m, m)
    for i in 1:m, j in 1:m
        info[i, j] = -tr(PV[i] * PV[j]) / 2 + dot(Py, dVs[i] * (PV[j] * Py))
    end
    return Symmetric((info + info') / 2)
end

function _small_pedigree(q = 90, founders = 30)
    ids = ["a$i" for i in 1:q]
    sire = fill("0", q); dam = fill("0", q)
    for i in (founders + 1):q
        half = founders ÷ 2
        sire[i] = ids[mod1(3i, half)]
        dam[i] = ids[half + mod1(7i + 1, half)]
    end
    return pedigree_inverse(normalize_pedigree(ids, sire, dam))
end

function _two_trait_data(; q = 90, seed = 20261222, g22 = 0.8)
    Ainv = _small_pedigree(q)
    A = inv(Symmetric(Matrix(Ainv)))
    rng = MersenneTwister(seed)
    LA = cholesky(Symmetric(A + 1e-10I)).L
    LG = cholesky(Symmetric([1.0 0.0; 0.0 g22])).L
    U = LA * randn(rng, q, 2) * transpose(LG)
    rows = repeat(1:q, inner = 2)
    n = length(rows)
    Z = zeros(n, q); for (r, a) in enumerate(rows); Z[r, a] = 1.0; end
    X = ones(n, 1)
    Y = hcat(2.0 .+ U[rows, 1] .+ randn(rng, n), -1.0 .+ U[rows, 2] .+ 0.8 .* randn(rng, n))
    return (; Y, X, Z, Ainv, A)
end

# Exact standard errors for (G21, rG, h2_1, h2_2) from the closed-form information.
function _exact_mv_se(Y, X, Z, A, G, R)
    n = size(Y, 1)
    Kg = Z * A * Z'
    y = vec(Y)
    X2 = kron(Matrix(1.0I, 2, 2), X)
    E(a, b) = (M = zeros(2, 2); M[a, b] = 1.0; M[b, a] = 1.0; M)
    pairs = [(1, 1), (2, 1), (2, 2)]
    dVs = vcat([kron(E(a, b), Kg) for (a, b) in pairs],
               [kron(E(a, b), Matrix(1.0I, n, n)) for (a, b) in pairs])
    V = kron(G, Kg) + kron(R, Matrix(1.0I, n, n))
    cov = inv(_exact_reml_information(y, X2, V, dVs))
    g11, g21, g22, r11, r21, r22 = G[1, 1], G[2, 1], G[2, 2], R[1, 1], R[2, 1], R[2, 2]
    grad_rg = [-0.5 * g21 / (g11 * sqrt(g11 * g22)) * 1.0, 1 / sqrt(g11 * g22),
               -0.5 * g21 / (g22 * sqrt(g11 * g22)), 0, 0, 0]
    grad_h1 = [r11 / (g11 + r11)^2, 0, 0, -g11 / (g11 + r11)^2, 0, 0]
    grad_h2 = [0, 0, r22 / (g22 + r22)^2, 0, 0, -g22 / (g22 + r22)^2]
    s(g) = sqrt(g' * cov * g)
    return (g21 = sqrt(cov[2, 2]), rg = s(grad_rg), h1 = s(grad_h1), h2 = s(grad_h2))
end

# Secant search for b with f(b) = 0, so the covariance is near zero at the fitted
# optimum itself (the observed information is then comparable with the exact one).
function _secant_zero(f, b0, b1; tol, maxit = 12)
    f0, f1 = f(b0), f(b1)
    for _ in 1:maxit
        abs(f1) < tol && break
        b2 = b1 - f1 * (b1 - b0) / (f1 - f0)
        b0, f0, b1, f1 = b1, f1, b2, f(b2)
    end
    return b1
end

# A fit whose genetic covariance is moved to the stated matrix (point estimates
# elsewhere unchanged); the standard-error code reads only these fields.
_at(fit, G, R) = merge(fit, (genetic_covariance = G, residual_covariance = R))

@testset "covariance step uses the own-trait scale" begin
    t = 2
    G = [3.0 0.0; 0.0 5.0]; R = [2.0 0.5; 0.5 4.0]
    theta = vcat(HSquared._cov_to_chol_params(G, t), HSquared._cov_to_chol_params(R, t))
    h = HSquared._mv_logchol_component_steps(theta, t, 1e-4)
    # Log-diagonal steps are unchanged: fd_step.
    @test h[1] ≈ 1e-4 && h[3] ≈ 1e-4 && h[4] ≈ 1e-4 && h[6] ≈ 1e-4
    # L[2,1] step: 10 * fd_step * sqrt(C[2,2]) (here a zero covariance).
    @test h[2] ≈ 10 * 1e-4 * sqrt(G[2, 2])
    @test h[5] ≈ 10 * 1e-4 * sqrt(R[2, 2])
    # An explicit fd_step keeps one meaning: covariance step is ten times it.
    h3 = HSquared._mv_logchol_component_steps(theta, t, 1e-3)
    @test h3[2] ≈ 10 * 1e-3 * sqrt(G[2, 2])
    @test h3[1] ≈ 1e-3
    # Rescaling trait 2 by 1000 rescales its covariance step by 1000.
    D = Diagonal([1.0, 1000.0])
    theta_s = vcat(HSquared._cov_to_chol_params(D * G * D, t),
                   HSquared._cov_to_chol_params(D * R * D, t))
    hs = HSquared._mv_logchol_component_steps(theta_s, t, 1e-4)
    @test hs[2] ≈ 1000 * h[2] && hs[5] ≈ 1000 * h[5]
end

@testset "direct-maternal covariance step uses sqrt(var_direct * var_maternal)" begin
    theta = [2.0, 0.5, 0.0, 1.0]
    h = HSquared._direct_maternal_component_steps(theta, 1e-4)
    base = HSquared._uncertainty_component_steps(theta, 1e-4)
    @test h[[1, 2, 4]] == base[[1, 2, 4]]
    @test h[3] ≈ 10 * 1e-4 * sqrt(2.0 * 0.5)
    @test HSquared._direct_maternal_component_steps(1000 .* theta, 1e-4)[3] ≈ 1000 * h[3]
end

@testset "two-trait SEs with a covariance near zero match the exact formula" begin
    d = _two_trait_data()
    # Move trait 2 until the fitted genetic covariance is (almost) exactly zero.
    shifted(b) = hcat(d.Y[:, 1], d.Y[:, 2] .- b .* d.Y[:, 1])
    g21(b) = fit_multivariate_reml(shifted(b), d.X, d.Z, d.Ainv).genetic_covariance[2, 1]
    b = _secant_zero(g21, 0.0, 0.1; tol = 1e-8)
    Y = shifted(b)
    fit = fit_multivariate_reml(Y, d.X, d.Z, d.Ainv)
    @test fit.converged
    @test abs(fit.genetic_covariance[2, 1]) < 1e-4   # the optimizer stops a little differently on each Julia version
    G = Matrix(Float64.(Matrix(fit.genetic_covariance)))
    R = Matrix(Float64.(Matrix(fit.residual_covariance)))
    ex = _exact_mv_se(Y, d.X, d.Z, d.A, G, R)
    se = multivariate_covariance_standard_errors(fit, Y, d.X, d.Z, d.Ainv)
    @test se.genetic_covariance[2, 1] ≈ ex.g21 rtol = 1e-4
    @test se.genetic_correlation[2, 1] ≈ ex.rg rtol = 1e-4
    @test se.heritability[1] ≈ ex.h1 rtol = 1e-4
    @test se.heritability[2] ≈ ex.h2 rtol = 1e-4

    # Reordering the records changes only rounding.
    ref = se.genetic_covariance[2, 1]
    rng = MersenneTwister(7)
    for _ in 1:4
        p = randperm(rng, size(d.Y, 1))
        sep = multivariate_covariance_standard_errors(fit, Y[p, :], d.X[p, :], d.Z[p, :], d.Ainv)
        @test sep.genetic_covariance[2, 1] ≈ ref rtol = 1e-6
        @test sep.genetic_correlation[2, 1] ≈ se.genetic_correlation[2, 1] rtol = 1e-6
    end

    # Trait 2 in units 1000 times larger: unit-free standard errors do not change.
    D = Diagonal([1.0, 1000.0])
    se_s = multivariate_covariance_standard_errors(_at(fit, D * G * D, D * R * D), Y * D, d.X, d.Z, d.Ainv)
    @test se_s.genetic_correlation[2, 1] ≈ se.genetic_correlation[2, 1] rtol = 1e-5
    @test se_s.heritability ≈ se.heritability rtol = 1e-5
    @test se_s.genetic_covariance[2, 1] ≈ 1000 * se.genetic_covariance[2, 1] rtol = 1e-5
end

@testset "a small positive variance still gives standard errors" begin
    d = _two_trait_data(seed = 11, g22 = 0.08)
    fit = fit_multivariate_reml(d.Y, d.X, d.Z, d.Ainv)
    @test fit.converged
    G = Matrix(Float64.(Matrix(fit.genetic_covariance)))
    R = Matrix(Float64.(Matrix(fit.residual_covariance)))
    @test 0 < G[2, 2] < 0.2
    se = multivariate_covariance_standard_errors(fit, d.Y, d.X, d.Z, d.Ainv)
    @test all(isfinite, se.genetic_covariance)
    @test all(isfinite, se.heritability)
    ex = _exact_mv_se(d.Y, d.X, d.Z, d.A, G, R)
    @test se.genetic_covariance[2, 1] ≈ ex.g21 rtol = 1e-3
end

@testset "direct-maternal SE with covariance near zero matches the exact formula" begin
    # Three generations; dams have their own record and recorded offspring.
    ids = String[]; sire = String[]; dam = String[]
    addp!(i, s, d) = (push!(ids, i); push!(sire, s); push!(dam, d))
    fd = ["fd$i" for i in 1:10]; fs = ["fs$i" for i in 1:5]
    for d in fd; addp!(d, "0", "0"); end
    for s in fs; addp!(s, "0", "0"); end
    g1 = String[]; k = 0
    for d in fd, _ in 1:6
        k += 1; o = "g1_$k"; addp!(o, fs[(k % 5) + 1], d); push!(g1, o)
    end
    g1dams = g1[1:15]; g1sires = g1[16:30]
    g2 = String[]; k = 0
    for d in g1dams, _ in 1:6
        k += 1; o = "g2_$k"; addp!(o, g1sires[(k % length(g1sires)) + 1], d); push!(g2, o)
    end
    P = normalize_pedigree(ids, sire, dam)
    Ainv = pedigree_inverse(P)
    q = size(Ainv, 1)
    A = inv(Symmetric(Matrix(Ainv)))
    pos = Dict(id => i for (i, id) in enumerate(P.ids))
    dam_of = Dict(ids[i] => dam[i] for i in eachindex(ids))
    recorded = vcat(g1, g2); n = length(recorded)
    Zd = zeros(n, q); Zm = zeros(n, q)
    for (r, o) in enumerate(recorded)
        Zd[r, pos[o]] = 1.0; Zm[r, pos[dam_of[o]]] = 1.0
    end
    rng = MersenneTwister(20264106)
    LA = cholesky(Symmetric(A + 1e-10I)).L
    U = LA * randn(rng, q, 2) * transpose(cholesky(Symmetric([1.0 0.0; 0.0 0.6])).L)
    X = ones(n, 1)
    y = 5.0 .+ Zd * U[:, 1] .+ Zm * U[:, 2] .+ randn(rng, n)
    # Shift y along the dams' direct effects until the fitted sigma_dm is near zero.
    w = Zm * U[:, 1]
    shifted(b) = y .- b .* w
    sdm(b) = fit_direct_maternal_reml(shifted(b), X, Zd, Zm, Ainv).variance_components.sigma_dm
    b = _secant_zero(sdm, 0.0, 0.1; tol = 1e-5)
    ys = shifted(b)
    fit = fit_direct_maternal_reml(ys, X, Zd, Zm, Ainv)
    vc = fit.variance_components
    @test abs(vc.sigma_dm) < 1e-3
    dVs = [Zd * A * Zd', Zm * A * Zm', Zd * A * Zm' + Zm * A * Zd', Matrix(1.0I, n, n)]
    V = vc.sigma_ad * dVs[1] + vc.sigma_am * dVs[2] + vc.sigma_dm * dVs[3] + vc.sigma_e2 * dVs[4]
    cov = inv(_exact_reml_information(ys, X, V, dVs))
    ci = direct_maternal_interval(fit, ys, X, Zd, Zm, Ainv)
    @test ci.variance_components.sigma_dm.se ≈ sqrt(cov[3, 3]) rtol = 1e-4
    @test ci.variance_components.sigma_ad.se ≈ sqrt(cov[1, 1]) rtol = 1e-4

    # Same answer when the records are reordered.
    p = randperm(rng, n)
    cip = direct_maternal_interval(fit, ys[p], X[p, :], Zd[p, :], Zm[p, :], Ainv)
    @test cip.variance_components.sigma_dm.se ≈ ci.variance_components.sigma_dm.se rtol = 1e-6
end

# Exact standard errors for the genetic covariances and heritabilities of t traits.
function _exact_mv_se_t(Y, X, Z, A, G, R)
    t = size(Y, 2); n = size(Y, 1)
    Kg = Z * A * Z'
    X2 = kron(Matrix(1.0I, t, t), X)
    E(a, b) = (M = zeros(t, t); M[a, b] = 1.0; M[b, a] = 1.0; M)
    pairs = [(a, b) for b in 1:t for a in b:t]
    m = length(pairs)
    dVs = vcat([kron(E(a, b), Kg) for (a, b) in pairs],
               [kron(E(a, b), Matrix(1.0I, n, n)) for (a, b) in pairs])
    V = kron(G, Kg) + kron(R, Matrix(1.0I, n, n))
    cov = inv(_exact_reml_information(vec(Y), X2, V, dVs))
    idx = Dict(p => k for (k, p) in enumerate(pairs))
    gse = zeros(t, t); h = zeros(t)
    for (a, b) in pairs
        gse[a, b] = gse[b, a] = sqrt(cov[idx[(a, b)], idx[(a, b)]])
    end
    for i in 1:t
        grad = zeros(2m)
        grad[idx[(i, i)]] = R[i, i] / (G[i, i] + R[i, i])^2
        grad[m + idx[(i, i)]] = -G[i, i] / (G[i, i] + R[i, i])^2
        h[i] = sqrt(grad' * cov * grad)
    end
    return (g = gse, h = h)
end

@testset "three-trait SEs match the exact formula" begin
    q = 90
    Ainv = _small_pedigree(q)
    A = inv(Symmetric(Matrix(Ainv)))
    rng = MersenneTwister(31)
    LA = cholesky(Symmetric(A + 1e-10I)).L
    LG = cholesky(Symmetric([1.0 0.0 0.0; 0.0 0.8 0.0; 0.0 0.0 0.5])).L
    U = LA * randn(rng, q, 3) * transpose(LG)
    rows = repeat(1:q, inner = 2); n = length(rows)
    Z = zeros(n, q); for (r, a) in enumerate(rows); Z[r, a] = 1.0; end
    X = ones(n, 1)
    Y = hcat(2.0 .+ U[rows, 1] .+ randn(rng, n), -1.0 .+ U[rows, 2] .+ 0.8 .* randn(rng, n),
             U[rows, 3] .+ 0.9 .* randn(rng, n))
    fit = fit_multivariate_reml(Y, X, Z, Ainv)
    @test fit.converged
    G = Matrix(Float64.(Matrix(fit.genetic_covariance)))
    R = Matrix(Float64.(Matrix(fit.residual_covariance)))
    ex = _exact_mv_se_t(Y, X, Z, A, G, R)
    se = multivariate_covariance_standard_errors(fit, Y, X, Z, Ainv)
    for (i, j) in [(2, 1), (3, 1), (3, 2)]
        @test se.genetic_covariance[i, j] ≈ ex.g[i, j] rtol = 1e-3
    end
    @test se.heritability ≈ ex.h rtol = 1e-3
end
