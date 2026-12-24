# Counts the hours each interface and import is at its limit while New York sheds load (limits_in_shedding), and sets
# two runs' totals side by side (compare_results), from results folders. scripts/compare_results.jl runs
# compare_results on two year folders or on those that two batches have in common (docs/analysis.md).

"""How close an interface's flow must be to its limit, in MW, to count as at the limit: 1, well above the solver's
tolerance and small beside the interfaces' limits. A Source whose cap is 0 is at it in every such hour."""
const AT_LIMIT_TOL_MW = 1.0

# The values that stand for no limit: 9999 MW, either way, in the interface tables (docs/inputs.md), and a blank rating
# for an unrated line (neighbor_ties.csv); 99999 MW is ACORN's rating for one. A limit between the two numbers is a real
# one, such as IF_14's 10778 MW.
_is_limit(::Missing) = false
_is_limit(mw) = !(isapprox(abs(mw), 9999; atol=0.5) || abs(mw) >= 99998)

# A results file, compressed or not. Without `types`, CSV.jl can take a table's branch names for dates ("1-2").
const _RESULTS_NAMES = Dict(c => String for c in
                            (:branch, :interface, :from_zone, :to_zone, :region, :tie, :source, :zone))
function _results_csv(dir, name)
    for path in (joinpath(dir, name), joinpath(dir, name * ".gz"))
        isfile(path) && return CSV.read(path, DataFrame; types=_RESULTS_NAMES, validate=false)
    end
    error("$dir has no $name")
end

# Hourly shedding summed over `zones` (New York's when nothing), with the hours
function _shed_hours(dir, zones)
    path = joinpath(dir, "zonal.nc")
    isfile(path) || error("$dir has no zonal.nc")
    NCDatasets.NCDataset(path) do ds
        names = String.(ds["zone"][:])
        counted = zones === nothing ? names[ds["zone_in_new_york"][:] .== 1] :
                  unique(zones isa AbstractString ? [zones] : String.(collect(zones)))
        unknown = setdiff(counted, names)
        isempty(unknown) || error("$path has no zone $(join(unknown, ", "))")
        isempty(counted) && error("$path: no zones to count shedding in")
        shed = vec(sum(_zonal_array(ds, "unserved_mw")[:, in.(names, Ref(counted))]; dims=2))
        any(isnan, shed) && error("$path: unserved_mw has NaN values")
        slack = sum(_zonal_array(ds, "reference_bus_unserved_mw"))
        slack > PENALTY_TOL_MW && @warn("$path has $(round(slack; digits=1)) MWh of unserved load at the reference " *
                                        "bus, which no zone's shedding includes (shedding is \"reference_bus\", or " *
                                        "the Shed_ units were not enough)")
        return (; time=collect(ds["time"][:]), shed)
    end
end

# The zone pairs each interface's branches join, in the interface's direction ("E-F+E-G"), from interface_branches.csv,
# which only a run with price_duals has. Results from ACORN 1.3 or earlier can have interfaces for links (Ties_*), which
# list a border branch with direction 0 as a placeholder; it says nothing about the link's zones.
function _interface_zones(dir, branches)
    isfile(joinpath(dir, "interface_branches.csv")) || return Dict{String, String}()
    zones = Dict(r.branch => (r.from_zone, r.to_zone) for r in eachrow(branches))
    pairs = Dict{String, Vector{String}}()
    for r in eachrow(_results_csv(dir, "interface_branches.csv"))
        haskey(zones, r.branch) && r.direction != 0 || continue
        from, to = zones[r.branch]
        push!(get!(pairs, r.interface, String[]), r.direction > 0 ? "$from-$to" : "$to-$from")
    end
    return Dict(k => join(sort!(unique(v)), "+") for (k, v) in pairs)
end

# Rows beyond the interfaces: a tie table's limits on the lines are the IF_<name>_tie interfaces. A fixed-price
# import is at its cap in any hour when the cap is 0, and in every hour when it has a schedule. With
# transmission_ratings "dynamic", a side without a limit has a row too, since the hourly ratios scale the 9999 MW that
# stands for no limit.
"""
    limits_in_shedding(dir; zones=nothing, tol=AT_LIMIT_TOL_MW) -> DataFrame

Count the hours each transmission limit is reached, over the run and while load is shed.

Use it to see which limits are reached when New York, or a part of it, cannot serve its load. The run needs
`shedding: "every_bus"`, the default. With `"reference_bus"` the model does not place unserved load in a zone, so the
function does not count it, and it warns when there is any.

A flow at its limit does not by itself show that the limit causes the shedding. With several limits reached in the
same hour, or with the whole system short, raising one may change nothing. In a run with `price_duals`, equal prices
in the zones at the two ends of an interface mean that raising its limit slightly would not lower the cost.

# Arguments
- `dir`: a year's results folder.
- `zones`: the zones whose shedding counts, New York's by default; `zones=["A", "B", "C"]` counts the hours in which
  zones A to C shed load. An hour counts when the zones together shed more than $(`PENALTY_TOL_MW`) MW.
- `tol`: a flow within `tol` MW of a limit, or beyond it, is at the limit (1 MW by default).

# Returns
A DataFrame with one row for each interface and side that has a limit in some hour. Rows follow for the limits on
imports: each link to a modeled neighbor, each border line with a rating, and each fixed-price import at its import
cap. A fixed-price import whose cap is 0, or that follows a schedule, counts as at its cap in every hour. The columns
are:
- `interface`: the interface, line, link or fixed-price import;
- `zone_pairs`: the zones its branches join, in the interface's direction, such as `"E-F+E-G"` (empty in a run
  without `price_duals`); for a fixed-price import, its zone;
- `side`: `"upper"`, flow in the interface's direction, or `"lower"`, flow against it; imports are `"upper"`;
- `mean_limit_mw`: the limit (MW), averaged over the hours that have one; negative for `"lower"`;
- `hours_at_limit`: the hours at the limit in the run;
- `shedding_hours`: the hours in which `zones` shed load, the same in every row;
- `shedding_hours_at_limit`: the shedding hours at the limit;
- `shed_mwh_at_limit`: the energy `zones` shed in those hours (MWh);
- `share_of_shed_mwh`: its fraction of all they shed (NaN when they shed none).

# Example
```julia
lim = ACORN.limits_in_shedding("runs/my_run/output/historical/1983"; zones=["J", "K"])
sort(lim, :shedding_hours_at_limit; rev=true)[1:5, [:interface, :side, :hours_at_limit, :shedding_hours_at_limit]]
```
"""
function limits_in_shedding(dir::AbstractString; zones=nothing, tol::Real=AT_LIMIT_TOL_MW)
    tol >= 0 || error("tol must not be negative")
    s = _shed_hours(dir, zones)
    shedding = s.shed .> PENALTY_TOL_MW
    total = sum(s.shed[shedding]; init=0.0)
    hour = Dict(t => i for (i, t) in enumerate(s.time))
    out = DataFrame(interface=String[], zone_pairs=String[], side=String[], mean_limit_mw=Float64[],
                    hours_at_limit=Int[], shedding_hours=Int[], shedding_hours_at_limit=Int[],
                    shed_mwh_at_limit=Float64[], share_of_shed_mwh=Float64[])
    function add(name, pair, side, times, limit, reached)
        at = [get(hour, t, 0) for t in times]
        (any(iszero, at) || length(at) != length(s.time) || !allunique(at)) &&
            error("$dir: the hours of $name are not zonal.nc's")
        limited = _is_limit.(limit)
        any(limited) || return
        binds = limited .& reached
        in_shed = binds .& shedding[at]
        mwh = sum(s.shed[at][in_shed]; init=0.0)
        push!(out, (name, pair, side, sum(limit[limited]) / count(limited), count(binds), count(shedding),
                    count(in_shed), mwh, total > 0 ? mwh / total : NaN))
    end

    branches = _results_csv(dir, "branches.csv")
    pairs = _interface_zones(dir, branches)
    for g in groupby(_results_csv(dir, "interfaces.csv"), :interface; sort=false)
        name = first(g.interface)
        add(name, get(pairs, name, ""), "upper", g.DateTime, g.ub_mw, g.flow_mw .>= g.ub_mw .- tol)
        add(name, get(pairs, name, ""), "lower", g.DateTime, g.lb_mw, g.flow_mw .<= g.lb_mw .+ tol)
    end
    if any(isfile, joinpath.(dir, ("neighbor_ties.csv", "neighbor_ties.csv.gz")))
        zone = Dict(vcat(branches.from_bus .=> branches.from_zone, branches.to_bus .=> branches.to_zone))
        for g in groupby(_results_csv(dir, "neighbor_ties.csv"), :tie; sort=false)
            add(first(g.tie), "$(first(g.region))-$(zone[first(g.ny_bus)])", "upper", g.DateTime, g.rating_mw,
                g.flow_to_ny_mw .>= g.rating_mw .- tol)
        end
    end
    for g in groupby(_results_csv(dir, "ties.csv"), :source; sort=false)
        add(first(g.source), first(g.zone), "upper", g.DateTime, g.import_cap_mw,
            g.import_mw .>= g.import_cap_mw .- tol)
    end
    return out
end

# A run's hours and weather year, its totals as (quantity, item) => value in the order they are listed, and the zones of
# its limits' items, which are kept apart so that a run without them still matches one that has them
function _run_totals(dir)
    path = joinpath(dir, "zonal.nc")
    isfile(path) || error("$dir has no zonal.nc")
    totals = Pair{Tuple{String, String}, Float64}[]
    time, year = NCDatasets.NCDataset(path) do ds
        zones, in_ny = String.(ds["zone"][:]), ds["zone_in_new_york"][:] .== 1
        add(quantity, item, v) = push!(totals, (quantity, item) => v)
        unserved = _zonal_array(ds, "unserved_mw")
        add("unserved_mwh", "NY", sum(unserved[:, in_ny]))
        foreach(i -> add("unserved_mwh", zones[i], sum(unserved[:, i])), eachindex(zones))
        add("unserved_mwh", "reference bus", sum(_zonal_array(ds, "reference_bus_unserved_mw")))
        add("shedding_hours", "NY", count(>(PENALTY_TOL_MW), vec(sum(unserved[:, in_ny]; dims=2))))
        # Net imports into New York: from each modeled neighbor over the lines and links, and from the Sources
        flow = _zonal_array(ds, "flow_mw")
        from, to = String.(ds["zone_pair_from"][:]), String.(ds["zone_pair_to"][:])
        ny = Set(zones[in_ny])
        for region in zones[.!in_ny]
            v = sum(sum(flow[:, p]) * ((to[p] in ny) - (from[p] in ny)) for p in eachindex(from)
                    if region in (from[p], to[p]) && ((from[p] in ny) != (to[p] in ny)); init=0.0)
            add("net_import_mwh", region, v)
        end
        add("net_import_mwh", "Sources", sum(_zonal_array(ds, "source_import_mw")[:, in_ny]) -
                                          sum(_zonal_array(ds, "source_export_mw")[:, in_ny]))
        gen = _zonal_array(ds, "generation_mw")
        for (k, type) in enumerate(String.(ds["type"][:]))
            add("generation_mwh", type, sum(gen[:, in_ny, k]))
        end
        add("co2_t", "NY", sum(_zonal_array(ds, "co2_t")[:, in_ny]))
        return collect(ds["time"][:]), get(ds.attrib, "year", missing)
    end
    zones = Dict{String, String}()
    for r in eachrow(limits_in_shedding(dir))
        item = "$(r.interface) $(r.side)"
        isempty(r.zone_pairs) || (zones[item] = " ($(r.zone_pairs))")
        push!(totals, ("limit_mw", item) => r.mean_limit_mw, ("hours_at_limit", item) => r.hours_at_limit,
              ("shedding_hours_at_limit", item) => r.shedding_hours_at_limit)
    end
    return (; time, year, totals, zones)
end

"""
    compare_results(a, b) -> DataFrame

Set the totals of two runs of the same hours side by side, with the difference between them.

Use it to see what one change did, such as one weather year simulated with two sets of interface limits. The runs'
options and input tables are not compared: check them before giving a cause for a difference.

# Arguments
- `a`, `b`: two results folders with the same hours. Two different weather years compare too, with a warning, since
  every run's hours carry 2019 timestamps.

# Returns
A DataFrame with one row per quantity and item, and the columns `quantity`, `item`, `a`, `b` and `change` (`b` minus
`a`). The quantities are:

| `quantity` | Items |
|:---|:---|
| `unserved_mwh` | load shed in New York (`"NY"`), each zone and each modeled neighbor; `"reference bus"` |
| `shedding_hours` | the hours New York sheds more than $(`PENALTY_TOL_MW`) MW |
| `net_import_mwh` | New York's net imports from each modeled neighbor, and from fixed-price trade (`"Sources"`) |
| `generation_mwh` | New York's generation by type |
| `co2_t` | New York's fossil CO2 (t) |
| `limit_mw`, `hours_at_limit`, `shedding_hours_at_limit` | each transmission limit, by side, from [`limits_in_shedding`](@ref) with its defaults |

A lower limit is negative, so a negative change in it is a looser limit. For an item that only one run has, the
other's generation and hours at a limit are 0, and any other value is NaN. The item `"reference bus"` is unserved
load that the model did not place in a zone, which is all of it in a run with `shedding: "reference_bus"`.

# Example
```julia
cmp = ACORN.compare_results("out_a/1983", "out_b/1983")
cmp[cmp.quantity .== "generation_mwh", :]
```
"""
function compare_results(a::AbstractString, b::AbstractString)
    ra, rb = _run_totals(a), _run_totals(b)
    ra.time == rb.time || error("$a and $b do not have the same hours")
    isequal(ra.year, rb.year) || @warn("$a and $b simulate different years: $(ra.year) and $(rb.year)")
    da, db, zones = Dict(ra.totals), Dict(rb.totals), merge(rb.zones, ra.zones)
    keys_ab = unique(vcat(first.(ra.totals), first.(rb.totals)))
    order = Dict(q => i for (i, q) in enumerate(unique(first.(keys_ab))))
    sort!(keys_ab; by=k -> order[k[1]])                 # stable, so items keep the order of the runs' files
    value(d, k) = get(d, k, k[1] in ("generation_mwh", "hours_at_limit", "shedding_hours_at_limit") ? 0.0 : NaN)
    va, vb = value.(Ref(da), keys_ab), value.(Ref(db), keys_ab)
    return DataFrame(quantity=first.(keys_ab), item=[i * get(zones, i, "") for (_, i) in keys_ab], a=va, b=vb,
                     change=vb .- va)
end
