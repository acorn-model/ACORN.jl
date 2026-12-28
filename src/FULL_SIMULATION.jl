# src/run_year.jl
const SCRIPT_START = time()   # timing.json's first stage, packages, starts here; Julia's own startup is in no stage
using CSV, DataFrames, Dates, JSON, NCDatasets, Statistics, TimeSeries
using InfrastructureSystems, PowerSystems, PowerSimulations
using JuMP, StorageSystemsSimulations, HydroPowerSimulations   # the solver package is loaded below, from "solver"
# the options and the input check (src/options.jl, src/inputs.jl), thermal_formulation "full_load_dispatch" and
# thermal_derating (src/model/)
import ACORN

const PSY = PowerSystems
const PSI = PowerSimulations
const IS  = InfrastructureSystems

ENV["SIENNA_RANDOM_SEED"] = "12345"

# Two orders in the model would otherwise change from run to run, and with them, where a step has several optimal
# solutions, the one the solver returns, which the later steps inherit through the storage and hydro levels:
# - PowerSimulations orders a time series parameter's JuMP parameters by the series' UUIDs, which InfrastructureSystems
#   draws from UUIDs.uuid4(), whose generator no seed reaches. Here they come from a generator seeded with
#   SIENNA_RANDOM_SEED.
# - StorageSystemsSimulations orders a storage unit's reserve variables and constraints by a Set of the reserves, which
#   hashes them by their memory addresses. Here a service is hashed by its UUID.
import Random
isdefined(IS, :make_uuid) || error("InfrastructureSystems.make_uuid is gone, so the UUIDs can't be seeded")
let rng = Random.Xoshiro(IS.get_random_seed())
    @eval IS make_uuid() = UUIDs.uuid4($rng)
end
Base.hash(s::PSY.Service, h::UInt) = hash(IS.get_uuid(s), h)

include(joinpath(@__DIR__, "parsing_utils.jl"))
include(joinpath(@__DIR__, "year_overlap.jl"))
include(joinpath(@__DIR__, "network_options.jl"))
include(joinpath(@__DIR__, "post_process.jl"))
include(joinpath(@__DIR__, "neighbors.jl"))
include(joinpath(@__DIR__, "hydro_periods.jl"))
include(joinpath(@__DIR__, "flexible_demand.jl"))
include(joinpath(@__DIR__, "added_loads.jl"))
include(joinpath(@__DIR__, "load_cut_back.jl"))
include(joinpath(@__DIR__, "zonal_results.jl"))

# timing.json records each stage's seconds and the process's peak memory up to the stage's end. Sys.maxrss() never
# decreases, so the last stage that raised it set the peak.
stage_marks = Tuple{String, Float64, Int}[("start", SCRIPT_START, 0)]
mark_stage!(name) = push!(stage_marks, (name, time(), Int(Sys.maxrss())))
mark_stage!("packages")


# Reserve requirements and the units that provide them count only the components for which `keep` is true (with
# neighbors "modeled", New York's). A requirement is in per unit of the system's `base_power` (MW).
function add_reserves(sys; base_power, reg_frac=0.05, spin_frac=0.10, keep=x -> true)
    PSY.set_units_base_system!(sys, UnitSystem.NATURAL_UNITS)

    # --- Reg_Up: 5% of the buses' load, which is net of distributed solar and small hydro by now ---
    loads = collect(get_components(keep, StandardLoad, sys))
    ts_ts = get_time_series_timestamps(SingleTimeSeries, loads[1], "max_active_power")
    reg_ts = sum(get_time_series_values(SingleTimeSeries, l, "max_active_power") for l in loads) .* reg_frac

    reg = PSY.VariableReserve{ReserveUp}(
        name="Reg_Up", available=true, time_frame=60,
        requirement=maximum(reg_ts)/base_power,
        deployed_fraction=0.0, max_participation_factor=0.5,
        max_output_fraction=0.5, sustained_time=3600.0)
    
    add_service!(sys, reg, get_components(x -> keep(x) && !(x isa StaticLoad) && !(x isa PSY.Source),
                                          StaticInjection, sys))
    #add_service!(sys, reg, get_components(x -> x isa ThermalGen, StaticInjection, sys))

    
    add_time_series!(sys, reg,
        SingleTimeSeries("requirement", TimeArray(ts_ts, reg_ts ./ maximum(reg_ts)),
                         scaling_factor_multiplier=get_requirement))

    # --- Flex_Up: 10% of available renewable output ---
    rens = collect(get_components(x -> keep(x) && get_available(x), PSY.RenewableGen, sys))
    if !isempty(rens)
        spin_ts = sum(get_time_series_values(SingleTimeSeries, r, "max_active_power") for r in rens) .* spin_frac
        spin = PSY.VariableReserve{ReserveUp}(
            name="Flex_Up", available=true, time_frame=60.0,
            requirement=maximum(spin_ts)/base_power,
            deployed_fraction=0.0, max_participation_factor=0.5,
            max_output_fraction=1.0, sustained_time=3600.0)
        add_service!(sys, spin, get_components(x -> keep(x) && !(x isa StaticLoad) && !(x isa RenewableGen) &&
                                                 !(x isa PSY.Source), StaticInjection, sys))
        #add_service!(sys, spin, get_components(x -> x isa ThermalGen, StaticInjection, sys))

        add_time_series!(sys, spin,
            SingleTimeSeries("requirement", TimeArray(ts_ts, spin_ts ./ maximum(spin_ts)),
                             scaling_factor_multiplier=get_requirement))
    end

    PSY.set_units_base_system!(sys, UnitSystem.SYSTEM_BASE)
    return sys
end

###############################################################################
# Load configuration
###############################################################################
# With --check after the year, the run checks its options (an option that fails stops it with an error, as in a full
# run), prints how many input files it would read and which of them are missing, and exits before building anything:
# 0 if none is missing, 1 otherwise.
check_only = "--check" in ARGS
args = filter(!=("--check"), ARGS)
config_path = length(args) >= 1 ? args[1] : joinpath(ENV["RUN_DIR"], "simulation.json")
config = JSON.parsefile(config_path)

climate_scenario   = ENV["CLIMATE_SCENARIO"]
# the year is the second argument
length(args) >= 2 || error("Usage: julia FULL_SIMULATION.jl <config_path> <sim_year> [--check]")
sim_year = parse(Int, args[2])
println("Processing year: $(sim_year)")

# Every option, checked, with the defaults filled in (src/options.jl, docs/options.md)
options = ACORN.read_options(config)
base_power           = options["base_power"]
fuel_price_file      = joinpath(ENV["PROJECT_DIR"], options["fuel_price_file"])
load_shed_penalty    = options["load_shed_penalty"]
transmission_ratings = options["transmission_ratings"]
tie_limits_mode      = options["tie_limits"]
interface_limits_value = options["interface_limits"]
scheduled_ties       = options["scheduled_ties"]
soft_limits          = options["soft_interface_limits"]
overload_cost        = options["interface_overload_cost"]
shed_at_every_bus    = options["shedding"] == "every_bus"
thermal_formulation  = options["thermal_formulation"]
output_floor         = options["output_floor"]
ny_nuclear_floor     = options["ny_nuclear_floor"]
floor_ramp           = options["floor_ramp"]
thermal_derating     = options["thermal_derating"]
forced_outages       = thermal_derating in ("outages", "both")
ambient_derating     = thermal_derating in ("ambient", "both")
outage_severity      = options["outage_severity"]
thermal_commitment   = options["thermal_commitment"]
heat_rate_basis      = options["heat_rate_basis"]
one_way_trade        = options["one_way_trade"]
ny_load_multiplier   = options["ny_load_multiplier"]
solver_name          = options["solver"]
mip_gap              = options["mip_gap"]
time_limit           = options["time_limit"]
solver_threads       = options["threads"]
start_step           = options["start_step"]
max_steps            = options["max_steps"]
price_duals          = options["price_duals"]
export_price         = options["export_price"]
neighbors_mode       = options["neighbors"]
neighbor_ev          = options["neighbor_ev"]
neighbor_renewables  = options["neighbor_renewables"]
storage_discharge_cost = options["storage_discharge_cost"]
one_way_storage      = options["one_way_storage"]
storage_minimum      = options["storage_minimum"]
hydro_energy_periods = options["hydro_energy_periods"]
neighbor_buses       = options["neighbor_buses"]
warm_start           = options["warm_start"]
branch_flow_limits   = options["branch_flow_limits"]
monitored_branches   = options["monitored_branches"]
results_detail       = options["results_detail"]
flexible_demand      = options["flexible_demand"]
added_loads          = options["added_loads"]
overlap_days         = options["overlap_days"]
hydrogen_fuel        = options["hydrogen_fuel"]
ny_gas_fuel          = options["ny_gas_fuel"]
rng_fuel_price       = options["rng_fuel_price"]
save_system          = options["save_system"]
neighbor_nodes = neighbors_mode == "modeled"
# $/MWh on the net flow between New York and each neighbor, which ACORNProblem's build reads (add_tie_hurdle! in
# neighbors.jl)
tie_hurdle           = options["tie_hurdle"]
TIE_HURDLE[] = Float64(tie_hurdle)
# $/MWh on a cut of a scheduled export, which ACORNProblem's build reads (add_export_cuts! in network_options.jl); 0
# holds the schedules
EXPORT_CUT_COST[] = options["cut_scheduled_exports"] ? export_cut_cost(options["load_shed_penalty"]) : 0.0
# With "fixed_price", every Source sits on a New York bus, so nothing is injected at the ISO-NE, PJM and IESO buses:
# their branches would only carry loop flow from New York's own dispatch, held to the ratings of the border branches.
build_external = neighbor_nodes || neighbor_buses
# The ties' limits (tie_limits, src/limits.jl). With neighbors "modeled", the ties to ISO-NE, PJM and IESO take a named
# table's limits ("modeled" rows), and with a file of hourly caps those of DEFAULT_LIMITS. With "fixed_price", the
# Sources take a named table's caps ("fixed_price" rows); with a file, the file's hourly caps within those of
# external_interconnects.csv.
tie_file = ACORN.is_tie_file(tie_limits_mode)
tie_table_name = tie_limits_mode in ACORN.LIMIT_TABLES ? tie_limits_mode :
                 neighbor_nodes ? ACORN.DEFAULT_LIMITS : nothing
tie_rows = tie_table_name === nothing ? nothing : ACORN.tie_table(tie_table_name)
modeled_ties = neighbor_nodes ? filter(r -> r.applies_to == "modeled", tie_rows) : nothing
fixed_price_caps = !neighbor_nodes && tie_rows !== nothing ? filter(r -> r.applies_to == "fixed_price", tie_rows) :
                   nothing
println("Options: ratings=$(transmission_ratings), ties=$(tie_limits_mode), soft interface limits=$(soft_limits), " *
        "shedding=$(options["shedding"]), thermal=$(thermal_formulation), neighbors=$(neighbors_mode), " *
        "thermal derating=$(thermal_derating)$(forced_outages ? " (outage severity $(outage_severity))" : ""), " *
        "commitment=$(thermal_commitment), " *
        "heat rates=$(uppercase(heat_rate_basis)), " *
        "solver=$(solver_name), results=$(results_detail)")
println("Flexible demand: " * join([s.fraction > 0 ?
    "$(c) fraction $(s.fraction), advance $(s.max_advance_hours) h, delay $(s.max_delay_hours) h" : "$(c) off"
    for (c, s) in sort(collect(flexible_demand))], "; "))
tie_hurdle > 0 && println("Tie hurdle: $(tie_hurdle) \$/MWh on each neighbor's net flow with New York")

# Every file the run reads (src/inputs.jl). The run stops here, before anything is built, if any of them is missing.
let inputs = ACORN.required_inputs(options, sim_year; run_dir=ENV["RUN_DIR"], series_dir=ENV["TIMESERIES_DIR"],
                                   project_dir=ENV["PROJECT_DIR"]),
    absent = ACORN.missing_inputs(inputs)
    if check_only
        println("Input check for $(sim_year): $(length(inputs)) files, " *
                (isempty(absent) ? "none missing" : "$(length(absent)) missing:"))
        ACORN.print_missing_inputs(stdout, absent)
        exit(isempty(absent) ? 0 : 1)
    end
    isempty(absent) ||
        error("$(length(absent)) of the run's $(length(inputs)) input files $(length(absent) == 1 ? "is" : "are") " *
              "missing:\n" *
              sprint(ACORN.print_missing_inputs, absent))
end

if solver_name == "gurobi"
    using Gurobi
elseif solver_name == "highs"
    using HiGHS
else
    error("solver must be \"gurobi\" or \"highs\"")
end

###############################################################################
# Load static data (same across all years)
###############################################################################
output_dir = ENV["OUTPUT_DIR"]
# The year's results go to <OUTPUT_DIR>/<year>/, in the layout and with the files of docs/outputs.md (schema version
# RESULTS_SCHEMA_VERSION). PowerSimulations works in a staging folder beside it, and the year's folder is replaced only
# once every output is written, so a failed rerun keeps the earlier results and leaves the staging folder to inspect.
# A folder that ACORN didn't write (no timing.json) stops the run here, before the system is built.
const RESULTS_SCHEMA_VERSION = 5
year_output_dir = joinpath(output_dir, string(sim_year))
staging_dir = joinpath(output_dir, ".$(sim_year).partial")
if isdir(year_output_dir) && !isempty(readdir(year_output_dir)) && !isfile(joinpath(year_output_dir, "timing.json"))
    error("$(year_output_dir) exists but is not an ACORN results folder (it has no timing.json); " *
          "move it before running $(sim_year)")
end
run_name = ENV["RUN_NAME"]
horizon    = options["horizon"]
interval   = options["interval"]

# The model's hours: the year's, with overlap_days of the neighboring years' series before and after them where the
# series folder has those years (src/year_overlap.jl)
# (read_options has checked that overlap_days is a whole number of steps and covers the last step's horizon)
year_series, overlap_info = plan_overlap(ENV["TIMESERIES_DIR"], sim_year, overlap_days)
set_model_hours!(year_series)
n_hours = length(model_hours())
overlap_days > 0 && println("Overlap: $(year_series.before) hours of $(sim_year - 1) before the year, " *
                            "$(year_series.after) hours of $(sim_year + 1) after it; the model's hours are " *
                            "$(first(model_hours())) to $(last(model_hours()))")


grid_dir = joinpath(ENV["RUN_DIR"], "config", "grid")
df_bus      = CSV.read(joinpath(grid_dir, "bus_config.csv"), DataFrame)
check_neighbor_zones(df_bus)
df_branch   = CSV.read(joinpath(grid_dir, "branch_config.csv"), DataFrame)
df_hvdc     = CSV.read(joinpath(grid_dir, "hvdc_config.csv"), DataFrame)
df_iflim    = ACORN.interface_limits(CSV.read(joinpath(grid_dir, "interfaceflow_limits.csv"), DataFrame),
                                     interface_limits_value, grid_dir)
df_ifmap    = CSV.read(joinpath(grid_dir, "interfaceflow_mapping.csv"), DataFrame)

gen_dir = joinpath(ENV["RUN_DIR"], "config", "gen")
df_thermal  = CSV.read(joinpath(gen_dir, "thermal_config.csv"), DataFrame)
if ny_gas_fuel == "rng"
    ny_gas = burn_rng!(df_thermal)
    println("New York's $(count(ny_gas)) gas units ($(round(sum(df_thermal.Pmax[ny_gas]); digits=0)) MW) burn " *
            "renewable natural gas at $(rng_fuel_price) \$/MMBtu")
end
let biomass = df_thermal[ACORN.has_constant_cost.(df_thermal.FuelType), :]
    nrow(biomass) == 0 || ("COST_1" in names(biomass) && !any(ismissing, biomass.COST_1)) ||
        error("$(joinpath(gen_dir, "thermal_config.csv")) needs a COST_1 for each biomass unit, its cost in \$/MWh")
end
df_nuclear  = CSV.read(joinpath(gen_dir, "nuclear_config.csv"), DataFrame)
nrow(df_nuclear) == 0 || ("COST_1" in names(df_nuclear) && !any(ismissing, df_nuclear.COST_1)) ||
    error("$(joinpath(gen_dir, "nuclear_config.csv")) needs a COST_1 column with each unit's marginal cost in " *
          "\$/MWh (GenXTools' build writes it from the GenX case)")
df_hydro    = CSV.read(joinpath(gen_dir, "hydro_config.csv"),   DataFrame)
df_storage  = CSV.read(joinpath(gen_dir, "storage_config.csv"), DataFrame)
df_wind       = CSV.read(joinpath(gen_dir, "wind_config.csv"),      DataFrame)
df_solar_upv  = CSV.read(joinpath(gen_dir, "solar_upv_config.csv"), DataFrame)
df_solar_dpv = CSV.read(joinpath(gen_dir, "solar_dpv_config.csv"), DataFrame)

df_hydrogen  = CSV.read(joinpath(gen_dir, "hydrogen_config.csv"), DataFrame)
df_pump  = CSV.read(joinpath(gen_dir, "pumped_config.csv"), DataFrame)
# With heat_rate_basis "lhv", New York's heat rates are converted here to the higher heating value of each unit's fuel,
# before anything reads them (src/model/heat_rate_basis.jl). build_neighbors! converts the neighbors' table.
ACORN.heat_rates_to_hhv!(df_thermal, heat_rate_basis; fuels=df_thermal.FuelType, columns=(:HeatRateLM_1, :HeatRateLM_0),
                         hydrogen_fuel, units=df_thermal.Name)
ACORN.heat_rates_to_hhv!(df_hydrogen, heat_rate_basis; fuels=fill("hydrogen", nrow(df_hydrogen)),
                         columns=(:hydrogen_heat_rate,), hydrogen_fuel, units=df_hydrogen.name)


# Fuel prices (fixed year, expanded to hourly)
fuel_cost_raw = CSV.read(fuel_price_file, DataFrame)
hourly_fuelcost = repeat(fuel_cost_raw, inner=168)
fuel_ts_start = DateTime("2019-01-01T00:00:00")
fuel_ts_range = fuel_ts_start:Hour(1):(fuel_ts_start + Hour(8759))
hourly_fuelcost = hourly_fuelcost[1:length(fuel_ts_range), :]
hourly_fuelcost.TimeStamp = collect(fuel_ts_range)
# With an overlap, the fuel prices continue on both sides: December's before 1 January, January's after 31 December
if year_series.before > 0 || year_series.after > 0
    hourly_fuelcost = wrap_rows(hourly_fuelcost, year_series.before, year_series.after)
    hourly_fuelcost.TimeStamp = collect(model_hours())
end

pm_mapping = Dict(
    "Combustion Turbine" => PrimeMovers.CT,
    "Combined Cycle"     => PrimeMovers.CC,
    "Internal Combustion"=> PrimeMovers.IC,
    "Steam Turbine"      => PrimeMovers.ST,
    "Jet Engine"         => PrimeMovers.GT,
)
fuel_mapping = Dict(
    "Kerosene"    => ThermalFuels.DISTILLATE_FUEL_OIL,
    "Natural Gas" => ThermalFuels.NATURAL_GAS,
    "Fuel Oil 2"  => ThermalFuels.DISTILLATE_FUEL_OIL,
    "Coal"        => ThermalFuels.COAL,
    "Fuel Oil 6"  => ThermalFuels.RESIDUAL_FUEL_OIL,
    "NG"          => ThermalFuels.NATURAL_GAS,
    "rng"         => ThermalFuels.OTHER,          # renewable natural gas; OTHER, like the hydrogen units' fuel
)

###############################################################################
# Build static grid (buses, branches, generators — no time series)
###############################################################################
println("Building static grid...")
sys = PSY.System(base_power)
set_units_base_system!(sys, PSY.UnitSystem.NATURAL_UNITS)

# Without external buses, drop the ISO-NE, PJM and IESO buses and every branch to them; the Sources carry the
# interchange on New York's buses, and the transfers within New York use only its own branches.
external_bus_ids = Set(Int.(df_bus.busIdx[in.(string.(df_bus.zone), Ref(NEIGHBOR_REGIONS))]))
dropped_branches = String[]
if !build_external
    ref_bus = df_bus.busIdx[df_bus.busType .== 3]
    any(in(external_bus_ids), ref_bus) &&
        error("The reference bus ($(only(ref_bus))) is an external bus; set neighbor_buses to true or move it")
    is_dropped = in.(df_branch.from, Ref(external_bus_ids)) .| in.(df_branch.to, Ref(external_bus_ids))
    dropped_branches = string.(df_branch.from[is_dropped]) .* "-" .* string.(df_branch.to[is_dropped])
    is_border = is_dropped .& .!(in.(df_branch.from, Ref(external_bus_ids)) .& in.(df_branch.to, Ref(external_bus_ids)))
    border = string.(df_branch.from[is_border]) .* "-" .* string.(df_branch.to[is_border])
    df_bus = filter(r -> !(r.busIdx in external_bus_ids), df_bus)
    df_branch = df_branch[.!is_dropped, :]
    println("  External buses not built: dropped $(length(external_bus_ids)) buses and $(length(dropped_branches)) " *
            "branches, among them the border branches $(join(border, ", "))")
end

# Zones
zone_list = unique(df_bus[!, "zone"])
for zone in zone_list
    PSY.add_component!(sys, PSY.Area(zone, 0.0, 0.0))
end

# Buses
for (_, bus) in enumerate(eachrow(df_bus))
    number = bus.busIdx
    name = bus.name * "_" * string(bus.Vn)
    area = get_component(PSY.Area, sys, bus.zone)
    _build_bus(sys, number, name, bus.busType, bus.a0, bus.v0,
               (min=bus.vmin, max=bus.vmax), bus.Vn, area)
end

# With a tie table and neighbors "modeled", the table's limits hold the border branches it lists (the hard IF_<name>_tie
# interfaces built below), in place of their ratings in branch_config.csv, so those branches are built unrated
# (rating_A 0). The table must cover every border branch to ISO-NE, PJM and IESO.
table_branches = modeled_ties === nothing ? String[] :
    unique([t for r in eachrow(modeled_ties) for t in ACORN.row_ties(r) if occursin(r"^\d+-\d+$", t)])
if modeled_ties !== nothing
    br_keys = string.(df_branch.from) .* "-" .* string.(df_branch.to)
    for b in table_branches
        n = count(==(b), br_keys)
        n == 1 || error("tie_limits $(repr(tie_table_name)): branch_config.csv has $(n) branches $(b), not one")
    end
    border = [k for (k, f, t) in zip(br_keys, df_branch.from, df_branch.to)
              if (f in external_bus_ids) != (t in external_bus_ids)]
    uncovered = setdiff(border, table_branches)
    isempty(uncovered) || error("tie_limits $(repr(tie_table_name)) has no limit for the border branches " *
                                "$(join(sort(uncovered), ", ")) of branch_config.csv")
    in_table = in.(br_keys, Ref(Set(table_branches)))
    println("  Tie limits $(tie_table_name): border branches built unrated, in place of their ratings " *
            join(["$(b) $(r) MW" for (b, r) in zip(br_keys[in_table], df_branch.rating_A[in_table])], ", "))
    df_branch.rating_A[in_table] .= 0
end

# Transmission lines and transformers
br_name_list = String[]
for br in eachrow(df_branch)
    name = string(br.from) * "-" * string(br.to)
    push!(br_name_list, name in br_name_list ? name * "~2" : name)
end
br_rating = [br.rating_A != 0.0 ? br.rating_A : 99999.0 for br in eachrow(df_branch)]
# With transmission_ratings "static", branch_flow_limits "auto" and price_duals false, one-branch interfaces,
# BR_<branch>, limit the rated branches' flows to their ratings in the network data (branch_rating_interfaces in
# network_options.jl; built with the other interfaces below, without slack), and the branches are built unrated. No
# branch then needs flow limits (branch_formulation, below), and the rated branches' limits cost two rows per
# interface and hour. Dynamic ratings scale the branches' own ratings, and price_duals reads the branch limits' duals,
# so both keep them.
rating_interfaces = transmission_ratings == "static" && branch_flow_limits == "auto" && !price_duals ?
                    branch_rating_interfaces(df_branch, br_name_list) : []
for (_, branches, _) in rating_interfaces, b in keys(branches)
    BRANCH_RATINGS[b] = br_rating[findfirst(==(b), br_name_list)]
end
for (i, br) in enumerate(eachrow(df_branch))
    from_bus = first(get_components(x -> PSY.get_number(x) == br.from, Bus, sys))
    to_bus   = first(get_components(x -> PSY.get_number(x) == br.to,   Bus, sys))
    name = br_name_list[i]
    rating = haskey(BRANCH_RATINGS, name) ? 99999.0 : br_rating[i]
    if PSY.get_base_voltage(from_bus) == PSY.get_base_voltage(to_bus)
        _build_lines(sys; frombus=from_bus, tobus=to_bus, name=name, r=br.r, x=br.x, b=br.b, rating=rating)
    else
        _build_transformers(sys; frombus=from_bus, tobus=to_bus, name=name, r=br.r, x=br.x, b=br.b, rating=rating)
    end
end

# HVDC links between the external buses and New York's, built only with neighbors "modeled" (with "fixed_price", the
# HVDC Sources stand in for them), with flow positive from from_bus to to_bus. The tie table's row for each link sets
# its limits into and out of New York, in place of Pmin and Pmax in hvdc_config.csv.
if neighbor_nodes
    table_links = Dict{String, Any}()
    if modeled_ties !== nothing
        for r in eachrow(modeled_ties), t in ACORN.row_ties(r)
            t in table_branches && continue
            length(ACORN.row_ties(r)) == 1 ||
                error("tie_limits $(repr(tie_table_name)): row $(r.name) lists link $(t) with other ties; a link's " *
                      "row must list it alone")
            table_links[t] = r
        end
        in_service = df_hvdc[df_hvdc.status .!= 0, :]
        absent = setdiff(keys(table_links), string.(in_service.name))
        isempty(absent) || error("tie_limits $(repr(tie_table_name)) names links that hvdc_config.csv lacks or " *
                                 "has out of service: $(join(sort(collect(absent)), ", "))")
        border_links = [string(h.name) for h in eachrow(in_service)
                        if (h.from_bus in external_bus_ids) != (h.to_bus in external_bus_ids)]
        uncovered = setdiff(border_links, keys(table_links))
        isempty(uncovered) || error("tie_limits $(repr(tie_table_name)) has no limit for the links " *
                                    "$(join(sort(uncovered), ", ")) of hvdc_config.csv")
    end
    for hvdc in eachrow(df_hvdc)
        hvdc.status == 0 && continue
        from_bus = first(get_components(x -> PSY.get_number(x) == hvdc.from_bus, Bus, sys))
        to_bus   = first(get_components(x -> PSY.get_number(x) == hvdc.to_bus,   Bus, sys))
        pmin, pmax = Float64(hvdc.Pmin), Float64(hvdc.Pmax)
        r = get(table_links, string(hvdc.name), nothing)
        if r !== nothing
            # positive flow runs from from_bus to to_bus, which is into New York when from_bus is an external bus
            into_ny = hvdc.from_bus in external_bus_ids
            into_ny == !(hvdc.to_bus in external_bus_ids) ||
                error("tie_limits $(repr(tie_table_name)): link $(hvdc.name) does not join New York and a neighbor")
            # 0.0 - x, not -x: a zero limit stays 0.0 rather than -0.0
            pmin, pmax = into_ny ? (0.0 - r.export_mw, Float64(r.import_mw)) :
                                   (0.0 - r.import_mw, Float64(r.export_mw))
        end
        _build_hvdc(sys; frombus=from_bus, tobus=to_bus, name=string(hvdc.name), pmin=pmin, pmax=pmax)
        println("  Added link $(hvdc.name): bus $(hvdc.from_bus) to $(hvdc.to_bus), $(pmin) to $(pmax) MW" *
                (r === nothing ? "" : " (tie limits $(tie_table_name), in place of $(hvdc.Pmin) to $(hvdc.Pmax) MW)"))
    end
end

# Interface flow limits: New York's interfaces, and the interface between PJM_East and PJM_Rest, whose branches all
# join two external buses. That one is built only with the external buses, and its limits stay static. An interface
# that also crosses a border branch, as IF_16 (UPNY-SENY) crosses the ISO-NE tie into G (35-73), is built without that
# branch when the external buses are not.
built_interfaces = String[]
neighbor_interfaces = String[]
built_branches = Set(PSY.get_name.(get_components(ACBranch, sys)))
for idx = 1:nrow(df_iflim)
    name = "IF_" * string(idx)
    rating_lb  = df_iflim[df_iflim.index.==Int(idx), :rating_lb][1]
    rating_ub  = df_iflim[df_iflim.index.==Int(idx), :rating_ub][1]
    setoflines = df_ifmap[df_ifmap.index.==Int(idx), :mapping]
    isempty(setoflines) && error("$(name) is in interfaceflow_limits.csv but has no branches in " *
                                 "interfaceflow_mapping.csv")
    signofline = float(df_ifmap[df_ifmap.index.==Int(idx), :sign])
    ifdict = Dict(zip(string.(setoflines), signofline))
    buses = [parse.(Int, match(r"^(\d+)-(\d+)", String(l)).captures) for l in setoflines]
    if all(b -> all(in(external_bus_ids), b), buses)
        if !build_external
            println("  $(name) is between external buses ($(join(setoflines, ", "))): not built")
            continue
        end
        push!(neighbor_interfaces, name)
    end
    unbuilt = filter(!in(built_branches), string.(setoflines))
    if !isempty(unbuilt)
        length(unbuilt) == length(setoflines) &&
            error("$(name): none of its branches ($(join(unbuilt, ", "))) is built")
        println("  $(name): branch(es) $(join(unbuilt, ", ")) not built, left out of it")
        foreach(l -> delete!(ifdict, l), unbuilt)
    end
    _build_interface_flow(sys; name, rating_lb, rating_ub, ifdict)
    push!(built_interfaces, name)
end
for (name, ifdict, rating) in rating_interfaces
    _build_interface_flow(sys; name, rating_lb=-rating, rating_ub=rating, ifdict)
end
isempty(rating_interfaces) ||
    println("  Branch flows limited by $(length(rating_interfaces)) BR_ interfaces: " *
            join(["$(name) ($(rating) MW)" for (name, _, rating) in rating_interfaces], ", "))

# --- External interconnects (sources + corridor interface caps) ---
df_ext = CSV.read(joinpath(grid_dir, "external_interconnects.csv"), DataFrame)
# With neighbors "modeled", only Hydro-Québec's rows are Sources; ISO-NE, PJM and IESO are built at their external
# buses below, with the tie table's IF_<name>_tie interfaces in place of the corridors.
df_src = neighbor_nodes ? filter(r -> string(r.interface) == "HQ", df_ext) : copy(df_ext)
# With neighbors "fixed_price" and a tie table, the table's "fixed_price" rows cap the Sources they name; the HQ Sources
# keep their caps
if fixed_price_caps !== nothing
    df_src.if_min_mw = Float64.(df_src.if_min_mw)
    df_src.if_max_mw = Float64.(df_src.if_max_mw)
    src_names = "Source_" .* string.(df_src.name) .* "_" .* string.(df_src.bus_id)
    for r in eachrow(fixed_price_caps)
        i = findfirst(==(r.ties), src_names)
        i === nothing && error("tie_limits $(repr(tie_table_name)) caps $(r.ties), which external_interconnects.csv " *
                               "lacks")
        println("  Tie limits $(tie_table_name): $(r.ties) import $(r.import_mw) MW, export $(r.export_mw) MW, in " *
                "place of $(df_src.if_max_mw[i]) and $(-df_src.if_min_mw[i]) MW")
        df_src.if_max_mw[i], df_src.if_min_mw[i] = r.import_mw, 0.0 - r.export_mw
    end
    uncapped = [n for (n, a) in zip(src_names, df_src.interface) if string(a) != "HQ" && !(n in fixed_price_caps.ties)]
    isempty(uncapped) ||
        @warn "tie_limits $(repr(tie_table_name)) has no caps for $(join(uncapped, ", ")): they keep those of " *
              "external_interconnects.csv"
end

# Per-row Source components (injection caps at each bus).
# The caps in MW are enforced by the offer curves' breakpoints. active_power_limits is given the same MW numbers on a
# 100 MVA device base, so it reads as 100 x the cap and doesn't bind; source_static keeps the caps in MW.
source_static = DataFrame(source="Source_" .* string.(df_src.name) .* "_" .* string.(df_src.bus_id),
                          neighbor=string.(df_src.interface),
                          import_mw=Float64.(df_src.if_max_mw), export_mw=0.0 .- Float64.(df_src.if_min_mw))
# Imports cost import_prices[ic.interface] $/MWh (a negative price is set to 0); exports earn export_price
# $/MWh, which PSI subtracts from the objective.
for ic in eachrow(df_src)
    bus = first(get_components(x -> PSY.get_number(x) == ic.bus_id, Bus, sys))
    price = max(Float64(options["import_prices"][ic.interface]), 0.0)

    import_mw =  ic.if_max_mw
    export_mw = 0.0 - ic.if_min_mw  # not -ic.if_min_mw: a curve [0.0, -0.0] is not ascending

    import_curve = PSY.CostCurve(
        value_curve=PSY.PiecewiseIncrementalCurve(0.0, [0.0, import_mw], [price])
    )
    export_curve = PSY.CostCurve(
        value_curve=PSY.PiecewiseIncrementalCurve(0.0, [0.0, export_mw], [Float64(export_price)])
    )

    op_cost = PSY.ImportExportCost(;
        import_offer_curves=import_curve,
        export_offer_curves=export_curve,
    )


    source = PSY.Source(;
        name="Source_$(ic.name)_$(ic.bus_id)",
        available=true, bus=bus,
        active_power=0.0, reactive_power=0.0,
        active_power_limits=(min=-export_mw, max=import_mw),
        reactive_power_limits=nothing,
        R_th=0.0, X_th=0.0001, base_power=100.0,
        operation_cost=op_cost,
    )
    PSY.add_component!(sys, source)
    println("  Added Source_$(ic.name)_$(ic.bus_id): import=$(import_mw) MW, export=$(export_mw) MW")
end
let import_price = Dict(a => max(Float64(options["import_prices"][a]), 0.0) for a in unique(string.(df_src.interface))),
    h2_mc = Float64.(df_hydrogen.hydrogen_heat_rate .* df_hydrogen.hydrogen_fuel_price)
    h2 = isempty(h2_mc) ? "no hydrogen units" :
         "hydrogen marginal cost $(round(minimum(h2_mc); digits=1)) to $(round(maximum(h2_mc); digits=1)) \$/MWh"
    println("  Import prices (\$/MWh): ", join(["$(a) $(p)" for (a, p) in sort(collect(import_price))], ", "),
            "; exports earn $(export_price) \$/MWh; $(h2)")
    # An export that earns more than an import costs lets the model import power and export it again for a profit,
    # to the same neighbor or another, up to the Source caps and transmission limits.
    export_price > minimum(values(import_price)) &&
        @warn "export_price ($(export_price) \$/MWh) is above the cheapest import price " *
              "($(minimum(values(import_price))) \$/MWh), so the model can import and re-export power for profit."
end

# Aggregate corridor TransmissionInterface per unique `interface` (sum of per-row limits,
# union of border_branches). Skip interfaces without border_branches (HQ). A corridor counts each branch's flow into
# New York, so that if_max_mw limits imports and if_min_mw exports, as for the Sources.
iface_branches = Dict{String, Set{String}}()
iface_ub = Dict{String, Float64}()
iface_lb = Dict{String, Float64}()
for ic in eachrow(df_ext)
    ismissing(ic.border_branches) && continue
    isempty(strip(String(ic.border_branches))) && continue
    branches = strip.(split(String(ic.border_branches), ","))
    iface_branches[ic.interface] = union(get(iface_branches, ic.interface, Set{String}()), Set(branches))
    iface_ub[ic.interface] = get(iface_ub, ic.interface, 0.0) + ic.if_max_mw
    iface_lb[ic.interface] = get(iface_lb, ic.interface, 0.0) + ic.if_min_mw
end
# The corridors are built only with neighbor_buses true in a "fixed_price" run, where their flow is the net flow into a
# region with no injections, which is zero. With neighbors "modeled", the tie table's rows of border branches limit the
# ties instead.
(build_external && modeled_ties === nothing) || empty!(iface_branches)
if modeled_ties !== nothing
    for r in eachrow(modeled_ties)
        ties = ACORN.row_ties(r)
        all(in(table_branches), ties) || continue      # a link's row set its limits above
        # hard, as the ratings it replaces and the links' limits are (is_tie_limit in network_options.jl)
        name = "IF_$(r.name)_tie"
        _build_interface_flow(sys; name, rating_lb=0.0 - r.export_mw, rating_ub=Float64(r.import_mw),
                              ifdict=into_new_york(sys, ties, NEIGHBOR_REGIONS))
        println("  Added $(name) (tie limits $(tie_table_name), $(r.nyiso)): [$(-r.export_mw), $(r.import_mw)] MW " *
                "into New York over $(join(ties, ", "))")
    end
end
for (iface, branches) in iface_branches
    _build_interface_flow(sys;
        name="IF_$(iface)_corridor",
        rating_lb=iface_lb[iface],
        rating_ub=iface_ub[iface],
        ifdict=into_new_york(sys, branches, SOURCE_REGIONS[String(iface)].regions),
    )
    println("  Added IF_$(iface)_corridor: [$(iface_lb[iface]), $(iface_ub[iface])] MW into New York over " *
            "$(length(branches)) branches")
end


# Set violation penalty on all interfaces so slacks are not free.
# PSI adds violation_penalty x slack to the objective with the slack in per-unit of the system base, while it scales
# generator costs given in $/MWh by base_power. A penalty P therefore costs P / base_power $/MWh of slack: the default
# (interface_overload_cost unset, so load_shed_penalty) makes an interface overload cost load_shed_penalty / base_power
# $/MWh. The option interface_overload_cost is in $/MWh and is converted here.
violation_penalty = overload_cost === nothing ? load_shed_penalty : overload_cost * base_power
for iface in PSY.get_components(PSY.TransmissionInterface, sys)
    PSY.set_violation_penalty!(iface, violation_penalty)
end
println("Set violation_penalty=$(violation_penalty) (an interface slack costs $(violation_penalty / base_power) \$/MWh) " *
        "on $(length(collect(PSY.get_components(PSY.TransmissionInterface, sys)))) interfaces")

# Thermal generators (no time series yet)
println("Building thermal generators...")
for gen in eachrow(df_thermal)
    bus = first(get_components(x -> PSY.get_number(x) == gen.bus_id, Bus, sys))
    pm   = get(pm_mapping, gen.UnitType, PrimeMovers.ST)
    ramp_rate = gen.maxRamp10 / 10.0
    if ACORN.has_constant_cost(gen.FuelType)
        # as the neighbors' units without a fuel price column (build_neighbors!)
        op_cost = ThermalGenerationCost(;
            variable=FuelCurve(; value_curve=LinearCurve(Float64(gen.COST_1)), fuel_cost=1.0),
            fixed=0.0, start_up=0.0, shut_down=0.0)
        _add_nuclear(sys, bus; name=gen.Name, fuel=ThermalFuels.OTHER, cost=op_cost, pmin=gen.Pmin, pmax=gen.Pmax,
                     ramp_rate=ramp_rate, pm=pm)
        continue
    end
    heat_rate, fuel_cost_ts = _add_fuel_cost(
        gen.HeatRateLM_1, gen.HeatRateLM_0, gen.zone, gen.FuelType, gen.Pmin, hourly_fuelcost;
        rng_price=rng_fuel_price)
    fuel = fuel_mapping[gen.FuelType]

    _add_thermal(sys, bus,
        name=gen.Name, fuel=fuel, heat_rate=heat_rate,
        fuel_cost_ts=fuel_cost_ts, pmin=gen.Pmin, pmax=gen.Pmax,
        ramp_rate=ramp_rate, pm=pm)
end
println("  Added $(nrow(df_thermal)) thermal generators")
if thermal_formulation == "basic_dispatch" && nrow(df_thermal) > 0 && sum(df_thermal.Pmin) > 0
    @warn "ThermalBasicDispatch holds every unit at or above Pmin in every hour: the units of thermal_config.csv " *
          "must run at $(round(sum(df_thermal.Pmin); digits=0)) MW in total. Set \"thermal_formulation\" to " *
          "\"dispatch_no_min\" or \"basic_uc\" to let them turn off."
end


# --- Large hydro: build + attach TS ---
println("Building large hydro generators...")
hydro_ts = read_series(year_series, "hydro")
df_hydro_large = filter(row -> !row.is_small, df_hydro)

# With hydro_energy_periods, a unit with a column in hydro_periods_<YEAR>.csv has an energy per period (its series
# times Pmax, summed over the period) and runs up to Pmax in any hour; Pmax is raised, if needed, to the unit's largest
# period mean, so that every period's energy can be produced. It is a HydroTurbine fed by a HydroReservoir
# (src/hydro_periods.jl) whose inflow is set after the load is built.
hydro_periods = hydro_energy_periods ? read_hydro_periods(year_series, string.(df_hydro_large.Name)) :
    Dict{String, Vector{Int}}()
hydro_cap = Dict{String, Float64}()
hydro_energy = Dict{String, Dict{Int, Tuple{Vector{Int}, Float64}}}()
for hy in eachrow(df_hydro_large)
    name = string(hy.Name)
    hydro_cap[name] = Float64(hy.Pmax)
    haskey(hydro_periods, name) || continue
    hydro_energy[name] = period_energy(Float64.(hydro_ts[!, Symbol(name)]), hydro_cap[name], hydro_periods[name])
    # The year's own periods set Pmax, so that an overlap leaves the year's units as they are; in an overlap period
    # whose mean is higher, the unit can produce at most Pmax in every hour
    peak = maximum(en / length(h) for (p, (h, en)) in hydro_energy[name] if is_year_period(p))
    if peak > hydro_cap[name]
        println("  $(name): Pmax raised from $(hydro_cap[name]) MW to its largest period mean, " *
                "$(round(peak; digits=1)) MW")
        hydro_cap[name] = peak
    end
    for (p, (h, en)) in hydro_energy[name]
        if !is_year_period(p) && en > hydro_cap[name] * length(h)
            println("  $(name): overlap period $(p) cut from $(round(en; digits=0)) MWh to Pmax in its " *
                    "$(length(h)) hours")
            hydro_energy[name][p] = (h, hydro_cap[name] * length(h))
        end
    end
end

for hy in eachrow(df_hydro_large)
    bus = first(get_components(x -> PSY.get_number(x) == hy.bus_id, Bus, sys))
    name = string(hy.Name)
    op_cost = HydroGenerationCost(;
        variable=FuelCurve(; value_curve=LinearCurve(3.0), fuel_cost=1.0), fixed=0.0)
    if haskey(hydro_energy, name)
        # The reservoir holds at most a period's energy, the most it can gain before a period's end empties it
        _add_hydro_reservoir(sys, bus; name=name, pmax=hydro_cap[name], cost=op_cost,
                             storage_max=maximum(en for (_, en) in values(hydro_energy[name])))
    else
        _add_hydro(sys, bus;
            name=name, pmin=0.0, pmax=hydro_cap[name], ramp_rate=hydro_cap[name],
            cost=op_cost, pm=PrimeMovers.HY, ts=Float64.(hydro_ts[!, Symbol(name)]))
    end
end
println("  Added $(nrow(df_hydro_large)) large hydro generators")

# Nuclear
println("Building nuclear generators...")
for th in eachrow(df_nuclear)
    bus = first(get_components(x -> PSY.get_number(x) == th.bus_id, Bus, sys))
    op_cost = ThermalGenerationCost(;
        variable=FuelCurve(; value_curve=LinearCurve(Float64(th.COST_1)), fuel_cost=1.0),
        fixed=0.0, start_up=0.0, shut_down=0.0)
    _add_nuclear(sys, bus, name=th.Name, fuel=ThermalFuels.NUCLEAR, cost=op_cost,
                 pmin=th.Pmin, 
                 pmax=th.Pmax, ramp_rate=th.maxRamp10/10.0, pm=PrimeMovers.ST)
end
println("  Added $(nrow(df_nuclear)) nuclear generators")


# Hydrogen generators — Zone J (bus 81: 5249.58368961999 MW) and Zone K (bus 80: 2579.9 MW)
# From GenX capacity.csv: NY_Z_J/K_hydrogen_hframe_cc_retrofitngcc_moderate_0
# Heat rate: 6.38 MMBtu/MWh (CC), fuel price: $29.26/MMBtu (constant, from GenX Fuels_data.csv)
# Variable cost ≈ $187/MWh — dispatches only when nothing else can serve load
println("Building hydrogen generators...")
#hydrogen_gens = [
#    (bus_id=81, name="Hydrogen_ZoneJ", pmax=5249.58368961999,  pmin=5249.58368961999  * 0.2),
#    (bus_id=80, name="Hydrogen_ZoneK", pmax=2579.9,  pmin=2579.9  * 0.2),
#]
# Parameters from NY_Z_J/K_hydrogen_hframe_cc_retrofitngcc_moderate_0 in GenX Thermal.csv
#hydrogen_heat_rate  = 6.08  # MMBtu/MWh
#hydrogen_fuel_price = 29.26 # $/MMBtu (fixed, from GenX Fuels_data.csv)

for hg in eachrow(df_hydrogen)
    bus = first(get_components(x -> PSY.get_number(x) == hg.bus_id, Bus, sys))
    # In MW per minute: 10% of Pmax a minute, so the limit never binds from one hour to the next. The ramp limits of
    # thermal_commitment are in its own table (commitment_parameters).
    ramp_rate = hg.pmax * 0.1
    hydrogen_fuel_cost_ts = fill(hg.hydrogen_fuel_price, n_hours)
    _add_thermal(sys, bus,
        name=hg.name,
        fuel=ThermalFuels.OTHER,
        heat_rate=LinearCurve(hg.hydrogen_heat_rate),
        fuel_cost_ts=hydrogen_fuel_cost_ts,
        pmin=hg.pmin,
        pmax=hg.pmax,
        ramp_rate=ramp_rate,
        pm=PrimeMovers.CC,
    )
    #println("  Added $(hg.name): $(hg.pmax) MW, pmin=$(round(hg.pmin; digits=1)) MW, ramp=$(round(ramp_rate; digits=1)) MW/h @ \$$(round(hg.hydrogen_heat_rate * hydrogen_fuel_price; digits=1))/MWh")
end

# Fuel-burning units for the CO2 outputs (heat rates in MMBtu/MWh and MMBtu/h; hydrogen and rng have a zero fossil CO2
# factor). Biomass units are left out: ACORN has no CO2 factor for them.
df_fuel_priced = df_thermal[.!ACORN.has_constant_cost.(df_thermal.FuelType), :]
thermal_units = vcat(
    DataFrame(unit=string.(df_fuel_priced.Name), zone=string.(df_fuel_priced.zone),
              fuel=replace(string.(df_fuel_priced.FuelType), "hydrogen" => hydrogen_fuel),     # as unit_catalog
              heat_rate=Float64.(df_fuel_priced.HeatRateLM_1), no_load=Float64.(df_fuel_priced.HeatRateLM_0)),
    DataFrame(unit=string.(df_hydrogen.name), zone=string.(df_hydrogen.zone),
              fuel=fill(hydrogen_fuel, nrow(df_hydrogen)),
              heat_rate=Float64.(df_hydrogen.hydrogen_heat_rate), no_load=zeros(nrow(df_hydrogen))),
)

# Storage (capacity is static; no time series). Discharging costs storage_discharge_cost $/MWh, standing for wear, so
# storage cycles only when the price difference between hours covers it, and charging and discharging at once (which
# wastes energy) always costs something; without it, one_way_storage's binaries would be needed to rule that out.
storage_cost = StorageCost(charge_variable_cost=CostCurve(LinearCurve(0.0)),
                           discharge_variable_cost=CostCurve(LinearCurve(Float64(storage_discharge_cost))))
println("Building storage...")
for sto in eachrow(df_storage)
    bus = first(get_components(x -> PSY.get_number(x) == sto.bus_id, Bus, sys))
    _add_storage(sys, bus, sto.Name, sto.EndCap, sto.EndEnergyCap, 0.92, storage_cost; minimum=storage_minimum)
end
println("  Added $(nrow(df_storage)) li-ion storage devices")

# Pumped hydro storage — Zone A (bus 54: 240 MW / 3720 MWh) and Zone F (bus 40: 1166.7 MW / 18083.8 MWh)
# Efficiency 0.866 each way (round-trip ~75%) matching GenX Storage.csv
println("Building pumped hydro storage...")
#pumped_hydro = [
#    (bus_id=54, name="PumpedHydro_ZoneA", power_mw=240.0,  energy_mwh=3720.0),
#    (bus_id=40, name="PumpedHydro_ZoneF", power_mw=1166.7, energy_mwh=18083.8),
#]
for ph in eachrow(df_pump)
    bus = first(get_components(x -> PSY.get_number(x) == ph.bus_id, Bus, sys))
    _add_storage(sys, bus, ph.name, ph.power_mw, ph.energy_mwh, 0.866, storage_cost; minimum=storage_minimum)
    println("  Added $(ph.name): $(ph.power_mw) MW / $(ph.energy_mwh) MWh")
end



println("Static grid complete.")
println("  Buses:          $(length(collect(get_components(Bus, sys))))")
println("  Lines:          $(length(collect(get_components(Line, sys))))")
println("  Transformers:   $(length(collect(get_components(Transformer2W, sys))))")
println("  ThermalStandard:$(length(collect(get_components(ThermalStandard, sys))))")
println("  Storage:        $(length(collect(get_components(EnergyReservoirStorage, sys))))")

###############################################################################
# Attach time series for sim_year and serialize
###############################################################################

# --- Wind ---
# Wind and solar cost 0 $/MWh, as in NYgrid. PowerSimulations counts a RenewableDispatch unit's variable cost as a
# value of its output (objective_function_multiplier -1), so a positive cost would make wasting energy pay: storage
# that charged and discharged at once would let the units produce, and earn, more.
renewable_cost = RenewableGenerationCost(; variable=CostCurve(; value_curve=LinearCurve(0.0)))
wind_ts = read_series(year_series, "wind")
for gen in eachrow(df_wind)
    bus = first(get_components(x -> PSY.get_number(x) == gen.bus_id, Bus, sys))
    re_ts = Float64.(wind_ts[!, Symbol(gen.Name)])
    _add_wind(sys, bus, gen.Name, gen.Pmax, renewable_cost, re_ts)
end
println("  Added $(nrow(df_wind)) wind generators")


# --- Solar UPV ---
upv_ts = read_series(year_series, "solar")
for gen in eachrow(df_solar_upv)
    bus = first(get_components(x -> PSY.get_number(x) == gen.bus_id, Bus, sys))
    re_ts = Float64.(upv_ts[!, Symbol(gen.Name)])
    _add_upv(sys, bus, gen.Name, gen.Pmax, renewable_cost, re_ts)
end
println("  Added $(nrow(df_solar_upv)) solar UPV generators")

# Units whose output the model can curtail, for export_curtailment
renewable_units = vcat(
    DataFrame(unit=string.(df_wind.Name), type="wind", zone=string.(df_wind.zone), bus=Int.(df_wind.bus_id),
              pmax_mw=Float64.(df_wind.Pmax)),
    DataFrame(unit=string.(df_solar_upv.Name), type="solar_upv", zone=string.(df_solar_upv.zone),
              bus=Int.(df_solar_upv.bus_id), pmax_mw=Float64.(df_solar_upv.Pmax)),
    DataFrame(unit=string.(df_hydro_large.Name), type="hydro", zone=string.(df_hydro_large.zone),
              bus=Int.(df_hydro_large.bus_id), pmax_mw=[hydro_cap[string(n)] for n in df_hydro_large.Name]),
)

# --- Load (per-component bus buildup + zone-level DPV/small-hydro subtraction) ---
println("Building composite load...")
scaling = config["load_scaling"]
components = [("base", "baseline"), ("res", "resstock"),
              ("com", "comstock"), ("ev", "ev")]

# 1. Build bus_load using each component's own participation_factor. flex_component_load keeps each flexible
# component's part of each bus's load; add_flexible_demand! multiplies it by the component's fraction to get each
# device's flexible profile.
bus_load = Dict{Int, Vector{Float64}}()
bus_zone = Dict{Int, String}()
flex_component_load = Dict{Tuple{String, Int}, Vector{Float64}}()
for (key, name) in components
    cfg = CSV.read(joinpath(ENV["RUN_DIR"], "config", "load", "load_$(name)_config.csv"), DataFrame)
    ts  = read_series(year_series, "load_$(name)")
    "load_MW" in names(cfg) && DataFrames.rename!(cfg, :load_MW => :bus_load_MW)
    s = scaling[key] * ny_load_multiplier
    for r in eachrow(cfg)
        b = Int(r.bus_id)
        bus_zone[b] = r.zone
        contrib = s * r.participation_factor .* Float64.(ts[!, Symbol(r.zone)])
        bus_load[b] = get(bus_load, b, zeros(n_hours)) .+ contrib
        if key in FLEX_COMPONENTS
            flex_component_load[(key, b)] = get(flex_component_load, (key, b), zeros(n_hours)) .+ contrib
        end
    end
end

# 2. Gross zone totals (for proportional offset distribution)
zone_totals = Dict{String, Vector{Float64}}()
for (b, ts) in bus_load
    z = bus_zone[b]
    zone_totals[z] = get(zone_totals, z, zeros(n_hours)) .+ ts
end

# 3. Zone-level DPV + small hydro offsets (normalized ts × Pmax, summed by zone); the distributed solar and small hydro
# are also kept apart, for zonal.nc
dpv_ts = read_series(year_series, "solar")
offset_z = Dict{String, Vector{Float64}}()
dpv_z = Dict{String, Vector{Float64}}()
small_hydro_z = Dict{String, Vector{Float64}}()
for d in eachrow(df_solar_dpv)
    output = d.Pmax .* Float64.(dpv_ts[!, Symbol(d.Name)])
    offset_z[d.zone] = get(offset_z, d.zone, zeros(n_hours)) .+ output
    dpv_z[d.zone] = get(dpv_z, d.zone, zeros(n_hours)) .+ output
end
for hy in eachrow(filter(row -> row.is_small, df_hydro))
    output = hy.Pmax .* Float64.(hydro_ts[!, Symbol(hy.Name)])
    offset_z[hy.zone] = get(offset_z, hy.zone, zeros(n_hours)) .+ output
    small_hydro_z[hy.zone] = get(small_hydro_z, hy.zone, zeros(n_hours)) .+ output
end

# 4. Subtract offsets from each bus, weighted by its share of gross zone load
for (b, ts) in bus_load
    z = bus_zone[b]
    haskey(offset_z, z) || continue
    share = ts ./ max.(zone_totals[z], 1e-9)
    ts .-= share .* offset_z[z]
end

# 5. Loads added at single buses (src/added_loads.jl). They come after step 4, so they don't change how the distributed
# solar and small hydro are shared over the zone's buses.
added_table, added_series =
    add_loads!(bus_load, bus_zone, zone_totals, added_loads,
               Dict(Int(r.busIdx) => string(r.zone) for r in eachrow(df_bus)),
               () -> read_series(year_series, "load_added"))
for (r, l) in zip(eachrow(added_table), added_loads)
    println("  Added load $(r.name) at bus $(r.bus), zone $(r.zone): $(round(r.mean_mw; digits=1)) MW on " *
            "average, $(round(r.peak_mw; digits=1)) MW at most" *
            (l.value === nothing ? "" : "; cuts back above \$$(l.value)/MWh") *
            (l.shift_fraction > 0 ? "; $(round(100 * l.shift_fraction; digits=1))% of it can move" : ""))
end

# Step 4 subtracts from each bus a share of its zone's distributed solar and small hydro equal to the bus's share of
# the zone's gross load, so in hours when that output exceeds the zone's gross load, every bus in the zone goes
# negative, except one with a large enough added load. Step 6 clamps them at 0, dropping the excess; export_curtailment
# reports it as behind_meter curtailment.
behind_meter = Dict(string(z) => (available=v, dropped=zeros(length(v))) for (z, v) in offset_z)
for (b, ts) in bus_load
    z = string(bus_zone[b])
    haskey(behind_meter, z) && (behind_meter[z].dropped .+= max.(.-ts, 0.0))
end

# 6. Add to system (clamp ≥ 0)
for (b, ts) in bus_load
    bus = first(get_components(x -> PSY.get_number(x) == b, Bus, sys))
    _build_load(sys, bus, "load_$(b)", max.(ts, 0.0))
end
println("  Added $(length(bus_load)) loads")

# 7. Flexible demand (src/flexible_demand.jl): a ShiftablePowerLoad per load bus and flexible component
# (vehicles and heat pumps) and per added load that can move
flex_devices = add_flexible_demand!(sys, flexible_demand, flex_component_load, bus_load, bus_zone, base_power)
add_shifting_loads!(flex_devices, sys, added_loads, added_series, bus_load, bus_zone, base_power)
if nrow(flex_devices) > 0
    println("  Added $(nrow(flex_devices)) flexible demand devices, with flexible capacity " *
            join(["$(c) $(round(sum(flex_devices.capacity_mw[flex_devices.component .== c]); digits=1)) MW"
                  for c in union(FLEX_COMPONENTS, flex_devices.component)], ", "))
end
# Added loads that cut back when power is expensive (src/load_cut_back.jl)
cut_back_devices = add_cut_back_loads!(sys, added_loads, added_series, base_power)

# --- Energy periods for large hydro (hydro_energy_periods; src/hydro_periods.jl) ---
# Each period's energy is split across its hours by peak shaving against New York's net load (load less available wind
# and utility-scale solar), one unit after another, the largest first. Each step's share of a period flows into the
# unit's reservoir in the step's first hour of the period ("inflow", as a fraction of the reservoir's maximum level),
# and the reservoir empties at each period's end ("level_limit", 0 in the period's last hour).
hydro_available = Dict{String, Vector{Float64}}()
hydro_period_table = DataFrame(unit=String[], period=Int[], hours=Int[], energy_mwh=Float64[], pmax_mw=Float64[])
if hydro_energy_periods
    net = sum(max.(ts, 0.0) for ts in values(bus_load))
    for gen in eachrow(df_wind)
        net .-= gen.Pmax .* Float64.(wind_ts[!, Symbol(gen.Name)])
    end
    for gen in eachrow(df_solar_upv)
        net .-= gen.Pmax .* Float64.(upv_ts[!, Symbol(gen.Name)])
    end
    for name in sort(collect(keys(hydro_energy)); by=n -> -hydro_cap[n])
        share = zeros(n_hours)
        for (p, (h, en)) in sort(collect(hydro_energy[name]))
            share[h] .= peak_shave(net[h], en, hydro_cap[name])
            push!(hydro_period_table, (name, p, length(h), en, hydro_cap[name]))
        end
        net .-= share
        hydro_available[name] = share
        reservoir = get_component(PSY.HydroReservoir, sys, name)
        emax = PSY.get_storage_level_limits(reservoir).max
        PSY.add_time_series!(sys, reservoir, PSY.SingleTimeSeries("inflow",
            TimeArray(model_hours(), period_inflow(share, hydro_periods[name], interval) ./ emax)))
        PSY.add_time_series!(sys, reservoir, PSY.SingleTimeSeries("level_limit",
            TimeArray(model_hours(), level_limit(hydro_periods[name]))))
    end
    println("  Large hydro on energy periods: $(join(sort(collect(keys(hydro_energy))), ", ")) " *
            "($(nrow(hydro_period_table)) periods)")
end

# --- Neighbors as load and generators at their external buses ---
neighbors = nothing
if neighbor_nodes
    println("Building the neighbors' load and generators...")
    neighbors = build_neighbors!(sys, joinpath(ENV["RUN_DIR"], "config", "neighbors"), year_series, hourly_fuelcost,
                                 df_bus; fuel_mapping=fuel_mapping, pm_mapping=pm_mapping,
                                 renewable_cost=renewable_cost, storage_cost=storage_cost,
                                 storage_minimum=storage_minimum, ev=neighbor_ev,
                                 renewables=neighbor_renewables, heat_rate_basis, hydrogen_fuel)
end
neighbor_regions = neighbors === nothing ? String[] : neighbors.regions

# The neighbors' thermal table as build_neighbors! read it, with its heat rates (and COST_1) as the model uses them
neighbor_thermal = neighbors === nothing ? nothing : neighbors.thermal
# Every unit the model dispatches, with its generation or storage type and fuel, for zonal.nc and unit_summary.csv; it
# stops here, before the simulation, if a fuel has no CO2 factor
unit_types = unit_catalog(; thermal=df_thermal, nuclear=df_nuclear, hydrogen=df_hydrogen, hydro_large=df_hydro_large,
    hydro_cap=hydro_cap, wind=df_wind, solar_upv=df_solar_upv, storage=df_storage, pumped=df_pump,
    neighbor_units=neighbors === nothing ? nothing : neighbors.units,
    neighbor_thermal, neighbor_renewable=neighbors === nothing ? nothing : neighbors.renewable, hydrogen_fuel)
let bus_zone = Dict(Int(r.busIdx) => string(r.zone) for r in eachrow(df_bus))
    moved = [u for (u, b, z) in zip(unit_types.unit, unit_types.bus, unit_types.zone) if get(bus_zone, b, z) != z]
    isempty(moved) || @warn "zonal.nc and unit_summary.csv place these units in their bus's zone, which differs from " *
                            "the zone in their table: $(join(moved, ", "))"
end
# full_load_dispatch prices each MWh at the unit's heat rate at full output, so the outputs count fuel and CO2 at that
# rate; it holds the units with a floor at or above it: New York's nuclear units at ny_nuclear_floor if it is set, and
# every other unit at its value in output_floor's column of its table
floored = nothing
if thermal_formulation == "full_load_dispatch"
    let pmax = Dict(zip(unit_types.unit, unit_types.capacity_mw))
        ACORN.price_at_full_load!(thermal_units, [pmax[u] for u in thermal_units.unit])
    end
    ACORN.price_at_full_load!(unit_types, unit_types.capacity_mw)
    floored = ACORN.set_floors!(sys, ACORN.read_floors(output_floor, df_nuclear, neighbor_thermal;
                                                       ny_floor=ny_nuclear_floor), unit_types; ramp=floor_ramp)
    println("Output floors (" * (ny_nuclear_floor === nothing ? "output_floor $(repr(output_floor))" :
                                 "New York: ny_nuclear_floor $(ny_nuclear_floor); neighbors: output_floor " *
                                 repr(output_floor)) *
            "): $(nrow(floored)) units, $(round(sum(floored.floor_mw); digits=0)) MW of " *
            "$(round(sum(floored.pmax_mw); digits=0)) MW")
    for region in vcat("NY", sort(setdiff(union(neighbor_regions, floored.region), ["NY"])))
        g = floored[floored.region .== region, :]
        println("  $(region): " * (nrow(g) == 0 ? "no floor" :
                                  "floor $(join(sort(unique(g.floor)), ", ")) of Pmax, $(nrow(g)) units, " *
                                  "$(round(sum(g.floor_mw); digits=0)) of $(round(sum(g.pmax_mw); digits=0)) MW"))
    end
    for r in eachrow(floored)
        println("  $(r.unit) ($(r.region), $(r.type)): floor $(round(r.floor_mw; digits=1)) of " *
                "$(round(r.pmax_mw; digits=1)) MW, ramp $(round(r.ramp_up_mw_per_h; digits=1)) MW/h up, " *
                "$(round(r.ramp_down_mw_per_h; digits=1)) down")
    end
end
# thermal_derating: each thermal unit's available share of its capacity in each hour, from the hour's temperature in its
# zone or region (temperature_<year>.csv). "outages": the forced outage rates of src/model/thermal_derating.jl, at the
# quantile outage_severity of each fleet's capacity out. "ambient": the unit's capacity at that temperature, from its
# summer and winter ratings (src/model/thermal_ratings.jl). Both limit the units through one series.
limit_thermal = thermal_derating != "none"
if limit_thermal
    isfile(series_path(year_series, "temperature")) ||
        error("thermal_derating $(repr(thermal_derating)) needs the series temperature_$(sim_year).csv " *
              "(New York's zones and the neighbor regions, in °C), which is not in the series folder")
    # Each row's label in its own file: the previous year's last hours, the year's, the next year's first hours (a
    # Vector: an empty slice of the DateTime range fails)
    let stamps = collect(TIMESTAMPS_2019)
        global derating_temperature = ACORN.check_temperature(read_series(year_series, "temperature"),
            vcat(stamps[(end - year_series.before + 1):end], stamps, stamps[1:year_series.after]))
    end
    derated_units = ACORN.derating_units(; thermal=df_thermal, nuclear=df_nuclear, hydrogen=df_hydrogen,
        neighbor_units=neighbors === nothing ? nothing : neighbors.units, neighbor_thermal)
    rated = if ambient_derating
        ratings = ACORN.unit_ratings(derated_units; thermal=df_thermal, nuclear=df_nuclear, hydrogen=df_hydrogen,
                                     neighbor_thermal)
        rating_temperatures = ACORN.check_rating_temperatures(
            CSV.read(joinpath(gen_dir, "rating_temperatures.csv"), DataFrame), derated_units.column)
        ACORN.rated_shares(derated_units, ratings, rating_temperatures, derating_temperature)
    else
        ones(nrow(derating_temperature), nrow(derated_units))
    end
    derating_available = forced_outages ?
        rated .* ACORN.availability(derated_units, derating_temperature, outage_severity; rated) : rated
    ACORN.attach_derating!(sys, derated_units, derating_available, model_hours())
    println("Thermal units' available capacity (thermal_derating $(repr(thermal_derating))" *
            "$(forced_outages ? ", outage_severity $(outage_severity)" : "")): $(nrow(derated_units)) " *
            "units; in the year's hours:")
    year_rows = (year_series.before + 1):(year_series.before + YEAR_HOURS)
    for r in eachrow(ACORN.derating_summary(derated_units, derating_available[year_rows, :], TIMESTAMPS_2019))
        println("  $(r.fleet): $(round(r.capacity_mw; digits=0)) MW, available " *
                "$(round(100 * r.mean_available; digits=1))% on average, " *
                "$(round(100 * r.min_available; digits=1))% at the lowest ($(r.min_hour))")
    end
end
# thermal_commitment: the units that turn on and off, and how (src/model/thermal_commitment.jl)
committed_units = nothing
if thermal_commitment != "none"
    let file = something(options["commitment_parameters"], "")
        file = isempty(file) ? ACORN.default_commitment_parameters() : joinpath(gen_dir, file)
        global committed_units = ACORN.commitment_units(ACORN.read_commitment_parameters(file); thermal=df_thermal,
            hydrogen=df_hydrogen, neighbor_units=neighbors === nothing ? nothing : neighbors.units, neighbor_thermal)
    end
    nrow(committed_units) > 0 || error("thermal_commitment $(repr(thermal_commitment)): no unit has commitment")
    println("Thermal commitment ($(thermal_commitment)):")
    for g in groupby(committed_units, [:region, :unit_type, :fuel]; sort=true)
        println("  $(g.region[1]), $(g.unit_type[1]), $(g.fuel[1]): $(sum(g.units)) units, " *
                "$(round(sum(g.units .* g.unit_mw); digits=0)) MW")
    end
end
# Each zone's load before and after distributed solar and small hydro are subtracted (the neighbors' load has nothing
# subtracted)
load_stages = Dict(z => (gross=zone_totals[z], dpv=get(dpv_z, z, zeros(n_hours)),
                         small_hydro=get(small_hydro_z, z, zeros(n_hours)),
                         dropped=haskey(behind_meter, z) ? behind_meter[z].dropped : zeros(n_hours))
                   for z in keys(zone_totals))
if neighbors !== nothing
    for (b, series) in neighbors.bus_load
        r = string(neighbors.bus_zone[b])
        stages = get(load_stages, r,
                     (gross=zeros(n_hours), dpv=zeros(n_hours), small_hydro=zeros(n_hours), dropped=zeros(n_hours)))
        load_stages[r] = merge(stages, (gross=stages.gross .+ series,))
    end
end

# --- Reserves: New York's load, renewables and units only ---
println("Adding reserves...")
add_reserves(sys; base_power=base_power, keep=x -> in_new_york(x, neighbor_regions))
println("  Reserves added")

# --- Load shedding at every bus: added after the reserves, so the Shed_ units carry none; with neighbors "modeled",
# also at the external load buses, at the same penalty ---
shed_units = nothing
if shed_at_every_bus
    shed_units = neighbors === nothing ? add_shed_units!(sys, bus_load, bus_zone, load_shed_penalty) :
                 add_shed_units!(sys, merge(bus_load, neighbors.bus_load), merge(bus_zone, neighbors.bus_zone),
                                 load_shed_penalty)
end
load_zones = sort(unique(collect(values(bus_zone))))

# --- Hourly transmission ratings and tie limits ---
interface_ratio = nothing
line_ratio = nothing
tie_caps = nothing
schedules = nothing
if transmission_ratings == "dynamic"
    println("Attaching hourly transmission ratings...")
    f_if = series_path(year_series, "interface_ratings")
    interface_ratio = read_hourly_csv(year_series, "interface_ratings")
    attach_interface_ratings!(sys, interface_ratio, f_if, built_interfaces; static=neighbor_interfaces)
    f_line = series_path(year_series, "line_ratings")
    if isfile(f_line)
        line_ratio = read_hourly_csv(year_series, "line_ratings")
        attach_line_ratings!(sys, line_ratio, f_line; dropped=dropped_branches, replaced=table_branches)
    else
        @warn "No $(f_line): line ratings stay static"
    end
end
if scheduled_ties
    println("Attaching Source schedules...")
    schedules = attach_source_schedules!(sys, read_hourly_csv(year_series, "tie_schedule"),
                                         series_path(year_series, "tie_schedule"), source_static)
end
if tie_file
    println("Attaching hourly tie limits...")
    f_tie = series_path(year_series, ACORN.tie_series(tie_limits_mode))
    tie_caps = read_hourly_csv(year_series, ACORN.tie_series(tie_limits_mode))
    attach_tie_limits!(sys, tie_caps, f_tie, source_static)
    # With neighbors "modeled", the file caps the HQ Sources only
    neighbor_nodes && println("  The ties to ISO-NE, PJM and IESO keep the limits of tie table $(tie_table_name)")
end
PSY.set_units_base_system!(sys, UnitSystem.SYSTEM_BASE)

# The System is built, and nothing below changes it before transform_single_time_series! makes the forecasts.
# ACORN.build_system stops the run here and returns it.
ACORN.BUILD_ONLY[] && throw(ACORN.SystemBuilt(sys))

#
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
##
#

#
#
#
#
#
#
#

###############################################################################
# Simulation setup
###############################################################################
isdir(staging_dir) && rm(staging_dir; recursive=true)
mkpath(staging_dir)
# save_system: the System as built, before the forecasts, in three files that go to the year's folder with the results
# (docs/outputs.md)
const SYSTEM_FILES = ("system.json", "system_metadata.json", "system_time_series_storage.h5")
if save_system
    save_seconds = @elapsed PSY.to_json(sys, joinpath(staging_dir, SYSTEM_FILES[1]); force=true)
    println("System saved in $(round(save_seconds; digits=1)) s")
end

solver = if solver_name == "gurobi"
    optimizer_with_attributes(
        Gurobi.Optimizer,
        "TimeLimit"   => time_limit,
        "OutputFlag"  => 1,
        "LogToConsole" => 0,
        #"DualReductions"  => 0,   # ← disambiguates infeas vs unbounded
        #"LogFile"     => joinpath(year_output_dir, "gurobi.log"),
        "MIPGap"      => mip_gap,
        # each step from scratch: from the previous step's basis, Gurobi skips presolve, and the linear steps with
        # neighbors "modeled" took 8 to 10 times as long (HiGHS: the optimize hook below)
        "LPWarmStart" => 0,
        (solver_threads === nothing ? () : ("Threads" => Int(solver_threads),))...,
    )
else
    optimizer_with_attributes(
        HiGHS.Optimizer,
        "time_limit"  => time_limit,
        "mip_rel_gap" => mip_gap,
        "output_flag" => false,
        (solver_threads === nothing ? () : ("threads" => Int(solver_threads),))...,
    )
end


PSY.transform_single_time_series!(sys, Hour(horizon), Hour(interval))

ptdf = PTDF(sys)
if neighbors !== nothing
    try
        # the tie table's limits on single border branches, which replace their ratings
        limits = modeled_ties === nothing ? Dict{String, Tuple{Float64, Float64}}() :
                 Dict(r.ties => (Float64(r.import_mw), Float64(r.export_mw)) for r in eachrow(modeled_ties)
                      if r.ties in table_branches)
        report_neighbor_placement(ptdf, sys, neighbors; limits)
    catch e
        @error "The neighbors' placement check failed" exception=(e, catch_backtrace())
    end
end
mark_stage!("system")

# A branch with no rating in the network data gets 99999 MW (above), which never binds. Its flow limits are still two
# rows per branch and hour, each over every bus's injection, and together they hold most of the model's nonzeros and
# slow the solve (linear steps 3 to 5 times with HiGHS). With branch_flow_limits "auto", the branches have no flow
# limits when transmission_ratings is "static" and price_duals is false; the BR_ interfaces (above) then limit the
# rated branches' flows to the ratings in the network data, and no branch is built with one. StaticBranchUnbounded
# still builds the branches' flows (PTDFBranchFlow), which the interfaces sum and the results store.
rated_branches = PSY.with_units_base(sys, UnitSystem.NATURAL_UNITS) do
    count(b -> PSY.get_rating(b) < 99000.0, get_components(Line, sys)) +
    count(b -> PSY.get_rating(b) < 99000.0, get_components(Transformer2W, sys))
end
branch_formulation = branch_flow_limits == "always" || rated_branches > 0 || transmission_ratings == "dynamic" ||
                     price_duals ? StaticBranch : StaticBranchUnbounded
println("Branches: $(nameof(branch_formulation)) ($(rated_branches) built with a rating; " *
        "$(length(BRANCH_RATINGS)) whose flows BR_ interfaces limit)")
# monitored_branches "limited": PowerSimulations builds flows, and flow limits where the branches have them, only for
# the branches of monitored_branch_set (network_options.jl), and _unmonitored_flows (post_process.jl) computes the
# others' flows for the outputs. With no branch limits (StaticBranchUnbounded), the solver gets the same model as with
# "all".
branch_attributes = Dict{String, Any}()
monitored = Set(PSY.get_name(b) for T in (Line, Transformer2W) for b in get_components(T, sys))
if monitored_branches == "limited"
    monitored = monitored_branch_set(sys; line_ratio=line_ratio)
    branch_attributes["filter_function"] = let keep = monitored
        x -> PSY.get_name(x) in keep
    end
    UNMONITORED_BRANCHES[] = (
        names=Dict("PTDFBranchFlow__$(nameof(T))" => sort([PSY.get_name(b) for b in get_components(T, sys)
                                                            if !(PSY.get_name(b) in monitored)])
                   for T in (Line, Transformer2W)),
        ptdf=ptdf, base_power=base_power)
else
    println("Monitored branches: all $(length(monitored))")
end

template_uc = PSI.template_unit_commitment(;
    network=NetworkModel(PSI.PTDFPowerModel, use_slacks=true, PTDF_matrix=ptdf,
                         duals=price_duals ? [CopperPlateBalanceConstraint] : DataType[]),
)

branch_duals = price_duals ? [FlowRateConstraint] : DataType[]
if !limit_thermal
    set_device_model!(template_uc, ThermalStandard, THERMAL_FORMULATIONS[thermal_formulation])
else
    # The availability series becomes the units' ActivePowerTimeSeriesParameter (src/model/thermal_derating.jl)
    set_device_model!(template_uc, DeviceModel(ThermalStandard, ACORN.ThermalFullLoadDispatch;
        time_series_names=merge(PSI.get_default_time_series_names(ThermalStandard, ACORN.ThermalFullLoadDispatch),
                                Dict{Any, String}(PSI.ActivePowerTimeSeriesParameter => ACORN.DERATING_SERIES))))
end
set_device_model!(template_uc, DeviceModel(PSY.Source, ImportExportSourceModel;
                                           attributes=Dict{String, Any}("reservation" => one_way_trade)))
set_device_model!(template_uc, StandardLoad, StaticPowerLoad)
set_device_model!(template_uc, DeviceModel(EnergyReservoirStorage, StorageDispatchWithReserves;
                                           attributes=Dict{String, Any}("reservation" => one_way_storage)))
set_device_model!(template_uc, DeviceModel(Transformer2W, branch_formulation; duals=branch_duals,
                                           attributes=branch_attributes))
set_device_model!(template_uc, DeviceModel(Line, branch_formulation; duals=branch_duals, attributes=branch_attributes))
neighbor_nodes && set_device_model!(template_uc, TwoTerminalGenericHVDCLine, HVDCTwoTerminalLossless)
set_device_model!(template_uc, RenewableDispatch, RenewableFullDispatch)
set_device_model!(template_uc, HydroDispatch, HydroDispatchRunOfRiver)
nrow(flex_devices) > 0 && set_device_model!(template_uc, PSY.ShiftablePowerLoad, FlexibleLoadShift)
isempty(cut_back_devices) || set_device_model!(template_uc, PSY.InterruptiblePowerLoad, LoadCutBack)
if hydro_energy_periods
    # Large hydro on energy periods (src/hydro_periods.jl): turbines on reservoirs whose level is energy, with no
    # target at the end of the horizon; ACORNProblem adds the level limit, whose series is "level_limit"
    level_series = PSI.get_default_time_series_names(PSY.HydroReservoir, HydroEnergyModelReservoir)
    level_series[HydroLevelLimitParameter] = "level_limit"
    set_device_model!(template_uc, PSY.HydroTurbine, HydroTurbineEnergyDispatch)
    set_device_model!(template_uc, DeviceModel(PSY.HydroReservoir, HydroEnergyModelReservoir;
        attributes=Dict{String, Any}("energy_target" => false, "hydro_budget" => false),
        time_series_names=level_series))
end
# One model per interface, so the internal interfaces and the corridors can differ in slack and formulation
set_interface_models!(template_uc, sys; dynamic=transmission_ratings == "dynamic",
                      internal_slack=soft_limits, duals=price_duals)
set_service_model!(template_uc,
    ServiceModel(VariableReserve{ReserveUp}, RangeReserve; use_slacks=true))

models = SimulationModels(
    decision_models=[
        # ACORNProblem (src/hydro_periods.jl) adds the hydro period ends, the tie hurdle, the cuts of scheduled exports
        # and the Shed_ units' limits
        DecisionModel{hydro_energy_periods || tie_hurdle > 0 || shed_at_every_bus ? ACORNProblem :
                      PSI.GenericOpProblem}(
            template_uc,
            sys,
            name="UC",
            optimizer=solver,
            initialize_model=false,
            optimizer_solve_log_print=false,
            check_numerical_bounds=false,
            # true hands the solver the previous step's solution as a start, from which HiGHS skips presolve (5 to 10
            # times slower linear steps); Gurobi uses start values only for MIPs
            warm_start=warm_start,
            system_to_file=false,
            store_variable_names=false
        ),
    ],
)

sequence = SimulationSequence(models=models, ini_cond_chronology=InterProblemChronology())

# The year's steps start on 1 January at 00:00 and every `interval` hours after it, as long as each step's horizon ends
# within the model's hours. Without the next year's series that leaves 31 December as look-ahead only (364 steps with
# horizon 48 and interval 24); with them (overlap_days), the last step holds 31 December's last hour.
total_steps = min(cld(YEAR_HOURS, interval), fld(YEAR_HOURS + year_series.after - horizon, interval) + 1)
1 <= start_step <= total_steps || error("start_step must lie in 1:$(total_steps)")
steps = total_steps - start_step + 1
max_steps === nothing || (steps = min(steps, Int(max_steps)))
window_start = first(TIMESTAMPS_2019) + Hour((start_step - 1) * interval)
# With overlap_days, the simulation starts that many days before the first step of the window (before 1 January, on the
# previous year's series, for a window from step 1), or as early as the model's hours allow. The outputs drop these
# warm-up steps and keep the window's hours in the year.
warmup_steps = min(24 * overlap_days, year_series.before + (start_step - 1) * interval) ÷ interval
initial_time = window_start - Hour(warmup_steps * interval)
output_hours = min(steps * interval, YEAR_HOURS - (start_step - 1) * interval)
overlap_days > 0 && (RESULTS_WINDOW[] = (start_time=window_start, len=output_hours))
merge!(overlap_info, Dict("warmup_steps" => warmup_steps, "output_start" => string(window_start),
                          "output_hours" => output_hours))

sim = Simulation(
    name="sim",
    steps=warmup_steps + steps,
    models=models,
    sequence=sequence,
    simulation_folder=staging_dir,
    initial_time=initial_time,
)

###############################################################################
# Build and execute
###############################################################################
println("Building simulation for year $(sim_year) ($(steps) steps from $(window_start), $(horizon)h horizon" *
        (warmup_steps > 0 ? ", after $(warmup_steps) warm-up steps from $(initial_time))..." : ")..."))
build_status = nothing
build_seconds = @elapsed (build_status = build!(sim, serialize=true))
println("  Build status $(build_status) in $(round(build_seconds; digits=1)) s")
monitored_branches == "limited" &&
    check_monitored_branches(PSI.get_simulation_model(models, :UC), sys; line_ratio=line_ratio)
mark_stage!("build")
# HiGHS, too, solves each step from scratch (Gurobi: LPWarmStart, above). It would start from the previous step's
# basis and skip presolve, unless its solver is cleared first.
function solve_from_scratch!(m; kwargs...)
    solver_name == "highs" && HiGHS.Highs_clearSolver(JuMP.unsafe_backend(m))
    JuMP.optimize!(m; ignore_optimize_hook=true, kwargs...)
    return
end
commitment = nothing
let container = PSI.get_optimization_container(PSI.get_simulation_model(sim, :UC)), m = PSI.get_jump_model(container)
    if thermal_commitment != "none"
        global commitment = ACORN.add_commitment!(container, committed_units, thermal_commitment; keep=interval)
        JuMP.set_optimize_hook(m, (m; kwargs...) ->
            ACORN.solve_with_commitment!(m -> solve_from_scratch!(m; kwargs...), m, commitment))
    elseif solver_name == "highs"
        JuMP.set_optimize_hook(m, solve_from_scratch!)
    end
end
println("Executing simulation...")
# results_cache_mib bounds the results PowerSimulations keeps in memory after writing them, for reading back (default
# 128 MiB; PowerSimulations' own default is 1024). Whatever the cache's size, each table of results (a variable, dual,
# parameter or expression) is written once it has 1 MiB unwritten, and the simulation state's rows at every step.
execute_seconds = @elapsed begin
    simulation_status = execute!(sim; enable_progress_bar=false, cache_size_mib=options["results_cache_mib"])
end
# When a step fails, execute! logs the error and returns FAILED instead of throwing. Its results have zeros in the hours
# that were not solved, so the run stops before writing any.
simulation_status == PSI.RunStatus.SUCCESSFULLY_FINALIZED ||
    error("the simulation of $(sim_year) ended with status $(simulation_status), so no results were written; " *
          "PowerSimulations' error is in the log above and in simulation.log, under the staging folder $(staging_dir)")
println("  Executed in $(round(execute_seconds; digits=1)) s")
mark_stage!("execute")


###############################################################################
# Extract and save results
###############################################################################
results     = SimulationResults(sim; ignore_status=true)
results_uc  = get_decision_problem_results(results, "UC")
set_system!(results_uc, sys)

results_path = joinpath(results.path, "results")
mkpath(results_path)
monitored_branches == "limited" && check_unmonitored_flows(results_uc, ptdf, base_power)

file_attrib = ["schema_version" => RESULTS_SCHEMA_VERSION, "run_name" => run_name, "year" => sim_year]
if results_detail == "full"
    variables = PSI.read_realized_variables(results_uc; RESULTS_WINDOW[]...)
    export_results_nc(results_uc, variables, "UC", results_path; attrib=file_attrib)
    println("PowerSimulations' tables written to $(joinpath(results_path, "results.nc"))")
end

# One row per step solved; optimizer_stats.csv keeps the window's steps, without the warm-up
all_stats = PSI.read_optimizer_stats(results_uc)
optimizer_stats = all_stats[(warmup_steps + 1):end, :]
overlap_info["warmup_solve_seconds"] = sum(all_stats.solve_time[1:warmup_steps]; init=0.0)
CSV.write(joinpath(results_path, "optimizer_stats.csv"), optimizer_stats)
total_objective = sum(optimizer_stats.objective_value)
println("Total simulation objective value: $(round(total_objective; digits=2))")

commitment === nothing || ACORN.write_commitment(results_path, commitment,
    window_start .+ Hour.(0:(output_hours - 1)); skip=warmup_steps, attrib=file_attrib)

export_network_flows(results_uc, sys, results_path;
    interface_ratio=interface_ratio, line_ratio=line_ratio, tie_caps=tie_caps, tie_static=source_static,
    shed_units=shed_units, load_zones=load_zones, thermal_units=thermal_units, neighbor_regions=neighbor_regions,
    schedules=schedules)
# A failure in the neighbors' outputs is logged rather than stopping the run before its other outputs.
if neighbors !== nothing
    try
        export_neighbors(results_uc, sys, results_path; nb=neighbors, shed_units=shed_units)
    catch e
        @error "Writing neighbors.csv and neighbor_ties.csv failed" exception=(e, catch_backtrace())
    end
end
export_curtailment(results_uc, results_path; renewable_units=renewable_units, behind_meter=behind_meter,
                   hydro_available=hydro_available, base_power=base_power)
shed_units === nothing || CSV.write(joinpath(results_path, "shed_units.csv"), shed_units)
hydro_energy_periods && CSV.write(joinpath(results_path, "hydro_energy_periods.csv"),
                                  filter(r -> is_year_period(r.period), hydro_period_table))
flex_shifted = nrow(flex_devices) > 0 ? export_flexible_demand(results_uc, results_path, flex_devices) :
               Dict(c => 0.0 for c in FLEX_COMPONENTS)
isempty(added_loads) || export_added_loads(results_uc, results_path, added_table, added_series)
price_duals && write_price_inputs(ptdf, sys, results_path)
export_zonal_results(results_uc, sys, results_path; catalog=unit_types, ny_zones=string.(load_zones),
    load_stages=load_stages, flex_devices=flex_devices, shed_units=shed_units, base_power=base_power,
    hydro_available=hydro_available, storage_discharge_cost=storage_discharge_cost, ptdf=price_duals ? ptdf : nothing,
    attrib=file_attrib)
println("Results written to the staging folder $(results_path)")
# The staging folder is now at its largest: PowerSimulations' results file, its serialized problems and the results
# above. When the folder is in memory (a batch job with SCRATCH in memory), its size counts toward the run's memory.
staging_gb = round(sum(filesize(joinpath(d, f)) for (d, _, fs) in walkdir(staging_dir) for f in fs; init=0) / 2^30;
                   digits=3)
println("  Staging folder: $(staging_gb) GB")

mark_stage!("post_process")
open(joinpath(results_path, "timing.json"), "w") do io
    JSON.print(io, Dict(
        "schema_version" => RESULTS_SCHEMA_VERSION, "run_name" => run_name,
        "climate_scenario" => get(ENV, "CLIMATE_SCENARIO", ""),
        "year" => sim_year, "steps" => steps, "start_step" => start_step, "horizon_h" => horizon,
        "interval_h" => interval, "solver" => solver_name, "mip_gap" => mip_gap,
        "build_seconds" => build_seconds, "execute_seconds" => execute_seconds,
        "solve_seconds_total" => sum(all_stats.solve_time),
        "peak_memory_gb" => round(Int(Sys.maxrss()) / 2^30; digits=3),      # the process's peak resident memory
        "staging_gb" => staging_gb,                    # the staging folder at its largest, just before this file
        "results_cache_mib" => options["results_cache_mib"],
        "stage_seconds" => Dict(stage_marks[i][1] => round(stage_marks[i][2] - stage_marks[i - 1][2]; digits=2)
                                for i in 2:length(stage_marks)),
        "stage_peak_memory_gb" => Dict(m[1] => round(m[3] / 2^30; digits=3) for m in stage_marks[2:end]),
        "julia_threads" => Threads.nthreads(),
        "solver_package_version" => string(pkgversion(solver_name == "gurobi" ? Gurobi : HiGHS)),
        "objective_total" => total_objective,
        "flexible_demand_shifted_mwh" => flex_shifted,
        "overlap" => overlap_info,
        # With full_load_dispatch, each region's units with a floor and their floors (fractions of Pmax), as the run
        # resolved output_floor and ny_nuclear_floor
        "floors" => floored === nothing ? nothing :
                    Dict(region => Dict(r.unit => r.floor for r in eachrow(floored) if r.region == region)
                         for region in unique(floored.region)),
        "options" => Dict("transmission_ratings" => transmission_ratings, "tie_limits" => tie_limits_mode,
                          "interface_limits" => interface_limits_value, "tie_table" => tie_table_name,
                          "scheduled_ties" => scheduled_ties,
                          "soft_interface_limits" => soft_limits, "interface_overload_cost" => overload_cost,
                          "tie_hurdle" => tie_hurdle,
                          "cut_scheduled_exports" => options["cut_scheduled_exports"],
                          "shedding" => options["shedding"], "thermal_formulation" => thermal_formulation,
                          "output_floor" => thermal_formulation == "full_load_dispatch" ? output_floor : nothing,
                          "ny_nuclear_floor" =>
                              thermal_formulation == "full_load_dispatch" ? ny_nuclear_floor : nothing,
                          "floor_ramp" => thermal_formulation == "full_load_dispatch" ? floor_ramp : nothing,
                          "thermal_derating" => thermal_derating,
                          "outage_severity" => forced_outages ? outage_severity : nothing,
                          "thermal_commitment" => thermal_commitment,
                          "commitment_parameters" => options["commitment_parameters"],
                          "heat_rate_basis" => heat_rate_basis,
                          "one_way_trade" => one_way_trade, "price_duals" => price_duals,
                          "ny_load_multiplier" => ny_load_multiplier, "added_loads" => added_loads,
                          "import_prices" => options["import_prices"], "export_price" => export_price,
                          "import_co2_rates" => options["import_co2_rates"],
                          "neighbors" => neighbors_mode,
                          "storage_discharge_cost" => storage_discharge_cost,
                          "one_way_storage" => one_way_storage,
                          "storage_minimum" => storage_minimum,
                          "hydro_energy_periods" => hydro_energy_periods,
                          "neighbor_buses" => build_external,
                          "warm_start" => warm_start, "branch_flow_limits" => branch_flow_limits,
                          "branch_formulation" => string(nameof(branch_formulation)),
                          "branch_rating_interfaces" => length(rating_interfaces),
                          "monitored_branches" => monitored_branches, "monitored_branch_count" => length(monitored),
                          "threads" => solver_threads, "time_limit" => time_limit,
                          "results_detail" => results_detail, "overlap_days" => overlap_days,
                          "hydrogen_fuel" => hydrogen_fuel, "ny_gas_fuel" => ny_gas_fuel,
                          "rng_fuel_price" => rng_fuel_price, "save_system" => save_system,
                          "flexible_demand" => Dict(c => Dict(pairs(s)) for (c, s) in flexible_demand)),
    ), 2)
end
println("Timing written to $(joinpath(results_path, "timing.json")); peak memory " *
        "$(round(Int(Sys.maxrss()) / 2^30; digits=2)) GB")

println("\nSimulation complete!")
println("  Year:         $(sim_year)")
println("  Steps:        $(steps)")
println("  Results path: $(year_output_dir)")
if results_detail == "full"
    for (name, df) in variables
        println("  $(name): $(nrow(df)) rows x $(ncol(df)-1) components")
    end
end


# --- Keep PowerSimulations' log with the results, replace the year's folder, and drop the staging folder (with
# PowerSimulations' results file and serialized problems) ---
psi_log = joinpath(results.path, "logs", "simulation.log")
isfile(psi_log) && cp(psi_log, joinpath(results_path, "simulation.log"); force=true)
save_system && foreach(f -> mv(joinpath(staging_dir, f), joinpath(results_path, f); force=true), SYSTEM_FILES)
isdir(year_output_dir) && rm(year_output_dir; recursive=true)
mv(results_path, year_output_dir)
rm(staging_dir; recursive=true)


exit(0)
