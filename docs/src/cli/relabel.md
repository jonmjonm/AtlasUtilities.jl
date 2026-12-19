# Relabeling

## `mapatlas relabel`

```bash
mapatlas relabel examples/demo_grid_4x4.jsonl.gz relabeled.jsonl.gz
```

The `demo_grid_4x4` demo holds the same partition in every map but with the
district labels permuted; `mapatlas relabel` canonicalizes them so map-to-map labels stay
consistent.

- `--first-map` — align every map to map 1 (the anchor) instead of to its
  predecessor.
- `--quiet` — suppress the progress bar.
- A third positional argument is an optional dual-graph hierarchy
  (NetworkX node-link JSON), **required** for multiscale/hierarchical atlases
  whose per-map node sets vary. The `demo_multiscale` example ships with its
  graph:

  ```bash
  mapatlas relabel examples/demo_multiscale.jsonl.gz out.jsonl.gz \
      examples/demo_multiscale_graph.json
  ```

  The real NC multiscale atlases use the precinct graph as their dual graph:

  ```bash
  mapatlas relabel examples/atlas_ordered.jsonl.gz out.jsonl.gz Data/NC_pct21.json
  ```

- `--weight-population <pop.json>` / `--population-attr <attr>` — weight the
  alignment by population instead of raw node counts. `<pop.json>` is a
  node-link JSON (often the same file as the dual graph) whose nodes carry a
  population attribute named by `--population-attr` (e.g. `pop2020cen`); both
  flags are required together:

  ```bash
  mapatlas relabel examples/atlas_ordered.jsonl.gz out.jsonl.gz Data/NC_pct21.json \
      --weight-population Data/NC_pct21.json --population-attr pop2020cen
  ```

- `--node-col <columns>` — the column or columns of both JSON files that the atlas's
  node names use, comma separated, coarsest first (`county,prec_id`). It is needed
  only if the atlas does not record them as its `levels in graph` (see
  `mapatlas info`), as older CycleWalk atlases do not.

  See [the relabeling specification](../relabel.md) for the full specification.

