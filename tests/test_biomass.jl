# One day of the example with biomass units in New York's thermal_config.csv. From the repository root:
#
#     julia --project=. tests/test_biomass.jl
# The model's variables stay in Main (new_process=false), so the test keeps its own in a module.
module Biomass
using Test
include(joinpath(@__DIR__, "made_up_inputs.jl"))

run_dir = mktempdir()
cp(joinpath(TEST_RUN, "config"), joinpath(run_dir, "config"))
cp(joinpath(TEST_RUN, "simulation.json"), joinpath(run_dir, "simulation.json"))
const TABLE = joinpath(run_dir, "config", "gen", "thermal_config.csv")
const COLUMNS = names(CSV.read(TABLE, DataFrame))

"Write thermal_config.csv with two 50 MW biomass units: one that costs less than any other unit, and one that costs more"
function write_units(costs)
    values = Dict("zone" => "K", "UnitType" => "Steam Turbine", "FuelType" => "Biomass", "Pmax" => 50.0, "Pmin" => 0.0,
                  "maxRamp10" => 50.0, "HeatRateLM_1" => 13.5, "HeatRateLM_0" => 0.0, "bus_id" => 79)
    rows = [merge(values, Dict("Name" => n, "COST_1" => c)) for (n, c) in zip(("cheap", "expensive"), costs)]
    CSV.write(TABLE, DataFrame([c => [get(r, c, 0) for r in rows] for c in COLUMNS]))
end
run_day(; options...) = ACORN.run_year(run_dir, 1983; solver="highs", max_steps=1, output_dir=mktempdir(),
                                       series_dir=joinpath(REPO, "time_series", "historical"), new_process=false, options...)

write_units((1.0, 4000.0))
@testset "biomass units cost their COST_1, and their fuel and CO2 are not counted" begin
    # a biomass unit's cost doesn't depend on its heat rate, so the basis of the heat rates doesn't change it
    for basis in ("hhv", "lhv")
        units = CSV.read(joinpath(run_day(; heat_rate_basis=basis), "unit_summary.csv"), DataFrame)
        unit(n) = only(eachrow(units[units.unit .== n, :]))
        @test unit("cheap").type == unit("expensive").type == "other_thermal"
        @test unit("cheap").generation_mwh ≈ 24 * 50 rtol = 1e-6
        @test unit("cheap").cost_usd ≈ 24 * 50 * 1.0 rtol = 1e-6
        @test unit("expensive").generation_mwh ≈ 0 atol = 1e-3
        @test unit("cheap").co2_t == unit("expensive").co2_t == 0
    end
end

write_units((1.0, missing))
@testset "a biomass unit without a COST_1 stops the run" begin
    @test_throws "needs a COST_1 for each biomass unit" run_day()
end

end
