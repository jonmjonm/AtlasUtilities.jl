# Log map weights: an atlas whose "map weights" parameter is "logarithmic" records each map's natural-log weight
# (CycleWalk's annealed importance sampling and annealed SMC). The weighted results are those of the weights
# exp(logw), for any constant added to every log weight; `log_weights = true` reads an atlas that does not say so.
# Uses the helpers of weightsTests.jl (`reweighted`, `allmaps`, `wreadtext`, `everyHist`, `WCT`).

using Test
using AtlasIO
using StreamHistogram
using AtlasUtilities: mapDataHistograms, extractMapData, summarizeMapData, assignmentMatrix, mapWeightScale, recordedLogZ,
                      stripAtlasExt, MapWeights, log_mean_weight
import JSON

"""`reweighted`, with the atlas parameter `"map weights" => value` (none when `value === nothing`), and
`"chain.run" => run` when `run` is given."""
withScale(weightOf, value = "logarithmic"; run = nothing, logZ = nothing) =
    reweighted(weightOf; param = p -> (value === nothing || (p["map weights"] = value);
                                       run === nothing || (p["chain.run"] = run);
                                       logZ === nothing || (p["chain.logZ"] = logZ); p))

"`log Σ exp(lw)`, without overflow."
logsumexp(lw) = (m = maximum(lw); m + log(sum(exp.(lw .- m))))

scaleOf(path; kw...) = openAtlas(a -> mapWeightScale(a; kw...), path)

"The error `f()` throws, as text (`nothing` if it throws none)."
errorText(f) = try
    f()
    nothing
catch e
    sprint(showerror, e)
end

@testset "log map weights" begin
    logw(k) = -3.0 + 0.4 * k - 0.02 * k^2          # negative and positive, not monotone
    src = withScale(logw)
    ms = allmaps(src)
    lw = [m.weight for m in ms]
    w = exp.(lw)
    f = "get_log_spanning_forests"
    x = [Float64(m.data[f]) for m in ms]

    @testset "mapWeightScale reads the \"map weights\" parameter" begin
        @test scaleOf(src) === :log
        @test scaleOf(WCT) === :linear                                  # no parameter: linear
        @test scaleOf(WCT; log_weights = true) === :log
        @test scaleOf(withScale(k -> 1.0, "linear")) === :linear
        @test scaleOf(src; log_weights = true) === :log
        msg = errorText(() -> scaleOf(withScale(k -> 1.0, "linear"); log_weights = true))
        @test occursin("log_weights = true", msg) && occursin("linear", msg)
        msg = errorText(() -> scaleOf(withScale(k -> 1.0, "log10")))
        @test occursin("\"log10\"", msg) && occursin("\"logarithmic\"", msg)
    end

    @testset "the weighted statistics are those of exp(log weight)" begin
        hs, nmaps, mw = mapDataHistograms(src)
        @test nmaps == length(ms) && any(<(0), lw)
        μ = sum(w .* x) / sum(w)
        @test weightedMean(hs[f]) ≈ μ rtol = 1e-12
        @test weightedVariance(hs[f]) ≈ sum(w .* (x .- μ) .^ 2) / sum(w) rtol = 1e-10
        @test effectivesamplesize(hs[f]) ≈ sum(w)^2 / sum(w .^ 2) rtol = 1e-12
        # the shift is the largest log weight, so each weight is at most 1
        @test totalweight(hs[f]) ≈ sum(exp.(lw .- maximum(lw))) rtol = 1e-12
        @test mw isa MapWeights && mw.scale === :log && mw.nmaps == length(ms) && mw.shift == maximum(lw)
        @test mw.log_total_weight ≈ logsumexp(lw) rtol = 1e-12
        @test log_mean_weight(mw) ≈ logsumexp(lw) - log(length(ms)) rtol = 1e-12
        # the unweighted results are those of the same maps unweighted
        hu, _ = mapDataHistograms(WCT)
        @test mean(hs[f]) == mean(hu[f]) && nobs(hs[f]) == nobs(hu[f])
    end

    @testset "adding a constant to every log weight changes only the log total weight, by it" begin
        hs, _, mw = mapDataHistograms(src)
        for c in (1000.0, -1000.0)
            hc, _, mc = mapDataHistograms(withScale(k -> logw(k) + c))
            for ((fa, _, a), (_, _, b)) in zip(everyHist(hs), everyHist(hc))
                fa == "log_map_weight" && continue           # the log weights themselves move by c
                @test weightedMean(a) ≈ weightedMean(b) rtol = 1e-10
                @test effectivesamplesize(a) ≈ effectivesamplesize(b) rtol = 1e-10
                @test totalweight(a) ≈ totalweight(b) rtol = 1e-10
                @test weightedHistogram(a).weights ≈ weightedHistogram(b).weights rtol = 1e-10
            end
            @test mc.log_total_weight ≈ mw.log_total_weight + c rtol = 1e-12
        end
    end

    @testset "log weights too large or small for exp, in any order: one pass" begin
        for (name, lwk) in (("a far larger one late", k -> k == 30 ? 900.0 : k == 31 ? 899.0 : logw(k)),
                            ("rising", k -> 40.0 * k),                  # every map a new largest
                            ("spread", k -> 600.0 * sin(k)))            # exp overflows and underflows
            path = withScale(lwk)
            lb = [m.weight for m in allmaps(path)]
            wb = exp.(lb .- maximum(lb))
            hb, n, mb = mapDataHistograms(path)
            @test n == length(ms)
            @test weightedMean(hb[f]) ≈ sum(wb .* x) / sum(wb) rtol = 1e-10
            @test totalweight(hb[f]) ≈ sum(wb) rtol = 1e-10
            @test effectivesamplesize(hb[f]) ≈ sum(wb)^2 / sum(wb .^ 2) rtol = 1e-10
            @test isfinite(weightedVariance(hb[f]))
            @test mb.log_total_weight ≈ logsumexp(lb) rtol = 1e-12
        end
        # with a burn-in and a map limit, over the maps read
        path = withScale(k -> k == 30 ? 900.0 : logw(k))
        lb = [m.weight for m in allmaps(path)]
        hp, n, mp = mapDataHistograms(path; burn_in = 5, max_maps = 30)
        sel = 6:35
        ws = exp.(lb[sel] .- maximum(lb[sel]))
        @test n == 30
        @test weightedMean(hp[f]) ≈ sum(ws .* x[sel]) / sum(ws) rtol = 1e-12
        @test mp.log_total_weight ≈ logsumexp(lb[sel]) rtol = 1e-12
        @test mp.nmaps == 30
    end

    @testset "a log weight far below the others counts as weight 0, even on the first map" begin
        hz, _ = mapDataHistograms(withScale(k -> k in (1, 7) ? -1e6 : logw(k)))
        keep = [k ∉ (1, 7) for k in eachindex(ms)]
        @test weightedMean(hz[f]) ≈ sum(w[keep] .* x[keep]) / sum(w[keep]) rtol = 1e-12
        @test nobs(hz[f]) == length(ms)
    end

    @testset "a histogram of the log weights themselves" begin
        for lwk in (logw, k -> 600.0 * sin(k), k -> 40.0 * k)     # including ones exp cannot take
            path = withScale(lwk)
            lb = [m.weight for m in allmaps(path)]
            wb = exp.(lb .- maximum(lb))
            hs, _, _ = mapDataHistograms(path; integer = true, bin_range = (0, 1))  # field options don't apply
            h = hs["log_map_weight"]
            @test nobs(h) == length(ms) && datarange(h) == extrema(lb)
            @test mean(h) ≈ sum(lb) / length(lb) rtol = 1e-12
            @test weightedMean(h) ≈ sum(wb .* lb) / sum(wb) rtol = 1e-10
            @test effectivesamplesize(h) ≈ sum(wb)^2 / sum(wb .^ 2) rtol = 1e-10
            @test sum(outofrange(h)) == 0
        end
        # it is written and summarized like a field; an ordinary atlas has none
        histogramFiles(src; compress = false, force = true)
        @test isfile(joinpath(stripAtlasExt(src), "log_map_weight-histogram.csv"))
        @test occursin("log_map_weight:", sprint(show, MIME"text/plain"(), summarizeMapData(src)))
        @test !haskey(first(mapDataHistograms(WCT)), "log_map_weight")
        # a map-data field of that name is an error
        clash = reweighted(logw; param = p -> (p["map weights"] = "logarithmic"; p))
        ms2 = allmaps(clash)
        bad = joinpath(mktempdir(), "clash.jsonl.gz")
        io = smartOpen(clash, "r"); a = openAtlas(io); out = smartOpen(bad, "w")
        newAtlas(out, AtlasHeader("clash", Dict{String,Any}, Dict{String,Any}; weightType = Float64), a.atlasParam)
        for m in ms2
            addMap(out, Map(m.name, m.districting, m.weight, merge(m.data, Dict("log_map_weight" => 1.0))))
        end
        close(out); close(io)
        @test occursin("map-data field \"log_map_weight\"", errorText(() -> mapDataHistograms(bad)))
    end

    @testset "log_weights = true reads an atlas that does not say so" begin
        plain = withScale(logw, nothing)
        hs, _ = mapDataHistograms(src)
        hp, _ = mapDataHistograms(plain; log_weights = true)
        @test weightedMean(hp[f]) == weightedMean(hs[f])
        # without it, the negative weights are an error, as before
        @test occursin("nonnegative", errorText(() -> mapDataHistograms(plain)))
    end

    @testset "extract-map-data writes the log weights as recorded, in log_map_weight" begin
        dir, _ = extractMapData(src; compress = false)
        lines = filter(!isempty, split(wreadtext(joinpath(dir, f * ".csv")), '\n'))
        @test endswith(lines[1], ",log_map_weight")
        @test [parse(Float64, last(split(l, ','))) for l in lines[2:end]] == lw
        @test occursin("**Map weights:** logarithmic", wreadtext(joinpath(dir, "about.md")))
        # an ordinary atlas keeps map_weight and says nothing about it
        d2, _ = extractMapData(withScale(k -> 1.0, nothing); compress = false)
        @test endswith(split(wreadtext(joinpath(d2, f * ".csv")), '\n')[1], ",map_weight")
        @test !occursin("Map weights", wreadtext(joinpath(d2, "about.md")))
    end

    @testset "extract-map-data-histogram: about.md gives the log total weight, each JSON the shift" begin
        histogramFiles(src; compress = false, force = true)
        about = wreadtext(joinpath(stripAtlasExt(src), "about.md"))
        @test occursin("**Map weights:** logarithmic", about)
        _, _, mw = mapDataHistograms(src)
        @test occursin("**Log total weight:** $(mw.log_total_weight)", about)
        @test !occursin("Z_target", about)                       # not an annealed importance sampling atlas
        doc = JSON.parse(wreadtext(joinpath(stripAtlasExt(src), f * "-histogram.json")))
        @test doc["log_weight_shift"] == maximum(lw)
        @test doc["histograms"]["1"]["total_weight"] * exp(doc["log_weight_shift"]) ≈ sum(w) rtol = 1e-10
        ais = withScale(logw; run = "annealed importance sampling CycleWalk")
        histogramFiles(ais; compress = false)
        @test occursin("estimates `log(Z_target/Z_base)`", wreadtext(joinpath(stripAtlasExt(ais), "about.md")))
        # an ordinary atlas: no shift in the JSON
        plain = withScale(k -> 1.0, nothing)
        histogramFiles(plain; compress = false)
        @test !haskey(JSON.parse(wreadtext(joinpath(stripAtlasExt(plain), f * "-histogram.json"))),
                      "log_weight_shift")
    end

    @testset "summarize-map-data weighs by exp(log weight) and says so" begin
        s = summarizeMapData(src)
        @test s.weight_scale === :log
        hs, _ = mapDataHistograms(src)
        out = capture_stdout(() -> show(stdout, MIME"text/plain"(), s))
        @test occursin("Map weights: logarithmic", out)
        @test occursin("weighted mean: $(weightedMean(hs[f]))", out)
        @test s.log_total_weight ≈ logsumexp(lw) rtol = 1e-12
        @test occursin("log total weight: $(s.log_total_weight)", out) && !occursin("Z_target", out)
        ais = summarizeMapData(withScale(logw; run = "annealed importance sampling CycleWalk"))
        @test ais.estimates_log_z
        @test occursin("(estimates log(Z_target/Z_base))", sprint(show, MIME"text/plain"(), ais))
        @test ais.log_z === nothing && !occursin("the run's own estimate", sprint(show, MIME"text/plain"(), ais))
        plain = summarizeMapData(WCT)
        @test plain.weight_scale === :linear && plain.log_total_weight === nothing
        @test !occursin("log total weight", sprint(show, MIME"text/plain"(), plain))
    end

    @testset "an annealed SMC atlas's recorded logZ is shown, and its log mean weight is not an estimate" begin
        smc = withScale(k -> 0.0; run = "annealed SMC CycleWalk", logZ = -12.25)
        @test openAtlas(recordedLogZ, smc) == -12.25
        @test openAtlas(recordedLogZ, WCT) === nothing
        s = summarizeMapData(smc)
        @test s.log_z == -12.25 && !s.estimates_log_z
        out = sprint(show, MIME"text/plain"(), s)
        @test occursin("log(Z_target/Z_base): -12.25   (the run's own estimate, \"chain.logZ\")", out)
        @test !occursin("(estimates log(Z_target/Z_base))", out)
        histogramFiles(smc; compress = false)
        about = wreadtext(joinpath(stripAtlasExt(smc), "about.md"))
        @test occursin("**log(Z_target/Z_base):** -12.25, the run's own estimate", about)
    end

    @testset "assignmentMatrix gives the recorded weights and their scale" begin
        r = assignmentMatrix(src)
        @test r.weights == lw && r.weightScale === :log
        @test assignmentMatrix(WCT).weightScale === :linear
    end
end
