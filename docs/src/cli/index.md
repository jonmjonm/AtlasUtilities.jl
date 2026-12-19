# The `mapatlas` command

`mapatlas` has thirteen subcommands:

| Command | What it does |
|---------|--------------|
| `mapatlas info <atlas> [--extract-script] [--force]` | Print an atlas file's header — the metadata line, the atlas-parameter line, and the data field names found in its first map. The bulky embedded sources (`script`, `script_includes`, `toml_config`) are never printed; `--extract-script` writes each to its own file in the current directory instead. |
| `mapatlas convert <src> <dst> [--to 1\|2] [--quiet]` | Convert an atlas between Atlas format versions 1 and 2 (default `--to 2`), copying everything but the district assignment byte for byte. |
| `mapatlas clean <src> <dst> [--keep-script] [--keep-config] [--remove <keys>] [--keep <keys>] [--quiet]` | Copy an atlas without the personal information in its header (who ran it, the embedded sources, directories), for sharing; the maps are copied byte for byte. |
| `mapatlas list-map-data <atlas>` | List the names of the data fields (e.g. `log_spanning_trees`) contained in the atlas's first map, one per line. |
| `mapatlas list-nodes <atlas> [--map k]` | List the node ids in the atlas's k-th map (k=1 by default) as a JSON array of strings. |
| `mapatlas relabel <Atlas1> <Atlas2> [<graph.json>] [--node-col <columns>] [--first-map] [--quiet] [--weight-population <pop.json> --population-attr <attr>]` | Relabel district numbers across every map in atlas `Atlas1` so consecutive maps stay as consistent as possible, writing the result to `Atlas2`. |
| `mapatlas add <functions> <Atlas1> <Atlas2> [--config <param.toml>] [column flags] [--overwrite] [--quiet]` / `mapatlas add --list-writers` | Evaluate one or more CycleWalk "pushable writer" functions (e.g. `get_log_spanning_trees`) on every map in `Atlas1` and add the results to the map data, writing to `Atlas2`; `--list-writers` prints the usable writer function names instead. |
| `mapatlas extract-map-data <Atlas1> [--add <functions>] [--no-compression] [--force] [column flags]` | Write each map-data field to its own CSV (one row per map) in a directory named after the atlas; `--add` also computes writer functions to extract. |
| `mapatlas extract-map-data-histogram <Atlas1> [--burn-in n] [--bin-range lo,hi \| --bins edges] [--integer true\|false\|auto] [--add <functions>] [...]` | Accumulate each map-data field into a histogram (one per index for a vector field) and write its bins as CSV and its statistics, density-based counts and moment checks as JSON. |
| `mapatlas summarize-map-data <Atlas1> [--max-maps n]` | Print each map-data field's mean, std and quartiles, and their weighted versions when the map weights vary. |
| `mapatlas extract-assignments <Atlas1> [--graph <graph.json> [--node-col <columns>]] [--no-compression] [--force] [--quiet]` | Write a single wide CSV (`name`, then one column per node) with each map's per-node district number; multiscale atlases are written per finest unit (the graph's with `--graph`). |
| `mapatlas view <atlas> --geo <file> [--key <columns>] [--serve]` | show the maps one at a time in a web page, stepped with the keyboard: written to a file, or served while the atlas is read |
| `mapatlas movie <atlas> --geo <file> [--key <columns>] [-o <out.mp4>]` | make a movie of the maps, one map per frame |

Run `mapatlas --help` or `mapatlas <subcommand> --help` for full option details.

Everything the commands do is also available from Julia code; see the
[library reference](../library.md).

## Installation

The build step (`AtlasCLI/deps/build.jl`) puts a `mapatlas` launcher in `~/.julia/bin/`
and gives the command its own Julia environment
(`~/.julia/scratchspaces/633115ed-…/env`), with both packages developed into it and
precompiled, plus shell completions (zsh or bash) in `~/.julia/completions`.

**From the Julia General registry** (the released version). `@mapatlas` is a named
environment that holds the package, kept out of your default one; Julia runs the build
step on install:

```bash
julia --project=@mapatlas -e 'using Pkg; Pkg.Registry.update(); Pkg.add("AtlasCLI")'
```

To update later:

```bash
julia --project=@mapatlas -e 'using Pkg; Pkg.update(); Pkg.build("AtlasCLI")'
```

**Straight from GitHub**, for changes not yet released, add **both** packages in one call:
AtlasCLI finds the library next to it in the repository, which an installed copy of
AtlasCLI alone cannot do. Use this in place of the registry install, with the same
update command:

```bash
julia --project=@mapatlas -e 'import Pkg; url = "https://github.com/jonmjonm/AtlasUtilities.jl"
    Pkg.add([Pkg.PackageSpec(url = url), Pkg.PackageSpec(url = url, subdir = "AtlasCLI")])'
```

**From a clone** (also for working on the packages):

```bash
git clone https://github.com/jonmjonm/AtlasUtilities.jl
cd AtlasUtilities.jl
julia --project=AtlasCLI -e 'using Pkg; Pkg.instantiate()'
julia --project=AtlasCLI AtlasCLI/deps/build.jl
```

After `git pull`, rerun the last line.

Then add `~/.julia/bin` to your `PATH` (one time):

```bash
echo 'export PATH="$HOME/.julia/bin:$PATH"' >> ~/.zshrc && source ~/.zshrc
```

Now the command is available:

```bash
mapatlas info some_atlas.jsonl.gz
```

> No system image is built. The launcher uses the Julia that ran the build, or `julia`
> on your `PATH` if that version has since been removed.

**Coming from the `atlas` command** (AtlasUtilities 0.3.2 and earlier): the command is
now `mapatlas`, and `atlas render` and `atlas install-render` are gone for now. Installing
`mapatlas` leaves an old `atlas` in place; remove it with
`rm ~/.julia/bin/atlas ~/.julia/completions/_atlas`.

## Common options

> **`--quiet`** — the map-processing subcommands (`relabel`, `add`,
> `extract-map-data`) show a live progress bar by default; pass `--quiet` to turn
> it off (e.g. for logs or non-interactive runs). `info` prints only a header, so
> it has no progress bar and no `--quiet` flag.

> **A failed run leaves no partial output.** `relabel`, `add`, `extract-map-data`,
> `extract-map-data-histogram` and `extract-assignments` write each file under a
> temporary name and move it into place only when it is complete, so an existing
> output is never replaced by a truncated one. A damaged map in the input is reported
> with its file, line and map number (`cut.jsonl, line 23 (map 20): not a valid Atlas
> map line ...`); look at it with `gzip -dc atlas.jsonl.gz | sed -n 23p`. To debug,
> `--keep-partial` (on `relabel`, `add`, `extract-map-data` and `extract-assignments`)
> keeps what a failed run wrote, as `out.incomplete.jsonl.gz` (or `<field>.incomplete.csv.gz`).

## Threading

`relabel`, `add`, and `extract-map-data` process maps in parallel across the
threads Julia was started with (each map is independent; results are written in
input order). For `add` and `extract-map-data --add` the win is large — the
per-map partition reconstruction and writer-function evaluation dominate — while
for `relabel` and plain extraction it speeds up map parsing.

`view` is the exception: the installed command gives it 4 threads by default.

The installed command starts Julia itself, so control the
thread count with the `JULIA_NUM_THREADS` environment variable, e.g.:

```bash
JULIA_NUM_THREADS=8 mapatlas add get_log_spanning_trees Atlas1.jsonl.gz Atlas2.jsonl.gz --config param.toml
JULIA_NUM_THREADS=8 mapatlas relabel input.jsonl.gz relabeled.jsonl.gz
JULIA_NUM_THREADS=8 mapatlas extract-map-data run.jsonl.gz --add get_log_spanning_trees --config param.toml
```

Threaded and serial runs agree to machine precision. They are not bitwise
identical, because CycleWalk reconstructs each map's partition from a fresh random
spanning tree, so a few floating-point sums (e.g. in `get_isoperimetric_scores`)
land in a different order — an inherent ~1e-15 difference that also appears
between two serial runs, not an artifact of threading.

## Running from source without installing

You can also drive the commands directly through the package without installing
the launcher:

```bash
julia --project=AtlasCLI --threads=8 -e 'using AtlasCLI; AtlasCLI.command_main()' -- \
    relabel input.jsonl.gz relabeled.jsonl.gz --quiet
```

