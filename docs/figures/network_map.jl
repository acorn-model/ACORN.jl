# Draws docs/assets/network_map.png: the buses, branches and HVDC links of the example run's network, by zone, with the
# neighbors and the ties to Québec.
# From the repository root:
#
#     julia --project=docs docs/figures/network_map.jl
#
# Reads bus_config.csv, branch_config.csv and hvdc_config.csv in runs/test_run/config/grid, and the state's outline in
# docs/figures/ny_outline.csv (make_outline.jl). The zones' colors are Paul Tol's "muted" palette with two grays added.
# Each zone also has its own marker and its letter on the map, so that the zones can be told apart without the colors.

# CSV and DataFrames load from the repository's environment, as in docs/make.jl
pushfirst!(LOAD_PATH, normpath(joinpath(@__DIR__, "..", "..")))

using CairoMakie
using CSV
using DataFrames

const ROOT = normpath(joinpath(@__DIR__, "..", ".."))
const GRID = joinpath(ROOT, "runs", "test_run", "config", "grid")

# Each zone's color, marker, and where its letter goes (longitude, latitude)
const ZONES = [
    ("A", "#332288", :circle, (-79.55, 42.55)), ("B", "#88CCEE", :rect, (-77.75, 43.55)),
    ("C", "#44AA99", :utriangle, (-76.7, 42.75)), ("D", "#117733", :diamond, (-74.0, 44.95)),
    ("E", "#999933", :dtriangle, (-75.55, 43.75)), ("F", "#DDCC77", :cross, (-73.35, 43.0)),
    ("G", "#CC6677", :xcross, (-74.55, 41.5)), ("H", "#882255", :ltriangle, (-73.45, 41.38)),
    ("I", "#AA4499", :rtriangle, (-73.5, 41.08)), ("J", "#000000", :hexagon, (-74.05, 40.75)),
    ("K", "#666666", :pentagon, (-72.95, 40.6)),
]
const NEIGHBOR_COLOR, HVDC_COLOR = "#BBBBBB", "#D55E00"
# Where each neighbor's name goes, and the name
const NEIGHBORS = [
    ((-79.6, 43.75), "Ontario\n(IESO)"), ((-75.75, 45.25), "Ontario\n(IESO)"),
    ((-72.2, 42.05), "New England\n(ISO-NE)"), ((-75.45, 40.3), "PJM East"), ((-77.6, 41.25), "PJM Rest"),
]
# The buses of the two fixed-price ties to Québec: where the tie's arrow ends, and where its label goes
const QUEBEC = [
    (48, (-73.95, 45.15), (-73.2, 45.4), "Hydro-Québec\n(Châteauguay)"),
    (81, (-73.83, 40.22), (-73.9, 39.95), "Hydro-Québec\n(CHPE)"),
]

table(path...) = CSV.read(joinpath(path...), DataFrame)

bus = Dict(r.busIdx => (at=Point2f(r.xcoord, r.ycoord), zone=String(r.zone))
           for r in eachrow(table(GRID, "bus_config.csv")))
in_ny(b) = b.zone in first.(ZONES)

fig = Figure(size=(1000, 640), fontsize=14)
# 1.33 = 1 / cos(41.5 degrees): equal distances east-west and north-south at New York's latitude
ax = Axis(fig[1, 1]; xlabel="Longitude (°E)", ylabel="Latitude (°N)", limits=(-80.3, -71.5, 39.7, 45.7),
          aspect=(80.3 - 71.5) / (1.33 * (45.7 - 39.7)), xticks=-80:-72, yticks=40:45, xgridvisible=false,
          ygridvisible=false, topspinevisible=false, rightspinevisible=false)
for part in groupby(table(@__DIR__, "ny_outline.csv"), :part)
    poly!(ax, Point2f.(part.lon, part.lat); color="#F4F4F4", strokecolor="#AAAAAA", strokewidth=1)
end

# The lines: the ones to or within a neighbor, within a zone, and between zones
const LINES = (external=(color="#888888", linewidth=1.2, linestyle=:dot), within=(color="#333333", linewidth=1),
               between=(color="#333333", linewidth=2.2))
for r in eachrow(table(GRID, "branch_config.csv"))
    a, b = bus[r.from], bus[r.to]
    kind = !(in_ny(a) && in_ny(b)) ? :external : a.zone == b.zone ? :within : :between
    lines!(ax, [a.at, b.at]; LINES[kind]...)
end
const HVDC = (color=HVDC_COLOR, linewidth=2.4, linestyle=:dash)
for r in eachrow(table(GRID, "hvdc_config.csv"))
    lines!(ax, [bus[r.from_bus].at, bus[r.to_bus].at]; HVDC...)
end
for (number, tip, _, _) in QUEBEC
    from, to = bus[number].at, Point2f(tip)
    lines!(ax, [from, to]; HVDC...)
    # the arrow's head, turned from pointing up to the tie's direction on the page
    dx, dy = (to[1] - from[1]) / 1.33, to[2] - from[2]
    scatter!(ax, [to]; marker=:utriangle, markersize=13, color=HVDC_COLOR, rotation=atan(dy, dx) - pi / 2)
end

for (zone, color, marker, _) in ZONES
    scatter!(ax, [b.at for b in values(bus) if b.zone == zone]; color, marker, markersize=16, strokecolor="#333333",
             strokewidth=0.7)
end
scatter!(ax, [b.at for b in values(bus) if !in_ny(b)]; color=NEIGHBOR_COLOR, marker=:rect, markersize=14,
         strokecolor="#555555", strokewidth=1)
for (zone, _, _, at) in ZONES
    text!(ax, at; text=zone, align=(:center, :center), fontsize=20, font=:bold, color="#222222", glowwidth=4,
          glowcolor=:white)
end
for (at, name) in [NEIGHBORS; [(at, name) for (_, _, at, name) in QUEBEC]]
    text!(ax, at; text=name, align=(:center, :center), fontsize=14, color="#444444")
end

markers = [MarkerElement(; color, marker, markersize=14, strokecolor="#333333", strokewidth=0.7)
           for (_, color, marker, _) in ZONES]
push!(markers, MarkerElement(; color=NEIGHBOR_COLOR, marker=:rect, markersize=13, strokecolor="#555555", strokewidth=1))
styles = [LineElement(; LINES.between...), LineElement(; LINES.within...), LineElement(; LINES.external...),
          LineElement(; HVDC...)]
Legend(fig[1, 2], [markers; styles],
       [["Zone $(first(z))" for z in ZONES]; "Neighbor's bus"; "Line between zones"; "Line within a zone";
        "Line to or within a neighbor"; "HVDC link or tie to Québec"]; framevisible=false)
save(joinpath(ROOT, "docs", "assets", "network_map.png"), fig; px_per_unit=1.5)
