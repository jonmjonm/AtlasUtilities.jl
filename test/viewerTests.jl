# The map viewer's geometry and map encoding.
using Test
using AtlasIO
using AtlasUtilities
using AtlasUtilities: ViewerEncoder, resolveMap, encodeMap!, encodeAtlas, keyLookup, simplifyShapes, nrows,
                      nvertices, readJSONFile, jsonKeyString
using Shapefile
using Base64
using Downloads
using Sockets
using AtlasUtilities: base64, selectMaps
import JSON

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
                @test first.(encodeAll(examplePath(f), g; cores = 1, select = 1:5)[1]) == first.(a)[1:5]
            end
        end
    end

    @testset "a wrong key says what both sides call their nodes" begin
        g = keyedGeometry(["n"], [["x"], ["y"]])
        msg = try encodeAll(examplePath("cycleWalk_ct_slice.jsonl.gz"), g); "" catch e; sprint(showerror, e) end
        @test occursin("no node of the atlas matches", msg) && occursin("keyed by n", msg)
    end

    @testset "base64" begin
        for n in 0:10
            bytes = rand(UInt8, n)
            @test base64(bytes) == base64encode(bytes)
        end
    end

    @testset "page metadata: numbers JSON cannot hold" begin
        skipped = Set{String}()
        m = (; name = "m", weight = -Inf, data = Dict{String,Any}("a" => NaN, "v" => [Inf, 1.0]))
        out = AtlasUtilities.pageMetadata(m, 2, skipped)
        @test out.weight == "-Inf" && out.data["a"] === nothing && out.data["v"] == [nothing, 1.0]
        @test isempty(skipped)
    end

    @testset "choosing the maps" begin
        @test selectMaps(100) == (1:1:100, false)
        @test selectMaps(100; every = 10) == (1:10:100, false)
        @test selectMaps(100; range = 20:30) == (20:1:30, false)
        @test selectMaps(100; range = 90:500, every = 5) == (90:5:100, false)
        select, thinned = selectMaps(10_001; max_maps = 1000)
        @test thinned && step(select) == 11 && length(select) <= 1000
        @test selectMaps(100; max_maps = 0) == (1:1:100, false)
        @test_throws ErrorException selectMaps(100; every = 0)
        @test_throws ErrorException selectMaps(100; range = 200:300)
        @test_throws ErrorException selectMaps(0)
    end

    # A 10 x 10 grid atlas over Data/grid_graph_10_by_10.json: two districts whose numbers swap from map to map.
    function gridAtlas(path, n; formatVersion = 1, params = Dict{String,Any}(), data = k -> Dict{String,Any}())
        io = smartOpen(path, "w")
        newAtlas(io, AtlasHeader("grid", Dict{String,Any}, Dict{String,Any}; weightType = Float64),
                 merge(Dict{String,Any}("districts" => 2), params); formatVersion)
        for k in 1:n
            d = Districting(("($r,$c)",) => (r < 5) == isodd(k) ? 1 : 2 for r in 0:9 for c in 0:9)
            addMap(io, Map("step$k", d, Float64(k), data(k)); formatVersion)
        end
        close(io)
        return path
    end
    gridGraph = dataPath("grid_graph_10_by_10.json")

    "The data blocks of a viewer page, unpacked: (config, geometry, map bytes, metadata)."
    function pageData(path)
        text = read(path, String)
        block(id) = match(Regex("<script type=\"[^\"]*\" id=\"$id\">([^<]*)</script>"), text)[1]
        unpack(id) = mktempdir() do dir
            write(joinpath(dir, "x.gz"), base64decode(block(id)))
            io = smartOpen(joinpath(dir, "x.gz"), "r")
            out = read(io)
            close(io)
            out
        end
        return (config = JSON.parse(block("config")), geometry = JSON.parse(block("geometry")),
                maps = unpack("maps-data"),
                meta = [JSON.parse(l) for l in split(String(unpack("meta-data")), '\n'; keepempty = false)])
    end

    @testset "the page holds what the encoder gives" begin
        mktempdir() do dir
            atlas = gridAtlas(joinpath(dir, "g.jsonl.gz"), 12;
                              data = k -> Dict{String,Any}("score" => k / 3, "per" => [k, 2k], "none" => nothing,
                                                           "text" => "</script><b>", "nested" => Dict("a" => 1)))
            out = joinpath(dir, "g.html")
            estimate = Ref{Any}(nothing)
            r = writeAtlasViewer(atlas, gridGraph, out; key = "node_name", title = "<t> & co",
                                 starting = e -> (estimate[] = e))
            @test (r.maps, r.atlas_maps, r.stride, r.thinned, r.rows, r.districts) == (12, 12, 1, false, 100, 2)
            @test r.bytes == filesize(out)
            @test r.skipped_fields == ["nested"]
            @test estimate[].maps == 12 && estimate[].estimated_bytes > 0
            @test occursin("nested", sprint(show, MIME"text/plain"(), r))
            page = pageData(out)
            @test page.config["total"] == 12 && page.config["mode"] == "embedded" && page.config["weights"] == "linear"
            @test (page.config["first"], page.config["stride"], page.config["bytesPerRow"]) == (1, 1, 1)
            @test length(page.geometry["rings"]) == 100 && length(page.maps) == 1200
            expected, _ = encodeAll(atlas, loadViewerGeometry(gridGraph; key = "node_name"))
            @test page.maps == reduce(vcat, first.(expected))
            @test page.maps[1:100] == page.maps[101:200]            # the swapped numbers are aligned
            @test page.meta[2]["data"]["per"] == [4, 2]             # and the per-district data with them
            @test page.meta[3]["data"]["score"] == 1.0 && page.meta[3]["data"]["none"] === nothing
            @test page.meta[1]["data"]["text"] == "</script><b>"
            text = read(out, String)
            @test count("</script>", text) == 5                     # only the page's own: data cannot end one
            @test occursin("<title>&lt;t&gt; &amp; co</title>", text)

            r = writeAtlasViewer(atlas, gridGraph, out; key = "node_name", range = 3:11, every = 4)
            @test (r.maps, r.stride) == (3, 4)
            page = pageData(out)
            @test (page.config["first"], page.config["stride"]) == (3, 4)
            @test [m["name"] for m in page.meta] == ["step3", "step7", "step11"]
            r = writeAtlasViewer(atlas, gridGraph, out; key = "node_name", max_maps = 5)
            @test r.thinned && r.stride == 3 && r.maps == 4
            @test occursin("thinned", sprint(show, MIME"text/plain"(), r))

            v2 = gridAtlas(joinpath(dir, "g2.jsonl"), 12; formatVersion = 2)
            v1 = gridAtlas(joinpath(dir, "g1.jsonl"), 12)
            a, b = joinpath(dir, "a.html"), joinpath(dir, "b.html")
            writeAtlasViewer(v1, gridGraph, a; key = "node_name")
            writeAtlasViewer(v2, gridGraph, b; key = "node_name")
            @test pageData(a).maps == pageData(b).maps && pageData(a).meta == pageData(b).meta

            logs = gridAtlas(joinpath(dir, "log.jsonl"), 3;
                             params = Dict{String,Any}("map weights" => "logarithmic"))
            writeAtlasViewer(logs, gridGraph, out; key = "node_name")
            @test pageData(out).config["weights"] == "log"
        end
    end

    @testset "failures leave no page, or the maps before the damaged one" begin
        mktempdir() do dir
            atlas = gridAtlas(joinpath(dir, "g.jsonl"), 6)
            lines = readlines(atlas)
            lines[3 + 4] = lines[3 + 4][1:40]                        # damage map 4
            write(atlas, join(lines, "\n") * "\n")
            out = joinpath(dir, "g.html")
            write(out, "previous")
            err = try writeAtlasViewer(atlas, gridGraph, out; key = "node_name"); nothing catch e; e end
            @test err !== nothing && occursin("map 4", sprint(showerror, err))
            @test read(out, String) == "previous"
            @test sort(readdir(dir)) == ["g.html", "g.jsonl"]
            @test_throws Exception writeAtlasViewer(atlas, gridGraph, out; key = "node_name", keep_partial = true)
            partial = joinpath(dir, "g.incomplete.html")
            @test pageData(partial).config["total"] == 3
            @test_throws ErrorException writeAtlasViewer(atlas, gridGraph, atlas; key = "node_name")
            @test_throws ErrorException writeAtlasViewer(atlas, gridGraph, out)            # no key
            @test_throws ErrorException writeAtlasViewer(atlas, gridGraph, out; key = "node_name", align = :x)
        end
    end

    "GET (or `method`) `path` of `server`, with its token unless `token` says otherwise: (status, bytes)."
    function request(server, path; query = "", token = server.token, method = "GET")
        out = IOBuffer()
        r = Downloads.request("http://127.0.0.1:$(server.port)$path?t=$token$query"; output = out, method,
                              throw = false, timeout = 60)
        return r.status, take!(out)
    end
    json(server, path; query = "") = JSON.parse(String(request(server, path; query)[2]))

    "The status of `server` once it has finished reading."
    function finished(server)
        for _ in 1:600
            status = json(server, "/status")
            status["done"] && return status
            sleep(0.05)
        end
        error("the server did not finish reading")
    end

    @testset "the live server serves what the page file holds" begin
        mktempdir() do dir
            data = k -> Dict{String,Any}("score" => k / 3, "a b&c" => k, "per" => [k, 2k], "note" => "n$k")
            n = 1300                                             # more than one batch, more than one fetch
            atlas = gridAtlas(joinpath(dir, "g.jsonl.gz"), n; data)
            out = joinpath(dir, "g.html")
            writeAtlasViewer(atlas, gridGraph, out; key = "node_name")
            page = pageData(out)
            ready = Ref{Any}(nothing)
            server = serveAtlasViewer(atlas, gridGraph; key = "node_name", block = false,
                                      ready = s -> (ready[] = s))
            try
                @test ready[] === server && isopen(server)
                @test server.url == "http://127.0.0.1:$(server.port)/?t=$(server.token)"
                @test length(server.token) == 32
                status = finished(server)
                @test status["read"] == n && status["atlasMaps"] == n && status["error"] === nothing
                @test status["fields"] == ["a b&c", "score"]
                maps = reduce(vcat, (request(server, "/maps"; query = "&from=$f&count=1000")[2] for f in (0, 1000)))
                @test maps == page.maps
                meta = [json(server, "/meta"; query = "&from=$f&count=1000") for f in (0, 1000)]
                @test reduce(vcat, meta) == page.meta
                @test request(server, "/maps"; query = "&from=5&count=2")[2] == page.maps[501:700]
                @test length(request(server, "/maps"; query = "&from=0&count=99999")[2]) == 100 * 1024
                @test isempty(request(server, "/maps"; query = "&from=$n&count=5")[2])
                @test json(server, "/meta"; query = "&from=$n&count=5") == []
                @test json(server, "/series"; query = "&field=a%20b%26c") == 1:n
                @test json(server, "/series") == Float64.(1:n)               # no field: the weights
                @test request(server, "/series"; query = "&field=per")[1] == 404

                status_, body = request(server, "/")
                html = String(body)
                @test status_ == 200 && occursin("\"mode\":\"live\"", html)
                @test occursin("<script type=\"application/octet-stream\" id=\"maps-data\"></script>", html)

                # Nothing is answered without the token, and only GET.
                for path in ("/", "/status", "/maps", "/meta", "/series")
                    @test request(server, path; token = "0"^32)[1] == 403
                end
                @test request(server, "/status"; method = "POST")[1] == 405
                @test request(server, "/nothing")[1] == 404
                @test request(server, "/maps"; query = "&from=-1&count=1")[1] == 400
                @test request(server, "/meta"; query = "&from=0")[1] == 400

                # A request that is not HTTP, or never ends, gets no answer and breaks nothing.
                sock = connect(ip"127.0.0.1", server.port)
                write(sock, "x"^20_000)
                @test isempty(try read(sock) catch e; e isa Base.IOError ? UInt8[] : rethrow() end)
                close(sock)
                @test request(server, "/status")[1] == 200

                @test_throws ErrorException serveAtlasViewer(atlas, gridGraph; key = "node_name", block = false,
                                                             port = server.port)
            finally
                close(server)
            end
            @test !isopen(server)
            wait(server)
            close(server)                                        # closing twice is fine
            @test sort(readdir(dir)) == ["g.html", "g.jsonl.gz"]
        end
    end

    @testset "the live server: formats, selections and failures" begin
        mktempdir() do dir
            served(atlas; kwargs...) = begin
                server = serveAtlasViewer(atlas, gridGraph; key = "node_name", block = false, kwargs...)
                try
                    status = finished(server)
                    return status, request(server, "/maps"; query = "&from=0&count=1000")[2],
                           json(server, "/meta"; query = "&from=0&count=1000")
                finally
                    close(server)
                end
            end
            v1 = gridAtlas(joinpath(dir, "g1.jsonl"), 12)
            v2 = gridAtlas(joinpath(dir, "g2.jsonl"), 12; formatVersion = 2)
            @test served(v1)[2:3] == served(v2)[2:3]
            status, maps, meta = served(v1; every = 4, range = 3:11)
            @test status["read"] == 3 && status["atlasMaps"] == 12 && length(maps) == 300
            @test [m["name"] for m in meta] == ["step3", "step7", "step11"]
            @test served(v1; every = 5)[1]["atlasMaps"] == 12

            @test_throws ErrorException served(v1; range = 20:30)
            @test_throws ErrorException served(v1; every = 0)
            @test_throws ErrorException served(v1; align = :x)
            @test_throws ErrorException served(v1; port = 70_000)
            @test_throws ErrorException serveAtlasViewer(v1, gridGraph; block = false)           # no key
            wrong = try serveAtlasViewer(v1, gridGraph; key = "county", block = false); nothing catch e; e end
            @test wrong !== nothing && occursin("no node of the atlas matches", sprint(showerror, wrong))

            lines = readlines(v1)
            lines[3 + 4] = lines[3 + 4][1:40]                    # damage map 4: the ones before stay viewable
            damaged = joinpath(dir, "damaged.jsonl")
            write(damaged, join(lines, "\n") * "\n")
            status, maps, _ = @test_logs (:error, r"reading stopped") match_mode = :any served(damaged)
            @test status["read"] == 3 && length(maps) == 300 && occursin("map 4", status["error"])
        end
    end

    @testset "closing while reading stops the reader" begin
        mktempdir() do dir
            atlas = gridAtlas(joinpath(dir, "g.jsonl.gz"), 20_000)
            server = serveAtlasViewer(atlas, gridGraph; key = "node_name", block = false)
            close(server)
            @test istaskdone(server.reader) && server.store.failure === nothing
        end
    end

    @testset "district colors" begin
        colors = AtlasUtilities.districtColors
        @test colors(2) == AtlasUtilities.PALETTE[1:2] && length(colors(20)) == 20 == length(unique(colors(20)))
        @test length(colors(120)) == 120 == length(unique(colors(120)))
        @test all(c -> occursin(r"^#[0-9a-f]{6}$", c), colors(300))
        @test AtlasUtilities.hslColor(0, 1.0, 0.5) == "#ff0000" && AtlasUtilities.hslColor(120, 1.0, 0.25) == "#008000"
    end

    # Rows 0-4 of the grid in district 1, the rest in district 2; and the same with the numbers swapped.
    top = Districting(("($r,$c)",) => r < 5 ? 1 : 2 for r in 0:9 for c in 0:9)
    swapped = Districting(k => 3 - v for (k, v) in top)

    @testset "districtsByRow" begin
        g = loadViewerGeometry(gridGraph; key = "node_name")
        labels = districtsByRow(g, top)
        @test length(labels) == 100 && sort(unique(labels)) == [1, 2]
        @test all(labels[r] == top[(g.keys[r][1],)] for r in 1:100)
        @test districtsByRow(g, Map("m", top, 1.0, Dict{String,Any}())) == labels
        @test count(==(0), districtsByRow(g, Districting(("(0,0)",) => 1))) == 99
        @test_throws ErrorException districtsByRow(g, Districting(("nowhere",) => 1))
    end

    @testset "mapSVG" begin
        g = loadViewerGeometry(gridGraph; key = "node_name")
        picture = mapSVG(g, top; width = 500, title = "a < b")
        svg = picture.svg
        @test (picture.units, picture.districts) == (100, 2)
        @test sprint(show, MIME"image/svg+xml"(), picture) == svg && occursin("100 units", sprint(show, picture))
        @test startswith(svg, "<svg xmlns=") && endswith(svg, "</svg>\n") && occursin("width=\"500\"", svg)
        @test occursin("<title>a &lt; b</title>", svg)
        @test count("fill=\"#4e79a7\"", svg) == 1 && count("fill=\"#f28e2b\"", svg) == 1
        @test count("stroke-opacity=\"0.22\"", svg) == 1 && count("stroke-opacity=\"0.8\"", svg) == 1
        plain = mapSVG(g, top; borders = false, county_lines = false).svg
        @test !occursin("stroke-opacity", plain)
        @test occursin("#e4e4e4", mapSVG(g, Districting(("(0,0)",) => 1)).svg)
        @test mapSVG(g, top; districts = 40).districts == 40
        @test_throws ErrorException mapSVG(g, top; districts = 1)
        @test_throws ErrorException mapSVG(g, top; width = 0)
        mktempdir() do dir
            path = joinpath(dir, "map.svg")
            write(path, picture)
            @test read(path, String) == svg
        end
    end

    @testset "the viewer for maps in memory" begin
        mktempdir() do dir
            maps = [Map("a", top, 2.0, Dict{String,Any}("per" => [1, 2])),
                    Map("b", swapped, 1.0, Dict{String,Any}("per" => [3, 4]))]
            out = joinpath(dir, "m.html")
            r = writeAtlasViewer(maps, gridGraph, out; key = "node_name")
            @test (r.maps, r.districts, r.rows) == (2, 2, 100) && r.bytes == filesize(out)
            data = pageData(out)
            @test data.config["total"] == 2 && data.config["colors"] == ["#4e79a7", "#f28e2b"]
            @test data.maps[1:100] == data.maps[101:200]                  # aligned
            @test [m["name"] for m in data.meta] == ["a", "b"] && data.meta[2]["data"]["per"] == [4, 3]

            page = viewMaps([top, swapped], gridGraph; key = "node_name", align = :none, height = 321)
            @test page.maps == 2 && occursin("2 maps", sprint(show, page))
            file = joinpath(dir, "p.html")
            write(file, page)
            data = pageData(file)
            @test data.maps[1:100] != data.maps[101:200]                  # numbers as stored
            @test [m["name"] for m in data.meta] == ["map 1", "map 2"]
            frame = sprint(show, MIME"text/html"(), page)
            @test startswith(frame, "<iframe ") && endswith(frame, "></iframe>") && occursin("height:321px", frame)
            source = match(r"srcdoc=\"([^\"]*)\"", frame)[1]
            @test replace(source, "&quot;" => "\"", "&amp;" => "&") == page.html

            @test_throws ErrorException viewMaps([], gridGraph; key = "node_name")
            @test_throws ErrorException viewMaps([top], gridGraph)
            @test_throws ErrorException viewMaps([top], gridGraph; key = "node_name", align = :x)
        end
    end
end
