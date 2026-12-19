# Writers on a multiscale atlas, whose keys are whole counties or precincts within counties. Every value is checked
# against the same maps written as a one-level atlas, with one key column that names each precinct; the counts
# that respect the counties against MetropolizedForestRecom's and the values it stored in an atlas.

using Test
using AtlasIO
using AtlasUtilities: WriterSet, computeWriters, addMapData, loadGraph, listWriters, listWriterDetails
import CycleWalk
using .CWExt: KeyedGraph, nodeToDist, hasFastMethod, CountyTrees, logHierarchicalTrees

const MS_LEVELS = ["county", "prec"]
const MFR = parentmodule(CycleWalk.MultiLevelPartition)      # MetropolizedForestRecom
const MS_VOTES = [("D", "R")]

"""
A 4x4 grid whose quadrants are the counties A-D, each with precincts "1"-"4", written to `path`. The column `unit`
names each node once, e.g. "A/1"; `half` is the row within the county.
"""
function writeGridGraph(path)
    id(r, c) = 4r + c
    nodes, adjacency = String[], String[]
    for r in 0:3, c in 0:3
        county, prec = 'A' + 2 * (r ÷ 2) + c ÷ 2, 2 * (r % 2) + c % 2 + 1
        border = (r in (0, 3)) + (c in (0, 3))
        push!(nodes, """{"id":$(id(r, c)),"county":"$county","half":"$(r % 2)","prec":"$prec","unit":"$county/$prec","pop":1,
                         "area":$(1 + 0.1r),"border":$(border).0,"D":$(10 + 3r + c),"R":$(12 + c * c)}""")
        nbrs = [(r + a, c + b) for (a, b) in ((-1, 0), (1, 0), (0, -1), (0, 1)) if r + a in 0:3 && c + b in 0:3]
        push!(adjacency, "[" * join(("""{"id":$(id(x...)),"length":1.0}""" for x in nbrs), ",") * "]")
    end
    write(path, """{"directed":false,"multigraph":false,"graph":[],"nodes":[$(join(nodes, ","))],
                    "adjacency":[$(join(adjacency, ","))]}""")
    return path
end

"The finest units of the grid: (county, prec)."
const MS_UNITS = [(string(c), string(p)) for c in 'A':'D' for p in 1:4]

"Map `m` with a key `(unit,)` for each precinct, in place of its multiscale keys."
oneLevel(m) = Map(m.name, Districting(("$(c)/$(p)",) => (haskey(m.districting, (c, p)) ? m.districting[(c, p)] :
                                                        m.districting[(c,)]) for (c, p) in MS_UNITS),
                  m.weight, m.data)

@testset "writers on a multiscale atlas" begin
    dir = mktempdir()
    graph = writeGridGraph(joinpath(dir, "grid.json"))
    ms(name, pairs...) = Map(name, Districting(pairs...), 1, Dict{String,Any}())
    maps = [ms("whole", ("A",) => 3, ("B",) => 1, ("C",) => 2, ("D",) => 2),            # counties only
            ms("split", ("A",) => 2, ("B", "1") => 2, ("B", "2") => 1, ("B", "3") => 2, # county B is split
               ("B", "4") => 1, ("C",) => 3, ("D",) => 3),
            ms("fine", (u => (u[1] in ("A", "B") ? 1 : u[1] == "C" ? 3 : 2) for u in MS_UNITS)...)]  # precincts only
    flatMaps = oneLevel.(maps)
    cols = (graph = graph, pop_col = "pop", area_col = "area", border_col = "border", edge_perimeter_col = "length")
    set(names, node_col) = WriterSet(names; node_col, vote_cols = MS_VOTES, cols...)
    slow = [n for (n, fast) in listWriterDetails().plain if !fast]
    hierarchical = ["get_log_spanning_trees", "get_log_spanning_forests", "get_log_linking_edges"]   # respect counties
    # These describe the random spanning trees the partition draws, not the districting, or are not numbers.
    notNumbers = ["get_diameters", "get_neighbor_lists", "get_district_quotient_graph", "get_log_district_trees_data"]

    @testset "every writer gives what it gives on the one-level atlas" begin
        for name in setdiff(listWriters(), hierarchical)
            a, b = set([name], MS_LEVELS), set([name], "unit")
            for (m, f) in zip(maps, flatMaps)
                x, y = computeWriters(a, m), computeWriters(b, f)
                @test keys(x) == keys(y)
                name in notNumbers || @test sameResults(x, y)
            end
        end
        @test !isempty(slow)      # both paths were exercised
    end

    @testset "the fast and the general paths agree" begin
        fast = ["get_isoperimetric_scores", "get_partisan_margins", "get_partisan_seats", "get_log_spanning_trees",
                "get_log_spanning_forests", "get_log_spanning_trees_flat", "get_log_linking_edges"]
        a, b = set(fast, MS_LEVELS), set([fast; "get_cut_edge_sum"], MS_LEVELS)
        @test a.treeless && !b.treeless
        for m in maps
            x, y = computeWriters(a, m), computeWriters(b, m)
            @test all(closeTo(x[f], y[f]; rtol = 1e-12) for f in keys(x))
        end
    end

    @testset "values worked out by hand" begin
        r = computeWriters(set(["get_cut_edge_sum", "get_isoperimetric_scores"], MS_LEVELS), maps[1])
        @test r["get_cut_edge_sum"] == 6             # A-B 2, A-C 2, B-D 2
        trees = computeWriters(set([hierarchical; hierarchical .* "_flat"], MS_LEVELS), maps[1])
        # A 2x2 square has 4 spanning trees. District 2 is the 2x4 grid: 56 in all, of which 4 * 4 * 2 are a tree in
        # each of C and D and one of the 2 edges between them.
        @test trees["get_log_spanning_trees"] ≈ log.([4, 32, 4])
        @test trees["get_log_spanning_trees_flat"] ≈ log.([4, 56, 4])
        @test trees["get_log_spanning_forests"] ≈ log(4 * 32 * 4)
        @test trees["get_log_spanning_forests_flat"] ≈ log(4 * 56 * 4)
        # District 1 is B2-B4 and district 2 A with B1-B3 (2 edges join them): 1 tree, and 4 * 1 * 2.
        trees = computeWriters(set(hierarchical, MS_LEVELS), maps[2])
        @test trees["get_log_spanning_trees"] ≈ log.([1, 8, 32])
        # Districts 1-2 share B, with 2 edges there; 1-3 meet at B4-D2; 2-3 at A3-C1, A4-C2 and B3-D1.
        @test trees["get_log_linking_edges"] ≈ log(2 * 1 * 3)
    end

    @testset "linking edges: the edges within a shared county, and pairs that share two" begin
        edgesOf(m) = (r = computeWriters(set(["get_log_linking_edges", "get_log_linking_edges_flat"], MS_LEVELS), m);
                      (r["get_log_linking_edges"], r["get_log_linking_edges_flat"]))
        # District 1 is A, C and B1. It meets district 2 at 2 edges within B, and at 3 between counties.
        one = ms("one", ("A",) => 1, ("C",) => 1, ("D",) => 2, ("B", "1") => 1,
                 (("B", p) => 2 for p in string.(2:4))...)
        # The left halves of A and C, and the right ones: 4 edges, 2 in each county. B and D are district 3.
        two = ms("two", ("B",) => 3, ("D",) => 3,
                 ((c, p) => (p in ("1", "3") ? 1 : 2) for c in ("A", "C") for p in string.(1:4))...)
        @test all(edgesOf(one) .≈ (log(2), log(5)))
        @test all(edgesOf(two) .≈ (log(4), log(4 * 4)))
        g = set(["get_log_linking_edges"], MS_LEVELS).graph
        for m in (one, two)
            @test edgesOf(m)[1] ≈ MFR.get_log_linking_edges(CycleWalk.MultiLevelPartition(g, m.districting))
        end
    end

    @testset "the hierarchical counts are MetropolizedForestRecom's" begin
        ws = set(hierarchical, MS_LEVELS)
        for m in maps
            p = CycleWalk.MultiLevelPartition(ws.graph, m.districting)
            got = computeWriters(ws, m)
            @test closeTo(got["get_log_spanning_trees"], MFR.get_log_spanning_trees(p))
            @test got["get_log_spanning_forests"] ≈ sum(got["get_log_spanning_trees"])
            @test got["get_log_linking_edges"] ≈ MFR.get_log_linking_edges(p)
        end
        @test computeWriters(WriterSet(ws.graph, CWExt.resolveFunctions(hierarchical), true, ws.graphPath), maps[1]) ==
              computeWriters(ws, maps[1])                               # from the graph and CycleWalk's functions
        one = computeWriters(set([hierarchical; hierarchical .* "_flat"], "unit"), flatMaps[1])
        @test all(closeTo(one[n], one[n * "_flat"]; rtol = 1e-12) for n in hierarchical)     # one level: the same count
    end

    @testset "the values a multiscale sampler stored: 10 NC maps" begin
        src = examplePath("atlas_measureID12.jsonl.gz")
        names = ["get_log_spanning_forests", "get_log_linking_edges"]
        ws = WriterSet(names; graph = joinpath(@__DIR__, "..", "..", "Data", "NC_pct21.json"),
                       pop_col = "pop2020cen", atlas = src)
        for m in Iterators.take(mapsIn(src), 10)
            got = computeWriters(ws, m)
            @test all(isapprox(got[n], m.data[n]; rtol = 1e-12) for n in names)
        end
    end

    @testset "a large county piece, counted with a sparse matrix" begin
        # Two 13 x 13 counties side by side; district 2 is the last precinct of the second.
        n = 13
        id(r, c) = 2n * r + c
        at(r, c) = r in 0:(n - 1) && c in 0:(2n - 1)
        nodes = [string("{\"id\":", id(r, c), ",\"county\":\"", c < n ? "W" : "E", "\",\"prec\":\"", id(r, c), "\",\"pop\":1}")
                 for r in 0:(n - 1) for c in 0:(2n - 1)]
        nbrs = ["[" * join(("{\"id\":$(id(r + a, c + b))}" for (a, b) in ((-1, 0), (1, 0), (0, -1), (0, 1))
                            if at(r + a, c + b)), ",") * "]" for r in 0:(n - 1) for c in 0:(2n - 1)]
        path = joinpath(dir, "large.json")
        write(path, """{"directed":false,"multigraph":false,"graph":[],"nodes":[$(join(nodes, ","))],
                        "adjacency":[$(join(nbrs, ","))]}""")
        g = loadGraph(; graph = path, pop_col = "pop", node_col = MS_LEVELS)
        n2d = ones(Int, 2n * n)
        n2d[end] = 2
        rest = [("E", string(id(r, c))) => 1 for r in 0:(n - 1) for c in n:(2n - 1) if at(r, c + 1) || r < n - 1]
        m = ms("large", ("W",) => 1, ("E", string(2n * n - 1)) => 2, rest...)
        want = MFR.get_log_spanning_trees(CycleWalk.MultiLevelPartition(g, m.districting))
        @test closeTo(logHierarchicalTrees(CountyTrees(g), n2d, 2), want)
    end

    @testset "a county piece that is not connected: no hierarchical tree" begin
        # District 1 has B1 and B4, which touch only at a corner, joined through A, C and D.
        m = ms("apart", ("A",) => 1, ("C",) => 1, ("D",) => 1, ("B", "1") => 1, ("B", "4") => 1,
               ("B", "2") => 2, ("B", "3") => 3)
        r = computeWriters(set([hierarchical; "get_log_spanning_trees_flat"], MS_LEVELS), m)
        @test r["get_log_spanning_trees"] == [-Inf, 0, 0] && r["get_log_spanning_forests"] == -Inf
        @test r["get_log_spanning_trees_flat"][1] > 0
        src, dst = joinpath(dir, "apart.jsonl"), joinpath(dir, "apart_out.jsonl")
        io = smartOpen(src, "w")
        newAtlas(io, AtlasHeader("t", Dict{String,Any}, Dict{String,Any}), Dict{String,Any}("districts" => 3))
        addMap(io, m)
        close(io)
        for cores in (1, 4)
            @test_throws "use get_log_spanning_trees_flat" addMapData(src, dst, ["get_log_spanning_trees"]; cores,
                                                                      node_col = MS_LEVELS, cols...)
        end
        @test addMapData(src, dst, ["get_log_spanning_trees_flat"]; node_col = MS_LEVELS, cols...) == 1
    end

    @testset "three levels: the flat counts only" begin
        levels = ["county", "half", "prec"]
        @test_throws "use get_log_spanning_trees_flat" set(["get_log_spanning_trees"], levels)
        @test_throws "use get_log_linking_edges_flat" set(["get_log_linking_edges"], levels)
        @test set(["get_log_spanning_trees_flat"], levels) isa WriterSet
    end

    @testset "nodeToDist: the finer key wins, and an uncovered unit is an error" begin
        g = KeyedGraph(loadGraph(; node_col = MS_LEVELS, cols...))
        _, n2d, d = nodeToDist(g, ms("both", ("A", "1") => 2, ("A",) => 1, ("B",) => 1, ("C",) => 1, ("D",) => 1))
        @test d == 2 && findall(==(2), n2d) == [1]
        @test_throws "is not covered by any node in the map" nodeToDist(g, ms("hole", ("A",) => 1, ("B",) => 1))
    end

    @testset "the graph is not changed, and loadGraph keeps its levels" begin
        ws = set(["get_cut_edge_sum"], MS_LEVELS)
        @test ws.graph.levels == MS_LEVELS
        again = WriterSet(ws.graph, ws.writers, ws.treeless, ws.graphPath)     # from the graph itself
        @test computeWriters(again, maps[2]) == computeWriters(ws, maps[2])
        @test all(a -> issubset(keys(a), ["county", "prec", "pop", "area", "border", "D", "R"]),
                  ws.graph.graphs_by_level[end].node_attributes)
    end

    @testset "addMapData: a multiscale atlas, serial and threaded; keys stay multiscale" begin
        src = joinpath(dir, "src.jsonl")
        io = smartOpen(src, "w")
        newAtlas(io, AtlasHeader("t", Dict{String,Any}, Dict{String,Any}),
                 Dict{String,Any}("districts" => 3, "levels in graph" => MS_LEVELS))
        foreach(m -> addMap(io, m), maps)
        close(io)
        names = ["get_cut_edge_sum", "get_partisan_seats"]
        for cores in (1, 4)
            dst = joinpath(dir, "dst$cores.jsonl")
            @test addMapData(src, dst, names; cores, node_col = MS_LEVELS, vote_cols = MS_VOTES, cols...) == 3
            for (m, w) in zip(mapsIn(dst), maps)
                @test m.districting == w.districting && haskey(m.data, "get_partisan_seats_D_R")
            end
            @test first(mapsIn(dst)).data["get_cut_edge_sum"] == 6
        end
    end

    @testset "columns that do not name the nodes: a clear error" begin
        message(f) = try f(); "" catch e; e isa ErrorException ? e.msg : rethrow() end
        msg = message(() -> set(["get_cut_edge_sum"], "prec"))
        @test startswith(msg, "WriterSet: node_col = \"prec\" does not identify the nodes of \"grid.json\": 4 nodes")
        @test occursin("node_col = [\"county\", \"prec\"]", msg)
        @test startswith(message(() -> loadGraph(; node_col = "prec", cols...)), "loadGraph: ")
        msg = message(() -> set(["get_cut_edge_sum"], ["county", "pop"]))
        @test occursin("node_col = [\"county\", \"pop\"]", msg) && occursin("together they must name", msg)
        @test occursin("node column \"nope\"", message(() -> set(["get_cut_edge_sum"], ["county", "nope"])))
        @test occursin("empty column", message(() -> set(["get_cut_edge_sum"], ["county", ""])))
        @test occursin("no node column", message(() -> set(["get_cut_edge_sum"], String[])))
    end

    @testset "the key columns the atlas records" begin
        function atlasWith(name, params, ms)
            path = joinpath(dir, name)
            io = smartOpen(path, "w")
            newAtlas(io, AtlasHeader("t", Dict{String,Any}, Dict{String,Any}), Dict{String,Any}("districts" => 3, params...))
            foreach(m -> addMap(io, m), ms)
            close(io)
            return path
        end
        levels = "levels in graph"
        recorded = atlasWith("recorded.jsonl", [levels => MS_LEVELS], maps)
        one = atlasWith("one.jsonl", [levels => ["unit"]], flatMaps)
        none = atlasWith("none.jsonl", [], maps)
        names = ["get_cut_edge_sum"]
        want = computeWriters(set(names, MS_LEVELS), maps[2])

        @test_logs @test computeWriters(WriterSet(names; atlas = recorded, cols...), maps[2]) == want
        @test loadGraph(; atlas = recorded, cols...).levels == MS_LEVELS
        @test loadGraph(; atlas = one, cols...).levels == ["unit"]
        dst = joinpath(dir, "recorded_out.jsonl")
        @test addMapData(recorded, dst, names; cols...) == 3         # src's own columns
        @test mapsIn(dst)[2].data["get_cut_edge_sum"] == want["get_cut_edge_sum"]

        # Columns given win: silently if they are the recorded ones, else with a warning.
        @test_logs loadGraph(; atlas = recorded, node_col = MS_LEVELS, cols...)
        @test_logs loadGraph(; atlas = none, node_col = MS_LEVELS, cols...)
        g = @test_logs (:warn, r"given, unit; the atlas records its \"levels in graph\" as county, prec\.") begin
            loadGraph(; atlas = recorded, node_col = "unit", cols...)
        end
        @test g.levels == ["unit"]
        toml = joinpath(dir, "levels.toml")
        write(toml, "[plans]\ngeo_units = [\"unit\"]\n")
        g = @test_logs (:warn, r"given, unit") loadGraph(; atlas = recorded, config = toml, cols...)
        @test g.levels == ["unit"]

        message(f) = try f(); "" catch e; e isa ErrorException ? e.msg : rethrow() end
        msg = message(() -> addMapData(none, dst, names; cols...))
        @test occursin("the atlas does not record its \"levels in graph\"; pass node_col", msg)
        other = atlasWith("other.jsonl", [levels => ["COUNTY", "prec"]], maps)
        msg = message(() -> addMapData(other, dst, names; cols...))
        @test occursin("node column \"COUNTY\"; pass node_col = <column>", msg)
    end
end
