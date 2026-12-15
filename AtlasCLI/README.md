# AtlasCLI

The `mapatlas` command for redistricting **Atlas** files (see the
[Atlas format](https://duke.is/QGAtlas)), built on the
[AtlasUtilities](https://github.com/jonmjonm/AtlasUtilities.jl) library. It has thirteen subcommands:
`info`, `convert`, `clean`, `list-map-data`, `list-nodes`, `relabel`, `add`, `extract-map-data`,
`extract-map-data-histogram`, `summarize-map-data`, `extract-assignments`, `view` and `movie`.

```bash
mapatlas info run.jsonl.gz                                   # header and parameters
mapatlas relabel run.jsonl.gz relabeled.jsonl.gz             # consistent district labels
mapatlas extract-map-data relabeled.jsonl.gz                 # one CSV per data field
mapatlas view run.jsonl.gz --geo precincts.zip --key county,prec_id --open   # browse the maps
```

Run `mapatlas --help` or `mapatlas <subcommand> --help` for the options.

## Installation

Julia 1.11 or later:

```bash
julia --project=@mapatlas -e 'using Pkg; Pkg.add("AtlasCLI")'
```

Installing the package runs a build step that puts a `mapatlas` launcher in
`~/.julia/bin/` (add that directory to your `PATH`), gives the command its own Julia environment, and installs
shell completions. See the
[installation instructions](https://jonmjonm.github.io/AtlasUtilities.jl/stable/cli/#Installation) for the details, updating, and installing from GitHub or a clone.

## Documentation

The full command reference is part of the
[AtlasUtilities documentation](https://jonmjonm.github.io/AtlasUtilities.jl/stable/cli/): one page for each group of commands, with examples, threading
and the example atlases.

AtlasCLI is part of the Quantifying Gerrymandering project. Its [code documentation](https://duke.is/QGDoc) has the
[AtlasUtilities.jl page](https://quantifyinggerrymandering.pages.oit.duke.edu/codedoc/atlasUtilities.html), which covers the library this command is built on, alongside the pages on the
Atlas format, CycleWalk and the other tools.
