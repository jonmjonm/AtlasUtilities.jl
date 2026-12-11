# AtlasUtilities.jl

Tools for working with redistricting **Atlas** files, the map container produced by the Quantifying
Gerrymandering tooling (see the
[Atlas format](https://github.com/jonmjonm/AtlasIO.jl/blob/main/atlas_format.md)). An atlas holds many
districting plans ("maps"), usually the output of a sampler such as CycleWalk.

This repository holds two packages:

- **AtlasUtilities** (this library): read an atlas's header, relabel districts so consecutive maps stay
  consistent, summarize and extract per-map data, write a self-contained HTML viewer, make movies.
  Start with the [reference guide](library.md).
- **AtlasCLI**: the `mapatlas` command, a thin layer over the library. Start with the
  [command overview](cli/index.md).

## Installation

```julia
using Pkg
Pkg.add(url = "https://github.com/jonmjonm/AtlasUtilities.jl")   # Pkg.add("AtlasUtilities") once registered
```

The writer functions need CycleWalk (`Pkg.add("CycleWalk")`); load it with `using CycleWalk`. Reading
zipped shapefiles for the viewer needs Shapefile. The `mapatlas` command is installed separately; see
[its installation instructions](cli/index.md#Installation).

## A short example

```julia
using AtlasUtilities

info = atlasInfo("examples/cycleWalk_ct_slice.jsonl.gz")   # header, parameters, data fields
listMapData("examples/cycleWalk_ct_slice.jsonl.gz")        # names of the per-map data fields

# canonical district labels across consecutive maps
relabelAtlas("examples/demo_grid_4x4.jsonl.gz", "relabeled.jsonl.gz")

# mean, std and quartiles of every per-map data field
summarizeMapData("examples/cycleWalk_ct_slice.jsonl.gz")
```

See the [reference guide](library.md) for every function and its keywords.
