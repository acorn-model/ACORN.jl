# Counts the hours each interface and import is at its limit while New York sheds load (limits_in_shedding), and sets
# runs' totals side by side (run_totals, and compare_results for two runs), from results folders. scripts/run_totals.jl
# and scripts/compare_results.jl print these two tables (docs/analysis.md).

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

# Quantities whose missing value is 0: a run without a unit type, a tie or a limit has none of it
const _ZERO_WITHOUT = ("generation_mwh", "hydrogen_mwh", "net_import_mwh", "import_mwh", "export_mwh",
                       "hours_at_limit", "shedding_hours_at_limit")

# A run's hours and weather year, its totals as (quantity, item) => value in the order they are listed, and the zones of
# its limits' items, which are kept apart so that a run without them still matches one that has them. Without `limits`,
# the totals leave out each limit's.
function _run_totals(dir; limits=true)
    path = joinpath(dir, "zonal.nc")
    isfile(path) || error("$dir has no zonal.nc")
    totals = Pair{Tuple{String, String}, Float64}[]
    add(quantity, item, v) = push!(totals, (quantity, item) => v)
    ties = _results_csv(dir, "ties.csv")
    time, year = NCDatasets.NCDataset(path) do ds
        zones, in_ny = String.(ds["zone"][:]), ds["zone_in_new_york"][:] .== 1
        unserved = _zonal_array(ds, "unserved_mw")
        add("unserved_mwh", "NY", sum(unserved[:, in_ny]))
        foreach(i -> add("unserved_mwh", zones[i], sum(unserved[:, i])), eachindex(zones))
        add("unserved_mwh", "reference bus", sum(_zonal_array(ds, "reference_bus_unserved_mw")))
        haskey(ds, "reference_bus_excess_mw") &&
            add("excess_mwh", "reference bus", sum(_zonal_array(ds, "reference_bus_excess_mw")))
        shed = vcat("NY" => vec(sum(unserved[:, in_ny]; dims=2)), [zones[i] => unserved[:, i] for i in eachindex(zones)])
        foreach(((item, mw),) -> add("shedding_hours", item, count(>(PENALTY_TOL_MW), mw)), shed)
        foreach(((item, mw),) -> add("peak_shed_mw", item, maximum(mw; init=0.0)), shed)
        # Hourly net imports into New York from each modeled neighbor over the lines and links, and from the Sources
        flow = _zonal_array(ds, "flow_mw")
        from, to = String.(ds["zone_pair_from"][:]), String.(ds["zone_pair_to"][:])
        ny = Set(zones[in_ny])
        net = map(zones[.!in_ny]) do region
            joins = [p for p in eachindex(from)
                     if region in (from[p], to[p]) && ((from[p] in ny) != (to[p] in ny))]
            region => sum((flow[:, p] .* ((to[p] in ny) - (from[p] in ny)) for p in joins); init=zeros(size(flow, 1)))
        end
        foreach(((region, mw),) -> add("net_import_mwh", region, sum(mw)), net)
        add("net_import_mwh", "Sources", sum(_zonal_array(ds, "source_import_mw")[:, in_ny]) -
                                          sum(_zonal_array(ds, "source_export_mw")[:, in_ny]))
        by_source = groupby(ties, :source; sort=false)
        foreach(((region, mw),) -> add("import_mwh", region, sum(max.(mw, 0))), net)
        foreach(g -> add("import_mwh", first(g.source), sum(g.import_mw)), by_source)
        foreach(((region, mw),) -> add("export_mwh", region, sum(max.(.-mw, 0))), net)
        foreach(g -> add("export_mwh", first(g.source), sum(g.export_mw)), by_source)
        gen, types = _zonal_array(ds, "generation_mw"), String.(ds["type"][:])
        for (k, type) in enumerate(types)
            add("generation_mwh", type, sum(gen[:, in_ny, k]))
        end
        k = findfirst(==("hydrogen"), types)
        if k !== nothing
            foreach(i -> in_ny[i] && add("hydrogen_mwh", zones[i], sum(gen[:, i, k])), eachindex(zones))
            add("hydrogen_peak_mw", "NY", maximum(sum(gen[:, in_ny, k]; dims=2); init=0.0))
        end
        add("co2_t", "NY", sum(_zonal_array(ds, "co2_t")[:, in_ny]))
        haskey(ds, "co2_biogenic_t") && add("co2_biogenic_t", "NY", sum(_zonal_array(ds, "co2_biogenic_t")[:, in_ny]))
        return collect(ds["time"][:]), get(ds.attrib, "year", missing)
    end
    _add_curtailment!(add, dir)
    _add_solution!(add, dir)
    zones = Dict{String, String}()
    limits || return (; time, year, totals, zones)
    for r in eachrow(limits_in_shedding(dir))
        item = "$(r.interface) $(r.side)"
        isempty(r.zone_pairs) || (zones[item] = " ($(r.zone_pairs))")
        push!(totals, ("limit_mw", item) => r.mean_limit_mw, ("hours_at_limit", item) => r.hours_at_limit,
              ("shedding_hours_at_limit", item) => r.shedding_hours_at_limit)
    end
    return (; time, year, totals, zones)
end

# The energy that New York's wind, solar and hydro could have generated and did not, as a share of what was available
function _add_curtailment!(add, dir)
    isfile(joinpath(dir, "curtailment_summary.csv")) || return
    for g in groupby(_results_csv(dir, "curtailment_summary.csv"), :type; sort=false)
        available = sum(g.available_mwh)
        available > 0 && add("curtailed_share", String(first(g.type)), sum(g.curtailed_mwh) / available)
    end
end

# How the run went: its steps, those the solver did not solve to optimality, the objective and the time
function _add_solution!(add, dir)
    if isfile(joinpath(dir, "timing.json"))
        t = JSON.parsefile(joinpath(dir, "timing.json"))
        add("run", "steps", t["steps"])
        add("run", "objective, summed over steps", t["objective_total"])
        add("run", "seconds to simulate", t["execute_seconds"])
    end
    if isfile(joinpath(dir, "optimizer_stats.csv"))
        stats = _results_csv(dir, "optimizer_stats.csv")
        # MathOptInterface's termination status, as its number (1 is OPTIMAL)
        add("run", "steps not optimal", count(!=(1), stats.termination_status))
    end
end

# The totals of several runs as a table: `quantity`, `item`, then a column of values per run, in the order of `names`
function _side_by_side(runs, names)
    totals, zones = [Dict(r.totals) for r in runs], merge(reverse([r.zones for r in runs])...)
    items = unique(reduce(vcat, [first.(r.totals) for r in runs]))
    order = Dict(q => i for (i, q) in enumerate(unique(first.(items))))
    sort!(items; by=k -> order[k[1]])                   # stable, so items keep the order of the runs' files
    out = DataFrame(quantity=first.(items), item=[i * get(zones, i, "") for (_, i) in items])
    for (name, t) in zip(names, totals)
        out[!, name] = [get(t, k, k[1] in _ZERO_WITHOUT ? 0.0 : NaN) for k in items]
    end
    return out
end

"""
    run_totals(dir) -> DataFrame
    run_totals(label => dir, ...) -> DataFrame

List the totals of a run, or of several side by side: load shed, trade, generation, CO2, curtailment, and the solver's
results and run time.

Use [`compare_results`](@ref) for the difference between two runs, which also lists the transmission limits.

# Arguments
- `dir`: a year's results folder.
- `label => dir`: the name of a run's column and its folder. The runs can cover different hours or years.

# Returns
A DataFrame with one row per quantity and item: the columns `quantity` and `item`, then a column of values for each
run (`value` for a single folder). The quantities are:

| `quantity` | Items |
|:---|:---|
| `unserved_mwh` | load shed in New York's zones together (`"NY"`), each zone and each modeled neighbor; unserved load at the `"reference bus"`, which `"NY"` leaves out |
| `excess_mwh` | generation beyond load at the `"reference bus"` |
| `shedding_hours` | the hours in which New York, each zone and each modeled neighbor shed more than $(`PENALTY_TOL_MW`) MW |
| `peak_shed_mw` | the most load that each of them sheds in an hour |
| `net_import_mwh` | New York's net imports from each modeled neighbor, and from fixed-price trade (`"Sources"`) |
| `import_mwh`, `export_mwh` | the same trade by direction: each modeled neighbor's hourly net flow, and each fixed-price tie |
| `generation_mwh` | New York's generation by type |
| `hydrogen_mwh` | generation of New York's hydrogen units, by zone |
| `hydrogen_peak_mw` | the most that New York's hydrogen units together generate in an hour |
| `co2_t`, `co2_biogenic_t` | New York's fossil and biogenic CO2 (t) |
| `curtailed_share` | the fraction of New York's available energy that is curtailed, for `wind`, `solar_upv`, `hydro` and `behind_meter` (distributed solar and small hydro) |
| `run` | the number of steps, the number not solved to optimality, the objective summed over steps (\$) and the seconds to simulate |

For an item that a run does not have, its trade, generation and hydrogen are 0, and any other value is NaN. Each step's
objective covers its whole `horizon`, so with a `horizon` of 48 hours and an `interval` of 24 most hours count twice in
the sum, which is not the year's cost.

# Example
```julia
ACORN.run_totals("base" => "out_a/1983", "more storage" => "out_b/1983", "new line" => "out_c/1983")
```
"""
function run_totals(runs::Pair...)
    isempty(runs) && error("run_totals needs a results folder")
    labels = [string(label) for (label, _) in runs]
    allunique(labels) && isdisjoint(labels, ("quantity", "item")) ||
        error("each run needs a label of its own, other than \"quantity\" and \"item\"")
    return _side_by_side([_run_totals(dir; limits=false) for (_, dir) in runs], labels)
end
run_totals(dir::AbstractString) = run_totals("value" => dir)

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

- those of [`run_totals`](@ref);
- `limit_mw`, `hours_at_limit` and `shedding_hours_at_limit` for each transmission limit, by side, from
  [`limits_in_shedding`](@ref) with its defaults.

A lower limit is negative, so a negative change in it is a looser limit. For an item that only one run has, the
other's trade, generation, hydrogen and hours at a limit are 0, and any other value is NaN. The item
`"reference bus"` is unserved load that the model did not place in a zone, which is all of it in a run with
`shedding: "reference_bus"`.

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
    out = _side_by_side((ra, rb), ("a", "b"))
    out.change = out.b .- out.a
    return out
end
