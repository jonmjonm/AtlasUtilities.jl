# hierarchicalTrees.jl (AtlasUtilitiesCycleWalkExt) -- the spanning-tree counts of a multiscale atlas's districts.
#
# On a graph with two levels, counties and precincts, a multiscale sampler counts only the hierarchical spanning
# trees of a district: those that stay connected within each county, or within the district's piece of it. Such a
# tree is one tree on the precincts of each county piece, and one tree that links the pieces, so
#
#     log count = log(trees linking the pieces) + sum over the pieces of log(trees within the piece).
#
# In the first term, two pieces joined by k precinct adjacencies are joined by k different links. This is the count
# of MetropolizedForestRecom's `get_log_spanning_trees(::MultiLevelPartition)`, computed from the node-to-district
# vector, with no partition built and with the trees within each whole county counted once per run.

"""
    CountyTrees(graph::Graph)

What counting hierarchical trees needs of a two-level `graph`, worked out once per run: the county of each finest node
(`countyOf`), each county's nodes (`nodes`) and log number of spanning trees (`whole`), each node's neighbors within
its county with their edge weights (`nbrs`), and the edges between counties (`links`). Not changed afterwards, so
threads can share it.
"""
struct CountyTrees
    base::BaseGraph
    countyOf::Vector{Int}
    nodes::Vector{Vector{Int}}
    whole::Vector{Float64}
    nbrs::Vector{Vector{Tuple{Int,Float64}}}
    links::Vector{Tuple{Int,Int,Float64}}
end

function CountyTrees(graph::Graph)
    length(graph.levels) == 2 || error("CountyTrees: the graph must have two levels, not $(length(graph.levels)).")
    base = graph.graphs_by_level[end]
    ids = Dict{String,Int}()
    countyOf = [get!(() -> length(ids) + 1, ids, only(nodeKey(a, graph.levels[1:1]))) for a in base.node_attributes]
    nodes = [Int[] for _ in 1:length(ids)]
    for (v, c) in enumerate(countyOf)
        push!(nodes[c], v)
    end
    nbrs = [Tuple{Int,Float64}[] for _ in countyOf]
    links = Tuple{Int,Int,Float64}[]
    for e in edges(base.simple_graph)
        u, v, w = src(e), dst(e), Float64(weight(e))
        if countyOf[u] == countyOf[v]
            push!(nbrs[u], (v, w))
            push!(nbrs[v], (u, w))
        else
            push!(links, (u, v, w))
        end
    end
    t = CountyTrees(base, countyOf, nodes, zeros(length(nodes)), nbrs, links)
    pos = zeros(Int, length(countyOf))
    for c in eachindex(nodes)
        t.whole[c] = logTreesWithin(t, nodes[c], pos)
    end
    return t
end

# From this many nodes on, a county piece is counted by CycleWalk's function, which then uses a sparse matrix.
const SPARSE_FROM = 160

"""
    logTreesWithin(t::CountyTrees, piece, pos) -> Float64

The log number of spanning trees on the nodes `piece`, all of one county; `-Inf` if they are not connected. `pos` is
scratch space, a zero for each node of the graph, and is left so.
"""
function logTreesWithin(t::CountyTrees, piece::Vector{Int}, pos::Vector{Int})
    n = length(piece)
    n == 1 && return 0.0
    for (i, v) in enumerate(piece)
        pos[v] = i
    end
    logTrees = if !isConnected(i -> (pos[u] for (u, _) in t.nbrs[piece[i]] if pos[u] != 0), n)
        -Inf
    elseif n >= SPARSE_FROM
        only(CycleWalk.get_log_spanning_trees(Int.(pos .!= 0), t.base, 1))
    else
        L = zeros(n, n)
        for (i, v) in enumerate(piece), (u, w) in t.nbrs[v]
            j = pos[u]
            j == 0 && continue
            L[i, i] += w
            L[i, j] -= w
        end
        logTreesOf(L)
    end
    for v in piece
        pos[v] = 0
    end
    return logTrees
end

"Log number of spanning trees of the connected graph with Laplacian `L` (the matrix-tree theorem)."
logTreesOf(L::Matrix{Float64}) = size(L, 1) <= 1 ? 0.0 : logdet(cholesky!(Symmetric(L[2:end, 2:end])))

"""
Whether the graph on `1:n`, in which `neighbors(i)` iterates over the neighbors of `i`, is connected. Asked before
each determinant: that of a graph that is not connected is zero only up to rounding, so its log can look like a count.
"""
function isConnected(neighbors, n::Int)
    seen = falses(n)
    seen[1] = true
    stack = [1]
    while !isempty(stack)
        for j in neighbors(pop!(stack))
            seen[j] || (seen[j] = true; push!(stack, j))
        end
    end
    return all(seen)
end

"""
    logHierarchicalTrees(t::CountyTrees, node_to_dist, num_dists) -> Vector{Float64}

The log number of hierarchical spanning trees of each district, `-Inf` for one that has none: its piece of some
county is not connected, or the district itself is not.
"""
function logHierarchicalTrees(t::CountyTrees, node_to_dist::Vector{Int}, num_dists::Int)
    out = zeros(num_dists)
    pos = zeros(Int, length(node_to_dist))
    pieceOf = zeros(Int, length(node_to_dist))      # the number of each node's county piece within its district
    numPieces = zeros(Int, num_dists)
    for (c, nodes) in enumerate(t.nodes)
        d = node_to_dist[nodes[1]]
        if all(v -> node_to_dist[v] == d, nodes)
            out[d] += t.whole[c]
            pieceOf[nodes] .= (numPieces[d] += 1)
        else
            for d in unique(node_to_dist[v] for v in nodes)
                piece = [v for v in nodes if node_to_dist[v] == d]
                out[d] += logTreesWithin(t, piece, pos)
                pieceOf[piece] .= (numPieces[d] += 1)
            end
        end
    end
    Ls = [zeros(n, n) for n in numPieces]           # the Laplacian of each district's graph of county pieces
    for (u, v, w) in t.links
        d = node_to_dist[u]
        node_to_dist[v] == d || continue
        L, i, j = Ls[d], pieceOf[u], pieceOf[v]
        L[i, i] += w
        L[j, j] += w
        L[i, j] -= w
        L[j, i] -= w
    end
    for (d, L) in enumerate(Ls)
        n = size(L, 1)
        n == 0 && continue                          # a label no node has
        connected = isConnected(i -> (j for j in 1:n if L[j, i] != 0), n)
        out[d] += connected ? logTreesOf(L) : -Inf
    end
    return out
end

"""
    HierarchicalCount(trees::CountyTrees, total::Bool)

The writer `get_log_spanning_trees` (or, with `total`, `get_log_spanning_forests`, the sum over the districts) on a
two-level graph. Callable as CycleWalk's writers are: with a node-to-district vector (the fast path), or with a
partition on the one-level copy of the graph, whose nodes are in the same order.
"""
struct HierarchicalCount <: Function
    trees::CountyTrees
    total::Bool
end

function (h::HierarchicalCount)(node_to_dist::Vector{Int}, ::BaseGraph, num_dists::Int)
    logTrees = logHierarchicalTrees(h.trees, node_to_dist, num_dists)
    return h.total ? sum(logTrees) : logTrees
end
(h::HierarchicalCount)(p::LinkCutPartition) = h(p.node_to_dist, h.trees.base, p.num_dists)

Base.show(io::IO, h::HierarchicalCount) = print(io, "HierarchicalCount(total = ", h.total, ")")
Base.show(io::IO, ::MIME"text/plain", h::HierarchicalCount) = show(io, h)

# The writers that respect the levels of the graph if it has several.
const HIERARCHICAL_WRITERS = Dict("get_log_spanning_trees" => CycleWalk.get_log_spanning_trees,
                                  "get_log_spanning_forests" => CycleWalk.get_log_spanning_forests)

"""
    respectLevels(writers, graph::Graph, caller = "WriterSet")

`writers`, with CycleWalk's functions for the names in `HIERARCHICAL_WRITERS`, which see only the finest level, replaced
by hierarchical counts if `graph` has two levels. More than two are an error.
"""
function respectLevels(writers, graph::Graph, caller::AbstractString = "WriterSet")
    levels = graph.levels
    counts = [desc for (desc, f) in writers if get(HIERARCHICAL_WRITERS, desc, nothing) === f]
    (length(levels) == 1 || isempty(counts)) && return writers
    length(levels) == 2 ||
        error("$caller: $(join(counts, ", ")) can be computed with at most two key columns, not $(length(levels)) " *
              "($(join(levels, ", "))). To ignore the levels, use $(join(counts .* "_flat", ", ")).")
    trees = CountyTrees(graph)
    return Tuple{String,Function}[(desc, desc in counts ?
                                         HierarchicalCount(trees, desc == "get_log_spanning_forests") : f)
                                  for (desc, f) in writers]
end

"""
    noTreesError(writers, values, m, caller) -> Union{Nothing,CapturedError}

An error meant for the user if a hierarchical count in `values`, the writers' values on map `m`, is infinite: the
count is zero, and an atlas cannot hold its log.
"""
function noTreesError(writers, values, m, caller::AbstractString)
    for (desc, f) in writers
        f isa HierarchicalCount && !all(isfinite, values[desc]) || continue
        return CapturedError(ErrorException(
            "$caller: map \"$(m.name)\" has a district with no spanning tree that stays connected within each " *
            "county, so its $desc would be the log of zero, which an atlas cannot hold. To ignore the counties, " *
            "use $(desc)_flat."))
    end
    return nothing
end
