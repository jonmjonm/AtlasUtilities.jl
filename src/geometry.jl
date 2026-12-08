# geometry.jl -- the shapes the map viewer draws: one outline per row (precinct or graph node), county lines,
# and the lookup from an atlas node key to rows. Plain coordinate types; no geometry or plotting packages.
#
# Coordinates are "screen units": the longer side of the map is `VIEW_SIZE` units, y grows downward (as on an
# HTML canvas).

"The length of the longer side of a viewer map, in screen units."
const VIEW_SIZE = 1600.0

"How far a simplified outline may stray from the original, in screen units (half a pixel at the default size)."
const SIMPLIFY_TOLERANCE = 0.5

const Point = NTuple{2,Float32}
const Ring = Vector{Point}

"""
    KeyMatch

The rows an atlas node key stands for. `level` is how many key columns the key pins down (all of them for an
exact or joined key); a finer key wins over a coarser one covering the same row. `kind` is `:exact` (one part per
key column), `:joined` (the columns joined into one part, `("DAVIDSON_18",)`) or `:coarse` (only the leading
columns, `("ALAMANCE",)`).
"""
struct KeyMatch
    rows::Vector{Int}
    level::Int
    kind::Symbol
end

"""
    ViewerGeometry

The geometry of a map viewer, made by [`loadViewerGeometry`](@ref). Fields:

- `columns`: the key columns, coarsest first (for example `["county", "prec_id"]`);
- `keys`: per row, the values of those columns;
- `outlines`: per row, its rings (outer boundaries and holes; draw with the even-odd rule);
- `county_lines`: polylines along county borders and the outer outline (empty without a county column);
- `width`, `height`: the size of the map in screen units;
- `lookup`: from an atlas node key (a tuple of strings) to the rows it stands for.
"""
struct ViewerGeometry
    columns::Vector{String}
    keys::Vector{Vector{String}}
    outlines::Vector{Vector{Ring}}
    county_lines::Vector{Ring}
    width::Float64
    height::Float64
    lookup::Dict{Tuple{Vararg{String}},KeyMatch}
end

nrows(g::ViewerGeometry) = length(g.keys)

"The number of outline vertices of `g`, over every row and ring."
nvertices(g::ViewerGeometry) = sum(r -> sum(length, r; init = 0), g.outlines; init = 0)

Base.show(io::IO, g::ViewerGeometry) =
    print(io, "ViewerGeometry(", nrows(g), " rows keyed by ", join(g.columns, ","), ", ", nvertices(g),
          " outline vertices, ", length(g.county_lines), " county lines)")

"""
    keyLookup(keys, key_join) -> Dict

Every atlas node key that can name rows of a geometry whose rows have the column values `keys`: each row's full
tuple, with more than one column also the values joined by `key_join` as a single part, and every leading part of
the tuple. Where two forms spell the same tuple, exact beats joined beats coarse.
"""
function keyLookup(keys::Vector{Vector{String}}, key_join::AbstractString)
    found = Dict{Tuple{Vararg{String}},KeyMatch}()
    rank = Dict(:coarse => 1, :joined => 2, :exact => 3)
    function add!(t, row, level, kind)
        m = get(found, t, nothing)
        if m === nothing || rank[kind] > rank[m.kind]
            found[t] = KeyMatch([row], level, kind)
        elseif m.kind === kind
            push!(m.rows, row)
        end
    end
    for (row, values) in enumerate(keys)
        n = length(values)
        for L in 1:(n - 1)
            add!(Tuple(values[1:L]), row, L, :coarse)
        end
        n > 1 && add!((join(values, key_join),), row, n, :joined)
        add!(Tuple(values), row, n, :exact)
    end
    return found
end

# ---------------------------------------------------------------------------
# Screen coordinates
# ---------------------------------------------------------------------------

"""
    screenTransform(points; geographic = false) -> (f, width, height)

The map `f` from source coordinates to screen units that fits `points` (an iterator of `(x, y)`) into a box whose
longer side is `VIEW_SIZE`, with y pointing down. For `geographic` coordinates (longitude, latitude), x is first
scaled by the cosine of the middle latitude so shapes keep their proportions.
"""
function screenTransform(points; geographic::Bool = false)
    xlo = ylo = Inf
    xhi = yhi = -Inf
    for (x, y) in points
        xlo = min(xlo, x); xhi = max(xhi, x)
        ylo = min(ylo, y); yhi = max(yhi, y)
    end
    isfinite(xlo) || error("loadViewerGeometry: the geometry has no points.")
    stretch = geographic ? cosd((ylo + yhi) / 2) : 1.0
    w, h = (xhi - xlo) * stretch, yhi - ylo
    longest = max(w, h)
    scale = longest > 0 ? VIEW_SIZE / longest : 1.0
    f(p) = ((p[1] - xlo) * stretch * scale, (yhi - p[2]) * scale)
    return f, w * scale, h * scale
end

# ---------------------------------------------------------------------------
# Simplification that keeps neighbours sharing their borders
# ---------------------------------------------------------------------------
#
# Simplifying each polygon alone would simplify a shared border twice, differently, leaving gaps and slivers. So
# the rings are cut into arcs at the junctions (vertices where the neighbouring vertices differ between rings,
# i.e. where borders meet), every arc is simplified once, and the rings are rebuilt from the simplified arcs.
# Vertices are first snapped to a grid of 1/1000 screen unit, so equal vertices compare equal.

const GridPoint = NTuple{2,Int32}
const GRID_PER_UNIT = 1000

snap(p) = (round(Int32, p[1] * GRID_PER_UNIT), round(Int32, p[2] * GRID_PER_UNIT))
unsnap(p::GridPoint) = (Float32(p[1] / GRID_PER_UNIT), Float32(p[2] / GRID_PER_UNIT))

"A ring snapped to the grid: no repeated neighbours, and the closing point not repeated."
function snapRing(ring)
    out = GridPoint[]
    for p in ring
        q = snap(p)
        (isempty(out) || out[end] != q) && push!(out, q)
    end
    length(out) > 1 && out[end] == out[1] && pop!(out)
    return out
end

"The junction vertices of `rings`: those seen with two different pairs of neighbouring vertices."
function junctions(rings)
    seen = Dict{GridPoint,Tuple{GridPoint,GridPoint}}()
    found = Set{GridPoint}()
    for ring in rings
        n = length(ring)
        for i in 1:n
            a, b = ring[mod1(i - 1, n)], ring[mod1(i + 1, n)]
            pair = a <= b ? (a, b) : (b, a)
            first = get!(seen, ring[i], pair)
            first == pair || push!(found, ring[i])
        end
    end
    return found
end

"The distance from `p` to the segment `a`-`b`, in grid units."
function segmentDistance(p::GridPoint, a::GridPoint, b::GridPoint)
    ax, ay = Float64(a[1]), Float64(a[2])
    dx, dy = Float64(b[1]) - ax, Float64(b[2]) - ay
    px, py = Float64(p[1]) - ax, Float64(p[2]) - ay
    len2 = dx * dx + dy * dy
    t = len2 == 0 ? 0.0 : clamp((px * dx + py * dy) / len2, 0.0, 1.0)
    return hypot(px - t * dx, py - t * dy)
end

"""
    douglasPeucker(points, tolerance) -> Vector

The open polyline `points` with vertices removed while it stays within `tolerance` of the original; the end
points are kept.
"""
function douglasPeucker(points::Vector{GridPoint}, tolerance::Float64)
    n = length(points)
    n <= 2 && return copy(points)
    keep = falses(n)
    keep[1] = keep[n] = true
    stack = [(1, n)]
    while !isempty(stack)
        i, j = pop!(stack)
        far, dmax = 0, tolerance
        for k in (i + 1):(j - 1)
            d = segmentDistance(points[k], points[i], points[j])
            d > dmax && ((far, dmax) = (k, d))
        end
        if far != 0
            keep[far] = true
            push!(stack, (i, far), (far, j))
        end
    end
    return points[keep]
end

"""Simplify an arc. A closed one (first point == last, a ring without junctions) is first split at the point
farthest from its start, since a segment from a point to itself says nothing about shape."""
function simplifyArc(arc::Vector{GridPoint}, tolerance::Float64)
    (length(arc) > 3 && arc[1] == arc[end]) || return douglasPeucker(arc, tolerance)
    far = argmax([segmentDistance(p, arc[1], arc[1]) for p in arc])
    (far == 1 || far == length(arc)) && return douglasPeucker(arc, tolerance)
    return vcat(douglasPeucker(arc[1:far], tolerance), douglasPeucker(arc[far:end], tolerance)[2:end])
end

"""
    canonicalArc(arc) -> (arc, reversed)

The one spelling of an arc that two rings, running along it in opposite directions, both arrive at. A closed arc
also gets a canonical starting point, its smallest vertex.
"""
function canonicalArc(arc::Vector{GridPoint})
    if arc[1] == arc[end] && length(arc) > 2
        body = arc[1:(end - 1)]
        s = argmin(body)
        fwd = circshift(body, 1 - s)
        bwd = [fwd[1]; reverse(fwd[2:end])]
        return bwd < fwd ? ([bwd; bwd[1]], true) : ([fwd; fwd[1]], false)
    end
    rev = reverse(arc)
    return rev < arc ? (rev, true) : (arc, false)
end

"Cut `ring` into arcs that run from junction to junction (one closed arc when it has no junction)."
function cutRing(ring::Vector{GridPoint}, joints::Set{GridPoint})
    at = findall(in(joints), ring)
    isempty(at) && return [[ring; ring[1]]]
    n = length(ring)
    arcs = Vector{Vector{GridPoint}}()
    for (k, i) in enumerate(at)
        j = k < length(at) ? at[k + 1] : at[1] + n
        push!(arcs, [ring[mod1(m, n)] for m in i:j])
    end
    return arcs
end

"""
    simplifyShapes(shapes; county = nothing, tolerance = SIMPLIFY_TOLERANCE) -> (outlines, county_lines)

Simplify `shapes` (per row, its rings in screen units) keeping shared borders shared. A ring that would collapse
below three points keeps its arcs unsimplified (as do its neighbours, which share them); a ring with fewer than
three distinct points to begin with is dropped. With `county` (per row), also return the polylines along arcs with
a different county on each side, or with a row on one side only (the outer outline).
"""
function simplifyShapes(shapes; county::Union{Nothing,Vector{String}} = nothing,
                        tolerance::Real = SIMPLIFY_TOLERANCE)
    snapped = [filter(r -> length(r) >= 3, map(snapRing, rings)) for rings in shapes]
    joints = junctions(Iterators.flatten(snapped))

    ids = Dict{Vector{GridPoint},Int}()
    arcs = Vector{Vector{GridPoint}}()
    uses = Vector{Vector{Int}}()                     # per arc, the rows whose rings run along it
    parts = map(enumerate(snapped)) do (row, rings)
        map(rings) do ring
            map(cutRing(ring, joints)) do piece
                arc, reversed = canonicalArc(piece)
                id = get!(ids, arc) do
                    push!(arcs, arc)
                    push!(uses, Int[])
                    length(arcs)
                end
                push!(uses[id], row)
                (id, reversed)
            end
        end
    end

    tol = Float64(tolerance) * GRID_PER_UNIT
    simple = [simplifyArc(a, tol) for a in arcs]
    function rebuild(ringparts)
        out = GridPoint[]
        for (id, reversed) in ringparts
            a = reversed ? reverse(simple[id]) : simple[id]
            append!(out, @view a[1:(end - 1)])        # the last point starts the next arc
        end
        return out
    end
    for row in parts, ringparts in row                # restore the arcs of rings that collapsed
        length(unique(rebuild(ringparts))) >= 3 && continue
        for (id, _) in ringparts
            simple[id] = arcs[id]
        end
    end
    outlines = [Ring[unsnap.(rebuild(ringparts)) for ringparts in row] for row in parts]

    lines = Ring[]
    if county !== nothing
        for (id, rows) in enumerate(uses)
            (length(rows) == 1 || any(r -> county[r] != county[rows[1]], rows)) &&
                push!(lines, unsnap.(simple[id]))
        end
    end
    return outlines, lines
end

# ---------------------------------------------------------------------------
# Loading
# ---------------------------------------------------------------------------

"The key columns named by `key`: one column name, or several separated by commas."
function keyColumns(key::AbstractString)
    cols = String.(strip.(split(key, ',')))
    any(isempty, cols) && error("loadViewerGeometry: key = $(repr(key)) names an empty column.")
    return cols
end

"""
    findCountyColumn(requested, available, source) -> Union{String,Nothing}

The county column to use: `requested` (which must be `available`), or when `requested === nothing` the column
called `county` in any capitalization, if there is one. `requested = ""` means no county lines.
"""
function findCountyColumn(requested, available, source::AbstractString)
    if requested === nothing
        i = findfirst(c -> lowercase(c) == "county", available)
        return i === nothing ? nothing : available[i]
    end
    isempty(requested) && return nothing
    requested in available || noSuchColumn("county_column", requested, available, source)
    return String(requested)
end

noSuchColumn(keyword, name, available, source) =
    error("loadViewerGeometry: $keyword names \"$name\", which \"$source\" does not have; it has: " *
          join(sort(collect(available)), ", ") * ".")

"""
    shapefileRows(path, columns, county_column)
        -> (keys, county, rings, geographic)

Read a shapefile (`.shp`, or a `.zip` holding one) for [`loadViewerGeometry`](@ref): per record the values of
`columns` and of the county column (see [`findCountyColumn`](@ref); `county` is `nothing` without one), its rings
as `(x, y)` points, and whether the coordinates are longitude and latitude. Its method is in the
AtlasUtilitiesShapefileExt extension, loaded by `using Shapefile`.
"""
function shapefileRows end

"The error hint for reading a shapefile while Shapefile is not loaded."
function shapefileHint(io, exc, argtypes, kwargs)
    exc.f === shapefileRows || return
    Base.get_extension(@__MODULE__, :AtlasUtilitiesShapefileExt) === nothing || return
    print(io, "\nReading a shapefile needs Shapefile: run `using Shapefile` (install with ",
          "`Pkg.add(\"Shapefile\")`).")
end

"""
    loadViewerGeometry(path; key, county_column = nothing, key_join = "_", tolerance = 0.5) -> ViewerGeometry

The geometry a map viewer draws, read from `path`:

- a `.json` file: a node-link graph whose nodes have `x_location`/`y_location`; each node's cell is its Voronoi
  region with respect to its graph neighbours;
- otherwise a shapefile (`.shp`, or a `.zip` holding one), which needs `using Shapefile`. Outlines are simplified
  to within `tolerance` screen units (the longer side of the map is 1600), neighbours keeping a shared border.

`key` names the column(s) that match the atlas's node keys, comma separated, coarsest first
(`"county,prec_id"`). An atlas key may give one part per column, only the leading ones (a whole county), or the
columns joined by `key_join` into one part (`"DAVIDSON_18"`). `county_column` names the column holding the county,
for county lines; by default a column called `county` in any capitalization, and `""` turns county lines off.
"""
function loadViewerGeometry(path::AbstractString; key::AbstractString, county_column = nothing,
                            key_join::AbstractString = "_", tolerance::Real = SIMPLIFY_TOLERANCE)
    columns = keyColumns(key)
    isfile(path) || error("loadViewerGeometry: \"$path\" does not exist.")
    if endswith(lowercase(path), ".json")
        keys, outlines, lines, width, height = pointGraphShapes(path, columns, county_column)
    else
        keys, county, rings, geographic = shapefileRows(String(path), columns, county_column)
        f, width, height = screenTransform(Iterators.flatten(Iterators.flatten(rings)); geographic)
        shapes = [[map(f, ring) for ring in row] for row in rings]
        outlines, lines = simplifyShapes(shapes; county, tolerance)
    end
    return ViewerGeometry(columns, keys, outlines, lines, width, height, keyLookup(keys, key_join))
end
