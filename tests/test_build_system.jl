# Tests of ACORN.build_system and the save_system option (src/ACORN.jl, src/FULL_SIMULATION.jl) on 1983 in test_run,
# with HiGHS: the System that build_system returns and saves, the System that a one-step run with save_system leaves
# in the year's folder and the one it simulated, and a build that stops with an error. From the repository root:
#
#     julia --project=. tests/test_build_system.jl
using Test
import ACORN
import JSON
import PowerSystems as PSY

# The script runs in Main, as this file does, so the test's own names start with bs_ to stay clear of the script's
const bs_repo = normpath(joinpath(@__DIR__, ".."))
const bs_run = joinpath(bs_repo, "runs", "test_run")
const bs_year = 1983
const bs_tmp = mktempdir()
const bs_output = joinpath(bs_tmp, "output")
for (k, v) in ("PROJECT_DIR" => bs_repo, "RUN_DIR" => bs_run, "RUN_NAME" => "test_run",
               "CLIMATE_SCENARIO" => "historical", "TIMESERIES_DIR" => joinpath(bs_repo, "time_series", "historical"),
               "OUTPUT_DIR" => bs_output)
    ENV[k] = v
end
const bs_config = joinpath(bs_tmp, "simulation.json")
open(io -> JSON.print(io, merge(JSON.parsefile(joinpath(bs_run, "simulation.json")),
                                Dict{String, Any}("solver" => "highs", "max_steps" => 1, "save_system" => true))),
     bs_config, "w")

# The components and their values, without the time series, which bs_same_series compares
bs_same(a, b) = PSY.compare_values(a, b; exclude=Set([:time_series_manager]))
# The same static series on each component, with the same values. b's series are looked up by a's names and features,
# since the keys hold a Dict and two equal keys are not ==.
function bs_same_series(a, b)
    static(x) = filter(k -> k isa PSY.IS.StaticTimeSeriesKey, PSY.get_time_series_keys(x))
    n = 0
    for c in PSY.get_components(PSY.Component, a)
        d = PSY.get_component(typeof(c), b, PSY.get_name(c))
        d === nothing && return false
        length(static(c)) == length(static(d)) || return false
        for k in static(c)
            features = Dict(Symbol(f) => v for (f, v) in k.features)
            PSY.get_time_series_values(c, k) ==
                PSY.get_time_series_values(k.time_series_type, d, k.name; resolution=k.resolution, features...) ||
                return false
            n += 1
        end
    end
    return n > 0
end

bs_built = nothing
@testset "build_system" begin
    args = copy(ARGS)
    saved = joinpath(bs_tmp, "built", "system.json")
    mkpath(dirname(saved))
    global bs_built = ACORN.build_system(bs_config, bs_year; path=saved)
    @test bs_built isa PSY.System
    @test !ACORN.BUILD_ONLY[]
    @test ARGS == args
    # nothing is written to OUTPUT_DIR, not even the staging folder
    @test !ispath(bs_output) || isempty(readdir(bs_output))
    @test length(PSY.get_components(PSY.ACBus, bs_built)) > 0
    @test length(PSY.get_components(PSY.ThermalStandard, bs_built)) > 0
    # no forecasts yet
    @test PSY.get_forecast_horizon(bs_built) === nothing
    @test sort(readdir(dirname(saved))) == ["system.json", "system_metadata.json", "system_time_series_storage.h5"]
    reloaded = PSY.System(saved)
    @test bs_same(reloaded, bs_built)
    @test bs_same_series(reloaded, bs_built) && bs_same_series(bs_built, reloaded)
end

# NYISO's groups: ConEd-LIPA (IF_15, I and J into K) and UPNY-SENY (IF_16, E, F and ISO-NE into G). Without the
# external buses, UPNY-SENY's branch from ISO-NE into G (35-73) is not built and is left out of it.
@testset "the group interfaces" begin
    iface(sys, n) = PSY.get_component(PSY.TransmissionInterface, sys, n)
    members(sys, n) = sort(collect(keys(PSY.get_direction_mapping(iface(sys, n)))))
    @test members(bs_built, "IF_15") == ["78-79", "78-80", "79-82"]
    @test PSY.get_direction_mapping(iface(bs_built, "IF_15"))["79-82"] == -1.0
    @test PSY.get_active_power_flow_limits(iface(bs_built, "IF_15")) == (min=-36.25, max=32.5)
    @test members(bs_built, "IF_16") == ["37-39", "38-77"]
    @test length(collect(PSY.get_contributing_devices(bs_built, iface(bs_built, "IF_16")))) == 2
    @test PSY.get_active_power_flow_limits(iface(bs_built, "IF_16")) == (min=-99.99, max=55.0)
    config = joinpath(bs_tmp, "simulation_external.json")
    open(io -> JSON.print(io, merge(JSON.parsefile(bs_config),
                                    Dict{String, Any}("neighbor_buses" => true, "save_system" => false))), config, "w")
    external = ACORN.build_system(config, bs_year)
    @test members(external, "IF_16") == ["35-73", "37-39", "38-77"]
    @test length(collect(PSY.get_contributing_devices(external, iface(external, "IF_16")))) == 3
end

@testset "a build that stops with an error" begin
    args = copy(ARGS)
    # the repository holds only 1983's series
    @test_throws "missing" ACORN.build_system(bs_config, 1900)
    @test !ACORN.BUILD_ONLY[]
    @test ARGS == args
    # an interface of the limits table that the mapping leaves out, as in a run folder whose mapping is older
    run_dir = joinpath(mktempdir(), "test_run")
    cp(bs_run, run_dir)
    mapping = joinpath(run_dir, "config", "grid", "interfaceflow_mapping.csv")
    rows = readlines(mapping)
    write(mapping, join(filter(!startswith("16,"), rows), "\n") * "\n")
    withenv("RUN_DIR" => run_dir) do
        @test_throws "IF_16 is in interfaceflow_limits.csv but has no branches" ACORN.build_system(bs_config, bs_year)
    end
end

@testset "save_system in a run" begin
    @test ACORN.run_script(bs_config, bs_year) == 0
    year_dir = joinpath(bs_output, string(bs_year))
    files = readdir(year_dir)
    @test all(in(files), ["system.json", "system_metadata.json", "system_time_series_storage.h5", "timing.json"])
    @test !isdir(joinpath(bs_output, ".$(bs_year).partial"))
    @test JSON.parsefile(joinpath(year_dir, "timing.json"))["options"]["save_system"] === true
    saved = PSY.System(joinpath(year_dir, "system.json"))
    @test bs_same(saved, bs_built)
    @test bs_same_series(saved, bs_built)
    # the System the run simulated, the script's sys in Main, apart from the forecasts the script made from its series
    simulated = Main.sys
    PSY.set_units_base_system!(simulated, PSY.UnitSystem.SYSTEM_BASE)
    @test bs_same(saved, simulated)
    @test bs_same_series(saved, simulated)
end
