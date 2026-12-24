# Computes the hourly N-1-1-0 transmission security margin of New York City, or of another New York zone or locality,
# by the method NYISO uses for the city in its Reliability Needs Assessments and quarterly Short-Term Assessments of
# Reliability (transmission_security_margin), from a results folder's zonal.nc, unit_summary.csv, ties.csv and, with
# neighbors "modeled", neighbor_ties.csv and branches.csv; summarizes its negative hours by season
# (security_margin_summary); and lists the days with the lowest margin (security_margin_days).
# scripts/transmission_security_margin.jl writes the summary as security_margin.csv (docs/analysis.md).

"""The months of NYISO's summer capability period, May to October; the other months are its winter period."""
const SUMMER_MONTHS = 5:10

"""The generation types whose capability is their Pmax, derated by a forced outage rate."""
const THERMAL_TYPES = ("nuclear", "gas_cc", "gas_ct", "gas_oil_steam", "oil", "coal", "hydrogen", "other_thermal")

"""
Two contingency pairs for New York City (Zone J), from NYISO's 2026 Reliability Needs Assessment (its planned system of
2030 to 2036) and its 2026 second-quarter Short-Term Assessment of Reliability (the system without CHPE). Each pair
gives the AC import limit into the city after the pair, in MW: NYISO's "Total J AC Import", its "I+K to J" limit after
the pair plus its line "ABC PARs to J", -11 MW. It also gives the sources lost with the pair (NYISO's loss of source):
a generating unit, in MW, and the imports over named ties, at their hourly flow in the run.

- "CHPE, then Ravenswood 3": the summer pair of the 2026 Reliability Needs Assessment (appendices, November 2026,
  figure 35): the CHPE (Champlain Hudson Power Express) HVDC link, which ACORN models as the Hydro-Québec Source
  `HQ_J`, then the unit Ravenswood 3. The limit is 4,825 - 11 MW. The unit is 988 MW in summer (NYISO's loss of
  source, 2,238 MW, less CHPE's 1,250) and 977 MW in winter (NYISO's loss of source for Ravenswood 3 in figure 36).
  NYISO schedules CHPE at 0 MW in winter, so it gives no winter limit for this pair; ACORN uses the summer limit in
  winter as well, which overstates this pair's winter margin if the winter limit is lower.
- "Ravenswood 3, then Q12 (summer) or 72 (winter)": in winter, Ravenswood 3, then the Dunwoodie-Mott Haven cable
  (72), the winter pair of the same assessment (figure 36), with a limit of 3,875 - 11 MW. In summer, Ravenswood 3,
  then the Mott Haven-Rainey cable (Q12), the summer pair of NYISO's 2026 second-quarter Short-Term Assessment of
  Reliability (July 2026) for the system without CHPE, with a limit of 3,900 - 11 MW; ACORN applies that limit in
  every summer hour, including the hours when CHPE imports. Losing a cable lowers the import limit, not the sources.

With NYISO's fixed imports (`imports=:fixed`), the first pair loses CHPE at NYISO's value, 1,250 MW in summer and 0 in
winter (`fixed_lost_import_mw`), and the second pair loses no imports.
"""
const NYC_CONTINGENCIES = [
    (name="CHPE, then Ravenswood 3", import_limit_mw=(summer=4814.0, winter=4814.0),
     lost_unit_mw=(summer=988.0, winter=977.0), lost_imports=["HQ_J"],
     fixed_lost_import_mw=(summer=1250.0, winter=0.0)),
    (name="Ravenswood 3, then Q12 (summer) or 72 (winter)", import_limit_mw=(summer=3889.0, winter=3864.0),
     lost_unit_mw=(summer=988.0, winter=977.0), lost_imports=String[], fixed_lost_import_mw=0.0),
]

"""
NYISO's net ICAP external imports into New York City in the 2026 Reliability Needs Assessment for 2030 (appendices,
figures 35 and 36), in MW: 1,390 in summer, with CHPE at 1,250, and 140 in winter, when NYISO schedules CHPE at 0.
"""
const NYC_FIXED_IMPORTS = (summer=1390.0, winter=140.0)

# A finite value for each season, from one number or a (summer, winter) NamedTuple
function _seasonal(x, name)
    v = if x isa Real
        (summer=Float64(x), winter=Float64(x))
    elseif x isa NamedTuple && length(x) == 2 && haskey(x, :summer) && haskey(x, :winter) &&
           x.summer isa Real && x.winter isa Real
        (summer=Float64(x.summer), winter=Float64(x.winter))
    else
        error("$name must be a number or a NamedTuple (summer=..., winter=...), not $(repr(x))")
    end
    all(isfinite, v) || error("$name must be finite, not $v")
    return v
end

_season(t) = Dates.month(t) in SUMMER_MONTHS ? :summer : :winter

# A results file, or its gzipped copy (the batch packing gzips the large CSV files), or nothing
function _csv_path(dir, name)
    for p in (joinpath(dir, name), joinpath(dir, name * ".gz"))
        isfile(p) && return p
    end
    return nothing
end

# The run's option `name` from timing.json beside zonal.nc, or nothing
function _run_option(dir, name)
    path = joinpath(dir, "timing.json")
    isfile(path) || return nothing
    return get(get(JSON.parsefile(path), "options", Dict()), name, nothing)
end

# Each bus's zone, from the branches in branches.csv, or nothing without the file
function _bus_zones(dir)
    path = _csv_path(dir, "branches.csv")
    path === nothing && return nothing
    b = CSV.read(path, DataFrame; types=Dict(:from_zone => String, :to_zone => String))
    return merge(Dict(zip(b.from_bus, b.from_zone)), Dict(zip(b.to_bus, b.to_zone)))
end

# The hourly import (MW, 0 in an hour the tie exports) over the Source or tie `name`, at the hours `time`: a Source in
# ties.csv, named as in external_interconnects.csv (`HQ_J` for the Source `Source_HQ_J_81`) or in full, or a border
# branch or link in neighbor_ties.csv (`HTP`, `VFT`, ...). The Source or tie must land in `zones`.
function _lost_import(name, ties, neighbor_ties, bus_zone, time, zones, dir)
    prefix = "Source_$(name)_"
    is_source(s) = s == name || (startswith(s, prefix) && all(isdigit, chopprefix(s, prefix)))
    sources = ties === nothing ? DataFrame() : ties[is_source.(ties.source), :]
    if nrow(sources) > 0
        length(unique(sources.source)) == 1 ||
            error("$dir: $name names several Sources in ties.csv: $(join(unique(sources.source), ", "))")
        rows, flow, what = sources, sources.import_mw .- sources.export_mw, "ties.csv"
        lands = unique(String.(sources.zone))
    elseif neighbor_ties !== nothing && any(==(name), neighbor_ties.tie)
        rows = neighbor_ties[neighbor_ties.tie .== name, :]
        flow, what = rows.flow_to_ny_mw, "neighbor_ties.csv"
        bus_zone === nothing && error("$dir: branches.csv, which gives the zone where the tie $name lands, is missing")
        lands = unique(map(unique(rows.ny_bus)) do b
            haskey(bus_zone, b) || error("$dir: branches.csv gives no zone for bus $b, where the tie $name lands")
            bus_zone[b]
        end)
    else
        error("$dir: no Source in ties.csv or tie in neighbor_ties.csv is named $name")
    end
    bad = setdiff(lands, zones)
    isempty(bad) || error("$dir: $name lands in $(join(bad, ", ")), not in $(join(zones, ", "))")
    by_time = Dict{Dates.DateTime, Float64}()
    for (t, v) in zip(rows.DateTime, flow)
        haskey(by_time, t) && error("$dir: $what has two rows for $name at $t")
        by_time[t] = v
    end
    imports = zeros(length(time))
    for (h, t) in enumerate(time)
        haskey(by_time, t) || error("$dir: $what has no row for $name at $t")
        imports[h] = max(by_time[t], 0.0)
    end
    return imports
end

# How this differs from NYISO's margin tables (2026 Reliability Needs Assessment, appendices, figures 35 and 36):
# - NYISO holds every value at the peak hour's, except the load, the solar output and the storage; here the load, the
#   available wind, solar and hydro power, and by default the imports and the stored energy follow the run hour by hour.
# - NYISO counts its net ICAP external imports, 1,390 MW in summer (with CHPE at 1,250 MW) and 140 MW in winter; here
#   the imports are the run's, or NYISO's with imports=:fixed. In ACORN's network, New York City's only ties to outside
#   New York are CHPE (the fixed-price import HQ_J), HTP and VFT; the ABC lines are not modeled, so their -11 MW enters
#   only through the import limit. What remains of the external imports after a loss counts as 0 if it is a net export,
#   assuming that exports could be cut after the two losses, as NYISO allows HVDC and phase angle regulator control
#   between contingencies.
# - The default eford is NYISO's EFORd derate for Zone J in 2030 as a share of its line "J Generation", 647 of 9,015 MW
#   in summer and 535 of 9,192 MW in winter. That line includes wind and solar capacity, so the thermal units' own rate
#   is somewhat higher. NYISO also counts gas-only units without a firm gas contract as unavailable in winter (1,650 MW
#   in Zone J from 2030); ACORN's tables do not say which units hold such contracts, hence unavailable_mw.
# - NYISO starts storage full on the peak day; here each run of negative hours starts with the energy the run had
#   stored at the end of the hour before (storage_energy_mwh), discharged at the efficiency of its type
#   (STORAGE_EFFICIENCY). With storage_start=:full, "full" is, for each storage type, the most energy the run stored in
#   the zones, which is that type's energy capacity if the run filled it at some hour.
"""
    transmission_security_margin(dir; zones=["J"], contingencies=NYC_CONTINGENCIES, eford=(summer=0.07, winter=0.06),
                                 unavailable_mw=0.0, flexible_demand=false, imports=:run, fixed_imports_mw=nothing,
                                 storage_start=:run) -> DataFrame

Compute the hourly transmission security margin of New York City, or of other New York zones: the MW to spare
after the loss of two elements.

The margin says whether the zones could still serve their load after two losses, one after the other, with the
system back within normal limits. NYISO writes this N-1-1-0. A negative margin is a deficiency: the zones would
need that many more MW of resources, or would have to shed that much load.

The method is based on NYISO's for New York City. NYISO computes the margin for a peak hour; this function applies
it to each hour of a run, so its values differ from those in NYISO's tables.

In each hour, the margin of each pair of losses is

    import_limit_mw - lost_unit_mw + max(external imports - lost imports, 0) + thermal + renewables - load

and the margin is the smallest over the pairs, as NYISO uses the most limiting pair.

| Term | Meaning |
|:---|:---|
| `import_limit_mw` | the pair's limit on imports into the zones from the rest of New York, by season |
| `lost_unit_mw` | the generating unit the pair loses |
| external imports | the run's net imports into the zones from outside New York |
| lost imports | the hourly import over each tie the pair names (0 in an hour it exports) |
| thermal | the capacity of the zones' thermal units, times 1 - `eford`, less `unavailable_mw` |
| renewables | the wind, solar and hydro power available in the zones in the hour |
| load | the zones' load, net of distributed solar and small hydro |

The seasons are NYISO's: summer is May to October, winter November to April.

# Arguments
- `dir`: a year's results folder.
- `zones`: the New York zones whose margin is computed.
- `contingencies`: the pairs of losses. `ACORN.NYC_CONTINGENCIES` holds two pairs for New York City; other zones need
  their own. Each pair is a named tuple with `name`, `import_limit_mw`, `lost_unit_mw` and `lost_imports`, a list of
  the names of fixed-price imports (as in `external_interconnects.csv`, such as `HQ_J`) and of ties to modeled
  neighbors (as in `neighbor_ties.csv`, such as `HTP`), each of which must connect to one of `zones`.
- `eford`: the thermal units' forced outage rate, a fraction. The defaults come from NYISO's figures for New York
  City in 2030.
- `unavailable_mw`: thermal capacity that is unavailable as well, such as gas units without firm fuel in winter.
- `flexible_demand`: `true` takes the load after flexible demand has moved any.
- `imports`: `:run` takes the imports the run scheduled. `:fixed` takes `fixed_imports_mw` in every hour of a season
  (by default NYISO's for New York City, 1,390 MW in summer and 140 MW in winter), and each pair then loses its
  `fixed_lost_import_mw` instead of the hourly imports.
- `storage_start`: `:run` starts each stretch of consecutive negative hours with the energy the simulation had
  stored. `:full` has storage full at the start of each day, without recharging during the day, as on NYISO's peak
  day.

`eford`, `unavailable_mw`, `fixed_imports_mw` and a pair's `import_limit_mw`, `lost_unit_mw` and
`fixed_lost_import_mw` each take one number or a named tuple `(summer=..., winter=...)`.

Storage does not discharge until the margin is negative. Through each stretch of negative hours it discharges the
smaller of its power and the deficit, until it is empty.

# Returns
A DataFrame with one row per hour:
- `time` and `season` (`"summer"` or `"winter"`);
- `load_mw`, `thermal_mw`, `renewable_mw` and `external_import_mw` (MW; net, so negative in an hour of net export):
  the terms above;
- `limiting_pair`, `import_limit_mw`, `lost_unit_mw`, `lost_import_mw`: the pair with the smallest margin, its
  import limit, and the unit and imports it loses (MW);
- `margin_mw`: the margin without storage (MW);
- `storage_mw`, `margin_with_storage_mw`: the storage's discharge and the margin with it (MW).

The query counts the thermal units at full capacity, ignoring the option `thermal_derating`, and warns when the run
used it. It also warns when a thermal unit in the zones is larger than the pairs' smallest `lost_unit_mw`: a table row
can stand for several units, so the query cannot find the largest single unit.

# Example
```julia
margin = ACORN.transmission_security_margin("out/1983")
ACORN.security_margin_summary(margin)
ACORN.security_margin_days(margin; n=3)
```
"""
function transmission_security_margin(dir::AbstractString; zones=["J"], contingencies=NYC_CONTINGENCIES,
                                      eford=(summer=0.07, winter=0.06), unavailable_mw=0.0,
                                      flexible_demand::Bool=false, imports::Symbol=:run, fixed_imports_mw=nothing,
                                      storage_start::Symbol=:run)
    zones = String.(collect(zones))
    isempty(zones) && error("zones must name at least one zone")
    allunique(zones) || error("zones names a zone more than once")
    contingencies === NYC_CONTINGENCIES && zones != ["J"] &&
        error("NYC_CONTINGENCIES are New York City's (zone J); give contingencies for $(join(zones, ", "))")
    isempty(contingencies) && error("contingencies must hold at least one pair")
    eford = _seasonal(eford, "eford")
    all(v -> 0 <= v < 1, eford) || error("eford must be at least 0 and below 1, not $eford")
    unavailable = _seasonal(unavailable_mw, "unavailable_mw")
    all(>=(0), unavailable) || error("unavailable_mw must not be negative")
    imports in (:run, :fixed) || error("imports must be :run or :fixed, not $(repr(imports))")
    storage_start in (:run, :full) || error("storage_start must be :run or :full, not $(repr(storage_start))")
    fixed = nothing
    if imports === :fixed
        fixed_imports_mw === nothing && contingencies !== NYC_CONTINGENCIES &&
            error("imports=:fixed needs fixed_imports_mw for pairs other than NYC_CONTINGENCIES")
        fixed = _seasonal(something(fixed_imports_mw, NYC_FIXED_IMPORTS), "fixed_imports_mw")
    end
    pairs = map(collect(contingencies)) do c
        p = (name=String(c.name), limit=_seasonal(c.import_limit_mw, "import_limit_mw"),
             unit=_seasonal(c.lost_unit_mw, "lost_unit_mw"), imports=String.(collect(c.lost_imports)),
             fixed_lost=_seasonal(get(c, :fixed_lost_import_mw, 0.0), "fixed_lost_import_mw"))
        all(>=(0), p.unit) || error("the pair $(p.name): lost_unit_mw must not be negative")
        all(>=(0), p.fixed_lost) || error("the pair $(p.name): fixed_lost_import_mw must not be negative")
        p
    end
    allunique(p.name for p in pairs) || error("contingencies has two pairs with the same name")

    path = joinpath(dir, "zonal.nc")
    z = NCDatasets.NCDataset(path) do ds
        (; time=collect(ds["time"][:]), zone=String.(ds["zone"][:]), in_ny=ds["zone_in_new_york"][:] .== 1,
         storage_types=String.(ds["storage_type"][:]), pair_from=String.(ds["zone_pair_from"][:]),
         pair_to=String.(ds["zone_pair_to"][:]),
         load=_zonal_array(ds, flexible_demand ? "load_after_flex_mw" : "load_mw"),
         available=_zonal_array(ds, "available_mw"), energy=_zonal_array(ds, "storage_energy_mwh"),
         charge=_zonal_array(ds, "storage_charge_mw"), discharge=_zonal_array(ds, "storage_discharge_mw"),
         source_import=_zonal_array(ds, "source_import_mw"), source_export=_zonal_array(ds, "source_export_mw"),
         flow=_zonal_array(ds, "flow_mw"))
    end
    zi = map(zones) do name
        i = findfirst(==(name), z.zone)
        i === nothing && error("$path has no zone $name")
        z.in_ny[i] || error("$name is not a New York zone in $path")
        i
    end
    T = length(z.time)
    # The storage below steps through the hours, and the summary counts runs of them
    all(==(Dates.Hour(1)), diff(z.time)) || error("$path: the hours are not consecutive")
    season = _season.(z.time)

    # Runs from before ACORN 1.6 recorded false or a number here, and capacity by temperature in thermal_ratings
    derating, ratings = _run_option(dir, "thermal_derating"), _run_option(dir, "thermal_ratings")
    derating in (nothing, false, "none") && ratings != "temperature" ||
        @warn "$dir was run with less thermal capacity available than Pmax in some hours (thermal_derating); the " *
              "margin counts the thermal units at Pmax"

    units_path = _csv_path(dir, "unit_summary.csv")
    units_path === nothing && error("$dir has no unit_summary.csv")
    units = CSV.read(units_path, DataFrame; types=Dict(:zone => String, :type => String))
    units = units[in.(units.zone, Ref(zones)), :]
    thermal = units[in.(units.type, Ref(THERMAL_TYPES)), :]
    thermal_cap = sum(thermal.capacity_mw; init=0.0)
    smallest_lost = minimum(min(p.unit.summer, p.unit.winter) for p in pairs)
    large = thermal[thermal.capacity_mw .> smallest_lost, :]
    nrow(large) == 0 || @warn "$(join(zones, ", ")) has thermal clusters with a Pmax above $(smallest_lost) MW, the " *
        "smallest lost_unit_mw: $(join(string.(large.unit, " (", large.type, ", ",
                                               round.(Int, large.capacity_mw), " MW)"), ", ")). A single unit that " *
        "large would be a larger loss than the pairs assume."

    # Load, thermal capability, renewables and the net external import, by hour
    load = vec(sum(z.load[:, zi]; dims=2))
    thermal_mw = [thermal_cap * (1 - eford[s]) - unavailable[s] for s in season]
    renewable = [sum(v for v in view(z.available, h, zi, :) if !isnan(v); init=0.0) for h in 1:T]
    if fixed === nothing
        external = vec(sum(z.source_import[:, zi] .- z.source_export[:, zi]; dims=2))
        outside = name -> !z.in_ny[findfirst(==(name), z.zone)]
        for (k, (from, to)) in enumerate(zip(z.pair_from, z.pair_to))
            if to in zones && outside(from)
                external .+= z.flow[:, k]
            elseif from in zones && outside(to)
                external .-= z.flow[:, k]
            end
        end
    else
        external = [fixed[s] for s in season]
    end

    # Each pair's margin, and the smallest
    needs_ties = fixed === nothing && any(!isempty(p.imports) for p in pairs)
    read_csv(name, types) = (p = _csv_path(dir, name); p === nothing ? nothing : CSV.read(p, DataFrame; types=types))
    ties = needs_ties ? read_csv("ties.csv", Dict(:DateTime => Dates.DateTime, :source => String, :zone => String)) :
           nothing
    neighbor_ties = needs_ties ? read_csv("neighbor_ties.csv", Dict(:DateTime => Dates.DateTime, :tie => String)) :
                    nothing
    bus_zone = neighbor_ties === nothing ? nothing : _bus_zones(dir)
    lost_imports = map(pairs) do p
        fixed === nothing || return [p.fixed_lost[s] for s in season]
        lost = zeros(T)
        for name in p.imports
            lost .+= _lost_import(name, ties, neighbor_ties, bus_zone, z.time, zones, dir)
        end
        lost
    end
    base = thermal_mw .+ renewable .- load
    margins = map(enumerate(pairs)) do (k, p)
        [p.limit[season[h]] - p.unit[season[h]] for h in 1:T] .+ max.(external .- lost_imports[k], 0.0) .+ base
    end
    limiting = [argmin(k -> margins[k][h], eachindex(pairs)) for h in 1:T]
    margin = [margins[limiting[h]][h] for h in 1:T]
    bad = count(isnan, margin)
    bad == 0 || error("$path: the margin is NaN in $bad hours; check the load, flow_mw, source_import_mw, " *
                      "source_export_mw, ties.csv, neighbor_ties.csv and the pairs")

    # Storage, through each run of negative hours. Each step is one hour, so a discharge of d MW draws
    # d / efficiency MWh.
    kinds = eachindex(z.storage_types)
    power = [sum(units.capacity_mw[units.type .== z.storage_types[k]]; init=0.0) for k in kinds]
    eff = map(kinds) do k
        haskey(STORAGE_EFFICIENCY, z.storage_types[k]) ||
            error("$path: no efficiency for the storage type $(z.storage_types[k]) in STORAGE_EFFICIENCY")
        STORAGE_EFFICIENCY[z.storage_types[k]]                     # (charging, discharging)
    end
    stored = dropdims(sum(z.energy[:, zi, :]; dims=2); dims=2)       # hours × storage types, at the end of each hour
    charge = dropdims(sum(z.charge[:, zi, :]; dims=2); dims=2)
    discharge = dropdims(sum(z.discharge[:, zi, :]; dims=2); dims=2)
    # Before the first hour, from the first hour's balance
    start = [stored[1, k] - eff[k][1] * charge[1, k] + discharge[1, k] / eff[k][2] for k in kinds]
    # Full, with storage_start=:full: the most energy of each type the zones stored in the run
    full = [max(start[k], maximum(stored[:, k]; init=0.0)) for k in kinds]
    storage = zeros(T)
    with_storage = copy(margin)
    energy_mwh = zeros(length(kinds))
    for h in 1:T
        if storage_start === :full && (h == 1 || Dates.Date(z.time[h]) != Dates.Date(z.time[h - 1]))
            energy_mwh .= full                     # full at the start of each day
        end
        margin[h] < 0 || continue
        if storage_start === :run && (h == 1 || margin[h - 1] >= 0)
            # The first hour of a run of negative hours: the energy stored at the end of the hour before
            energy_mwh .= [max(h == 1 ? start[k] : stored[h - 1, k], 0.0) for k in kinds]
        end
        deficit = -margin[h]
        for k in kinds
            discharge_mw = min(power[k], deficit, energy_mwh[k] * eff[k][2])
            energy_mwh[k] -= discharge_mw / eff[k][2]
            deficit -= discharge_mw
            storage[h] += discharge_mw
        end
        with_storage[h] = 0.0 - deficit            # exactly 0, not -0, when storage covers the hour
    end

    return DataFrame(time=z.time, season=String.(season), load_mw=load, thermal_mw=thermal_mw, renewable_mw=renewable,
                     external_import_mw=external, limiting_pair=[pairs[k].name for k in limiting],
                     import_limit_mw=[pairs[limiting[h]].limit[season[h]] for h in 1:T],
                     lost_unit_mw=[pairs[limiting[h]].unit[season[h]] for h in 1:T],
                     lost_import_mw=[lost_imports[limiting[h]][h] for h in 1:T], margin_mw=margin,
                     storage_mw=storage, margin_with_storage_mw=with_storage)
end

"""
    security_margin_summary(df) -> DataFrame

Count the hours with a negative transmission security margin, by season and for the year.

# Arguments
- `df`: the hourly margin from [`transmission_security_margin`](@ref).

# Returns
A DataFrame with one row for each `period`: `"summer"`, `"winter"` and `"year"`. The columns are:
- `hours`: the period's hours in the run;
- `negative_hours_no_storage`, `negative_hours`: the hours with a negative margin, without and with storage;
- `deficit_mwh`: the negative margin with storage, summed over the hours (MWh);
- `longest_run_h`: the longest stretch of consecutive negative hours with storage;
- `min_margin_no_storage_mw`, `min_margin_no_storage_time`: the smallest margin without storage (MW) and its hour;
- `min_margin_mw`, `min_margin_time`, `limiting_pair`: the smallest margin with storage (MW), its hour and the pair of
  losses that sets it.

When storage covers every deficit of the period, the smallest margin with storage is 0, at the first hour it covers.
A period with no hours has `hours` 0, NaN margins, and `missing` times and pair.

# Example
```julia
margin = ACORN.transmission_security_margin("out/1983")
ACORN.security_margin_summary(margin)
```
"""
function security_margin_summary(df::DataFrame)
    out = DataFrame(period=String[], hours=Int[], negative_hours_no_storage=Int[], negative_hours=Int[],
                    deficit_mwh=Float64[], longest_run_h=Int[], min_margin_no_storage_mw=Float64[],
                    min_margin_no_storage_time=Union{Missing, Dates.DateTime}[], min_margin_mw=Float64[],
                    min_margin_time=Union{Missing, Dates.DateTime}[], limiting_pair=Union{Missing, String}[])
    for period in ("summer", "winter", "year")
        h = period == "year" ? collect(1:nrow(df)) : findall(==(period), df.season)
        if isempty(h)
            push!(out, (period, 0, 0, 0, 0.0, 0, NaN, missing, NaN, missing, missing))
            continue
        end
        m = df.margin_with_storage_mw[h]
        worst = h[argmin(m)]
        worst_no_storage = h[argmin(df.margin_mw[h])]
        # A run counts only hours that follow each other in the table
        longest = run = 0
        for (i, j) in enumerate(h)
            if m[i] >= 0
                run = 0
            elseif i > 1 && h[i - 1] == j - 1
                run += 1
            else
                run = 1
            end
            longest = max(longest, run)
        end
        push!(out, (period, length(h), count(<(0), df.margin_mw[h]), count(<(0), m), sum(max.(.-m, 0.0)), longest,
                    df.margin_mw[worst_no_storage], df.time[worst_no_storage], df.margin_with_storage_mw[worst],
                    df.time[worst], df.limiting_pair[worst]))
    end
    return out
end

"""
    security_margin_days(df; n=5) -> DataFrame

List the days with the lowest transmission security margin.

# Arguments
- `df`: the hourly margin from [`transmission_security_margin`](@ref).
- `n`: the number of days to list.

# Returns
A DataFrame with one row per day, lowest margin first:
- `date`;
- `min_margin_mw`: the day's lowest margin with storage (MW);
- `negative_hours`: its hours with a negative margin with storage;
- `deficit_mwh`: the negative margin with storage, summed over the day (MWh);
- `min_margin_no_storage_mw`: the day's lowest margin without storage (MW).

Days with the same lowest margin with storage, such as those where storage covers every deficit, are ordered by
their lowest margin without storage.

# Example
```julia
margin = ACORN.transmission_security_margin("out/1983")
ACORN.security_margin_days(margin; n=3)
```
"""
function security_margin_days(df::DataFrame; n::Integer=5)
    n >= 0 || error("n must not be negative")
    days = Dates.Date.(df.time)
    out = DataFrame(date=Dates.Date[], min_margin_mw=Float64[], negative_hours=Int[], deficit_mwh=Float64[],
                    min_margin_no_storage_mw=Float64[])
    for d in unique(days)
        on_day = days .== d
        m = df.margin_with_storage_mw[on_day]
        push!(out, (d, minimum(m), count(<(0), m), sum(max.(.-m, 0.0)), minimum(df.margin_mw[on_day])))
    end
    sort!(out, [:min_margin_mw, :min_margin_no_storage_mw])
    return first(out, n)
end
