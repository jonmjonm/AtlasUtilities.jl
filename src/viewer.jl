# viewer.jl -- writing the static map viewer (`writeAtlasViewer`, `mapatlas view`): one self-contained HTML file
# holding the page (src/viewer/), the geometry and every map shown. The page and what goes in it are shared with
# the live viewer (serve.jl).

const VIEWER_DIR = joinpath(@__DIR__, "viewer")
function viewerAsset(name)
    path = joinpath(VIEWER_DIR, name)
    include_dependency(path)
    return read(path, String)
end
const VIEWER_HTML = viewerAsset("viewer.html")
const VIEWER_CSS = viewerAsset("viewer.css")
const VIEWER_JS = viewerAsset("viewer.js")

"JSON that may sit inside a `<script>` element: `<` (only ever inside a string) is written as an escape."
scriptJSON(x) = replace(JSON.json(x), "<" => "\\u003c")

htmlEscape(s) = replace(s, "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;")

"""
    geometryJSON(geometry) -> String

The geometry as the page reads it: the size, a label per row, per row its rings and the county lines, each ring or
line a flat list `x1, y1, x2, y2, ...` in screen units.
"""
function geometryJSON(g::ViewerGeometry)
    flat(points) = [round(Float64(c); digits = 2) for p in points for c in p]
    return scriptJSON((; width = g.width, height = g.height, labels = [join(k, " ") for k in g.keys],
                       rings = [[flat(r) for r in row] for row in g.outlines], lines = map(flat, g.county_lines)))
end

const BASE64_DIGITS = codeunits("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

"`bytes` in base 64 (a few lines, rather than a dependency)."
function base64(bytes::Vector{UInt8})
    n = length(bytes)
    out = fill(UInt8('='), 4 * cld(n, 3))
    o = 0
    for i in 1:3:n
        b = (UInt32(bytes[i]) << 16) | (i < n ? UInt32(bytes[i + 1]) << 8 : 0x0) |
            (i + 1 < n ? UInt32(bytes[i + 2]) : 0x0)
        for (j, shift) in enumerate((18, 12, 6, 0))
            j <= min(n - i, 2) + 2 && (out[o + j] = BASE64_DIGITS[((b >> shift) & 0x3f) + 1])
        end
        o += 4
    end
    return String(out)
end

# What a map's data may hold in the page: single values, and one number per district.
jsonValue(v::Union{Bool,Integer,AbstractString,Nothing}) = v
jsonValue(v::AbstractFloat) = isfinite(v) ? round(Float64(v); sigdigits = 7) : nothing
jsonValue(::Missing) = nothing

"""
    pageMetadata(metadata, districts, skipped) -> NamedTuple

A map's metadata as the page reads it: `name`, `weight` and `data` holding the single values and the per-district
vectors. The names of other fields are added to `skipped`.
"""
function pageMetadata(m, districts::Int, skipped::Set{String})
    data = Dict{String,Any}()
    for (k, v) in m.data
        if v isa Union{Real,AbstractString,Nothing,Missing}
            data[k] = jsonValue(v)
        elseif perDistrict(v, districts)
            data[k] = map(jsonValue, v)
        else
            push!(skipped, k)
        end
    end
    return (; name = m.name, weight = isfinite(m.weight) ? m.weight : string(m.weight), data)
end

"""
    ViewerSummary

What [`writeAtlasViewer`](@ref) wrote: the file `path` and its size `bytes`; `maps` shown of the atlas's
`atlas_maps`, every `stride`-th one (`thinned` when that is more than asked for, to stay within `max_maps`); the
geometry `rows` and the `districts`; the `report` of how node keys matched (a `MatchReport`); and the names of
`skipped_fields`, map data that is neither a single value nor one number per district.
"""
struct ViewerSummary
    path::String
    bytes::Int
    maps::Int
    atlas_maps::Int
    stride::Int
    thinned::Bool
    rows::Int
    districts::Int
    report::MatchReport
    skipped_fields::Vector{String}
end

"A size in bytes for a person: `7.4 MB`."
megabytes(n) = n < 1_000_000 ? "$(max(1, round(Int, n / 1000))) kB" : "$(round(n / 1e6; digits = 1)) MB"

function Base.show(io::IO, ::MIME"text/plain", s::ViewerSummary)
    print(io, "wrote $(s.path) ($(megabytes(s.bytes))): $(s.maps) of $(s.atlas_maps) maps")
    s.stride > 1 && print(io, " (every $(s.stride))")
    print(io, ", $(s.rows) units, $(s.districts) districts")
    s.thinned && print(io, "\nthinned to stay within max_maps; give every or a range, or max_maps = 0, to change that")
    isclean(s.report) || (print(io, "\n"); show(io, MIME"text/plain"(), s.report))
    isempty(s.skipped_fields) || print(io, "\nmap data left out (not one value, or one number per district): ",
                                       join(s.skipped_fields, ", "))
end

"The number of maps in the atlas at `path` (its lines after the header)."
function countMaps(path::AbstractString)
    io = smartOpen(String(path), "r")
    try
        return max(0, countlines(io) - HEADER_LINES)
    finally
        close(io)
    end
end

"""
    selectMaps(total; every = 1, range = nothing, max_maps = 20_000) -> (select, thinned)

The numbers of the maps to show out of `total`: every `every`-th one in `range` (default all), with the step raised
(`thinned`) as far as needed to show at most `max_maps` (0: no limit).
"""
function selectMaps(total::Int; every::Integer = 1, range = nothing, max_maps::Integer = 20_000,
                    caller = "writeAtlasViewer")
    every >= 1 || error("$caller: every = $every must be >= 1.")
    max_maps >= 0 || error("$caller: max_maps = $max_maps must be >= 0.")
    total > 0 || error("$caller: the atlas holds no maps.")
    lo, hi = range === nothing ? (1, total) : (max(1, first(range)), min(total, last(range)))
    lo <= hi || error("$caller: range = $(first(range)):$(last(range)) holds none of the atlas's $total maps.")
    stride = Int(every)
    max_maps > 0 && (stride = max(stride, cld(hi - lo + 1, Int(max_maps))))
    return lo:stride:hi, stride > every
end

"The page, holding `config` and the geometry `shapes`, and the packed maps and metadata (empty when served)."
function viewerPage(title::AbstractString, config, shapes, maps, meta)
    return replace(VIEWER_HTML, "__TITLE__" => htmlEscape(title), "__CSS__" => VIEWER_CSS, "__JS__" => VIEWER_JS,
                   "__CONFIG__" => scriptJSON(config), "__GEOMETRY__" => shapes, "__MAPS__" => maps,
                   "__META__" => meta)
end

"Check the inputs of a viewer and return its geometry, loading it if `geometry` is a path."
function viewerInputs(atlas, geometry; key, county_column, key_join, align, caller)
    align in (:previous, :first, :none) || error("$caller: align = $(repr(align)) must be previous, first or none.")
    isfile(atlas) || error("$caller: \"$atlas\" does not exist.")
    geometry isa ViewerGeometry && return geometry
    isgiven(key) && return loadViewerGeometry(geometry; key, county_column, key_join)
    recorded = join(atlasLevels(atlas), ",")
    isempty(recorded) && error("$caller: key = is needed, naming the column(s) of the geometry that match the atlas: " *
                               "the atlas does not record its \"$LEVELS_KEY\".")
    try
        return loadViewerGeometry(geometry; key = recorded, county_column, key_join)
    catch e
        # The geometry may name these columns differently from the graph the atlas was made on.
        e isa ErrorException && startswith(e.msg, "loadViewerGeometry: key = ") || rethrow()
        error(e.msg, " The atlas records its key columns as \"", recorded, "\"; pass key = with the geometry's names " *
              "for them.")
    end
end

"""
    writeAtlasViewer(atlas, geometry, out; key = nothing, every = 1, range = nothing, max_maps = 20_000,
                     align = :previous, county_column = nothing, key_join = "_", title = nothing,
                     population_file = nothing, population_attr = nothing, cores = Threads.nthreads(),
                     progress = false, keep_partial = false, starting = nothing) -> ViewerSummary

Write `out`, a self-contained HTML page that shows the maps of the atlas `atlas` one at a time, stepped with the
keyboard (press `?` in the page for the keys). Opening it needs a web browser only.

`geometry` is a shapefile or a node-link graph with positions, read with [`loadViewerGeometry`](@ref) using `key`
`county_column` and `key_join`; or a [`ViewerGeometry`](@ref) already loaded. Without `key`, the geometry's columns are taken to have the names the atlas
records as its `"levels in graph"`; give it if they differ, or if the atlas does not record them.

The maps shown are every `every`-th one of `range` (all by default). The step is raised as needed to show at most
`max_maps` (0: no limit). District numbers are matched with the Hungarian algorithm to the previous map shown
(`align = :previous`), to the first one (`:first`) or left as stored (`:none`); `population_file` and
`population_attr` weigh the matching by population, as in [`relabelAtlas`](@ref).

`starting`, if given, is called once before the maps are read through, with
`(; maps, atlas_maps, stride, estimated_bytes)`. `out` is written under a temporary name and moved into place when
complete; with `keep_partial`, a run that fails on a damaged map keeps a page of the maps before it as
`out.incomplete.html`.
"""
function writeAtlasViewer(atlas::AbstractString, geometry::Union{AbstractString,ViewerGeometry}, out::AbstractString;
                          key::OptString = nothing, every::Integer = 1, range = nothing, max_maps::Integer = 20_000,
                          align::Symbol = :previous, county_column = nothing, key_join::AbstractString = "_",
                          title = nothing, population_file::OptString = nothing,
                          population_attr::OptString = nothing, cores::Int = Threads.nthreads(),
                          progress::Bool = false, keep_partial::Bool = false, starting = nothing)
    caller = "writeAtlasViewer"
    for input in (atlas, geometry)
        input isa AbstractString && ispath(out) && ispath(input) && samefile(out, input) &&
            error("$caller: the output $out is the input $input.")
    end
    g = viewerInputs(atlas, geometry; key, county_column, key_join, align, caller)
    total = countMaps(atlas)
    select, thinned = selectMaps(total; every, range, max_maps, caller)
    scale = openAtlas(a -> mapWeightScale(a; caller), String(atlas))
    shapes = geometryJSON(g)

    return writeReplacing(String(out); keep_partial, input = String(atlas), caller) do tmp
        mktempdir() do dir
            mapsFile, metaFile = joinpath(dir, "maps.gz"), joinpath(dir, "meta.gz")
            skipped = Set{String}()
            shown, districts = 0, 0
            encoder = nothing
            bar = progress ? Progress(length(select); desc = "Reading maps:") : nothing
            mapsIO, metaIO = smartOpen(mapsFile, "w"), smartOpen(metaFile, "w")
            function assemble()
                config = (; mode = "embedded", total = shown, atlasMaps = total, first = first(select),
                          stride = step(select), rows = nrows(g), districts, bytesPerRow = bytesPerRow(districts),
                          weights = string(scale), align = string(align), colors = districtColors(districts))
                name = title === nothing ? basename(atlas) : String(title)
                write(tmp, viewerPage(name, config, shapes, base64(read(mapsFile)), base64(read(metaFile))))
            end
            try
                encoder = encodeAtlas(atlas, g; select, align, population_file, population_attr, cores,
                                      caller) do bytes, m
                    districts = m.districts
                    line = scriptJSON(pageMetadata(m, districts, skipped))
                    if shown == 0 && starting !== nothing
                        # Compressed, a map's bytes shrink to about a fifth and its data to about a third.
                        per = 0.2 * length(bytes) + 0.35 * sizeof(line)
                        estimate = sizeof(shapes) + sizeof(VIEWER_JS) + round(Int, 4 / 3 * per * length(select))
                        starting((; maps = length(select), atlas_maps = total, stride = step(select),
                                  estimated_bytes = estimate))
                    end
                    write(mapsIO, bytes)
                    println(metaIO, line)
                    shown += 1
                    bar === nothing || next!(bar)
                end
            catch
                close(mapsIO)
                close(metaIO)
                keep_partial && shown > 0 && assemble()
                rethrow()
            end
            close(mapsIO)
            close(metaIO)
            assemble()
            return ViewerSummary(String(out), filesize(tmp), shown, total, step(select), thinned, nrows(g), districts,
                                 encoder.report, sort!(collect(skipped)))
        end
    end
end
