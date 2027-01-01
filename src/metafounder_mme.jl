# Internal level numbers keep group and animal labels in separate namespaces.
struct MetafounderMMEResult{M,I<:AbstractVector,G<:AbstractVector}
    mme::M
    animal_ids::I
    group_labels::G
    Gamma::Matrix{Float64}
end

"""
    HSquared.fit_metafounder(y, X, Z, pedigree, group_of, Gamma, sigma_a2, sigma_e2;
                             ids = pedigree.ids, gamma_labels = nothing,
                             max_relationship_cache = 10_000)

Solve Henderson's equations jointly for metafounders and animals at supplied
variances. Columns of `Z` follow the normalized pedigree, with no group columns.
Named columns of an `HSMatrix` are matched to pedigree IDs.
The model adds zero columns for the leading groups and uses the joint precision
from [`metafounder_inverse`](@ref). `Gamma` must be positive definite.

Supply `group_of` in pedigree order or as an `HSNamed` vector keyed by animal ID.
An unnamed `Gamma` follows first appearance among animals with unknown parents.
To use another order, pass an `HSMatrix` with the same labels on both axes
or supply the R payload's `gamma_labels` alongside the matrix.
The optional `ids` only rename the output animals.

`breeding_values(fit)`, `prediction_error_variance(fit)` and `reliability(fit)`
refer to animals. `metafounder_effects(fit)` returns the group IDs and predictions.
`result_payload(fit)` also reports group prediction errors and reliabilities.
Its `row_kind` describes the joint order, groups followed by animals. The
two sets of predictions have separate ID vectors, so labels may overlap.
This experimental Julia entry point does not estimate variances or change the
R formula route. For singular or zero Gamma use the animal-only
[`metafounder_animal_model`](@ref).

```julia
ped = normalize_pedigree(["a", "b", "c"], ["0", "0", "a"], ["0", "0", "b"])
Z = [1 0 0; 0 1 0; 0 0 1; 0 0 1]
fit = HSquared.fit_metafounder([1.2, 2.3, 1.7, 2.0], ones(4, 1), Z, ped,
    ["west", "east", ""], [0.4 0.1; 0.1 0.3], 1.7, 0.65)
metafounder_effects(fit)
breeding_values(fit)
```
"""
function fit_metafounder(y::AbstractVector, X::AbstractMatrix, Z::AbstractMatrix,
                         pedigree::Pedigree, group_of, Gamma::AbstractMatrix,
                         sigma_a2::Real, sigma_e2::Real;
                         ids = pedigree.ids, gamma_labels = nothing,
                         max_relationship_cache::Integer = 10_000)
    n = length(pedigree)
    size(Z, 2) == n || throw(ArgumentError("Z must have one column per pedigree animal"))
    ids isa AbstractVector && length(ids) == n && allunique(ids) &&
        all(id -> !ismissing(id) && !isnothing(id) && id != "", ids) ||
        throw(ArgumentError("ids must have one unique ID per pedigree animal"))
    if Z isa HSMatrix && Z.colnames !== nothing
        Z = Z.values[:, _metafounder_order(Z.colnames, pedigree.ids, "Z column")]
    end
    parts = _metafounder_components(pedigree, group_of, Gamma, max_relationship_cache;
                                     require_pd = true, gamma_labels)
    m = length(parts.labels)
    design = hcat(spzeros(size(Z, 1), m), sparse(Z))
    spec = animal_model_spec(y, X, design, _metafounder_precision(parts);
                             ids = collect(1:(m + n)), relationship_diag = parts.diagonal)
    mme = henderson_mme(spec, sigma_a2, sigma_e2)
    return MetafounderMMEResult(mme, collect(ids), parts.labels, Matrix(parts.G))
end

fixed_effects(fit::MetafounderMMEResult) = fixed_effects(fit.mme)
fitted_values(fit::MetafounderMMEResult) = fitted_values(fit.mme)
variance_components(fit::MetafounderMMEResult) = variance_components(fit.mme)
heritability(fit::MetafounderMMEResult) = heritability(fit.mme)
gamma_matrix(fit::MetafounderMMEResult) = copy(fit.Gamma)

function _group_values(fit::MetafounderMMEResult, values)
    return (ids = copy(fit.group_labels), values = values[1:length(fit.group_labels)])
end

function _animal_values(fit::MetafounderMMEResult, values)
    return (ids = copy(fit.animal_ids), values = values[(length(fit.group_labels) + 1):end])
end

metafounder_effects(fit::MetafounderMMEResult) = _group_values(fit, fit.mme.animal_effects.values)

function breeding_values(fit::MetafounderMMEResult)
    animals = _animal_values(fit, fit.mme.animal_effects.values)
    return BreedingValues(animals.ids, animals.values)
end

function prediction_error_variance(fit::MetafounderMMEResult; method = :auto)
    return _animal_values(fit, prediction_error_variance(fit.mme; method).values)
end

function reliability(fit::MetafounderMMEResult; method = :auto)
    return _animal_values(fit, reliability(fit.mme; method).values)
end

function fit_diagnostics(fit::MetafounderMMEResult)
    return merge(fit_diagnostics(fit.mme),
                 (target = :metafounder, n_metafounders = length(fit.group_labels),
                  gamma_source = :supplied))
end

function result_payload(fit::MetafounderMMEResult; method = :auto)
    # Compute the joint PEV once. Each level has its own prior variance,
    # including groups with Gamma[g,g] below one and inbred animals.
    mme = fit.mme
    pev = prediction_error_variance(mme; method)
    rel = _reliability_from_pev(mme.spec, mme.sigma_a2, pev, method)
    m, n = length(fit.group_labels), length(fit.animal_ids)
    return (
        kind = :metafounder,
        n_metafounders = m,
        group_labels = copy(fit.group_labels),
        row_kind = [fill(:metafounder, m); fill(:animal, n)],
        Gamma = gamma_matrix(fit),
        fixed_effects = fixed_effects(fit),
        variance_components = variance_components(fit),
        heritability = heritability(fit),
        predictions = fitted_values(fit),
        breeding_values = _animal_values(fit, mme.animal_effects.values),
        prediction_error_variance = _animal_values(fit, pev.values),
        reliability = _animal_values(fit, rel.values),
        metafounder_effects = metafounder_effects(fit),
        metafounder_prediction_error_variance = _group_values(fit, pev.values),
        metafounder_reliability = _group_values(fit, rel.values),
        diagnostics = fit_diagnostics(fit),
    )
end
