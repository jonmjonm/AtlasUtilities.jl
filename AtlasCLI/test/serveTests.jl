# `mapatlas view --serve` runs until Ctrl-C, so it is run as a process of its own.
using Downloads

@testset "view --serve: an address, answers, and Ctrl-C" begin
    atlas = joinpath(REPO, "examples", "cycleWalk_ct_slice.jsonl.gz")
    shapes = joinpath(REPO, "Data", "shapefile_CT.zip")
    code = "using AtlasCLI; exit(AtlasCLI.command_main(ARGS))"
    args = ["view", atlas, "--geo", shapes, "--key", "NAME", "--serve"]
    cmd = `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code -- $args`
    out = Pipe()
    process = run(pipeline(ignorestatus(cmd); stdout = out, stderr = stderr); wait = false)
    close(out.in)
    watchdog = Timer(_ -> kill(process, Base.SIGKILL), 300)
    try
        first = readline(out)
        m = match(r"^serving cycleWalk_ct_slice.jsonl.gz at (http://127.0.0.1:\d+)/\?(t=\w+)$", first)
        @test m !== nothing
        if m !== nothing
            line = readline(out)
            startswith(line, "from your own computer") && (line = readline(out))    # over ssh
            @test occursin(r"^reading with \d+ threads?; Ctrl-C to stop$", line)
            body = IOBuffer()
            Downloads.request("$(m[1])/status?$(m[2])"; output = body, timeout = 60)
            @test occursin("\"fields\"", String(take!(body)))
            if !Sys.iswindows()
                kill(process, Base.SIGINT)                     # Ctrl-C ends it, saying nothing more
                @test read(out, String) == ""
                wait(process)
                @test process.termsignal == Base.SIGINT
            end
        end
    finally
        close(watchdog)
        process_running(process) && kill(process, Base.SIGKILL)
    end
end
