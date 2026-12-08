# movie.jl -- a movie of an atlas's maps (`writeAtlasMovie`). The shapes never change, only their colors, so each
# pixel's unit and border lines are worked out once; a frame is then a lookup of colors, piped to ffmpeg.

const SAMPLES = 3                       # samples per pixel, each way, to smooth edges
const BORDER_LINE = 0x01
const COUNTY_LINE = 0x02
# How much of the black of a line covers the color under it.
const LINE_ALPHA = (0.22f0, 0.8f0)

# ---------------------------------------------------------------------------
# Pixels: which unit and which line each sample falls on
# ---------------------------------------------------------------------------

"Set `grid[x, y] = value` where the center of sample `(x, y)` is inside the rings (even-odd rule)."
function fillRings!(grid::Matrix{Int32}, rings, scale::Float64, value::Int32)
    width, height = size(grid)
    lo, hi = extrema(p[2] for ring in rings for p in ring)
    crossings = Float64[]
    for y in max(1, floor(Int, lo * scale)):min(height, ceil(Int, hi * scale) + 1)
        at = y - 0.5
        empty!(crossings)
        for ring in rings, i in eachindex(ring)
            a, b = ring[i], ring[mod1(i + 1, length(ring))]
            y1, y2 = a[2] * scale, b[2] * scale
            (y1 <= at) == (y2 <= at) && continue
            push!(crossings, a[1] * scale + (at - y1) / (y2 - y1) * (b[1] - a[1]) * scale)
        end
        sort!(crossings)
        for k in 1:2:(length(crossings) - 1)
            for x in max(1, ceil(Int, crossings[k] + 0.5)):min(width, floor(Int, crossings[k + 1] + 0.5))
                grid[x, y] = value
            end
        end
    end
end

"Mark `line` on the samples within `radius` of the segment from `a` to `b` (in samples)."
function drawSegment!(grid::Matrix{UInt8}, a, b, radius::Float64, line::UInt8)
    width, height = size(grid)
    dx, dy = b[1] - a[1], b[2] - a[2]
    length2 = dx * dx + dy * dy
    reach = radius + 1
    for y in max(1, floor(Int, min(a[2], b[2]) - reach)):min(height, ceil(Int, max(a[2], b[2]) + reach))
        for x in max(1, floor(Int, min(a[1], b[1]) - reach)):min(width, ceil(Int, max(a[1], b[1]) + reach))
            px, py = x - 0.5 - a[1], y - 0.5 - a[2]
            t = length2 == 0 ? 0.0 : clamp((px * dx + py * dy) / length2, 0.0, 1.0)
            (px - t * dx)^2 + (py - t * dy)^2 <= radius^2 && (grid[x, y] = max(grid[x, y], line))
        end
    end
end

"""
The picture of a geometry at a size, without its colors. A pixel whose samples all agree holds one of them
(`unit` > -1); the others, on edges and lines, list theirs in `mixed`.
"""
struct Raster
    width::Int
    height::Int
    unit::Vector{Int32}                 # per pixel: the row (0: outside the map), or -k for mixed[:, k]
    line::Vector{UInt8}                 # per pixel with one unit: the line on it
    mixedUnit::Matrix{Int32}            # SAMPLES^2 x pixels with edges
    mixedLine::Matrix{UInt8}
end

function Raster(g::ViewerGeometry, width::Int, height::Int; borders::Bool, county_lines::Bool)
    scale = SAMPLES * width / Float64(g.width)
    units = zeros(Int32, SAMPLES * width, SAMPLES * height)
    lines = zeros(UInt8, SAMPLES * width, SAMPLES * height)
    for (r, rings) in enumerate(g.outlines)
        fillRings!(units, rings, scale, Int32(r))
    end
    thick = SAMPLES * width / 1600                       # line widths follow the picture's size
    point(p) = (p[1] * scale, p[2] * scale)
    if borders
        for rings in g.outlines, ring in rings, i in eachindex(ring)
            drawSegment!(lines, point(ring[i]), point(ring[mod1(i + 1, length(ring))]), 0.5 * thick, BORDER_LINE)
        end
    end
    if county_lines
        for polyline in g.county_lines, i in 1:(length(polyline) - 1)
            drawSegment!(lines, point(polyline[i]), point(polyline[i + 1]), 0.75 * thick, COUNTY_LINE)
        end
    end

    unit = Vector{Int32}(undef, width * height)
    line = zeros(UInt8, width * height)
    mixedUnit, mixedLine = Int32[], UInt8[]
    count = 0
    n = SAMPLES^2
    u, l = Vector{Int32}(undef, n), Vector{UInt8}(undef, n)
    for y in 1:height, x in 1:width
        k = 0
        for j in 1:SAMPLES, i in 1:SAMPLES
            k += 1
            u[k] = units[SAMPLES * (x - 1) + i, SAMPLES * (y - 1) + j]
            l[k] = lines[SAMPLES * (x - 1) + i, SAMPLES * (y - 1) + j]
        end
        p = (y - 1) * width + x
        if all(==(u[1]), u) && all(==(l[1]), l)
            unit[p], line[p] = u[1], l[1]
        else
            count += 1
            unit[p] = -count
            append!(mixedUnit, u)
            append!(mixedLine, l)
        end
    end
    return Raster(width, height, unit, line, reshape(mixedUnit, n, count), reshape(mixedLine, n, count))
end

const RGB8 = NTuple{3,UInt8}
rgb(hex::AbstractString) = (parse(UInt8, hex[2:3]; base = 16), parse(UInt8, hex[4:5]; base = 16),
                            parse(UInt8, hex[6:7]; base = 16))
darkened(c::RGB8, line::UInt8) = line == 0x0 ? c : round.(UInt8, c .* (1 - LINE_ALPHA[line]))

"""
Paint the map with district `labels` per row into `frame` (3 x width x height), its top left corner `left` and
`top` pixels in. `colors` are the districts' colors.
"""
function paint!(frame::Array{UInt8,3}, r::Raster, left::Int, top::Int, labels::Vector{Int}, colors::Vector{RGB8})
    white, unknown = (0xff, 0xff, 0xff), rgb(UNKNOWN_COLOR)
    # The color of each row under each kind of line; index 1 of the first dimension is "outside the map".
    shade = Matrix{RGB8}(undef, length(labels) + 1, 3)
    for line in 0x0:0x2
        shade[1, line + 1] = darkened(white, line)
        for (row, d) in enumerate(labels)
            shade[row + 1, line + 1] = darkened(d == 0 ? unknown : colors[d], line)
        end
    end
    n = SAMPLES^2
    @inbounds for y in 1:r.height, x in 1:r.width
        p = (y - 1) * r.width + x
        u = r.unit[p]
        if u >= 0
            c = shade[u + 1, r.line[p] + 1]
        else
            sum1 = sum2 = sum3 = 0
            for k in 1:n
                s = shade[r.mixedUnit[k, -u] + 1, r.mixedLine[k, -u] + 1]
                sum1 += s[1]
                sum2 += s[2]
                sum3 += s[3]
            end
            c = (UInt8(div(sum1 + n ÷ 2, n)), UInt8(div(sum2 + n ÷ 2, n)), UInt8(div(sum3 + n ÷ 2, n)))
        end
        frame[1, x + left, y + top], frame[2, x + left, y + top], frame[3, x + left, y + top] = c
    end
end

# ---------------------------------------------------------------------------
# The caption: a small built-in font, so that no font files or libraries are needed
# ---------------------------------------------------------------------------

# 5 x 7 glyphs, one number per row, the left column the highest of five bits.
const GLYPHS = Dict{Char,NTuple{7,UInt8}}(
    '0' => (14, 17, 19, 21, 25, 17, 14), '1' => (4, 12, 4, 4, 4, 4, 14), '2' => (14, 17, 1, 2, 4, 8, 31),
    '3' => (31, 2, 4, 2, 1, 17, 14), '4' => (2, 6, 10, 18, 31, 2, 2), '5' => (31, 16, 30, 1, 1, 17, 14),
    '6' => (6, 8, 16, 30, 17, 17, 14), '7' => (31, 1, 2, 4, 8, 8, 8), '8' => (14, 17, 17, 14, 17, 17, 14),
    '9' => (14, 17, 17, 15, 1, 2, 12), 'A' => (14, 17, 17, 31, 17, 17, 17), 'B' => (30, 17, 17, 30, 17, 17, 30),
    'C' => (14, 17, 16, 16, 16, 17, 14), 'D' => (28, 18, 17, 17, 17, 18, 28), 'E' => (31, 16, 16, 30, 16, 16, 31),
    'F' => (31, 16, 16, 30, 16, 16, 16), 'G' => (14, 17, 16, 23, 17, 17, 15), 'H' => (17, 17, 17, 31, 17, 17, 17),
    'I' => (14, 4, 4, 4, 4, 4, 14), 'J' => (7, 2, 2, 2, 2, 18, 12), 'K' => (17, 18, 20, 24, 20, 18, 17),
    'L' => (16, 16, 16, 16, 16, 16, 31), 'M' => (17, 27, 21, 21, 17, 17, 17), 'N' => (17, 17, 25, 21, 19, 17, 17),
    'O' => (14, 17, 17, 17, 17, 17, 14), 'P' => (30, 17, 17, 30, 16, 16, 16), 'Q' => (14, 17, 17, 17, 21, 18, 13),
    'R' => (30, 17, 17, 30, 20, 18, 17), 'S' => (15, 16, 16, 14, 1, 1, 30), 'T' => (31, 4, 4, 4, 4, 4, 4),
    'U' => (17, 17, 17, 17, 17, 17, 14), 'V' => (17, 17, 17, 17, 17, 10, 4), 'W' => (17, 17, 17, 21, 21, 21, 10),
    'X' => (17, 17, 10, 4, 10, 17, 17), 'Y' => (17, 17, 17, 10, 4, 4, 4), 'Z' => (31, 1, 2, 4, 8, 16, 31),
    ' ' => (0, 0, 0, 0, 0, 0, 0), '_' => (0, 0, 0, 0, 0, 0, 31), '-' => (0, 0, 0, 31, 0, 0, 0),
    '+' => (0, 4, 4, 31, 4, 4, 0), '.' => (0, 0, 0, 0, 0, 12, 12), ':' => (0, 12, 12, 0, 12, 12, 0),
    '/' => (0, 1, 2, 4, 8, 16, 0), '?' => (14, 17, 1, 2, 4, 0, 4))

"Write `text` in black into `frame` from `(x, y)`, each dot of the font `size` pixels; letters as capitals."
function drawText!(frame::Array{UInt8,3}, text::AbstractString, x::Int, y::Int, size_::Int)
    width, height = size(frame, 2), size(frame, 3)
    for (k, ch) in enumerate(text)
        glyph = get(GLYPHS, uppercase(ch), GLYPHS['?'])
        for row in 1:7, col in 0:4
            (glyph[row] >> (4 - col)) & 1 == 1 || continue
            for dy in 0:(size_ - 1), dx in 0:(size_ - 1)
                px = x + ((k - 1) * 6 + col) * size_ + dx
                py = y + (row - 1) * size_ + dy
                px <= width && py <= height && (frame[1, px, py] = frame[2, px, py] = frame[3, px, py] = 0x22)
            end
        end
    end
end

# ---------------------------------------------------------------------------
# The movie
# ---------------------------------------------------------------------------

"""
    MovieSummary

What [`writeAtlasMovie`](@ref) wrote: the file `path` and its size `bytes`; `frames` maps of the atlas's
`atlas_maps`, every `stride`-th one (`thinned` when that is more than asked for, to stay within `max_frames`);
the `fps`, `width` and `height`; and the `report` of how node keys matched (a `MatchReport`).
"""
struct MovieSummary
    path::String
    bytes::Int
    frames::Int
    atlas_maps::Int
    stride::Int
    thinned::Bool
    fps::Float64
    width::Int
    height::Int
    report::MatchReport
end

function Base.show(io::IO, ::MIME"text/plain", s::MovieSummary)
    print(io, "wrote $(s.path) ($(megabytes(s.bytes))): $(s.frames) of $(s.atlas_maps) maps")
    s.stride > 1 && print(io, " (every $(s.stride))")
    print(io, ", $(s.width) x $(s.height), $(round(s.frames / s.fps; digits = 1)) s at ",
          isinteger(s.fps) ? Int(s.fps) : s.fps, " maps a second")
    s.thinned && print(io, "\nthinned to stay within max_frames; give every or a range, or max_frames = 0, to ",
                       "change that")
    isclean(s.report) || (print(io, "\n"); show(io, MIME"text/plain"(), s.report))
end

"The ffmpeg command that reads raw frames and writes `out`, an `.mp4` or a `.gif`."
function ffmpegCommand(ffmpeg, out, width, height, fps)
    input = `$ffmpeg -y -loglevel error -f rawvideo -pix_fmt rgb24 -s $(width)x$(height) -r $fps -i -`
    endswith(lowercase(out), ".gif") &&
        return `$input -vf "split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=none" -loop 0 $out`
    return `$input -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p -movflags +faststart $out`
end

"The value of data field `field` as the caption shows it."
function captionValue(data, field)
    haskey(data, field) || error("writeAtlasMovie: field = \"$field\" is not map data; the maps have: " *
                                 join(sort!(collect(keys(data))), ", ") * ".")
    v = data[field]
    v isa Union{Real,AbstractString} ||
        error("writeAtlasMovie: field = \"$field\" is not a single value in each map.")
    return v isa AbstractFloat ? string(round(v; sigdigits = 6)) : string(v)
end

"""
    writeAtlasMovie(atlas, geometry, out; key = nothing, every = 1, range = nothing, max_frames = 3000, fps = 8,
                    width = nothing, align = :previous, caption = true, field = nothing, borders = true,
                    county_column = nothing, key_join = "_", population_file = nothing, population_attr = nothing,
                    cores = Threads.nthreads(), progress = false, ffmpeg = "ffmpeg") -> MovieSummary

Write a movie of the maps of the atlas `atlas`, one map per frame, to `out`: an `.mp4` or a `.gif`. It needs the
program ffmpeg, found on the `PATH` (or given as `ffmpeg`).

`geometry`, `key`, `county_column`, `key_join`, `every`, `range`, `align`, `population_file` and `population_attr`
are as in [`writeAtlasViewer`](@ref), and the colors are those of the viewer. At most `max_frames` maps are shown
(0: no limit), the step between them raised as needed. `fps` is maps a second. `width` is in pixels (default 1600,
or 800 for a GIF). `caption` writes the map's number above the map, and `field` adds the value of that data field.
"""
function writeAtlasMovie(atlas::AbstractString, geometry::Union{AbstractString,ViewerGeometry}, out::AbstractString;
                         key::OptString = nothing, every::Integer = 1, range = nothing,
                         max_frames::Integer = 3000, fps::Real = 8, width::Union{Nothing,Integer} = nothing,
                         align::Symbol = :previous, caption::Bool = true, field::OptString = nothing,
                         borders::Bool = true, county_column = nothing, key_join::AbstractString = "_",
                         population_file::OptString = nothing, population_attr::OptString = nothing,
                         cores::Int = Threads.nthreads(), progress::Bool = false,
                         ffmpeg::AbstractString = "ffmpeg")
    caller = "writeAtlasMovie"
    lowercase(splitext(out)[2]) in (".mp4", ".gif") || error("$caller: the output $out must end in .mp4 or .gif.")
    program = Sys.which(ffmpeg)
    program === nothing && error("$caller: ffmpeg is needed to make a movie, and \"$ffmpeg\" was not found. " *
                                 "Install it (with MacPorts, `port install ffmpeg`) and see that it is on the PATH.")
    fps > 0 || error("$caller: fps = $fps must be > 0.")
    w = width === nothing ? (endswith(lowercase(out), ".gif") ? 800 : 1600) : Int(width)
    200 <= w <= 4096 || error("$caller: width = $w must be between 200 and 4096.")
    isgiven(field) && !caption && error("$caller: field = is shown in the caption, so it needs caption = true.")
    max_frames >= 0 || error("$caller: max_frames = $max_frames must be >= 0.")
    for input in (atlas, geometry)
        input isa AbstractString && ispath(out) && ispath(input) && samefile(out, input) &&
            error("$caller: the output $out is the input $input.")
    end
    g = viewerInputs(atlas, geometry; key, county_column, key_join, align, caller)
    total = countMaps(atlas)
    select, thinned = selectMaps(total; every, range, max_maps = max_frames, caller)

    # H.264 needs an even width and height.
    w += isodd(w)
    margin = w ÷ 100
    mapWidth = w - 2margin
    mapHeight = ceil(Int, mapWidth * g.height / g.width)
    dot = max(2, w ÷ 500)
    band = caption ? 11 * dot : 0
    h = band + mapHeight + 2margin
    h += isodd(h)
    raster = Raster(g, mapWidth, mapHeight; borders, county_lines = true)
    frame = Array{UInt8,3}(undef, 3, w, h)

    return writeReplacing(String(out); input = String(atlas), caller) do tmp
        errors = IOBuffer()
        process = open(pipeline(ffmpegCommand(program, tmp, w, h, fps); stderr = errors), "w")
        number = first(select)
        frames = 0
        colors = RGB8[]
        bar = progress ? Progress(length(select); desc = "Drawing maps:") : nothing
        failure = nothing
        encoder = nothing
        try
            encoder = encodeAtlas(atlas, g; select, align, population_file, population_attr, cores,
                                  caller) do bytes, m
                labels = bytesPerRow(m.districts) == 1 ? Int.(bytes) :
                         Int.(ltoh.(reinterpret(UInt16, bytes)))
                isempty(colors) && (colors = rgb.(districtColors(m.districts)))
                fill!(frame, 0xff)
                paint!(frame, raster, margin, band + margin, labels, colors)
                if caption
                    text = "map $number"
                    isgiven(field) && (text *= "    $field: " * captionValue(m.data, field))
                    drawText!(frame, text, margin, 2 * dot + 1, dot)
                end
                write(process, frame)
                number += step(select)
                frames += 1
                bar === nothing || next!(bar)
            end
        catch e
            failure = e
        end
        try
            close(process)
        catch e
            failure === nothing && (failure = e)
        end
        wait(process)
        # An error reading the atlas leaves ffmpeg short of frames, so it comes first. A broken pipe is ffmpeg's
        # own failure, which its message explains.
        failure === nothing || failure isa Base.IOError || throw(failure)
        said = strip(String(take!(errors)))
        success(process) || error("$caller: ffmpeg failed" * (isempty(said) ? "." : ": $said"))
        failure === nothing || throw(failure)
        MovieSummary(String(out), filesize(tmp), frames, total, step(select), thinned, Float64(fps), w, h,
                     encoder.report)
    end
end
