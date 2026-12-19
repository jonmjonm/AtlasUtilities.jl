# AtlasUtilities library reference

AtlasUtilities is the library behind the `mapatlas` command (see [the command reference](cli/index.md)): everything the
command does is a function here, usable from other Julia code. For the relabeling algorithm and its file formats,
see [the relabeling specification](relabel.md).

## Setup

```julia
using AtlasIO         # Map, Districting and atlas I/O: not re-exported by AtlasUtilities
using AtlasUtilities
using CycleWalk       # only for the writer functions (see "Writers")
using StreamHistogram # only to query the histograms
```

AtlasIO, CycleWalk and StreamHistogram are in the General registry: add each one you load to your environment
by name (`Pkg.add("StreamHistogram")`).

[AtlasIO](https://github.com/jonmjonm/AtlasIO.jl) defines the types the functions work on:

```julia
Districting = Dict{Tuple{Vararg{String}}, Int64}   # node key -> district label

Base.@kwdef struct Map{T,W<:Real}
    name::String
    districting::Districting
    weight::W          # Int64 (the default) or Float64, as the atlas header's weightType says
    data::T
end
```

Conventions: function names are camelCase and keywords snake_case. Functions print nothing and return what they
did; `progress = true` shows a progress bar. Existing output files are kept unless `force = true`. An output
file is written under a temporary name beside it (`out.tmp.jsonl.gz`) and moved into place only when complete, so
a function that fails leaves no partial file (and an output atlas may be its input); `keep_partial = true`
(`relabelAtlas`, `cleanAtlas`, `addMapData`, `extractMapData`, `extractAssignments`) keeps what it wrote as
`out.incomplete.jsonl.gz`, with a warning. A damaged map is an `AtlasFormatError` naming the file, line and map
(`"cut.jsonl, line 23 (map 20): ..."`). `cores`
defaults to `Threads.nthreads()`. Atlases may be format v1 or v2 (see AtlasIO's
[atlas_format.md](https://github.com/jonmjonm/AtlasIO.jl/blob/main/atlas_format.md)); an atlas written from
another keeps its format version. To convert between versions use AtlasIO's `convertAtlas`.

## What is exported

| Group | Exported | Public, not exported |
|-------|----------|----------------------|
| [Reading](#reading) | `atlasInfo`, `listMapData`, `listNodes`, `extractScripts`, `mapWeightScale`, `recordedLogZ` | `atlasHeaderInfo`, `nodeIdString` |
| [Sharing](#sharing) | `cleanAtlas` | |
| [Relabeling](#relabeling) | `relabelAtlas`, `findRelabeling`, `relabelMap`, `confusionMatrix`, `permutationFromConfusion`, `hammingDistance`, `Hierarchy`, `loadHierarchy`, `loadPopulation` | |
| [Analysis](#analysis) | `summarizeMapData`, `mapDataHistograms`, `writeHistograms`, `extractMapData`, `extractAssignments`, `assignmentMatrix`, `MapDataSummary`, `FieldSummary` | `MapWeights` |
| [Map viewer](#map-viewer) | `writeAtlasViewer`, `serveAtlasViewer`, `mapSVG`, `viewMaps`, `districtsByRow`, `writeAtlasMovie`, `loadViewerGeometry`, `ViewerGeometry` | `ViewerSummary`, `ViewerServer`, `MapSVG`, `ViewerPage`, `MovieSummary` |
| [Writers](#writers) (need CycleWalk) | `addMapData`, `WriterSet`, `computeWriters`, `writerFields`, `listWriters` | `listWriterDetails`, `loadGraph` |

Use a public, unexported name qualified, e.g. `AtlasUtilities.loadGraph`.

## Reading

### `atlasInfo`

```julia
atlasInfo(atlasPath) -> Dict{String,Any}
atlasInfo(atlas)     -> Dict{String,Any}      # an atlas already open
```

The metadata of an atlas as data: `"header"` (description, date, map param type, weight type, format version),
`"parameters"` (the atlas parameters verbatim, including the bulky embedded `script`) and `"map_data"` (the
sorted field names in the first map, empty if there are no maps).

```julia
info = atlasInfo("atlas.jsonl.gz")
info["parameters"]["districts"]
info["map_data"]                   # e.g. ["get_log_spanning_trees", ...]
```

`AtlasUtilities.atlasHeaderInfo(atlasPath) -> String` renders it as the text `mapatlas info` prints (without the
embedded sources).

### `listMapData`

```julia
listMapData(atlasPath) -> Union{Vector{String},Nothing}
```

The sorted data field names of the first map; `nothing` if the atlas has no maps (a map whose data is empty
gives `String[]`).

### `listNodes`

```julia
listNodes(atlasPath; map = 1) -> Vector{String}
```

The node ids of the `map`-th map, sorted; the components of a multiscale id are joined with `:` (as
`AtlasUtilities.nodeIdString(key)` does).

### `extractScripts`

```julia
extractScripts(atlasPath, dir = pwd(); force = false) -> (written, skipped, entries)
```

Writes the sources embedded in the header (the run script, its includes and the TOML config) into `dir`, under
the basename the run recorded, never to the recorded path. `written` and `skipped` are paths; `entries` lists
each handled entry as `entry => path` in order, with `entry` one of `"script"`, `"toml_config"` or
`"script_includes[<name>]"`.

### `mapWeightScale`

```julia
mapWeightScale(atlas; log_weights = false) -> Symbol      # an atlas already open
```

How the atlas records its map weights: `:log` when its `"map weights"` parameter is `"logarithmic"` (CycleWalk's
annealed importance sampling and annealed SMC atlases: each weight is the natural log of an importance weight), `:linear` when it is `"linear"` or absent. `log_weights = true` reads
an atlas without the parameter as `:log`, for one written before the parameter existed; it is an error with an
atlas that says `"linear"`, as is any other value of the parameter. The analysis functions below take the same
`log_weights` keyword.

```julia
openAtlas(a -> mapWeightScale(a), "ais.jsonl.gz")       # :log
```

### `recordedLogZ`

```julia
recordedLogZ(atlas) -> Union{Float64, Nothing}          # an atlas already open
```

The estimate of `log(Z_target/Z_base)` the run recorded in its `"chain.logZ"` parameter, or `nothing`. CycleWalk's
annealed SMC records it, since its map weights (the weights since the last resampling) do not give it.
`summarize-map-data` and `about.md` show it.

```julia
openAtlas(recordedLogZ, "smc.jsonl.gz")                 # e.g. -41.7
```

## Sharing

### `cleanAtlas`

```julia
cleanAtlas(src, dst; remove = String[], keep = String[], keep_script = false, keep_config = false,
           cores = Threads.nthreads(), keep_partial = false)
    -> (maps, formatVersion, removed, shortened, absent)
```

Writes `dst`, a copy of the atlas `src` without the personal information in its header, for sharing (the
library form of `mapatlas clean`). Taken out of the atlas parameters: `"user"` and `"user_full_name"`; the
embedded sources (`"script"`, `"script_includes"` with `"script_includes_unresolved"` and
`"script_includes_skipped"`, and `"toml_config"`); and directories: `"script_name"` and `"toml_config_file"`
become bare file names, and every other string that is an absolute path, at any depth, is cut to its file name
(keys too), as is the header's `"description"` if it is one. A path that ends in a user's name becomes `"[user]"`,
and in `"notes"` and the description only the words that are paths are cut. `remove` names more top-level keys to take out;
`keep_script` keeps the script and the files it includes, and `keep_config` the TOML config (their text unchanged,
recorded directories still cut to file names, and `"script_includes_unresolved"` still removed); `keep` names keys
to leave exactly as they are, and naming one the header does not have is an error. The maps are copied byte for byte, so `dst` has `src`'s format
version, and a header with nothing to take out is copied unchanged.

Returns the number of maps, the format version (`"1"` or `"2"`), the keys removed, where a path was cut
(`"script_name"`, `"added map data[1].graph"`, `"ct.json (a key)"`, ...; never the path itself), and the `remove`
keys the header does not have. Only whole strings are recognised as paths, so free text (`"notes"`, the
description) is left for you to check.

```julia
r = cleanAtlas("run.jsonl.gz", "shared.jsonl.gz"; remove = ["notes"])
r.removed        # ["user", "user_full_name", "script", "notes"]
```

## Relabeling

### `relabelAtlas`

```julia
relabelAtlas(src, dst; graph = nothing, node_col = nothing, first_map = false, population_file = nothing,
             population_attr = nothing, cores, progress = false, keep_partial = false) -> Int
```

Relabels the district numbers of every map of `src` so consecutive maps are as similar as possible, writes `dst`
and returns the number of maps. `graph` (a dual-graph JSON) is needed for multiscale atlases, whose node sets
vary. `first_map = true` aligns every map to map 1 instead of to its predecessor. `population_file` and
`population_attr` weight the alignment by population. The columns of these files that the atlas's node keys use are the
ones it records as `"levels in graph"`; for an atlas without them give `node_col`, a column or a vector of them,
coarsest first. Given columns win, with a warning if they are not the recorded ones.

```julia
relabelAtlas("atlas.jsonl.gz", "relabeled.jsonl.gz")
relabelAtlas("ms.jsonl.gz", "out.jsonl.gz"; graph = "nc.json",
             population_file = "nc.json", population_attr = "pop2020cen")
```

### `findRelabeling`, `relabelMap`

```julia
findRelabeling(ref::Map, cur::Map, d::Int; pop = nothing) -> Vector{Int}
findRelabeling(ref::Map, cur::Map, d::Int, h::Hierarchy; pop = nothing) -> Vector{Int}
relabelMap(m::Map, σ::Vector{Int}) -> Map
```

`findRelabeling` returns the permutation `σ` of `1:d` that minimizes the district-wise Hamming distance between
`ref` and `cur` after relabeling; `d` is the number of districts. The first form needs both maps to have the
same node keys, the `Hierarchy` form resolves both to the finest units first. `relabelMap` applies `σ`
(`j -> σ[j]`), keeping name, weight and data. **It changes `m.districting` in place**: the returned map shares
that `Dict`, so pass a copy if you need `m` under its old labels.

```julia
σ = findRelabeling(ref, cur, d)
aligned = relabelMap(cur, σ)
```

### `confusionMatrix`, `permutationFromConfusion`, `hammingDistance`

```julia
confusionMatrix(ref, cur, d; pop = nothing) -> Matrix{Int}          # and the Hierarchy form
permutationFromConfusion(O, d) -> Vector{Int}
hammingDistance(ref, cur, d; pop = nothing) -> Int                  # and the Hierarchy form
```

`O[i,j]` is the overlap (node count, or population with `pop`) of district `i` of `ref` and district `j` of
`cur`; `findRelabeling` is `permutationFromConfusion(confusionMatrix(...), d)`. `hammingDistance` is the distance
**as currently labeled**, `Σᵢ |Dᵢ Δ D̂ᵢ|`, or its population-weighted analogue.

### `Hierarchy`, `loadHierarchy`, `loadPopulation`

```julia
loadHierarchy(jsonPath, levels) -> Hierarchy
loadPopulation(jsonPath, levels, attr) -> Dict{Tuple{Vararg{String}},Int}
```

A `Hierarchy` holds the level names (finest last, e.g. `["county", "prec_id"]`, the atlas parameter
`"levels in graph"`) and every finest unit's key, read from a node-link dual-graph JSON. `loadPopulation` reads
a population attribute keyed the same way, for the `pop` keyword above.

## Analysis

### `summarizeMapData`

```julia
summarizeMapData(atlasPath; max_maps = 0, cores, progress = false, log_weights = false) -> MapDataSummary
```

For every map-data field, the mean, standard deviation and min, quartiles and max (one entry per index for a
vector field, each map's vector sorted first), with weighted versions when the map weights vary. Displaying the
result (at the REPL, or with `show(io, MIME"text/plain"(), s)`) gives the text of `mapatlas summarize-map-data`;
`print(s)` gives one line. Both types, `MapDataSummary` and `FieldSummary`, are exported. As data: `s.nmaps`, and `s.fields[name]`, a summary with
`nobs`, `min`, `max`, `unweighted` (`mean`, `std`, `quartiles`, ...), `weighted` (or `nothing`),
`effective_sample_size` and `total_weight`, or a vector of them for a vector field; and `s.weight_scale`,
`:linear` or `:log` (see [`mapWeightScale`](#mapweightscale)); for log weights also `s.log_total_weight` and
`s.estimates_log_z` (whether the log mean weight estimates `log(Z_target/Z_base)`: annealed importance sampling);
and `s.log_z`, the run's own recorded estimate (see [`recordedLogZ`](#recordedlogz)) or `nothing`.

```julia
s = summarizeMapData("atlas.jsonl.gz")
show(stdout, MIME"text/plain"(), s)       # the report; `s` alone at the REPL shows it too
s.fields["get_log_spanning_forests"].unweighted.mean
```

### `mapDataHistograms`

```julia
mapDataHistograms(atlasPath; writers = nothing, burn_in = 0, max_maps = 0, sort_values = true,
                  cores, progress = false, integer = false, bin_range = nothing, bin_num = 50,
                  bins = nothing, moment_powers = [1, 2, 4, 8], log_weights = false)
    -> (Dict{String,Union{StreamingHistogram,Vector{StreamingHistogram}}}, nmaps, mapWeights)
```

Reads the atlas once and accumulates each field into a
[StreamHistogram](https://github.com/jonmjonm/StreamHistogram.jl) `StreamingHistogram`: one for a scalar field,
one per index for a vector field. With `sort_values` (the default) each map's vector is sorted first, so
histogram `j` holds the `j`-th smallest value of each map, comparable across maps even when district labels are
not. `writers` (a [`WriterSet`](#writers)) also computes writer fields. Every value is added with its map's
weight, so each histogram answers unweighted and weighted questions; a negative or non-finite weight is an error.
For an atlas of log weights (see [`mapWeightScale`](#mapweightscale)) each map counts `exp(logw - shift)`, the
`shift` being the largest log weight, found in the same single pass: the weighted statistics and
`effectivesamplesize` are those of `exp(logw)`, and `totalweight` is relative to the shift. `mapWeights`, an
`AtlasUtilities.MapWeights`, gives `scale`, `nmaps`, `shift` and `log_total_weight` (`log Σ exp(logw)`, or
`log Σ w`); `AtlasUtilities.log_mean_weight(mapWeights)` subtracts `log(nmaps)`. The dict then also holds
`"log_map_weight"`, a histogram of the log weights (default bins; the field options do not apply).

```julia
using AtlasUtilities, StreamHistogram
hists, n = mapDataHistograms("atlas.jsonl.gz")
h = hists["get_log_spanning_trees"]             # a vector field: one histogram per sorted index
mean(h[1]), quantile(h[1], [0.05, 0.5, 0.95])
weightedMean(h[1]), effectivesamplesize(h[1])
```

### `writeHistograms`

```julia
writeHistograms(outdir, hists; atlas = nothing, burn_in = 0, max_maps = 0, compress = true, force = false,
                map_weights = nothing)
    -> (written, skipped)
```

Writes each field's histograms to `<field>-histogram.csv[.gz]` (the exact bins) and
`<field>-histogram.json[.gz]` (the statistics), and with `atlas` given an `about.md` (listed first in
`written`). A nonzero `max_maps` adds `-partial` to the file names; pass the `burn_in` and `max_maps` the
histograms were built with, and the `map_weights` that came with them (for log weights, `about.md` then gives the
log total and mean weight, and each JSON the `log_weight_shift`).

### `extractMapData`

```julia
extractMapData(atlasPath, outdir = <atlas path without its extension>; writers = nothing, compress = true,
               force = false, max_maps = 0, cores, progress = false, keep_partial = false, log_weights = false)
    -> (outdir, written, skipped, nmaps)
```

One CSV per data field (a row per map: name, values, `map_weight`, or `log_map_weight` for an atlas of log
weights) and an `about.md`, which is first in
`written`. `writers` computes more fields; a field whose file is kept is not computed. A nonzero `max_maps` adds
`-partial` to the file names. An atlas with no maps writes nothing.

```julia
ws = WriterSet(["get_isoperimetric_scores"]; graph = "CT_pct20.json", pop_col = "POP20", node_col = "NAME",
               area_col = "area", border_col = "border_length", edge_perimeter_col = "length")
extractMapData("run.jsonl.gz"; writers = ws)
```

### `extractAssignments`, `assignmentMatrix`

```julia
extractAssignments(atlasPath, outpath = <default>; graph = nothing, node_col = nothing, compress = true,
                   force = false, cores, progress = false, keep_partial = false) -> (path, nmaps, units, scale) or nothing
assignmentMatrix(atlasPath; graph = nothing, node_col = nothing, cores, progress = false, log_weights = false)
    -> (names, weights, units, unitNames, districts, weightScale)
```

The district of every unit in every map: written as one wide CSV (`<atlas>-assignments.csv[.gz]`), or returned
as a `maps × units` matrix. With `graph`, the units are the dual graph's finest ones (`node_col` as for `relabelAtlas`); otherwise the maps' nodes,
or for a multiscale atlas the finest regions seen in it. `extractAssignments` returns `nothing` if the file
exists and `force` is not set, and `nmaps = 0` for an atlas with no maps; `scale` describes the columns when they
are not simply the maps' nodes. The matrix holds 8 bytes per map per unit. `weights` are as recorded;
`weightScale` is `:log` when they are log weights (exponentiate them, after subtracting their maximum, before
using them as weights).

```julia
A = assignmentMatrix("atlas.jsonl.gz"; graph = "NC_pct21.json")
# how often two units share a district, weighted by the maps' weights
together(i, j) = sum(A.weights[A.districts[:, i] .== A.districts[:, j]]) / sum(A.weights)
```

## Map viewer

### `writeAtlasViewer`

```julia
using AtlasUtilities, Shapefile      # Shapefile only for shapefile geometry
r = writeAtlasViewer("run.jsonl.gz", "precincts.zip", "view.html"; key = "county,prec_id")
```

Writes a self-contained HTML page showing the atlas's maps one at a time (see [`mapatlas view`](cli/view.md) for
the page). `geometry` is a path or a `ViewerGeometry`. `key` names the geometry's columns that match the atlas's node
keys; by default they are the ones the atlas records as `"levels in graph"`. Other keywords: `every`, `range`, `max_maps` (default
20,000; 0 for no limit), `align` (`:previous`, `:first`, `:none`), `county_column`, `key_join`, `title`,
`population_file`/`population_attr`, `cores`, `progress`, `keep_partial`, and `starting`, a function called before
the maps are read through with the number of maps and an estimate of the size. Returns a `ViewerSummary` (public):
the maps shown, the step between them, the page's size, how the node keys matched and which data fields were left
out. The page is written under a temporary name and moved into place when complete.

### `serveAtlasViewer`

```julia
using AtlasUtilities, Shapefile
serveAtlasViewer("run.jsonl.gz", "precincts.zip"; key = "county,prec_id",
                 ready = s -> println(s.url))                              # until Ctrl-C

server = serveAtlasViewer("run.jsonl.gz", "precincts.zip"; key = "county,prec_id", block = false)
server.url                       # open this in a browser
close(server)
```

The same page served from this computer, for atlases too large for a file or to look at before a run is read
through. Keywords as in `writeAtlasViewer` (`key`, `every`, `range`, `align`, `county_column`, `key_join`,
`title`, `population_file`/`population_attr`, `cores`), plus `port` (0: any free one), `ready`, called with the
server once the first map is read, and `block`. It returns once the first map has been read (`block = false`), so a
geometry or key that does not fit the atlas errors in the caller. A damaged map later on stops the reading; the
maps before it stay viewable and the page says why. The `ViewerServer` (public) has `url` and `port`; `close`,
`isopen` and `wait` work on it. Run Julia with a few threads (`-t 4`) for faster reading.
In a Julia session, Ctrl-C usually stops a blocking server but Julia does not guarantee which task receives it; with
`block = false`, `close(server)` always works.

### `mapSVG`

```julia
g = loadViewerGeometry("precincts.zip"; key = "county,prec_id")
picture = mapSVG(g, map; width = 800)     # shows inline in a notebook
write("map.svg", picture)
```

A picture of one map (an atlas `Map`, or its districting), colored as the viewer colors it. Keywords: `width`,
`borders`, `county_lines`, `districts` (the plan's number of districts, which sets the colors above 20) and
`title`. District numbers are used as stored. Returns a `MapSVG` (public).

### `viewMaps`

```julia
viewMaps(maps, g; height = 600)                        # the viewer, in a notebook cell
write("view.html", viewMaps(maps, g))
writeAtlasViewer(maps, g, "view.html")                 # the same, returning a ViewerSummary
```

The viewer for a vector of `Map`s or districtings already in memory, with the district numbers matched from map to
map (`align`, `population_file` and the other keywords as in `writeAtlasViewer`). Returns a `ViewerPage` (public). In a notebook, click in the frame
before using the keys.

### `districtsByRow`

```julia
labels = districtsByRow(g, map)     # labels[r] belongs to g.outlines[r], named g.keys[r]; 0: not in the map
```

The district of every shape, for plotting with other tools or joining a map with the geometry's other columns.

### `writeAtlasMovie`

```julia
r = writeAtlasMovie("run.jsonl.gz", g, "run.mp4"; range = 1:500, fps = 8, field = "get_log_spanning_forests")
```

A movie of the atlas's maps, one per frame, `.mp4` or `.gif`, made with the ffmpeg of FFMPEG_jll. Keywords: `key`,
`every`, `range`, `max_frames` (3,000; 0 for no limit), `fps`, `width` (1600, or 800 for a GIF), `align`,
`caption`, `field` (a data field to show in the caption), `borders`, `county_column`, `key_join`,
`population_file`/`population_attr`, `cores`, `progress` and `ffmpeg` (a name or path of your own ffmpeg to use instead of the bundled one; a bare name is
looked up on the `PATH`). Returns a
`MovieSummary` (public).

### `loadViewerGeometry`, `ViewerGeometry`

```julia
g = loadViewerGeometry("precincts.zip"; key = "county,prec_id")        # needs `using Shapefile`
g = loadViewerGeometry("grid_graph_10_by_10.json"; key = "node_name")
```

The outlines, county lines and key lookup of a viewer. A shapefile's outlines are simplified to within
`tolerance` (0.5 of the 1600 screen units across the map), neighbors keeping a shared border; a graph's nodes become
their Voronoi cells with respect to their neighbors, so the shapes follow the node positions given. `county_column`
defaults to a column named `county` in any capitalization, and `""` turns county lines off. With several `key`
columns, a map may also name a unit by their values joined with `key_join` (default `"_"`, as in `"DAVIDSON_18"`).

## Writers

CycleWalk writer statistics (spanning-tree counts, isoperimetric scores, partisan margins, ...). These live in
an extension: run `using CycleWalk` first, or calling them says to.

### `WriterSet`

```julia
WriterSet(functions; config = nothing, graph = nothing, pop_col = nothing, node_col = nothing,
          area_col = nothing, border_col = nothing, edge_perimeter_col = nothing,
          node_data = String[], vote_cols = Tuple{String,String}[], atlas = nothing)
writerFields(ws) -> Vector{String}
```

The writers, ready to evaluate, with their dual graph built once. `functions` is a vector of writer names (or one
name). The graph is described by a CycleWalk TOML `config` (its `[plans]` table) and/or the keywords, which
override it: `graph` (the dual-graph JSON), `pop_col`, `node_col` (the column the districting keys use, or for a
multiscale atlas the vector of them, coarsest first, e.g. `["county", "prec_id"]`) and the geometry columns some
writers need. The partisan writers `get_partisan_margins` and `get_partisan_seats` need
`vote_cols`, a vector of `(votes1, votes2)` column pairs; each pair gives a field
`<writer>_<votes1>_<votes2>`. `writerFields` lists the fields in order.

Give `atlas`, the path of the atlas the writers are for, to leave out `node_col`: the key columns are then the ones
its header records as `"levels in graph"`. `addMapData(src, dst, functions; ...)` does this with `src`. Key columns
from `node_col` or `config` win, with a warning if they are not the recorded ones. Older CycleWalk atlases do not
record them, so they need `node_col`.

With two key columns, `get_log_spanning_trees` and `get_log_spanning_forests` count only the trees that stay connected
within each county (or the district's piece of it), as MetropolizedForestRecom does; the value is `-Inf` where there are
none, which `addMapData` reports as an error. `get_log_spanning_trees_flat` and `get_log_spanning_forests_flat` count
all the trees on the finest units, as CycleWalk does. With one key column the two kinds are equal; with three or more,
only the `_flat` ones are available.

In the same way `get_log_linking_edges` follows MetropolizedForestRecom with two key columns, and
`get_log_linking_edges_flat` follows CycleWalk. The other writers see only the graph of the finest units.

### `addMapData`

```julia
addMapData(src, dst, ws::WriterSet; overwrite = false, cores, progress = false, keep_partial = false) -> Int
addMapData(src, dst, functions; <WriterSet's keywords>, overwrite = false, cores, progress = false,
           keep_partial = false) -> Int
```

Adds the writers' values to every map's data, writes `dst` and returns the number of maps. A field that already
exists is an error unless `overwrite = true`. The header of `dst` records an `"added map data"` entry
(`"by": "addMapData"`, the AtlasUtilities `version`, `fields`, `graph`, `date`).

```julia
using AtlasUtilities, CycleWalk
addMapData("in.jsonl.gz", "out.jsonl.gz", ["get_log_spanning_trees"]; graph = "CT_pct20.json",
           pop_col = "POP20", node_col = "NAME", progress = true)
```

### `computeWriters`

```julia
computeWriters(ws, m::Map) -> Dict{String,Any}
computeWriters(ws, maps::AbstractVector{<:Map}; cores) -> Vector{Dict{String,Any}}
computeWriters(ws, path_or_atlas; cores, skip = 0, max = typemax(Int))
    -> iterator of (name, weight, values)
```

The same statistics on maps in memory, or streamed from a file in file order. Each value is a scalar or a
per-district vector indexed by the map's own district numbers, exactly as `addMapData` writes it. When streaming
with several threads, set `BLAS.set_num_threads(1)`.

```julia
ws = WriterSet(["get_log_spanning_trees", "get_partisan_margins"];
               graph = "CT_pct20.json", pop_col = "POP20", node_col = "NAME",
               vote_cols = [("G20PREDEM", "G20PREREP")])
maps = collect(eachMap("atlas.jsonl.gz"))
stats = computeWriters(ws, maps)                        # one Dict per map, in parallel
stats[1]["get_partisan_margins_G20PREDEM_G20PREREP"]    # district 1 first
for r in computeWriters(ws, "atlas.jsonl.gz")           # streamed
    println(r.name, " ", r.values["get_log_spanning_trees"])
end
```

Writers with a partition-free method are evaluated straight from the districting; the others on the map's
partition rebuilt as CycleWalk does at startup, which draws a random spanning tree per district. The values do
not depend on the tree, but their last digits can.

### `listWriters`, `listWriterDetails`, `loadGraph`

```julia
listWriters() -> Vector{String}
AtlasUtilities.listWriterDetails() -> (plain = [(name, fast), ...], partisan = [...])
AtlasUtilities.loadGraph(; <graph keywords of WriterSet>) -> the CycleWalk graph
```

`listWriters` gives the names `WriterSet` accepts (it runs every CycleWalk `get_*` writer once, so it takes a
moment). `listWriterDetails` also says which are fast (partition-free) and which are partisan.

## Worked example: relabeling in memory

```julia
using AtlasIO, AtlasUtilities

atlas = openAtlas(smartOpen("atlas.jsonl.gz", "r"))
d = Int(atlas.atlasParam["districts"])
ref = nextMap(atlas)
maps = Map[]
while !eof(atlas)
    global ref
    cur = nextMap(atlas)
    aligned = relabelMap(cur, findRelabeling(ref, cur, d))
    push!(maps, aligned)
    ref = aligned              # chain, as relabelAtlas does by default
end
close(atlas)
```

`relabelAtlas` does this from file to file, in parallel and with the multiscale and population options.
