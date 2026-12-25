# Loads that a run adds at single buses (the `added_loads` option), such as a data center. ACORN's own load series are
# by zone and spread over each zone's buses by fixed shares; an added load sits at the one bus it names. It can be fixed,
# cut back when power is expensive (src/load_cut_back.jl) or move within a window (src/flexible_demand.jl).
# added_load_settings (src/options.jl) checks the option.

"""
    add_loads!(bus_load, bus_zone, zone_totals, loads, bus_zones, hourly)

Add each of `loads` (from added_load_settings) to its bus's load in `bus_load` (MW, over the model's hours) and to its
zone's total in `zone_totals`. A bus that had no load gets one, and its zone in `bus_zone`. `bus_zones` gives every
bus's zone, and `hourly()` returns the table of the series `load_added`, which is read only if a load has no `mw`.
Returns a table with one row per load (name, bus, zone, mean_mw, peak_mw) and each load's series (MW) by name.
"""
function add_loads!(bus_load, bus_zone, zone_totals, loads, bus_zones, hourly)
    rows = DataFrame(name=String[], bus=Int[], zone=String[], mean_mw=Float64[], peak_mw=Float64[])
    all_series = Dict{String, Vector{Float64}}()
    isempty(loads) && return rows, all_series
    n = length(first(values(bus_load)))
    table = any(l -> l.mw === nothing, loads) ? hourly() : nothing
    for l in loads
        haskey(bus_zones, l.bus) || error("added_loads: $(l.name) is at bus $(l.bus), which is not in bus_config.csv")
        zone = bus_zones[l.bus]
        haskey(zone_totals, zone) ||
            error("added_loads: $(l.name) is at bus $(l.bus), in $(zone). An added load must be in one of New York's " *
                  "zones ($(join(sort(collect(keys(zone_totals))), ", ")))")
        series = l.mw === nothing ? _added_series(table, l.name, n) : fill(l.mw, n)
        bus_load[l.bus] = get(bus_load, l.bus, zeros(n)) .+ series
        bus_zone[l.bus] = zone
        zone_totals[zone] = zone_totals[zone] .+ series
        push!(rows, (l.name, l.bus, zone, sum(series) / n, maximum(series)))
        all_series[l.name] = series
    end
    return rows, all_series
end

# The column `name` of the series load_added, in MW
function _added_series(table, name, n)
    name in names(table) || error("added_loads: $(name) has no mw, and load_added_<year>.csv has no column $(name)")
    series = table[!, name]
    length(series) == n || error("load_added_<year>.csv has $(length(series)) rows, not $(n)")
    all(x -> x isa Real && isfinite(x) && x >= 0, series) ||
        error("load_added_<year>.csv: the column $(name) must have a number of at least 0 in every hour")
    return Float64.(series)
end

"""
    add_shifting_loads!(rows, sys, loads, series, bus_load, bus_zone, base_power)

Add a shiftable device `flex_added_<name>` for each of `loads` that sets `shift_fraction`, and its row to `rows`, the
table of add_flexible_demand!. `series` is each load's series by name, from add_loads!.
"""
function add_shifting_loads!(rows, sys, loads, series, bus_load, bus_zone, base_power)
    for l in loads
        l.shift_fraction > 0 || continue
        settings = (fraction=l.shift_fraction, max_advance_hours=l.max_advance_hours, max_delay_hours=l.max_delay_hours)
        _add_shiftable_load!(rows, sys, "flex_added_$(l.name)", l.name, l.bus, bus_zone[l.bus], series[l.name],
                             bus_load[l.bus], settings, base_power)
    end
    return rows
end

"""
    export_added_loads(res, path, table, series)

Write what each added load used, over the output hours. `table` and `series` are from add_loads!.
- `added_loads.csv`: one row per load: `name`, `bus`, `zone`, `full_mwh` (its energy at its full level), `cut_mwh` (the
  energy it cut), `hours_cut` (the hours with a cut above 0.001 MW), `moved_mwh` (the energy taken out of its hours and
  served earlier or later) and `used_mwh`. `used_mwh` is `full_mwh` less `cut_mwh`, except that a load that moves can
  end with energy still owed.
- `added_loads_hourly.csv`: `datetime` and one column per load, the MW it used.
Load that goes unserved at the load's bus is not subtracted, since the model sheds a bus's load as a whole.
"""
function export_added_loads(res, path, table, series)
    times = sort(unique(_read_long(res, "ActivePowerTimeSeriesParameter__StandardLoad").DateTime))
    pos, hours = Dict(t => i for (i, t) in enumerate(times)), _hour_index.(times)
    by_load(key, prefix) = begin
        a = zeros(length(times), nrow(table))
        _add_rows!(a, pos, _read_long(res, key), Dict("$(prefix)$(n)" => (i,) for (i, n) in enumerate(table.name)))
    end
    full = [series[n][h] for h in hours, n in table.name]
    cut = by_load("LoadCut__InterruptiblePowerLoad", "cut_")
    deferred = by_load("FlexLoadDeferred__ShiftablePowerLoad", "flex_added_")
    added = by_load("FlexLoadAdded__ShiftablePowerLoad", "flex_added_")
    used = full .- cut .- deferred .+ added
    total(a) = vec(sum(a; dims=1))
    out = table[!, [:name, :bus, :zone]]
    CSV.write(joinpath(path, "added_loads.csv"),
              DataFrames.insertcols(out, :full_mwh => total(full), :cut_mwh => total(cut),
                                    :hours_cut => vec(count(>(1e-3), cut; dims=1)), :moved_mwh => total(deferred),
                                    :used_mwh => total(used)))
    hourly = DataFrame(used, table.name)
    CSV.write(joinpath(path, "added_loads_hourly.csv"), DataFrames.insertcols!(hourly, 1, :datetime => times))
    return
end
