# Changelog

## [Unreleased]

## [0.5.3] - 2026-12-19

**Changed values:** with two key columns (a config with two `geo_units`), `get_log_spanning_trees` and
`get_log_spanning_forests` now give a different, smaller count; see Changed below. Do not mix values computed by
0.5.2 and 0.5.3 for such an atlas. With one key column nothing changes.

The command-line changes are in AtlasCLI 0.1.1, which needs this version.

### Added

- Writers on multiscale atlases without a config file: `--node-col county,prec_id` (`mapatlas add`, and `--add` of
  the two extract commands), or `node_col = ["county", "prec_id"]` in `WriterSet`, `addMapData` and `loadGraph`.
- The key columns may be left out when the atlas records them (`levels in graph` in `mapatlas info`): `mapatlas add`,
  `--add` and `addMapData` read them from the atlas, and `WriterSet` and `loadGraph` from a new `atlas` keyword.
  `--node-col` and a config's `geo_units` still win, with a warning if they differ from the recorded ones.
- `mapatlas view` and `mapatlas movie` no longer need `--key` when the atlas records its key columns and the geometry
  has columns of the same names; likewise `key` in `writeAtlasViewer`, `serveAtlasViewer` and `writeAtlasMovie`.
- `--node-col` in `mapatlas relabel` and `mapatlas extract-assignments`, and `node_col` in `relabelAtlas`,
  `extractAssignments` and `assignmentMatrix`, to use a graph with an atlas that does not record its key columns.
- `get_log_spanning_trees_flat`, `get_log_spanning_forests_flat` and `get_log_linking_edges_flat`: the counts on the
  graph of the finest units, as CycleWalk makes them, whatever the key columns.

### Changed

- With two key columns, `get_log_spanning_trees` and `get_log_spanning_forests` now count only the trees that stay
  connected within each county, as MetropolizedForestRecom does, in place of all trees on the precincts. This changes
  the values for a config with two `geo_units`; the `_flat` writers give the old ones. With three or more key columns
  the plain names are an error. `get_log_linking_edges`, which failed on multiscale atlases, follows
  MetropolizedForestRecom in the same way. Nothing changes with one key column.
- The fast writers look up each map's districts with an index built once per run, so they take less time per map.
- Key columns that do not name each node of the graph once, or are missing from it, are now reported by name, in
  place of `AssertionError: false` from MetropolizedForestRecom.

### Fixed

- The writers without a fast method (`get_cut_edge_sum`, `get_isoperimetric_score`, `get_log_linking_edges`, ...)
  failed on every multiscale atlas, with an `AssertionError`.

## [0.5.2] - 2026-12-14

### Changed

- A zipped shapefile (`loadViewerGeometry`) is now unpacked with the `7z` of p7zip_jll, a standard library that
  comes with Julia, in place of unzip_jll, which the General registry has deprecated (it mishandles UTF-8 file
  names on Windows). AtlasUtilities no longer depends on unzip_jll, and Pkg stops warning about it.

## [0.5.1] - 2026-12-12

### Documentation

- A Documenter site, at https://jonmjonm.github.io/AtlasUtilities.jl, replaces the long README: the library
  reference and the relabeling specification, an API page built from the docstrings, and the `mapatlas` command
  reference split over several pages.
- The README is now short, with an example of the library. AtlasCLI has its own README.
- The planning notes moved from `docs/` to `plans/`.

### Programs come with the package

- ffmpeg (for `writeAtlasMovie` and `mapatlas movie`) and unzip (for a zipped shapefile in `loadViewerGeometry`) are
  now run from the JLL packages FFMPEG_jll and unzip_jll, which Pkg installs with AtlasUtilities. Nothing has to be
  installed on the machine, and a zipped shapefile now works on Windows, which has no `unzip`.
- `writeAtlasMovie`'s `ffmpeg` keyword now defaults to `nothing`, meaning the bundled ffmpeg. Give a name or path
  (`ffmpeg = "ffmpeg"`, which is looked up on the `PATH`) to use your own build. A name that is not found is still
  an error.

## [0.5.0] - 2026-12-08

The first release in the Julia General registry: AtlasUtilities 0.5.0, with the `mapatlas` command as AtlasCLI 0.1.0.

### Installing

- Installing AtlasCLI from a registry or with `Pkg.add` from GitHub now works on Julia 1.11, where its build step
  failed.
- AtlasCLI has its own copy of the license.
- The installed `mapatlas` survives `Pkg.gc`, which deleted its environment and left a command that could not
  start. If yours is in that state, run the build step again.

### Cleaning an atlas for sharing

- New `mapatlas clean` (library: `cleanAtlas`): a copy of an atlas without the personal information in its header.
  It takes out who ran it (`user`, `user_full_name`), the embedded sources (`script`, `script_includes`,
  `toml_config`) and directories (`script_name` and `toml_config_file` become bare file names, and absolute paths
  anywhere in the header are cut to file names, and one ending in a user's name becomes `[user]`).
  `--keep-script` and `--keep-config` keep the sources;
  `--remove` and `--keep` name more keys to take out or to leave (a `--keep` key not in the header is an error). The maps are copied byte for byte, so the copy
  keeps the format version.

### Map viewer

- New `mapatlas view <atlas> --geo <file> --key <columns>`: writes one self-contained web page that shows the maps
  one at a time, stepped with the keyboard, with zoom and pan, county lines, a panel of each map's data and a
  timeline. Geometry comes from a shapefile or from a node-link graph with node positions. District numbers (and so
  colors) are matched from map to map with the Hungarian algorithm. Large atlases are thinned to 20,000 maps unless
  told otherwise (`--every`, `--range`, `--max-maps`).
- New exported library functions `writeAtlasViewer`, `loadViewerGeometry` and the type `ViewerGeometry`.
  Reading shapefiles needs `using Shapefile` (a new package extension).
- `mapatlas view --serve` (library: `serveAtlasViewer`) serves the same page from this computer instead of writing
  it, showing the maps while the atlas is still being read, with no limit on their number. It listens on
  127.0.0.1 only and answers only requests carrying the random token in the printed address. Maps are kept in
  memory. The core library gains two standard-library dependencies, `Sockets` and `Random`.
- The installed `mapatlas view` runs with 4 threads unless `JULIA_NUM_THREADS` is set (reinstall to get this).
- For maps in memory: `mapSVG(geometry, map)`, a picture of one map; `viewMaps(maps, geometry)`, the viewer in a
  notebook (`writeAtlasViewer` also takes a vector of maps); and `districtsByRow(geometry, map)`, the district of
  every shape.
- New `mapatlas movie` (library: `writeAtlasMovie`): a movie of the maps, `.mp4` or `.gif`, with an optional caption
  giving the map number and one data field. It needs the program ffmpeg; no Julia package is added.

### Log map weights

- An atlas whose parameter `"map weights"` is `"logarithmic"` records each map's natural-log weight (CycleWalk's
  annealed importance sampling and annealed SMC). `mapatlas extract-map-data-histogram` and
  `summarize-map-data` now weigh each map by `exp(logw - shift)`, the shift being the largest log weight, found
  in the same single pass (with StreamHistogram's `scaleWeights!`); before, a negative log weight was an error and
  the others were used as if linear. Each JSON gives the shift as `log_weight_shift`.
- For such an atlas, `summarize-map-data` and `about.md` give the log total weight and log mean weight; for
  annealed importance sampling the log mean weight is labelled as the estimate of `log(Z_target/Z_base)`.
- When the run recorded its own estimate of `log(Z_target/Z_base)` (CycleWalk's annealed SMC writes `"chain.logZ"`),
  `summarize-map-data` and `about.md` give it; `recordedLogZ(atlas)` reads it.
- For such an atlas, the histograms include one of the log weights themselves, `log_map_weight`.
- `extract-map-data` names the weight column `log_map_weight` for such an atlas (the values are unchanged).
- `--log-weights` (`log_weights = true` in the library) reads an atlas written before the parameter existed as
  log-weighted.
- New exported function `mapWeightScale(atlas)`. `mapDataHistograms` also returns a `MapWeights` (public: the
  scale, number of maps, shift and log total weight), which `writeHistograms` takes as `map_weights`.
  `assignmentMatrix` also returns `weightScale`; `MapDataSummary` has `weight_scale`, `log_total_weight` and
  `estimates_log_z` fields.
- Requires StreamHistogram 0.2.2 (for `scaleWeights!`).
- The `mapatlas add --list-writers` snapshot names CycleWalk 0.2.7.

## [0.4.0]

**Breaking.** AtlasUtilities is now a library, and the command is a separate package, AtlasCLI (in `AtlasCLI/`), first released as 0.1.0.

### Atlas output

- The `"added map data"` header entry now reads `"by": "addMapData"` (was `"atlas add"`) and records the
  AtlasUtilities `version`. Entries already in an atlas are left as they are.
- The `about.md` of `extract-map-data` names `mapatlas info`.

### The command

- **Renamed from `atlas` to `mapatlas`** (`atlas` collides with MongoDB's command). Its subcommands, options and
  output files are otherwise unchanged; messages name `mapatlas`.
- Installed from AtlasCLI (see README.md). An old `atlas` launcher is left in place: remove it with
  `rm ~/.julia/bin/atlas ~/.julia/completions/_atlas`.
- **`render` and `install-render` are removed** (plotting is being redesigned; the code is on the `pre-refactor`
  branch), with `render_map`, `run_render` and `districtColors`.
- The zsh completion script no longer fails to parse (apostrophes in help text left it unbalanced).
- Some error messages are reworded: each names `mapatlas <command>` and its flags.

### The library

- The `run_*` drivers are gone. In their place are exported functions that print nothing and return what they did:
  `relabelAtlas`, `listNodes`, `extractScripts`, `addMapData`, `extractMapData`, `writeHistograms`,
  `summarizeMapData` (a `MapDataSummary` of `FieldSummary`s, both
  exported; displayed, it gives the command's text, and printed, one line) and `extractAssignments`.
  `convert` is AtlasIO's `convertAtlas`. See library.md.
- **Changed keywords:** `quiet = false` is now `progress = false` (silent by default), `sortVals` is `sort_values`,
  and the `add` and graph keywords of `extractMapData`/`mapDataHistograms` are now `writers = WriterSet(...)`.
- **`WriterSet` takes typed arguments:** a vector of names (or one name), not a comma-separated string;
  `vote_cols` as `(votes1, votes2)` pairs; `node_data` as a vector. Graph keywords default to `nothing`.
- **CycleWalk is a weak dependency.** `using AtlasUtilities` no longer loads it; `using CycleWalk` switches on
  the extension holding `addMapData`, `computeWriters`, `listWriters` and the `WriterSet` constructor, and calling
  them without it says so. `WriterSet`, `writerFields` and their types stay in the library.
- **No partial output on failure.** `relabelAtlas`, `addMapData`, `extractMapData`, `writeHistograms` and
  `extractAssignments` write each file under a temporary name and move it into place only when it is complete:
  a run that fails (a damaged map, a writer error) leaves an existing output as it was and no truncated file that
  a rerun would skip as done. An output atlas may now be its input (`mapatlas relabel a.jsonl.gz a.jsonl.gz`).
  `keep_partial = true` (`--keep-partial`) keeps what a failed run wrote, as `out.incomplete.jsonl.gz`, for
  debugging: every map before the one that failed.
  An input named like the output's temporary or kept file (reading `run.tmp.jsonl.gz` to write `run.jsonl.gz`)
  is refused rather than overwritten, and a histogram's CSV and JSON are written together or not at all.
- **A damaged map is located.** Its `AtlasFormatError` names the file, line and map
  (`cut.jsonl, line 23 (map 20): not a valid Atlas map line ...`); before, it said neither.
- New `public` (not exported) names: `nodeIdString`, `atlasHeaderInfo`, `listWriterDetails`, `loadGraph`.
- Comonicon and Pkg are no longer dependencies.
- **Julia 1.11 or later** (was 1.10).
- **StreamHistogram comes from the General registry** (0.2.1), no longer by URL from `[sources]`: add it with
  `Pkg.add("StreamHistogram")` and load it with `using StreamHistogram`. The library installs straight from
  GitHub (`Pkg.add(url = ...)`) on every supported Julia, not only 1.13+; the `mapatlas` command that way still
  needs 1.13+ (on 1.11 its build step cannot load the CycleWalk extension). AtlasCLI no longer lists
  StreamHistogram itself. CycleWalk compat is `0.2.5`, the first CycleWalk that allows AtlasIO 0.2.

### Development

- Tests are split between the packages; the library tests run without CycleWalk, then the CycleWalk ones.
- Aqua checks, and CI jobs with Codecov coverage for both packages, each run on 1 and 4 threads.
- Snapshot tests of every command's printed text and output files (`AtlasCLI/test/snapshots/`; rewrite them with
  `UPDATE_SNAPSHOTS=1`), and a test that `using AtlasUtilities` loads no heavy package and at most 35 packages.

## [0.3.2]

Everything since 0.3.1, which was the last version installed (none of 0.3.2–0.4.0 was released; they are folded in
here).

### Library API

- **`WriterSet` and `computeWriters`**: CycleWalk writer statistics computed on maps in memory, the library form
  of `atlas add`. `WriterSet(functions; graph keywords or config, vote_cols)` resolves the writers and builds the
  graph once; `computeWriters(ws, m)` returns each field's value in the map's own district numbering, and
  `computeWriters(ws, maps)` does a vector of maps in parallel. `writerFields(ws)` lists the fields (partisan
  writers expanded per vote pair), `listWriters()` the accepted names. Error messages shared with `atlas add` now
  name both the flag and the keyword (e.g. `--graph (graph =)`).
- **`assignmentMatrix(atlas; graph)`**: the district assignments as data instead of a CSV: map names, weights,
  the units (as node keys and as `extract-assignments` column names) and a maps × units matrix of district numbers.
  It uses the same units as `atlas extract-assignments` (now built on it), multiscale atlases and `graph`
  included.
- `mapDataHistograms` is documented in library.md, with the weighted statistics.
- Quantile estimates moved to StreamHistogram (`quantile`, `weightedQuantile`); `histQuantile` is gone.
  `summarize-map-data` prints the same values, except that integer-valued histograms now give the bin's integer
  instead of a value interpolated across it.

### Installing the `atlas` command

- `deps/build.jl` builds the command's environment in a new directory and swaps it in only on success: a failed
  build used to delete the environment first, leaving `atlas` broken and its plotting packages gone.
- The build ignores the checkout's own `Manifest.toml` (not in git) while it resolves. A stale one pinned
  StreamHistogram, which the checkout gets by URL, to an old commit, so the build failed or installed an old
  version. The manifest is put back unchanged.
- CI's install job builds again when the launcher is missing, and fails on a failed build.

### Map weights

`extract-map-data-histogram`, `summarize-map-data` and `extract-map-data` use each map's weight,
for weighted ensembles such as CycleWalk's importance-sampled atlases. Every unweighted result is unchanged: each
value is counted both once and with its map's weight.

- `extract-map-data-histogram`:
  - the CSV gains a last column, `weight_sum`: each bin's sum of map weights, next to `exact_count`;
  - the JSON gains, per histogram: `total_weight`, `effective_sample_size` (Kish's `(Σw)²/Σw²`),
    `underflow_weight` and `overflow_weight`, `weighted_mean`, `weighted_variance`, `weighted_std`,
    `weighted_skewness`, `weighted_excess_kurtosis`, `weighted_relerr_moments` and `ash_weight` (the weighted ASH
    density's expected weight per bin, next to `ash_count`).
- `summarize-map-data`: when the maps' weights vary, each field also gets the weighted mean, std and quartiles,
  with its effective sample size and the same warnings. Unweighted atlases (or equal weights) print what they
  did before.
- `extract-map-data`: every CSV gains a last column, `map_weight`, so existing
  readers see the field columns where they were.
- A map whose weight is negative or not finite stops these commands with an error naming the map.
- **Breaking: the JSON's `kurtosis` field is now `excess_kurtosis`**, the kurtosis minus 3 (0 for a normal), as
  StreamHistogram 0.2.1 and StatsBase compute it; it was the kurtosis itself, 3 for a normal. Renamed, not just
  changed, so a reader of the old field fails loudly instead of being 3 off. The weighted one is
  `weighted_excess_kurtosis`.
- **Breaking: StreamHistogram 0.2.1** (compat `"0.2.1"`), which renames its type `StreamHist` to `StreamingHistogram`;
  `mapDataHistograms` returns the renamed type. It has the excess kurtosis and fixes the ASH-derived
  counts (`ash_count`) when some values fall outside the histogram's range: they were scaled by every value, not only
  those in range.
- New `test/weightsTests.jl`: the weighted results are those of the weighted map values, the unweighted ones
  don't change, an integer weight `k` counts like the map repeated `k` times, and the CSV, JSON and summary
  output. `test/cliTests.jl` also runs `extract-map-data-histogram` with a `--bin-range` no value falls in.

### `atlas extract-assignments` on multiscale atlases

- **`atlas extract-assignments` supports multiscale atlases**, writing them at the finest scale: one column per
  finest unit, holding the district of the region that covers it in each map (the precinct where its county is
  split, the whole county where it is not). Node ids with several components are joined with `:`
  (e.g. `MECKLENBURG:052`).
  - New `--graph <graph.json>`: the columns are the dual graph's finest units (read with the atlas's
    `levels in graph` parameter, as `relabel` does), including precincts in counties no map splits.
  - Without a graph, the columns are the finest regions seen in the atlas (a county no map splits stays one
    column); the command says when it switches to this, and reads the atlas a second time to collect them.
  - Single-level atlases are written exactly as before, in one pass.
  - Errors name the map and node: a unit no key covers, or (with `--graph`) a node the graph does not have. No
    partial file is left behind.
  - On the NC example atlas (100 maps): 2,650 precinct columns with the precinct graph, 2,194 without, in about
    6 s.
- Multi-component node ids that are the same in every map were rejected before; they are now written like any
  others.

### Reading maps with AtlasIO's `eachMap`

- `extract-map-data`, `extract-map-data-histogram`, `extract-assignments` and `add` read and process the maps
  with AtlasIO 0.2.5's `eachMap(f, ...)` (compat `"0.2.5"`) instead of their own batches: the per-map work runs
  in its parallel tasks, each taking the next map as it finishes one, so a slow map no longer holds up a whole
  batch. `relabel` keeps its own batches (its relabeling is a serial chain).
- An error is now raised at the first map in file order that fails (it used to be the first task that failed),
  and each map line is checked against the format version in the header, as AtlasIO's readers do.
- An unexpected error inside a writer is logged by AtlasIO, naming the map, with the backtrace from inside the
  writer, before it is raised. Errors meant for the user (a field `add` would overwrite, a map that doesn't fit
  `extract-assignments`' columns) are raised without that log.
- Progress bars update per map.
- **`computeWriters(ws, path)`** (or an open `Atlas`; keywords `cores`, `skip`, `max`): the writers on every map
  of an atlas file, streamed, giving `(name, weight, values)` per map in file order.
- `readBatch` is gone; `parallelDo!` remains for `relabel` and `computeWriters` on maps in memory.

### Format version, parallel errors, tests

- `atlas info` (and the `about.md` written by `extract-map-data`) shows the atlas's **format version** (`"1"` or
  `"2"`); `atlasInfo` returns it under `"header"` → `"format version"`.
- An error inside a parallel batch (e.g. `extract-assignments` on a multiscale atlas) is now reported as the
  error itself, not wrapped in Julia's `TaskFailedException` with a stack trace.
- New `test/versionsTests.jl`: every subcommand gives the same output on a v1 atlas and on its v2 conversion
  (`relabel` and `add` keep the input's version, with the same maps); and atlases with Float64 weights keep them
  through `relabel`, `add` and `convert`.

- **Fix:** `atlas extract-map-data-histogram --moment-powers` with a highest power below 4 (e.g. `1,2`) failed
  with "moment order 3 not tracked": the summary always computed skewness and kurtosis. Each statistic is now
  reported only when its moments are tracked (variance and std need 2, skewness 3, kurtosis 4) and is `null`
  otherwise.
- New `test/cliTests.jl`: every subcommand run through `command_main`, the installed command's entry point, so
  option parsing and flag handling are tested (they were covered only for `convert`). It also tests
  `relabel --weight-population` end to end with its two error messages, and `add` refusing to overwrite a field
  without `--overwrite`.

## [0.3.1]

- **JSON3 is no longer a dependency** (it is deprecated in the General registry). AtlasUtilities now reads and
  writes all JSON with JSON.jl, like AtlasIO, CycleWalk and MetropolizedForestRecom: dual graphs (`relabel`,
  `render`), `list-nodes` output and the histogram summaries of `extract-map-data-histogram`.
- No change in results. Graph attributes used as node keys keep their spelling: a whole-number float such as
  `5.0` still matches the key `"5"`, as when JSON3 read it as an integer. `list-nodes` output is byte-identical.
  Histogram JSON holds the same values; its keys are now written in sorted order instead of hash order, so the
  same run always gives the same file.
- New helpers `readJSONFile` and `jsonKeyString` (src/json.jl), also used by the render extension.

## [0.3.0]

- **`atlas render` is now a package extension.** Its plotting packages -- CairoMakie (with Makie and Colors),
  Shapefile and LibGEOS, about 170 of the ~280 packages AtlasUtilities depended on -- are weak dependencies:
  not installed or loaded unless you render. Loading AtlasUtilities drops from about 5 s to about 1.5 s, and
  installing or updating precompiles far fewer packages.
- New `atlas install-render`: installs those packages into the `atlas` command's environment, once. Until then
  `atlas render` stops with a message saying so.
- Breaking for Julia users of the render internals: they live in the `AtlasUtilitiesRenderExt` extension
  (`Base.get_extension(AtlasUtilities, :AtlasUtilitiesRenderExt)`) after `using CairoMakie, Shapefile, LibGEOS`.
  The exported `run_render`, `render_map` and `districtColors` still work, loading the extension on first use.
- **No system image.** `deps/build.jl` no longer compiles one (it was about 1.2 GB and took several minutes).
  It now gives the `atlas` command its own environment, with the clone developed into it and precompiled; that is
  what lets `atlas install-render` add packages. Installing takes under a minute when packages are cached, and
  `atlas info` starts in about 3.5 s. The build removes an old system image. Rebuilding keeps the plotting
  packages if they were installed.
- The launcher no longer breaks when its Julia version is removed (e.g. by juliaup): it falls back to `julia`
  on the `PATH`. It also ignores the user's global environment (`JULIA_LOAD_PATH="@:@stdlib"`).

## [0.2.1]

- New `atlas convert <src> <dst> [--to 1|2]`: convert an atlas between Atlas format versions 1 and 2 (AtlasIO's
  `convertAtlas`). Only the header's `formatVersion` and each map's district assignment are rewritten; the
  banner, the atlas parameters and every map's name, weight and data are copied byte for byte.
- `atlas relabel` and `atlas add` keep their input's format version. They copy the input's header, so given a
  format v2 atlas they now also write its maps as v2; before, they would have written v1 maps under a v2
  header, a file no reader accepts.
- Requires AtlasIO 0.2.2 (reads and writes format v2).

## [0.2.0]

- Uses AtlasIO 0.2 (JSON.jl instead of JSON3): map lines are parsed with `parseMap`. `atlas add` no longer
  rewrites the atlas parameters line (fixed `provenanceHeaderBytes`).

## [0.1.9]

- `atlas info`: keep up with the header CycleWalk 0.2.2+ writes. `script_includes`
  -- the full source of every file the run script `include`s -- joins `script` and
  `toml_config` as a bulky entry that is noted but never printed (it was being
  dumped into the printed header and into `extract-map-data`'s `about.md`, tens of
  kilobytes of Julia), and `--extract-script` now writes each included source out
  alongside the script and config.
- `atlas info --extract-script` writes every extracted file into the current
  directory, under the basename of the name the header records. CycleWalk records
  the TOML config under the path the run was invoked with, so extraction was
  writing back over the live config file. An existing file of that name is now kept
  and its entry skipped; the new `--force` flag overwrites.

## [0.1.8]

- `atlas render` now accepts a point-position node-link JSON graph (e.g.
  `Data/hex_graph_10_by_10.json`) as a geometry source, alongside a shapefile: each
  node's Voronoi cell is built directly from the graph's own adjacency (half-plane
  clipping, no new dependency, no Delaunay/Voronoi re-triangulation), so it stays
  correct for whatever adjacency the graph actually encodes and reproduces true
  hexagons/squares for the hex/grid example graphs as a side effect. The shapefile
  attribute flag is renamed `--shapefile-key` -> `--key` (now applies to either
  source); `--county-column` similarly names either a shapefile column or a
  point-graph node attribute.
- Add `--county-lines`/`--no-precinct-lines` to `atlas render`: a shapefile's
  `--county-column` rows are dissolved into each county's true polygon via a new
  LibGEOS dependency and its outline drawn; a point-graph's exact shared border
  between differing-county neighbors is read straight off its own adjacency (no
  geometry library needed there). `--no-precinct-lines` turns off the per-row
  stroke drawn by default. New dependency: LibGEOS.
- `atlas render`: add `--strip-suffix` (strip a trailing regex, e.g. legislative-
  district `__SD<n>__HD<n>` tags, from node ids before matching them against the
  shapefile), `--county-column` (fall back a node id matching no precinct token
  at all to every precinct in that county, e.g. for graphs that collapse whole
  unsplit counties into one node), `--skip-missing` (render anyway when some
  node ids don't match, leaving those areas blank, instead of erroring), and
  `--show` (open the saved image in the OS's default viewer after writing it).
- Figure-building is factored out of `atlas render` into `render_map`, which
  returns a backend-agnostic `Makie.Figure` without saving or displaying it;
  `run_render` is the thin `atlas render` driver that activates CairoMakie and
  saves. `render_map`, `run_render`, and `districtColors` are now exported for
  library use. New dependency: Makie.

## [0.1.7]

- Add `atlas render`: draw a map's districting as a filled-precinct choropleth
  using a shapefile for geometry, matched to the atlas's node ids via
  `--shapefile-key` (a single column, or a comma-separated list for
  multi-component node ids like NC's `(county, prec_id)`). New dependencies:
  Shapefile, CairoMakie, Colors.

## [0.1.6]

- `atlas info` now notes when an atlas has an embedded run script and/or TOML
  config, and `--extract-script` extracts both (whichever are present) instead
  of just the run script.
