# render.jl -- looking at maps from Julia, without an atlas file: district numbers per geometry row
# (`districtsByRow`), a picture of one map (`mapSVG`) and the interactive viewer for maps in memory (`viewMaps`,
# `writeAtlasViewer(maps, ...)`). Also the district colors, which the viewer page is sent so that it and `mapSVG`
# agree.

# The colors of up to 20 districts; district d always has the d-th.
const PALETTE = ["#4e79a7", "#f28e2b", "#59a14f", "#e15759", "#b07aa1", "#76b7b2", "#edc948", "#ff9da7", "#9c755f",
                 "#1f9e9e", "#a0cbe8", "#ffbe7d", "#8cd17d", "#6050c0", "#f080f0", "#d03080", "#507050", "#30e0c0",
                 "#908030", "#6090f0"]
const UNKNOWN_COLOR = "#e4e4e4"                       # a row no key of the map names

"`#rrggbb` for a hue in degrees and a saturation and lightness between 0 and 1."
function hslColor(h, s, l)
    channel(n) = (k = mod(n + h / 30, 12); l - s * min(l, 1 - l) * clamp(min(k - 3, 9 - k), -1, 1))
    return "#" * join(string(round(Int, 255 * channel(n)); base = 16, pad = 2) for n in (0, 8, 4))
end

"The colors of districts `1:districts`: the palette, or golden-angle hues when there are more than it holds."
function districtColors(districts::Integer)
    districts <= length(PALETTE) && return PALETTE[1:districts]
    return [hslColor(mod((d - 1) * 137.508, 360), 0.62, isodd(d) ? 0.48 : 0.68) for d in 1:districts]
end

"A `Map`, or a bare districting (node key => district) as one, named `name`."
asMap(m::AbstractDict, name) = (; name, districting = m, weight = 1.0, data = Dict{String,Any}())
asMap(m, name) = m

"`resolveMap`, erroring when no node of the map is in the geometry."
function resolveKnown(g::ViewerGeometry, m, caller)
    r = resolveMap(g, m)
    r.match.exact + r.match.joined + r.match.coarse > 0 || noMatchError(g, r, caller)
    return r
end

"""
    districtsByRow(geometry, map) -> Vector{Int}

The district of every row of `geometry` (see [`ViewerGeometry`](@ref)) in `map`, an atlas `Map` or its districting:
element `r` belongs to the shape `geometry.outlines[r]`, named `geometry.keys[r]`, and is 0 where the map does not
name it. Node keys are matched as in the viewer: a key may name one row, every row of a county, or the key columns
joined into one string. Errors when none matches.
"""
districtsByRow(g::ViewerGeometry, m) = resolveKnown(g, asMap(m, "map"), "districtsByRow").labels

# ---------------------------------------------------------------------------
# A picture of one map
# ---------------------------------------------------------------------------

"""
    MapSVG

A picture of one map, made by [`mapSVG`](@ref). It shows in notebooks and editors that display SVG, and
`write("map.svg", picture)` saves it.
"""
struct MapSVG
    svg::String
    units::Int
    districts::Int
end

Base.show(io::IO, ::MIME"image/svg+xml", s::MapSVG) = print(io, s.svg)
Base.show(io::IO, s::MapSVG) = print(io, "MapSVG($(s.units) units, $(s.districts) districts)")
Base.write(io::IO, s::MapSVG) = write(io, s.svg)

"A number in an SVG path: two decimals, and no trailing `.0`."
svgNumber(x) = (r = round(Float64(x); digits = 2); isinteger(r) ? string(Int(r)) : string(r))

function svgPath!(io, points; closed::Bool)
    for (k, p) in enumerate(points)
        print(io, k == 1 ? 'M' : 'L', svgNumber(p[1]), ' ', svgNumber(p[2]))
    end
    closed && print(io, 'Z')
end

"""
    mapSVG(geometry, map; width = 800, borders = true, county_lines = true, districts = nothing,
           title = nothing) -> MapSVG

A picture of `map` (an atlas `Map`, or its districting) on `geometry`, `width` pixels wide, colored as the viewer
colors it. `borders` outlines every unit and `county_lines` the counties. `districts` is the number of districts of
the plan (default: the largest in the map), which matters above 20, where the colors depend on it.

District numbers are used as stored. To give two maps agreeing colors, renumber one first with
[`relabelMap`](@ref).
"""
function mapSVG(g::ViewerGeometry, m; width::Real = 800, borders::Bool = true, county_lines::Bool = true,
                districts::Union{Nothing,Integer} = nothing, title = nothing)
    width > 0 || error("mapSVG: width = $width must be > 0.")
    labels = resolveKnown(g, asMap(m, "map"), "mapSVG").labels
    d = districts === nothing ? maximum(labels) : Int(districts)
    d >= maximum(labels) || error("mapSVG: districts = $d, but the map has a district numbered $(maximum(labels)).")
    colors = districtColors(d)
    pixel = g.width / width                          # one pixel in the geometry's units
    io = IOBuffer()
    print(io, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"", svgNumber(width), "\" height=\"",
          svgNumber(g.height / pixel), "\" viewBox=\"0 0 ", svgNumber(g.width), ' ', svgNumber(g.height), "\">\n")
    title === nothing || print(io, "<title>", htmlEscape(string(title)), "</title>\n")
    # One path per district, stroked in its own color so that no seams show between its units.
    for district in sort!(unique(labels))
        color = district == 0 ? UNKNOWN_COLOR : colors[district]
        print(io, "<path fill=\"", color, "\" stroke=\"", color, "\" stroke-width=\"", svgNumber(0.5 * pixel),
              "\" fill-rule=\"evenodd\" d=\"")
        for r in findall(==(district), labels), ring in g.outlines[r]
            svgPath!(io, ring; closed = true)
        end
        print(io, "\"/>\n")
    end
    function lines(shapes, opacity, size; closed)
        print(io, "<path fill=\"none\" stroke=\"#000\" stroke-opacity=\"", opacity, "\" stroke-width=\"",
              svgNumber(size * pixel), "\" stroke-linejoin=\"round\" d=\"")
        foreach(points -> svgPath!(io, points; closed), shapes)
        print(io, "\"/>\n")
    end
    borders && lines(Iterators.flatten(g.outlines), 0.22, 0.6; closed = true)
    county_lines && !isempty(g.county_lines) && lines(g.county_lines, 0.8, 1.3; closed = false)
    print(io, "</svg>\n")
    return MapSVG(String(take!(io)), nrows(g), d)
end

# ---------------------------------------------------------------------------
# The viewer for maps in memory
# ---------------------------------------------------------------------------

"""
    ViewerPage

The interactive viewer holding some maps, made by [`viewMaps`](@ref). In a notebook it shows as a frame of
`height` pixels (click in it before using the keys); `write("view.html", page)` saves it as a web page.
"""
struct ViewerPage
    html::String
    maps::Int
    height::Int
end

Base.show(io::IO, p::ViewerPage) =
    print(io, "ViewerPage($(p.maps) maps): display it in a notebook, or write(\"view.html\", page)")
Base.write(io::IO, p::ViewerPage) = write(io, p.html)
function Base.show(io::IO, ::MIME"text/html", p::ViewerPage)
    source = replace(p.html, "&" => "&amp;", "\"" => "&quot;")
    print(io, "<iframe style=\"width:100%;height:", p.height, "px;border:1px solid #ddd\" ",
          "sandbox=\"allow-scripts allow-downloads\" srcdoc=\"", source, "\"></iframe>")
end

"`bytes` gzipped."
function gzipped(bytes)
    mktempdir() do dir
        path = joinpath(dir, "data.gz")
        io = smartOpen(path, "w")
        write(io, bytes)
        close(io)
        return read(path)
    end
end

"The viewer page of the maps `maps`, and what a `ViewerSummary` needs to know about it."
function pageOfMaps(maps::AbstractVector, g::ViewerGeometry; align::Symbol, title, population_file,
                    population_attr, caller)
    align in (:previous, :first, :none) || error("$caller: align = $(repr(align)) must be previous, first or none.")
    isempty(maps) && error("$caller: there are no maps to show.")
    population = nothing
    if isgiven(population_file)
        isgiven(population_attr) || error("$caller: population_file = needs population_attr =, the attribute name.")
        population = rowPopulation(g, population_file, population_attr)
    end
    resolved = [resolveKnown(g, asMap(m, "map $k"), caller) for (k, m) in enumerate(maps)]
    districts = maximum(r -> maximum(r.labels), resolved)
    encoder = ViewerEncoder(g, districts; align, population)
    bytes, lines, skipped = UInt8[], IOBuffer(), Set{String}()
    for r in resolved
        b, m = encodeMap!(encoder, r)
        append!(bytes, b)
        println(lines, scriptJSON(pageMetadata(m, districts, skipped)))
    end
    n = length(maps)
    config = (; mode = "embedded", total = n, atlasMaps = n, first = 1, stride = 1, rows = nrows(g), districts,
              bytesPerRow = bytesPerRow(districts), weights = "linear", align = string(align),
              colors = districtColors(districts))
    html = viewerPage(title === nothing ? "maps" : string(title), config, geometryJSON(g), base64(gzipped(bytes)),
                      base64(gzipped(take!(lines))))
    return (; html, districts, report = encoder.report, skipped = sort!(collect(skipped)))
end

function memoryGeometry(geometry; key, county_column, key_join, caller)
    geometry isa ViewerGeometry && return geometry
    isgiven(key) || error("$caller: key = is needed, naming the column(s) of the geometry that match the maps.")
    return loadViewerGeometry(geometry; key, county_column, key_join)
end

"""
    viewMaps(maps, geometry; key = nothing, align = :previous, county_column = nothing, key_join = "_",
             title = nothing, population_file = nothing, population_attr = nothing, height = 600) -> ViewerPage

The interactive viewer of [`writeAtlasViewer`](@ref) for maps already in memory: `maps` is a vector of atlas `Map`s
or of districtings. In a notebook the result shows as the viewer itself, `height` pixels tall. `geometry` and the
other keywords are as in `writeAtlasViewer`.
"""
function viewMaps(maps::AbstractVector, geometry::Union{AbstractString,ViewerGeometry}; key::OptString = nothing,
                  align::Symbol = :previous, county_column = nothing, key_join::AbstractString = "_",
                  title = nothing, population_file::OptString = nothing, population_attr::OptString = nothing,
                  height::Integer = 600)
    g = memoryGeometry(geometry; key, county_column, key_join, caller = "viewMaps")
    page = pageOfMaps(maps, g; align, title, population_file, population_attr, caller = "viewMaps")
    return ViewerPage(page.html, length(maps), Int(height))
end

function writeAtlasViewer(maps::AbstractVector, geometry::Union{AbstractString,ViewerGeometry}, out::AbstractString;
                          key::OptString = nothing, align::Symbol = :previous, county_column = nothing,
                          key_join::AbstractString = "_", title = nothing, population_file::OptString = nothing,
                          population_attr::OptString = nothing)
    caller = "writeAtlasViewer"
    g = memoryGeometry(geometry; key, county_column, key_join, caller)
    page = pageOfMaps(maps, g; align, title, population_file, population_attr, caller)
    n = length(maps)
    return writeReplacing(String(out); caller) do tmp
        write(tmp, page.html)
        ViewerSummary(String(out), filesize(tmp), n, n, 1, false, nrows(g), page.districts, page.report, page.skipped)
    end
end
