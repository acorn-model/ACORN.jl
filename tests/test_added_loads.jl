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

settings(loads) = ACORN.added_load_settings(loads, 48)
basic(load) = load[(:name, :bus, :mw)]

@testset "the option's checks" begin
    @test isempty(settings([]))
    a = only(settings([Dict("name" => "a", "bus" => 82, "mw" => 5)]))
    @test basic(a) == (name="a", bus=82, mw=5.0)
    @test a.value === nothing && a.shift_fraction == 0          # fixed unless it says otherwise
    @test basic(only(settings([(name="a", bus=82)]))) == (name="a", bus=82, mw=nothing)      # as a keyword of run_year
    b = only(settings([(name="b", bus=82, mw=5, value=55)]))
    @test (b.value, b.min_level, b.ramp_cost) == (55.0, 0.0, 0.0)
    c = only(settings([(name="c", bus=82, mw=5, shift_fraction=0.5, max_delay_hours=8)]))
    @test (c.shift_fraction, c.max_advance_hours, c.max_delay_hours) == (0.5, 0, 8)
    for wrong in (Dict("name" => "a", "bus" => 82), 5, ["a"], [(bus=82, mw=5)], [(name="a", mw=5)],
                  [(name="a", bus="82", mw=5)], [(name="a", bus=82, mw=-1)], [(name="a", bus=82, mw="5")],
                  [(name="a", bus=82, zone="J")], [(name="a", bus=82), (name="a", bus=81)])
        @test_throws ErrorException settings(wrong)
    end
    for (wrong, message) in ((value=-1,) => "value must be a number of at least 0",
                             (value=55, min_level=2) => "min_level must be a number from 0 to 1",
                             (min_level=0.1,) => "min_level applies to a load that cuts back, which needs value",
                             (ramp_cost=5,) => "ramp_cost applies to a load that cuts back, which needs value",
                             (shift_fraction=0.5,) => "shift_fraction needs max_delay_hours",
                             (max_delay_hours=8,) => "need shift_fraction",
                             (shift_fraction=0.5, max_delay_hours=48) => "a whole number of hours from 0 to 47",
                             (value=55, shift_fraction=0.5, max_delay_hours=8) => "not both")
        @test_throws message settings([(; name="a", bus=82, mw=5, wrong...)])
    end
    # a cut must be cheaper than unserved load
    config = ACORN.JSON.parsefile(joinpath(TEST_RUN, "simulation.json"))
    config["added_loads"] = [(name="a", bus=82, mw=5, value=config["load_shed_penalty"])]
    @test_throws "must be below load_shed_penalty" ACORN.read_options(config)
end

@testset "each load is added to its bus and its zone" begin
    zones = Dict(1 => "J", 2 => "J", 3 => "K", 4 => "PJM_East")
    start() = (Dict(1 => [10.0, 20.0], 3 => [5.0, 5.0]), Dict(1 => "J", 3 => "K"),
               Dict("J" => [12.0, 22.0], "K" => [5.0, 5.0]))
    series() = DataFrame(datetime=["x", "y"], plant=[1.0, 2.0], negative=[1.0, -1.0])
    bus_load, bus_zone, totals = start()
    rows, by_name = add_loads!(bus_load, bus_zone, totals,
                               settings([(name="center", bus=2, mw=100), (name="plant", bus=1)]), zones, series)
    @test bus_load == Dict(1 => [11.0, 22.0], 2 => [100.0, 100.0], 3 => [5.0, 5.0])
    @test bus_zone == Dict(1 => "J", 2 => "J", 3 => "K")
    @test totals == Dict("J" => [113.0, 124.0], "K" => [5.0, 5.0])
    @test rows.mean_mw == [100.0, 1.5] && rows.peak_mw == [100.0, 2.0]
    @test by_name == Dict("center" => [100.0, 100.0], "plant" => [1.0, 2.0])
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

# Bus 50 is in zone C and bus 80 in zone K. The electrolyzer's value is below the price of imports.
const ELECTROLYZER = (name="electrolyzer", bus=50, mw=200, value=20, min_level=0.1)
const COMPUTING = (name="computing", bus=80, mw=300, shift_fraction=0.5, max_delay_hours=8)
flexible = run_day([(name="data center", bus=82, mw=500), ELECTROLYZER, COMPUTING])

zonal(folder, name) = NCDataset(joinpath(folder, "zonal.nc")) do data
    haskey(data, name) || return nothing
    by_zone = dimnames(data[name]) == ("zone", "time") ? permutedims(data[name][:, :]) : data[name][:, :]
    Dict(String(z) => Float64.(by_zone[:, i]) for (i, z) in enumerate(data["zone"][:]))
end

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
    for name in ("load_gross_mw", "load_mw")
        before, after = zonal(without, name), zonal(with, name)
        for z in keys(before)
            added = z == "J" ? fill(500.0, 24) : z == "C" ? plant[1:24] : zeros(24)
            @test after[z] ≈ before[z] .+ added atol = 0.05
        end
    end
end

@testset "a run: loads that cut back or move" begin
    table = CSV.read(joinpath(flexible, "added_loads.csv"), DataFrame)
    hourly = CSV.read(joinpath(flexible, "added_loads_hourly.csv"), DataFrame)
    @test table.name == ["data center", "electrolyzer", "computing"] == names(hourly)[2:end]
    row(name) = only(eachrow(table[table.name .== name, :]))
    @test nrow(hourly) == 24
    @test all(hourly[!, "data center"] .≈ 500)
    # the electrolyzer runs between its minimum and its full level, and cuts in some hours of the day
    used = hourly.electrolyzer
    @test all(20 - 1e-6 .<= used .<= 200 + 1e-6)
    @test row("electrolyzer").cut_mwh > 0
    @test row("electrolyzer").used_mwh ≈ sum(used) atol = 1e-3
    @test row("electrolyzer").cut_mwh ≈ 24 * 200 - sum(used) atol = 1e-3
    @test row("electrolyzer").moved_mwh == 0
    # the movable half of the computing load waits at most; it is never cut
    @test all(150 - 1e-6 .<= hourly.computing .<= 300 + 150 + 1e-6)
    @test row("computing").cut_mwh == 0
    devices = CSV.read(joinpath(flexible, "flexible_demand.csv"), DataFrame)
    device = only(eachrow(devices[devices.component .== "computing", :]))
    @test (device.device, device.bus, device.zone, device.capacity_mw) == ("flex_added_computing", 80, "K", 150.0)
    @test device.deferred_mwh ≈ row("computing").moved_mwh atol = 1e-3
    @test row("computing").used_mwh ≈ 24 * 300 - device.backlog_end_mwh atol = 1e-3
    # zonal.nc: the cuts are in the electrolyzer's zone and in the load after flexible demand
    cut, load, after = (zonal(flexible, n) for n in ("load_cut_mw", "load_mw", "load_after_flex_mw"))
    deferred, added = (zonal(flexible, n) for n in ("flex_deferred_mw", "flex_added_mw"))
    @test cut["C"] ≈ 200 .- used atol = 0.01
    @test all(all(iszero, cut[z]) for z in keys(cut) if z != "C")
    for z in keys(load)
        @test after[z] ≈ load[z] .- cut[z] .- deferred[z] .+ added[z] atol = 0.05
    end
    # without such loads, zonal.nc has no cuts, and without added loads the tables aren't written
    @test zonal(with, "load_cut_mw") === nothing
    @test isfile(joinpath(with, "added_loads.csv")) && !isfile(joinpath(without, "added_loads.csv"))
end

end
