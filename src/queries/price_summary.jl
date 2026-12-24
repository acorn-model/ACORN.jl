# Flags the hours in which a penalty may set the prices (penalty_hours) and summarizes each zone's prices without them,
# by month and for the year (price_summary), from a results folder's zonal.nc. scripts/price_summary.jl writes the
# table as price_summary.csv (docs/analysis.md).

"""
The price above which an hour is flagged, in \$/MWh: 1,000. That is PowerSimulations' penalty on a reserve shortfall
with `base_power` 100 (`SERVICES_SLACK_COST`, 10^5 \$ per unit of the system base) and FERC Order No. 831's (2016) cap
on offers whose costs are not verified. In the runs that docs/design/outputs.md describes, the costliest unit type was a
modeled neighbor's hydrogen units, at 781 \$/MWh averaged over a zone's units. `price_summary` warns when a run has a
unit type that costs more.
"""
const PRICE_THRESHOLD_USD_PER_MWH = 1000.0

"""The price, in \$/MWh, at which `price_summary` caps each zone's price for `capped_load_weighted_usd_per_mwh`: 1,000,
FERC Order No. 831's cap on offers whose costs are not verified (verified cost-based offers can set prices up to
2,000)."""
const PRICE_CAP_USD_PER_MWH = 1000.0

"""Shedding or slack above this, in MW, counts as a penalty in use, and a reserve shortfall above it marks the hour's
`reserve_shortfall`."""
const PENALTY_TOL_MW = 0.01

const PRICE_PERIODS = vcat(Dates.monthabbr.(1:12), "year")

# The penalty quantities penalty_hours reads; every zonal.nc that ACORN writes has them
const PENALTY_VARIABLES = ("unserved_mw", "interface_slack_up_mw", "interface_slack_down_mw",
                           "reference_bus_unserved_mw", "reference_bus_excess_mw", "reserve_shortfall_mw")

# zonal.nc's prices, loads and penalty quantities, with time first
function _price_data(dir)
    path = joinpath(dir, "zonal.nc")
    isfile(path) || error("$dir has no zonal.nc")
    NCDatasets.NCDataset(path) do ds
        haskey(ds, "lmp_usd_per_mwh") ||
            error("$path has no lmp_usd_per_mwh: a run without price_duals, or one whose duals gave no prices " *
                  "(see the run's log)")
        lmp = _zonal_array(ds, "lmp_usd_per_mwh")
        any(isnan, lmp) && error("$path: lmp_usd_per_mwh has NaN values")
        lacking = filter(v -> !haskey(ds, v), collect(PENALTY_VARIABLES))
        isempty(lacking) || error("$path has no $(join(lacking, ", "))")
        arr(name) = _zonal_array(ds, name)
        # Summed over the variable's other dimension (zone, interface or reserve)
        summed(name, cols=:) = vec(sum(arr(name)[:, cols]; dims=2))
        in_ny = ds["zone_in_new_york"][:] .== 1
        any(in_ny) || error("$path has no zone with zone_in_new_york 1")
        haskey(ds, "load_after_flex_mw") || error("$path has no load_after_flex_mw, which weights the prices")
        load = arr("load_after_flex_mw")
        any(isnan, load) && error("$path: load_after_flex_mw has NaN values")
        cost = haskey(ds, "production_cost_usd") && haskey(ds, "generation_mw") ?
               (arr("production_cost_usd"), arr("generation_mw"), String.(ds["type"][:])) : nothing
        (; path, time=collect(ds["time"][:]), zones=String.(ds["zone"][:]), in_ny, lmp, load,
         ny_unserved=summed("unserved_mw", in_ny), neighbor_unserved=summed("unserved_mw", .!in_ny),
         interface_slack=summed("interface_slack_up_mw") .+ summed("interface_slack_down_mw"),
         reference_slack=arr("reference_bus_unserved_mw") .+ arr("reference_bus_excess_mw"),
         reserve_shortfall=summed("reserve_shortfall_mw"), cost)
    end
end

function _check_price_args(threshold, tol)
    isnan(threshold) && error("threshold must be a number of \$/MWh, or Inf to flag by penalties alone")
    tol >= 0 || error("tol must not be negative, not $tol")
end

function _penalty_table(z, threshold, tol)
    max_lmp = vec(maximum(z.lmp; dims=2))
    in_use = (z.ny_unserved .> tol) .| (z.neighbor_unserved .> tol) .| (z.interface_slack .> tol) .|
             (z.reference_slack .> tol)
    above = max_lmp .> threshold
    return DataFrame(time=z.time, ny_unserved_mw=z.ny_unserved, neighbor_unserved_mw=z.neighbor_unserved,
                     interface_slack_mw=z.interface_slack, reference_slack_mw=z.reference_slack,
                     reserve_shortfall_mw=z.reserve_shortfall, max_lmp_usd_per_mwh=max_lmp, penalty_in_use=in_use,
                     above_threshold=above, reserve_shortfall=z.reserve_shortfall .> tol, flagged=in_use .| above)
end

"""
    penalty_hours(dir; threshold=PRICE_THRESHOLD_USD_PER_MWH, tol=PENALTY_TOL_MW)

Each hour of `zonal.nc` in the results folder `dir` (a run made with `price_duals`), with its penalties and whether a
penalty may set its prices. Returns a DataFrame with one row per hour of `zonal.nc`:

- `time`: the hour, by `zonal.nc`'s timestamps;
- `ny_unserved_mw` and `neighbor_unserved_mw`: load shed in New York's zones and in the modeled neighbors'
  (`unserved_mw`, by `zone_in_new_york`);
- `interface_slack_mw`: `interface_slack_up_mw` plus `interface_slack_down_mw`, summed over the interfaces;
- `reference_slack_mw`: `reference_bus_unserved_mw` plus `reference_bus_excess_mw`;
- `reserve_shortfall_mw`: `reserve_shortfall_mw` summed over the reserves;
- `max_lmp_usd_per_mwh`: the highest zonal price, over New York's zones and the modeled neighbors';
- `penalty_in_use`: New York's shedding, the modeled neighbors' shedding, the interfaces' slack or the reference
  bus's slack above `tol` MW;
- `above_threshold`: `max_lmp_usd_per_mwh` above `threshold` \$/MWh;
- `reserve_shortfall`: a reserve shortfall above `tol` MW;
- `flagged`: `penalty_in_use` or `above_threshold`.

A penalty may also set prices in hours when it is not in use; docs/design/outputs.md (price_summary.csv and
penalty_hours.csv) gives the mechanism and the evidence. Hence `above_threshold`, the test against `threshold`
(`PRICE_THRESHOLD_USD_PER_MWH`; `Inf` turns it off). A price above `threshold` comes from a penalty or from
congestion, which can raise a bus's price above every unit's cost, unless some unit costs more than `threshold`;
`price_summary` warns when one does. The test cannot tell a penalty from congestion, so it also flags an hour whose
price congestion alone raised above `threshold`. The test acts on high prices only, so a price that a penalty pushed
below zero in an hour without a penalty in use is kept.

A reserve shortfall is counted (`reserve_shortfall`) but is not a test of its own: an hour with one is flagged when a
penalty is in use or its price passes `threshold`. In the runs that docs/design/outputs.md describes, every such
hour's price passed it; with `base_power` 100 the shortfall's own penalty is 1,000 \$/MWh.
"""
function penalty_hours(dir::AbstractString; threshold::Real=PRICE_THRESHOLD_USD_PER_MWH,
                       tol::Real=PENALTY_TOL_MW)
    _check_price_args(threshold, tol)
    return _penalty_table(_price_data(dir), threshold, tol)
end

# Load-weighted mean of p over the hours h, NaN when the weights sum to 0
function _weighted(p, w, h)
    total = sum(w[h]; init=0.0)
    return total > 0 ? sum(p[h] .* w[h]; init=0.0) / total : NaN
end

"""
    price_summary(dir; threshold=PRICE_THRESHOLD_USD_PER_MWH, cap=PRICE_CAP_USD_PER_MWH, tol=PENALTY_TOL_MW,
                  exclude_reserve_shortfall=false)

Each zone's prices, without the hours in which a penalty may set the prices, from `zonal.nc` in the results folder
`dir` (a run made with `price_duals`). `penalty_hours` flags the hours, with `threshold` and `tol`; its docstring
gives the rule, and docs/design/outputs.md the reason for it. With `exclude_reserve_shortfall`, the hours with a reserve
shortfall are left out too.

The prices are `zonal.nc`'s `lmp_usd_per_mwh`, each zone's mean of its buses' prices weighted by their load before
flexible demand moves any; the means over hours are weighted by `load_after_flex_mw`, which includes load that is
shed. New York ("NY") has in each hour the mean of its zones' prices weighted by their loads (the unweighted mean in an
hour when they have no load), and its weight is their summed load.

Returns a DataFrame with one row per zone (`zonal.nc`'s zones in its order, the neighbors included, then "NY") and
period (each month, by `zonal.nc`'s 2019 timestamps, which are UTC, then "year"), with:

- `hours`, `flagged_hours` and `reserve_shortfall_hours`: the period's hours, and those flagged or with a reserve
  shortfall;
- `mean_usd_per_mwh`, `load_weighted_usd_per_mwh` and `max_usd_per_mwh`: the mean, the load-weighted mean and the
  highest price over the hours that are kept;
- `raw_load_weighted_usd_per_mwh`: the load-weighted mean over all the period's hours, with the prices as the run
  wrote them;
- `capped_load_weighted_usd_per_mwh`: the same with each zone's price capped at `cap` \$/MWh, for costs or revenues
  that need every hour. With `cap=nothing` it is NaN.

A mean is NaN when no hour is kept or the weights sum to 0, so months the run did not simulate have counts of 0 and
NaN prices.

`price_summary` warns when a unit type's cost per MWh (`production_cost_usd` over `generation_mw`, in an hour when a
zone's units of the type generate more than 1 MW) exceeds `threshold`, since such a unit could set a price above it.
The check is approximate: the cost is an average over the zone's units of the type, which can hide a costlier unit,
and in formulations with start-up or no-load costs it includes them, so the warning can also fire for a unit whose
cost per MWh of output is below `threshold`. Without `production_cost_usd` and `generation_mw` the check is skipped,
with a warning.
"""
function price_summary(dir::AbstractString; threshold::Real=PRICE_THRESHOLD_USD_PER_MWH,
                       cap::Union{Nothing, Real}=PRICE_CAP_USD_PER_MWH, tol::Real=PENALTY_TOL_MW,
                       exclude_reserve_shortfall::Bool=false)
    _check_price_args(threshold, tol)
    cap === nothing || cap > 0 || error("cap must be above 0 \$/MWh, or nothing, not $cap")
    z = _price_data(dir)
    flags = _penalty_table(z, threshold, tol)

    if z.cost === nothing
        @warn "$(z.path) has no production_cost_usd or generation_mw; the units' costs are not checked against the " *
              "threshold"
    else
        cost, gen, types = z.cost
        worst, worst_type, worst_zone = -Inf, "", ""
        for k in axes(gen, 3), j in axes(gen, 2), t in axes(gen, 1)
            g = gen[t, j, k]
            (g > 1 && isfinite(cost[t, j, k])) || continue
            c = cost[t, j, k] / g
            c > worst && ((worst, worst_type, worst_zone) = (c, types[k], z.zones[j]))
        end
        worst > threshold && @warn "$(z.path): $worst_type units in $worst_zone cost up to " *
                                   "$(round(worst; digits=1)) \$/MWh, above the threshold of $threshold \$/MWh, " *
                                   "so some flagged hours may have prices a unit set"
    end

    # Prices and weights, hours × pools: the zones, then New York
    ny = findall(z.in_ny)
    wny = vec(sum(z.load[:, ny]; dims=2))
    weighted_ny(p) = ifelse.(wny .> 0, vec(sum(p[:, ny] .* z.load[:, ny]; dims=2)) ./ wny,
                             vec(sum(p[:, ny]; dims=2)) ./ length(ny))
    prices = hcat(z.lmp, weighted_ny(z.lmp))
    capped = fill(NaN, size(prices))
    if cap !== nothing
        c = min.(z.lmp, cap)
        capped = hcat(c, weighted_ny(c))
    end
    weights = hcat(z.load, wny)
    pools = vcat(z.zones, "NY")

    keep = .!flags.flagged .& .!(exclude_reserve_shortfall .& flags.reserve_shortfall)
    month = Dates.month.(z.time)
    out = DataFrame(zone=String[], period=String[], hours=Int[], flagged_hours=Int[], reserve_shortfall_hours=Int[],
                    mean_usd_per_mwh=Float64[], load_weighted_usd_per_mwh=Float64[], max_usd_per_mwh=Float64[],
                    raw_load_weighted_usd_per_mwh=Float64[], capped_load_weighted_usd_per_mwh=Float64[])
    for (j, pool) in enumerate(pools)
        p, w, pc = prices[:, j], weights[:, j], capped[:, j]
        for (k, period) in enumerate(PRICE_PERIODS)
            h = period == "year" ? collect(eachindex(month)) : findall(==(k), month)
            kept = h[keep[h]]
            push!(out, (pool, period, length(h), count(flags.flagged[h]), count(flags.reserve_shortfall[h]),
                        isempty(kept) ? NaN : sum(p[kept]) / length(kept), _weighted(p, w, kept),
                        isempty(kept) ? NaN : maximum(p[kept]), _weighted(p, w, h),
                        cap === nothing ? NaN : _weighted(pc, w, h)))
        end
    end
    return out
end
