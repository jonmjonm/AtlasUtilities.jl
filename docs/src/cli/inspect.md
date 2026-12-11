# Inspecting and converting atlases

## `mapatlas info`

```bash
mapatlas info examples/cycleWalk_ct_metadata.jsonl.gz
```

Sample atlases ship in [`examples/`](https://github.com/jonmjonm/AtlasUtilities.jl/tree/main/examples) (see [Example atlases](../examples.md)). The command above prints the header metadata and the atlas parameters
(alphabetized, nested values indented). The `cycleWalk_ct_metadata` atlas embeds
its run script in the header — pull it out to its own file with:

```bash
mapatlas info examples/cycleWalk_ct_metadata.jsonl.gz --extract-script
```

The script is written to the filename recorded in the header's `script_name`
entry (falling back to `extracted_script.jl`). A CycleWalk run also embeds the TOML
config it was given (`toml_config`) and the source of every file its script
`include`s (`script_includes`); `--extract-script` writes those out too, under the
names the header records them by.

Every file is written **into the current directory**, under the basename of the
recorded name: a run records its config under the path it was invoked with, which is
usually the live config file, and extraction must not write back over it. A name
already taken in the current directory is left alone and its entry skipped — pass
`--force` to overwrite.

The same metadata is available as data (not just printed text) via the
`atlasInfo` library function — see [library reference](../library.md#atlasinfo).

## `mapatlas convert`

```bash
mapatlas convert examples/cycleWalk_ct_slice.jsonl.gz ct_v2.jsonl.gz --to 2
mapatlas convert ct_v2.jsonl.gz ct_v1.jsonl --to 1
```

Converts an atlas between [Atlas format](https://github.com/jonmjonm/AtlasIO.jl/blob/main/atlas_format.md)
versions 1 and 2. v2 stores each map's district assignment as a sorted tree; it is about a third the size of
v1 and faster to read. Only the header's `formatVersion` and each map's assignment are rewritten; the banner,
the atlas parameters and every map's name, weight and data are copied byte for byte, and converting back gives
the same districting for every map. A districting v2 cannot hold (a region assigned both whole and split)
stops the conversion with an error naming the line and map. Reading v2 needs AtlasIO 0.2.1 or later (Python:
AtlasIO.py from v0.2.1, or the `atlasio` package, which has the same converter: `python -m atlasio convert`).

`mapatlas relabel` and `mapatlas add` keep their input's format version: given a v2 atlas they write a v2 atlas.

## `mapatlas clean`

```bash
mapatlas clean run.jsonl.gz shared.jsonl.gz
mapatlas clean run.jsonl.gz shared.jsonl.gz --keep-script --keep-config
mapatlas clean run.jsonl.gz shared.jsonl.gz --remove notes,run_label
```

Copies an atlas for sharing, without the personal information CycleWalk records in its header. Taken out of
the atlas parameters:

- who ran it: `user` and `user_full_name`;
- the embedded sources, whose text can hold anything: `script`, `script_includes` (with
  `script_includes_unresolved` and `script_includes_skipped`) and `toml_config`;
- directories: `script_name` and `toml_config_file` are kept as bare file names, and every other value that
  is an absolute path, at any depth (such as the `graph` of each `added map data` entry), is cut to its file
  name, as is the header's `description` if it is one. A path that ends in a user's name (`/work/me`) becomes
  `[user]`. In `notes` and the description only the words that are paths are cut, so a sentence stays a sentence;
- the keys named by `--remove` (comma-separated).

`--keep-script` keeps the script and the files it includes, and `--keep-config` keeps the TOML config. Their text
is not changed, so look it over before sharing; the recorded directories of those files are still cut to file
names, and `script_includes_unresolved`, which holds source lines, is still removed. `--keep` names any other keys
to leave exactly as they are, paths and all; naming a key the header does not have is an error, and nothing is
written. The run parameters,
dates, free text such as `notes`, and the maps are kept; the maps are copied byte for byte, so the copy has the
input's format version (convert it with `mapatlas convert`). Only whole values are recognised as paths, so look
over the free text with `mapatlas info` before sharing. The command prints what it took out; a `--remove` key the
header does not have is reported, even with `--quiet`. The output replaces any file of that name and may be the
input itself; a run that fails leaves no output (`--keep-partial` keeps what it wrote, for debugging).

## `mapatlas list-map-data`

```bash
mapatlas list-map-data examples/cycleWalk_ct_metadata.jsonl.gz
```

Prints the names of the data fields (e.g. `log_spanning_trees`) contained in the
atlas's first map, one per line, sorted. This is the same field list shown in the
"Map Data Fields" section of `mapatlas info` and in the `about.md` written by `mapatlas
extract-map-data`.

## `mapatlas list-nodes`

```bash
mapatlas list-nodes examples/demo_grid_3x3.jsonl.gz
mapatlas list-nodes examples/demo_grid_3x3.jsonl.gz --map 2
```

Prints the node ids in the atlas's k-th map (`k=1` by default; `--map` selects
another 1-based map index) as a sorted JSON array of strings, e.g.
`["n0","n1",...,"n8"]`. For multiscale atlases, whose node ids have more than
one component (e.g. county + tract), each id's components are joined with `:`
(e.g. `"county:tract"`).

