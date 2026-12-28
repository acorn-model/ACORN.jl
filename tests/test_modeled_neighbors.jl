# One day of the example with neighbors="modeled", on made-up neighbors: four regions with their own load, units and
# storage, one of which (Ontario) can't meet its load. From the repository root:
#
#     julia --project=. tests/test_modeled_neighbors.jl
# The model's variables stay in Main (new_process=false), so the test keeps its own in a module.
module ModeledNeighbors
using Test
import JSON
import PowerSystems as PSY
include(joinpath(@__DIR__, "made_up_inputs.jl"))

# Each region's buses with their shares of its load and units, the MW of its gas units, and of its nuclear units
const REGIONS = Dict(
    "ISONE" => (shares=Dict(21 => 0.4, 29 => 0.3, 35 => 0.3), gas=4000.0, nuclear=500.0),
    "PJM_East" => (shares=Dict(124 => 0.5, 125 => 0.5), gas=5000.0, nuclear=1000.0),
    "PJM_Rest" => (shares=Dict(132 => 0.4, 134 => 0.3, 138 => 0.3), gas=5000.0, nuclear=2000.0),
    "IESO" => (shares=Dict(102 => 0.5, 103 => 0.5), gas=0.0, nuclear=500.0))
const LOAD = Dict("ISONE" => daily(2400, 3600, 20), "PJM_East" => daily(3200, 4800, 20),
                  "PJM_Rest" => daily(4000, 6000, 20), "IESO" => daily(1200, 2800, 14))
const EV_LOAD = Dict(r => 0.05 .* daily(0, 3000, 0) for r in keys(REGIONS))
const FACTOR = Dict("ISONE" => 1.1, "PJM_East" => 1.0, "PJM_Rest" => 1.0, "IESO" => 1.0)      # monthly_factors.csv
const ADDED = Dict("ISONE" => 0.0, "PJM_East" => 0.0, "PJM_Rest" => 0.0, "IESO" => 200.0)     # MW, likewise

run_dir = mktempdir()
cp(joinpath(TEST_RUN, "config"), joinpath(run_dir, "config"))
cp(joinpath(TEST_RUN, "simulation.json"), joinpath(run_dir, "simulation.json"))
tables = mkpath(joinpath(run_dir, "config", "neighbors"))
write_table(file, rows) = CSV.write(joinpath(tables, file), DataFrame(rows))

write_table("loads.csv", [(region=r, bus_id=b, share=s) for (r, x) in REGIONS for (b, s) in x.shares])
write_table("monthly_factors.csv", [(region=r, month=m, factor=FACTOR[r], add_mw=ADDED[r]) for r in keys(REGIONS) for m in 1:12])
unit(; name, bus, type, fuel, pmax, heat_rate=0.0, cost=missing, region, price=missing) =
    (Name=name, bus_id=bus, UnitType=type, FuelType=fuel, Pmax=pmax, Pmin=0.0, maxRamp10=missing,
     HeatRateLM_1=heat_rate, HeatRateLM_0=0.0, COST_1=cost, region=region, fuel_price_column=price)
gas = [unit(name="gas_$b", bus=b, type="Combined Cycle", fuel="Natural Gas", pmax=s * x.gas, heat_rate=7.5, region=r,
            price="NG_F2I") for (r, x) in REGIONS if x.gas > 0 for (b, s) in x.shares]
nuclear = [unit(name="nuclear_$b", bus=b, type="Steam Turbine", fuel="Nuclear", pmax=s * x.nuclear, cost=5.0, region=r)
           for (r, x) in REGIONS for (b, s) in x.shares]
write_table("thermal_config.csv", vcat(gas, nuclear))
# two wind farms share a bus, as do two solar farms, so that neighbor_renewables="bus" has units to combine
write_table("renewable_config.csv", (Name=["wind_1", "wind_2", "solar_1", "solar_2"], bus_id=[21, 21, 124, 124],
                                     Pmax=[300.0, 100.0, 400.0, 200.0], region=["ISONE", "ISONE", "PJM_East", "PJM_East"],
                                     kind=["wind", "wind", "solar", "solar"],
                                     technology=["onshore_wind", "offshore_wind", "solar", "solar"]))
write_table("hydro_config.csv", (Name=["hydro_1", "hydro_2"], bus_id=[29, 29], Pmax=[100.0, 50.0], region=["ISONE", "ISONE"]))
write_table("storage_config.csv", (Name=["battery"], bus_id=[125], EndCap=[200.0], EndEnergyCap=[800.0], region=["PJM_East"]))

wind = Dict("wind_1" => daily(0.2, 0.8, 0), "wind_2" => daily(0.3, 0.9, 6))
series = series_folder()
write_series(series, "neighbor_load", LOAD)
write_series(series, "neighbor_ev", EV_LOAD)
write_series(series, "neighbor_wind", wind)
write_series(series, "neighbor_solar", ["solar_1" => max.(daily(-1.0, 0.8, 17), 0), "solar_2" => max.(daily(-1.0, 0.6, 17), 0)])
write_series(series, "neighbor_hydro", ["hydro_1" => fill(0.5, length(HOURS)), "hydro_2" => daily(0.3, 0.7, 0)])

# one_way_trade=false leaves no whole-number decisions, so the two runs' costs can be compared closely
run_day(renewables) = ACORN.run_year(run_dir, 1983; solver="highs", max_steps=1, series_dir=series, output_dir=mktempdir(),
                                 new_process=false, neighbors="modeled", neighbor_ev=true,
                                 neighbor_renewables=renewables, one_way_trade=false)
folder = run_day("units")
result(file, dir=folder) = CSV.read(joinpath(dir, file), DataFrame)
const TOLERANCE = 1e-3      # MW

regions = result("neighbors.csv")
region(r) = regions[regions.region .== r, :]
ties = result("neighbor_ties.csv")

@testset "each region's load: its series times the month's factor, plus the added load and electric vehicles" begin
    @test sort(unique(regions.region)) == sort(collect(keys(REGIONS)))
    for r in keys(REGIONS)
        @test region(r).load_mw ≈ (LOAD[r] .* FACTOR[r] .+ ADDED[r] .+ EV_LOAD[r])[1:24] rtol = 1e-6
    end
end

@testset "each region's supply, shedding and trade add up to its load" begin
    supply = regions.thermal_mw .+ regions.wind_mw .+ regions.solar_mw .+ regions.hydro_mw .+
             regions.storage_discharge_mw .- regions.storage_charge_mw .+ regions.shed_mw
    @test supply ≈ regions.load_mw .+ regions.net_export_to_ny_mw .+ regions.net_export_to_neighbors_mw atol = TOLERANCE
    # what the regions send to each other cancels, and what they send to New York crosses the ties
    @test all(abs.(combine(groupby(regions, :DateTime), :net_export_to_neighbors_mw => sum => :x).x) .< TOLERANCE)
    for r in keys(REGIONS)
        crossed = combine(groupby(ties[ties.region .== r, :], :DateTime), :flow_to_ny_mw => sum => :x).x
        @test crossed ≈ region(r).net_export_to_ny_mw atol = TOLERANCE
    end
end

@testset "supply stays within what the units can produce" begin
    for (r, x) in REGIONS
        @test all(region(r).thermal_mw .<= x.gas + x.nuclear + TOLERANCE)
    end
    @test all(region("ISONE").wind_mw .<= (300 .* wind["wind_1"] .+ 100 .* wind["wind_2"])[1:24] .+ TOLERANCE)
    @test all(region("PJM_East").storage_discharge_mw .<= 200 + TOLERANCE)
end

limits = CSV.read(joinpath(REPO, "src", "data", "tie_limits_rna2026.csv"), DataFrame)
limits = limits[limits.applies_to .== "modeled", :]

@testset "ties: flows within NYISO's limits, one tie at a time and in groups" begin
    flow = Dict((t.tie, t.DateTime) => t.flow_to_ny_mw for t in eachrow(ties))
    for limit in eachrow(limits), t in unique(ties.DateTime)
        total = sum(flow[(String(name), t)] for name in split(limit.ties, ";"))
        @test -limit.export_mw - TOLERANCE <= total <= limit.import_mw + TOLERANCE
    end
end

@testset "a region that is short sheds only what its own units and the ties can't supply" begin
    ieso = region("IESO")
    most = REGIONS["IESO"].nuclear + only(limits.export_mw[limits.name .== "IESO"])
    @test ieso.shed_mw ≈ max.(ieso.load_mw .- most, 0) atol = TOLERANCE
    @test 0 < count(>(1), ieso.shed_mw) < 24
    @test all(region(r).shed_mw == zeros(24) || maximum(region(r).shed_mw) < TOLERANCE for r in ("ISONE", "PJM_East", "PJM_Rest"))
    summary = result("unserved_summary_neighbors.csv")
    @test only(summary.unserved_mwh[summary.zone .== "IESO"]) ≈ sum(ieso.shed_mw) atol = 24 * TOLERANCE
end

@testset "storage_minimum: the least energy each storage unit keeps" begin
    # the year's System, without running it: New York's batteries and pumped storage and the neighbor's battery
    levels(; options...) = begin
        config = joinpath(run_dir, "simulation_storage.json")
        open(io -> JSON.print(io, merge(JSON.parsefile(joinpath(run_dir, "simulation.json")),
                                        Dict{String, Any}("solver" => "highs", "neighbors" => "modeled"),
                                        Dict{String, Any}(string(k) => v for (k, v) in options))), config, "w")
        sys = withenv("PROJECT_DIR" => REPO, "RUN_DIR" => run_dir, "RUN_NAME" => "storage", "CLIMATE_SCENARIO" => "historical",
                      "TIMESERIES_DIR" => series, "OUTPUT_DIR" => mktempdir()) do
            ACORN.build_system(config, 1983)
        end
        Dict(PSY.get_name(d) => PSY.get_storage_level_limits(d) for d in PSY.get_components(PSY.EnergyReservoirStorage, sys))
    end
    default = levels()
    @test "battery" in keys(default) && length(default) > 1
    @test all(==((min=0.0, max=1.0)), values(default))
    @test all(==((min=0.2, max=1.0)), values(levels(storage_minimum=0.2)))
end

@testset "neighbor_renewables=\"bus\" combines the wind and solar farms at a bus without changing the result" begin
    combined = run_day("bus")
    cost(dir) = only(result("optimizer_stats.csv", dir).objective_value)
    @test cost(combined) ≈ cost(folder) rtol = 1e-8
    @test result("neighbors.csv", combined).load_mw ≈ regions.load_mw
end

end
