"""
    AtlasUtilitiesShapefileExt

Reading a shapefile for `loadViewerGeometry`, loaded by `using Shapefile`.
"""
module AtlasUtilitiesShapefileExt

import AtlasUtilities
using AtlasUtilities: findCountyColumn, noSuchColumn, jsonKeyString
using Shapefile

"""Run `f` on the `.shp` file of `path`: `path` itself, or the one inside the `.zip` `path`, unzipped (with the
`7z` of p7zip_jll) to a temporary directory that is removed afterwards."""
function withShp(f, path::AbstractString)
    endswith(lowercase(path), ".shp") && return f(String(path))
    endswith(lowercase(path), ".zip") ||
        error("loadViewerGeometry: \"$path\" is not a .json graph, a .shp file or a .zip holding one.")
    mktempdir() do dir
        # x: extract with paths; -y: answer yes (overwrite); -bso0 -bsp0: no output or progress (errors still go to stderr)
        run(`$(AtlasUtilities.p7zipProgram()) x -y -bso0 -bsp0 -o$dir $path`)
        found = [joinpath(root, file) for (root, _, files) in walkdir(dir) for file in files
                 if endswith(lowercase(file), ".shp") && !startswith(file, "._")]
        length(found) == 1 ||
            error("loadViewerGeometry: \"$path\" holds $(length(found)) .shp files; expected one.")
        f(only(found))
    end
end

"Whether the `.prj` file beside `shp` says the coordinates are longitude and latitude."
function isGeographic(shp::AbstractString)
    prj = shp[1:(end - 4)] * ".prj"
    return isfile(prj) && startswith(uppercase(lstrip(read(prj, String))), "GEOG")
end

"The rings of a polygon record as `(x, y)` points (none for an empty record)."
function recordRings(shape)
    (shape === missing || shape === nothing) && return Vector{NTuple{2,Float64}}[]
    hasproperty(shape, :parts) && hasproperty(shape, :points) ||
        error("loadViewerGeometry: the shapefile holds $(nameof(typeof(shape))) records, not polygons.")
    starts = [Int.(shape.parts); length(shape.points)]
    return [[(Float64(p.x), Float64(p.y)) for p in @view shape.points[(starts[k] + 1):starts[k + 1]]]
            for k in 1:(length(starts) - 1)]
end

value(v) = v === missing ? "" : String(strip(jsonKeyString(v)))

function AtlasUtilities.shapefileRows(path::String, columns::Vector{String}, county_column)
    withShp(path) do shp
        table = Shapefile.Table(shp)
        available = [String(c) for c in propertynames(table) if c !== :geometry]
        for c in columns
            c in available || noSuchColumn("key", c, available, path)
        end
        countyColumn = findCountyColumn(county_column, available, path)
        column(name) = [value(v) for v in getproperty(table, Symbol(name))]
        keyValues = map(column, columns)
        rowKeys = [String[kv[i] for kv in keyValues] for i in eachindex(keyValues[1])]
        county = countyColumn === nothing ? nothing : column(countyColumn)
        rings = [recordRings(s) for s in Shapefile.shapes(table)]
        return rowKeys, county, rings, isGeographic(shp)
    end
end

end # module
