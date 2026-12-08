# clean.jl -- `cleanAtlas` (`mapatlas clean`): a copy of an atlas with the personal information taken out of its
# header, for sharing. The maps are copied byte for byte, so the copy keeps the format version of the original.

# Who ran it: CycleWalk stamps these from $USER and the account's real name.
const IDENTITY_KEYS = ["user", "user_full_name"]
# The embedded sources: the running script, the files it includes, and the run's TOML config. Source text can hold
# names, paths and comments of every kind, so it goes whole.
const SCRIPT_KEYS = [SCRIPT_KEY, SCRIPT_INCLUDES_KEY, "script_includes_unresolved", "script_includes_skipped"]
const CONFIG_KEYS = [CONFIG_KEY]
# The file names of those sources: kept, as bare file names.
const NAME_KEYS = [SCRIPT_NAME_KEY, CONFIG_NAME_KEY]

"""
    isAbsolutePath(s) -> Bool

Whether the string `s` is, as a whole, an absolute path: one line starting with `/`, `~/`, a drive (`C:\\`, `C:/`)
or `\\\\` (a Windows network share). A path inside longer text is not one.
"""
isAbsolutePath(s::AbstractString) = !occursin('\n', s) && occursin(r"^(?:~?/|[A-Za-z]:[\\/]|\\\\)", s)

"The last component of the path `s` (`/Users/me/data/ct.json` -> `ct.json`); `s` itself when it has none."
function fileName(s::AbstractString)
    parts = filter(!isempty, split(s, r"[/\\]"))
    return isempty(parts) ? String(s) : String(last(parts))
end

"""
    shortenPaths(v, at, shortened) -> value

`v` with every string that is an absolute path ([`isAbsolutePath`](@ref)), at any depth of its objects and arrays,
cut to its [`fileName`](@ref); the object keys too ([`shortenKey`](@ref)). Pushes onto `shortened` where each was
(`at`, then `at[i]` and `at.key` below it), never the path itself.
"""
function shortenPaths(v::AbstractString, at::AbstractString, shortened::Vector{String})
    isAbsolutePath(v) || return v
    push!(shortened, at)
    return fileName(v)
end
shortenPaths(v::AbstractVector, at::AbstractString, shortened::Vector{String}) =
    Any[shortenPaths(x, "$at[$i]", shortened) for (i, x) in enumerate(v)]
function shortenPaths(v::AbstractDict, at::AbstractString, shortened::Vector{String})
    out = JSON.Object{String,Any}()                       # keeps the key order
    for (k, x) in v
        key = shortenKey(String(k), at, shortened, out)
        out[key] = shortenPaths(x, isempty(at) ? key : "$at.$key", shortened)
    end
    return out
end

"""
    shortenKey(key, at, shortened, taken) -> String

The object key `key` (in the object at `at`), cut to its file name when it is an absolute path, and made distinct
from the keys already in `taken` (`ct.json_2`), so two such keys cannot overwrite one another.
"""
function shortenKey(key::String, at::AbstractString, shortened::Vector{String}, taken)
    isAbsolutePath(key) || return key
    short = fileName(key)
    k = 1
    while haskey(taken, short)
        k += 1
        short = fileName(key) * "_$k"
    end
    push!(shortened, (isempty(at) ? "" : "$at.") * short * " (a key)")
    return short
end
shortenPaths(v, at::AbstractString, shortened::Vector{String}) = v

"""
    cleanParams(line; remove = String[], keep = String[], keep_script = false, keep_config = false)
        -> (line, removed, shortened, absent)

The atlas parameters `line` (line 3 of an atlas) cleaned as [`cleanAtlas`](@ref) cleans it, with the keys it
removed, the places where it cut a path to its file name, and the `remove` keys it did not find. When nothing
changes, `line` is returned as it is.
"""
function cleanParams(line::AbstractString; remove::Vector{String} = String[], keep::Vector{String} = String[],
                     keep_script::Bool = false, keep_config::Bool = false)
    p = try
        JSON.parse(line)                                   # JSON.Object: keeps the key order and exact numbers
    catch e
        throw(AtlasFormatError("the atlas parameters (line 3) do not parse as JSON ($(sprint(showerror, e)))."))
    end
    p isa AbstractDict || throw(AtlasFormatError("the atlas parameters (line 3) are not a JSON object."))
    absent = [k for k in remove if !haskey(p, k)]
    removed = String[]
    sources = [keep_script ? String[] : SCRIPT_KEYS; keep_config ? String[] : CONFIG_KEYS]
    for k in unique([IDENTITY_KEYS; sources; remove])
        (k in keep || !haskey(p, k)) && continue
        delete!(p, k)
        push!(removed, k)
    end
    shortened = String[]
    q = JSON.Object{String,Any}()                         # p rebuilt in its order, keys and values cleaned
    for (k, v) in p
        if k in keep
            q[k] = v
        elseif k in NAME_KEYS
            v isa AbstractString && fileName(v) != v && (push!(shortened, k); v = fileName(v))
            q[k] = v
        else
            key = shortenKey(String(k), "", shortened, q)
            q[key] = shortenPaths(v, key, shortened)
        end
    end
    isempty(removed) && isempty(shortened) && return (String(line), removed, shortened, absent)
    return (JSON.json(q), removed, shortened, absent)
end

"""
    cleanHeaderLine(line) -> (line, shortened)

The atlas header `line` (line 2) with its `description` cut to a file name when it is an absolute path; unchanged
otherwise, as it nearly always is.
"""
function cleanHeaderLine(line::AbstractString)
    h = try
        JSON.parse(line)
    catch
        return (String(line), String[])                   # openAtlas has checked it; nothing to clean
    end
    d = h isa AbstractDict ? get(h, "description", nothing) : nothing
    (d isa AbstractString && isAbsolutePath(d)) || return (String(line), String[])
    h["description"] = fileName(d)
    return (JSON.json(h), ["description"])
end

"""
    cleanAtlas(src, dst; remove = String[], keep = String[], keep_script = false, keep_config = false,
               cores = Threads.nthreads(), keep_partial = false) -> NamedTuple

Write `dst`, a copy of the atlas `src` (format version 1 or 2; plain, `.gz` or `.bz2` by extension) with the
personal information taken out of its header, for sharing. Taken out of the atlas parameters (line 3):

- who ran it: `"user"` and `"user_full_name"`;
- the embedded sources, whose text can hold anything: `"script"`, `"script_includes"` (with
  `"script_includes_unresolved"` and `"script_includes_skipped"`) and `"toml_config"`;
- directories: `"script_name"` and `"toml_config_file"` are kept as bare file names, and every other string that
  is an absolute path, at any depth (the `"graph"` of each `"added map data"` entry, say), is cut to its file
  name, as is the header's `"description"` (line 2) if it is one;
- the keys in `remove`, which must be top-level keys of the atlas parameters.

With `keep_script` the script and the files it includes stay, and with `keep_config` the TOML config stays. Their
text is not changed, so look it over before sharing; directories recorded beside it (the names of the included
files) are still cut to file names. A key in `keep` is left exactly as it is, paths and all. The run parameters, dates, free text such as `"notes"`, and the maps are
kept: the maps are copied byte for byte, so `dst` has `src`'s format version (convert it with AtlasIO's
`convertAtlas`). Only whole strings are recognised as paths, so check free text by eye (`mapatlas info`).

`dst` is written under a temporary name and moved into place when complete, replacing any file there; it may be
`src` itself. With `keep_partial`, a failed run keeps what it wrote (see [`writeReplacing`](@ref)). `cores` is
the number of threads that compress a `.gz` output.

Returns `(maps, formatVersion, removed, shortened, absent)`: the number of maps copied, the format version, the keys
removed, where a path was cut to its file name (`"script_name"`, `"added map data[1].graph"`, ...), and the keys of
`remove` that the header does not have.
"""
function cleanAtlas(src::AbstractString, dst::AbstractString; remove = String[], keep = String[],
                    keep_script::Bool = false, keep_config::Bool = false,
                    cores::Int = Threads.nthreads(), keep_partial::Bool = false)
    remove, keep = String.(collect(remove)), String.(collect(keep))
    both = intersect(remove, keep)
    isempty(both) || error("cleanAtlas: remove = and keep = both name $(join(repr.(both), ", ")).")
    for (on, flag, keys) in ((keep_script, "keep_script", SCRIPT_KEYS), (keep_config, "keep_config", CONFIG_KEYS))
        clash = intersect(remove, keys)
        (on && !isempty(clash)) &&
            error("cleanAtlas: $flag = true keeps $(join(repr.(clash), ", ")), which remove = names.")
    end
    isfile(src) || error("cleanAtlas: no such file: $src")
    return writeReplacing(String(dst); keep_partial, input = String(src), caller = "cleanAtlas") do tmp
        io = smartOpen(String(src), "r")
        out = nothing
        try
            lines = String[]
            for what in ("the banner (line 1)", "the header (line 2)", "the atlas parameters (line 3)")
                eof(io) && throw(AtlasFormatError("$src is not an atlas: it ends before $what."))
                push!(lines, readline(io))
            end
            # openAtlas checks the header as it does any atlas, and says which version the maps are in.
            atlas = try
                openAtlas(IOBuffer(join(lines, "\n") * "\n"))
            catch e
                e isa AtlasFormatError || rethrow()
                throw(AtlasFormatError("$src: " * e.msg))
            end
            header, shortHeader = cleanHeaderLine(lines[2])
            params, removed, shortened, absent = cleanParams(lines[3]; remove, keep, keep_script, keep_config)
            out = openAtlasOutput(tmp, Vector{UInt8}(lines[1] * "\n" * header * "\n" * params * "\n"), cores)
            n = 0
            batch = Vector{Vector{UInt8}}()
            while !eof(io)
                line = readline(io; keep = true)            # with its newline: the maps are copied byte for byte
                isempty(strip(line)) || (n += 1)
                push!(batch, Vector{UInt8}(line))
                if length(batch) >= 1024
                    writeMaps!(out, batch)
                    batch = Vector{Vector{UInt8}}()
                end
            end
            isempty(batch) || writeMaps!(out, batch)
            close(out)
            out = nothing
            return (maps = n, formatVersion = atlas.formatVersion, removed = removed,
                    shortened = [shortHeader; shortened], absent = absent)
        finally
            out === nothing || close(out)
            close(io)
        end
    end
end
