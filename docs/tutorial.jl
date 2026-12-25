# # Tutorial: a week of the example system
#
# ACORN simulates the hourly operation of New York's power grid. This tutorial runs one week of the example that
# comes with the repository, reads the results, then adds a new load in two places and compares the runs.
#
# You will:
#
# - look at the example system and its weather;
# - set the options and check the run;
# - run a week, and read the generation, storage, flows, imports, curtailment and prices;
# - add a new load, a data center, upstate and then on Long Island, and compare.
#
# The tutorial simulates the week five times. The first run takes two to three minutes on a laptop, most of it
# Julia compiling the model, and the other four about half a minute each.
#
#md # You can [download this page as a notebook](tutorial.ipynb) and run it yourself.
#
# ## Setup
#
# Install ACORN.jl as the README describes. The plots use CairoMakie, which is not one of ACORN's dependencies, so
# add it to your default environment once:
#
# ```
# julia -e 'using Pkg; Pkg.add("CairoMakie")'
# ```
#
# Then start Julia in the repository root with `julia --project=.` (a notebook started in the repository does the
# same) and load the packages.

import ACORN, CSV, JSON, NCDatasets
using CairoMakie, DataFrames, Dates, Statistics
set_theme!(fontsize=13, size=(760, 380), Axis=(xgridvisible=false, ygridvisible=false))
CairoMakie.activate!(type="png", px_per_unit=2) #md
CairoMakie.activate!(type="png", px_per_unit=1) #nb

# The example is the run folder `runs/test_run`. Its hourly series are in `time_series/historical`, for one weather
# year, 1983.

repo = pkgdir(ACORN)
run_dir = joinpath(repo, "runs", "test_run")
series_dir = joinpath(repo, "time_series", "historical")
year = 1983
filter(endswith(".csv"), readdir(joinpath(run_dir, "config", "gen")))

# ## The example system
#
# ### Zones and network
#
# ACORN divides New York into NYISO's eleven load zones, A to K.

zone_names = ["A" => "West", "B" => "Genesee", "C" => "Central", "D" => "North", "E" => "Mohawk Valley",
              "F" => "Capital", "G" => "Hudson Valley", "H" => "Millwood", "I" => "Dunwoodie",
              "J" => "New York City", "K" => "Long Island"]
ny_zones = first.(zone_names)
DataFrame(zone=ny_zones, name=last.(zone_names))

# The network has 46 buses in New York and 11 in the neighboring systems. The map below draws each bus at its
# coordinates and each line or transformer as a segment. The network is a reduced one: it stands for the main
# transmission paths, not for every line. Among the neighbors, IESO is Ontario's system and ISONE is New
# England's.

table(parts...) = CSV.read(joinpath(run_dir, "config", parts...), DataFrame)
buses = table("grid", "bus_config.csv")
branches = table("grid", "branch_config.csv")
in_ny = in.(buses.zone, Ref(ny_zones))
spot = Dict(b.busIdx => Point2f(b.xcoord, b.ycoord) for b in eachrow(buses))

fig = Figure(size=(760, 520))
ax = Axis(fig[1, 1]; xlabel="Longitude (°E)", ylabel="Latitude (°N)", aspect=DataAspect())
linesegments!(ax, [spot[b] for r in eachrow(branches) for b in (r.from, r.to)]; color=(:black, 0.35), linewidth=1)
scatter!(ax, buses.xcoord[in_ny], buses.ycoord[in_ny]; color="#0072b2", markersize=9, label="Bus in New York")
scatter!(ax, buses.xcoord[.!in_ny], buses.ycoord[.!in_ny]; color=:white, strokecolor=:black, strokewidth=1,
         marker=:rect, markersize=9, label="Bus in a neighboring system")
for z in unique(buses.zone)
    here = buses.zone .== z
    text!(ax, mean(buses.xcoord[here]), mean(buses.ycoord[here]); text=replace(z, "_" => " "), font=:bold,
          fontsize=15, align=(:center, :bottom), offset=(0, 4))
end
axislegend(ax; position=:lt)
fig

# Each zone's name sits at the middle of its buses. The example leaves the neighbors' buses out of the
# simulation. It trades with the neighbors at a fixed price instead, up to a limit on each tie.

ties = table("grid", "external_interconnects.csv")
ties[:, [:name, :bus_id, :interface, :if_min_mw, :if_max_mw]]

# `interface` names the neighbor: New England (`NEISO` in this table), Ontario (`IESO`), PJM and Hydro-Québec
# (`HQ`). The
# last two columns are the largest export and import in MW. The run replaces some of them with NYISO's planning
# limits, as [Options](options.md) describes under `tie_limits`.
#
# ### Generators and storage
#
# Each kind of unit has a table in `config/gen`. This adds up their capacity by zone.

function fleet(type, file, column; rows=Returns(true))
    units = filter(rows, table("gen", file))
    return DataFrame(type=type, zone=String.(units.zone), mw=Float64.(units[!, column]))
end
units = vcat(
    fleet("Nuclear", "nuclear_config.csv", :Pmax),
    fleet("Hydrogen", "hydrogen_config.csv", :pmax),
    fleet("Fossil fuel", "thermal_config.csv", :Pmax),
    fleet("Large hydro", "hydro_config.csv", :Pmax; rows=r -> !r.is_small),
    fleet("Small hydro", "hydro_config.csv", :Pmax; rows=r -> r.is_small),
    fleet("Onshore wind", "wind_config.csv", :Pmax; rows=r -> r.technology == "onshore_wind"),
    fleet("Offshore wind", "wind_config.csv", :Pmax; rows=r -> r.technology == "offshore_wind"),
    fleet("Utility solar", "solar_upv_config.csv", :Pmax),
    fleet("Distributed solar", "solar_dpv_config.csv", :Pmax),
    fleet("Battery", "storage_config.csv", :EndCap),
    fleet("Pumped hydro", "pumped_config.csv", :power_mw))
capacity = combine(groupby(units, [:type, :zone]), :mw => (x -> round(Int, sum(x))) => :mw)
by_zone = unstack(capacity, :type, :zone, :mw; fill=0)
by_zone = select(by_zone, :type, intersect(ny_zones, names(by_zone)))
by_zone.total = sum.(eachrow(by_zone[:, 2:end]))
by_zone

# The table is in MW; zones H and I have no units. This is not today's fleet. It is a possible future New York
# with no fossil-fueled units: `thermal_config.csv` has no rows, so "Fossil fuel" does not appear.
#
# - Wind and solar make up 44 GW: 23.8 GW of utility solar, mostly upstate, 9.0 GW of distributed solar, 5.3 GW of
#   onshore wind and 6.0 GW of offshore wind, all of it connected in New York City.
# - Nuclear is 7.2 GW. That is the four upstate units operating in 2025 and 3.8 GW of new units in the Hudson
#   Valley and on Long Island.
# - Hydrogen-burning units, 9.4 GW in New York City and on Long Island, are the only units that burn a fuel.
# - Batteries can discharge 10.1 GW, more than half of it in New York City, and pumped hydro 1.4 GW.

totals = combine(groupby(units, :type), :mw => (x -> sum(x) / 1000) => :gw)
sort!(totals, :gw)
fig = Figure(size=(760, 360))
ax = Axis(fig[1, 1]; xlabel="Capacity (GW)", yticks=(1:nrow(totals), totals.type))
barplot!(ax, 1:nrow(totals), totals.gw; direction=:x, color="#0072b2")
fig

# ### Load, wind and solar in the week
#
# The tutorial simulates the seven days from 22 March. The load is the sum of four hourly series by zone: a
# baseline (`base`), the load that heat pumps add in homes (`res`) and in commercial buildings (`com`), and the
# charging of electric vehicles (`ev`). The option `load_scaling` multiplies each by a factor.
# [Inputs](inputs.md) says what a factor of 1 means for each series.

settings = JSON.parsefile(joinpath(run_dir, "simulation.json"))
settings["load_scaling"]

#-

first_day, days = 81, 7                       # day 81 of the year is 22 March
hours = (first_day - 1) * 24 .+ (1:(24 * days))
series(name) = CSV.read(joinpath(series_dir, "$(name)_$(year).csv"), DataFrame)[hours, 2:end]
load_files = ["base" => "load_baseline", "res" => "load_resstock", "com" => "load_comstock", "ev" => "load_ev"]
load_gw = sum(settings["load_scaling"][k] .* sum.(eachrow(series(f))) for (k, f) in load_files) ./ 1000;

# The wind and solar series give each unit's output as a fraction of its capacity, in a column named after the
# unit.

function available_gw(series_name, file)
    cf, units = series(series_name), table("gen", file)
    return sum(cf[!, u.Name] .* u.Pmax for u in eachrow(units)) ./ 1000
end
wind_gw = available_gw("wind", "wind_config.csv")
solar_gw = available_gw("solar", "solar_upv_config.csv") .+ available_gw("solar", "solar_dpv_config.csv");

# Every plot of the week shares one time axis. The model stamps its hours in UTC and with the year 2019, whatever
# the weather year, so local noon in New York falls at about 17:00 on the axis.

day_ticks = (0:24:(24 * days), [Dates.format(Date(2019, 1, 1) + Day(first_day - 1 + d), "d u") for d in 0:days])
week_axis(where; kwargs...) = Axis(where; xticks=day_ticks, xlabel="Day (ticks at 00:00 UTC)",
                                   limits=(0, 24 * days, nothing, nothing), kwargs...)
t = 0.5:1:(24 * days)

fig = Figure()
ax = week_axis(fig[1, 1]; ylabel="Power (GW)")
lines!(ax, t, load_gw; color=:black, linewidth=2, label="Load")
lines!(ax, t, wind_gw; color="#0072b2", linewidth=2, label="Wind available")
lines!(ax, t, solar_gw; color="#e69f00", linewidth=2, linestyle=:dash, label="Solar available")
Legend(fig[1, 2], ax; framevisible=false)
fig

# The load stays between 14 and 25 GW. Solar output peaks above 20 GW on the first five days, more than the whole
# load at midday. Wind is near 10 GW on the first two days. After that it averages about 5 GW, and it falls close
# to zero on the evening of 26 March.
#
# The model has to store or export the midday surplus, or curtail it. At night, when there is no solar, it has
# nuclear, wind, hydro, storage, imports and the hydrogen units to cover the load.
#
# ## Choose the options
#
# A run's options are the keys of its `simulation.json`. A call can replace any of them with a keyword. The
# tutorial uses the same four for every run.

week = (solver="highs",           # the open-source solver; the default, Gurobi, needs a license
        start_step=first_day,     # the first day to simulate
        max_steps=days,           # the number of days
        price_duals=true);        # also record prices

# The example solves one optimization per day (`interval`, 24 hours), each looking 48 hours ahead (`horizon`), and
# keeps the first 24 hours of each. So a step is a day, and `start_step` and `max_steps` pick the week.
#
# `ACORN.check_run` checks the options and looks for every input file the run reads, without running anything.

ACORN.check_run(run_dir, year; week...)

# `check_run` stops on a key that is not an option, which catches a misspelling before a long run starts.

try
    ACORN.check_run(run_dir, year; max_step=7)
catch e
    println(e.msg)
end

# `ACORN.read_options` returns every option with its value, the defaults included.

chosen = ACORN.read_options(merge(settings, Dict(string(k) => v for (k, v) in pairs(week))))
[k => chosen[k] for k in ("neighbors", "interface_limits", "soft_interface_limits", "shedding")]

# These defaults shape the results below.
#
# - The neighbors trade at fixed prices (`"fixed_price"`).
# - The limits on the flows between zones are NYISO's planning limits, and the model may not exceed them
#   (`soft_interface_limits` is `false`).
# - Load that cannot be served is shed at its own bus (`shedding` is `"every_bus"`).
# - New York's nuclear units run at full output in every hour ([Nuclear output](nuclear.md)).
# - The model may move part of the load in time: 20% of the electric vehicle charging by up to six hours, and 10%
#   of the heat pump load in homes by up to four (`flexible_demand`).
#
# [Options](options.md) describes every option and [Inputs](inputs.md) every input file.
#
# ## Run the week
#
# `ACORN.run_year` simulates one year of a run folder, or the part of the year that the options select, and
# returns the folder with the results. Give each run its own `output_dir`.

work = mktempdir()
base = ACORN.run_year(run_dir, year; output_dir=joinpath(work, "base"), new_process=false, week...)
readdir(base)

# By default `run_year` runs the model in a separate Julia process, which compiles the model again on every call.
# With `new_process=false` the model runs in this session, so the later runs take half a minute each and not two
# to three. The drawback is that the model's own variables stay in `Main`, where they replace any of yours with
# the same name, such as `options` and `results`. This tutorial uses none of those names.
#
# The model writes what it prints to `logs/1983.log` in `output_dir`. The log has a few hundred lines, most of them
# notes from the packages that build the model. These are the lines worth reading.

function useful_lines(dir)
    starts = ("Options:", "  Import prices", "  Added load", "Building simulation", "  Executed in",
              "Curtailment (", "Total simulation objective")
    log = joinpath(dirname(dir), "logs", "$(year).log")
    foreach(println, filter(l -> any(s -> startswith(l, s), starts), readlines(log)))
end
useful_lines(base)

# Imports cost 50 \$/MWh from every neighbor, well below the hydrogen units' 178 \$/MWh. The curtailment line
# shows that 40% of the available utility solar energy was not used.
#
# ## Read the results
#
# The results folder holds one NetCDF file of hourly results by zone, `zonal.nc`, and CSV files by unit, branch,
# interface and tie. [Outputs](outputs.md) describes them all.

zonal(dir, name) = NCDatasets.NCDataset(ds -> Array(ds[name]), joinpath(dir, "zonal.nc"))
zonal(dir) = NCDatasets.NCDataset(ds -> sort(collect(keys(ds))), joinpath(dir, "zonal.nc"))
print(join(zonal(base), ", "))

# NCDatasets returns each array with its dimensions in the reverse of the order that [Outputs](outputs.md) lists
# them. `generation_mw`, for example, comes back as type × zone × hour.

types = zonal(base, "type")
zones = zonal(base, "zone")
size(zonal(base, "generation_mw")), types

# ### Generation by type
#
# The plot stacks New York's generation by type, the discharge of storage and the imports, and draws the load as
# a line. `ny_gw` adds a zone × hour array up over the zones, in GW, and `stack!` draws stacked areas.

ny_gw(dir, name) = vec(sum(zonal(dir, name); dims=1)) ./ 1000

function stack!(ax, t, layers, colors)
    bottom = zeros(length(t))
    for ((label, values), color) in zip(layers, colors)
        band!(ax, t, bottom, bottom .+ values; color, label)
        lines!(ax, t, bottom .+ values; color=:white, linewidth=0.5)
        bottom = bottom .+ values
    end
    return bottom
end

function supply(dir)
    gen = zonal(dir, "generation_mw")
    type_gw(names...) = vec(sum(gen[in.(types, Ref(names)), :, :]; dims=(1, 2))) ./ 1000
    return ["Nuclear" => type_gw("nuclear"), "Hydro" => type_gw("hydro"),
            "Wind" => type_gw("wind_onshore", "wind_offshore"), "Solar" => type_gw("solar_upv"),
            "Storage discharge" => vec(sum(zonal(dir, "storage_discharge_mw"); dims=(1, 2))) ./ 1000,
            "Imports" => ny_gw(dir, "source_import_mw"), "Hydrogen" => type_gw("hydrogen")]
end
supply_colors = ["#cc79a7", "#56b4e9", "#0072b2", "#e69f00", "#009e73", "#999999", "#d55e00"]

function supply_plot(dir; title="")
    fig = Figure(size=(760, 420))
    ax = week_axis(fig[1, 1]; ylabel="Power (GW)", title)
    stack!(ax, t, supply(dir), supply_colors)
    lines!(ax, t, ny_gw(dir, "load_after_flex_mw"); color=:black, linewidth=2, label="Load")   # after flexible demand
    Legend(fig[1, 2], ax; framevisible=false)
    return fig
end
supply_plot(base)

# Read it from the bottom. Nuclear runs at its full 7.2 GW in every hour, which is the model's default
# ([Nuclear output](nuclear.md)). Large hydro produces nothing until the evening of 23 March, while wind is
# strong. After that it runs at night and stops at midday.
#
# Where the stack rises above the load line, the extra is charging storage or leaving as exports. On 22 and 23
# March the midday stack is 10 GW or more above the load. After sunset storage discharges.
#
# Imports start around midday on 24 March (16:00 UTC), when wind is weaker, and fill what is left through the next
# three nights. They also arrive by day on 24, 26 and 28 March, while solar is curtailed upstate: the limit on the
# flow from upstate to downstate is reached, as the flows below show. The hydrogen units run in one hour of the
# week.
#
# Solar here is utility solar only. Distributed solar and small hydro are not dispatched: the model subtracts
# them from the load, so the load line is already net of them. That is why it dips at midday. The line also
# includes the load that the model moved in time.

week_gwh = DataFrame(source=first.(supply(base)), gwh=[round(sum(v); digits=1) for (_, v) in supply(base)])

# ### Storage
#
# `zonal.nc` gives charging, discharging and stored energy for two kinds of storage: batteries and pumped hydro.

storage_types = zonal(base, "storage_type")
storage_gw(dir, name) = dropdims(sum(zonal(dir, name); dims=2); dims=2)' ./ 1000   # hour × storage type

charge, discharge, stored = (storage_gw(base, n) for n in ("storage_charge_mw", "storage_discharge_mw",
                                                           "storage_energy_mwh"))
fig = Figure(size=(760, 520))
ax1 = week_axis(fig[1, 1]; ylabel="Power (GW)", xlabelvisible=false, xticklabelsvisible=false)
ax2 = week_axis(fig[2, 1]; ylabel="Energy stored (GWh)")
storage_colors = Dict("battery" => "#009e73", "pumped_hydro" => "#0072b2")
storage_labels = Dict("battery" => "Batteries", "pumped_hydro" => "Pumped hydro")
up, down = zeros(length(t)), zeros(length(t))
for (k, s) in enumerate(storage_types)
    band!(ax1, t, up, up .+ discharge[:, k]; color=storage_colors[s], label=storage_labels[s])
    band!(ax1, t, down .- charge[:, k], down; color=storage_colors[s])
    global up, down = up .+ discharge[:, k], down .- charge[:, k]
    lines!(ax2, t, stored[:, k]; color=storage_colors[s], linewidth=2, label=storage_labels[s])
end
hlines!(ax1, 0; color=:black, linewidth=1)
text!(ax1, 2, maximum(up); text="Discharging", align=(:left, :top))
text!(ax1, 2, minimum(down); text="Charging", align=(:left, :bottom))
Legend(fig[1:2, 2], ax1; framevisible=false)
fig

# Storage charges at midday, at up to 8 GW, and discharges after sunset, at up to 10.5 GW. Both kinds go through
# about one cycle a day, and some energy stays over: the batteries still hold about 30 GWh on the morning of 24
# March.
#
# The batteries hold 52 GWh when full and the pumped hydro 22 GWh. Together that is a little over four hours of
# the week's average load, 17 GW.
#
# ### Flows between zones and their limits
#
# `interfaces.csv` gives the hourly flow across each interface, a group of lines between zones, with its lower
# and upper limit. The plot shows four interfaces on the way from upstate to New York City.

flows = CSV.read(joinpath(base, "interfaces.csv"), DataFrame)
between = Dict("IF_$(r.index)" => r.zones for r in eachrow(table("grid", "interfaceflow_limits.csv")))
shown = ["IF_6", "IF_7", "IF_8", "IF_10"]

function flow_plot(flows)
    fig = Figure(size=(760, 520))
    for (i, name) in enumerate(shown)
        f = flows[flows.interface .== name, :]
        from, to = split(between[name], "-")
        ax = week_axis(fig[fldmod1(i, 2)...]; ylabel="Flow (GW)", title="$from to $to",
                       xticks=(0:48:(24 * days), day_ticks[2][1:2:end]), xlabelvisible=i > 2)
        hlines!(ax, 0; color=(:black, 0.3), linewidth=1)
        lines!(ax, t, f.flow_mw ./ 1000; color="#0072b2", linewidth=1.5, label="Flow")
        for limit in (f.ub_mw[1], f.lb_mw[1])
            abs(limit) < 9999 && hlines!(ax, limit / 1000; color=:black, linestyle=:dash, label="Limit")
        end
        i == 1 && axislegend(ax; position=:rb, unique=true, framevisible=false, padding=(0, 0, 0, 0))
    end
    return fig
end
flow_plot(flows)

# A positive flow runs from the first zone to the second. An interface without a dashed line on one side has no
# limit in that direction.
#
# The flow from E to G sits at its 2.3 GW limit for most of the week and never goes above it: the limits are
# hard. Most of the solar and onshore wind is upstate, in zones A to F, and E to G is one of the two interfaces
# from there to the zones around New York City.
#
# The other, F to G, carries at most 0.6 GW against a limit of 4.1 GW. That does not make it a spare route. In a
# network, power sent from one place to another divides between the paths in fixed shares. Here, of each MWh
# sent from upstate to New York City, between a half and three quarters crosses E to G. Once E to G is full,
# no more can be sent south over F to G either.
#
# This counts the hours each interface is within 1 MW of its upper limit.

at_limit = combine(groupby(flows, :interface),
                   [:flow_mw, :ub_mw] => ((flow, limit) -> count(flow .>= limit .- 1)) => :hours_at_upper_limit)
at_limit.zones = [between[i] for i in at_limit.interface]
at_limit[at_limit.hours_at_upper_limit .> 0, :]

# With `"soft_interface_limits": true` the model may exceed these limits at a cost per MWh, which the option
# `interface_overload_cost` sets.
#
# ### Imports and exports
#
# `ties.csv` has the hourly import and export of each tie to a neighbor, with its limits.

tie_flows = CSV.read(joinpath(base, "ties.csv"), DataFrame)
trade = combine(groupby(tie_flows, [:neighbor, :DateTime]),
                [:import_mw, :export_mw] => ((i, e) -> sum(i) - sum(e)) => :net_import_mw,
                :import_cap_mw => sum => :import_cap_mw, :export_cap_mw => sum => :export_cap_mw)

function trade_plot(trade)
    fig = Figure(size=(760, 520))
    labels = ["HQ" => "Hydro-Québec", "IESO" => "Ontario", "NEISO" => "New England", "PJM" => "PJM"]
    for (i, (key, label)) in enumerate(labels)
        f = trade[trade.neighbor .== key, :]
        ax = week_axis(fig[fldmod1(i, 2)...]; ylabel="Net import (GW)", title=label,
                       xticks=(0:48:(24 * days), day_ticks[2][1:2:end]), xlabelvisible=i > 2)
        hlines!(ax, 0; color=(:black, 0.3), linewidth=1)
        lines!(ax, t, f.net_import_mw ./ 1000; color="#0072b2", linewidth=1.5, label="Net import")
        hlines!(ax, [f.import_cap_mw[1], -f.export_cap_mw[1]] ./ 1000; color=:black, linestyle=:dash,
                label="Limit")
        i == 1 && Legend(fig[3, 1:2], ax; unique=true, orientation=:horizontal, framevisible=false)
    end
    return fig
end
trade_plot(trade)

# Positive values are imports into New York, negative values exports, both net over each neighbor's ties in the
# hour. The limits are the sums over the ties. New York exports at midday on the first two days, up to the export
# limit of every neighbor on 22 March, and less on the other days. It imports from 24 March on, and the ties to
# Hydro-Québec, Ontario and New England reach their import limits in some hours.
#
# An export earns only 0.01 \$/MWh (the option `export_price`), so to the optimizer exporting surplus energy is
# worth almost the same as curtailing it. How much of a surplus is exported and how much curtailed is therefore
# partly arbitrary.
#
# The week's totals by neighbor add up each tie's imports and exports.

tie_gwh(x) = round(sum(x) / 1000; digits=1)
combine(groupby(tie_flows, :neighbor), :import_mw => tie_gwh => :import_gwh, :export_mw => tie_gwh => :export_gwh)

# ### Unserved energy and curtailment
#
# `unserved_summary.csv` gives the load that the model could not serve, by zone.

unserved = CSV.read(joinpath(base, "unserved_summary.csv"), DataFrame)
sum(unserved.unserved_mwh)

# No load goes unserved in this week. If some did, this file would say in which zones, and `unserved_by_bus.csv`
# at which buses and hours.
#
# Curtailment is the wind, solar and hydro energy that was available and not
# used. `curtailment_summary.csv` adds it up by zone and type.

curtailed = CSV.read(joinpath(base, "curtailment_summary.csv"), DataFrame)
total_gwh(x) = round(sum(x) / 1000; digits=1)
by_type = combine(groupby(curtailed, :type), :available_mwh => total_gwh => :available_gwh,
                  :curtailed_mwh => total_gwh => :curtailed_gwh)
by_type.share = round.(by_type.curtailed_gwh ./ by_type.available_gwh; digits=2)
by_type

# `behind_meter` is distributed solar and small hydro. It counts as curtailed in the hours when it exceeds its
# zone's load. The hourly values of all four types are in `zonal.nc`.

cut = zonal(base, "curtailed_mw")
cut_gw(names...) = vec(sum(cut[in.(types, Ref(names)), :, :]; dims=(1, 2))) ./ 1000
fig = Figure()
ax = week_axis(fig[1, 1]; ylabel="Curtailed power (GW)")
stack!(ax, t, ["Hydro" => cut_gw("hydro"), "Wind" => cut_gw("wind_onshore", "wind_offshore"),
               "Solar" => cut_gw("solar_upv")], ["#56b4e9", "#0072b2", "#e69f00"])
Legend(fig[1, 2], ax; framevisible=false)
fig

# Curtailment comes at midday, and reaches 15 GW on 24 and 25 March. Over the week, 57% of the curtailed energy
# is utility solar, 33% large hydro and 10% wind. Hydro is curtailed day and night on the first two days.
#
# With nuclear at full output, more wind, solar and hydro energy is curtailed than if the reactors turned down.
# [Nuclear output](nuclear.md) gives the difference for the whole year of the example: 19.5 TWh against 10.3 TWh.
#
# The split between the three is partly arbitrary. Wind, solar and hydro all cost the model nothing, so where
# the network allows it, curtailing one or another makes no difference to the total cost.
#
# ### Prices
#
# With `price_duals`, a run also records each zone's hourly price: what one more MWh of load in the zone would add
# to the cost.

price = zonal(base, "lmp_usd_per_mwh")     # zone × hour
keep = in.(zones, Ref(ny_zones))

fig = Figure(size=(760, 400))
ax = week_axis(fig[1, 1]; ylabel="Zone", yticks=(1:count(keep), zones[keep]), yreversed=true)
hm = heatmap!(ax, 0:(24 * days), 0.5:1:(count(keep) + 0.5), price[keep, :]'; colormap=:viridis,
              colorrange=(0, 50), highclip="#d55e00")
Colorbar(fig[1, 2], hm; label="Price (\$/MWh)")
fig

# For the first two days the price is at or near zero in every zone: there is a surplus everywhere. On 24 March
# it is at most 6 \$/MWh until the imports start.
#
# In the nights of 25, 26 and 27 March the state imports, and the price is 50 \$/MWh, the import price, in every
# zone. In the last night it is back to between 2 and 8 \$/MWh upstate.
#
# At midday from 25 March on, the zones separate. Zone A is near zero and zone F at 4 to 6 \$/MWh, while the zones
# from H to K stay between 38 and 50 \$/MWh. That is the E to G interface: when it is at its limit, cheap energy
# upstate cannot reach the zones downstate.
#
# The color scale stops at 50 \$/MWh. One hour is above it, in every zone, and is drawn in orange: the hour when
# the hydrogen units run. The price is then 178 \$/MWh in the zones from H to K and 55 to 69 \$/MWh upstate.
#
# `ACORN.price_summary` averages the prices by zone. It leaves out the hours in which a penalty, such as the one
# on unserved load, may set the price. `ACORN.penalty_hours` flags those hours.

prices = ACORN.price_summary(base)
prices[prices.period .== "year", [:zone, :hours, :flagged_hours, :mean_usd_per_mwh, :load_weighted_usd_per_mwh]]

# The period `year` covers the hours that were simulated, here the week. No hour is flagged, since no load is
# shed. The load-weighted price is 15 to 19 \$/MWh upstate and 29 to 31 \$/MWh from G to K.
#
# ## Add a new load: a data center
#
# This section adds a data center that draws a steady 1,000 MW, first upstate and then on Long Island, and compares
# each week with the one above. The option [`added_loads`](options.md#added_loads) adds a load at one bus of the
# network. Here the buses are 50 (Clay, in zone C) and 80 (Northport, in zone K).

data_center(bus) = [(name="data center", bus=bus, mw=1000)]

upstate = ACORN.run_year(run_dir, year; added_loads=data_center(50), output_dir=joinpath(work, "center_50"),
                         new_process=false, week...)
island = ACORN.run_year(run_dir, year; added_loads=data_center(80), output_dir=joinpath(work, "center_80"),
                        new_process=false, week...)
runs = ["No data center" => base, "1,000 MW at bus 50 (C)" => upstate, "1,000 MW at bus 80 (K)" => island];

# The log of the run with the data center on Long Island names the added load.

useful_lines(island)

# In a run's `simulation.json`, the same load is
# `"added_loads": [{"name": "data center", "bus": 80, "mw": 1000}]`. `config/grid/bus_config.csv` lists the buses with
# their names and zones.
#
# Over the week the data center uses 168 GWh. This table shows where each run's energy comes from, in GWh.

function week_totals(dir)
    gen = zonal(dir, "generation_mw")
    gwh(x) = round(sum(x) / 1000; digits=1)
    type_gwh(names...) = gwh(gen[in.(types, Ref(names)), :, :])
    return (load=gwh(zonal(dir, "load_after_flex_mw")), unserved=gwh(zonal(dir, "unserved_mw")),
            nuclear=type_gwh("nuclear"), hydro=type_gwh("hydro"), wind=type_gwh("wind_onshore", "wind_offshore"),
            solar=type_gwh("solar_upv"), hydrogen=type_gwh("hydrogen"),
            imports=gwh(zonal(dir, "source_import_mw")), exports=gwh(zonal(dir, "source_export_mw")),
            storage_losses=gwh(zonal(dir, "storage_charge_mw")) - gwh(zonal(dir, "storage_discharge_mw")),
            co2_t=round(sum(zonal(dir, "co2_t")); digits=1))
end
totals_by_run = DataFrame([merge((run=name,), week_totals(dir)) for (name, dir) in runs])

#-

change = DataFrame(source=["Wind, solar and hydro", "Imports", "Exports avoided", "Hydrogen", "Unserved load"])
for (name, dir) in runs[2:end]
    a, b = week_totals(base), week_totals(dir)
    change[!, name] = [b.wind + b.solar + b.hydro - a.wind - a.solar - a.hydro, b.imports - a.imports,
                       a.exports - b.exports, b.hydrogen - a.hydrogen, b.unserved - a.unserved]
end
fig = Figure(size=(760, 360))
ax = Axis(fig[1, 1]; ylabel="Change from the week without it (GWh)", xticks=(1:nrow(change), change.source))
for (k, (name, color)) in enumerate(zip(first.(runs[2:end]), ["#0072b2", "#e69f00"]))
    barplot!(ax, (1:nrow(change)) .+ (k - 1.5) * 0.4, change[!, name]; width=0.38, color, label=name)
end
hlines!(ax, 0; color=:black, linewidth=1)
axislegend(ax; position=:rt, framevisible=false)
fig

# Neither data center causes unserved load. The hydrogen units, which made 0.1 GWh in the week without a data
# center, make none with either. CO2 is zero in all three runs, because no unit in the example burns a fossil fuel.
# Imports are bought at a fixed price here, with no generators behind them, so their emissions are not counted. The
# option [`import_co2_rates`](options.md#import_co2_rates) can give them an emission rate, which
# `scripts/co2_attribution.jl` then counts ([Analysis scripts](analysis.md#emissions-of-new-yorks-consumption)).
#
# What differs between the runs is where the 168 GWh comes from.
#
# - Upstate, wind, solar and hydro produce 69.4 GWh more, energy that was curtailed before. Another 53.4 GWh is
#   imported, and 47.1 GWh is energy that New York no longer exports.
# - On Long Island, wind, solar and hydro produce only 4.7 GWh more. Imports rise by 115.8 GWh, more than twice as
#   much as upstate, and 45.3 GWh is no longer exported.
#
# The three sources add up to 169.9 GWh upstate and 165.8 GWh on Long Island, not 168, because the storage losses
# change too. Since exporting and curtailing are worth almost the same to the model, they are best compared
# together: the data center upstate uses 116.5 GWh that was exported or curtailed before, and the one on Long Island
# 50.0 GWh.
#
# The surplus is upstate, and the E to G interface limits how much of it can go south. A load upstate can use it
# at midday. A load on Long Island can use less of it, so more of its energy is imported.
#
# `ACORN.compare_results` sets the totals of two runs of the same hours side by side: unserved energy, net
# imports, generation by type, CO2 and the hours each limit is reached. These are the limits between zones whose
# hours changed when the data center went to Long Island.

comparison = ACORN.compare_results(base, island)
limits = filter(r -> r.quantity == "hours_at_limit" && startswith(r.item, "IF_") && r.change != 0, comparison)
limits[:, [:item, :a, :b, :change]]

#-

comparison = ACORN.compare_results(base, upstate)
limits = filter(r -> r.quantity == "hours_at_limit" && startswith(r.item, "IF_") && r.change != 0, comparison)
limits[:, [:item, :a, :b, :change]]

# The first table is for the data center on Long Island and the second for the one upstate. With the load on Long
# Island, the interface that brings power to it from the north (I to K) is at its limit in 67 hours, up from 5, and
# the E to G interface in 120 hours, up from 107. With the load upstate, E to G is at its limit in 93 hours: less of
# the surplus has to leave.
#
# The prices show the same difference between the two places.

price_by_run = DataFrame(zone=ny_zones)
for (name, dir) in runs
    p = ACORN.price_summary(dir)
    p = p[p.period .== "year", :]
    price_by_run[!, name] = [round(only(p.load_weighted_usd_per_mwh[p.zone .== z]); digits=1) for z in ny_zones]
end
price_by_run

# These are load-weighted prices over the week, in \$/MWh. Either data center raises prices everywhere, and most in its
# own part of the state: by 8 to 10 \$/MWh in zones A to F for the one upstate, and by 11 \$/MWh in zone K for the one
# on Long Island. When the I to K interface is at its limit, Long Island's price can rise above the prices north of
# it, which go up less: by 7 to 8 \$/MWh in zones G to J and by 4 to 5 \$/MWh in zones A to F.
#
# ### Why the bus matters
#
# Two buses of one zone can load the network differently. Leeds (bus 39) and Ramapo (bus 76) are both in the Hudson
# Valley, zone G. For each MW of load moved from Leeds to Ramapo, about half a MW more flows from zone E to zone G,
# across the interface that is most often full. These two runs put the data center at each bus.

leeds = ACORN.run_year(run_dir, year; added_loads=data_center(39), output_dir=joinpath(work, "center_39"),
                       new_process=false, week...)
ramapo = ACORN.run_year(run_dir, year; added_loads=data_center(76), output_dir=joinpath(work, "center_76"),
                        new_process=false, week...)

function against_base(dir)
    a, b, p = week_totals(base), week_totals(dir), ACORN.price_summary(dir)
    hours = ACORN.compare_results(base, dir)
    return (wind_solar_hydro=round(b.wind + b.solar + b.hydro - a.wind - a.solar - a.hydro; digits=1),
            imports=round(b.imports - a.imports; digits=1),
            hours_E_to_G_full=only(hours.b[(hours.quantity .== "hours_at_limit") .&
                                           (hours.item .== "IF_6 upper (E-G)")]),
            price_zone_G=round(only(p.load_weighted_usd_per_mwh[(p.period .== "year") .& (p.zone .== "G")]); digits=1))
end
DataFrame([merge((bus=name,), against_base(dir)) for (name, dir) in ("Leeds" => leeds, "Ramapo" => ramapo)])

# The first two columns are changes from the week without a data center, in GWh. At Leeds, the data center uses
# 50.9 GWh of wind, solar and hydro that was curtailed before. At Ramapo, E to G is at its limit in 128 hours instead
# of 104. Less of the surplus reaches the load, and imports rise by 123.9 GWh instead of 69.1 GWh. Zone G's price is
# 41.1 \$/MWh with the data center at Ramapo and 30.3 \$/MWh with it at Leeds.
#
# ### Other new loads
#
# - A load that changes from hour to hour, such as a factory with shifts, leaves out `mw`. Its hourly values go into
#   `load_added_<YEAR>.csv`, in the folder with the other series.
# - An electrolyzer that runs only while power is cheap enough sets `value`, what a MWh is worth to it, in \$/MWh. It
#   cuts back while power at its bus costs more. With `min_level`, it never cuts below that share.
# - A data center that can postpone some of its computing sets `shift_fraction`, the share that can wait, and
#   `max_delay_hours`, for how long.
#
# [Options](options.md#added_loads) has an example of each.
#
# ## Where to go next
#
# - Run the whole year: leave out `start_step` and `max_steps`. [Running ACORN](running.md) covers this and the
#   command that does the same from the shell, for one year or several.
# - Change an option and compare two runs with `ACORN.compare_results`. `"import_prices"`, for example,
#   sets what imports cost, and `"ny_nuclear_floor"` lets the nuclear units turn down.
# - Try other options from [Options](options.md). `"interface_limits"` chooses the set of limits between zones,
#   and `"flexible_demand"` sets how much electric vehicle and heating load the model may move in time.
# - Model the neighbors by their own load and generators with `"neighbors": "modeled"`. It needs input tables that
#   the example does not have.
# - Read more of the results: [Outputs](outputs.md) describes every file, and the [API reference](api.md) the
#   functions for emissions, reliability and prices.
# - Set up a run of your own from a configuration file: [Running ACORN](running.md) shows how.
#
#md # This page is made from `docs/tutorial.jl`, which `docs/make.jl` runs when it builds the site.
#nb # This notebook is made from `docs/tutorial.jl` by `julia --project=docs docs/make.jl notebook`. To change it,
#nb # change that file.
