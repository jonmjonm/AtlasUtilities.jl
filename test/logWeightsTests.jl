# Log map weights: an atlas whose "map weights" parameter is "logarithmic" records each map's natural-log weight
# (CycleWalk's annealed importance sampling and annealed SMC). The weighted results are those of the weights
# exp(logw), for any constant added to every log weight; `log_weights = true` reads an atlas that does not say so.
# Uses the helpers of weightsTests.jl (`reweighted`, `allmaps`, `wreadtext`, `everyHist`, `WCT`).

using Test
using AtlasIO
using StreamHistogram
using AtlasUtilities: mapDataHistograms, extractMapData, summarizeMapData, assignmentMatrix, mapWeightScale,
                      stripAtlasExt, LOG_SHIFT_HEADROOM

"`reweighted`, with the atlas parameter `\"map weights\" => value` (none when `value === nothing`)."
withScale(weightOf, value = "logarithmic") =
    reweighted(weightOf; param = p -> (value === nothing || (p["map weights"] = value); p))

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
        hs, nmaps = mapDataHistograms(src)
        @test nmaps == length(ms) && any(<(0), lw)
        μ = sum(w .* x) / sum(w)
        @test weightedMean(hs[f]) ≈ μ rtol = 1e-12
        @test weightedVariance(hs[f]) ≈ sum(w .* (x .- μ) .^ 2) / sum(w) rtol = 1e-10
        @test effectivesamplesize(hs[f]) ≈ sum(w)^2 / sum(w .^ 2) rtol = 1e-12
        # the shift is the first map's log weight
        @test totalweight(hs[f]) ≈ sum(exp.(lw .- lw[1])) rtol = 1e-12
        # the unweighted results are those of the same maps unweighted
        hu, _ = mapDataHistograms(WCT)
        @test mean(hs[f]) == mean(hu[f]) && nobs(hs[f]) == nobs(hu[f])
    end

    @testset "adding a constant to every log weight changes nothing but the total weight" begin
        hs, _ = mapDataHistograms(src)
        for c in (1000.0, -1000.0)
            hc, _ = mapDataHistograms(withScale(k -> logw(k) + c))
            for ((_, _, a), (_, _, b)) in zip(everyHist(hs), everyHist(hc))
                @test weightedMean(a) ≈ weightedMean(b) rtol = 1e-10
                @test effectivesamplesize(a) ≈ effectivesamplesize(b) rtol = 1e-10
                @test weightedHistogram(a).weights ≈ weightedHistogram(b).weights rtol = 1e-10
            end
        end
    end

    @testset "a later log weight far above the first's: the run starts over with the largest" begin
        jump(k) = k == 30 ? 5 * LOG_SHIFT_HEADROOM : k == 31 ? 5 * LOG_SHIFT_HEADROOM - 1 : logw(k)
        path = withScale(jump)
        lb = [m.weight for m in allmaps(path)]
        wb = exp.(lb .- maximum(lb))
        hb, n = mapDataHistograms(path)
        @test n == length(ms)
        @test weightedMean(hb[f]) ≈ sum(wb .* x) / sum(wb) rtol = 1e-12
        @test totalweight(hb[f]) ≈ sum(wb) rtol = 1e-12                # shifted by the largest
        @test effectivesamplesize(hb[f]) ≈ sum(wb)^2 / sum(wb .^ 2) rtol = 1e-12
        @test isfinite(weightedVariance(hb[f]))
        # with a burn-in and a map limit, the shift is the largest among the maps read
        hp, n = mapDataHistograms(path; burn_in = 5, max_maps = 30)
        sel = 6:35
        ws = exp.(lb[sel] .- maximum(lb[sel]))
        @test n == 30
        @test weightedMean(hp[f]) ≈ sum(ws .* x[sel]) / sum(ws) rtol = 1e-12
    end

    @testset "a log weight far below the others counts as weight 0, even on the first map" begin
        hz, _ = mapDataHistograms(withScale(k -> k in (1, 7) ? -1e6 : logw(k)))
        keep = [k ∉ (1, 7) for k in eachindex(ms)]
        @test weightedMean(hz[f]) ≈ sum(w[keep] .* x[keep]) / sum(w[keep]) rtol = 1e-12
        @test nobs(hz[f]) == length(ms)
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

    @testset "extract-map-data-histogram's about.md says the weights are log weights" begin
        histogramFiles(src; compress = false, force = true)
        @test occursin("**Map weights:** logarithmic", wreadtext(joinpath(stripAtlasExt(src), "about.md")))
    end

    @testset "summarize-map-data weighs by exp(log weight) and says so" begin
        s = summarizeMapData(src)
        @test s.weight_scale === :log
        hs, _ = mapDataHistograms(src)
        out = capture_stdout(() -> show(stdout, MIME"text/plain"(), s))
        @test occursin("Map weights: logarithmic", out)
        @test occursin("weighted mean: $(weightedMean(hs[f]))", out)
        @test summarizeMapData(WCT).weight_scale === :linear
    end

    @testset "assignmentMatrix gives the recorded weights and their scale" begin
        r = assignmentMatrix(src)
        @test r.weights == lw && r.weightScale === :log
        @test assignmentMatrix(WCT).weightScale === :linear
    end
end
