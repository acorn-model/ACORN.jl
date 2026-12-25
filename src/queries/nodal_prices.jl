# The price at each bus from a results folder's PowerSimulations tables (nodal_prices). scripts/nodal_prices.jl writes
# them as nodal_prices.csv (docs/analysis.md).

"""
    nodal_prices(dir; base_power=100) -> DataFrame

Compute the hourly price (LMP) at each bus from a year's results folder.

Use it to see price differences within a zone. `zonal.nc` already has each zone's price (`lmp_usd_per_mwh`) for every
run with `price_duals`: the load-weighted mean over its buses, or the plain mean in an hour when the zone has no load.

The run needs `price_duals: true` and `results_detail: "full"`.

# Arguments
- `dir`: a year's results folder.
- `base_power`: the run's `base_power` option (MVA).

# Returns
A DataFrame with one row per hour and bus, by hour and then by bus:
- `DateTime`: the hour, in UTC;
- `bus`: the bus's number;
- `zone`: its zone, or the modeled neighbor it belongs to;
- `lmp`: the price, in \\\$/MWh.

The function stops with an error if a zone's price in `zonal.nc` is outside the range of its buses' prices, which
happens when `base_power` is not the run's. A penalty may set the prices in some hours; [`penalty_hours`](@ref) flags
them.

# Example
```julia
prices = ACORN.nodal_prices("runs/my_run/output/historical/1983")
prices[prices.zone .== "J", :]
```
"""
function nodal_prices(dir::AbstractString; base_power::Real=100.0)
    balance = read_table(dir, "CopperPlateBalanceConstraint__System")
    balance === nothing && error("$dir has no prices of the system balance: the run needs price_duals true and " *
                                 "results_detail \"full\"")
    allequal(balance.name) || error("$dir: the network has $(length(unique(balance.name))) separate parts, which " *
                                    "nodal_prices does not support")
    ptdf = _results_csv(dir, "ptdf.csv")
    buses = parse.(Int, names(ptdf)[2:end])
    rows = Dict(r.branch => Float64[r[i] for i in 2:length(r)] for r in eachrow(ptdf))
    row(name) = get(() -> error("$dir: ptdf.csv has no branch $name"), rows, name)
    branch_row(name) = merged_branch_row(row, name, ptdf.branch)
    # the directed sum of the branches' rows over a table's rows `at`; an interface's links have direction 0
    function directed(table, at)
        total = zeros(length(buses))
        for r in eachrow(table[at .& (table.direction .!= 0), :])
            total .+= r.direction .* branch_row(r.branch)
        end
        return total
    end
    members = _results_csv(dir, "interface_branches.csv")
    # The constraint with tie_hurdle has the flows with the opposite sign of an interface limit's (tie_price_row)
    borders = isfile(joinpath(dir, "tie_branches.csv")) ? _results_csv(dir, "tie_branches.csv") : nothing
    tie_row(name) = borders === nothing ? error("$dir has no tie_branches.csv") :
                    .-directed(borders, borders.neighbor .== name)

    sort!(balance, :DateTime)
    times = balance.DateTime
    lmp = bus_prices(key -> read_table(dir, key), balance.value, times, buses, base_power; branch_row,
                     interface_row=name -> directed(members, members.interface .== name), tie_row)
    branches = _results_csv(dir, "branches.csv")
    zone = Dict(vcat(branches.from_bus .=> branches.from_zone, branches.to_bus .=> branches.to_zone))
    _check_zone_prices(dir, times, [zone[b] for b in buses], lmp)
    return DataFrame(DateTime=repeat(times; inner=length(buses)), bus=repeat(buses; outer=length(times)),
                     zone=repeat([zone[b] for b in buses]; outer=length(times)), lmp=vec(permutedims(lmp)))
end

# zonal.nc's price is a weighted mean of the zone's bus prices, so it lies between the lowest and the highest
function _check_zone_prices(dir, times, zones, lmp)
    path = joinpath(dir, "zonal.nc")
    isfile(path) || return
    NCDatasets.NCDataset(path) do ds
        haskey(ds, "lmp_usd_per_mwh") || return
        collect(ds["time"][:]) == times || error("$dir: the hours of results.nc are not zonal.nc's")
        means = _zonal_array(ds, "lmp_usd_per_mwh")
        for (k, name) in enumerate(String.(ds["zone"][:]))
            prices = lmp[:, zones .== name]
            isempty(prices) && continue
            tol = 1e-3 .+ 1e-5 .* abs.(means[:, k])             # zonal.nc holds single-precision numbers
            all(vec(minimum(prices; dims=2)) .- tol .<= means[:, k] .<= vec(maximum(prices; dims=2)) .+ tol) ||
                error("$path: zone $name's price is outside the range of its buses' prices; is base_power the run's?")
        end
    end
end
