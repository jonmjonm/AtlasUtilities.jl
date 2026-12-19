"""
    AtlasUtilities

A library for redistricting Atlas files (see the Atlas format at
https://github.com/jonmjonm/AtlasIO.jl/blob/main/atlas_format.md): reading and summarizing them, cleaning them
for sharing, relabeling districts, histograms, extraction and district assignments. `using CycleWalk` switches
on an extension that adds the CycleWalk writer statistics (`addMapData`, `WriterSet`, `computeWriters`). The
`mapatlas` command, in the AtlasCLI package of the same repository, is built on this library.
"""
module AtlasUtilities

using AtlasIO
using Dates
using Hungarian
import JSON     # all JSON reading and writing (graphs, node lists, histograms, the atlas params line)
using LinearAlgebra: BLAS
using ProgressMeter
using Random: RandomDevice
using Sockets: Sockets, @ip_str, accept, getsockname, listen
using StreamHistogram

# Byte-targeted parallel gzip atlas output (`AtlasOutput`/`openAtlasOutput`/
# `writeMaps!`/`atlasHeaderBytes`) is provided by AtlasIO (>= 0.1.3) and used below.
include("json.jl")
include("threading.jl")
include("output.jl")         # writing outputs under a temporary name, moved into place on success
include("info.jl")
include("nodes.jl")
include("keycolumns.jl")     # the columns of the districting keys: recorded in the atlas, or given
include("relabel.jl")
include("clean.jl")           # cleanAtlas: an atlas without the personal information in its header
include("writers.jl")       # CycleWalk writers: declared here, defined in ext/AtlasUtilitiesCycleWalkExt
include("weights.jl")
include("extract.jl")
include("extractHistogram.jl")
include("summarize.jl")
include("assignments.jl")
include("geometry.jl")        # the map viewer: outlines, county lines, node key lookup
include("pointgraph.jl")      # viewer geometry from a node-link graph with positions
include("viewerdata.jl")      # viewer maps: one district number per geometry row
include("viewer.jl")         # writeAtlasViewer: the static HTML map viewer
include("serve.jl")          # serveAtlasViewer: the same page served live
include("render.jl")         # districtsByRow, mapSVG, viewMaps: maps in memory; the district colors
include("programs.jl")      # ffmpeg and 7-Zip, from their JLL packages
include("movie.jl")          # writeAtlasMovie: a movie of the maps, through ffmpeg

# Reading
export atlasInfo, listMapData, listNodes, extractScripts, mapWeightScale, recordedLogZ
# Sharing
export cleanAtlas
# Relabeling
export findRelabeling, relabelMap, relabelAtlas, confusionMatrix, permutationFromConfusion, hammingDistance,
       Hierarchy, loadHierarchy, loadPopulation
# Analysis
export mapDataHistograms, writeHistograms, summarizeMapData, assignmentMatrix, extractMapData, extractAssignments,
       MapDataSummary, FieldSummary
# Process (CycleWalk writers)
export addMapData, WriterSet, computeWriters, writerFields, listWriters
# Map viewer
export ViewerGeometry, loadViewerGeometry, writeAtlasViewer, serveAtlasViewer, districtsByRow, mapSVG, viewMaps,
       writeAtlasMovie
# Public but not exported, for advanced use.
public nodeIdString, atlasHeaderInfo, listWriterDetails, loadGraph, MapWeights, ViewerSummary, ViewerServer,
       MapSVG, ViewerPage, MovieSummary

function __init__()
    # Calling a CycleWalk function (`addMapData`, `WriterSet(...)`, ...) without CycleWalk says to load it.
    Base.Experimental.register_error_hint(cycleWalkHint, MethodError)
    Base.Experimental.register_error_hint(shapefileHint, MethodError)
end

end # module
