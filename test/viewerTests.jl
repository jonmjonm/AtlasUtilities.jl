# The map viewer's geometry and map encoding.
using Test
using AtlasIO
using AtlasUtilities
using AtlasUtilities: ViewerEncoder, resolveMap, encodeMap!, encodeAtlas, keyLookup, simplifyShapes, nrows,
                      nvertices, readJSONFile, jsonKeyString
using Shapefile

const VIEWER_ROOT = dirname(@__DIR__)
dataPath(f) = joinpath(VIEWER_ROOT, "Data", f)
examplePath(f) = joinpath(VIEWER_ROOT, "examples", f)

"A geometry with rows but no shapes, for tests of key lookup and encoding."
keyedGeometry(columns, keys; key_join = "_") =
    AtlasUtilities.ViewerGeometry(columns, keys, [Vector{NTuple{2,Float32}}[] for _ in keys],
                                  Vector{NTuple{2,Float32}}[], 1.0, 1.0, keyLookup(keys, key_join))

"The rows of the NC dual graph in Data/ as a geometry (the NC shapefile is not in the repository)."
function ncGraphGeometry()
    nodes = readJSONFile(dataPath("NC_pct21.json"))["nodes"]
    return keyedGeometry(["county", "prec_id"],
                         [[jsonKeyString(n["county"]), jsonKeyString(n["prec_id"])] for n in nodes])
end

viewerMap(districting; data = Dict{String,Any}(), name = "m") =
    Map(name, Districting(districting), 1, data)

encodeAll(path, g; kw...) = (out = []; e = encodeAtlas((b, m) -> push!(out, (b, m)), path, g; kw...); (out, e.report))

"Total length of the edges only one ring uses: the outer outline, plus any gap between neighbours."
function unsharedLength(rings)
    uses = Dict{NTuple{2,NTuple{2,Float32}},Int}()
    for r in rings, i in eachindex(r)
        a, b = r[i], r[mod1(i + 1, length(r))]
        a == b && continue
        k = a <= b ? (a, b) : (b, a)
        uses[k] = get(uses, k, 0) + 1
    end
    return sum((hypot(a .- b...) for ((a, b), n) in uses if n == 1); init = 0.0f0)
end

allRings(g) = [r for row in g.outlines for r in row]

@testset "viewer" begin

    @testset "key lookup: exact, joined and whole-region keys" begin
        g = keyedGeometry(["county", "prec"], [["A", "1"], ["A", "2"], ["B", "1"]])
        @test (g.lookup[("A", "2")].rows, g.lookup[("A", "2")].kind) == ([2], :exact)
        @test (g.lookup[("A_2",)].rows, g.lookup[("A_2",)].kind) == ([2], :joined)
        @test (g.lookup[("A",)].rows, g.lookup[("A",)].kind) == ([1, 2], :coarse)
        @test !haskey(g.lookup, ("C",))
        @test haskey(keyedGeometry(["c", "p"], [["A", "1"]]; key_join = "-").lookup, ("A-1",))
        # A one-column geometry has only exact keys.
        @test all(m -> m.kind === :exact, values(keyedGeometry(["n"], [["x"], ["y"]]).lookup))
    end

    @testset "grid graph: squares, with county lines between counties" begin
        g = loadViewerGeometry(dataPath("grid_graph_10_by_10.json"); key = "node_name")
        @test nrows(g) == 100
        @test (g.width, g.height) == (1600.0, 1600.0)
        @test all(r -> length(r) == 1 && length(r[1]) == 4, g.outlines)
        for r in g.outlines                              # every cell is a 160 x 160 square
            xs, ys = first.(r[1]), last.(r[1])
            @test maximum(xs) - minimum(xs) ≈ 160 atol = 0.01
            @test maximum(ys) - minimum(ys) ≈ 160 atol = 0.01
        end
        nodes = readJSONFile(dataPath("grid_graph_10_by_10.json"))["nodes"]
        adjacency = readJSONFile(dataPath("grid_graph_10_by_10.json"))["adjacency"]
        crossing = count(nodes[i]["county"] != nodes[e["id"] + 1]["county"] for i in eachindex(nodes)
                         for e in adjacency[i]) ÷ 2
        @test crossing > 0
        @test length(g.county_lines) == crossing
        @test isempty(loadViewerGeometry(dataPath("grid_graph_10_by_10.json"); key = "node_name",
                                         county_column = "").county_lines)
    end

    @testset "a hex lattice gives hexagons" begin
        # Rows offset by half a step, rows sqrt(3)/2 apart: each inner node has six neighbours at distance 1.
        pos = [(c + (isodd(r) ? 0.5 : 0.0), r * sqrt(3) / 2) for r in 0:4 for c in 0:4]
        near(i) = [j for j in eachindex(pos) if j != i && hypot(pos[i] .- pos[j]...) < 1.01]
        graph = """{"nodes":[$(join(("""{"id":$(i-1),"n":"$i","x_location":$(p[1]),"y_location":$(p[2])}"""
                                     for (i, p) in enumerate(pos)), ","))],
                    "adjacency":[$(join(("[" * join(("""{"id":$(j-1)}""" for j in near(i)), ",") * "]"
                                         for i in eachindex(pos)), ","))]}"""
        mktempdir() do dir
            path = joinpath(dir, "hex.json")
            write(path, graph)
            g = loadViewerGeometry(path; key = "n")
            inner = 13                                   # the middle node
            @test length(near(inner)) == 6
            @test length(g.outlines[inner][1]) == 6
        end
    end

    @testset "geometry errors name the columns there are" begin
        err(f) = try f(); "" catch e; sprint(showerror, e) end
        @test occursin("node_name", err(() -> loadViewerGeometry(dataPath("grid_graph_10_by_10.json"); key = "nope")))
        @test occursin("county_column", err(() -> loadViewerGeometry(dataPath("grid_graph_10_by_10.json");
                                                                     key = "node_name", county_column = "nope")))
        @test occursin("does not exist", err(() -> loadViewerGeometry("no-such.json"; key = "x")))
        @test occursin("NAME", err(() -> loadViewerGeometry(dataPath("shapefile_CT.zip"); key = "nope")))
    end

    @testset "simplification keeps shared borders shared" begin
        # Two squares meeting along a finely wiggling border, wiggles smaller than the tolerance.
        border = [(100.0 + 0.1 * (-1)^k, Float64(k)) for k in 0:100]
        left = [(0.0, 0.0); border; (0.0, 100.0)]
        right = [(200.0, 0.0); (200.0, 100.0); reverse(border)]
        outlines, lines = simplifyShapes([[left], [right]]; county = ["a", "b"])
        a, b = outlines[1][1], outlines[2][1]
        @test length(a) < 10 && length(b) < 10
        @test unsharedLength([a, b]) ≈ unsharedLength([left, right] .|> r -> NTuple{2,Float32}.(r)) rtol = 0.01
        @test length(intersect(a, b)) >= 2
        @test !isempty(lines)
        # The same county on both sides: only the outer outline is a county line.
        _, same = simplifyShapes([[left], [right]]; county = ["a", "a"])
        @test length(same) < length(lines)
    end

    @testset "simplification: enclaves and tiny rings" begin
        circle(r, n) = [(50 + r * cos(2pi * k / n), 50 + r * sin(2pi * k / n)) for k in 0:(n - 1)]
        square = [(0.0, 0.0), (100.0, 0.0), (100.0, 100.0), (0.0, 100.0)]
        enclave = circle(20.0, 200)
        outlines, _ = simplifyShapes([[square, reverse(enclave)], [enclave]])
        hole, island = outlines[1][2], outlines[2][1]
        @test Set(hole) == Set(island)               # the hole and what fills it stay identical
        @test 8 < length(island) < 200
        tiny, _ = simplifyShapes([[circle(0.2, 12)]])
        @test length(unique(tiny[1][1])) >= 3        # a ring below the tolerance does not collapse
    end

    @testset "CT shapefile" begin
        g = loadViewerGeometry(dataPath("shapefile_CT.zip"); key = "NAME")
        @test nrows(g) == 695
        @test all(!isempty, g.outlines)
        @test !isempty(g.county_lines)               # the COUNTY column is found despite its capitals
        raw = loadViewerGeometry(dataPath("shapefile_CT.zip"); key = "NAME", tolerance = 0.0)
        @test nvertices(g) < nvertices(raw) / 5
        @test unsharedLength(allRings(g)) <= 1.01 * unsharedLength(allRings(raw))     # no gaps opened
        out, report = encodeAll(examplePath("cycleWalk_ct_slice.jsonl.gz"), g)
        @test report.unmatched == 0 && report.maps_with_uncovered == 0 && report.joined == 0
    end

    ncZip = dataPath("northCarolinaPrecinct2021.zip")
    if isfile(ncZip)
        @testset "NC shapefile (when present)" begin
            g = loadViewerGeometry(ncZip; key = "county,prec_id")
            @test nrows(g) == 2650
            @test 20_000 < nvertices(g) < 80_000
            for f in ("atlas_measureID12.jsonl.gz",
                      "cycleWalk_v0p2_thread3_walkVSinternal_0.01_gamma0.5.jsonl.gz")
                _, report = encodeAll(examplePath(f), g)
                @test report.unmatched == 0 && report.maps_with_uncovered == 0 && report.maps_with_overlap == 0
            end
        end
    end

    @testset "resolving a map" begin
        g = keyedGeometry(["county", "prec"], [["A", "1"], ["A", "2"], ["B", "1"], ["B", "2"]])
        r = resolveMap(g, viewerMap([("A",) => 2, ("B", "1") => 1, ("Z",) => 1]))
        @test r.labels == [2, 2, 1, 0]
        @test (r.match.exact, r.match.coarse, r.match.uncovered, r.match.overlapping) == (1, 1, 1, 0)
        @test r.match.unmatched == [("Z",)]
        # A v1 map may hold a county and one of its precincts: the precinct wins, whatever the Dict order.
        r = resolveMap(g, viewerMap([("A",) => 1, ("A", "2") => 2, ("B",) => 2]))
        @test r.labels == [1, 2, 2, 2]
        @test r.match.overlapping == 1
        @test_throws ErrorException resolveMap(g, viewerMap([("A",) => 0]))
    end

    @testset "encoding, alignment and per-district data" begin
        g = keyedGeometry(["n"], [["a"], ["b"], ["c"], ["d"]])
        m1 = resolveMap(g, viewerMap([("a",) => 1, ("b",) => 1, ("c",) => 2, ("d",) => 2]))
        swapped = resolveMap(g, viewerMap([("a",) => 2, ("b",) => 2, ("c",) => 1, ("d",) => 1];
                                          data = Dict{String,Any}("per" => [10.0, 20.0], "one" => 3.0,
                                                                  "other" => [1, 2, 3])))
        e = ViewerEncoder(g, 2)
        @test encodeMap!(e, m1)[1] == UInt8[1, 1, 2, 2]
        bytes, meta = encodeMap!(e, swapped)
        @test bytes == UInt8[1, 1, 2, 2]
        @test meta.data["per"] == [20.0, 10.0]
        @test meta.data["one"] == 3.0 && meta.data["other"] == [1, 2, 3]
        e = ViewerEncoder(g, 2; align = :none)
        encodeMap!(e, m1)
        bytes, meta = encodeMap!(e, swapped)
        @test bytes == UInt8[2, 2, 1, 1] && meta.data["per"] == [10.0, 20.0]
        @test_throws ErrorException ViewerEncoder(g, 2; align = :nope)
        wide = ViewerEncoder(g, 300)
        @test encodeMap!(wide, m1)[1] == UInt8[1, 0, 1, 0, 2, 0, 2, 0]
    end

    @testset "alignment agrees with relabelAtlas" begin
        g = ncGraphGeometry()
        graph = dataPath("NC_pct21.json")
        multiscale = examplePath("atlas_measureID12.jsonl.gz")
        flat = examplePath("cycleWalk_v0p2_thread3_walkVSinternal_0.01_gamma0.5.jsonl.gz")
        mktempdir() do dir
            for (atlas, kw) in ((multiscale, (; graph)), (flat, (;))), (align, first_map) in
                    ((:previous, false), (:first, true))
                relabeled = joinpath(dir, "relabeled.jsonl.gz")
                relabelAtlas(atlas, relabeled; first_map, kw...)
                ours, report = encodeAll(atlas, g; align)
                theirs, _ = encodeAll(relabeled, g; align = :none)
                @test report.unmatched == 0 && report.maps_with_uncovered == 0
                @test first.(ours) == first.(theirs)
                @test length(ours) == 100
            end
            relabeled = joinpath(dir, "relabeled.jsonl.gz")
            pop = (; population_file = graph, population_attr = "pop2020cen")
            relabelAtlas(multiscale, relabeled; graph, pop...)
            @test first.(encodeAll(multiscale, g; pop...)[1]) == first.(encodeAll(relabeled, g; align = :none)[1])
        end
    end

    @testset "format v1 and v2 give the same bytes" begin
        g = ncGraphGeometry()
        mktempdir() do dir
            for f in ("atlas_measureID12.jsonl.gz", "cycleWalk_v0p2_thread3_walkVSinternal_0.01_gamma0.5.jsonl.gz")
                v2 = joinpath(dir, "v2.jsonl.gz")
                convertAtlas(examplePath(f), v2; formatVersion = 2)
                a, ra = encodeAll(examplePath(f), g)
                b, rb = encodeAll(v2, g)
                @test first.(a) == first.(b)
                @test (ra.exact, ra.joined, ra.coarse, ra.unmatched) == (rb.exact, rb.joined, rb.coarse, rb.unmatched)
                @test ra.unmatched == 0
                @test (f == "atlas_measureID12.jsonl.gz") == (ra.coarse > 0)
                @test (f == "atlas_measureID12.jsonl.gz") == (ra.joined == 0)
                @test first.(encodeAll(examplePath(f), g; cores = 1, max_maps = 5)[1]) == first.(a)[1:5]
            end
        end
    end

    @testset "a wrong key says what both sides call their nodes" begin
        g = keyedGeometry(["n"], [["x"], ["y"]])
        msg = try encodeAll(examplePath("cycleWalk_ct_slice.jsonl.gz"), g); "" catch e; sprint(showerror, e) end
        @test occursin("no node of the atlas matches", msg) && occursin("keyed by n", msg)
    end
end
