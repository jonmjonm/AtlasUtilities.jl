# serve.jl -- the live map viewer (`serveAtlasViewer`, `mapatlas view --serve`): the page of the static viewer,
# served on 127.0.0.1, fetching maps as they are looked at while one task is still reading the atlas.
#
# The reader encodes every map in order (so the district numbers agree from map to map) and keeps them in memory:
# the district bytes of all maps end to end, so map i is a slice, and one line of JSON per map. An NC map is about
# 3 kB in all, so 100,000 maps take about 300 MB.

const MAX_FETCH = 1024                  # maps in one /maps or /meta answer
const MAX_REQUEST = 8192                # bytes of a request, headers included

"The maps read so far. Everything is used under `lock`."
mutable struct ViewerStore
    lock::ReentrantLock
    maps::Vector{UInt8}                 # `recordSize` bytes per map
    lines::Vector{String}               # each map's metadata as JSON
    recordSize::Int
    fields::Vector{String}              # the numeric data fields of the first map, for the timeline
    series::Dict{String,Vector{Float64}}
    weights::Vector{Float64}
    skipped::Set{String}
    atlasMaps::Union{Nothing,Int}       # unknown until the atlas is read through
    done::Bool
    failure::Union{Nothing,String}
end

ViewerStore() = ViewerStore(ReentrantLock(), UInt8[], String[], 0, String[], Dict{String,Vector{Float64}}(),
                            Float64[], Set{String}(), nothing, false, nothing)

nmaps(s::ViewerStore) = length(s.lines)
number(v) = v isa Real ? Float64(v) : NaN

"Note the line of one more map in the timeline series."
function recordSeries!(s::ViewerStore, weight, data)
    if isempty(s.weights)
        s.fields = sort!(String[k for (k, v) in data if v isa Real && !(v isa Bool)])
        foreach(f -> s.series[f] = Float64[], s.fields)
    end
    push!(s.weights, number(weight))
    for f in s.fields
        push!(s.series[f], number(get(data, f, nothing)))
    end
end

function addMap!(s::ViewerStore, bytes::Vector{UInt8}, meta, line::String)
    lock(s.lock) do
        s.recordSize = length(bytes)
        append!(s.maps, bytes)
        recordSeries!(s, meta.weight, meta.data)
        push!(s.lines, line)
    end
end

"Maps `from` (counted from 0) up to `from + count`, as far as they have been read."
fetchRange(s::ViewerStore, from::Int, count::Int) = from:(min(from + min(count, MAX_FETCH), nmaps(s)) - 1)

function mapBytes(s::ViewerStore, from::Int, count::Int)
    lock(s.lock) do
        r = fetchRange(s, from, count)
        isempty(r) && return UInt8[]
        return s.maps[(first(r) * s.recordSize + 1):((last(r) + 1) * s.recordSize)]
    end
end

function metaArray(s::ViewerStore, from::Int, count::Int)
    lock(s.lock) do
        r = fetchRange(s, from, count)
        return "[" * join(view(s.lines, r .+ 1), ',') * "]"
    end
end

"The values of one timeline field (`nothing`: the weight) over the maps read so far, or `nothing` if unknown."
function seriesJSON(s::ViewerStore, field)
    lock(s.lock) do
        values = field === nothing ? s.weights : get(s.series, field, nothing)
        values === nothing && return nothing
        return JSON.json([isfinite(v) ? round(v; sigdigits = 7) : nothing for v in values])
    end
end

statusJSON(s::ViewerStore) = lock(s.lock) do
    JSON.json((; read = nmaps(s), atlasMaps = s.atlasMaps, done = s.done, error = s.failure, fields = s.fields))
end

"""
    ViewerServer

A running live viewer (see [`serveAtlasViewer`](@ref)): its `url` (which holds the access token) and its `port`.
`close(server)` stops it; `wait(server)` blocks until it is closed.
"""
mutable struct ViewerServer
    url::String
    port::Int
    token::String
    page::String
    store::ViewerStore
    listener::Sockets.TCPServer
    stop::Threads.Atomic{Bool}
    reader::Union{Nothing,Task}
    acceptor::Union{Nothing,Task}
end

Base.show(io::IO, s::ViewerServer) = print(io, "ViewerServer($(s.url))")
Base.isopen(s::ViewerServer) = isopen(s.listener)
Base.wait(s::ViewerServer) = s.acceptor === nothing ? nothing : wait(s.acceptor)

function Base.close(s::ViewerServer)
    s.stop[] = true
    close(s.listener)
    s.reader === nothing || wait(s.reader)
    return nothing
end

# ---------------------------------------------------------------------------
# HTTP: GET only, one request per connection
# ---------------------------------------------------------------------------

"The first line of the request on `sock`, or `nothing` if there is none within `MAX_REQUEST` bytes."
function requestLine(sock)
    got = UInt8[]
    while findfirst(b"\r\n\r\n", got) === nothing
        (length(got) > MAX_REQUEST || eof(sock)) && return nothing
        append!(got, readavailable(sock))
    end
    return String(got[1:(first(findfirst(b"\r\n", got)) - 1)])
end

"`%41` and `+` of a query string undone."
function urlDecode(s::AbstractString)
    bytes, out, i = codeunits(s), UInt8[], 1
    while i <= length(bytes)
        hex = bytes[i] == UInt8('%') && i + 2 <= length(bytes) ?
              tryparse(UInt8, String(bytes[(i + 1):(i + 2)]); base = 16) : nothing
        if hex === nothing
            push!(out, bytes[i] == UInt8('+') ? UInt8(' ') : bytes[i])
            i += 1
        else
            push!(out, hex)
            i += 3
        end
    end
    return String(out)
end

function splitTarget(target::AbstractString)
    path, query = occursin('?', target) ? split(target, '?'; limit = 2) : (target, "")
    params = Dict{String,String}()
    for pair in split(query, '&'; keepempty = false)
        k, v = occursin('=', pair) ? split(pair, '='; limit = 2) : (pair, "")
        params[urlDecode(k)] = urlDecode(v)
    end
    return String(path), params
end

const STATUS_TEXT = Dict(200 => "OK", 400 => "Bad Request", 403 => "Forbidden", 404 => "Not Found",
                         405 => "Method Not Allowed")

"The answer to `line`, as `(status, content type, body)`."
function answer(s::ViewerServer, line::AbstractString)
    parts = split(line, ' ')
    length(parts) == 3 || return (400, "text/plain", "bad request")
    parts[1] == "GET" || return (405, "text/plain", "only GET")
    path, q = splitTarget(parts[2])
    get(q, "t", "") == s.token || return (403, "text/plain", "wrong or missing token: use the address printed")
    path == "/" && return (200, "text/html; charset=utf-8", s.page)
    path == "/status" && return (200, "application/json", statusJSON(s.store))
    if path == "/maps" || path == "/meta"
        from, count = tryparse(Int, get(q, "from", "")), tryparse(Int, get(q, "count", ""))
        (from === nothing || count === nothing || from < 0 || count < 0) &&
            return (400, "text/plain", "from and count must be whole numbers")
        return path == "/maps" ? (200, "application/octet-stream", mapBytes(s.store, from, count)) :
               (200, "application/json", metaArray(s.store, from, count))
    end
    if path == "/series"
        values = seriesJSON(s.store, get(q, "field", nothing))
        return values === nothing ? (404, "text/plain", "no such field") : (200, "application/json", values)
    end
    return (404, "text/plain", "not found")
end

function handle(s::ViewerServer, sock)
    slow = Timer(_ -> close(sock), 30)                      # a client that never finishes its request
    try
        line = requestLine(sock)
        line === nothing && return
        status, type, body = answer(s, line)
        write(sock, "HTTP/1.1 $status $(STATUS_TEXT[status])\r\nContent-Type: $type\r\n",
              "Content-Length: $(sizeof(body))\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n",
              "X-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n")
        write(sock, body)
    catch e
        e isa Base.IOError || @error "viewer: a request failed" exception = (e, catch_backtrace())
    finally
        close(slow)
        close(sock)
    end
end

function acceptLoop(s::ViewerServer)
    while isopen(s.listener)
        sock = try
            accept(s.listener)
        catch e
            # Ctrl-C may land in this task; ending the loop is then what stops the server.
            e isa InterruptException || !isopen(s.listener) ||
                @error "viewer: could not accept a connection" exception = e
            break
        end
        @async handle(s, sock)
    end
end

# ---------------------------------------------------------------------------
# Reading the atlas in the background
# ---------------------------------------------------------------------------

struct StopReading <: Exception end

"""
Read the selected maps of `atlas` into `server.store`, calling `started(districts)` after the first. The keys'
match report is warned about at the end if any did not match. An error is kept in the store (the maps before it
stay viewable) and passed to `failed`.
"""
function readAtlas!(server, atlas, g, select; align, population_file, population_attr, cores, caller, started,
                    failed)
    store = server.store
    try
        counted = Ref(0)
        encoder = encodeAtlas(atlas, g; select, align, population_file, population_attr, cores, caller,
                              counted) do bytes, m
            server.stop[] && throw(StopReading())
            meta = pageMetadata(m, m.districts, store.skipped)
            addMap!(store, bytes, meta, scriptJSON(meta))
            nmaps(store) == 1 && started(m.districts)
            yield()                                          # with one thread, let requests be answered
        end
        # A range that ends before the atlas does leaves the rest uncounted.
        total = last(select) < typemax(Int) - step(select) ? countMaps(atlas) : counted[]
        lock(store.lock) do
            store.atlasMaps = total
            store.done = true
        end
        isclean(encoder.report) || @warn sprint(show, MIME"text/plain"(), encoder.report)
    catch e
        e isa StopReading && return
        e isa InterruptException && return close(server.listener)
        lock(store.lock) do
            store.failure = first(split(sprint(showerror, e), "\nStacktrace"))
            store.done = true
        end
        failed(e)
    end
end

"""
    serveAtlasViewer(atlas, geometry; key = nothing, port = 0, every = 1, range = nothing,
                     align = :previous, county_column = nothing, key_join = "_", title = nothing,
                     population_file = nothing, population_attr = nothing, cores = Threads.nthreads(),
                     ready = nothing, block = true) -> ViewerServer

Show the maps of the atlas `atlas` in a web browser while it is being read: serve the viewer page on this
computer (127.0.0.1) and send each map when it is looked at. Where [`writeAtlasViewer`](@ref) writes a file
holding the maps, this keeps running, and an atlas of any size can be shown.

`geometry`, `key`, `county_column`, `key_join`, `every`, `range`, `align`, `title`, `population_file` and
`population_attr` are as in [`writeAtlasViewer`](@ref). Every selected map is shown; there is no `max_maps`.

The server listens on `port` (0: any free one). Its address, `server.url`, holds a random token without which
nothing is answered. `ready(server)` is called once the first map has been read and the server is listening.
With `block = true` the call returns only when the server is closed (Ctrl-C at a terminal); with `block = false`
it returns at once, and `close(server)` stops it.

The maps read are kept in memory: about 3 kB for each map of a state of 2,650 precincts.
"""
function serveAtlasViewer(atlas::AbstractString, geometry::Union{AbstractString,ViewerGeometry};
                          key::OptString = nothing, port::Integer = 0,
                          every::Integer = 1, range = nothing, align::Symbol = :previous, county_column = nothing,
                          key_join::AbstractString = "_", title = nothing, population_file::OptString = nothing,
                          population_attr::OptString = nothing, cores::Int = Threads.nthreads(), ready = nothing,
                          block::Bool = true)
    caller = "serveAtlasViewer"
    g = viewerInputs(atlas, geometry; key, county_column, key_join, align, caller)
    every >= 1 || error("$caller: every = $every must be >= 1.")
    0 <= port <= typemax(UInt16) || error("$caller: port = $port must be between 0 and 65535.")
    lo = range === nothing ? 1 : max(1, first(range))
    hi = range === nothing ? typemax(Int) - Int(every) : last(range)
    lo <= hi || error("$caller: range = $(first(range)):$(last(range)) holds no maps.")
    select = lo:Int(every):hi
    scale = openAtlas(a -> mapWeightScale(a; caller), String(atlas))
    shapes = geometryJSON(g)

    listener = try
        listen(Sockets.InetAddr(ip"127.0.0.1", port))
    catch e
        e isa Base.IOError || rethrow()
        error("$caller: cannot listen on port $port (is it in use?); give another, or 0 for any free one.")
    end

    server = nothing
    try
        actualPort = Int(getsockname(listener)[2])
        token = bytes2hex(rand(RandomDevice(), UInt8, 16))
        url = "http://127.0.0.1:$actualPort/?t=$token"
        store = ViewerStore()
        server = ViewerServer(url, actualPort, token, "", store, listener, Threads.Atomic{Bool}(false), nothing,
                              nothing)

        districts = 0
        first_map = Base.Event()
        problem = Ref{Any}(nothing)
        started(d) = (districts = d; notify(first_map))
        function failed(e)
            if nmaps(store) == 0
                problem[] = e
                notify(first_map)
            else
                @error "viewer: reading stopped; the $(nmaps(store)) maps before it can be viewed. " * store.failure
            end
        end
        server.reader = Threads.@spawn readAtlas!(server, atlas, g, select; align, population_file, population_attr,
                                                  cores, caller, started, failed)
        wait(first_map)
        problem[] === nothing || throw(problem[])

        config = (; mode = "live", total = 0, atlasMaps = nothing, first = first(select), stride = step(select),
                  rows = nrows(g), districts, bytesPerRow = bytesPerRow(districts), weights = string(scale),
                  align = string(align), colors = districtColors(districts))
        server.page = viewerPage(title === nothing ? basename(atlas) : String(title), config, shapes, "", "")
        server.acceptor = @async acceptLoop(server)
    catch
        server === nothing ? close(listener) : close(server)
        rethrow()
    end

    try
        ready === nothing || ready(server)
        block && wait(server)
    catch e
        close(server)
        e isa InterruptException || rethrow()
        return server
    end
    block && close(server)
    return server
end
