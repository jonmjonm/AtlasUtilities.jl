# keycolumns.jl -- the columns an atlas's districting keys use: read from its header, or given by the caller.

"A keyword that names a file or a column, or is not given (`nothing`; an empty string counts as not given too)."
const OptString = Union{Nothing,AbstractString}

"A keyword that names one column or several (a vector), or is not given, as for [`OptString`](@ref)."
const OptColumns = Union{OptString,AbstractVector{<:AbstractString}}

"Whether an [`OptString`](@ref) or [`OptColumns`](@ref) keyword was given."
isgiven(x) = x !== nothing && !isempty(x)

"The atlas param that names the columns its districting keys use, coarsest first."
const LEVELS_KEY = "levels in graph"

"""
    atlasLevels(path::AbstractString) -> Vector{String}
    atlasLevels(atlasParam::AbstractDict) -> Vector{String}

The key columns the atlas at `path` records in its header (`LEVELS_KEY`), or none if it does not: those CycleWalk
wrote before it recorded them. Reads no maps. The second form takes the header's parameters, already read.
"""
atlasLevels(path::AbstractString) = openAtlas(a -> atlasLevels(a.atlasParam), String(path))

function atlasLevels(atlasParam::AbstractDict)
    levels = get(atlasParam, LEVELS_KEY, nothing)
    levels === nothing && return String[]
    return levels isa AbstractString ? [String(levels)] : String.(levels)
end

"""
    chooseLevels(given::OptColumns, recorded) -> Vector{String}

The key columns to use: the ones `given`, with a warning if the atlas records others (`recorded`, see
[`atlasLevels`](@ref)), or without any the recorded ones. Empty if there are neither.
"""
function chooseLevels(given::OptColumns, recorded::Vector{String})
    isgiven(given) || return recorded
    levels = given isa AbstractString ? [String(given)] : String.(given)
    isempty(recorded) || levels == recorded ||
        @warn "Using the key columns given, $(join(levels, ", ")); the atlas records its \"$LEVELS_KEY\" as " *
              "$(join(recorded, ", "))."
    return levels
end

"""
    graphLevels(atlasParam, node_col::OptColumns, caller) -> Vector{String}

The key columns with which to read a graph given for an atlas with parameters `atlasParam` (see
[`chooseLevels`](@ref)); an error, starting with `caller`, if there are none or one is empty.
"""
function graphLevels(atlasParam, node_col::OptColumns, caller::AbstractString)
    levels = chooseLevels(node_col, atlasLevels(atlasParam))
    isempty(levels) && error("$caller: the atlas does not record its \"$LEVELS_KEY\", the graph columns its node keys " *
                             "use; pass node_col = <column>.")
    any(isempty, levels) && error("$caller: node_col = $(repr(levels)) names an empty column.")
    return levels
end
