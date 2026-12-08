# pointgraph.jl -- geometry from a node-link JSON graph whose nodes have positions (`x_location`/`y_location`),
# such as Data/grid_graph_10_by_10.json and hex_graph_10_by_10.json.
#
# A node's cell is the part of the plane closer to it than to any of its graph neighbours: a padded bounding box
# clipped against the perpendicular bisector towards each neighbour (Sutherland-Hodgman). Using the graph's own
# adjacency gives true squares on a grid and true hexagons on a hex lattice, with no Voronoi package. Each edge a
# clip creates is tagged with its neighbour, which is where county lines come from.

const XY = NTuple{2,Float64}

"""
    clipHalfPlane(poly, owner, p, q, neighbor) -> (poly, owner)

Clip the polygon `poly` to the points no farther from `p` than from `q`. `owner[i]` is the neighbour whose clip
made the edge leaving `poly[i]` (0 for an edge of the bounding box); edges made here are tagged `neighbor`.
"""
function clipHalfPlane(poly::Vector{XY}, owner::Vector{Int}, p::XY, q::XY, neighbor::Int)
    mid = ((p[1] + q[1]) / 2, (p[2] + q[2]) / 2)
    dir = (q[1] - p[1], q[2] - p[2])
    eps = 1e-9 * (dir[1]^2 + dir[2]^2)      # a vertex on the bisector is inside, whatever its rounding
    side(v) = (v[1] - mid[1]) * dir[1] + (v[2] - mid[2]) * dir[2] - eps
    newPoly, newOwner = XY[], Int[]
    n = length(poly)
    for i in 1:n
        a, b = poly[i], poly[mod1(i + 1, n)]
        sa, sb = side(a), side(b)
        cross() = (t = sa / (sa - sb); (a[1] + t * (b[1] - a[1]), a[2] + t * (b[2] - a[2])))
        if sa <= 0
            push!(newPoly, a); push!(newOwner, owner[i])
            sb <= 0 || (push!(newPoly, cross()); push!(newOwner, neighbor))
        elseif sb <= 0
            push!(newPoly, cross()); push!(newOwner, owner[i])
        end
    end
    return newPoly, newOwner
end

"Remove vertices that coincide with the next one (a clip passing through a corner), keeping `owner` in step."
function dropShortEdges(poly::Vector{XY}, owner::Vector{Int}, minimum_length::Float64)
    n = length(poly)
    keep = [hypot(poly[mod1(i + 1, n)][1] - poly[i][1], poly[mod1(i + 1, n)][2] - poly[i][2]) > minimum_length
            for i in 1:n]
    return poly[keep], owner[keep]
end

"The median distance between neighbouring nodes (1.0 for a graph without edges): the graph's length scale."
function typicalSpacing(positions::Vector{XY}, neighbors::Vector{Vector{Int}})
    d = [hypot(positions[i][1] - positions[j][1], positions[i][2] - positions[j][2])
         for i in eachindex(positions) for j in neighbors[i] if j > i]
    isempty(d) && return 1.0
    sort!(d)
    return (d[(length(d) + 1) ÷ 2] + d[length(d) ÷ 2 + 1]) / 2
end

"""
    voronoiCells(positions, neighbors) -> (cells, owners)

Each node's cell and, per cell edge, the neighbour across it (0 on the outer box). The box around all nodes is
padded by half the typical spacing, so an outer cell is about as big as an inner one.
"""
function voronoiCells(positions::Vector{XY}, neighbors::Vector{Vector{Int}})
    spacing = typicalSpacing(positions, neighbors)
    xlo, xhi = extrema(first, positions)
    ylo, yhi = extrema(last, positions)
    xlo -= spacing / 2; xhi += spacing / 2; ylo -= spacing / 2; yhi += spacing / 2
    box = XY[(xlo, ylo), (xhi, ylo), (xhi, yhi), (xlo, yhi)]

    cells = Vector{Vector{XY}}(undef, length(positions))
    owners = Vector{Vector{Int}}(undef, length(positions))
    for i in eachindex(positions)
        poly, owner = copy(box), zeros(Int, 4)
        for j in neighbors[i]
            poly, owner = clipHalfPlane(poly, owner, positions[i], positions[j], j)
        end
        poly, owner = dropShortEdges(poly, owner, 1e-6 * spacing)
        length(poly) >= 3 || error("loadViewerGeometry: node $i of the graph has no cell; do two neighbouring " *
                                   "nodes share a position?")
        cells[i], owners[i] = poly, owner
    end
    return cells, owners
end

"""
    pointGraphShapes(path, columns, county_column) -> (keys, outlines, county_lines, width, height)

The viewer geometry of the node-link graph at `path`; see [`loadViewerGeometry`](@ref).
"""
function pointGraphShapes(path::AbstractString, columns::Vector{String}, county_column)
    graph = readJSONFile(path)
    haskey(graph, "nodes") && haskey(graph, "adjacency") ||
        error("loadViewerGeometry: \"$path\" is not a node-link graph JSON (no \"nodes\" and \"adjacency\").")
    nodes, adjacency = graph["nodes"], graph["adjacency"]
    isempty(nodes) && error("loadViewerGeometry: \"$path\" has no nodes.")
    length(adjacency) == length(nodes) || error("loadViewerGeometry: \"$path\" has $(length(nodes)) nodes but " *
                                                "$(length(adjacency)) adjacency lists.")
    available = collect(keys(nodes[1]))
    for c in columns
        c in available || noSuchColumn("key", c, available, path)
    end
    countyColumn = findCountyColumn(county_column, available, path)

    for (i, n) in enumerate(nodes)
        for a in [columns; "id"; "x_location"; "y_location"; countyColumn === nothing ? String[] : countyColumn]
            haskey(n, a) || error("loadViewerGeometry: node $i of \"$path\" has no attribute \"$a\".")
        end
    end
    rowOf = Dict(n["id"] => i for (i, n) in enumerate(nodes))
    neighbors = [[get(() -> error("loadViewerGeometry: \"$path\" lists a neighbour with id $(e["id"]), " *
                                  "which no node has."), rowOf, e["id"]) for e in edges] for edges in adjacency]

    raw = XY[(Float64(n["x_location"]), Float64(n["y_location"])) for n in nodes]
    cells, owners = voronoiCells(raw, neighbors)
    f, width, height = screenTransform(Iterators.flatten(cells))
    screen = [Point[Point(f(p)) for p in cell] for cell in cells]

    lines = Ring[]
    if countyColumn !== nothing
        county = [jsonKeyString(n[countyColumn]) for n in nodes]
        for i in eachindex(cells), (k, j) in enumerate(owners[i])
            (j > i && county[i] != county[j]) || continue      # each pair once
            push!(lines, Point[screen[i][k], screen[i][mod1(k + 1, length(screen[i]))]])
        end
    end
    rowKeys = [String[jsonKeyString(n[c]) for c in columns] for n in nodes]
    return rowKeys, [Ring[cell] for cell in screen], lines, width, height
end
