# The key columns read from an atlas's header: by default for the geometry of `view` and `movie`, and with
# `node_col` in their place for the graph of `relabel` and `extract-assignments`.

using Test
using AtlasIO
using AtlasUtilities
using AtlasUtilities: atlasLevels, LEVELS_KEY
using Shapefile

@testset "key columns from the atlas" begin
    dir = mktempdir()
    data(f) = joinpath(pkgdir(AtlasUtilities), "Data", f)
    example(f) = joinpath(pkgdir(AtlasUtilities), "examples", f)
    message(f) = try f(); "" catch e; e isa ErrorException ? e.msg : rethrow() end

    "An atlas at `name` with the maps `districtings`, recording the key columns `levels` unless they are `nothing`."
    function atlasWith(name, levels, districtings)
        path = joinpath(dir, name)
        params = Dict{String,Any}("districts" => 2)
        levels === nothing || (params[LEVELS_KEY] = levels)
        io = smartOpen(path, "w")
        newAtlas(io, AtlasHeader("t", Dict{String,Any}, Dict{String,Any}), params)
        foreach(((k, d),) -> addMap(io, Map("m$k", d, 1, Dict{String,Any}())), enumerate(districtings))
        close(io)
        return path
    end

    @testset "atlasLevels" begin
        one = [Districting(("a",) => 1, ("b",) => 2)]
        @test atlasLevels(atlasWith("two.jsonl", ["county", "prec"], one)) == ["county", "prec"]
        @test atlasLevels(atlasWith("text.jsonl", "prec", one)) == ["prec"]
        @test atlasLevels(atlasWith("none.jsonl", nothing, one)) == String[]
    end

    @testset "the geometry's key" begin
        grid = [Districting(("($r,$c)",) => (r < 5) == isodd(k) ? 1 : 2 for r in 0:9 for c in 0:9) for k in 1:3]
        gridGraph = data("grid_graph_10_by_10.json")
        recorded = atlasWith("grid.jsonl", ["node_name"], grid)
        out, given = joinpath(dir, "a.html"), joinpath(dir, "b.html")
        r = writeAtlasViewer(recorded, gridGraph, out)
        @test r.maps == 3
        writeAtlasViewer(recorded, gridGraph, given; key = "node_name")
        @test read(out) == read(given)
        server = serveAtlasViewer(recorded, gridGraph; block = false)
        close(server)
        @test writeAtlasMovie(recorded, gridGraph, joinpath(dir, "a.gif")) isa AtlasUtilities.MovieSummary

        # The graph's column goes by another name in the geometry: an error that says so, and `key` wins silently.
        other = atlasWith("other.jsonl", ["GEOID"], grid)
        msg = message(() -> writeAtlasViewer(other, gridGraph, out))
        @test occursin("key = \"GEOID\" is not a column of", msg) && occursin("node_name", msg)
        @test endswith(msg, "The atlas records its key columns as \"GEOID\"; pass key = with the geometry's names for them.")
        @test_logs writeAtlasViewer(other, gridGraph, out; key = "node_name")
        msg = message(() -> writeAtlasViewer(other, gridGraph, out; key = "nope"))
        @test !occursin("The atlas records", msg)

        none = atlasWith("gridnone.jsonl", nothing, grid)
        for f in (() -> writeAtlasViewer(none, gridGraph, out), () -> serveAtlasViewer(none, gridGraph; block = false),
                  () -> writeAtlasMovie(none, gridGraph, joinpath(dir, "b.gif")))
            @test occursin("key = is needed", message(f)) && occursin("does not record its \"levels in graph\"", message(f))
        end
    end

    @testset "a multiscale geometry: two columns" begin
        graph = joinpath(dir, "points.json")
        at(i, c, p) = "{\"id\":$i,\"county\":\"$c\",\"prec\":\"$p\",\"x_location\":$(i % 2),\"y_location\":$(i ÷ 2)}"
        write(graph, """{"nodes":[$(at(0, "X", 1)),$(at(1, "X", 2)),$(at(2, "Y", 1)),$(at(3, "Y", 2))],
                         "adjacency":[[{"id":1},{"id":2}],[{"id":0},{"id":3}],[{"id":0},{"id":3}],[{"id":1},{"id":2}]]}""")
        atlas = atlasWith("points.jsonl", ["county", "prec"], [Districting(("X",) => 1, ("Y", "1") => 1, ("Y", "2") => 2)])
        r = writeAtlasViewer(atlas, graph, joinpath(dir, "points.html"))
        @test r.maps == 1 && r.rows == 4
    end

    @testset "node_col for the graph of relabelAtlas and extractAssignments" begin
        maps = [Districting(("X",) => 1, ("Y", "1") => 1, ("Y", "2") => 2),
                Districting(("X", "1") => 2, ("X", "2") => 2, ("Y",) => 1)]
        graph = joinpath(dir, "g.json")
        write(graph, """{"nodes":[""" * join(("{\"id\":$i,\"county\":\"$c\",\"prec\":\"$p\",\"pop\":$(i + 1)}"
              for (i, (c, p)) in enumerate([("X", "1"), ("X", "2"), ("Y", "1"), ("Y", "2")])), ",") *
              """],"adjacency":[[],[],[],[]]}""")
        levels = ["county", "prec"]
        recorded, none = atlasWith("ms.jsonl", levels, maps), atlasWith("msnone.jsonl", nothing, maps)
        bodyOf(f) = readlines(f)[4:end]
        pop = (; population_file = graph, population_attr = "pop")
        want, got = joinpath(dir, "want.jsonl"), joinpath(dir, "got.jsonl")
        for kw in ((; graph), (; graph, pop...))
            relabelAtlas(recorded, want; kw...)
            @test_logs relabelAtlas(none, got; node_col = levels, kw...)
            @test bodyOf(got) == bodyOf(want)
        end
        @test_logs relabelAtlas(recorded, got; graph, node_col = levels)
        A, B = assignmentMatrix(recorded; graph), assignmentMatrix(none; graph, node_col = levels)
        @test A.units == B.units && A.districts == B.districts && length(A.units) == 4
        csv = joinpath(dir, "a.csv")
        @test extractAssignments(none, csv; graph, node_col = levels).nmaps == 2
        @test startswith(readline(csv), "name,X:1,X:2,Y:1,Y:2")

        # One column, given as a string.
        single = atlasWith("single.jsonl", nothing, [Districting(("1",) => 1, ("2",) => 2)])
        onecol = joinpath(dir, "one.json")
        write(onecol, """{"nodes":[{"id":0,"prec":"1"},{"id":1,"prec":"2"}],"adjacency":[[],[]]}""")
        @test assignmentMatrix(single; graph = onecol, node_col = "prec").districts == [1 2]

        # Columns other than the recorded ones are used, with a warning.
        wrong = atlasWith("wrong.jsonl", ["COUNTY", "PREC"], maps)
        @test_logs (:warn, r"given, county, prec; the atlas records its \"levels in graph\" as COUNTY, PREC\.") begin
            relabelAtlas(wrong, got; graph, node_col = levels)
        end
        # Errors: none to use, missing from the graph, empty, and without a graph.
        for (name, f) in (("relabelAtlas", (a; kw...) -> relabelAtlas(a, joinpath(dir, "x.jsonl"); kw...)),
                          ("assignmentMatrix", assignmentMatrix))
            msg = message(() -> f(none; graph))
            @test startswith(msg, "$name: the atlas does not record its \"levels in graph\"") && occursin("node_col = ", msg)
            @test occursin("node column \"COUNTY\"", message(() -> f(wrong; graph)))
            @test occursin("empty column", message(() -> f(none; graph, node_col = ["county", ""])))
            @test startswith(message(() -> f(none; node_col = levels)), "$name: node_col = ")
        end
        @test !isfile(joinpath(dir, "x.jsonl"))
    end

    @testset "the NC example: what its header records fits the NC graph" begin
        @test atlasLevels(example("atlas_ordered.jsonl.gz")) == ["county", "prec_id"]
        @test atlasLevels(example("cycleWalk_ct_slice.jsonl.gz")) == String[]
    end
end
