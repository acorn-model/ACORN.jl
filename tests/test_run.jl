# Tests of run_year, run_years, check_run and scripts/run.jl. From the repository root:
#
#     julia --project=. tests/test_run.jl
#
# The last two sets build the example run's System and simulate one day of it with HiGHS, which takes a few minutes.
using Test
import ACORN
import JSON

const REPO = joinpath(@__DIR__, "..")
const TEST_RUN = joinpath(REPO, "runs", "test_run")
include(joinpath(REPO, "scripts", "run.jl"))   # parse_arguments and main; it runs nothing when it is included

# the example run's folder without its simulation.json, which `settings` replaces
function run_folder(settings)
    dir = joinpath(mktempdir(), "my_run")
    mkpath(dir)
    cp(joinpath(TEST_RUN, "config"), joinpath(dir, "config"))
    write(joinpath(dir, "simulation.json"), JSON.json(settings))
    return dir
end
example = JSON.parsefile(joinpath(TEST_RUN, "simulation.json"))

@testset "a run's settings and folders" begin
    setup = ACORN._run_setup(TEST_RUN, "historical", nothing, nothing, (solver="highs", max_steps=7))
    @test setup.config["solver"] == "highs" && setup.config["max_steps"] == 7
    @test setup.config["horizon"] == example["horizon"]
    env = Dict(setup.env)
    @test env["RUN_NAME"] == "test_run" && env["CLIMATE_SCENARIO"] == "historical"
    @test samefile(env["TIMESERIES_DIR"], joinpath(REPO, "time_series", "historical"))
    @test env["OUTPUT_DIR"] == joinpath(abspath(TEST_RUN), "output", "historical")
    # the run's own file stays as it was
    @test JSON.parsefile(joinpath(TEST_RUN, "simulation.json")) == example
    # folders given by the user, and a run folder outside the repository with a trailing slash
    dir = run_folder(example)
    setup = ACORN._run_setup(dir * "/", "warm", "series", "results", ())
    env = Dict(setup.env)
    @test env["RUN_NAME"] == "my_run" && env["CLIMATE_SCENARIO"] == "warm"
    @test env["TIMESERIES_DIR"] == abspath("series") && env["OUTPUT_DIR"] == abspath("results")
    @test_throws "is not a run folder" ACORN._run_setup(mktempdir(), "historical", nothing, nothing, ())
end

@testset "sim_years" begin
    @test ACORN.sim_years(Dict("sim_years" => 1983)) == [1983]
    @test ACORN.sim_years(Dict("sim_years" => [1994, 2012])) == [1994, 2012]
    @test ACORN.sim_years(Dict("sim_years" => Dict("start" => 1983, "end" => 1985))) == [1983, 1984, 1985]
end

@testset "check_run" begin
    @test ACORN.check_run(TEST_RUN, 1983) === nothing
    @test ACORN._checked_years(ACORN._run_setup(TEST_RUN, "historical", nothing, nothing, ()), nothing) == [1983]
    # a wrong option and a missing year both stop before anything runs
    @test_throws "thermal_formulation must be one of" ACORN.check_run(TEST_RUN, 1983; thermal_formulation="uc")
    @test_throws "no_such_option" ACORN.check_run(TEST_RUN, 1983; no_such_option=1)
    # every year with a problem is named
    @test_throws r"files of 1984 are missing.*files of 1985 are missing"s ACORN.check_run(TEST_RUN, 1983:1985)
    out = mktempdir()
    @test_throws "input files of 1984 are missing" ACORN.run_years(TEST_RUN, 1983:1984; output_dir=out)
    @test isempty(readdir(out))
end

@testset "arguments of scripts/run.jl" begin
    @test parse_arguments(["runs/a"]) == ("runs/a", nothing, false, Dict())
    dir, years, check, keywords = parse_arguments(["runs/a", "1983", "1990-1992", "1991", "solver=highs", "max_steps=7",
        "price_duals=true", "--jobs", "4", "--output", "out", "--check"])
    @test (dir, years, check) == ("runs/a", [1983, 1990, 1991, 1992], true)
    @test keywords == Dict(:solver => "highs", :max_steps => 7, :price_duals => true, :jobs => 4, :output_dir => "out")
    @test_throws "unknown flag --job" parse_arguments(["runs/a", "--job", "4"])
    @test_throws "--jobs needs a value" parse_arguments(["runs/a", "--jobs"])
    @test_throws "wrong order" parse_arguments(["runs/a", "1990-1983"])
    @test_throws "is not a year" parse_arguments(["runs/a", "83"])
end

@testset "build_system from a run folder" begin
    file = joinpath(mktempdir(), "system.json")
    sys = ACORN.build_system(TEST_RUN, 1983; path=file, solver="highs", ny_load_multiplier=1.1)
    @test sys isa ACORN.PSY.System && isfile(file)
    @test_throws "build_system takes climate with a run folder" ACORN.build_system(
        joinpath(TEST_RUN, "simulation.json"), 1983; climate="historical")
end

@testset "one day of the example" begin
    out = mktempdir()
    before = Set(names(Main; all=true))
    folder = ACORN.run_year(TEST_RUN, 1983; solver="highs", max_steps=1, output_dir=out)
    @test folder == joinpath(out, "1983") && isfile(joinpath(folder, "timing.json"))
    @test isfile(joinpath(out, "logs", "1983.log"))
    @test JSON.parsefile(joinpath(out, "logs", "1983.json"))["max_steps"] == 1
    @test isempty(filter(n -> !startswith(string(n), "#"), setdiff(names(Main; all=true), before, [:folder, :out])))
    # in this session, the same results; the script's variables stay in Main
    here = ACORN.run_year(TEST_RUN, 1983; solver="highs", max_steps=1, output_dir=joinpath(out, "here"),
                          new_process=false)
    for file in ("unit_summary.csv", "interfaces.csv", "ties.csv", "zone_flows.csv")
        @test read(joinpath(here, file)) == read(joinpath(folder, file))
    end
    # a run that fails after the check says why: this results folder isn't ACORN's
    mkpath(joinpath(out, "other", "1983"))
    write(joinpath(out, "other", "1983", "notes.txt"), "mine")
    @test_throws "is not an ACORN results folder" ACORN.run_year(TEST_RUN, 1983; solver="highs", max_steps=1,
                                                                 output_dir=joinpath(out, "other"))
    @test_throws "is not an ACORN results folder" ACORN.run_year(TEST_RUN, 1983; solver="highs", max_steps=1,
                                                                 new_process=false, output_dir=joinpath(out, "other"))
    @test_throws "1 of 1 years failed: 1983" ACORN.run_years(TEST_RUN, 1983; solver="highs", max_steps=1,
                                                             output_dir=joinpath(out, "other"))
end
