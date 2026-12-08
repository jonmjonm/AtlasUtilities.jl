# weights.jl -- what an atlas's map weights mean: plain (linear) weights, or log weights.
#
# A sampler that weights its maps by importance (CycleWalk's annealed importance sampling and annealed SMC)
# records each map's natural-log weight, and says so with the atlas parameter `"map weights" => "logarithmic"`.
# A log weight of 0 is a weight of 1 and a negative one is fine. Histograms weigh each map by
# `exp(logw - shift)`, the shift being the largest log weight, found in one pass (see `linearWeights!`). An atlas
# without the parameter has linear weights (every ordinary MCMC atlas, each map weighing 1), as does one that
# says `"map weights" => "linear"`.
#
# Atlases written before the parameter existed do not say; `log_weights = true` (`--log-weights`) reads their
# weights as log weights.

"The atlas parameter that says what the map weights are."
const MAP_WEIGHTS_KEY = "map weights"

"The name of the histogram of a log-weighted atlas's log weights (and of their column in per-map CSVs)."
const LOG_WEIGHT_FIELD = "log_map_weight"

"""
    mapWeightScale(atlas; log_weights = false, caller = "mapWeightScale") -> Symbol

How the map weights of `atlas` (an open atlas) are recorded: `:log` when its `"map weights"` parameter is
`"logarithmic"`, `:linear` when it is `"linear"` or absent. `log_weights = true` reads an atlas without the
parameter as `:log` (for log-weighted atlases written before it existed). Errors on any other value of the
parameter, and when `log_weights` contradicts an atlas that says its weights are linear. `caller` starts the
error messages.
"""
function mapWeightScale(atlas; log_weights::Bool = false, caller::AbstractString = "mapWeightScale")
    param = atlas.atlasParam
    v = param isa AbstractDict ? get(param, MAP_WEIGHTS_KEY, nothing) : nothing
    v === nothing && return log_weights ? :log : :linear
    v == "logarithmic" && return :log
    if v == "linear"
        log_weights && error("$caller: log_weights = true, but the atlas says its map weights are linear " *
                             "(\"$MAP_WEIGHTS_KEY\" = \"linear\").")
        return :linear
    end
    error("$caller: the atlas parameter \"$MAP_WEIGHTS_KEY\" is $(repr(v)); expected \"logarithmic\" or " *
          "\"linear\".")
end

"""
    recordedWeight(m, scale; caller) -> Float64

Map `m`'s weight as the atlas records it, checked: under `scale = :linear` a finite, nonnegative weight; under
`:log` a log weight, a number below `Inf`. Errors name the map; `caller` starts them.
"""
function recordedWeight(m, scale::Symbol; caller::AbstractString)
    w = Float64(m.weight)
    if scale === :log
        (isnan(w) || w == Inf) &&
            error("$caller: map \"$(m.name)\" has log weight $(m.weight); log weights must be numbers below Inf.")
    else
        (isfinite(w) && w >= 0) ||
            error("$caller: map \"$(m.name)\" has weight $(m.weight); map weights must be finite and nonnegative.")
    end
    return w
end

"""
    WeightShift(scale)

The running state that turns recorded map weights into the weights histograms are fed (see
[`linearWeights!`](@ref)): the `scale`, the `shift` (the largest log weight so far, `-Inf` before any), and the
total of the weights fed, relative to the shift.
"""
mutable struct WeightShift
    scale::Symbol
    shift::Float64
    total::Float64
end
WeightShift(scale::Symbol) = WeightShift(scale, scale === :log ? -Inf : 0.0, 0.0)

"""
    linearWeights!(state, ws, hists) -> Vector{Float64}

The weights to feed histograms for a batch of maps whose recorded weights are `ws`. Linear weights are returned as
they are. Log weights become `exp(logw - shift)`, `shift` being the largest log weight so far: when the batch holds
a larger one, everything already in `hists` (a vector of `StreamingHistogram`s or vectors of them) is first scaled
by `exp(old shift - new shift)` with `scaleWeights!`, so every weight fed stays at most 1.
"""
function linearWeights!(state::WeightShift, ws::AbstractVector{Float64}, hists)
    if state.scale === :linear
        state.total += sum(ws; init = 0.0)
        return ws
    end
    top = maximum(ws; init = -Inf)
    if top > state.shift
        if isfinite(state.shift)
            c = exp(state.shift - top)
            for h in hists
                h isa StreamingHistogram ? scaleWeights!(h, c) : foreach(oh -> scaleWeights!(oh, c), h)
            end
            state.total *= c
        end
        state.shift = top
    end
    lin = exp.(ws .- state.shift)
    state.total += sum(lin; init = 0.0)
    return lin
end

"""
    MapWeights

What [`mapDataHistograms`](@ref) reports about the weights of the maps it read: `scale` (`:linear` or `:log`, see
[`mapWeightScale`](@ref)), `nmaps`, and `log_total_weight`, the log of their total weight, `log Σ exp(logw)` for log
weights (computed without overflow), `log Σ w` for linear ones. `shift` is what the log weights were shifted by
before they were exponentiated (the largest of them; 0 for linear weights): a histogram's `totalweight` times
`exp(shift)` is its true total weight. `log_mean_weight(w)` is `log_total_weight - log(nmaps)`, which for annealed
importance sampling estimates `log(Z_target / Z_base)`.
"""
struct MapWeights
    scale::Symbol
    nmaps::Int
    shift::Float64
    log_total_weight::Float64
end
MapWeights(state::WeightShift, nmaps::Int) =
    MapWeights(state.scale, nmaps, state.scale === :log ? state.shift : 0.0,
               (state.scale === :log ? state.shift : 0.0) + log(state.total))

"`log_total_weight - log(nmaps)`: the log of the maps' mean weight."
log_mean_weight(w::MapWeights) = w.log_total_weight - log(w.nmaps)

"""
    estimatesLogZ(atlas) -> Bool

Whether the atlas (open) comes from annealed importance sampling, whose mean map weight estimates
`Z_target / Z_base` (its `"chain.run"` parameter names it). Annealed SMC's map weights do not: they are the weights
since its last resampling.
"""
function estimatesLogZ(atlas)
    p = atlas.atlasParam
    p isa AbstractDict || return false
    return occursin("annealed importance sampling", string(get(p, "chain.run", "")))
end

"The atlas parameter in which a run records its own estimate of `log(Z_target / Z_base)`."
const LOG_Z_KEY = "chain.logZ"

"""
    recordedLogZ(atlas) -> Union{Float64, Nothing}

The estimate of `log(Z_target / Z_base)` the run that wrote `atlas` (open) recorded in its `"chain.logZ"`
parameter, or `nothing` when it recorded none. CycleWalk's annealed SMC records it: its map weights are the
weights since the last resampling, so the estimate cannot be read off them.
"""
function recordedLogZ(atlas)
    p = atlas.atlasParam
    p isa AbstractDict || return nothing
    v = get(p, LOG_Z_KEY, nothing)
    v isa Real || return nothing
    return Float64(v)
end
