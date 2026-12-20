# Adding map data

## `mapatlas add`

Add one or more CycleWalk **pushable writer functions** to every map in an atlas.
These are the same functions you would hand to `push_writer!` during a CycleWalk
run — for example `get_log_spanning_trees`, `get_log_spanning_forests`, or
`get_isoperimetric_scores`. Each is evaluated on every map and its result is
stored in the map's data under the function's name, exactly as CycleWalk does
when it writes out the data:

```bash
mapatlas add get_log_spanning_trees Atlas1.jsonl.gz Atlas2.jsonl.gz --config param.toml
```

Not sure which writer names are available? `--list-writers` prints every usable
CycleWalk writer function (and exits — `functions`/`Atlas1`/`Atlas2` aren't required with
this flag). "Usable" is checked, not assumed: each candidate is smoke-tested against
a real reconstructed partition, so a writer that merely has a matching method
signature but errors when actually called (e.g. an internal bug referencing an
undefined name) is left off the list:

```bash
mapatlas add --list-writers
```

Pass a single name, a comma-separated list, or a bracketed list to add several in
one pass:

```bash
mapatlas add "get_log_spanning_trees,get_isoperimetric_scores" Atlas1.jsonl.gz Atlas2.jsonl.gz --config param.toml
```

Because a CycleWalk atlas stores only districtings (not the graph), the **dual
graph the atlas was sampled on must be supplied** so each map's partition can be
rebuilt. Give it either as a CycleWalk TOML config (its `[plans]` table provides
the graph path and column names) or with explicit column flags — or a mix, where
a flag overrides / fills in the TOML. From a clone, with the North Carolina example:

```bash
mapatlas add get_log_spanning_trees examples/atlas_ordered.jsonl.gz out.jsonl.gz \
  --graph Data/NC_pct21.json --pop-col pop2020cen
```

The columns that name the graph's nodes are read from this atlas. The Connecticut example does not record them, so
they are given with `--node-col` (see [Key columns](#Key-columns)). This example uses a writer that needs
geometry columns, and passes `--overwrite` because the atlas already has the field:

```bash
mapatlas add get_isoperimetric_scores examples/cycleWalk_ct_slice.jsonl.gz out.jsonl.gz \
  --graph Data/CT_pct20.json --pop-col POP20 --node-col NAME \
  --area-col area --border-col border_length --edge-perimeter-col length --overwrite
```

The graph columns are: `--pop-col` (population), `--node-col` (the node id column
that districting keys use, or several: see [Key columns](#Key-columns)),
`--area-col`, `--border-col` (node border length),
`--edge-perimeter-col` (shared-edge perimeter), and `--node-data` (a
comma-separated list of extra node attributes to keep). From a `--config`, these
come from the `[plans]` keys `pop_col`, `geo_units`, `area_col`,
`node_border_col`, `edge_perimeter_col`, and `node_data`, with the graph path
built from `map_directory` + `map_file`.

A flag overrides / fills in the same key from `--config`, so you can start from a
run's TOML and swap in just the piece that's different — e.g. reuse `param.toml`'s
graph and columns but point at a different population column:

```bash
mapatlas add get_isoperimetric_scores Atlas1.jsonl.gz Atlas2.jsonl.gz \
  --config param.toml --pop-col TOTPOP
```

A CycleWalk run that gave its config file to the atlas writer stores it in the atlas (`mapatlas info` says so), and
`--extract-script` writes it back out, with the run's script, into the current directory. The config then supplies the
graph columns, and `--graph` replaces the graph's path, which is the one on the computer of the run:

```bash
mapatlas info run.jsonl.gz --extract-script      # prints the names of the files it writes, here param.toml
mapatlas add get_isoperimetric_scores run.jsonl.gz out.jsonl.gz --config param.toml --graph Data/CT_pct20.json
```

`--node-data` keeps extra node attributes on the reconstructed graph so writers
that read them (or downstream analysis of the extracted CSVs) can see them —
for example, carrying the county each node belongs to:

```bash
mapatlas add get_isoperimetric_scores examples/cycleWalk_ct_slice.jsonl.gz out.jsonl.gz \
  --graph Data/CT_pct20.json --pop-col POP20 --node-col NAME \
  --area-col area --border-col border_length --edge-perimeter-col length \
  --node-data COUNTY --overwrite
```

By default it is an error for a requested field to already exist on a map; pass
`--overwrite` to recompute it instead, e.g. after fixing a bug in a writer:

```bash
mapatlas add get_isoperimetric_scores examples/cycleWalk_ct_slice.jsonl.gz out.jsonl.gz \
  --graph Data/CT_pct20.json --pop-col POP20 --node-col NAME \
  --area-col area --border-col border_length --edge-perimeter-col length --overwrite
```

The output atlas's header records an
`"added map data"` provenance entry (visible in `mapatlas info`) listing the added
fields, the graph used, and the date; adding fields does not change the map data
type (`Dict{String,Any}`), so the atlas stays readable by any existing reader.

### Key columns

The key columns are the columns of the graph that the atlas's districting keys use: one, such as `NAME`, or a county
and a precinct column. Many atlases record them, and `mapatlas info` shows them as `levels in graph`:

```
  levels in graph      : ["county", "prec_id"]
```

If the line is there, leave out `--node-col` (and a config's `geo_units`): the columns are read from the atlas. Older
CycleWalk atlases, like the Connecticut example, do not record them. For those give every key column, coarsest first,
separated by commas: `--node-col NAME`, or `--node-col county,prec_id`. In a `--config` they are the `geo_units`.

If you give columns that differ from the recorded ones, yours are used, with a warning: the graph may have another
name for the same ids. The columns together must name each node of the graph once. Precinct names often repeat from
county to county, so `--node-col prec_id` alone is an error that says so.

The same holds for the graphs given to `mapatlas relabel` and the `extract` commands, and for the geometry given to
[`mapatlas view` and `mapatlas movie`](view.md), where the flag is `--key` (and there is no warning).

### Multiscale atlases

In a multiscale atlas a districting key is a whole county, `("GASTON",)`, or a precinct within one,
`("GASTON", "04")`. The atlas usually records both [key columns](#Key-columns), so there is nothing to add to the command:

```bash
mapatlas add get_partisan_seats Atlas1.jsonl.gz Atlas2.jsonl.gz \
  --graph NC_pct21.json --pop-col pop2020cen --vote-cols "G20_PR_D,G20_PR_R"
```

Otherwise give both: `--node-col county,prec_id`.

The counts of spanning trees, and of the edges linking the districts, come in two kinds:

| Writers | What they count |
| --- | --- |
| `get_log_spanning_trees`, `get_log_spanning_forests` | With two key columns, only the trees of each district that stay connected within each county (or the district's piece of it), as MetropolizedForestRecom counts them for a multiscale run. With one key column, all its trees. |
| `get_log_spanning_trees_flat`, `get_log_spanning_forests_flat` | All spanning trees on the precincts, as CycleWalk counts them, whatever the key columns. |
| `get_log_linking_edges` | With two key columns, as MetropolizedForestRecom: for each two adjacent districts, the precinct adjacencies between them inside a county they share or, if there are none, those from county to county. Pairs that share more than one county are left out. With one key column, the same as `_flat`. |
| `get_log_linking_edges_flat` | For each two adjacent districts, all the precinct adjacencies between them, as CycleWalk counts them. |

If a district's piece of a county is not connected, it has no trees of the first kind. The log of zero cannot be
written to an atlas, so `mapatlas add` stops with an error that names the map; use the `_flat` writer there. With
three or more key columns, only the `_flat` writers are available.

The other writers see only the graph of the precincts.

### Partisan writers (vote margins / seats)

The writers `get_partisan_margins` (each district's first-party two-party vote
share, `100·votes1/(votes1+votes2)`) and `get_partisan_seats` (count of districts
the first party wins) are parameterized by a pair of vote columns, supplied with
`--vote-cols` (columns your graph JSON must carry). Give one or more `votes1,votes2`
pairs separated by `;`:

```bash
mapatlas add get_partisan_margins examples/cycleWalk_ct_slice.jsonl.gz out.jsonl.gz \
  --graph Data/CT_pct20.json --pop-col POP20 --node-col NAME \
  --vote-cols "G20PREDEM,G20PREREP"
```

Each pair adds its own field `get_partisan_margins_<votes1>_<votes2>` (one per
election); the vote columns are kept on the graph automatically. The
same `--add get_partisan_margins --vote-cols …` works for `mapatlas extract-map-data`,
writing one CSV per expanded field.

