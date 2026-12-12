# AtlasUtilities

[![CI](https://github.com/jonmjonm/AtlasUtilities.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/jonmjonm/AtlasUtilities.jl/actions/workflows/ci.yml)
[![Docs](https://img.shields.io/badge/docs-stable-blue.svg)](https://jonmjonm.github.io/AtlasUtilities.jl/stable/)
[![codecov](https://codecov.io/gh/jonmjonm/AtlasUtilities.jl/graph/badge.svg)](https://codecov.io/gh/jonmjonm/AtlasUtilities.jl)

A Julia library for working with redistricting **Atlas** files, the map container produced by the
Quantifying Gerrymandering tooling (see the
[Atlas format](https://github.com/jonmjonm/AtlasIO.jl/blob/main/atlas_format.md); see also
[duke.is/QGAtlas](https://duke.is/QGAtlas)). An atlas holds many
districting plans ("maps"), usually the output of a sampler such as [CycleWalk](https://duke.is/CycleWalk). The library reads an atlas's
header, relabels districts so consecutive maps stay consistent, summarizes and extracts per-map data, and writes a
self-contained HTML viewer or a movie of the maps.

## Installation

Julia 1.11 or later.

```julia
using Pkg
Pkg.add("AtlasUtilities")
```

The CycleWalk writer functions need CycleWalk (`Pkg.add("CycleWalk")`, then `using CycleWalk`).

## Example

```julia
using AtlasUtilities

atlas = "examples/cycleWalk_ct_slice.jsonl.gz"     # in this repository

atlasInfo(atlas)         # the header: run metadata, parameters, data fields
listMapData(atlas)       # names of the per-map data fields
summarizeMapData(atlas)  # mean, std and quartiles of each field, weighted when the weights vary

# the same plan can carry different district numbers from map to map; make them consistent
relabelAtlas("examples/demo_grid_4x4.jsonl.gz", "relabeled.jsonl.gz")
```

## Documentation

The [documentation](https://jonmjonm.github.io/AtlasUtilities.jl/stable/) has the
[library reference](https://jonmjonm.github.io/AtlasUtilities.jl/stable/library/), the [relabeling specification](https://jonmjonm.github.io/AtlasUtilities.jl/stable/relabel/), and the
reference for the `mapatlas` command.

AtlasUtilities is part of the Quantifying Gerrymandering project. Its [code documentation](https://duke.is/QGDoc) has the
[AtlasUtilities.jl page](https://quantifyinggerrymandering.pages.oit.duke.edu/codedoc/atlasUtilities.html) alongside the pages on the Atlas format, CycleWalk and the other tools.

## The `mapatlas` command

The command-line tool is a separate package in this repository, [AtlasCLI](AtlasCLI): `mapatlas info`,
`relabel`, `add`, `extract-map-data`, `view`, `movie` and more, all built on this library.
