# Extracting data

## `mapatlas extract-map-data`

Write the per-map data of an atlas to CSV — one file per data field:

```bash
mapatlas extract-map-data cycleWalk_ct_slice.jsonl.gz
```

This creates a directory named after the atlas (its path with the `.jsonl` /
`.jsonl.gz` / `.jsonl.bz2` extension removed — e.g. `cycleWalk_ct_slice/`) and
writes one CSV per field found in the map data, plus an `about.md`:

```
cycleWalk_ct_slice/
  about.md
  get_log_spanning_trees.csv.gz
  get_log_spanning_forests.csv.gz
  get_isoperimetric_scores.csv.gz
```

Each map is one row. The first column is the map name, then the field's value — a
scalar is a single column, a vector is one column per entry — and last the map's
weight, under a header row
(`name,get_isoperimetric_scores_1,get_isoperimetric_scores_2,…,map_weight`). For an
atlas of [log weights](#log-map-weights) the last column is `log_map_weight` and
holds the log weights as recorded.

`about.md` describes the extraction: the source atlas name, the extraction date, and
the atlas's header information — everything [`mapatlas info`](inspect.md#mapatlas-info) prints except
the bulky embedded generating script.

Output is gzip-compressed by default; `--no-compression` writes plain `.csv`. A
field whose output file already exists is **skipped**; pass `--force` to overwrite.
One stream is kept open per file for the whole pass, so each file is opened once.

`--add` additionally computes CycleWalk pushable writer functions (fields that may
not be in the atlas yet) and extracts them alongside the existing data, using the
same graph inputs as [`mapatlas add`](add.md#mapatlas-add):

```bash
mapatlas extract-map-data run.jsonl.gz --add get_log_spanning_trees --config param.toml
mapatlas extract-map-data examples/atlas_ordered.jsonl.gz \
  --add get_log_spanning_trees --graph Data/NC_pct21.json --pop-col pop2020cen
```

The graph's key columns are read from the atlas. If it does not record them, as the Connecticut example does not, name
them with `--node-col` (see [Key columns](add.md#Key-columns)):

```bash
mapatlas extract-map-data examples/cycleWalk_ct_slice.jsonl.gz \
  --add "get_partisan_seats" --vote-cols "G20PREDEM,G20PREREP" \
  --graph Data/CT_pct20.json --pop-col POP20 --node-col NAME
```

Without `--add`, no graph is needed — it simply streams the maps and dumps their
existing data.

## `mapatlas extract-map-data-histogram` and `mapatlas summarize-map-data`

```bash
mapatlas extract-map-data-histogram cycleWalk_ct_slice.jsonl.gz
mapatlas summarize-map-data cycleWalk_ct_slice.jsonl.gz
```

`extract-map-data-histogram` accumulates each map-data field into a
[StreamHistogram](https://github.com/jonmjonm/StreamHistogram.jl) (one per index
for a vector field, each map's vector sorted first unless `--no-sort`) and writes,
in the directory `extract-map-data` uses, a pair of files per field:

- `<field>-histogram.csv.gz`: `index,edge_lo,edge_hi,exact_count,weight_sum`, the
  exact bins: the number of maps in each bin and the sum of their weights;
- `<field>-histogram.json.gz`: per index, the summary statistics (`nobs`,
  `exact_min`/`exact_max`, `mean`, `std`, ...), the values outside the range
  (`underflow`, `overflow`), the ASH density's expected count per bin
  (`ash_count`), how well its moments match the exact ones (`relerr_moments`), and
  the bin edges.

`summarize-map-data` prints each field's mean, std and `[min, 25%, median, 75%,
max]` instead, with warnings when many values fall outside the histogram range or
a quartile disagrees with the density.

**Map weights.** Each value is counted both once and with its map's weight, so
weighted ensembles (e.g. importance-sampled CycleWalk runs) get weighted results
without changing the unweighted ones. The JSON adds `total_weight`,
`effective_sample_size` (Kish's `(Σw)²/Σw²`: how many equally weighted maps the
sample is worth), `underflow_weight`/`overflow_weight`, `weighted_mean`,
`weighted_std`, ..., `weighted_relerr_moments` and `ash_weight`. When the weights
vary, `summarize-map-data` adds the weighted mean, std and quartiles with the
effective sample size. A negative or non-finite weight is an error naming the map.

### Log map weights

An importance-sampled run records each map's *log* weight: CycleWalk's annealed
importance sampling and annealed SMC do, and mark their atlases with the atlas
parameter `"map weights": "logarithmic"` (shown by `mapatlas info`). Each weight is
then the natural log of an importance weight, so a negative log weight is normal and
a log weight of 0 is a weight of 1. For such an atlas:

- `extract-map-data-histogram` and `summarize-map-data` weigh each map by
  `exp(logw − shift)`, the `shift` being the largest log weight, so no weight
  overflows; it is found in the same single pass. The weighted statistics and the
  effective sample size do not depend on the shift. `total_weight` and `weight_sum`
  are relative to it: each JSON gives it as `log_weight_shift`, and `total_weight ×
  exp(log_weight_shift)` is the true total.
- Both also give the **log total weight**, `log Σ exp(logw)`, and the **log mean
  weight**, that minus `log(number of maps)` (in `summarize-map-data`'s output and in
  `about.md`). For annealed importance sampling the log mean weight is the run's
  estimate of `log(Z_target/Z_base)`, the log ratio of the normalizing constants of
  the target and base measures, and is labelled so; read it with the effective
  sample size, as a small one makes it unreliable. Annealed SMC's map weights are
  the weights since its last resampling, so theirs estimates nothing; instead the
  run records its own estimate in the header as `"chain.logZ"`, and both give that,
  labelled `log(Z_target/Z_base)`.
- `extract-map-data-histogram` also writes a histogram of the log weights themselves,
  `log_map_weight-histogram.csv/json` (and `summarize-map-data` summarizes it as a
  field `log_map_weight`): each map counts once, and in the weighted results its own
  weight, so it shows how widely the weights spread and where the weight lies. A tail
  far to the right carrying most of the weight goes with a small effective sample
  size.
- `extract-map-data` writes the log weights unchanged, in a `log_map_weight` column.

An atlas without the parameter has ordinary weights. For a log-weighted atlas written
before the parameter existed, pass `--log-weights` to any of these three commands.

## `mapatlas extract-assignments`

```bash
mapatlas extract-assignments examples/demo_grid_3x3.jsonl.gz
```

Writes a single wide CSV named after the atlas (its path with the `.jsonl` /
`.jsonl.gz` / `.jsonl.bz2` extension removed, plus `-assignments` — e.g.
`demo_grid_3x3-assignments.csv.gz`): one row per map, first column `name` (the
map name), remaining columns one per node, sorted, holding that node's district
number in the map:

```
name,n0,n1,n2,n3,n4,n5,n6,n7,n8
map1,1,1,1,2,2,2,3,3,3
map2,3,3,3,1,1,1,2,2,2
```

**Multiscale atlases** (whose maps keep some counties whole and split others into
precincts) are written at the finest scale: one column per finest unit, holding
the district of the region that covers it in each map — the precinct itself where
its county is split, the whole county where it is not. A node id with several
components is written joined with `:` (e.g. `MECKLENBURG:052`), as `list-nodes`
does. Which units become columns:

- With `--graph <graph.json>`, the dual graph's finest units, read with the
  atlas's `levels in graph` parameter (as `mapatlas relabel` does), or for an atlas
  without one with the columns given by `--node-col county,prec_id`. This is the true
  finest scale: every precinct, including those in counties that no map splits.

  ```bash
  mapatlas extract-assignments examples/demo_multiscale.jsonl.gz --graph examples/demo_multiscale_graph.json
  ```

- Without a graph, the finest regions seen anywhere in the atlas: a county that no
  map splits stays a single column. The command says so when it switches to this
  (it reads the atlas a second time to collect every region).

A single-level atlas (every map has the same nodes) is written exactly as before
and read only once.

Output is gzip-compressed by default; `--no-compression` writes plain `.csv`.
The output file is **skipped** if it already exists; pass `--force` to
overwrite. A map that leaves a unit uncovered, or (with `--graph`) uses a node the
graph does not have, stops the command with an error naming the map and node, and
no partial output file is left behind.

