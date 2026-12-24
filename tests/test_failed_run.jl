# Test that a run whose simulation fails stops with an error and writes no results (src/FULL_SIMULATION.jl), on one
# step of 1983 in test_run with HiGHS. From the repository root:
#
#     julia --project=. tests/test_failed_run.jl
using Test
import ACORN
import JSON

# The script runs in Main, as this file does, so the test's own names start with fr_ to stay clear of the script's
const fr_repo = normpath(joinpath(@__DIR__, ".."))
const fr_run = joinpath(fr_repo, "runs", "test_run")
const fr_tmp = mktempdir()
const fr_year = joinpath(fr_tmp, "output", "1983")
for (k, v) in ("PROJECT_DIR" => fr_repo, "RUN_DIR" => fr_run, "RUN_NAME" => "test_run",
               "CLIMATE_SCENARIO" => "historical", "TIMESERIES_DIR" => joinpath(fr_repo, "time_series", "historical"),
               "OUTPUT_DIR" => dirname(fr_year))
    ENV[k] = v
end
# Five times the load, with hard interface limits and no Shed_ units: only the reference bus's slack can meet the
# load, and the limits keep most of it from the zones that need it, so the first step is infeasible.
const fr_config = joinpath(fr_tmp, "simulation.json")
open(io -> JSON.print(io, merge(JSON.parsefile(joinpath(fr_run, "simulation.json")),
                                Dict{String, Any}("solver" => "highs", "max_steps" => 1, "ny_load_multiplier" => 5.0,
                                                  "soft_interface_limits" => false, "shedding" => "reference_bus"))),
     fr_config, "w")

@testset "a failed simulation stops the run and keeps the earlier results" begin
    # an earlier run's results; the script replaces only a folder that has a timing.json
    mkpath(fr_year)
    write(joinpath(fr_year, "timing.json"), "{}")
    write(joinpath(fr_year, "earlier.csv"), "kept")
    @test_throws "the simulation of 1983 ended with status" ACORN.run_script(fr_config, 1983)
    @test sort(readdir(fr_year)) == ["earlier.csv", "timing.json"]
    @test read(joinpath(fr_year, "earlier.csv"), String) == "kept"
    # the staging folder stays for inspection, with PowerSimulations' log and no results
    staging = joinpath(dirname(fr_year), ".1983.partial")
    files = [joinpath(d, f) for (d, _, fs) in walkdir(staging) for f in fs]
    @test any(f -> basename(f) == "simulation.log" && occursin("simulation failed", read(f, String)), files)
    @test !any(f -> basename(f) in ("timing.json", "zonal.nc", "optimizer_stats.csv"), files)
end
