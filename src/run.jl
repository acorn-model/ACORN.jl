# Running the model from a run folder: run_year and run_years, which scripts/run.jl calls from the shell. By default,
# each year runs in a Julia process of its own, so that nothing of the model script (src/FULL_SIMULATION.jl) stays in
# the session.

const REPO = dirname(@__DIR__)

# A run's settings and folders: simulation.json's keys with `changes` over them, and the environment variables that the
# model script reads.
function _run_setup(run_dir, climate, series_dir, output_dir, changes)
    run_dir = abspath(run_dir)
    file = joinpath(run_dir, "simulation.json")
    isfile(file) || error("$(run_dir) is not a run folder: it has no simulation.json")
    config = merge(JSON.parsefile(file), Dict{String, Any}(string(k) => v for (k, v) in pairs(changes)))
    series_dir = series_dir === nothing ? joinpath(REPO, "time_series", climate) : abspath(series_dir)
    output_dir = output_dir === nothing ? joinpath(run_dir, "output", climate) : abspath(output_dir)
    env = ("PROJECT_DIR" => REPO, "RUN_DIR" => run_dir, "TIMESERIES_DIR" => series_dir, "OUTPUT_DIR" => output_dir,
           "RUN_NAME" => basename(rstrip(run_dir, ['/', '\\'])), "CLIMATE_SCENARIO" => climate)
    return (; config, env, run_dir, series_dir, output_dir)
end

# Stops if an option of the run fails its check or an input file of `year` is missing
function _check_run(setup, year)
    options = read_options(setup.config)
    files = required_inputs(options, year; run_dir=setup.run_dir, series_dir=setup.series_dir, project_dir=REPO)
    absent = missing_inputs(files)
    isempty(absent) || error("$(length(absent)) of the $(length(files)) input files of $(year) " *
                             "$(length(absent) == 1 ? "is" : "are") missing:\n" *
                             sprint(print_missing_inputs, absent))
    return nothing
end

# The years to simulate, after checking all of them: the error names every year that has a problem
function _checked_years(setup, years)
    years = years === nothing ? sim_years(setup.config) : Int[years...]
    problems = String[]
    for year in years
        try
            _check_run(setup, year)
        catch e
            e isa ErrorException || rethrow()
            push!(problems, e.msg)
        end
    end
    isempty(problems) || error(join(unique(problems), "\n"))
    return years
end

"""
    check_run(run_dir, years=nothing; climate="historical", series_dir=nothing, options...)

Check a run's options and look for every input file it reads, without running it.

# Arguments
- `run_dir`: the run's folder, which holds `simulation.json` and `config/`.
- `years`: one year or several. Without it, the years are `sim_years` in the run's `simulation.json`.
- `climate`, `series_dir` and any option as a keyword: as for [`run_year`](@ref).

# Returns
Nothing. It prints a line if nothing is wrong. Otherwise the error says which option is wrong, or which files each
year lacks.

# Example
```julia
ACORN.check_run("runs/test_run", 1983; solver="highs")
```
"""
function check_run(run_dir, years=nothing; climate="historical", series_dir=nothing, options...)
    years = _checked_years(_run_setup(run_dir, climate, series_dir, nothing, options), years)
    println("The options are valid and no input file is missing for $(join(years, ", ")).")
end

# The part of a failed run's log that says why it failed: the error, or the log's end if it names none
function _failure(log)
    lines = readlines(log)
    i = findlast(l -> startswith(l, "ERROR"), lines)
    return join(i === nothing ? last(lines, 25) : lines[i:min(i + 9, end)], "\n")
end

"""
    run_year(run_dir, year; climate="historical", series_dir=nothing, output_dir=nothing, new_process=true,
             options...) -> String

Simulate `year` of the run in the folder `run_dir` and return the folder with its results.

The options and input files are checked first. The function prints a line when the model starts and when it
finishes.

# Arguments
- `run_dir`: the run's folder, which holds `simulation.json` and `config/`.
- `year`: the weather year.
- `climate`: the climate scenario, which names the folder of hourly series, `time_series/<climate>`.
- `series_dir`: the folder of hourly series, if it is somewhere else. It must hold every series of the run.
- `output_dir`: the folder for the results, `<run_dir>/output/<climate>` by default. The results go to its subfolder
  `<year>` and replace earlier results there, so give each set of options its own `output_dir`.
- `new_process`: by default the model runs in a separate Julia process, which leaves nothing in your session. Each
  call then compiles the model again, which takes a minute or two. With `false`, the model runs in your session: the
  first call takes as long, and later ones save that time. The model's variables then stay in `Main` and can replace
  yours, such as `options` and `results`.
- Any other keyword is an option (docs/options.md) and replaces its value in the run's `simulation.json` for this
  call.

# Returns
The path of the results folder, `<output_dir>/<year>` (docs/outputs.md). `output_dir` also gets `logs/<year>.log`,
with what the model printed, and `logs/<year>.json`, with the settings it used. If the run fails, it stops with the
error message from the log.

# Example
```julia
results = ACORN.run_year("runs/test_run", 1983; solver="highs", max_steps=7)
```
"""
function run_year(run_dir, year; climate="historical", series_dir=nothing, output_dir=nothing, new_process=true,
                  options...)
    setup = _run_setup(run_dir, climate, series_dir, output_dir, options)
    _check_run(setup, year)
    logs = mkpath(joinpath(setup.output_dir, "logs"))
    settings, log = joinpath(logs, "$(year).json"), joinpath(logs, "$(year).log")
    write(settings, JSON.json(setup.config, 2))
    println("$(year): running; the model's messages go to $(log)")
    start = time()
    finished = open(log, "w") do io
        if new_process   # the same Julia, with this repository's environment
            command = `$(Base.julia_cmd()) --startup-file=no --project=$(REPO) $(SCRIPT) $(settings) $(year)`
            success(pipeline(addenv(command, setup.env...); stdout=io, stderr=io))
        else
            _run_here(settings, year, setup.env, io)
        end
    end
    finished || error("the run of $(year) failed. From $(log):\n$(_failure(log))")
    results = joinpath(setup.output_dir, string(year))
    println("$(year): finished after $(round((time() - start) / 60; digits=1)) min; results in $(results)")
    return results
end

# run_script with its environment variables, and its messages in `io`. An error goes to `io` too.
function _run_here(settings, year, env, io)
    withenv(env...) do
        redirect_stdio(; stdout=io, stderr=io) do
            try
                return run_script(settings, year) == 0
            catch e
                e isa InterruptException && rethrow()
                println(io, "ERROR: ", sprint(showerror, e))
                return false
            end
        end
    end
end

"""
    run_years(run_dir, years=nothing; jobs=1, keywords...) -> Vector{String}

Simulate several years of a run, `jobs` at a time, and return the folders with their results.

Every year's options and input files are checked before the first one starts. If a year fails, the others still
run, and an error at the end names the years that failed.

# Arguments
- `run_dir`: the run's folder.
- `years`: one year or several, such as `1983:1990`. Without it, the years are `sim_years` in the run's
  `simulation.json`.
- `jobs`: the number of years to run at the same time.
- The other keywords are those of [`run_year`](@ref), without `new_process`: each year runs in a process of its own.

# Returns
The paths of the results folders, one per year.

# Example
```julia
folders = ACORN.run_years("runs/my_run", 1983:1990; jobs=4, solver="highs")
```
"""
function run_years(run_dir, years=nothing; jobs=1, climate="historical", series_dir=nothing, output_dir=nothing,
                   options...)
    setup = _run_setup(run_dir, climate, series_dir, output_dir, options)
    years = _checked_years(setup, years)
    results = asyncmap(years; ntasks=jobs) do year
        try
            return run_year(run_dir, year; climate, series_dir, output_dir, options...)
        catch e
            println("$(year): ", sprint(showerror, e))
            return nothing
        end
    end
    failed = years[results .=== nothing]
    isempty(failed) || error("$(length(failed)) of $(length(years)) years failed: $(join(failed, ", "))")
    return String[results...]
end

"""The years in simulation.json's `sim_years`: a number, a list, or an object with `start` and `end`."""
function sim_years(config)
    y = get(config, "sim_years", nothing)
    y === nothing && error("give the years to simulate, or set sim_years in the run's simulation.json")
    return y isa AbstractDict ? collect(Int, y["start"]:y["end"]) : y isa Integer ? [Int(y)] : collect(Int, y)
end
