# `mapatlas movie` makes real movies, with the ffmpeg of FFMPEG_jll; its other errors are in the snapshots.
@testset "mapatlas movie" begin
    atlas = joinpath(REPO, "examples", "cycleWalk_ct_slice.jsonl.gz")
    geometry = ["--geo", joinpath(REPO, "Data", "shapefile_CT.zip"), "--key", "NAME"]
    mktempdir() do dir
        for (name, extra) in (("a.mp4", ["--range", "1:5", "--show", "get_log_spanning_forests"]),
                              ("b.gif", ["--every", "10", "--no-caption", "--no-borders", "--width", "300"]))
            out = joinpath(dir, name)
            @test AtlasCLI.command_main(["movie", atlas, geometry..., "-o", out, "--quiet", extra...]) == 0
            @test filesize(out) > 1000
        end
    end
end
