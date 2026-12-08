# weights.jl -- what an atlas's map weights mean: plain (linear) weights, or log weights.
#
# A sampler that weights its maps by importance (CycleWalk's annealed importance sampling and annealed SMC)
# records each map's natural-log weight, and says so with the atlas parameter `"map weights" => "logarithmic"`.
# A log weight is known only up to a constant added to every weight of the run, so only differences between the
# weights of one atlas mean anything: a log weight of 0 is a weight of 1 and a negative one is fine. An atlas
# without the parameter has linear weights (every ordinary MCMC atlas, each map weighing 1), as does one that
# says `"map weights" => "linear"`.
#
# Atlases written before the parameter existed do not say; `log_weights = true` (`--log-weights`) reads their
# weights as log weights.

"The atlas parameter that says what the map weights are."
const MAP_WEIGHTS_KEY = "map weights"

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
    linearWeight(m, scale, shift; caller) -> Float64

Map `m`'s weight as a linear weight. Under `scale = :linear` that is the recorded weight, which must be finite
and nonnegative. Under `:log` it is `exp(logw - shift)`, where `logw`, the recorded weight, must be a number
below `+Inf`; subtracting `shift` keeps it from overflowing. Errors name the map.
"""
function linearWeight(m, scale::Symbol, shift::Float64; caller::AbstractString)
    w = Float64(m.weight)
    if scale === :log
        (isnan(w) || w == Inf) &&
            error("$caller: map \"$(m.name)\" has log weight $(m.weight); log weights must be numbers below Inf.")
        return exp(w - shift)
    end
    (isfinite(w) && w >= 0) ||
        error("$caller: map \"$(m.name)\" has weight $(m.weight); map weights must be finite and nonnegative.")
    return w
end

"""A log weight more than this far above the shift could overflow the weighted moments (a field value to the
8th power, times the weight), so the run starts over with the largest log weight as the shift."""
const LOG_SHIFT_HEADROOM = 30.0

"""
    maxLogWeight(atlas, burn_in, max_maps, cores; caller) -> Float64

The largest log weight among the maps of the atlas at path `atlas` that a histogram run reads (those after
`burn_in`, at most `max_maps` of them, 0 meaning all).
"""
function maxLogWeight(atlas::String, burn_in::Int, max_maps::Int, cores::Int; caller::AbstractString)
    a = openAtlas(smartOpen(atlas, "r"))
    best = -Inf
    try
        try
            skipMap(a; numSkip = burn_in)
        catch e
            e isa EOFError || rethrow()
        end
        n = 0
        locatingErrors(atlas, () -> burn_in + n + 1) do
            for w in eachMapData(m -> Float64(m.weight), a; max = max_maps == 0 ? typemax(Int) : max_maps,
                                 ntasks = cores)
                isnan(w) && error("$caller: a map has log weight NaN; log weights must be numbers below Inf.")
                best = max(best, w)
                n += 1
            end
        end
    finally
        close(a)
    end
    return best
end
