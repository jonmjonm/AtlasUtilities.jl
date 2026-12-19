"""
    AtlasUtilitiesCycleWalkExt

The CycleWalk part of AtlasUtilities, loaded when CycleWalk is (`using AtlasUtilities, CycleWalk`): building a
`WriterSet` (the CycleWalk dual graph and writer functions), `computeWriters`, `addMapData`, `listWriters`,
`listWriterDetails`, `loadGraph`, and the hook `writerSubset` that lets `extractMapData` compute only the writer
fields it writes. AtlasUtilities declares and documents these functions; without
CycleWalk, calling one says to load it.
"""
module AtlasUtilitiesCycleWalkExt

using AtlasUtilities
using AtlasUtilities: OptString, OptColumns, isgiven, LEVELS_KEY, atlasLevels, chooseLevels,
                      writerFields, coverLabel, CapturedError, raiseCaptured,
                      with_serial_blas, parallelDo!, BATCH, writeReplacing,
                      locatingErrors
import AtlasUtilities: WriterSet, computeWriters, writerSubset, addMapData, listWriters, listWriterDetails,
                       loadGraph
using AtlasIO
using CycleWalk
using CycleWalk: Graph, MultiLevelPartition, LinkCutPartition, BaseGraph, edges, src, dst, weight
using Dates
import JSON
using LinearAlgebra: Symmetric, cholesky!, logdet
using ProgressMeter
using TOML

include("writers.jl")
include("hierarchicalTrees.jl")

end # module
