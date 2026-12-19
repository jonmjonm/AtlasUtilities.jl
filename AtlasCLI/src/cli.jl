# cli.jl -- what the `mapatlas` command adds to the library functions: turning flags into typed arguments, printing
# the results, and naming the command and its flags in error messages.

# The library functions whose error messages start with their name (`relabelAtlas: ...`); in a command's errors
# that becomes the command (`mapatlas relabel: ...`).
const LIBRARY_FUNCTIONS = Set(["atlasInfo", "listMapData", "listNodes", "extractScripts", "cleanAtlas",
                               "relabelAtlas", "mapDataHistograms", "writeHistograms", "summarizeMapData", "assignmentMatrix",
                               "extractMapData", "extractAssignments", "addMapData", "WriterSet", "computeWriters",
                               "loadGraph", "listWriters", "listWriterDetails", "mapWeightScale",
                               "recordedLogZ", "writeAtlasViewer", "serveAtlasViewer", "loadViewerGeometry",
                               "writeAtlasMovie"])

# Library keywords as the command's flags: `max_maps = 5` -> `--max-maps 5`, `overwrite = true` -> `--overwrite`.
const KEYWORD_FLAGS = Dict(k => "--" * replace(k, '_' => '-') for k in
    ["graph", "config", "pop_col", "node_col", "area_col", "border_col", "edge_perimeter_col", "node_data",
     "vote_cols", "overwrite", "force", "max_maps", "burn_in", "map", "first_map", "population_attr", "bin_range",
     "bin_num", "bins", "moment_powers", "integer", "keep_partial", "log_weights", "every", "range", "key",
     "key_join", "county_column", "align", "title", "port", "fps", "width", "max_frames", "remove",
     "keep", "keep_script", "keep_config"])
KEYWORD_FLAGS["population_file"] = "--weight-population"
KEYWORD_FLAGS["writers"] = "--add"
KEYWORD_FLAGS["field"] = "--show"

"""
    cliMessage(msg, command) -> String

A library error message as the command `command` reports it: a leading library function name becomes
`mapatlas <command>`, and each keyword it names (`max_maps = 5`, `overwrite = true`) becomes the flag
(`--max-maps 5`, `--overwrite`). Any other message is returned unchanged.
"""
function cliMessage(msg::AbstractString, command::AbstractString)
    m = match(r"^([A-Za-z]+): ", msg)
    (m === nothing || !(m.captures[1] in LIBRARY_FUNCTIONS)) && return String(msg)
    out = "mapatlas $command: " * msg[(length(m.match) + 1):end]
    # The writer names are listed by the command's flag, not the library function.
    out = replace(out, "(see `listWriters()`)" => "(see `mapatlas add --list-writers`)")
    # The command takes the vote pairs as one string, so its format differs from the library's.
    out = replace(out, "vote_cols = [(\"votes1\", \"votes2\"), ...]" =>
                       "--vote-cols \"votes1,votes2\" (one or more `;`-separated pairs)")
    # Likewise the key columns: `node_col = ["county", "prec"]` is `--node-col county,prec`.
    out = replace(out, r"\bnode_col = \[[^\]]*\]" => s -> "--node-col " * replace(s[13:(end - 1)], "\"" => "", ", " => ","))
    out = replace(out, r"\b([a-z][a-z0-9_]*) = true\b" => s -> get(KEYWORD_FLAGS, s[1:(end - 7)], s))
    out = replace(out, r"\b([a-z][a-z0-9_]*) = " => s -> haskey(KEYWORD_FLAGS, s[1:(end - 3)]) ?
                                                         KEYWORD_FLAGS[s[1:(end - 3)]] * " " : s)
    return out
end

"""
    cli(f, command)

Run the body `f()` of the command `command`, reporting a library error in the command's terms (see
[`cliMessage`](@ref)). Returns `nothing`.
"""
function cli(f, command::AbstractString)
    try
        f()
    catch e
        e isa ErrorException || rethrow()
        msg = cliMessage(e.msg, command)
        msg == e.msg && rethrow()
        throw(ErrorException(msg))
    end
    return nothing
end

"Print `msg` to stdout, so it shows in the normal output, and to stderr, for pipelines that only watch that."
printBoth(msg) = (println(msg); println(stderr, msg))

"""
    cliWriterSet(functions, atlas; config, graph, pop_col, node_col, area_col, border_col, edge_perimeter_col,
                 node_data, vote_cols) -> WriterSet

The `WriterSet` of `mapatlas add`'s arguments, or of `--add`: the writer names and every flag are strings as given
on the command line (an empty flag is unset). Without `node_col`, the key columns are the ones `atlas` records.
"""
cliWriterSet(functions::AbstractString, atlas::AbstractString; node_col::AbstractString = "",
             node_data::AbstractString = "", vote_cols::AbstractString = "", kw...) =
    WriterSet(parseFunctionNames(functions); node_col = parseNodeCol(node_col), node_data = parseNodeData(node_data),
              vote_cols = parseVotePairs(vote_cols), atlas, kw...)

"Print what `extractScripts` did, as `mapatlas info --extract-script` reports it."
function printExtracted(r)
    any(e -> first(e) == "script", r.entries) ||
        printBoth("--extract-script: this atlas has no \"$SCRIPT_KEY\" entry.")
    for (entry, path) in r.entries
        if path in r.skipped
            printBoth("--extract-script: $(basename(path)) already exists; the $entry entry was not " *
                      "written (pass --force to overwrite).")
        else
            println("Wrote $entry entry to: ", basename(path))
        end
    end
end

"Print the writers `mapatlas add --list-writers` lists."
function printWriterList()
    d = listWriterDetails()
    println("Writer functions usable with mapatlas add / --add (CycleWalk ", pkgversion(CycleWalk), "):")
    println()
    for (n, fast) in d.plain
        println("  ", n, fast ? " (fast)" : "")
    end
    println()
    println("Partisan writers (require --vote-cols votes1,votes2[;votes1,votes2...]):")
    for n in d.partisan
        println("  ", n)
    end
end

"What `mapatlas view` says before reading the maps."
printViewerEstimate(e) =
    println("showing $(e.maps) of $(e.atlas_maps) maps", e.stride > 1 ? " (every $(e.stride))" : "",
            "; the page will be roughly $(round(e.estimated_bytes / 1e6; digits = 1)) MB")

"What `mapatlas view` reports when done: the library's summary, naming flags."
printViewerSummary(r) =
    println(replace(sprint(show, MIME"text/plain"(), r),
                    "within max_maps; give every or a range, or max_maps = 0," =>
                    "within --max-maps; give --every or --range, or --max-maps 0,"))

"""
Serve the viewer until Ctrl-C (`mapatlas view --serve`), printing the address, and the tunnel to it when run on
another computer.
"""
function serveViewer(atlas, geo; port, browser, quiet, kwargs...)
    serveAtlasViewer(atlas, geo; port, kwargs..., ready = function (server)
        if quiet
            println(server.url)
        else
            println("serving $(basename(atlas)) at ", server.url)
            if haskey(ENV, "SSH_CONNECTION") || haskey(ENV, "SLURM_JOB_ID")
                println("from your own computer, first run:  ssh -L $(server.port):127.0.0.1:$(server.port) ",
                        gethostname())
            end
            println("reading with $(Threads.nthreads()) thread", Threads.nthreads() == 1 ? "" : "s",
                    "; Ctrl-C to stop")
        end
        flush(stdout)
        browser && openInBrowser(server.url)
        endOnInterrupt()
    end)
    return nothing
end

"""
Let Ctrl-C end the process, as it does most commands. The maps are in memory, so there is nothing to tidy. Julia's
own handling is not usable here: its `InterruptException` reaches whichever task happens to be running, and may be
lost, and exiting on the signal prints a crash report.
"""
function endOnInterrupt()
    if Sys.iswindows()
        Base.exit_on_sigint(true)
    else
        ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), Base.SIGINT, C_NULL)      # C_NULL: the system default
    end
    return nothing
end

"What `mapatlas movie` reports when done: the library's summary, naming flags."
printMovieSummary(r) =
    println(replace(sprint(show, MIME"text/plain"(), r),
                    "within max_frames; give every or a range, or max_frames = 0," =>
                    "within --max-frames; give --every or --range, or --max-frames 0,"))

"Open a file or an address with the system's default program."
function openInBrowser(target::AbstractString)
    opener = Sys.isapple() ? "open" : Sys.iswindows() ? "explorer" : "xdg-open"
    Sys.which(opener) === nothing && return println("could not open a browser; open $target yourself")
    run(`$opener $(occursin("://", target) ? target : abspath(target))`; wait = false)
    return nothing
end

"Print what `cleanAtlas` did, as `mapatlas clean` reports it; with `quiet`, only the `--remove` keys not found."
function printCleaned(r, dst; quiet::Bool = false)
    if !quiet
        println("cleaned $(r.maps) maps (format v$(r.formatVersion)): $dst")
        println("  removed: ", isempty(r.removed) ? "nothing" : join(r.removed, ", "))
        isempty(r.shortened) || println("  cut to file names: ", join(r.shortened, ", "))
    end
    isempty(r.absent) && return
    msg = "mapatlas clean: not in the header, so not removed (--remove): " * join(r.absent, ", ")
    quiet ? println(stderr, msg) : printBoth(msg)
end
