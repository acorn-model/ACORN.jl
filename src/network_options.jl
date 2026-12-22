# Options this fork adds to sienna_ny, each a key in simulation.json. With a key missing, the model is upstream
# sienna_ny's.
#
#   (defaults marked *)
#   transmission_ratings      "static"* | "dynamic" hourly ratios from preprocessing/make_ratings.py:
#                             interface_ratings_<year>.csv scales the limits of New York's interfaces and
#                             line_ratings_<year>.csv the ratings of the lines that have their own rating (three border
#                             lines; both files in TIMESERIES_DIR)
#   interface_limits          "rna2026"* | "rna2020" | a CSV file in config/grid  New York's interface limits (limits.jl)
#   tie_limits                "rna2026"* | "rna2020" | "<name>_{year}.csv"  the ties' limits from NYISO's tables
#                             (limits.jl; with neighbors "nodes", hard IF_<name>_tie interfaces and the links' limits),
#                             or hourly import and export caps per Source from <name>_<year>.csv in TIMESERIES_DIR (MW
#                             columns <Source>_import, <Source>_export; with "nodes", the HQ Sources' only). ACORN 1.2's
#                             "static" and "hourly" still work until 2.0
#   neighbor_tie_caps         unset* | "hourly" | "static"  ACORN 1.2's option, until 2.0: with neighbors "nodes" and a
#                             tie_limits file, "hourly" holds the ties to ISO-NE, PJM and IESO within the file's caps
#                             (Ties_* interfaces, add_tie_caps! in neighbors.jl) and "static" within the border
#                             branches' ratings, the corridors and the links' limits (hvdc_config.csv)
#   source_schedules          "none"* | "fixed"     "fixed" fixes the flow of each Source with a column in
#                             tie_schedule_<year>.csv in TIMESERIES_DIR (MW, positive into New York, negative out) to
#                             that column in every hour, at no cost; its tie_limits caps no longer apply
#                             (attach_source_schedules!). The other Sources are unchanged
#   cut_scheduled_exports     true | false*         with source_schedules "fixed", lets the model cut a scheduled export
#                             at half of load_shed_penalty (add_export_cuts!)
#   internal_interface_slack  true* | false         false makes IF_1..IF_16 hard limits (corridors keep slack)
#   interface_penalty         $/MWh                 cost of an interface slack. Unset: load_shed_penalty applied to a
#                             per-unit slack, i.e. load_shed_penalty / base_power $/MWh
#   zonal_shedding            true | false*         a Shed_<bus> unit at every load bus, cost load_shed_penalty $/MWh
#   tie_hurdle                $/MWh (0*)            with neighbors "nodes", a cost on the net flow between New York and
#                             each neighbor (ISO-NE, PJM, IESO) in either direction, so that a region that is shedding
#                             keeps its own power (add_tie_hurdle! in neighbors.jl)
#   thermal_formulation       "basic_dispatch"* | "dispatch_no_min" | "basic_uc" | "full_load_dispatch"
#   output_floor              "practice"* | "engineering" | "none"  with full_load_dispatch, the column
#                             floor_<output_floor> of nuclear_config.csv and the neighbors' thermal_config.csv that
#                             gives the units' floors (fractions of Pmax; src/model/full_load_dispatch.jl)
#   ny_output_floor           0 .. 1                with full_load_dispatch, the floor of every New York nuclear unit,
#                             in place of output_floor's column; the neighbors' units keep output_floor's
#   floor_ramp                {"<unit type>": {"up": u, "down": d}}  with full_load_dispatch, the ramp limits of the
#                             units with a floor, in fractions of Pmax per hour; a type without an entry keeps its
#                             table's maxRamp10
#   thermal_derating          false* | 0 < q < 1    with full_load_dispatch, each thermal unit's output limited in each
#                             hour by temperature-dependent forced outages, at quantile q of each fleet's capacity out
#                             (src/model/thermal_derating.jl); needs temperature_<year>.csv in the series
#   source_reservation        true* | false         ImportExportSourceModel's binary that stops a Source importing
#                             and exporting in the same hour
#   solver                    "gurobi"* | "highs"; mip_gap (1e-2), time_limit (10000 s), threads (solver default)
#   start_step, max_steps     a window of the year: steps start_step (1) .. start_step + max_steps - 1
#   overlap_days              0* .. 31              days of the previous and next years' series around the year
#                             (src/year_overlap.jl); the outputs keep the year's hours
#   price_duals               true | false*         record balance, branch and interface duals, add zonal LMPs to
#                             zonal.nc, and write ptdf.csv and interface_branches.csv
#   results_detail            "zonal"* | "full"     "full" also writes PowerSimulations' tables to results.nc; every
#                             run writes zonal.nc and unit_summary.csv (src/zonal_results.jl)
#   export_price              $/MWh (0.01)          what an export earns; imports cost interconnect_prices (one price
#                             per neighboring system)
#   neighbors                 "sources"* | "nodes"  "nodes" builds ISO-NE, PJM (PJM_East and PJM_Rest) and IESO as
#                             load and generators at their external buses (src/neighbors.jl, docs/neighbors.md) and
#                             the links of hvdc_config.csv;
#                             only Hydro-Québec stays a Source. Needs zonal_shedding
#   neighbor_ev               true | false*         with "nodes", add neighbor_ev_<year>.csv's EV load to each
#                             region's load, without its monthly factor; no effect with "sources"
#   neighbor_renewables       "units"* | "bus"      with "nodes", "bus" builds each external bus's wind, solar and
#                             hydro units as one unit of each kind, with summed Pmax and capacity-weighted series
#   external_buses            true | false*         with "sources", true also builds the ISO-NE, PJM and IESO buses,
#                             the branches to them and the corridors; "nodes" always builds them
#   monitored_branches        "limited"* | "all"    "limited" builds flows, and flow limits where the branches have
#                             them, only for the branches that monitored_branch_set keeps (a rating, an interface, an
#                             hourly rating, two zones or regions, a parallel circuit); the others stay in the PTDF
#                             network, and their flows in branch_flows.csv are computed from the PTDF and the buses'
#                             injections (_unmonitored_flows in post_process.jl)

const THERMAL_FORMULATIONS = Dict(
    "basic_dispatch" => ThermalBasicDispatch,      # holds every unit at or above Pmin in every hour
    "dispatch_no_min" => ThermalDispatchNoMin,     # continuous, 0 to Pmax
    "basic_uc" => ThermalBasicUnitCommitment,      # on/off binaries, Pmin when on
    # continuous, each MWh at the heat rate at full output; floors for units that must keep running
    "full_load_dispatch" => ACORN.ThermalFullLoadDispatch,
)
# read_options (src/options.jl) checks thermal_formulation against ACORN.THERMAL_FORMULATION_NAMES, so the two lists
# must name the same formulations
Set(keys(THERMAL_FORMULATIONS)) == Set(ACORN.THERMAL_FORMULATION_NAMES) ||
    error("THERMAL_FORMULATIONS and ACORN.THERMAL_FORMULATION_NAMES name different formulations")

is_corridor(name) = endswith(name, "_corridor")
# The interfaces that hold the ties to ISO-NE, PJM and IESO within a tie table's limits (neighbors "nodes"), hard as
# the branch ratings they replace
is_tie_limit(name) = startswith(name, "IF_") && endswith(name, "_tie")
# The interfaces that hold the ties to a neighbor within its hourly caps (neighbors "nodes", tie_limits "hourly",
# neighbor_tie_caps "hourly")
is_tie_cap(name) = startswith(name, "Ties_")
# The interfaces that limit rated branches' flows to their ratings (branch_rating_interfaces)
is_branch_rating(name) = startswith(name, "BR_")
# The ratings (MW) that branch_rating_interfaces moved to interfaces, by branch: the branches are built unrated, and
# branches.csv reports these ratings
const BRANCH_RATINGS = Dict{String, Float64}()

"""
    branch_rating_interfaces(df_branch, names)

The interfaces that limit the flows of branch_config.csv's branches (`df_branch`, named `names`) to their ratings
when the branches are built unrated, with transmission_ratings "static", branch_flow_limits "auto" and price_duals
false. A branch with a rating (rating_A, MW; 0 or 99999 for none) gets `BR_<branch>`, over the branch alone, with
limits of minus and plus its rating. Circuits that join the same two buses in the same direction, which
PowerNetworkMatrices merges into one flow, get one interface, `BR_<first circuit>`, over all of them, with the
lowest of their ratings (99999 MW for an unrated circuit): the limit PowerSimulations 0.33.5's StaticBranch puts on
the merged flow. Returns (name, direction mapping, rating) for each interface, in the order of the branches.
"""
function branch_rating_interfaces(df_branch, names)
    rating(i) = df_branch.rating_A[i] != 0.0 ? Float64(df_branch.rating_A[i]) : 99999.0     # as the branches are built
    circuits = Dict{Tuple{Int, Int}, Vector{Int}}()
    for i in 1:nrow(df_branch)
        push!(get!(circuits, (df_branch.from[i], df_branch.to[i]), Int[]), i)
    end
    interfaces = Tuple{String, Dict{String, Float64}, Float64}[]
    for idx in sort(collect(values(circuits)); by=first)
        any(i -> rating(i) < 99000.0, idx) || continue
        push!(interfaces, ("BR_" * names[first(idx)], Dict(names[i] => 1.0 for i in idx), minimum(rating.(idx))))
    end
    return interfaces
end

_ts(name, values) =
    PSY.SingleTimeSeries(name, TimeArray(model_hours(), Float64.(values)); scaling_factor_multiplier=nothing)

"""
    attach_interface_ratings!(sys, df, file, internal_names; static=String[])

Attach the hourly derating of the internal interfaces, as fractions of their static limits, from `df` (`file`, read
with `read_hourly_csv`). The same ratio scales both directions. An interface without a column keeps ratio 1 (it still
needs the series: VariableMaxInterfaceFlow is applied to every internal interface), with a warning unless it is in
`static`, as the interface between PJM_East and PJM_Rest is.
"""
function attach_interface_ratings!(sys, df, file, internal_names; static=String[])
    for name in internal_names
        iface = PSY.get_component(PSY.TransmissionInterface, sys, name)
        if name in static
            ratio = ones(nrow(df))
        elseif name in names(df)
            ratio = Float64.(df[!, name])
        else
            @warn "No column for $name in $file: its limits stay static"
            ratio = ones(nrow(df))
        end
        all(0.0 .<= ratio .<= 1.0) || error("$name ratings in $file must lie in [0, 1]")
        PSY.add_time_series!(sys, iface, _ts("max_active_power_flow_limit", ratio))
        PSY.add_time_series!(sys, iface, _ts("min_active_power_flow_limit", ratio))
        println("  $name: rating ratio min $(round(minimum(ratio); digits=3)), mean $(round(sum(ratio) / length(ratio); digits=3))")
    end
    return
end

"""
    attach_line_ratings!(sys, df, file; dropped=String[], replaced=String[])

Attach the hourly derating of individual Lines ("dynamic_line_ratings", a fraction of the static rating) from `df`
(`file`, read with `read_hourly_csv`). Columns for the branches in `dropped` (not built because external_buses is
false) and in `replaced` (built unrated, since a tie table's limits replace their ratings) are skipped.
"""
function attach_line_ratings!(sys, df, file; dropped=String[], replaced=String[])
    gone = intersect(names(df), dropped)
    isempty(gone) || println("  No dynamic ratings for $(join(gone, ", ")): not built without external buses")
    unrated = intersect(names(df), replaced)
    isempty(unrated) ||
        println("  No dynamic ratings for $(join(unrated, ", ")): the tie table's limits replace their ratings")
    skipped = union(gone, unrated)
    for name in setdiff(names(df), skipped)
        line = PSY.get_component(PSY.Line, sys, name)
        line === nothing && error("$file has a column for $name, which is not a Line in the system")
        ratio = Float64.(df[!, name])
        all(0.0 .<= ratio .<= 1.0) || error("$name ratings in $file must lie in [0, 1]")
        PSY.add_time_series!(sys, line, _ts("dynamic_line_ratings", ratio))
    end
    println("  Dynamic ratings on $(ncol(df) - length(skipped)) lines")
    return
end

"""
    attach_tie_limits!(sys, df, file, static)

Attach hourly import and export caps per Source from `df` (`file`, read with `read_hourly_csv`; MW columns
<Source>_import and <Source>_export), checked against the static caps in `static` (columns source, import_mw,
export_mw: the interconnect table).

PSI multiplies both series by the Source's `active_power_limits.max`, so they are stored as fractions of it. In
FULL_SIMULATION.jl that field is given in MW on a 100 MVA device base, so it reads as 100 x the MW cap; the static
caps are enforced by the offer curves' breakpoints ([0, import_mw], [0, export_mw]). Dividing by the field itself
gives the hourly caps in MW whatever value the field holds.
"""
function attach_tie_limits!(sys, df, file, static)
    caps = Dict(r.source => r for r in eachrow(static))
    PSY.set_units_base_system!(sys, PSY.UnitSystem.NATURAL_UNITS)
    for src in PSY.get_components(PSY.Source, sys)
        name = PSY.get_name(src)
        if name in SCHEDULED_SOURCES
            println("  $name: follows its schedule, so its caps in $file are not used")
            continue
        end
        cols = ("$(name)_import", "$(name)_export")
        all(c -> c in names(df), cols) || error("$file has no columns $(cols) for $name")
        multiplier = PSY.get_active_power_limits(src).max     # natural units, the same field PSI multiplies by
        imp, exp_ = Float64.(df[!, cols[1]]), Float64.(df[!, cols[2]])
        s = caps[name]
        (all(0.0 .<= imp .<= s.import_mw + 1e-6) && all(0.0 .<= exp_ .<= s.export_mw + 1e-6)) ||
            error("$name caps in $file must lie within its static limits [0, $(s.import_mw)] and [0, $(s.export_mw)] MW")
        PSY.add_time_series!(sys, src, _ts("max_active_power_out", imp ./ multiplier))
        PSY.add_time_series!(sys, src, _ts("max_active_power_in", exp_ ./ multiplier))
        println("  $name: mean import cap $(round(sum(imp) / length(imp); digits=1)) of $(s.import_mw) MW, " *
                "mean export cap $(round(sum(exp_) / length(exp_); digits=1)) of $(s.export_mw) MW")
    end
    return
end

# The Sources whose flow follows a fixed hourly schedule (source_schedules "fixed", attach_source_schedules!)
const SCHEDULED_SOURCES = Set{String}()

"""
    attach_source_schedules!(sys, df, file, static)

Fix the hourly flow of each Source with a column in `df` (`file`, read with `read_hourly_csv`; MW, positive into New
York, negative out of it) to that column, and return those columns. `static` (columns source, import_mw, export_mw)
holds the Sources' static caps. Columns that name no Source in the system are left out.

PowerSimulations 0.33.5 builds a Source only with ImportExportSourceModel, which bounds its import and export from
above by the series max_active_power_out and max_active_power_in. Each scheduled Source gets the schedule's positive
part as the first and its negative part as the second (as fractions of `active_power_limits.max`, as in
`attach_tie_limits!`), and the construct_device! method below bounds both from below by the same parameters, so the
flow equals the schedule in every hour of every step. Its offer curves cost 0 \$/MWh and reach at least the schedule's
peaks, so the objective has no import cost or export revenue for it, and a schedule above the static caps is
followed, with a warning.
"""
function attach_source_schedules!(sys, df, file, static)
    caps = Dict(r.source => r for r in eachrow(static))
    PSY.set_units_base_system!(sys, PSY.UnitSystem.NATURAL_UNITS)
    empty!(SCHEDULED_SOURCES)
    for src in PSY.get_components(PSY.Source, sys)
        name = PSY.get_name(src)
        name in names(df) || continue
        s = df[!, name]
        all(x -> !ismissing(x) && isfinite(x), s) || error("$name schedule in $file has missing or non-finite values")
        imp, exp_ = max.(Float64.(s), 0.0), max.(-Float64.(s), 0.0)
        c = caps[name]
        over = count((imp .> c.import_mw + 1e-6) .| (exp_ .> c.export_mw + 1e-6))
        over > 0 && @warn "$name: the schedule in $file exceeds its static caps ($(c.import_mw) MW import, " *
                          "$(c.export_mw) MW export) in $over hours; the Source follows the schedule"
        multiplier = PSY.get_active_power_limits(src).max     # natural units, the same field PSI multiplies by
        multiplier > 0 || error("$name has no import cap, so its schedule can't be attached")
        PSY.add_time_series!(sys, src, _ts("max_active_power_out", imp ./ multiplier))
        PSY.add_time_series!(sys, src, _ts("max_active_power_in", exp_ ./ multiplier))
        curve(cap) = PSY.CostCurve(value_curve=PSY.PiecewiseIncrementalCurve(0.0, [0.0, cap], [0.0]))
        PSY.set_operation_cost!(src, PSY.ImportExportCost(;
            import_offer_curves=curve(max(c.import_mw, maximum(imp))),
            export_offer_curves=curve(max(c.export_mw, maximum(exp_)))))
        push!(SCHEDULED_SOURCES, name)
        println("  $name: fixed to its schedule in $file, mean $(round(sum(s) / length(s); digits=1)) MW, " *
                "$(count(<(0), s)) hours of export, at no cost")
    end
    unused = setdiff(names(df), SCHEDULED_SOURCES)
    isempty(unused) || println("  No Source for the columns $(join(unused, ", ")) of $file: not used")
    return df[!, sort(collect(SCHEDULED_SOURCES))]
end

struct SourceScheduleConstraint <: PSI.ConstraintType end

# Lower bounds for the scheduled Sources (attach_source_schedules!): imports at least max_active_power_out's parameter
# and exports at least max_active_power_in's, the parameters whose upper bounds PSI adds, which it updates every step.
# PSI's own lower-bound helper for time-series parameters (add_parameterized_lower_bound_range_constraints) fails in
# 0.33.5 (it refers to an undefined type), so the constraints are written here as PSI writes the upper bounds. This
# method is more specific than PSI's (PTDF network model only) and runs PSI's first.
function PSI.construct_device!(
    container::PSI.OptimizationContainer,
    sys::PSY.System,
    stage::PSI.ModelConstructStage,
    model::PSI.DeviceModel{PSY.Source, PSI.ImportExportSourceModel},
    network_model::PSI.NetworkModel{PSI.PTDFPowerModel},
)
    invoke(PSI.construct_device!,
           Tuple{PSI.OptimizationContainer, PSY.System, PSI.ModelConstructStage,
                 PSI.DeviceModel{PSY.Source, PSI.ImportExportSourceModel},
                 PSI.NetworkModel{<:PSI.PM.AbstractActivePowerModel}},
           container, sys, stage, model, network_model)
    names = [PSY.get_name(d) for d in PSI.get_available_components(model, sys) if PSY.get_name(d) in SCHEDULED_SOURCES]
    isempty(names) && return
    time_steps = PSI.get_time_steps(container)
    jump_model = PSI.get_jump_model(container)
    for (V, P, meta) in ((PSI.ActivePowerOutVariable, PSI.ActivePowerOutTimeSeriesParameter, "out"),
                         (PSI.ActivePowerInVariable, PSI.ActivePowerInTimeSeriesParameter, "in"))
        var = PSI.get_variable(container, V(), PSY.Source)
        param_container = PSI.get_parameter(container, P(), PSY.Source)
        mult = PSI.get_multiplier_array(param_container)
        con = PSI.add_constraints_container!(container, SourceScheduleConstraint(), PSY.Source, names, time_steps;
                                             meta=meta)
        for name in names
            param = PSI.get_parameter_column_refs(param_container, name)
            for t in time_steps
                con[name, t] = JuMP.@constraint(jump_model, var[name, t] >= mult[name, t] * param[t])
            end
        end
    end
    return
end

# --- cut_scheduled_exports: cut a scheduled export before shedding load ---

"""
The cost of cutting a scheduled export in \$/MWh, which FULL_SIMULATION.jl sets from `export_cut_cost` before the model
is built and `ACORNProblem`'s build reads (src/hydro_periods.jl). At 0 the schedule holds in every hour.
"""
const EXPORT_CUT_COST = Ref(0.0)

"""
    export_cut_cost(load_shed_penalty)

The cost of cutting a scheduled export: half that of shedding load, so an export is cut where a MWh of it saves more
than half a MWh of shedding. A cost just below `load_shed_penalty` would leave exports in place while load is shed: with
a line at its limit, or energy moved between hours through storage, a MWh cut saves less than a MWh of shedding.
"""
export_cut_cost(load_shed_penalty) = load_shed_penalty / 2

struct ScheduledExportCut <: PSI.VariableType end

"""
    add_export_cuts!(container, cost)

Let the scheduled Sources export less than their schedules (`attach_source_schedules!`), at `cost` \$/MWh. For each
Source and hour, the lower bound on the export x_t, which the schedule s_t sets, becomes x_t + c_t >= s_t, with the cut
c_t >= 0 and cost × c_t in the objective. The upper bound x_t <= s_t stays, and so do the imports' bounds.
"""
function add_export_cuts!(container, cost)
    PSI.get_resolution(container) == Dates.Millisecond(Dates.Hour(1)) ||
        error("cut_scheduled_exports costs \$/MWh over hourly steps, so the model's resolution must be 1 hour")
    PSI.has_container_key(container, SourceScheduleConstraint, PSY.Source, "in") || return
    con = PSI.get_constraint(container, SourceScheduleConstraint(), PSY.Source, "in")
    names, time_steps = axes(con)
    jm = PSI.get_jump_model(container)
    cut = PSI.add_variable_container!(container, ScheduledExportCut(), PSY.Source, names, time_steps)
    per_unit_cost = cost * PSI.get_base_power(container)   # flows are in per unit of the system base
    for name in names, t in time_steps
        cut[name, t] = JuMP.@variable(jm, base_name="ScheduledExportCut_$(name)_$(t)", lower_bound=0.0)
        JuMP.set_normalized_coefficient(con[name, t], cut[name, t], 1.0)
        PSI.add_to_objective_invariant_expression!(container, per_unit_cost * cut[name, t])
        # The first step's objective is already in JuMP (add_tie_hurdle! in neighbors.jl)
        JuMP.set_objective_coefficient(jm, cut[name, t], per_unit_cost)
    end
    println("  Scheduled exports can be cut at $(cost) \$/MWh: $(join(names, ", "))")
    return
end

"""
    add_shed_units!(sys, bus_load, bus_zone, penalty)

Add a Shed_<bus> unit at each load bus: 0 to the bus's peak load, linear cost `penalty` \$/MWh, no ramp limit. With
hard interfaces, load in a load pocket (NYC, Long Island) can only go unserved at its own buses: the network slack
that PSI adds sits at the PTDF reference bus, and its injection would have to cross the same binding interface.
`add_shed_limits!` limits each unit's output in each hour to its bus's load in that hour after flexible demand.
Returns a table of the units.
"""
function add_shed_units!(sys, bus_load, bus_zone, penalty)
    PSY.set_units_base_system!(sys, PSY.UnitSystem.NATURAL_UNITS)
    rows = DataFrame(unit=String[], bus=Int[], zone=String[], peak_load_mw=Float64[])
    for b in sort(collect(keys(bus_load)))
        peak = maximum(bus_load[b])
        peak > 0 || continue
        bus = first(PSY.get_components(x -> PSY.get_number(x) == b, PSY.ACBus, sys))
        name = "Shed_$(b)"
        unit = PSY.ThermalStandard(;
            name=name, available=true, status=true, bus=bus,
            active_power=0.0, reactive_power=0.0,
            rating=peak / base_power,
            active_power_limits=(min=0.0, max=peak / base_power),
            reactive_power_limits=nothing, ramp_limits=nothing,
            operation_cost=PSY.ThermalGenerationCost(;
                variable=PSY.CostCurve(PSY.LinearCurve(Float64(penalty))),
                fixed=0.0, start_up=0.0, shut_down=0.0),
            base_power=base_power, time_limits=nothing,
            prime_mover_type=PSY.PrimeMovers.OT, fuel=PSY.ThermalFuels.OTHER,
            time_at_status=999.0,
        )
        PSY.add_component!(sys, unit)
        push!(rows, (name, b, bus_zone[b], peak))
    end
    println("  Added $(nrow(rows)) zonal shedding units at $(penalty) \$/MWh")
    return rows
end

struct ShedLoadLimitConstraint <: PSI.ConstraintType end

"""
    add_shed_limits!(container, sys)

For each Shed_<bus> unit (`add_shed_units!`) and hour t of the horizon, limit its output p_t to the bus's load after
flexible demand: p_t + Σ (d_t - r_t) <= L_t, summed over the bus's flexible demand devices, with d_t, r_t and L_t as
in src/flexible_demand.jl. L_t is the parameter of the bus's StandardLoad `load_<bus>`, which PowerSimulations updates
at each step. Without the limit a unit could shed up to the bus's peak load in any hour, and shedding above the hour's
load would act as generation at the shedding penalty. `ACORNProblem`'s build adds the limit for every value of
`thermal_formulation`.
"""
function add_shed_limits!(container, sys)
    G, L, F = PSY.ThermalStandard, PSY.StandardLoad, PSY.ShiftablePowerLoad
    units = [u for u in PSY.get_components(PSY.get_available, G, sys) if startswith(PSY.get_name(u), "Shed_")]
    isempty(units) && return
    time_steps = PSI.get_time_steps(container)
    jm = PSI.get_jump_model(container)
    p = PSI.get_variable(container, PSI.ActivePowerVariable(), G)
    load = PSI.get_parameter(container, PSI.ActivePowerTimeSeriesParameter(), L)
    load_mult = PSI.get_parameter_multiplier_array(container, PSI.ActivePowerTimeSeriesParameter(), L)
    loads = Set(axes(load_mult)[1])
    # each bus's flexible demand devices, when the model has them
    flex = Dict{Int, Vector{String}}()
    d = r = nothing
    if PSI.has_container_key(container, FlexLoadDeferred, F)
        d = PSI.get_variable(container, FlexLoadDeferred(), F)
        r = PSI.get_variable(container, FlexLoadAdded(), F)
        for n in axes(d)[1]
            push!(get!(flex, PSY.get_number(PSY.get_bus(PSY.get_component(F, sys, n))), String[]), n)
        end
    end
    con = PSI.add_constraints_container!(container, ShedLoadLimitConstraint(), G, PSY.get_name.(units), time_steps)
    for u in units
        name, b = PSY.get_name(u), PSY.get_number(PSY.get_bus(u))
        ln = "load_$(b)"
        ln in loads || error("zonal_shedding: $(name) has no load $(ln) at its bus to limit its output")
        refs = PSI.get_parameter_column_refs(load, ln)
        devs = get(flex, b, String[])
        for t in time_steps
            shifted = isempty(devs) ? zero(JuMP.AffExpr) : sum(d[n, t] - r[n, t] for n in devs)
            # the load's multiplier is minus its largest value, since it enters the power balance as a withdrawal
            con[name, t] = JuMP.@constraint(jm, p[name, t] + shifted <= -load_mult[ln, t] * refs[t])
        end
    end
    return
end

"""
    set_interface_models!(template, sys; dynamic, internal_slack, duals)

Set one ServiceModel per interface. The interfaces of interfaceflow_limits.csv (IF_1..IF_16) are
VariableMaxInterfaceFlow when `dynamic` is true (IF_14's hourly ratio stays 1), with or without slack; the import
corridors (IF_<area>_corridor) keep ConstantMaxInterfaceFlow with slack; a tie table's limits (IF_<name>_tie) and the
branch ratings (BR_<branch>) are ConstantMaxInterfaceFlow without slack; the hourly tie caps (Ties_*) are
VariableMaxInterfaceFlow with slack.
"""
function set_interface_models!(template, sys; dynamic::Bool, internal_slack::Bool, duals::Bool)
    for iface in PSY.get_components(PSY.TransmissionInterface, sys)
        name = PSY.get_name(iface)
        corridor = is_corridor(name)
        tie_cap = is_tie_cap(name)
        # a branch's rating stays what the branch's own limits are: static and without slack, as are the tie
        # table's limits that replace border branches' ratings
        fixed = is_branch_rating(name) || is_tie_limit(name)
        formulation = (tie_cap || (dynamic && !corridor && !fixed)) ? VariableMaxInterfaceFlow :
                      ConstantMaxInterfaceFlow
        set_service_model!(template, ServiceModel(PSY.TransmissionInterface, formulation, name;
            use_slacks=!fixed && (corridor || tie_cap || internal_slack),
            duals=duals ? [InterfaceFlowLimit] : DataType[]))
    end
    return
end

# PSI 0.33.5 bug: with VariableMaxInterfaceFlow, each named ServiceModel's argument stage adds the limit parameters
# for every available TransmissionInterface rather than its own, so a second interface throws "... is already
# stored", and corridors without the series fail the "Not all TransmissionInterfaces devices have time series"
# check. This method is the same as PSI's except that it adds parameters only for the model's own interface. It is
# more specific than PSI's (PTDF network models only), so PSI's method still serves other network models.
function PSI.construct_service!(
    container::PSI.OptimizationContainer,
    sys::PSY.System,
    ::PSI.ArgumentConstructStage,
    model::PSI.ServiceModel{PSY.TransmissionInterface, PSI.VariableMaxInterfaceFlow},
    devices_template::Dict{Symbol, PSI.DeviceModel},
    incompatible_device_types::Set{<:DataType},
    network_model::PSI.NetworkModel{<:PSI.AbstractPTDFModel},
)
    interfaces = PSI.get_available_components(model, sys)
    name = PSI.get_service_name(model)
    interface = PSY.get_component(PSY.TransmissionInterface, sys, name)
    if PSI.get_use_slacks(model)
        @assert PSY.get_available(interface)
        PSI.transmission_interface_slacks!(container, interface)
    end
    PSI.lazy_container_addition!(
        container,
        PSI.InterfaceTotalFlow(),
        PSY.TransmissionInterface,
        PSY.get_name.(interfaces),
        PSI.get_time_steps(container),
    )
    ts_names = unique(PSY.get_name.(PSY.get_time_series_keys(interface)))
    for ts in ("min_active_power_flow_limit", "max_active_power_flow_limit")
        ts in ts_names || error("TransmissionInterface $name has no time series $ts (VariableMaxInterfaceFlow)")
    end
    PSI.add_parameters!(container, PSI.MinInterfaceFlowLimitParameter, interface, model)
    PSI.add_parameters!(container, PSI.MaxInterfaceFlowLimitParameter, interface, model)
    PSI.add_feedforward_arguments!(container, model, interface)
    return
end

# HVDC links in an interface. Under PTDF, PSI 0.33.5 sums an interface's flow from its branches' PTDFBranchFlow
# expressions, which a link does not have, so the links of an interface (with their directions) are listed here by
# interface name (add_tie_caps! in neighbors.jl), and this method, more specific than PSI's (PTDFPowerModel only), adds
# their flows to the interface's expression after PSI has added the AC branches'. An interface with links only lists
# one AC branch with direction 0, and PSI's method is skipped for it. With no interface listed, the method is PSI's.
const INTERFACE_LINKS = Dict{String, Vector{Pair{String, Float64}}}()

function PSI.add_to_expression!(
    container::PSI.OptimizationContainer,
    ::Type{PSI.InterfaceTotalFlow},
    ::Type{PSI.PTDFBranchFlow},
    service::PSY.TransmissionInterface,
    model::PSI.ServiceModel{PSY.TransmissionInterface, PSI.VariableMaxInterfaceFlow},
    network_model::PSI.NetworkModel{PSI.PTDFPowerModel},
)
    name = PSY.get_name(service)
    links = get(INTERFACE_LINKS, name, nothing)
    if links === nothing || any(!iszero, values(PSY.get_direction_mapping(service)))
        invoke(PSI.add_to_expression!,
               Tuple{PSI.OptimizationContainer, Type{PSI.InterfaceTotalFlow}, Type{PSI.PTDFBranchFlow},
                     PSY.TransmissionInterface, PSI.ServiceModel{PSY.TransmissionInterface, PSI.VariableMaxInterfaceFlow},
                     PSI.NetworkModel{<:PSI.AbstractPTDFModel}},
               container, PSI.InterfaceTotalFlow, PSI.PTDFBranchFlow, service, model, network_model)
    end
    links === nothing && return
    expression = PSI.get_expression(container, PSI.InterfaceTotalFlow(), PSY.TransmissionInterface)
    flow = PSI.get_variable(container, PSI.FlowActivePowerVariable(), PSY.TwoTerminalGenericHVDCLine)
    for (link, direction) in links, t in PSI.get_time_steps(container)
        JuMP.add_to_expression!(expression[name, t], flow[link, t], direction)
    end
    return
end

# PSI 0.33.5 bug: interface limits (InterfaceFlowLimit) and PTDF branch limits (FlowRateConstraint) are stored in
# constraint containers keyed "ub" and "lb", but PSI makes their dual containers with no key (and, for an interface,
# passes all interfaces where it expects one), so requesting these duals fails. These methods make each dual
# container with the same key and axes as its constraint container; PSI's generic dual computation then fills them.
# Results: InterfaceFlowLimit__TransmissionInterface__ub/lb and FlowRateConstraint__Line/Transformer2W__ub/lb.
function _add_duals_like_constraints!(container, ::Type{C}, ::Type{T}) where {C, T}
    duals = PSI.get_duals(container)
    constraints = PSI.get_constraints(container)
    for meta in ("ub", "lb")
        key = PSI.ConstraintKey(C, T, meta)
        (haskey(duals, key) || !haskey(constraints, key)) && continue
        PSI.add_dual_container!(container, C, T, axes(constraints[key])...; meta=meta)
    end
    return
end

function PSI.add_constraint_dual!(
    container::PSI.OptimizationContainer,
    sys::PSY.System,
    model::PSI.ServiceModel{PSY.TransmissionInterface, D},
) where {D <: Union{PSI.ConstantMaxInterfaceFlow, PSI.VariableMaxInterfaceFlow}}
    for c in PSI.get_duals(model)
        _add_duals_like_constraints!(container, c, PSY.TransmissionInterface)
    end
    return
end

function PSI.add_constraint_dual!(
    container::PSI.OptimizationContainer,
    sys::PSY.System,
    model::PSI.DeviceModel{T, PSI.StaticBranch},
) where {T <: PSY.ACTransmission}
    for c in PSI.get_duals(model)
        _add_duals_like_constraints!(container, c, T)
    end
    return
end

"""
    monitored_branch_set(sys; line_ratio=nothing)

The names of the Lines and Transformer2Ws whose flows the model builds with monitored_branches "limited". It keeps a
branch for any of five reasons; the first three cover every branch whose flow a constraint other than a 99999 MW limit
uses:

- "rating": a rating in the network data (below 99000 MW), whether the branch keeps it or a `BR_` interface holds it
  (BRANCH_RATINGS);
- "interface": a branch of a TransmissionInterface: the `BR_` interfaces, `IF_1` to `IF_16`, the corridors and the
  `Ties_` interfaces;
- "hourly rating": a column of `line_ratio`, the hourly ratings of transmission_ratings "dynamic";
- "areas": a branch joining two areas (New York's zones or the neighbor regions), so that the flows between areas in
  zone_flows.csv, zonal.nc, neighbors.csv and results.nc are the model's own;
- "parallel": a circuit joining the same two buses as another. PowerNetworkMatrices merges the circuits of one
  direction into one flow, `<first circuit>double_circuit`, which PowerSimulations builds if any of them is kept;
  keeping them all keeps that merged flow in branch_flows.csv, as with "all".

A branch kept for none of them has a rating of 99999 MW, which never binds, and joins two buses of one area. Prints how
many branches each reason keeps. Call it once the system has all its interfaces; check_monitored_branches checks the
built model.
"""
function monitored_branch_set(sys; line_ratio=nothing)
    branches = vcat(collect(PSY.get_components(PSY.Line, sys)), collect(PSY.get_components(PSY.Transformer2W, sys)))
    in_interface = Set{String}()
    for iface in PSY.get_components(PSY.TransmissionInterface, sys)
        union!(in_interface, keys(PSY.get_direction_mapping(iface)))
    end
    buses(br) = (PSY.get_number(PSY.get_arc(br).from), PSY.get_number(PSY.get_arc(br).to))
    circuits = Dict{Tuple{Int, Int}, Int}()      # branches between each pair of buses
    for br in branches
        pair = minmax(buses(br)...)
        circuits[pair] = get(circuits, pair, 0) + 1
    end
    area(bus) = PSY.get_name(PSY.get_area(bus))
    hourly = line_ratio === nothing ? String[] : names(line_ratio)
    kinds = ("rating", "interface", "hourly rating", "areas", "parallel")
    reasons = Dict(r => 0 for r in kinds)
    keep = Set{String}()
    PSY.with_units_base(sys, PSY.UnitSystem.NATURAL_UNITS) do
        for br in branches
            name = PSY.get_name(br)
            why = [PSY.get_rating(br) < 99000.0 || haskey(BRANCH_RATINGS, name) ? "rating" : "",
                   name in in_interface ? "interface" : "",
                   name in hourly ? "hourly rating" : "",
                   area(PSY.get_arc(br).from) != area(PSY.get_arc(br).to) ? "areas" : "",
                   circuits[minmax(buses(br)...)] > 1 ? "parallel" : ""]
            filter!(!isempty, why)
            isempty(why) && continue
            push!(keep, name)
            foreach(r -> reasons[r] += 1, why)
        end
    end
    println("Monitored branches: $(length(keep)) of $(length(branches)) (" *
            join(["$(r) $(reasons[r])" for r in kinds], ", ") * "; a branch can have several reasons)")
    return keep
end

"""
    branch_flow_key(name, built)

The name of the flow that the model builds for branch `name`, among the PTDFBranchFlow names `built`: `name` itself,
or, for a circuit of a parallel pair that PowerSimulations merged, the merged flow `<first circuit>double_circuit`
(its circuits are `<first circuit>` and `<first circuit>~<k>`). `nothing` if the model has no flow for the branch.
"""
function branch_flow_key(name, built)
    name in built && return name
    for n in built
        endswith(n, "double_circuit") || continue
        m = chop(n; tail=length("double_circuit"))
        (name == m || startswith(name, m * "~")) && return n
    end
    return nothing
end

"""
    check_monitored_branches(model, sys; line_ratio=nothing)

Stop the run if the built DecisionModel `model` lacks the flow of a branch whose flow a constraint uses: a branch
with a rating in the network data, in a TransmissionInterface, or with an hourly rating (`line_ratio`), as
monitored_branch_set lists them. PowerSimulations 0.33.5 sums an interface's flow over the branches that the branch
models' filter keeps and leaves out the others without a warning, and it builds no flow limit for a branch that the
filter drops. A merged parallel circuit's flow, `<first circuit>double_circuit`, counts for each of its circuits.
"""
function check_monitored_branches(model, sys; line_ratio=nothing)
    container = PSI.get_optimization_container(model)
    built = Set{String}()
    for T in (PSY.Line, PSY.Transformer2W)
        PSI.has_container_key(container, PSI.PTDFBranchFlow, T) || continue
        union!(built, axes(PSI.get_expression(container, PSI.PTDFBranchFlow(), T), 1))
    end
    has_flow(name) = branch_flow_key(name, built) !== nothing
    needed = Set{String}()
    for iface in PSY.get_components(PSY.TransmissionInterface, sys)
        union!(needed, keys(PSY.get_direction_mapping(iface)))
    end
    union!(needed, keys(BRANCH_RATINGS))
    line_ratio === nothing || union!(needed, names(line_ratio))
    PSY.with_units_base(sys, PSY.UnitSystem.NATURAL_UNITS) do
        for T in (PSY.Line, PSY.Transformer2W), br in PSY.get_components(T, sys)
            PSY.get_rating(br) < 99000.0 && push!(needed, PSY.get_name(br))
        end
    end
    # the branches of the system only: line_ratio can name branches not built without the external buses
    all_branches = Set(PSY.get_name(br) for T in (PSY.Line, PSY.Transformer2W) for br in PSY.get_components(T, sys))
    missing_flows = sort([b for b in needed if b in all_branches && !has_flow(b)])
    isempty(missing_flows) ||
        error("monitored_branches \"limited\" left out the flows of $(length(missing_flows)) branches that a " *
              "constraint uses (a rating, an interface or an hourly rating): $(join(missing_flows, ", "))")
    println("  The model has the flows of all $(length(intersect(needed, all_branches))) branches that a constraint " *
            "uses; it builds $(length(built)) flows, one for each merged parallel circuit")
    return
end

"""
    write_price_inputs(ptdf, sys, dir)

Write the inputs for nodal prices (scripts/nodal_prices.py) to `dir`: `ptdf.csv`, the PTDF of every branch (rows) for
every bus (columns: bus numbers), and `interface_branches.csv`, each interface's branches and directions.
"""
function write_price_inputs(ptdf, sys, dir)
    buses = sort(PSY.get_number.(PSY.get_components(PSY.ACBus, sys)))
    branches = vcat(collect(PSY.get_components(PSY.Line, sys)), collect(PSY.get_components(PSY.Transformer2W, sys)))
    df = DataFrame(branch=PSY.get_name.(branches))
    for b in buses
        df[!, string(b)] = [ptdf[PSY.get_name(br), b] for br in branches]
    end
    CSV.write(joinpath(dir, "ptdf.csv"), df)
    rows = DataFrame(interface=String[], branch=String[], direction=Float64[])
    for iface in PSY.get_components(PSY.TransmissionInterface, sys), (br, d) in PSY.get_direction_mapping(iface)
        push!(rows, (PSY.get_name(iface), br, Float64(d)))
    end
    CSV.write(joinpath(dir, "interface_branches.csv"), rows)
    if TIE_HURDLE[] > 0
        ties = DataFrame(neighbor=String[], branch=String[], direction=Float64[])
        for (g, b) in sort(collect(tie_borders(sys))), (br, d) in b.branches
            push!(ties, (g, br, d))
        end
        CSV.write(joinpath(dir, "tie_branches.csv"), ties)
    end
    return
end
