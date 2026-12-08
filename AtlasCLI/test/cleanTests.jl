# `mapatlas clean` (the library function, cleanAtlas, is tested in AtlasUtilities).

@testset "mapatlas clean" begin
    dir = mktempdir()
    meta = joinpath(@__DIR__, "..", "..", "examples", "cycleWalk_ct_metadata.jsonl.gz")
    params(path) = (io = smartOpen(path, "r"); a = openAtlas(io); close(io); a.atlasParam)

    @testset "takes out the personal entries; --remove and --keep" begin
        out = joinpath(dir, "m.jsonl.gz")
        printed = capture_stdout(() -> @test atlas_cmd("clean", meta, out) == 0)
        @test occursin("cleaned 1 maps (format v1)", printed) && occursin("user_full_name", printed)
        p = params(out)
        @test !haskey(p, "user") && !haskey(p, "user_full_name") && !haskey(p, "script") && haskey(p, "notes")
        @test atlas_cmd("clean", meta, out, "--remove", "notes, run_label", "--keep", "script", "--quiet") == 0
        p = params(out)
        @test !haskey(p, "notes") && !haskey(p, "run_label") && haskey(p, "script") && !haskey(p, "user")
    end

    @testset "--keep-script and --keep-config" begin
        out = joinpath(dir, "s.jsonl")
        @test atlas_cmd("clean", meta, out, "--keep-script", "--keep-config", "--quiet") == 0
        p = params(out)
        @test haskey(p, "script") && !haskey(p, "user") && !haskey(p, "user_full_name")
        err = try atlas_cmd("clean", meta, out, "--keep-script", "--remove", "script"); nothing catch e; e end
        @test err isa ErrorException &&
              err.msg == "mapatlas clean: --keep-script keeps \"script\", which --remove names."
    end

    @testset "v2 stays v2" begin
        v2 = joinpath(dir, "v2.jsonl")
        @test atlas_cmd("convert", meta, v2, "--quiet") == 0
        out = joinpath(dir, "v2.clean.jsonl")
        @test atlas_cmd("clean", v2, out, "--quiet") == 0
        io = smartOpen(out, "r"); @test openAtlas(io).formatVersion == "2"; close(io)
    end

    @testset "errors name the command and its flags" begin
        err = try atlas_cmd("clean", meta, joinpath(dir, "x.jsonl"), "--remove", "user", "--keep", "user"); nothing
              catch e; e end
        @test err isa ErrorException && err.msg == "mapatlas clean: --remove and --keep both name \"user\"."
        err = try atlas_cmd("clean", meta, joinpath(dir, "x.jsonl"), "--keep", "scirpt", "--quiet"); nothing
              catch e; e end
        @test err isa ErrorException && err.msg == "mapatlas clean: --keep names \"scirpt\", which the atlas " *
                                                   "parameters do not have; nothing was written."
    end
end
