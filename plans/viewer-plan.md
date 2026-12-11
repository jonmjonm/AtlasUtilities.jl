# Atlas map viewer plan

As of 2026-12-08. A1 and A2 are implemented; the points where they differ from the first version of this plan are
folded in below.

`mapatlas view` shows the maps of an atlas in a web browser, one at a time, stepped with the keyboard. It needs no
plotting package and no Makie. Julia does the geometry and data work; a small page of HTML and JavaScript does the
drawing and the keys. There are two ways to deliver the data to that page, built in this order:

- **A1, a static file (first).** Julia reads the atlas, writes one self-contained `view.html` and exits. Opening
  the file needs no running Julia.
- **A2, a live backend (soon after).** Julia serves the same page on `localhost` and sends maps as the browser
  asks for them, while it is still reading the atlas. The first map shows in a second or two and atlas size has
  no practical limit.

A1 is designed so A2 adds a data source and a server, not a second viewer: the page, the geometry, the map
encoding and the label alignment are shared.

## Decisions

| Decision | Choice | Why |
| --- | --- | --- |
| Drawing | The browser (HTML Canvas), not Makie or Plots | Makie is ~250 packages and 5+ s to load; Plots has no keyboard events; a browser is everywhere |
| Delivery | A1 static file first, A2 live server next, one page for both | A1 covers most atlases with nothing kept running; A2 is for the 100,000-map ensembles |
| Geometry sources | Shapefiles **and** point-position node-link graphs | Real maps from shapefiles; synthetic grids and hex lattices from graphs |
| Terminal viewer | Not built | Decided 2026-12-08 |
| Label alignment | On by default, using the Hungarian matching already in `relabel.jl` | Raw labels change on ~94% of precincts between consecutive NC maps, so colours flicker without it |
| Where the code lives | Core AtlasUtilities (geometry, encoding, page, server) + a Shapefile extension | Keeps `using AtlasUtilities` light; only the shapefile reader needs a new package |
| Server (A2) | A small HTTP/1.1 server on the standard-library `Sockets` (tokens from `Random`), bound to `127.0.0.1` | No new dependency; only a few fixed GET routes are needed (see A2) |
| County lines | Computed in pure Julia from shared borders, no LibGEOS | Precincts of one shapefile share their border vertices; graphs give county borders from their own cells |

## Atlas sizes it must handle

Measured 2026-12-08 on the NC examples (atlasExamples page and the `redistricting2020results` repo):

| Atlas | Maps | Nodes | Districts | Notes |
| --- | --- | --- | --- | --- |
| NC Congressional, Cycle Walk 2025, one run | 10,001 | 2,650 | 14 | 135 MB `.jsonl.gz`, 665 MB of JSON; fixed resolution |
| NC Congressional, Forest ReCom 2021 (`atlas_measureID12`) | ~80,000 | 2,650 | 14 | 118 MB `.jsonl.gz`; **multiscale**: 700–820 keys per map, a mix of whole counties and precincts |
| NC House / Senate ensembles | 100,000 | 2,650 | 120 / 50 | from the marginal CSVs; the atlases themselves are not in the repo |

Consequences:

- One map is one byte per precinct (two if a plan ever has more than 255 districts): 2.65 KB raw, about 0.5 KB
  compressed. 10,000 maps embed in a file of about 7 MB; 100,000 maps would be 40–50 MB compressed and over
  250 MB unpacked in the browser.
- Saved maps are far apart in the chain: even after alignment ~37% of precincts change district between
  consecutive maps. Storing differences between maps saves nothing, so each map is stored whole.
- Multiscale atlases must be supported from the start: a key such as `["ALAMANCE"]` stands for every precinct of
  Alamance county.

## How it fits together

```text
atlas (.jsonl / .jsonl.gz)          geometry (shapefile or node-link graph)
        |                                   |
        |                           ViewerGeometry  (core; shapefile reading in the extension)
        |                             node order, simplified outlines, county lines,
        |                             key -> rows lookup (handles coarse keys)
        v                                   |
  map encoder (core) <----------------------+
    resolve keys to rows -> label alignment (relabel.jl) -> one byte per row
        |
        +--> A1: writeAtlasViewer   -> view.html  (page + geometry + every map embedded)
        +--> A2: serveAtlasViewer   -> localhost   (same page; maps over HTTP)
                                         |
                                  browser page (viewer.js)
                                    getMap(i), drawing, keys, info panel, timeline
```

### Geometry (core, plain types)

`ViewerGeometry` holds, in a fixed row order:

- `keys`: each row's key columns (for example `county`, `prec_id`), joined the way `nodeIdString` joins them;
- `outlines`: simplified polygons as plain `Float32` coordinate vectors, in screen-ready units;
- `countyLines`: line segments, empty when there is no county column;
- a lookup from an atlas node key to rows: an exact key gives one row, a coarse key (fewer parts than the key
  columns) gives every row whose leading parts match. This handles multiscale atlases with no dual graph,
  provided the key columns follow the atlas's levels (for NC: `county,prec_id`, matching the header's
  `levels in graph`).

Sources:

- **Point-position node-link graph** (core). Each node's Voronoi cell is built from the graph's own adjacency,
  as in `pointgraph.jl` on the `atlas-view` branch (half-plane clipping), rewritten without Makie or GeometryBasics
  types. The shapes follow the node positions: `Data/hex_graph_10_by_10.json` stores plain grid positions, so it
  draws as squares although its adjacency is hexagonal; true hex positions give hexagons. County lines are the cell edges between neighbours
  of different counties. The NC graph in `Data/` has no node positions, so for NC this source does not apply;
  it is for synthetic graphs (`x_location`/`y_location`).
- **Shapefile** (`AtlasUtilitiesShapefileExt`, on `Shapefile`). Reading the polygons and attribute columns into
  `ViewerGeometry`; zipped shapefiles accepted as today's `Data/*.zip` are. Ideas reused from `render.jl` on
  `pre-refactor`: path resolution, `matchMapToRows`, `reportMatchQuality`.

Simplification must keep neighbouring precincts sharing their border, or gaps and slivers appear. So outlines are
split into **arcs** at the vertices where three or more precincts meet (as TopoJSON does), each arc is simplified
once with Douglas–Peucker to about half a pixel at the default size, and the polygons are rebuilt from the
simplified arcs. Measured on NC: ~2.0 M vertices down to ~38 k, visually identical. The same arcs give county
lines: an arc whose two sides lie in different counties is a county border, and an arc with one side is the
state outline.

### Atlas format versions

Both v1 (`districting`: a list of `{"[\"county\", \"prec\"]": d}` entries) and v2 (`formatVersion` `"2"`;
`assignment`: a nested tree such as `{"MECKLENBURG":{"052":13},"WAKE":3}`) are supported, plain, `.gz` or `.bz2`.
The viewer never parses either form itself: AtlasIO reads both into the same `Map`, whose `districting` is a
`Dict{Tuple{Vararg{String}},Int}` of key tuples, and everything below works on those tuples. So version
differences stop at AtlasIO, as in the rest of the library.

One difference matters: v1 can hold a key that is a prefix of another in the same map (`("MECKLENBURG",)` and
`("MECKLENBURG","052")`); v2 cannot. If a v1 map has one, the finer key wins for its rows, the rest of the
region takes the coarse key's district, and the case is counted and reported once (none of the 79,997 NC maps has
one). Tests run every viewer case on a v1 atlas and its v2 conversion (`convertAtlas`) and require identical
encoded bytes.

### Map encoding (core)

For each map: resolve its districting to rows (coarse keys expand), apply the alignment permutation, and write
one byte per row in the geometry's row order. Rows the atlas does not cover are 0 and drawn grey; missing and
unmatched keys are counted and reported once, as `reportMatchQuality` did.

The same encoder feeds A1 (all maps into the file) and A2 (maps into memory and onto the wire), so both
show identical colours.

Per-map metadata kept alongside: `name`, `weight`, and the map's `data` fields. Scalar fields feed the info panel
and the timeline sparkline; per-district vector fields (for example `get_isoperimetric_scores`) are permuted with
the labels so they stay attached to the right district.

### Label alignment (existing code)

The viewer counts the overlap of districts over the encoded rows, which handles joined and whole-county keys and
uncovered rows alike, and matches them with `permutationFromConfusion` (Hungarian) from `relabel.jl`. A test
requires the same district numbers as `relabelAtlas`. By default the count is of precincts; population weighting is
optional. Modes:

- `align = :previous` (default): each **shown** map is matched to the previously shown one, so with `every = 10`
  map 21 is matched to map 11.
- `align = :first`: every map is matched to the first shown map (the `first_map` option of `relabelAtlas`).
- `align = :none`: labels as stored, for atlases already written by `relabelAtlas`.

Population weighting (`population_file`/`population_attr`) is passed through as `relabelAtlas` does.

For A2, `:previous` makes map *i* depend on every map before it. The server therefore computes each map's
permutation during its single reading pass and stores the already-aligned bytes, so random access stays cheap
(see A2).

### Colours

- Up to 20 districts: a fixed categorical palette, so district 3 is always the same colour.
- More (the House's 120): evenly spaced hues by golden-angle stepping, with lightness alternated so that
  neighbouring district numbers differ. Colouring the district adjacency graph would use fewer colours, but it
  changes from map to map and would bring the flicker back.
- Unmatched rows: grey. Precinct borders: thin, toggled. County lines: thicker, toggled.

## The page

A single `viewer.html` with inline `viewer.css` and `viewer.js`, kept in `src/viewer/` and read into the package at
precompile time (`include_dependency`), so writing a viewer needs no file lookups at run time. The JavaScript
should stay small (aim: under ~500 lines, no frameworks, no CDN).

- **Drawing.** Canvas 2D: one `Path2D` per precinct built once from the geometry; stepping only refills with new
  colours (2,650 fills, a few milliseconds). Mouse wheel zooms, drag pans, `0` resets the view.
- **Data access through one object.** `source.getMap(i)` returns a promise of the map's bytes and metadata, and
  `source.series(field)` (with `source.fields()`) a field over all maps, for the timeline. In A1 it
  decodes from the embedded data; in A2 it fetches from the server and keeps a cache. Nothing else in the page
  knows which mode it is in.
- **Embedded data (A1).** Geometry as JSON. Maps as one gzip-compressed byte block, base64-encoded in a
  `<script type="application/octet-stream">` element, unpacked once with the browser's built-in
  `DecompressionStream("gzip")`. Metadata as one JSON object per line, compressed the same way.
- **Header line.** Map *i* of *n*, the map name and weight.
- **Info panel** (`i`). The map's scalar data fields; per-district fields shown in a small table, one row per
  district coloured like the map. Hovering a precinct names it and its district.
- **Timeline** at the bottom: a scrubber over all maps; optionally a sparkline of one chosen scalar field (picked
  from a menu in the panel), so you can see where unusual maps are and jump there. In A2 it also shows how far
  reading has got.

### Keys

| Key | Action |
| --- | --- |
| → `l` space | next map |
| ← `h` | previous map |
| Home `g` | first map |
| End `G` | last map (in A2: the last map read so far) |
| PgDn / PgUp | forward / back 10 maps; with Shift, 1% of the atlas |
| digits then Enter | go to a map by its number in the atlas |
| `p` | play / pause |
| `+` / `-` | play faster / slower |
| `b` | precinct borders on / off |
| `c` | county lines on / off |
| `i` | info panel on / off |
| `0` | reset zoom and pan (when no number is being typed) |
| `s` | save the current view as a PNG |
| `?` | help overlay |

The page's URL fragment holds the current map (`view.html#map=512`), so a map can be bookmarked or sent.

## A1: the static file

```julia
using AtlasUtilities
writeAtlasViewer("atlas.jsonl.gz", "Data/northCarolinaPrecinct2021.zip", "view.html";
                 key = "county,prec_id", every = 1, range = nothing, max_maps = 20_000,
                 align = :previous, county_column = "county", title = nothing,
                 population_file = nothing, population_attr = nothing,
                 cores = Threads.nthreads(), progress = false, keep_partial = false,
                 key_join = "_", starting = nothing)                                    # -> ViewerSummary
```

```text
mapatlas view atlas.jsonl.gz --geo Data/northCarolinaPrecinct2021.zip --key county,prec_id -o view.html
mapatlas view atlas.jsonl.gz --geo Data/grid_graph_10_by_10.json --key node_name --open
```

- `geo` ending in `.json` is a point-position graph; otherwise a shapefile (`.shp` or `.zip`), which needs the
  Shapefile extension. The error says to `using Shapefile` when it is missing, through the same error-hint
  mechanism as the CycleWalk hint.
- `every`/`range` pick the maps; `max_maps` caps the file (default 20,000; 0 for no limit). Over the cap, the step
  between maps is raised and the summary says so, whether or not `every`/`range` were given.
- The estimated file size is printed before writing and the real size after.
- Output written under a temporary name and moved into place on success (`writeReplacing` in `output.jl`), with
  `keep_partial`, like every other writer in the library. The input is never overwritten (`guardInput`).
- Reading uses the existing threaded parse helpers (`threading.jl`), as `relabelAtlas` does; alignment with
  `:previous` is serial, as in `relabelAtlas`.
- `--open` opens the file in the default browser (`open` on macOS, `xdg-open` on Linux).

## A2: the live backend

```julia
serveAtlasViewer("atlas.jsonl.gz", "Data/northCarolinaPrecinct2021.zip";
                 key = "county,prec_id", port = 0, align = :previous, every = 1, range = nothing,
                 ready = nothing, block = true, ...)                              # until Ctrl-C
```

```text
mapatlas view atlas.jsonl.gz --geo nc.zip --key county,prec_id --serve [--port 8765] [--open]
```

**Startup.** Build the geometry, listen, read the first map, then call `ready(server)`: the command prints the
address there and opens the browser. Waiting for the first map means a wrong key is an error in the terminal.
The library never starts a browser itself.

**Reading in the background.** One task reads the atlas start to finish, encoding and aligning each map into
memory: one byte vector of fixed-size records, so map *i* is a slice, one line of JSON per map, and the numeric
fields as vectors for the timeline. Because each record is aligned during this single pass, `align = :previous`
stays correct with random access. About 3 kB per NC map: 100,000 maps take about 300 MB.

**No cache on disk** (decided 2026-12-08, replacing a memory-mapped cache directory that could be kept): the sizes
fit in memory, nothing is left behind by Ctrl-C or a killed job, and re-reading 10,000 maps takes about 13 s. Add
one if reopening large atlases becomes a nuisance.

**Threads.** The installed command gives `view` 4 threads unless `JULIA_NUM_THREADS` is set (10,001 NC maps: 33 s
on 1 thread, 13 s on 4, 11 s on 8). With 1 thread the reader yields after every map so requests are answered.

**Routes** (HTTP/1.1, `Connection: close`, GET only):

| Route | Returns |
| --- | --- |
| `/` | the page, holding the geometry, with `mode` `"live"` and no maps |
| `/status` | `{read, atlasMaps (null until known), done, error, fields}`, polled every second while reading |
| `/maps?from=i&count=n` | up to `n` (at most 1024) consecutive records as raw bytes |
| `/meta?from=i&count=n` | their metadata as a JSON array |
| `/series?field=name` | that field over the maps read so far (no `field`: the weights) |

The page fetches 64 maps at a time, ahead of where it is going, and keeps a few thousand. The timeline grows as
reading proceeds; End goes to the last map read, and a map number not read yet is shown when it arrives.

**Why plain HTTP and not WebSockets.** Every request is "give me maps *i* to *j*", which suits plain requests and
keeps the server small, on the standard library. Polling `/status` once a second covers the rest.

**Safety.** Bound to `127.0.0.1` only. The address carries a random token checked on every request, so other local
users and web pages cannot read the atlas. (`--open` passes the address to the system's opener, so it is visible
in the process list for that moment.)

**Remote atlases (DCC).** Run `mapatlas view --serve --port 8765` on a compute node and tunnel with
`ssh -L 8765:127.0.0.1:8765`; over ssh or Slurm the command prints that line. Not yet tried on DCC. The
alternative is unchanged: build an A1 file there and copy it home.

**What A1 must already do so A2 is only an addition:**

1. `getMap(i)` is the page's only access to map data, and it returns a promise even in A1.
2. The page reads a `mode` value and the total map count from one small JSON config block, which A1 embeds and
   A2 sends.
3. The Julia encoder is a function from one parsed map to `(bytes, metadata)`, with the alignment state passed in,
   so A1's loop and A2's background task both call it.
4. The geometry JSON is produced by one function used by both.

## Movies (added 2026-12-08)

`writeAtlasMovie` / `mapatlas movie` writes one frame per map through the installed ffmpeg (chosen over bundling
`FFMPEG_jll`). Which unit and border line each of 3 x 3 samples per pixel falls on is worked out once, so a frame is
a lookup of colors. The caption (map number, optionally one data field, or none) uses a built-in 5 x 7 font, so
capitals only. Decided against: a timeline plot in the movie, and a record key in the viewer.

## Where the code goes

```text
src/geometry.jl          ViewerGeometry, key -> rows lookup, arcs, Douglas–Peucker, county lines
src/pointgraph.jl        Voronoi cells from a node-link graph (from the atlas-view branch, plain types)
src/viewerdata.jl        map encoding, metadata, alignment driver (calls relabel.jl), colours
src/viewer.jl            writeAtlasViewer (A1)
src/serve.jl             serveAtlasViewer (A2, second branch)
src/viewer/viewer.html   the page; viewer.js and viewer.css beside it
ext/AtlasUtilitiesShapefileExt/   reading shapefiles into ViewerGeometry
AtlasCLI/src/            mapatlas view (A1 options; --serve on the second branch)
```

- **New dependencies.** Core: none. Extension trigger: `Shapefile` (a weak dependency). AtlasCLI: `Shapefile`, so
  the command reads shapefiles out of the box; measure what it adds to `mapatlas` start-up (`using Shapefile` and
  the extension) and load it only inside the `view` command if it is noticeable.
- **Exports.** `writeAtlasViewer`, `serveAtlasViewer`, `ViewerGeometry`, `loadViewerGeometry`.
- **Docs.** `library.md` section, README command entry, CHANGELOG entry. The refactor plan's "MakieExt: GUI
  viewer" line and the `mapatlas-gui` tool become unnecessary for viewing; update `plans/refactor-plan.md` to point
  here.
- **The `atlas-view` branch.** Its point-graph code is the starting point for `src/pointgraph.jl`; after that the
  branch can be deleted (a user decision).

## Tests

- **Geometry.** A 10×10 grid gives 100 unit squares and a hex lattice gives hexagons. Simplification keeps every
  shared border shared (no gaps), never drops a polygon below 3 points and keeps the vertex count within bounds on
  the NC shapefile. County lines on the grid match the `county` attribute.
- **Key lookup.** Exact and coarse keys; a multiscale map expands to every row once; unmatched keys counted.
- **Alignment.** Matches `relabelAtlas` output on the same atlas, for `:previous` and `:first`.
- **Encoding.** Encode, then decode in Julia, gives back each map's district for every row, on the small grid
  atlases of `test/`. Every encoding, A1 and A2 test runs on a v1 atlas and its v2 conversion, which must give
  identical bytes; one multiscale v1 case has a key that is a prefix of another.
- **A1 file.** The embedded data block decodes to the right number of maps; thinning and the cap behave as
  documented; nothing is left behind on failure; snapshot test entries in `AtlasCLI/test/snapshotTests.jl`
  fingerprint the data blocks (not the page text, so page edits do not churn snapshots).
- **A2 server.** Start on port 0, fetch every route with the standard-library `Downloads`, check the bytes against
  the A1 encoding of the same atlas, reject a request with a wrong token; and the command run as a process,
  stopped with Ctrl-C.
- **Page.** A manual check list (every key, zoom and pan, info panel, timeline, a 120-district atlas) run in Chrome
  before merging.

## Order of work

**First branch (A1):**

1. `ViewerGeometry` and the point-graph source; grid and hex tests.
2. Shapefile extension; arcs, simplification and county lines; tested on `Data/northCarolinaPrecinct2021.zip` and
   `Data/shapefile_CT.zip`.
3. Map encoder and alignment driver over `relabel.jl`, including multiscale atlases.
4. The page (`viewer.html`/`.js`/`.css`) with the A1 data source and the `getMap` interface.
5. `writeAtlasViewer` and `mapatlas view`; size estimate, thinning, `--open`.
6. Tests, snapshots, docs; check on the 10,001-map Cycle Walk run and the 80,000-map multiscale atlas (thinned).

**Second branch (A2):** background reader, `Sockets` server and routes, the page's A2 data source,
`--serve`/`--port`, server tests, and a check over an SSH tunnel from DCC (still to do).

## Implementation notes

- **Fixtures.** `Data/northCarolinaPrecinct2021.zip` (NC shapefile, 2,650 precincts, untracked and gitignored),
  `Data/shapefile_CT.zip`, `Data/grid_graph_10_by_10.json` and `Data/hex_graph_10_by_10.json` (point graphs with
  `x_location`/`y_location`), `Data/NC_pct21.json` (NC dual graph, no positions). Small atlases for tests are in
  `test/` and `AtlasCLI/test/`. Large real atlases are downloadable (URLs on the atlasExamples page): the 10,001-map
  Cycle Walk run is
  `https://sites.math.duke.edu/~jonm/Redistricting/Atlas/NC/Congressional/CycleWalk-2025/cycleWalk_v0p2_thread2_walkVSinternal_0.01.jsonl.gz`
  (135 MB); the 80,000-map multiscale one is
  `https://git.math.duke.edu/gitlab/gjh/ncanalysis2020/-/raw/e42679bcdff62a7854221bc3e9c9138766044ed0/ensembles/congressional/atlas_measureID12.jsonl.gz`
  (118 MB). Keep big downloads out of the repo.
- **Atlas node keys** are JSON-array strings such as `["DAVIDSON_18"]` (Cycle Walk, one key part) or
  `["ALAMANCE"]` / `["ALAMANCE","01"]` (multiscale, levels `county,prec_id`). The NC shapefile's DBF has
  columns `county` (`ALAMANCE`), `prec_id` (`01`), population and election columns, and no combined id column. So
  the Cycle Walk run's single part `DAVIDSON_18` is `county` and `prec_id` joined by `_`, while the multiscale
  atlas keeps them as separate parts. `--key county,prec_id` must therefore match both forms: try the parts
  as separate key parts and, for one-part keys, the columns joined by a separator (option `key_join`, default
  `"_"`; detect automatically from the first map and say which form matched). `nodeIdString` (public) is the
  existing join.
- **Existing code to reuse rather than rewrite.** `relabel.jl` (alignment, `Hierarchy`, `loadHierarchy`),
  `output.jl` (`writeReplacing`, `guardInput`, `keep_partial`), `threading.jl` (batched parallel parsing), the
  CycleWalk error-hint pattern in `src/AtlasUtilities.jl` for the "load Shapefile" hint. Old render ideas:
  `git show pre-refactor:src/render.jl`; point-graph code: `git show atlas-view:src/pointgraph.jl` and
  `atlas-view:src/view.jl` (its key handling).
- **Checks.** Both test suites at 1 and 4 threads (`julia --project=. -t N -e 'using Pkg; Pkg.test()'`, same with
  `--project=AtlasCLI`). New `mapatlas view` cases go into `AtlasCLI/test/snapshotTests.jl`
  (`UPDATE_SNAPSHOTS=1` rewrites; fingerprint data, not floats or page text). The light-library test caps core
  packages (≤35); a Shapefile weak dependency must not raise it.
- **Comonicon docstrings.** In `@cast` docstrings avoid apostrophes and bare `<...>`: they break the generated zsh
  completion.
- **Julia versions.** Supported from 1.11; test on 1.11 (`julia +1.11`) as well as the default release.
  `DecompressionStream` needs a current browser (Chrome 80+, Safari 16.4+, Firefox 113+).

## Open questions

Settled in A1: outlines are simplified for 1600 units across; the timeline's field starts as none; without `-o`
the page is `<atlas>.view.html`; AtlasCLI loads `Shapefile` at start-up (it adds 0.05 s).

- Whether `mapatlas view` without `-o` should serve rather than write (for now it writes; `--serve` asks).
- Start-up takes about 8 s before the first map, mostly compiling; a precompile workload would cut it.
- Whether the matching should be able to weigh by a population column of the geometry itself (NC has `pop2020cen`).
