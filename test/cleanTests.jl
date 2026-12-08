# cleanAtlas (src/clean.jl): a copy of an atlas without the personal information in its header.
using Test
using AtlasIO
using AtlasUtilities: cleanAtlas, isAbsolutePath, fileName, cleanParams, tempPath
import JSON

"The three header lines of the atlas at `path`, and the bytes after them (the maps)."
function cleanParts(path)
    io = smartOpen(path, "r")
    lines = [readline(io) for _ in 1:3]
    rest = read(io)
    close(io)
    return lines, rest
end

"An atlas at `path` whose atlas parameters are `params` (an ordered JSON object), with three small maps."
function personalAtlas(path, params; description = "run")
    io = smartOpen(path, "w")
    newAtlas(io, AtlasHeader(description, "2026-01-02T03:04:05", Dict{String,Any}, Dict{String,Any}), params)
    for k in 1:3
        addMap(io, Map("m$k", Districting(("a",) => 1, ("b",) => 2, ("c",) => (k % 2) + 1), k,
                       Dict{String,Any}("x" => [1.5, k])))
    end
    close(io)
end

"Atlas parameters with every kind of personal information `cleanAtlas` takes out, in a fixed order."
function personalParams()
    p = JSON.Object{String,Any}()
    p["districts"] = 2
    p["energies"] = ["get_isoperimetric_score"]
    p["user"] = "jdoe"
    p["user_full_name"] = "Jane Doe"
    p["script_name"] = "/home/jdoe/runs/run_ct.jl"
    p["toml_config_file"] = "configs/ct.toml"
    p["notes"] = "a note"
    p["population bounds"] = [10, 12]
    p["added map data"] = Any[JSON.Object{String,Any}("by" => "addMapData", "graph" => "/home/jdoe/data/ct.json",
                                                      "fields" => ["f"])]
    p["windows"] = "C:\\Users\\jdoe\\graph.json"
    p["/home/jdoe/key.json"] = 1
    p["relative"] = "data/ct.json"
    p["script"] = "println(\"/home/jdoe\")\n"
    p["script_includes"] = JSON.Object{String,Any}("lib/util.jl" => "# util\n")
    p["script_includes_unresolved"] = ["/home/jdoe/missing.jl"]
    p["toml_config"] = "[plans]\n"
    return p
end

@testset "cleanAtlas" begin
    dir = mktempdir()

    @testset "isAbsolutePath and fileName" begin
        @test isAbsolutePath("/home/jdoe/ct.json") && isAbsolutePath("~/ct.json") && isAbsolutePath("C:\\x\\y.json")
        @test isAbsolutePath("c:/x/y.json") && isAbsolutePath("\\\\server\\share\\y.json")
        @test !isAbsolutePath("data/ct.json") && !isAbsolutePath("ct.json") && !isAbsolutePath("")
        @test !isAbsolutePath("/a\n/b") && !isAbsolutePath("see /home/jdoe") && !isAbsolutePath("https://x.org/a")
        @test fileName("/home/jdoe/ct.json") == "ct.json" && fileName("C:\\x\\y.json") == "y.json"
        @test fileName("/home/jdoe/data/") == "data" && fileName("ct.json") == "ct.json" && fileName("/") == "/"
    end

    src = joinpath(dir, "run.jsonl.gz")
    personalAtlas(src, personalParams())

    @testset "takes out identity, code and directories; keeps the rest, in order" begin
        dst = joinpath(dir, "shared.jsonl.gz")
        r = cleanAtlas(src, dst)
        @test r.maps == 3 && r.formatVersion == "1" && isempty(r.absent)
        @test r.removed == ["user", "user_full_name", "script", "script_includes", "script_includes_unresolved",
                            "toml_config"]
        @test r.shortened == ["script_name", "toml_config_file", "added map data[1].graph", "windows",
                              "key.json (a key)"]
        lines, maps = cleanParts(dst)
        p = JSON.parse(lines[3])
        @test collect(keys(p)) == ["districts", "energies", "script_name", "toml_config_file", "notes",
                                   "population bounds", "added map data", "windows", "key.json", "relative"]
        @test p["script_name"] == "run_ct.jl" && p["toml_config_file"] == "ct.toml"
        @test p["added map data"][1]["graph"] == "ct.json" && p["added map data"][1]["fields"] == ["f"]
        @test p["windows"] == "graph.json" && p["relative"] == "data/ct.json"     # a relative path is kept
        @test p["notes"] == "a note" && p["population bounds"] == [10, 12]
        @test !occursin("jdoe", lines[3]) && !occursin("Jane", lines[3])
        @test lines[1:2] == cleanParts(src)[1][1:2]                                # banner and header untouched
        @test maps == cleanParts(src)[2]                                           # the maps byte for byte
        io = smartOpen(dst, "r"); a = openAtlas(io); ms = Map[]; while !eof(a) push!(ms, nextMap(a)) end; close(io)
        @test [m.weight for m in ms] == [1, 2, 3] && ms[2].data["x"] == [1.5, 2]
        @test isempty(extractScripts(dst, mktempdir()).written)                   # nothing left to extract
    end

    @testset "format v2 stays v2; plain and .bz2" begin
        v2 = joinpath(dir, "run_v2.jsonl")
        convertAtlas(src, v2; formatVersion = 2)
        for out in (joinpath(dir, "v2.clean.jsonl"), joinpath(dir, "v2.clean.jsonl.bz2"))
            r = cleanAtlas(v2, out)
            @test r.formatVersion == "2" && r.maps == 3
            @test cleanParts(out)[2] == cleanParts(v2)[2]
            io = smartOpen(out, "r"); @test openAtlas(io).formatVersion == "2"; close(io)
        end
    end

    @testset "remove and keep" begin
        dst = joinpath(dir, "kr.jsonl")
        r = cleanAtlas(src, dst; remove = ["notes", "no_such_key"], keep = ["script", "toml_config_file", "windows"])
        p = JSON.parse(cleanParts(dst)[1][3])
        @test !haskey(p, "notes") && "notes" in r.removed && r.absent == ["no_such_key"]
        @test p["script"] == "println(\"/home/jdoe\")\n"                         # kept exactly
        @test p["toml_config_file"] == "configs/ct.toml" && p["windows"] == "C:\\Users\\jdoe\\graph.json"
        @test !("script" in r.removed) && !haskey(p, "user")
        err = try cleanAtlas(src, dst; remove = ["user"], keep = ["user"]); nothing catch e; e end
        @test err isa ErrorException && occursin("cleanAtlas", err.msg) && occursin("\"user\"", err.msg)
    end

    @testset "keep_script and keep_config" begin
        dst = joinpath(dir, "sc.jsonl")
        r = cleanAtlas(src, dst; keep_script = true)
        p = JSON.parse(cleanParts(dst)[1][3])
        @test r.removed == ["user", "user_full_name", "script_includes_unresolved", "toml_config"]
        @test p["script"] == "println(\"/home/jdoe\")\n" && p["script_includes"]["util.jl"] == "# util\n"
        @test !haskey(p, "script_includes_unresolved")                           # source lines: dropped
        r = cleanAtlas(src, dst; keep_config = true)
        p = JSON.parse(cleanParts(dst)[1][3])
        @test p["toml_config"] == "[plans]\n" && !haskey(p, "script") && !haskey(p, "script_includes")
        @test p["toml_config_file"] == "ct.toml"
        r = cleanAtlas(src, dst; keep_script = true, keep_config = true)
        @test r.removed == ["user", "user_full_name", "script_includes_unresolved"]
        err = try cleanAtlas(src, dst; remove = ["script"], keep_script = true); nothing catch e; e end
        @test err isa ErrorException && occursin("keep_script = true", err.msg) && occursin("\"script\"", err.msg)
    end

    @testset "nothing to clean: the file's text is unchanged" begin
        plain = joinpath(dir, "plain.jsonl")
        personalAtlas(plain, Dict{String,Any}("districts" => 2, "gamma" => 0.0, "energy weights" => [0.05]))
        r = cleanAtlas(plain, joinpath(dir, "plain.clean.jsonl"))
        @test isempty(r.removed) && isempty(r.shortened)
        @test read(plain) == read(joinpath(dir, "plain.clean.jsonl"))
        @test cleanParams("{\"a\": 1.0,  \"b\":2}")[1] == "{\"a\": 1.0,  \"b\":2}"  # not even reformatted
        # two keys with the same file name stay two keys
        line, _, sh, _ = cleanParams("{\"/a/k.json\": 1, \"/b/k.json\": 2, \"n\": {\"/c/x\": 3}}")
        @test JSON.parse(line) == Dict("k.json" => 1, "k.json_2" => 2, "n" => Dict("x" => 3))
        @test sh == ["k.json (a key)", "k.json_2 (a key)", "n.x (a key)"]
    end

    @testset "a path in the header description" begin
        p = joinpath(dir, "desc.jsonl")
        personalAtlas(p, Dict{String,Any}("districts" => 2); description = "/home/jdoe/runs/ct")
        r = cleanAtlas(p, joinpath(dir, "desc.clean.jsonl"))
        @test r.shortened == ["description"]
        @test JSON.parse(cleanParts(joinpath(dir, "desc.clean.jsonl"))[1][2])["description"] == "ct"
    end

    @testset "in place, and errors leave nothing behind" begin
        inplace = joinpath(dir, "inplace.jsonl.gz")
        cp(src, inplace)
        @test cleanAtlas(inplace, inplace).maps == 3
        @test !occursin("jdoe", cleanParts(inplace)[1][3]) && !isfile(tempPath(inplace))

        bad = joinpath(dir, "bad.jsonl")
        write(bad, "\"banner\"\n{\"description\":\"\"}\n")
        out = joinpath(dir, "bad.clean.jsonl")
        err = try cleanAtlas(bad, out); nothing catch e; e end
        @test err isa AtlasFormatError && occursin(bad, err.msg) && occursin("line 3", err.msg)
        @test !isfile(out) && !isfile(tempPath(out))
        write(bad, "\"banner\"\n{\"description\":\"\",\"date\":\"x\"}\nnot json\n")
        @test_throws AtlasFormatError cleanAtlas(bad, out)
        @test !isfile(out) && !isfile(tempPath(out))
        @test_throws ErrorException cleanAtlas(joinpath(dir, "missing.jsonl"), out)
    end

    # CycleWalk's formats (its src/io/writer.jl): the include names are paths relative to the script's directory,
    # and what it could not follow is recorded as the whole source line.
    @testset "keep_script: no directories from the include records" begin
        p = JSON.Object{String,Any}()
        p["script"] = "include(\"../../jdoe_lib/util.jl\")\n"
        p["script_includes"] = JSON.Object{String,Any}("../../jdoe_lib/util.jl" => "# a\n", "lib/util.jl" => "# b\n")
        p["script_includes_unresolved"] = ["include(\"/home/jdoe/missing.jl\")"]
        p["script_includes_skipped"] = ["../../jdoe_big/data.jl"]
        line, removed, _, _ = cleanParams(JSON.json(p); keep_script = true)
        q = JSON.parse(line)
        @test collect(keys(q["script_includes"])) == ["util.jl", "util.jl_2"]
        @test collect(values(q["script_includes"])) == ["# a\n", "# b\n"]
        @test q["script_includes_skipped"] == ["data.jl"]
        @test !haskey(q, "script_includes_unresolved") && removed == ["script_includes_unresolved"]
        @test q["script"] == p["script"]                                           # the source text is not changed
    end

    @testset "a path that ends in a user name" begin
        @test fileName("/work/jdoe") == "[user]" && fileName("/Users/jdoe/") == "[user]"
        @test fileName("/hpc/home/jdoe") == "[user]" && fileName("C:\\Users\\jdoe") == "[user]"
        @test fileName("~jdoe/") == "[user]"
        line, = cleanParams("{\"user\": \"jdoe\", \"out\": \"/scratch/jdoe\", \"/work/jdoe\": 1}")
        @test JSON.parse(line) == Dict("out" => "[user]", "[user]" => 1)
    end

    @testset "~name/ and file: paths" begin
        @test isAbsolutePath("~jdoe/data/ct.json") && isAbsolutePath("file:///Users/jdoe/ct.json")
        @test isAbsolutePath("FILE:/Users/jdoe/ct.json") && !isAbsolutePath("~5/day")
        line, = cleanParams("{\"a\": \"~jdoe/data/ct.json\", \"b\": \"file:///Users/jdoe/ct.json\"}")
        @test JSON.parse(line) == Dict("a" => "ct.json", "b" => "ct.json")
    end

    @testset "a shortened key never overwrites another entry" begin
        line, = cleanParams("{\"/a/ct.json\": 1, \"ct.json\": 2}")
        @test JSON.parse(line) == Dict("ct.json_2" => 1, "ct.json" => 2)
        line, = cleanParams("{\"n\": {\"/a/k\": 1, \"k\": 2}}")
        @test JSON.parse(line) == Dict("n" => Dict("k_2" => 1, "k" => 2))
        line, = cleanParams("{\"/a/script_name\": 1, \"script_name\": \"/b/run.jl\"}")
        @test JSON.parse(line) == Dict("script_name_2" => 1, "script_name" => "run.jl")
    end

    @testset "free text that starts with a path keeps its words" begin
        note = "/Users/jdoe/ct.json was used, population tolerance 2/100"
        line, = cleanParams(JSON.json(Dict("notes" => note)))
        @test JSON.parse(line)["notes"] == "ct.json was used, population tolerance 2/100"
        p = joinpath(dir, "prose.jsonl")
        personalAtlas(p, Dict{String,Any}("districts" => 2); description = note)
        cleanAtlas(p, p)
        @test JSON.parse(cleanParts(p)[1][2])["description"] == "ct.json was used, population tolerance 2/100"
        # elsewhere a path with spaces is still one path
        line, = cleanParams(JSON.json(Dict("graph" => "/home/jdoe/My Data/ct.json")))
        @test JSON.parse(line)["graph"] == "ct.json"
    end

    @testset "a keep key the header lacks is an error, and nothing is written" begin
        inplace = joinpath(dir, "typo.jsonl.gz")
        cp(src, inplace)
        before = read(inplace)
        err = try cleanAtlas(inplace, inplace; keep = ["scirpt"]); nothing catch e; e end
        @test err isa ErrorException && occursin("keep = ", err.msg) && occursin("\"scirpt\"", err.msg)
        @test read(inplace) == before && !isfile(tempPath(inplace))
    end

    @testset "damaged compressed input: the error names the file" begin
        good = read(src)
        out = joinpath(dir, "damaged.clean.jsonl")
        for (name, bytes) in (("header", [good[1:10]; fill(0xff, 40)]), ("truncated", good[1:(end - 12)]))
            bad = joinpath(dir, "damaged_$name.jsonl.gz")
            write(bad, bytes)
            err = try cleanAtlas(bad, out); nothing catch e; e end
            @test err isa AtlasFormatError && occursin(bad, err.msg)
            @test !isfile(out) && !isfile(tempPath(out))
        end
    end
end
