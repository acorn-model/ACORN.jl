# Loads that a run adds at single buses (the `added_loads` option), such as a data center. ACORN's own load series are
# by zone and spread over each zone's buses by fixed shares; an added load sits at the one bus it names.
# added_load_settings (src/options.jl) checks the option.

"""
    add_loads!(bus_load, bus_zone, zone_totals, loads, bus_zones, hourly)

Add each of `loads` (from added_load_settings) to its bus's load in `bus_load` (MW, over the model's hours) and to its
zone's total in `zone_totals`. A bus that had no load gets one, and its zone in `bus_zone`. `bus_zones` gives every
bus's zone, and `hourly()` returns the table of the series `load_added`, which is read only if a load has no `mw`.
Returns one row per load: name, bus, zone, mean_mw, peak_mw.
"""
function add_loads!(bus_load, bus_zone, zone_totals, loads, bus_zones, hourly)
    rows = DataFrame(name=String[], bus=Int[], zone=String[], mean_mw=Float64[], peak_mw=Float64[])
    isempty(loads) && return rows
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
    end
    return rows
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
