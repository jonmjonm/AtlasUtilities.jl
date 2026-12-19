# `mapatlas add`: its string arguments and its command line.
import AtlasCLI
using AtlasCLI: parseFunctionNames, parseVotePairs, parseNodeData, parseNodeCol, add

@testset "mapatlas add" begin

    @testset "parseFunctionNames" begin
        @test parseFunctionNames("get_log_spanning_trees") == ["get_log_spanning_trees"]
        @test parseFunctionNames("a,b,c") == ["a", "b", "c"]
        @test parseFunctionNames("[a, b]") == ["a", "b"]           # bracketed list
        @test parseFunctionNames("[\"a\", \"b\"]") == ["a", "b"]   # quoted, bracketed
        @test parseFunctionNames("  a , b ,") == ["a", "b"]        # trailing comma / spaces
        @test_throws ErrorException parseFunctionNames("")
        @test_throws ErrorException parseFunctionNames("[]")
    end

    @testset "mapatlas add --list-writers prints plain + partisan writers" begin
        out = capture_stdout() do
            cli_list_writers()
        end
        @test occursin("get_log_spanning_trees", out)
        @test occursin("get_partisan_margins", out)
        @test occursin("get_partisan_seats", out)
        @test occursin("--vote-cols", out)
    end

    @testset "mapatlas add --list-writers: short-circuits without functions/atlas1/atlas2" begin
        out = capture_stdout() do
            add(; list_writers = true)
        end
        @test occursin("get_log_spanning_trees", out)
    end

    @testset "mapatlas add: missing functions/atlas1/atlas2 errors clearly (without --list-writers)" begin
        @test_throws ErrorException add()
    end

    @testset "parseNodeData" begin
        @test parseNodeData("") == String[]
        @test parseNodeData("COUNTY, NAME") == ["COUNTY", "NAME"]
    end

    @testset "parseNodeCol" begin
        @test parseNodeCol("") == String[]
        @test parseNodeCol("NAME") == ["NAME"]
        @test parseNodeCol("county, prec_id") == ["county", "prec_id"]
        @test_throws ErrorException parseNodeCol("county,")
    end

    @testset "--node-col: several columns, and the error for one that is not enough" begin
        dir = mktempdir()
        graph, atlas, out = joinpath.(dir, ["g.json", "a.jsonl", "o.jsonl"])
        # A path of four precincts, two in each of two counties that name theirs alike.
        write(graph, """{"directed":false,"multigraph":false,"graph":[],"nodes":[
            {"id":0,"county":"X","prec":"1","pop":1,"D":3,"R":1},{"id":1,"county":"X","prec":"2","pop":1,"D":3,"R":1},
            {"id":2,"county":"Y","prec":"1","pop":1,"D":1,"R":3},{"id":3,"county":"Y","prec":"2","pop":1,"D":1,"R":3}],
            "adjacency":[[{"id":1}],[{"id":0},{"id":2}],[{"id":1},{"id":3}],[{"id":2}]]}""")
        io = smartOpen(atlas, "w")
        newAtlas(io, AtlasHeader("t", Dict{String,Any}, Dict{String,Any}),
                 Dict{String,Any}("districts" => 2, "levels in graph" => ["county", "prec"]))
        addMap(io, Map("m1", Districting(("X",) => 2, ("Y", "1") => 1, ("Y", "2") => 1), 1, Dict{String,Any}()))
        close(io)
        run(cols) = add("get_partisan_margins,get_cut_edge_sum", atlas, out; graph, pop_col = "pop", node_col = cols,
                        vote_cols = "D,R", quiet = true)
        for cols in ("county,prec", "")              # "": the columns the atlas records
            run(cols)
            a = openAtlas(smartOpen(out, "r"))
            m = nextMap(a)
            close(a)
            @test m.data["get_partisan_margins_D_R"] ≈ [25.0, 75.0]
            @test m.data["get_cut_edge_sum"] == 1
        end
        # --add of the extract commands reads them too.
        g = ["--graph", graph, "--pop-col", "pop", "--no-compression", "--quiet"]
        @test atlas_cmd("extract-map-data", atlas, "--add", "get_cut_edge_sum", g...) == 0
        @test occursin("m1,1", read(joinpath(dir, "a", "get_cut_edge_sum.csv"), String))
        @test atlas_cmd("extract-map-data-histogram", atlas, "--add", "get_cut_edge_sum", g...) == 0
        msg = try run("prec"); "" catch e; e.msg end
        @test startswith(msg, "mapatlas add: --node-col \"prec\" does not identify the nodes of \"g.json\"")
        @test occursin("e.g. --node-col county,prec for", msg)
    end

    @testset "missing vote columns: the error shows the format of --vote-cols" begin
        msg = AtlasCLI.cliMessage("WriterSet: \"get_partisan_seats\" needs vote columns; " *
                                  "pass vote_cols = [(\"votes1\", \"votes2\"), ...].", "add")
        @test msg == "mapatlas add: \"get_partisan_seats\" needs vote columns; pass --vote-cols " *
                     "\"votes1,votes2\" (one or more `;`-separated pairs)."
    end

    @testset "parseVotePairs" begin
        @test parseVotePairs("") == Tuple{String,String}[]
        @test parseVotePairs("A,B") == [("A", "B")]
        @test parseVotePairs("A,B;C,D") == [("A", "B"), ("C", "D")]
        @test parseVotePairs(" A , B ; C , D ") == [("A", "B"), ("C", "D")]  # spaces trimmed
        @test parseVotePairs("A,B;") == [("A", "B")]                         # trailing ; ignored
        @test_throws ErrorException parseVotePairs("A")                      # not a pair
        @test_throws ErrorException parseVotePairs("A,B,C")                  # too many cols
    end

end
