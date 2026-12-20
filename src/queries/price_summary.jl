# Flags the hours whose prices a penalty sets (penalty_hours) and summarizes each zone's prices without them, by
# month and for the year (price_summary), from a results folder's zonal.nc. scripts/price_summary.jl writes the table
# as price_summary.csv (docs/outputs.md).

"""
The price above which an hour is flagged, in \$/MWh: 1,000, the penalty on a reserve shortfall (PowerSimulations'
constant, 10^5 per unit of a 100 MVA base) and the offer cap of FERC Order No. 831 (2016). In runs of weather year
1994 on the least-cost portfolios of four GenX scenarios, the other penalties were 5,000 \$/MWh and no unit type cost
more than 781 \$/MWh, a modeled neighbor's hydrogen units. `price_summary` warns when a run has a unit type that costs
more.
"""
const PRICE_THRESHOLD_USD_PER_MWH = 1000.0

"""The price at which `price_summary`'s capped mean caps each zone's price, in \$/MWh: FERC Order No. 831's offer cap
of 1,000 (offers whose costs are verified may go up to 2,000)."""
const PRICE_CAP_USD_PER_MWH = 1000.0

"""The smallest shedding, slack or shortfall, in MW, that counts as a penalty in use."""
const PENALTY_TOL_MW = 0.01

const PRICE_PERIODS = vcat(Dates.monthabbr.(1:12), "year")

# The penalty quantities penalty_hours reads; results written before a variable was added lack it
const PENALTY_VARIABLES = ("unserved_mw", "interface_slack_up_mw", "interface_slack_down_mw",
                           "reference_bus_unserved_mw", "reference_bus_excess_mw", "reserve_shortfall_mw")

# zonal.nc's prices, loads and penalty quantities, with time first; absent penalty variables are 0
function _price_data(dir)
    path = joinpath(dir, "zonal.nc")
    isfile(path) || error("$dir has no zonal.nc")
    NCDatasets.NCDataset(path) do ds
        haskey(ds, "lmp_usd_per_mwh") ||
            error("$path has no lmp_usd_per_mwh: the run was made without price_duals, so it has no prices")
        time = collect(ds["time"][:])
        nt = length(time)
        lmp = _zonal_array(ds, "lmp_usd_per_mwh")
        any(isnan, lmp) && error("$path: lmp_usd_per_mwh has NaN values")
        missing_vars = filter(v -> !haskey(ds, v), collect(PENALTY_VARIABLES))
        isempty(missing_vars) ||
            @warn "$path has no $(join(missing_vars, ", ")); price_summary counts them as 0"
        hourly(name) = haskey(ds, name) ? _zonal_array(ds, name) : zeros(nt)
        # Summed over the variable's other dimension (zone, interface or reserve)
        summed(name, cols=:) = haskey(ds, name) ? vec(sum(_zonal_array(ds, name)[:, cols]; dims=2)) : zeros(nt)
        in_ny = ds["zone_in_new_york"][:] .== 1
        any(in_ny) || error("$path has no zone with zone_in_new_york 1")
        load = haskey(ds, "load_after_flex_mw") ? _zonal_array(ds, "load_after_flex_mw") :
               error("$path has no load_after_flex_mw, which weights the prices")
        any(isnan, load) && error("$path: load_after_flex_mw has NaN values")
        cost = haskey(ds, "production_cost_usd") && haskey(ds, "generation_mw") ?
               (_zonal_array(ds, "production_cost_usd"), _zonal_array(ds, "generation_mw"), String.(ds["type"][:])) :
               nothing
        (; path, time, zones=String.(ds["zone"][:]), in_ny, lmp, load,
         ny_unserved=haskey(ds, "unserved_mw") ? summed("unserved_mw", in_ny) : zeros(nt),
         neighbor_unserved=haskey(ds, "unserved_mw") ? summed("unserved_mw", .!in_ny) : zeros(nt),
         interface_slack=summed("interface_slack_up_mw") .+ summed("interface_slack_down_mw"),
         reference_slack=hourly("reference_bus_unserved_mw") .+ hourly("reference_bus_excess_mw"),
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

The hours whose prices a penalty may set, from `zonal.nc` in the results folder `dir` (a run made with
`price_duals`). Returns a DataFrame with one row per hour of `zonal.nc`:

- `time`: the hour, by `zonal.nc`'s timestamps;
- `ny_unserved_mw` and `neighbor_unserved_mw`: load shed in New York's zones and in the modeled neighbors'
  (`unserved_mw`, by `zone_in_new_york`);
- `interface_slack_mw`: `interface_slack_up_mw` plus `interface_slack_down_mw`, summed over the interfaces;
- `reference_slack_mw`: `reference_bus_unserved_mw` plus `reference_bus_excess_mw`;
- `reserve_shortfall_mw`: `reserve_shortfall_mw` summed over the reserves;
- `max_lmp_usd_per_mwh`: the highest zonal price, over New York's zones and the neighbors';
- `penalty_in_use`: New York's shedding, the neighbors' shedding, the interfaces' slack or the reference bus's slack
  above `tol` MW;
- `above_threshold`: `max_lmp_usd_per_mwh` above `threshold` \$/MWh;
- `reserve_shortfall`: a reserve shortfall above `tol` MW;
- `flagged`: `penalty_in_use` or `above_threshold`.

A penalty sets prices beyond the hours it is in use. Flexible demand and storage carry the value of shed load to
other hours of the same optimization, which looks `horizon` hours ahead. In runs of weather year 1994 on the
least-cost portfolios of four GenX scenarios, flagging only the hours with a penalty in use left 4 to 94 hours in a
year in which a New York zone's price was above 1,000 \$/MWh with no reserve shortfall; all but 3 of them were within
24 hours of shedding, and in every one New York's flexible demand was moving load. Hence the second test, against
`threshold` (`PRICE_THRESHOLD_USD_PER_MWH`; `Inf` turns it off). Unless a unit costs more, which `price_summary`
checks, a price above it comes from a penalty or from congestion, which can raise a bus's price above every unit's
cost. A reserve shortfall is reported but not flagged: its penalty, 1,000 \$/MWh, is closer to the shortage prices of
real markets.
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

Each zone's prices, without the hours whose prices a penalty may set, from `zonal.nc` in the results folder `dir` (a
run made with `price_duals`). `penalty_hours` flags the hours, with `threshold` and `tol`; its docstring gives the
rule and the reason for it. With `exclude_reserve_shortfall`, the hours with a reserve shortfall are left out too.

The prices are `zonal.nc`'s `lmp_usd_per_mwh`, each zone's load-weighted mean of its buses' prices, and the weights
are `load_after_flex_mw`. New York ("NY") has in each hour the mean of its zones' prices weighted by their loads (the
unweighted mean in an hour when they have no load), and its weight is their summed load.

Returns a DataFrame with one row per zone (`zonal.nc`'s zones in its order, the neighbors included, then "NY") and
period (each month, by `zonal.nc`'s 2019 timestamps, then "year"), with:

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
and in formulations with start-up or no-load costs it includes them.
"""
function price_summary(dir::AbstractString; threshold::Real=PRICE_THRESHOLD_USD_PER_MWH,
                       cap::Union{Nothing, Real}=PRICE_CAP_USD_PER_MWH, tol::Real=PENALTY_TOL_MW,
                       exclude_reserve_shortfall::Bool=false)
    _check_price_args(threshold, tol)
    cap === nothing || cap > 0 || error("cap must be above 0 \$/MWh, or nothing, not $cap")
    z = _price_data(dir)
    flags = _penalty_table(z, threshold, tol)

    if z.cost !== nothing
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
