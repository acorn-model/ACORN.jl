# Plots the hourly net flow between zones for one week of a run, as a heatmap with a row for each pair of zones that
# lines join. A second panel shows the unserved load by zone when there is any in those hours. From the repository root:
#
#     julia --project=docs scripts/plot_zone_flows.jl [--start <yyyy-mm-dd>] [--days <n>] [--out <file>] <year folder>
#
# The plot uses CairoMakie, which the documentation's environment has and ACORN's does not. Before the first plot:
#
#     julia --project=docs -e 'using Pkg; Pkg.instantiate()'
#
# By default the week is the seven days around the hour of New York's highest load, and the file is zone_flows.png.
# --start gives the first day in the results' 2019 dates. The file's ending sets its format: .png, .pdf or .svg.

# ACORN and its dependencies load from the repository's environment, as in docs/make.jl
pushfirst!(LOAD_PATH, normpath(joinpath(@__DIR__, "..")))

import ACORN
import CSV
import NCDatasets
using CairoMakie
using DataFrames
using Dates

const USAGE = "usage: julia --project=docs scripts/plot_zone_flows.jl [--start <yyyy-mm-dd>] [--days <n>] " *
              "[--out <file>] <year folder>"

# Colors that readers with color blindness can tell apart (Wong, 2011, doi 10.1038/nmeth.1618), then line styles
const COLORS = ["#0072b2", "#d55e00", "#009e73", "#cc79a7", "#e69f00", "#56b4e9", "#000000"]
const STYLES = [:solid, :dash, :dot]

function parse_args(args)
    options, dirs = Dict("--days" => "7", "--out" => "zone_flows.png"), String[]
    i = 1
    while i <= length(args)
        if args[i] in ("--start", "--days", "--out")
            i < length(args) || error("$(args[i]) needs a value\n$USAGE")
            options[args[i]] = args[i + 1]
            i += 2
        elseif startswith(args[i], "--")
            error("unknown option $(args[i])\n$USAGE")
        else
            push!(dirs, args[i])
            i += 1
        end
    end
    length(dirs) == 1 || error(USAGE)
    days = something(tryparse(Int, options["--days"]), 0)
    days > 0 || error("--days must be a whole number above 0, not $(options["--days"])\n$USAGE")
    start = haskey(options, "--start") ? DateTime(options["--start"]) : nothing
    return only(dirs), start, days, options["--out"]
end

# The hours to plot: `days` days from `start`, or around the highest load, within the hours of the run
function window(times, load, start, days)
    n = min(24 * days, length(times))
    first_hour = start === nothing ? argmax(load) - 12 * days : findfirst(>=(start), times)
    first_hour === nothing && error("the run ends before $start")
    return range(clamp(first_hour, 1, length(times) - n + 1); length=n)
end

dir, start, days, out = parse_args(ARGS)
ny, load, unserved, places, times = NCDatasets.NCDataset(joinpath(dir, "zonal.nc")) do ds
    zones, in_ny = String.(ds["zone"][:]), ds["zone_in_new_york"][:] .== 1
    # unserved load by zone, then what the model did not place in a zone
    unserved = hcat(permutedims(ds["unserved_mw"][:, :]), ds["reference_bus_unserved_mw"][:])
    zones[in_ny], vec(sum(ds["load_mw"][in_ny, :]; dims=1)), unserved, [zones; "reference bus"], collect(ds["time"][:])
end
flows = CSV.read(joinpath(dir, "zone_flows.csv"), DataFrame)
flows.DateTime == times || error("$dir: the hours of zone_flows.csv are not zonal.nc's")

hours = window(times, load, start, days)
# The pairs inside New York first, each group in alphabetical order
inside(pair) = issubset(split(pair, "->"), ny)
pairs = sort(names(flows, Not(:DateTime)); by=p -> (!inside(p), p))
net = Matrix(flows[hours, pairs]) ./ 1000
shedding = [k for k in eachindex(places) if maximum(unserved[hours, k]) > ACORN.PENALTY_TOL_MW]

midnights = [i for (i, h) in enumerate(hours) if hour(times[h]) == 0]
ticks = (midnights .- 1, [Dates.format(times[hours[i]], "u d") for i in midnights])
fig = Figure(size=(1000, 120 + 24 * length(pairs) + (isempty(shedding) ? 0 : 200)))
ax = Axis(fig[1, 1]; title="Net flow between zones", ylabel="Zone pair", xlabel="Day (ticks at 00:00 UTC)",
          xticks=ticks, yticks=(eachindex(pairs), replace.(pairs, "->" => " to ")), yreversed=true)
limit = max(maximum(abs, net), 1e-3)
map = heatmap!(ax, 0:length(hours), 0.5:(length(pairs) + 0.5), net; colormap=Reverse(:PuOr),
               colorrange=(-limit, limit))
Colorbar(fig[1, 2], map; label="Net flow, from the first zone to the second (GW)")
if !isempty(shedding)
    ax.xlabelvisible = false
    below = Axis(fig[2, 1]; title="Unserved load", ylabel="Unserved load (MW)", xlabel="Day (ticks at 00:00 UTC)",
                 xticks=ticks, limits=(0, length(hours), 0, nothing))
    for (i, k) in enumerate(shedding)
        lines!(below, 0.5:1:length(hours), unserved[hours, k]; label=places[k], color=COLORS[mod1(i, length(COLORS))],
               linestyle=STYLES[mod1(cld(i, length(COLORS)), length(STYLES))], linewidth=2)
    end
    Legend(fig[2, 2], below; framevisible=false)
    rowsize!(fig.layout, 2, 150)
end
save(out, fig)
println("wrote $out: $(length(pairs)) pairs of zones, $(length(hours)) hours from $(times[first(hours)]) UTC")
