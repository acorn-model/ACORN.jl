# Tests of added_loads: the option's checks, the loads' place in the bus loads (src/added_loads.jl), and one day of the
# example with two of them. From the repository root:
#
#     julia --project=. tests/test_added_loads.jl
#
# The model's variables stay in Main (new_process=false), so the test keeps its own in a module.
module AddedLoads
using Test
using NCDatasets
include(joinpath(@__DIR__, "made_up_inputs.jl"))
include(joinpath(@__DIR__, "..", "src", "added_loads.jl"))

const settings = ACORN.added_load_settings

@testset "the option's checks" begin
    @test isempty(settings([]))
    @test settings([Dict("name" => "a", "bus" => 82, "mw" => 5)]) == [(name="a", bus=82, mw=5.0)]
    @test settings([(name="a", bus=82)]) == [(name="a", bus=82, mw=nothing)]      # as a keyword of run_year
    for wrong in (Dict("name" => "a", "bus" => 82), 5, ["a"], [(bus=82, mw=5)], [(name="a", mw=5)],
                  [(name="a", bus="82", mw=5)], [(name="a", bus=82, mw=-1)], [(name="a", bus=82, mw="5")],
                  [(name="a", bus=82, zone="J")], [(name="a", bus=82), (name="a", bus=81)])
        @test_throws ErrorException settings(wrong)
    end
end

@testset "each load is added to its bus and its zone" begin
    zones = Dict(1 => "J", 2 => "J", 3 => "K", 4 => "PJM_East")
    start() = (Dict(1 => [10.0, 20.0], 3 => [5.0, 5.0]), Dict(1 => "J", 3 => "K"),
               Dict("J" => [12.0, 22.0], "K" => [5.0, 5.0]))
    series() = DataFrame(datetime=["x", "y"], plant=[1.0, 2.0], negative=[1.0, -1.0])
    bus_load, bus_zone, totals = start()
    rows = add_loads!(bus_load, bus_zone, totals, settings([(name="center", bus=2, mw=100), (name="plant", bus=1)]),
                      zones, series)
    @test bus_load == Dict(1 => [11.0, 22.0], 2 => [100.0, 100.0], 3 => [5.0, 5.0])
    @test bus_zone == Dict(1 => "J", 2 => "J", 3 => "K")
    @test totals == Dict("J" => [113.0, 124.0], "K" => [5.0, 5.0])
    @test rows.mean_mw == [100.0, 1.5] && rows.peak_mw == [100.0, 2.0]
    for wrong in ((name="center", bus=9, mw=1), (name="center", bus=4, mw=1), (name="absent", bus=1),
                  (name="negative", bus=1))
        @test_throws ErrorException add_loads!(start()..., settings([wrong]), zones, series)
    end
end

@testset "the series is needed only by a load without mw" begin
    options(loads) = ACORN.read_options(merge(ACORN.JSON.parsefile(joinpath(TEST_RUN, "simulation.json")),
                                              Dict{String, Any}("added_loads" => loads)))
    needed(loads) = any(f -> basename(f.path) == "load_added_1983.csv",
                        ACORN.required_inputs(options(loads), 1983; run_dir=TEST_RUN, project_dir=REPO,
                                              series_dir=joinpath(REPO, "time_series", "historical")))
    @test !needed([])
    @test !needed([(name="center", bus=82, mw=1000)])
    @test needed([(name="center", bus=82, mw=1000), (name="plant", bus=66)])
end

# Bus 82 already has a part of zone J's load, and bus 66, in zone C, has none
plant = daily(100, 300, 15)
series = series_folder()
write_series(series, "load_added", ["plant" => plant])
run_day(loads) = ACORN.run_year(TEST_RUN, 1983; solver="highs", max_steps=1, series_dir=series, output_dir=mktempdir(),
                                new_process=false, results_detail="full", added_loads=loads)
without = run_day([])
with = run_day([(name="data center", bus=82, mw=500), (name="plant", bus=66)])

@testset "a run: the loads are at their buses and in their zones' totals" begin
    function bus_loads(folder)
        NCDataset(joinpath(folder, "results.nc")) do data
            key = "ActivePowerTimeSeriesParameter__StandardLoad_UC"
            values = abs.(Float64.(data[key][:, :]))
            return Dict(String(n) => values[i, :] for (i, n) in enumerate(data["$(key)_component"][:]))
        end
    end
    before, after = bus_loads(without), bus_loads(with)
    @test setdiff(keys(after), keys(before)) == Set(["load_66"])
    for (name, load) in after
        added = name == "load_82" ? fill(500.0, 24) : name == "load_66" ? plant[1:24] : zeros(24)
        @test load ≈ get(before, name, zeros(24)) .+ added atol = 1e-6
    end
    zonal(folder, name) = NCDataset(joinpath(folder, "zonal.nc")) do data
        by_zone = dimnames(data[name]) == ("zone", "time") ? permutedims(data[name][:, :]) : data[name][:, :]
        Dict(String(z) => Float64.(by_zone[:, i]) for (i, z) in enumerate(data["zone"][:]))
    end
    for name in ("load_gross_mw", "load_mw")
        before, after = zonal(without, name), zonal(with, name)
        for z in keys(before)
            added = z == "J" ? fill(500.0, 24) : z == "C" ? plant[1:24] : zeros(24)
            @test after[z] ≈ before[z] .+ added atol = 0.05
        end
    end
end

end
