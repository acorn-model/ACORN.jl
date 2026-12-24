# Run folders from a configuration file (src/new_run.jl), without running the model: what new_run writes and leaves
# alone, the errors, runs/example.toml, and scripts/new_run.jl from the shell.
using Test
import ACORN, JSON, TOML

const REPO = pkgdir(ACORN)
quiet(f) = redirect_stdout(f, devnull)
config(run) = JSON.parsefile(joinpath(run, "simulation.json"))

"""A `runs` folder with a copy of test_run, and a function that writes a configuration file beside it."""
function workspace()
    dir = mktempdir()
    runs = mkpath(joinpath(dir, "runs"))
    cp(joinpath(REPO, "runs", "test_run", "config"), joinpath(mkpath(joinpath(runs, "test_run")), "config"))
    cp(joinpath(REPO, "runs", "test_run", "simulation.json"), joinpath(runs, "test_run", "simulation.json"))
    file = joinpath(dir, "my_run.toml")
    return runs, (text -> (write(file, text); file))
end

@testset "a new run: the tables, the options and the years" begin
    runs, toml = workspace()
    base = config(joinpath(runs, "test_run"))
    run = quiet(() -> ACORN.new_run(toml("""
        name = "my_run"
        from = "test_run"
        years = "1980-1990"
        [options]
        solver = "highs"
        max_steps = 7
        load_scaling = { base = 1.1, res = 0.5, com = 0.1, ev = 0.3 }
        """); runs_dir=runs))
    @test run == joinpath(runs, "my_run")
    new = config(run)
    @test new["sim_years"] == Dict("start" => 1980, "end" => 1990)
    @test ACORN.sim_years(new) == 1980:1990
    @test (new["solver"], new["max_steps"]) == ("highs", 7)
    @test new["load_scaling"] == Dict("base" => 1.1, "res" => 0.5, "com" => 0.1, "ev" => 0.3)
    @test all(k -> new[k] == base[k], ("horizon", "interval", "base_power", "import_prices", "fuel_price_file"))
    @test Set(keys(new)) == union(setdiff(keys(base), ["_comment"]), ["_comment", "solver", "max_steps"])
    @test ACORN.read_options(new)["solver"] == "highs"
    tables(run) = [relpath(joinpath(d, f), run) => read(joinpath(d, f))
                   for (d, _, fs) in walkdir(joinpath(run, "config")) for f in fs]
    @test tables(run) == tables(joinpath(runs, "test_run"))

    # the tables are the user's to edit; an option taken out of the file goes back to the starting run's value
    table = joinpath(run, "config", "gen", "wind_config.csv")
    write(table, "edited")
    quiet(() -> ACORN.new_run(toml("name = \"my_run\"\nfrom = \"test_run\"\nyears = [1983, 1985]\n"); runs_dir=runs))
    @test read(table, String) == "edited"
    @test config(run)["load_scaling"] == base["load_scaling"]
    @test !haskey(config(run), "solver")
    @test ACORN.sim_years(config(run)) == [1983, 1985]
    @test !isfile(joinpath(run, "simulation_before.json"))
    @test config(joinpath(runs, "test_run")) == base
end

@testset "a run folder that exists already keeps its own simulation.json" begin
    runs, toml = workspace()
    run = joinpath(runs, "test_run")
    base = config(run)
    file = toml("name = \"test_run\"\nyears = 1983\n[options]\nprice_duals = true\n")
    for _ in 1:2                                         # the second call starts from the same file
        quiet(() -> ACORN.new_run(file; runs_dir=runs))
        @test config(run)["price_duals"] === true
        @test config(run)["load_scaling"] == base["load_scaling"]
        @test JSON.parsefile(joinpath(run, "simulation_before.json")) == base
    end
    # a simulation.json written by hand after that is not lost either
    write(joinpath(run, "simulation.json"), JSON.json(base))
    @test_throws "move one of them away" ACORN.new_run(file; runs_dir=runs)
    @test config(run) == base
end

@testset "an error writes nothing" begin
    runs, toml = workspace()
    head = "name = \"my_run\"\nfrom = \"test_run\"\nyears = 1983\n"
    for (text, message) in (
        head * "[options]\nmax_step = 7\n" => "my_run.toml: unknown key \"max_step\" (did you mean \"max_steps\"",
        head * "[options]\nsolver = \"cplex\"\n" => "solver",
        head * "[options]\nsim_years = 1984\n" => "key years",
        head * "solver = \"highs\"\n" => "put solver below the line [options]",
        head * "year = 1983\n" => "unknown key \"year\"",
        head * "[options]\nsolver = highs\n" => "not valid TOML",
        "from = \"test_run\"\nyears = 1983\n" => "name must be",
        "name = \"../my_run\"\nfrom = \"test_run\"\nyears = 1983\n" => "name must be",
        "name = \"my_run\"\nfrom = \"test_run\"\n" => "add the years",
        "name = \"my_run\"\nfrom = \"test_run\"\nyears = \"all\"\n" => "years must be",
        "name = \"my_run\"\nfrom = \"test_run\"\nyears = \"1990-1980\"\n" => "wrong order",
        "name = \"my_run\"\nfrom = \"no_run\"\nyears = 1983\n" => "no_run is not a run",
        "name = \"test_run\"\nfrom = \"test_run\"\nyears = 1983\n" => "cannot start from itself",
        "name = \"my_run\"\nyears = 1983\n" => "add from")
        @test_throws message ACORN.new_run(toml(text); runs_dir=runs)
    end
    @test readdir(runs) == ["test_run"]
    @test readdir(joinpath(runs, "test_run")) == ["config", "simulation.json"]
    @test_throws "no configuration file" ACORN.new_run("missing.toml"; runs_dir=runs)
end

@testset "runs/example.toml" begin
    runs, toml = workspace()
    text = read(joinpath(REPO, "runs", "example.toml"), String)
    run = quiet(() -> ACORN.new_run(toml(text); runs_dir=runs))
    base = config(joinpath(runs, "test_run"))
    @test all(k -> config(run)[k] == base[k], filter(!startswith("_"), collect(keys(base))))
    # every option is there once, and each value shown is one that the run accepts and that changes nothing
    shown = [m[1] => m[2] for m in eachmatch(r"^# (\w+) = ?(.*)$"m, text)]
    @test sort(first.(shown)) == sort([o.name for o in ACORN.OPTIONS if o.name != "sim_years"])
    set = join(["$(k) = $(v)" for (k, v) in shown if !isempty(v)], "\n")
    all_set = quiet(() -> ACORN.new_run(toml(replace(text, "my_run" => "all_set") * set * "\n"); runs_dir=runs))
    @test length(TOML.parse(set)) > 40
    @test ACORN.read_options(config(all_set)) == ACORN.read_options(config(run))
end

@testset "scripts/new_run.jl" begin
    runs, toml = workspace()
    julia(args...) = setenv(`$(Base.julia_cmd()) --project=$(REPO) $(joinpath(REPO, "scripts", "new_run.jl")) $(args)`;
                            dir=dirname(runs))
    file = basename(toml("name = \"my_run\"\nfrom = \"test_run\"\nyears = 1983\n[options]\nsolver = \"highs\"\n"))
    out = read(julia(file), String)
    @test occursin("no input file is missing for 1983", out)
    @test occursin("scripts/run.jl $(joinpath("runs", "my_run"))", out)
    @test config(joinpath(runs, "my_run"))["solver"] == "highs"
    toml("name = \"my_run\"\nfrom = \"test_run\"\nyears = 1984\n")          # no series for 1984
    err = IOBuffer()
    @test !success(pipeline(julia(file); stdout=devnull, stderr=err))
    @test occursin("1984", String(take!(err)))
end
