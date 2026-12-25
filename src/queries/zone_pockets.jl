# Finds the groups of New York's zones that transmission limits cut off from the rest in each hour (zone_pockets), and
# counts their hours (zone_pocket_summary), from a results folder. scripts/zone_pockets.jl prints the counts
# (docs/analysis.md).

# The buses at a branch's two ends, from its name ("37-39", or "37-39~2" for a parallel circuit), in either order
function _bus_pair(branch)
    m = match(r"^(\d+)-(\d+)", branch)
    m === nothing && error("the branch name $branch does not start with two bus numbers")
    return minmax(parse(Int, m[1]), parse(Int, m[2]))
end

# Each interface's branches: from the results of a run with price_duals, or else from the run folder's mapping
function _interface_members(dir, run_dir)
    isfile(joinpath(dir, "interface_branches.csv")) && return _results_csv(dir, "interface_branches.csv")
    run_dir === nothing && error("$dir has no interface_branches.csv, which only a run with price_duals writes: give " *
                                 "the run's folder as run_dir")
    path = joinpath(run_dir, "config", "grid", "interfaceflow_mapping.csv")
    mapping = CSV.read(path, DataFrame; types=Dict(:mapping => String))
    return DataFrame(interface=["IF_$i" for i in mapping.index], branch=strip.(mapping.mapping),
                     direction=mapping.sign)
end

# The hours in which each branch is at its rating, for the branches of `table` that have one. The model limits the
# summed flow of parallel circuits, "<name>double_circuit" in branch_flows.csv, to the lowest of their ratings.
function _at_rating(dir, table, times, tol)
    rated = table[_is_limit.(table.rating_mw), :]
    at = Dict{String, BitVector}()
    isempty(rated) && return at
    flows = _results_csv(dir, "branch_flows.csv")
    flows.DateTime == times || error("$dir: the hours of branch_flows.csv are not interfaces.csv's")
    for r in eachrow(rated)
        name = hasproperty(flows, r.branch) ? r.branch : first(split(r.branch, "~")) * "double_circuit"
        circuits = rated[_bus_pair.(rated.branch) .== Ref(_bus_pair(r.branch)), :]
        rating = name == r.branch ? r.rating_mw : minimum(circuits.rating_mw)
        at[r.branch] = abs.(flows[!, name]) .>= rating - tol
    end
    return at
end

# The zones' connected groups over the edges that are not cut
function _connected_groups(zones, edges, cut)
    group = Dict(z => i for (i, z) in enumerate(zones))
    for (e, (a, b)) in enumerate(edges)
        cut[e] && continue
        old, new = group[a], group[b]
        foreach(z -> group[z] == old && (group[z] = new), zones)
    end
    return [[z for z in zones if group[z] == g] for g in unique(group[z] for z in zones)]
end

"""
    zone_pockets(dir; run_dir=nothing, tol=AT_LIMIT_TOL_MW) -> DataFrame

List, hour by hour, the groups of New York's zones that transmission limits cut off from each other.

Use it to find load pockets, zones that limits stop from importing more from the rest of New York, and zones whose
generation cannot reach the rest. Two zones are connected in an hour when a line joins them that is below its rating
and belongs to no interface at its limit, or when a chain of such lines does. When the zones split, each group is a
pocket, including the largest.

The lines to the neighbors are left out. Paths through them join the two sides of most interfaces, but power cannot be
sent over such a path at will: it divides among parallel paths by their impedance.

A limit that is reached cuts a line whether or not it changes the prices, so two pockets can have the same price.

# Arguments
- `dir`: a year's results folder.
- `run_dir`: the run's folder, which holds `config/`. Give it for a run without `price_duals`, whose results do not
  list the interfaces' lines.
- `tol`: a flow within `tol` MW of a limit, or beyond it, is at the limit (1 MW by default). A line with hourly ratings
  is compared with its fixed rating, because the results do not hold the hourly ones.

# Returns
A DataFrame with one row for each hour and pocket, for the hours in which the zones are not all connected:
- `time`: the hour, in UTC;
- `zones`: the pocket's zones, such as `"AB"`;
- `net_import_mw`: the net flow into the pocket from New York's other zones (MW), negative when it exports;
- `ny_sheds`: whether any of New York's zones sheds load in that hour; always false in a run with
  `shedding: "reference_bus"`, which places no shedding in a zone.

[`zone_pocket_summary`](@ref) counts the hours of each pocket.

# Example
```julia
pockets = ACORN.zone_pockets("runs/my_run/output/historical/1983"; run_dir="runs/my_run")
ACORN.zone_pocket_summary(pockets)
```
"""
function zone_pockets(dir::AbstractString; run_dir=nothing, tol::Real=AT_LIMIT_TOL_MW)
    tol >= 0 || error("tol must not be negative")
    path = joinpath(dir, "zonal.nc")
    isfile(path) || error("$dir has no zonal.nc")
    zones, flow, pairs, shed = NCDatasets.NCDataset(path) do ds
        in_ny = ds["zone_in_new_york"][:] .== 1
        (sort(String.(ds["zone"][:])[in_ny]), _zonal_array(ds, "flow_mw"),
         collect(zip(String.(ds["zone_pair_from"][:]), String.(ds["zone_pair_to"][:]))),
         vec(sum(_zonal_array(ds, "unserved_mw")[:, in_ny]; dims=2)))
    end
    times = NCDatasets.NCDataset(ds -> collect(ds["time"][:]), path)

    branches = _results_csv(dir, "branches.csv")
    joining = branches[in.(branches.from_zone, Ref(zones)) .& in.(branches.to_zone, Ref(zones)) .&
                       (branches.from_zone .!= branches.to_zone), :]
    edges = collect(zip(joining.from_zone, joining.to_zone))
    members = Dict{Tuple{Int, Int}, Set{String}}()
    for r in eachrow(_interface_members(dir, run_dir))
        r.direction == 0 || push!(get!(members, _bus_pair(r.branch), Set{String}()), r.interface)
    end
    reached = Dict{String, BitVector}()
    for g in groupby(_results_csv(dir, "interfaces.csv"), :interface; sort=false)
        g.DateTime == times || error("$dir: the hours of $(first(g.interface)) are not zonal.nc's")
        reached[first(g.interface)] = (_is_limit.(g.ub_mw) .& (g.flow_mw .>= g.ub_mw .- tol)) .|
                                      (_is_limit.(g.lb_mw) .& (g.flow_mw .<= g.lb_mw .+ tol))
    end
    at_rating = _at_rating(dir, joining, times, tol)
    cut = falses(length(times), length(edges))
    for (e, branch) in enumerate(joining.branch)
        for interface in get(members, _bus_pair(branch), ())
            haskey(reached, interface) && (cut[:, e] .|= reached[interface])
        end
        haskey(at_rating, branch) && (cut[:, e] .|= at_rating[branch])
    end

    label(group) = join(group, all(z -> length(z) == 1, zones) ? "" : "+")
    out = DataFrame(time=eltype(times)[], zones=String[], net_import_mw=Float64[], ny_sheds=Bool[])
    found = Dict{BitVector, Vector{Vector{String}}}()              # the same limits give the same groups
    for t in eachindex(times)
        groups = get!(() -> _connected_groups(zones, edges, cut[t, :]), found, cut[t, :])
        length(groups) > 1 || continue
        for group in groups
            into = sum(flow[t, p] * ((b in group) - (a in group)) for (p, (a, b)) in enumerate(pairs)
                       if a in zones && b in zones; init=0.0)
            push!(out, (times[t], label(group), into, shed[t] > PENALTY_TOL_MW))
        end
    end
    return out
end

"""
    zone_pocket_summary(pockets) -> DataFrame

Count the hours of each pocket that [`zone_pockets`](@ref) lists, by the direction of its net flow.

# Returns
A DataFrame with one row for each pocket and direction, from the most hours to the fewest:
- `zones`: the pocket's zones;
- `direction`: `"importing"` when `net_import_mw` is above 0, otherwise `"exporting"`;
- `hours`: the hours in which those zones are a pocket;
- `shedding_hours`: the hours among them in which New York sheds load;
- `mean_net_import_mw`: the mean of `net_import_mw` over the hours.
"""
function zone_pocket_summary(pockets)
    out = DataFrame(zones=String[], direction=String[], hours=Int[], shedding_hours=Int[], mean_net_import_mw=Float64[])
    importing = pockets.net_import_mw .> 0
    for (direction, rows) in (("importing", importing), ("exporting", .!importing))
        for g in groupby(pockets[rows, :], :zones; sort=true)
            push!(out, (first(g.zones), direction, nrow(g), count(g.ny_sheds), sum(g.net_import_mw) / nrow(g)))
        end
    end
    return sort!(out, :hours; rev=true)
end
