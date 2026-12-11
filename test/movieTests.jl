# The movie. Most of it is tested with a stand-in for ffmpeg that keeps the raw frames, so that the pixels can be
# looked at. The real movies use the ffmpeg and ffprobe of FFMPEG_jll, which are always there.
using AtlasUtilities, AtlasIO, Test
import FFMPEG_jll
using Shapefile
using AtlasUtilities: Raster, paint!, drawText!, GLYPHS, RGB8, rgb, districtColors, SAMPLES

@testset "movie" begin
    data(name) = joinpath(pkgdir(AtlasUtilities), "Data", name)
    gridGraph = data("grid_graph_10_by_10.json")
    g = loadViewerGeometry(gridGraph; key = "node_name")
    top = Districting(("($r,$c)",) => r < 5 ? 1 : 2 for r in 0:9 for c in 0:9)
    colors = rgb.(districtColors(2))
    @test colors[1] == (0x4e, 0x79, 0xa7)

    @testset "pixels" begin
        labels = districtsByRow(g, top)
        w = 400
        h = ceil(Int, w * g.height / g.width)
        raster = Raster(g, w, h; borders = false, county_lines = false)
        frame = fill(0x00, 3, w + 4, h + 6)
        paint!(frame, raster, 2, 3, labels, colors)
        pixel(x, y) = (frame[1, x, y], frame[2, x, y], frame[3, x, y])
        @test pixel(1, 1) == (0x00, 0x00, 0x00)                      # outside the picture: untouched
        # Every unit's center has its district's color, and nothing else is on it.
        scale = w / g.width
        for r in 1:100
            ring = g.outlines[r][1]
            cx, cy = sum(p[1] for p in ring) / length(ring), sum(p[2] for p in ring) / length(ring)
            @test pixel(2 + round(Int, cx * scale), 3 + round(Int, cy * scale)) == colors[labels[r]]
        end
        counts = Dict{RGB8,Int}()
        for y in 4:(h + 3), x in 3:(w + 2)
            counts[pixel(x, y)] = get(counts, pixel(x, y), 0) + 1
        end
        @test counts[colors[1]] > 0.4 * w * h && counts[colors[2]] > 0.4 * w * h

        lined = Raster(g, w, h; borders = true, county_lines = true)
        other = fill(0x00, 3, w, h)
        paint!(other, lined, 0, 0, labels, colors)
        plain = fill(0x00, 3, w, h)
        paint!(plain, raster, 0, 0, labels, colors)
        @test sum(Int, other) < sum(Int, plain)                      # lines only darken
        @test all(other .<= max.(plain, 0x00)) || count(other .> plain) < w
        grey = fill(0x00, 3, w, h)
        paint!(grey, raster, 0, 0, zeros(Int, 100), colors)
        @test (grey[1, w ÷ 2, h ÷ 2 + 3], grey[2, w ÷ 2, h ÷ 2 + 3]) == (0xe4, 0xe4)
    end

    @testset "the font" begin
        @test all(c -> haskey(GLYPHS, c), ['0':'9'; 'A':'Z'; collect(" _-.+:/?")])
        @test all(rows -> all(<(32), rows), values(GLYPHS))
        frame = fill(0xff, 3, 40, 10)
        drawText!(frame, "1", 1, 1, 1)
        @test count(==(0x22), frame[1, :, :]) == sum(count_ones, GLYPHS['1'])
        lower, upper = fill(0xff, 3, 40, 10), fill(0xff, 3, 40, 10)
        drawText!(lower, "ab~", 1, 1, 1)
        drawText!(upper, "AB?", 1, 1, 1)
        @test lower == upper
        drawText!(frame, "WIDE TEXT PAST THE EDGE", 30, 8, 3)        # cut off, not an error
    end

    function gridAtlas(path, n)
        io = smartOpen(path, "w")
        newAtlas(io, AtlasHeader("grid", Dict{String,Any}, Dict{String,Any}; weightType = Float64),
                 Dict{String,Any}("districts" => 2))
        for k in 1:n
            d = Districting(key => isodd(k) ? v : 3 - v for (key, v) in top)
            addMap(io, Map("step$k", d, 1.0, Dict{String,Any}("score" => k / 3, "per" => [1, 2])))
        end
        close(io)
        return path
    end

    "A program standing in for ffmpeg: a shell script `body`, with the output file as `\$out`."
    function standIn(dir, name, body)
        path = joinpath(dir, name)
        write(path, "#!/bin/sh\nfor out; do :; done\n" * body * "\n")
        chmod(path, 0o755)
        return path
    end

    if !Sys.iswindows()
        @testset "frames sent to ffmpeg" begin
            mktempdir() do dir
                atlas = gridAtlas(joinpath(dir, "g.jsonl.gz"), 9)
                keep = standIn(dir, "keep", "cat > \"\$out\"")
                out = joinpath(dir, "g.mp4")
                movie(; kwargs...) = writeAtlasMovie(atlas, g, out; ffmpeg = keep, width = 201, kwargs...)
                r = movie()
                @test (r.frames, r.atlas_maps, r.stride, r.width) == (9, 9, 1, 202) && iseven(r.height)
                size_ = 3 * r.width * r.height
                @test filesize(out) == 9 * size_ == r.bytes
                frames = reshape(read(out), size_, 9)
                @test frames[:, 1] != frames[:, 2]                   # the caption's number
                @test occursin("9 of 9 maps", sprint(show, MIME"text/plain"(), r))

                # With no caption, the matched colors make every frame the same; as stored, they alternate.
                bare = movie(; caption = false)
                @test bare.height < r.height
                frames = reshape(read(out), 3 * bare.width * bare.height, 9)
                @test all(frames[:, k] == frames[:, 1] for k in 2:9)
                movie(; caption = false, align = :none)
                frames = reshape(read(out), 3 * bare.width * bare.height, 9)
                @test frames[:, 1] != frames[:, 2] && frames[:, 1] == frames[:, 3]

                r = movie(; range = 2:8, every = 3)
                @test (r.frames, r.stride) == (3, 3)
                r = movie(; max_frames = 4)
                @test r.thinned && r.frames == 3 && occursin("thinned", sprint(show, MIME"text/plain"(), r))
                @test movie(; field = "score").frames == 9

                before = read(out)
                for bad in ((; field = "nope"), (; field = "per"), (; field = "score", caption = false),
                            (; fps = 0), (; width = 100), (; max_frames = -1), (; align = :x), (; range = 20:30),
                            (; ffmpeg = "no-such-program"))
                    @test_throws ErrorException movie(; bad...)
                end
                @test read(out) == before && sort(readdir(dir)) == ["g.jsonl.gz", "g.mp4", "keep"]
                @test_throws ErrorException writeAtlasMovie(atlas, g, joinpath(dir, "g.avi"); ffmpeg = keep)
                @test_throws ErrorException writeAtlasMovie(atlas, gridGraph, out; ffmpeg = keep)     # no key

                # The atlas's own errors are reported, not the program's.
                wrong = try
                    writeAtlasMovie(atlas, data("shapefile_CT.zip"), out; key = "NAME", ffmpeg = keep)
                catch e
                    sprint(showerror, e)
                end
                @test occursin("no node of the atlas matches", wrong)

                fails = standIn(dir, "fails", "echo 'no such codec' >&2; exit 1")
                said = try
                    writeAtlasMovie(atlas, g, out; ffmpeg = fails)
                catch e
                    sprint(showerror, e)
                end
                @test occursin("ffmpeg failed: no such codec", said) && read(out) == before
            end
        end
    end

    @testset "real movies" begin
        mktempdir() do dir
            atlas = gridAtlas(joinpath(dir, "g.jsonl"), 6)
            for name in ("g.mp4", "g.gif")
                r = writeAtlasMovie(atlas, g, joinpath(dir, name); width = 300, fps = 4, field = "score")
                info = readchomp(`$(FFMPEG_jll.ffprobe()) -v error -count_frames -select_streams v:0
                                  -show_entries stream=width,height,nb_read_frames -of csv=p=0 $(r.path)`)
                @test info == "$(r.width),$(r.height),6"
            end
        end
    end

    @testset "which ffmpeg" begin
        @test AtlasUtilities.ffmpegProgram().exec == FFMPEG_jll.ffmpeg().exec          # the default: the JLL's
        @test isfile(only(AtlasUtilities.ffmpegProgram().exec))
        mktempdir() do dir
            own = joinpath(dir, "my_ffmpeg")
            write(own, "")
            chmod(own, 0o755)
            Sys.iswindows() || @test AtlasUtilities.ffmpegProgram(own).exec == [own]   # a path of your own
        end
        err = try AtlasUtilities.ffmpegProgram("no-such-program") catch e; e end
        @test err isa ErrorException && occursin("\"no-such-program\" was not found", err.msg)
    end
end
