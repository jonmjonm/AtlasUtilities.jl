# The external programs the library runs, ffmpeg (the movie) and 7-Zip (a zipped shapefile). Each comes from a JLL
# package: a prebuilt binary that Pkg downloads with the package, so nothing has to be installed on the machine.
#
# The JLLs are loaded when first needed, not with the package: FFMPEG_jll brings about 30 library packages that take
# about half a second to load, which a user who never makes a movie should not wait for. They are ordinary
# dependencies (listed in Project.toml, installed and precompiled by Pkg); only the `using` is delayed. p7zip_jll is
# a standard library, shipped with Julia, so it is never downloaded.

"The JLL package `name` (`:FFMPEG_jll`, `:p7zip_jll`), loaded now."
loadJLL(name::Symbol) = Base.require(@__MODULE__, name)

"""
    ffmpegProgram(ffmpeg = nothing; caller = "writeAtlasMovie") -> Cmd

The command that runs ffmpeg. With `ffmpeg = nothing`, the ffmpeg of FFMPEG_jll, whose `Cmd` also holds the library
paths it needs. Given a name or path (`"ffmpeg"`, `"/opt/local/bin/ffmpeg"`), that program, found on the `PATH`
when it is a bare name: an ffmpeg of your own, such as one built with other codecs.
"""
function ffmpegProgram(ffmpeg::Union{Nothing,AbstractString} = nothing; caller::AbstractString = "writeAtlasMovie")
    if ffmpeg === nothing
        jll = loadJLL(:FFMPEG_jll)
        Base.invokelatest(jll.is_available) ||
            error("$caller: FFMPEG_jll has no ffmpeg for this platform; give your own with ffmpeg = \"path\".")
        return Base.invokelatest(jll.ffmpeg)
    end
    program = Sys.which(ffmpeg)
    program === nothing && error("$caller: the ffmpeg \"$ffmpeg\" was not found; check the name or path, or leave " *
                                 "ffmpeg = nothing to use the one that comes with AtlasUtilities.")
    return `$program`
end

"""
    p7zipProgram() -> Cmd

The command that runs `7z` (7-Zip), from p7zip_jll, the standard library Pkg itself uses to unpack downloads.
"""
function p7zipProgram()
    jll = loadJLL(:p7zip_jll)
    Base.invokelatest(jll.is_available) ||
        error("p7zip_jll has no 7z for this platform; unzip the shapefile yourself and give the .shp.")
    return Base.invokelatest(jll.p7zip)
end
