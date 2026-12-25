# Writes docs/figures/ny_outline.csv, New York State's outline, from the US Census Bureau's cartographic boundary file
# of the states at 1:20,000,000 (cb_2018_us_state_20m, public domain):
# https://www2.census.gov/geo/tiger/GENZ2018/shp/cb_2018_us_state_20m.zip
#
#     julia docs/figures/make_outline.jl <folder with the unzipped shapefile>
#
# The CSV has a row for each vertex: part (a polygon of the state: the mainland, Long Island, ...), lon and lat.
# Shapefile.jl is not in the documentation's environment, so the script installs it in a temporary one.

using Pkg
Pkg.activate(; temp=true)
Pkg.add(name="Shapefile", version="0.13")

import Shapefile
using Printf

length(ARGS) == 1 || error("usage: julia docs/figures/make_outline.jl <folder with the unzipped shapefile>")
states = Shapefile.Table(joinpath(only(ARGS), "cb_2018_us_state_20m.shp"))
outline = Shapefile.shapes(states)[findfirst(==("NY"), states.STUSPS)]
starts = [outline.parts; length(outline.points)]   # each part's first vertex, counted from 0

open(joinpath(@__DIR__, "ny_outline.csv"), "w") do io
    println(io, "part,lon,lat")
    for part in 1:(length(starts) - 1), vertex in outline.points[(starts[part] + 1):starts[part + 1]]
        @printf(io, "%d,%.4f,%.4f\n", part - 1, vertex.x, vertex.y)
    end
end
