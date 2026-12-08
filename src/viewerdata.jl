# viewerdata.jl -- turning an atlas's maps into what the viewer draws: one district number per geometry row.
#
# Two steps per map. `resolveMap` (independent for each map, so run in parallel) looks every node key up in the
# geometry: a key may name one row, every row of a county, ... `encodeMap!` (in map order) renumbers the districts
# to agree with the maps already shown (relabel.jl's Hungarian matching) and packs the numbers into bytes.

"How a map's node keys matched the geometry; see [`resolveMap`](@ref)."
struct MapMatch
    exact::Int                       # keys, by how they matched
    joined::Int
    coarse::Int
    unmatched::Vector{Tuple{Vararg{String}}}
    uncovered::Int                   # rows no key names (drawn grey)
    overlapping::Int                 # rows named by two keys of the map; the finer one wins
end

"A map looked up in a geometry: `labels[r]` is row `r`'s district, 0 where the map does not name the row."
struct ResolvedMap
    name::String
    weight::Float64
    data::Dict{String,Any}
    labels::Vector{Int}
    match::MapMatch
end

"""
    resolveMap(geometry, map) -> ResolvedMap

Look up the node keys of `map` in `geometry` (see [`ViewerGeometry`](@ref)). Where two keys of a map name the same
row (a v1 atlas can hold both a county and one of its precincts), the finer key wins. Thread safe.
"""
function resolveMap(g::ViewerGeometry, m)
    n = nrows(g)
    labels, level = zeros(Int, n), zeros(Int, n)
    exact = joined = coarse = 0
    unmatched = Tuple{Vararg{String}}[]
    overlapping = Set{Int}()
    for (key, district) in m.districting
        1 <= district <= typemax(UInt16) ||
            error("map \"$(m.name)\" puts node $(nodeIdString(key)) in district $district; districts are numbered " *
                  "from 1.")
        found = get(g.lookup, key, nothing)
        if found === nothing
            push!(unmatched, key)
            continue
        end
        found.kind === :exact ? (exact += 1) : found.kind === :joined ? (joined += 1) : (coarse += 1)
        for r in found.rows
            level[r] == 0 || push!(overlapping, r)
            # Of two keys at the same level, the smaller district: any rule that does not depend on Dict order.
            if found.level > level[r] || (found.level == level[r] && district < labels[r])
                labels[r], level[r] = district, found.level
            end
        end
    end
    match = MapMatch(exact, joined, coarse, unmatched, count(==(0), labels), length(overlapping))
    data = m.data isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in m.data) : Dict{String,Any}()
    return ResolvedMap(m.name, Float64(m.weight), data, labels, match)
end

"""
    MatchReport

How the keys of the maps read matched the geometry, summed over the maps: keys by kind (`exact`, `joined`,
`coarse`, `unmatched`), the numbers of maps with unmatched keys, uncovered rows and overlapping keys, and up to
five unmatched keys as examples.
"""
mutable struct MatchReport
    maps::Int
    exact::Int
    joined::Int
    coarse::Int
    unmatched::Int
    maps_with_unmatched::Int
    maps_with_uncovered::Int
    maps_with_overlap::Int
    max_uncovered::Int
    examples::Vector{String}
end
MatchReport() = MatchReport(0, 0, 0, 0, 0, 0, 0, 0, 0, String[])

function record!(r::MatchReport, m::MapMatch)
    r.maps += 1
    r.exact += m.exact; r.joined += m.joined; r.coarse += m.coarse
    r.unmatched += length(m.unmatched)
    r.maps_with_unmatched += !isempty(m.unmatched)
    r.maps_with_uncovered += m.uncovered > 0
    r.maps_with_overlap += m.overlapping > 0
    r.max_uncovered = max(r.max_uncovered, m.uncovered)
    for key in m.unmatched
        length(r.examples) >= 5 && break
        s = nodeIdString(key)
        s in r.examples || push!(r.examples, s)
    end
    return r
end

"Whether every key matched, every row was covered and no keys overlapped."
isclean(r::MatchReport) = r.unmatched == 0 && r.maps_with_uncovered == 0 && r.maps_with_overlap == 0

function Base.show(io::IO, ::MIME"text/plain", r::MatchReport)
    print(io, "node keys over $(r.maps) maps: $(r.exact) exact, $(r.joined) joined, $(r.coarse) whole-region, ",
          "$(r.unmatched) unmatched")
    r.unmatched > 0 && print(io, "\n  unmatched keys in $(r.maps_with_unmatched) maps, e.g. ", join(r.examples, ", "))
    r.maps_with_uncovered > 0 && print(io, "\n  rows no key names in $(r.maps_with_uncovered) maps (at most ",
                                       "$(r.max_uncovered) rows in a map; drawn grey)")
    r.maps_with_overlap > 0 && print(io, "\n  keys naming the same rows in $(r.maps_with_overlap) maps ",
                                     "(the finer key wins)")
end

"""
    ViewerEncoder(geometry, districts; align = :previous, population = nothing)

The running state of encoding the maps of an atlas with `districts` districts, in order (see [`encodeMap!`](@ref)).
`align` chooses what each map's district numbers are matched to: the previous map (`:previous`), the first one
(`:first`), or nothing (`:none`, numbers as stored). `population`, per geometry row, weighs the matching.
"""
mutable struct ViewerEncoder
    geometry::ViewerGeometry
    districts::Int
    align::Symbol
    population::Union{Nothing,Vector{Int}}
    ref::Union{Nothing,Vector{Int}}
    report::MatchReport
end

function ViewerEncoder(g::ViewerGeometry, districts::Integer; align::Symbol = :previous, population = nothing)
    align in (:previous, :first, :none) || error("align must be :previous, :first or :none, not $(repr(align)).")
    1 <= districts <= typemax(UInt16) || error("an atlas with $districts districts cannot be shown.")
    return ViewerEncoder(g, Int(districts), align, population, nothing, MatchReport())
end

"Bytes per row of an encoded map: 1, or 2 (little endian) for more than 255 districts."
bytesPerRow(districts::Integer) = districts <= typemax(UInt8) ? 1 : 2

"The permutation that renumbers `labels` to agree best with `ref`, over the rows both cover."
function alignment(ref::Vector{Int}, labels::Vector{Int}, d::Int, population)
    O = zeros(Int, d, d)
    for r in eachindex(ref, labels)
        (ref[r] == 0 || labels[r] == 0) && continue
        O[ref[r], labels[r]] += population === nothing ? 1 : population[r]
    end
    return permutationFromConfusion(O, d)
end

"""
    permuteDistrictData(data, σ) -> Dict

`data` with every vector of one number per district (length `length(σ)`) reordered to the new district numbers.
"""
function permuteDistrictData(data::Dict{String,Any}, σ::Vector{Int})
    return Dict{String,Any}(k => perDistrict(v, length(σ)) ? v[invperm(σ)] : v for (k, v) in data)
end
perDistrict(v, d) = v isa AbstractVector && length(v) == d && all(x -> x isa Union{Real,Nothing}, v)

"""
    encodeMap!(encoder, resolved) -> (bytes, metadata)

The next map, renumbered as `encoder.align` says: `bytes` holds one district number per geometry row (0 for a row
the map does not name) and `metadata` is `(; name, weight, data, districts)`, with per-district data renumbered
too. Call it
on the maps in the order they are shown.
"""
function encodeMap!(e::ViewerEncoder, m::ResolvedMap)
    d = e.districts
    all(<=(d), m.labels) || error("map \"$(m.name)\" has a district numbered above the atlas's $d districts.")
    labels, data = m.labels, m.data
    if e.align !== :none
        if e.ref !== nothing
            σ = alignment(e.ref, labels, d, e.population)
            labels = Int[l == 0 ? 0 : σ[l] for l in labels]
            data = permuteDistrictData(data, σ)
        end
        (e.ref === nothing || e.align === :previous) && (e.ref = labels)
    end
    record!(e.report, m.match)
    bytes = bytesPerRow(d) == 1 ? UInt8.(labels) : collect(reinterpret(UInt8, htol.(UInt16.(labels))))
    return bytes, (; name = m.name, weight = m.weight, data, districts = d)
end

"The population of every geometry row, from a node-link JSON whose nodes carry the key columns and `attr`."
function rowPopulation(g::ViewerGeometry, file::AbstractString, attr::AbstractString)
    pop = loadPopulation(file, g.columns, attr)
    return Int[get(() -> error("population_file \"$file\" has no node " * join(k, ":") * "."), pop, Tuple(k))
               for k in g.keys]
end

"Why no key of the first map matched: what the atlas calls its nodes against what the geometry calls its rows."
function noMatchError(g::ViewerGeometry, m::ResolvedMap, caller)
    atlasKeys = join(first(sort!(nodeIdString.(m.match.unmatched)), 3), ", ")
    rows = join((join(k, ":") for k in first(g.keys, 3)), ", ")
    error("$caller: no node of the atlas matches the geometry. The atlas has nodes like $atlasKeys; the geometry, " *
          "keyed by $(join(g.columns, ",")), has $rows. Check key = (and key_join =).")
end

"""
    encodeAtlas(f, atlas, geometry; select = 1:typemax(Int), align = :previous, population_file = nothing,
                population_attr = nothing, cores = Threads.nthreads(), caller = "encodeAtlas") -> ViewerEncoder

Read the maps of the atlas at `atlas` (format v1 or v2) whose numbers (counted from 1) are in the range `select`,
in order, and call `f(bytes, metadata)` on each (see [`encodeMap!`](@ref)). Maps not selected are not parsed. The
selected ones are parsed and their keys looked up on `cores` tasks. Returns the encoder, whose `report` says how
the keys matched, and sets `counted[]` to the number of maps read from the file. Errors when no map is selected, or no key of the first one matches the geometry.
"""
function encodeAtlas(f, atlas::AbstractString, g::ViewerGeometry; select::AbstractRange{Int} = 1:typemax(Int),
                     align::Symbol = :previous, population_file::OptString = nothing,
                     population_attr::OptString = nothing, cores::Int = Threads.nthreads(),
                     caller::AbstractString = "encodeAtlas", counted::Ref{Int} = Ref(0))
    population = nothing
    if isgiven(population_file)
        isgiven(population_attr) || error("$caller: population_file = needs population_attr =, the attribute name.")
        population = rowPopulation(g, population_file, population_attr)
    end
    io = smartOpen(String(atlas), "r")
    a = try
        openAtlas(io)
    catch
        close(io)
        rethrow()
    end
    try
        districts = get(a.atlasParam, "districts", nothing)
        mpt, wt = a.mapParamType, a.weightType
        encoder = nothing
        k = 0                                            # maps read from the file
        stop = isempty(select) ? 0 : last(select)
        while k < stop && !eof(a)
            lines, numbers = String[], Int[]
            while length(lines) < BATCH && k < stop && !eof(a)
                line = readline(a.io)
                k += 1
                k in select && (push!(lines, line); push!(numbers, k))
            end
            n = length(lines)
            n == 0 && continue
            resolved = Vector{Any}(undef, n)             # a ResolvedMap, or the error it raised
            parallelDo!(n, cores) do i
                resolved[i] = try
                    resolveMap(g, parseMap(lines[i], mpt, wt))
                catch e
                    CapturedError(locateMapError(e, String(atlas), numbers[i]))
                end
                yield()                                  # for a server answering while this reads
            end
            for r in resolved                            # in order, so a failure keeps the maps before it
                raiseCaptured(r)
                if encoder === nothing
                    r.match.exact + r.match.joined + r.match.coarse > 0 || noMatchError(g, r, caller)
                    d = districts === nothing ? maximum(r.labels) : Int(districts)
                    encoder = ViewerEncoder(g, d; align, population)
                end
                f(encodeMap!(encoder, r)...)
            end
        end
        counted[] = k
        encoder === nothing && error("$caller: no map of $atlas was selected.")
        return encoder
    finally
        close(a)
    end
end
