# clean.jl -- `cleanAtlas` (`mapatlas clean`): a copy of an atlas with the personal information taken out of its
# header, for sharing. The maps are copied byte for byte, so the copy keeps the format version of the original.

# Who ran it: CycleWalk stamps these from $USER and the account's real name.
const IDENTITY_KEYS = ["user", "user_full_name"]
# The embedded sources: the running script, the files it includes, and the run's TOML config. Source text can hold
# names, paths and comments of every kind, so it goes whole.
# CycleWalk records an `include` it could not follow as the whole source line, directories and all, so these go
# even when the script is kept (the lines are in the script's own text).
const UNRESOLVED_KEY = "script_includes_unresolved"
const SKIPPED_KEY = "script_includes_skipped"               # included files left out, by relative path
const SCRIPT_KEYS = [SCRIPT_KEY, SCRIPT_INCLUDES_KEY, UNRESOLVED_KEY, SKIPPED_KEY]
const CONFIG_KEYS = [CONFIG_KEY]
# The file names of those sources: kept, as bare file names.
const NAME_KEYS = [SCRIPT_NAME_KEY, CONFIG_NAME_KEY]
# Entries written by people, where a string that starts with a path may go on as a sentence.
const FREE_TEXT_KEYS = ["notes", "description"]
# A path component after one of these names a user's own directory.
const HOME_PARENTS = ["home", "users", "work"]
const USER_PLACEHOLDER = "[user]"

"""
    isAbsolutePath(s) -> Bool

Whether the string `s` is, as a whole, an absolute path: one line starting with `/`, `~/`, `~name/`, `file:`, a drive
(`C:\\`, `C:/`) or `\\\\` (a Windows network share). A path inside longer text is not one.
"""
isAbsolutePath(s::AbstractString) =
    !occursin('\n', s) && occursin(r"^(?:/|~(?:[A-Za-z_][\w.-]*)?/|(?i:file):|[A-Za-z]:[\\/]|\\\\)", s)

"""
    fileName(s, users = String[]) -> String

The last component of the path `s` (`/Users/me/data/ct.json` -> `ct.json`); `s` itself when it has none. When that
component names a user -- it follows `home`, `Users` or `work`, is `~name`, or is one of `users` -- it is
`"[user]"` instead.
"""
function fileName(s::AbstractString, users = String[])
    parts = filter(!isempty, split(s, r"[/\\]"))
    isempty(parts) && return String(s)
    name = String(last(parts))
    isUser = name in users || (length(name) > 1 && startswith(name, '~')) ||
             (length(parts) > 1 && lowercase(parts[end - 1]) in HOME_PARENTS)
    return isUser ? USER_PLACEHOLDER : name
end

"The user names the atlas parameters `p` record, which must not survive as the last component of a path."
function userNames(p::AbstractDict)
    names = [get(p, k, nothing) for k in IDENTITY_KEYS]
    return String[n for n in names if n isa AbstractString && !(n in ("", "unknown"))]   # "unknown": no $USER
end

"""
    shortenPaths(v, at, shortened; users = String[], prose = false) -> value

`v` with every string that is an absolute path ([`isAbsolutePath`](@ref)), at any depth of its objects and arrays,
cut to its [`fileName`](@ref); the object keys too ([`shortenKey`](@ref)). With `prose` (free text), a string
that starts as a path but has spaces may be a sentence, so only its words that are paths are cut, and the rest
stays. Pushes onto `shortened` where each was (`at`, then `at[i]` and `at.key` below it), never the path itself.
"""
function shortenPaths(v::AbstractString, at::AbstractString, shortened::Vector{String};
                      users = String[], prose::Bool = false)
    isAbsolutePath(v) || return v
    push!(shortened, at)
    (prose && occursin(r"\s", v)) || return fileName(v, users)
    return replace(v, r"\S+" => word -> isAbsolutePath(word) ? fileName(word, users) : word)
end
shortenPaths(v::AbstractVector, at::AbstractString, shortened::Vector{String}; kw...) =
    Any[shortenPaths(x, "$at[$i]", shortened; kw...) for (i, x) in enumerate(v)]
function shortenPaths(v::AbstractDict, at::AbstractString, shortened::Vector{String};
                      users = String[], prose::Bool = false)
    out = JSON.Object{String,Any}()                       # keeps the key order
    # The keys that stay as they are, taken before any path is cut, so none of them can be overwritten.
    taken = Set{String}(String(k) for k in keys(v) if !isAbsolutePath(String(k)))
    for (k, x) in v
        key = shortenKey(String(k), at, shortened, taken; users)
        out[key] = shortenPaths(x, isempty(at) ? key : "$at.$key", shortened; users, prose)
    end
    return out
end
shortenPaths(v, at::AbstractString, shortened::Vector{String}; kw...) = v

"""
    shortenKey(key, at, shortened, taken; users = String[], isPath = isAbsolutePath(key)) -> String

The object key `key` (in the object at `at`), cut to its file name when it is a path, and made distinct from the
keys in `taken` (`ct.json_2`), to which it is added, so no two entries can overwrite one another.
"""
function shortenKey(key::String, at::AbstractString, shortened::Vector{String}, taken::Set{String};
                    users = String[], isPath::Bool = isAbsolutePath(key))
    isPath || return key
    base = fileName(key, users)
    short, n = base, 1
    while short in taken
        n += 1
        short = "$(base)_$n"
    end
    push!(taken, short)
    push!(shortened, (isempty(at) ? "" : "$at.") * short * " (a key)")
    return short
end

"""
    shortenIncludes(v, shortened; users = String[]) -> value

The `"script_includes"` of a kept script: its keys, paths relative to the script's directory, cut to file names.
The sources themselves are not changed.
"""
function shortenIncludes(v::AbstractDict, shortened::Vector{String}; users = String[])
    out = JSON.Object{String,Any}()
    hasDir(k) = occursin(r"[/\\]", k)
    taken = Set{String}(String(k) for k in keys(v) if !hasDir(String(k)))
    for (k, source) in v
        key = shortenKey(String(k), SCRIPT_INCLUDES_KEY, shortened, taken; users, isPath = hasDir(String(k)))
        out[key] = source
    end
    return out
end
shortenIncludes(v, shortened::Vector{String}; users = String[]) = v

"""
    cleanParams(line; remove = String[], keep = String[], keep_script = false, keep_config = false)
        -> (line, removed, shortened, absent)

The atlas parameters `line` (line 3 of an atlas) cleaned as [`cleanAtlas`](@ref) cleans it, with the keys it
removed, the places where it cut a path to its file name, and the `remove` keys it did not find. When nothing
changes, `line` is returned as it is. A `keep` key the line does not have is an error: it is likely misspelled,
and the entry meant would be removed.
"""
function cleanParams(line::AbstractString; remove::Vector{String} = String[], keep::Vector{String} = String[],
                     keep_script::Bool = false, keep_config::Bool = false)
    p = try
        JSON.parse(line)                                   # JSON.Object: keeps the key order and exact numbers
    catch e
        throw(AtlasFormatError("the atlas parameters (line 3) do not parse as JSON ($(sprint(showerror, e)))."))
    end
    p isa AbstractDict || throw(AtlasFormatError("the atlas parameters (line 3) are not a JSON object."))
    unknown = [k for k in keep if !haskey(p, k)]
    isempty(unknown) || error("cleanAtlas: keep = names $(join(repr.(unknown), ", ")), which the atlas " *
                              "parameters do not have; nothing was written.")
    absent = [k for k in remove if !haskey(p, k)]
    users = userNames(p)                                   # before they are removed
    removed = String[]
    sources = [keep_script ? [UNRESOLVED_KEY] : SCRIPT_KEYS; keep_config ? String[] : CONFIG_KEYS]
    for k in unique([IDENTITY_KEYS; sources; remove])
        (k in keep || !haskey(p, k)) && continue
        delete!(p, k)
        push!(removed, k)
    end
    shortened = String[]
    q = JSON.Object{String,Any}()                         # p rebuilt in its order, keys and values cleaned
    taken = Set{String}(String(k) for k in keys(p) if k in keep || !isAbsolutePath(String(k)))
    for (k, v) in p
        if k in keep || k == SCRIPT_KEY || k == CONFIG_KEY      # source text is never changed
            q[k] = v
        elseif k == SCRIPT_INCLUDES_KEY
            q[k] = shortenIncludes(v, shortened; users)
        elseif k in NAME_KEYS || (k == SKIPPED_KEY && v isa AbstractVector)    # file names, however recorded
            short(x, at) = x isa AbstractString && fileName(x, users) != x ?
                           (push!(shortened, at); fileName(x, users)) : x
            q[k] = v isa AbstractVector ? Any[short(x, "$k[$i]") for (i, x) in enumerate(v)] : short(v, k)
        else
            key = shortenKey(String(k), "", shortened, taken; users)
            q[key] = shortenPaths(v, key, shortened; users, prose = key in FREE_TEXT_KEYS)
        end
    end
    isempty(removed) && isempty(shortened) && return (String(line), removed, shortened, absent)
    return (JSON.json(q), removed, shortened, absent)
end

"""
    cleanHeaderLine(line, users = String[]) -> (line, shortened)

The atlas header `line` (line 2) with the paths in its `description` cut as in free text (see
[`shortenPaths`](@ref)); unchanged when it does not start with one, as it nearly never does.
"""
function cleanHeaderLine(line::AbstractString, users = String[])
    h = try
        JSON.parse(line)
    catch
        return (String(line), String[])                   # openAtlas has checked it; nothing to clean
    end
    d = h isa AbstractDict ? get(h, "description", nothing) : nothing
    (d isa AbstractString && isAbsolutePath(d)) || return (String(line), String[])
    shortened = String[]
    h["description"] = shortenPaths(d, "description", shortened; users, prose = true)
    return (JSON.json(h), shortened)
end

"""
    readingAtlas(f, src)

`f()`, a read of the atlas `src`, with whatever the decompressor raises on a damaged or truncated file turned into
an `AtlasFormatError` that names it.
"""
function readingAtlas(f, src::AbstractString)
    try
        return f()
    catch e
        e isa InterruptException && rethrow()
        throw(AtlasFormatError("$src could not be read; it may be damaged or truncated ($(sprint(showerror, e)))."))
    end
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
  name, as is the header's `"description"` (line 2) if it is one. A path that ends in a user's name (`/work/me`)
  becomes `"[user]"`. In `"notes"` and the description, which may go on as a sentence after the path, only the
  words that are paths are cut;
- the keys in `remove`, which must be top-level keys of the atlas parameters.

With `keep_script` the script and the files it includes stay, and with `keep_config` the TOML config stays. Their
text is not changed, so look it over before sharing. The names of the included (and skipped) files are still cut
to file names, and `"script_includes_unresolved"`, which holds source lines, is still removed. A key in `keep` is
left exactly as it is, paths and all; naming one the header does not have is an error, and nothing is written.
The run parameters, dates, free text such as `"notes"`, and the maps are kept: the maps are copied byte for byte,
so `dst` has `src`'s format version (convert it with AtlasIO's `convertAtlas`). Only whole strings are recognised
as paths, so check free text by eye (`mapatlas info`).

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
        clash = intersect(remove, setdiff(keys, [UNRESOLVED_KEY]))     # that one goes in any case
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
                readingAtlas(() -> eof(io), src) &&
                    throw(AtlasFormatError("$src is not an atlas: it ends before $what."))
                push!(lines, readingAtlas(() -> readline(io), src))
            end
            # openAtlas checks the header as it does any atlas, and says which version the maps are in.
            atlas = try
                openAtlas(IOBuffer(join(lines, "\n") * "\n"))
            catch e
                e isa AtlasFormatError || rethrow()
                throw(AtlasFormatError("$src: " * e.msg))
            end
            params, removed, shortened, absent = cleanParams(lines[3]; remove, keep, keep_script, keep_config)
            header, shortHeader = cleanHeaderLine(lines[2], userNames(JSON.parse(lines[3])))
            out = openAtlasOutput(tmp, Vector{UInt8}(lines[1] * "\n" * header * "\n" * params * "\n"), cores)
            n = 0
            batch = Vector{Vector{UInt8}}()
            while !readingAtlas(() -> eof(io), src)
                # with its newline: the maps are copied byte for byte
                line = readingAtlas(() -> readline(io; keep = true), src)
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
