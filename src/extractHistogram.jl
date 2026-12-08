# extractHistogram.jl -- histograms of the map data (`mapDataHistograms`, `writeHistograms`,
# `mapatlas extract-map-data-histogram`).
#
# Like `extract-map-data`, but instead of writing each map's data to a CSV row, it
# accumulates every map's data (after skipping `burn_in` maps) into a
# StreamHistogram `StreamingHistogram` per field -- one `StreamingHistogram` for a scalar field, a
# `Vector{StreamingHistogram}` (one per index) for a vector field. `sort_values` sorts a
# vector field's values ascending before feeding, so histogram `j` holds the `j`-th
# order statistic across maps rather than raw index `j` (index identity is not
# generally comparable across maps -- see e.g. district relabeling).
#
# `mapDataHistograms` is the library entry point (returns the
# `Dict{String,Union{StreamingHistogram,Vector{StreamingHistogram}}}`); `writeHistograms`
# writes each field's histogram(s) to a pair of files
# (`<field>-histogram.csv[.gz]` + `<field>-histogram.json[.gz]`) in the same output
# directory `extract-map-data` uses. The CSV holds only the exact per-bin edges,
# counts and sums of map weights (a plain numeric table for loading straight into a
# histogram plot in Python/Julia); the JSON holds everything else -- per-index summary
# statistics, unweighted and weighted, moment errors, the ASH-density bin counts and
# weights, and the bin edges again (so the JSON is self-contained) -- as a
# human-readable dictionary keyed by index.
#
# Every value is added with its map's weight. StreamHistogram keeps each tally both
# unweighted and weighted, so the unweighted results are the same as without weights.

# ---------------------------------------------------------------------------
# Library entry point
# ---------------------------------------------------------------------------

"""
    mapDataHistograms(atlas; writers = nothing, burn_in = 0, max_maps = 0, sort_values = true,
                      cores = Threads.nthreads(), progress = false, integer = false,
                      bin_range = nothing, bin_num = 50, bins = nothing, moment_powers = [1, 2, 4, 8],
                      log_weights = false)
    -> (Dict{String,Union{StreamingHistogram,Vector{StreamingHistogram}}}, Int, MapWeights)

Read every map in the atlas at `atlas` after skipping the first `burn_in` maps,
computing the fields of `writers` (a [`WriterSet`](@ref), exactly as `extractMapData` does), and accumulate each
field's values into a `StreamingHistogram`
(scalar field) or a `Vector{StreamingHistogram}` (vector field, one histogram per index).
`sort_values` sorts a vector field's values ascending before feeding (a no-op for
scalars), so histogram `j` holds the `j`-th order statistic across maps.
`max_maps` (0 = unlimited, the default) stops after accumulating that many maps
past the burn-in. `progress` shows a progress bar.

Each value is added with its map's weight (`add!(oh, x, w)`), so every histogram
has both the unweighted results (each map counts once) and the weighted ones (each
map counts its weight; see StreamHistogram's `weighted*` functions). A map whose
weight is negative or not finite is an error.

An atlas whose `"map weights"` parameter is `"logarithmic"` records each map's log
weight (see [`mapWeightScale`](@ref)); `log_weights = true` reads an atlas without the
parameter that way too. Each map then counts `exp(logw - shift)`, with `shift` the
largest log weight among the maps read, so every weight is at most 1; it is found in
the same single pass, scaling down what was accumulated (StreamHistogram's
`scaleWeights!`) whenever a larger log weight arrives. The weighted statistics and
the effective sample size are those of the weights `exp(logw)`; `totalweight` is
relative to the shift. A log weight must be a number below `Inf`. For such an atlas
the dict also holds `"$(LOG_WEIGHT_FIELD)"`, a histogram of the log weights themselves
(each map counting once, and in the weighted results its weight, so they show where
the weight lies); it is built with the default bins, not `integer`, `bin_range` or
`bins`, which are for the map data. A map-data field of that name is an error.

`integer`, `bin_range`, `bin_num`, `bins`, and `moment_powers` are forwarded to
every `StreamingHistogram` constructed (see `StreamingHistogram`); a bin range is otherwise learned
independently per histogram from its own data. `integer` may also be `:auto`, in
which case each `StreamingHistogram` independently decides integer-ness from its own
learn-phase sample (so a scalar field and a vector field's different indices can
resolve differently); `:auto` requires `bin_range`/`bins` to be left unset (see
`StreamingHistogram`).

Returns the histogram dict, the number of maps actually accumulated (past the
burn-in, capped by `max_maps`), and a [`MapWeights`](@ref) describing those maps'
weights (their scale, the shift, and the log of their total weight).
[`writeHistograms`](@ref) writes them to files.
"""
function mapDataHistograms(atlas::AbstractString;
                           writers::Union{Nothing,WriterSet} = nothing,
                           burn_in::Int = 0, max_maps::Int = 0, sort_values::Bool = true,
                           cores::Int = Threads.nthreads(), progress::Bool = false,
                           integer::Union{Bool,Symbol} = false,
                           bin_range::Union{Nothing,Tuple{<:Real,<:Real}} = nothing,
                           bin_num::Int = 50,
                           bins::Union{Nothing,AbstractVector{<:Real}} = nothing,
                           moment_powers::AbstractVector{<:Integer} = [1, 2, 4, 8],
                           log_weights::Bool = false)
    max_maps < 0 && error("mapDataHistograms: max_maps = $max_maps must be ≥ 0.")
    Atlas1 = String(atlas)
    addFields = writers === nothing ? String[] : writerFields(writers)
    addedSet = Set(addFields)
    computeAdded(m) = writers === nothing ? Dict{String,Any}() : computeWriters(writers, m)
    valueOf(m, field, added) = field in addedSet ? added[field] : get(m.data, field, nothing)

    atlas = openAtlas(smartOpen(Atlas1, "r"))
    try
        scale = mapWeightScale(atlas; log_weights, caller = "mapDataHistograms")
        n_burned = 0
        try
            skipMap(atlas; numSkip = burn_in)
            n_burned = burn_in
        catch e
            e isa EOFError || rethrow()
        end
        if eof(atlas)
            error("mapDataHistograms: $Atlas1 has no maps left after burn_in = $burn_in.")
        end

        first = locatingErrors(() -> nextMap(atlas), Atlas1, () -> n_burned + 1)
        firstAdded = computeAdded(first)
        fieldNames = vcat(sort([k for k in keys(first.data) if !(k in addedSet)]), addFields)
        widths = [length(flattenVal(valueOf(first, f, firstAdded))) for f in fieldNames]

        mkHist() = StreamingHistogram(; integer = integer, momentPowers = moment_powers,
                                     binRange = bin_range, binNum = bin_num, bins = bins)
        hists = Vector{Union{StreamingHistogram,Vector{StreamingHistogram}}}(undef, length(fieldNames))
        for k in eachindex(fieldNames)
            hists[k] = widths[k] == 1 ? mkHist() : [mkHist() for _ in 1:widths[k]]
        end
        weights = WeightShift(scale)
        # For log weights, a histogram of the log weights themselves, scaled with the rest.
        logHist = nothing
        if scale === :log
            LOG_WEIGHT_FIELD in fieldNames &&
                error("mapDataHistograms: the atlas has a map-data field \"$LOG_WEIGHT_FIELD\", the name of the " *
                      "histogram of its log weights.")
            logHist = StreamingHistogram(; momentPowers = moment_powers, binNum = bin_num)
        end
        scaled = logHist === nothing ? hists : vcat(hists, [logHist])

        """Flatten `val` to `Float64`s, sorted ascending when `sort_values` (a no-op for a
        single value); `nothing` (a missing field on this map) becomes an empty vector."""
        function extractVals(val)
            val === nothing && return Float64[]
            vals = Float64.(flattenVal(val))
            sort_values && length(vals) > 1 && sort!(vals)
            return vals
        end

        # rows[i][k] is buffered map i's extracted (flattened, possibly sorted) value
        # vector for field k; ws[i] is its weight as recorded. Order does not matter for histogram
        # accumulation (unlike the CSV writer, which must preserve map order), so rather
        # than feed map by map, transpose BATCH maps at a time to one batch `add!` per
        # (field, index) -- far cheaper than one scalar `add!` per map.
        rows = Vector{Vector{Float64}}[]
        ws = Float64[]
        function flush!()
            n = length(rows)
            n == 0 && return
            lin = linearWeights!(weights, ws, scaled)
            logHist === nothing || add!(logHist, copy(ws), lin)
            for k in eachindex(fieldNames)
                if widths[k] == 1
                    has = [i for i in 1:n if !isempty(rows[i][k])]
                    isempty(has) || add!(hists[k]::StreamingHistogram, [rows[i][k][1] for i in has], lin[has])
                else
                    hv = hists[k]::Vector{StreamingHistogram}
                    for j in 1:widths[k]
                        has = [i for i in 1:n if length(rows[i][k]) >= j]
                        isempty(has) || add!(hv[j], [rows[i][k][j] for i in has], lin[has])
                    end
                end
            end
            empty!(rows)
            empty!(ws)
        end

        push!(rows, [extractVals(valueOf(first, f, firstAdded)) for f in fieldNames])
        push!(ws, recordedWeight(first, scale; caller = "mapDataHistograms"))

        # Per map, parse + compute (--add) + extract the values in parallel (AtlasIO's
        # `eachMap(f, ...)`). No `writers` means `computeAdded` never touches
        # `m.districting` (it short-circuits to an empty dict), so read a `MapData`
        # instead of a full `Map` to skip reconstructing districting, which otherwise
        # dominates the parse cost (see AtlasIO's `MapData`).
        # A map with a bad weight is an error meant for the user: returned as a
        # `CapturedError` and raised in the loop below, without AtlasIO's error log.
        valuesOf(m) = begin
            w = try
                recordedWeight(m, scale; caller = "mapDataHistograms")
            catch e
                return CapturedError(e)
            end
            added = computeAdded(m)
            ([extractVals(valueOf(m, field, added)) for field in fieldNames], w)
        end
        each = writers === nothing ? eachMapData : eachMap
        bar = progress ? ProgressUnknown(desc = "Building histograms:", spinner = true) : nothing
        written = 1                    # maps accumulated past burn-in (for --max-maps)
        processed = 1 + n_burned       # total maps read from the start (for the progress bar)

        # A map that does not parse is reported with its line: the next one after those read.
        locatingErrors(Atlas1, () -> processed + 1) do
            with_serial_blas() do
                for r in each(valuesOf, atlas; max = max_maps == 0 ? typemax(Int) : max_maps - 1, ntasks = cores)
                    raiseCaptured(r)
                    rr, w = r
                    push!(rows, rr)
                    push!(ws, w)
                    length(rows) == BATCH && flush!()
                    written += 1
                    processed += 1
                    bar === nothing || next!(bar; showvalues = [("maps processed", processed)])
                end
                flush!()
            end
        end
        bar === nothing || finish!(bar; showvalues = [("maps processed", processed)])

        for h in scaled
            h isa StreamingHistogram ? finalize!(h) : foreach(finalize!, h)
        end
        result = Dict{String,Union{StreamingHistogram,Vector{StreamingHistogram}}}(
            fieldNames[k] => hists[k] for k in eachindex(fieldNames))
        logHist === nothing || (result[LOG_WEIGHT_FIELD] = logHist)
        return result, written, MapWeights(weights, written)
    finally
        close(atlas)
    end
end

# ---------------------------------------------------------------------------
# CSV + JSON rendering
# ---------------------------------------------------------------------------

"""The bins of one `StreamingHistogram`: its `edges`, each bin's map count (`counts`) and
sum of map weights (`weights`), and the same two from the ASH density integrated
over the edges (`ashCounts`, `ashWeights`; `nothing` in `integer` mode, which has no
ASH)."""
function histBins(oh::StreamingHistogram)
    eh = exactHistogram(oh)
    edges = collect(eh.edges[1])
    ashCounts = oh.integer ? nothing : histogram(oh, edges).weights
    ashWeights = oh.integer ? nothing : weightedHistogram(oh, edges).weights
    return (edges = edges, counts = eh.weights, weights = weightedHistogram(oh).weights,
            ashCounts = ashCounts, ashWeights = ashWeights)
end

"""Write the exact bins of one field's histogram(s) (`entry`, a `StreamingHistogram` or
`Vector{StreamingHistogram}`) to `path` as a plain numeric CSV table:
`index,edge_lo,edge_hi,exact_count,weight_sum` (`index` is the position within
`entry`, `1` for a scalar field; `exact_count` the number of maps in the bin,
`weight_sum` the sum of their weights)."""
function writeHistogramCSV(path::AbstractString, entry)
    ohs = entry isa StreamingHistogram ? [entry] : entry
    io = smartOpen(path, "w")
    try
        write(io, "index,edge_lo,edge_hi,exact_count,weight_sum\n")
        for (idx, oh) in enumerate(ohs)
            b = histBins(oh)
            for k in eachindex(b.counts)
                write(io, join((idx, b.edges[k], b.edges[k + 1], b.counts[k], b.weights[k]), ",") * "\n")
            end
        end
    finally
        close(io)
    end
    return path
end

"""JSON has no NaN/Inf literal (JSON.jl errors on them); a `StreamingHistogram` can produce
either -- e.g. skewness/kurtosis on a zero-variance (constant-valued) field --
so map non-finite floats to `null` on the way out."""
jsonFloat(x::AbstractFloat) = isfinite(x) ? x : nothing
jsonFloat(x) = x

"""Everything about one `StreamingHistogram` other than its exact bins, as a plain `Dict`
suitable for `JSON.json`: summary statistics, moment errors, whether it learned
integer-ness, its bin edges and ASH-density-derived counts (`nothing` in `integer`
mode), and the same for the weighted data (`total_weight`, `effective_sample_size`,
`underflow_weight`/`overflow_weight`, `weighted_*`, `ash_weight`). A statistic needs
moments up to its order -- variance and std 2, skewness 3, excess kurtosis 4 -- and a
`StreamingHistogram` tracks them only up to its highest moment power, so a lower
`--moment-powers` gives `nothing` (null) for the ones it cannot compute."""
function histSummaryDict(oh::StreamingHistogram)
    maxp = maximum(oh.momentPowers)
    upto(order, stat) = maxp >= order ? jsonFloat(stat(oh)) : nothing
    relerrDict(errs) = errs === nothing ? nothing :
        Dict(string(p) => jsonFloat(e) for (p, e) in zip(oh.momentPowers, errs))
    uf, of = outofrange(oh)
    ufw, ofw = outofrangeweight(oh)
    mn, mx = datarange(oh)
    b = histBins(oh)
    return Dict{String,Any}(
        "nobs" => nobs(oh), "underflow" => uf, "overflow" => of,
        "exact_min" => jsonFloat(mn), "exact_max" => jsonFloat(mx),
        "mean" => jsonFloat(mean(oh)), "variance" => upto(2, variance), "std" => upto(2, std),
        "skewness" => upto(3, skewness), "excess_kurtosis" => upto(4, kurtosis),
        "integer" => oh.integer,
        "relerr_moments" => relerrDict(oh.integer ? nothing : densityQuality(oh)),
        "edges" => jsonFloat.(b.edges), "ash_count" => b.ashCounts,
        "total_weight" => totalweight(oh), "effective_sample_size" => effectivesamplesize(oh),
        "underflow_weight" => ufw, "overflow_weight" => ofw,
        "weighted_mean" => jsonFloat(weightedMean(oh)), "weighted_variance" => upto(2, weightedVariance),
        "weighted_std" => upto(2, weightedStd), "weighted_skewness" => upto(3, weightedSkewness),
        "weighted_excess_kurtosis" => upto(4, weightedKurtosis),
        "weighted_relerr_moments" => relerrDict(oh.integer ? nothing : weightedDensityQuality(oh)),
        "ash_weight" => b.ashWeights)
end

"""Write one field's histogram(s) (`entry`, a `StreamingHistogram` or `Vector{StreamingHistogram}`)
to `path` as a human-readable JSON dictionary: `moment_powers` (shared across every
index), for log map weights `log_weight_shift` (each weight is `exp(logw - shift)`, so a
`total_weight` times `exp(shift)` is the true one), and `histograms`, a dictionary keyed by index (as a string, `"1"` for a
scalar field) of `histSummaryDict` entries."""
function writeHistogramJSON(path::AbstractString, entry; shift::Union{Nothing,Float64} = nothing)
    ohs = entry isa StreamingHistogram ? [entry] : entry
    doc = Dict{String,Any}(
        "moment_powers" => ohs[1].momentPowers,
        "histograms" => Dict(string(idx) => histSummaryDict(oh)
                              for (idx, oh) in enumerate(ohs)))
    shift === nothing || (doc["log_weight_shift"] = shift)
    io = smartOpen(path, "w")
    try
        JSON.json(io, doc)
    finally
        close(io)
    end
    return path
end

# ---------------------------------------------------------------------------
# Writing the files
# ---------------------------------------------------------------------------

"""
    writeHistograms(outdir, hists; atlas = nothing, burn_in = 0, max_maps = 0, compress = true, force = false,
                    map_weights = nothing)
        -> (written, skipped)

Write each field's histogram(s) of `hists` (as [`mapDataHistograms`](@ref) returns them) to a
`<field>-histogram.csv[.gz]` + `<field>-histogram.json[.gz]` pair in `outdir`, and, given the path of the
`atlas` they came from, an `about.md` describing it (as `extractMapData` writes), noting `burn_in` and
`max_maps`. `map_weights`, the [`MapWeights`](@ref) `mapDataHistograms` returned with `hists`, says how the maps
were weighted: for log weights, `about.md` gives the log of their total and mean weight and each JSON its
`log_weight_shift`. The CSV holds the exact per-bin edges and counts; the JSON holds everything else (see
`writeHistogramCSV`/`writeHistogramJSON`). `compress` gzips both files; a field whose CSV or JSON output file
already exists is skipped unless `force = true`. A nonzero `max_maps` (the limit the histograms were built with)
gives the files a `-histogram-partial` suffix, so a partial run never collides with a full one's output.

Returns the paths `written` (`about.md` first, when written) and `skipped` (files that already existed).
"""
function writeHistograms(outdir::AbstractString, hists::AbstractDict;
                         atlas::Union{Nothing,AbstractString} = nothing, burn_in::Int = 0, max_maps::Int = 0,
                         compress::Bool = true, force::Bool = false,
                         map_weights::Union{Nothing,MapWeights} = nothing)
    outdir = String(outdir)
    isdir(outdir) || mkpath(outdir)
    written = String[]
    skipped = String[]
    if atlas !== nothing
        a = openAtlas(smartOpen(String(atlas), "r"))
        try
            scale = map_weights === nothing ? mapWeightScale(a; caller = "writeHistograms") : map_weights.scale
            fields = something(firstMapFieldNames(a), String[])
            push!(written, writeAboutFile(outdir, String(atlas), a, fields; burnIn = burn_in, maxMaps = max_maps,
                                          weightScale = scale, mapWeights = map_weights))
        finally
            close(a)
        end
    end

    partial = max_maps > 0 ? "-partial" : ""
    csvExt = partial * (compress ? ".csv.gz" : ".csv")
    jsonExt = partial * (compress ? ".json.gz" : ".json")
    for field in sort(collect(keys(hists)))
        csvPath = joinpath(outdir, field * "-histogram" * csvExt)
        jsonPath = joinpath(outdir, field * "-histogram" * jsonExt)
        if !force && (isfile(csvPath) || isfile(jsonPath))
            append!(skipped, filter(isfile, [csvPath, jsonPath]))
            continue
        end
        # The pair is written under temporary names and moved into place together, so a failure leaves neither
        # (a CSV alone would make a rerun skip the field).
        tmps = [tempPath(csvPath), tempPath(jsonPath)]
        csvMoved = false
        try
            writeHistogramCSV(tmps[1], hists[field])
            writeHistogramJSON(tmps[2], hists[field];
                               shift = map_weights === nothing || map_weights.scale !== :log ? nothing :
                                       map_weights.shift)
            mv(tmps[1], csvPath; force = true)
            csvMoved = true
            mv(tmps[2], jsonPath; force = true)
        catch
            foreach(t -> rm(t; force = true), tmps)
            csvMoved && rm(csvPath; force = true)                # the CSV moved, the JSON did not
            rethrow()
        end
        append!(written, [csvPath, jsonPath])
    end
    return (written = written, skipped = skipped)
end
