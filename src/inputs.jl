# The input files of a run. required_inputs lists every file that a run with given options (read_options) reads, so
# that a run can stop before it builds anything if one is missing, and so that `--check` (src/FULL_SIMULATION.jl) and
# scripts/check_inputs.jl can list the missing files of a run or a batch without running it.

# The series every run reads. With overlap_days, a neighboring year is present when all of them are in the series
# folder, absent when none is (src/year_overlap.jl).
const CORE_SERIES = ("hydro", "wind", "solar", "load_baseline", "load_resstock", "load_comstock", "load_ev")

# The tables in RUN_DIR that every run reads
const RUN_TABLES = vcat(
    [joinpath("config", "grid", f) for f in ("bus_config.csv", "branch_config.csv", "hvdc_config.csv",
                                             "interfaceflow_limits.csv", "interfaceflow_mapping.csv",
                                             "external_interconnects.csv")],
    [joinpath("config", "gen", "$(g)_config.csv") for g in ("thermal", "nuclear", "hydro", "storage", "wind",
                                                           "solar_upv", "solar_dpv", "hydrogen", "pumped")],
    [joinpath("config", "load", "load_$(c)_config.csv") for c in ("baseline", "resstock", "comstock", "ev")],
)

"""
    core_series_status(dir, year)

Whether the series folder `dir` holds the core series (`CORE_SERIES`) of `year`. Returns `(status, lacking)`: `status`
is `:present` if the folder has all of them, `:absent` if it has none and `:partial` otherwise; `lacking` names those
it lacks.
"""
function core_series_status(dir, year)
    lacking = [n for n in CORE_SERIES if !isfile(joinpath(dir, "$(n)_$(year).csv"))]
    status = isempty(lacking) ? :present : length(lacking) == length(CORE_SERIES) ? :absent : :partial
    return status, lacking
end

"""
A file that a run reads: its `path`, the `reason` it is read (the option and value that make the run read it, or
"every run") and whether it is `required` (false for a file that the run reads only if it exists).
"""
const InputFile = NamedTuple{(:path, :reason, :required), Tuple{String, String, Bool}}

# With overlap_days above 0, plan_overlap (src/year_overlap.jl) decides which neighboring years a run reads: a year
# whose core series (CORE_SERIES) are all in the folder is read, and a year with only some of them stops the run, so
# all of that year's series are listed as required. line_ratings, which a run reads only if the year's file exists,
# is required for the neighboring years when the year's file exists.
"""
    required_inputs(options, year; run_dir, series_dir, project_dir) -> Vector{InputFile}

List every file that a run of `year` with `options` reads.

Use it with [`missing_inputs`](@ref) to check a run's inputs before starting it. The list depends on the options:
modeled neighbors, hourly tie limits and thermal derating, for example, each add files.

# Arguments
- `options`: the run's options, from [`read_options`](@ref).
- `year`: the weather year.
- `run_dir`: the run's folder, which holds its tables in `config/` (the script's `RUN_DIR`).
- `series_dir`: the folder of the hourly series, `<name>_<year>.csv` (`TIMESERIES_DIR`).
- `project_dir`: the folder that the fuel price file's path is relative to (`PROJECT_DIR`).

# Returns
A vector with one entry per file, each a named tuple with:
- `path`: the file's path;
- `reason`: why the run reads it: `"every run"`, or the option and value that call for it;
- `required`: `false` for a file that the run reads only if it exists.

With the option `overlap_days` above 0, the list also has the series of `year - 1` and `year + 1` when
`series_dir` holds them.

# Example
```julia
import JSON
repo = pkgdir(ACORN)
run_dir = joinpath(repo, "runs", "test_run")
options = ACORN.read_options(JSON.parsefile(joinpath(run_dir, "simulation.json")))
files = ACORN.required_inputs(options, 1983; run_dir, series_dir=joinpath(repo, "time_series", "historical"),
                              project_dir=repo)
length(files)
```
"""
function required_inputs(options, year; run_dir, series_dir, project_dir)
    files = InputFile[(path=joinpath(run_dir, f), reason="every run", required=true) for f in RUN_TABLES]
    series_read = [(n, "every run", true) for n in CORE_SERIES]
    for o in OPTIONS
        value = options[o.name]
        inputs = o.inputs(value, options, run_dir)
        isempty(inputs) && continue
        reason = o.name == "fuel_price_file" ? o.name : "$(o.name) $(repr(value))"
        for input in inputs
            if input.where == :series
                push!(series_read, (input.file, reason, input.required))
            else
                root = input.where == :run ? run_dir : project_dir
                push!(files, (path=joinpath(root, input.file), reason=reason, required=input.required))
            end
        end
    end
    days = options["overlap_days"]
    neighbors = Tuple{Int, String}[]
    if days > 0
        for y in (year - 1, year + 1)
            status, _ = core_series_status(series_dir, y)
            status == :present && push!(neighbors, (y, " (overlap_days $(days), $(y))"))
            status == :partial &&
                push!(neighbors, (y, " (overlap_days $(days): the series folder has some of $(y)'s core series, " *
                                     "so the run needs all of $(y)'s series)"))
        end
    end
    for (name, reason, required) in series_read
        path = joinpath(series_dir, "$(name)_$(year).csv")
        push!(files, (path=path, reason=reason, required=required))
        (required || isfile(path)) || continue
        for (y, note) in neighbors
            push!(files, (path=joinpath(series_dir, "$(name)_$(y).csv"), reason=reason * note, required=true))
        end
    end
    return unique(f -> f.path, files)
end

"""
    missing_inputs(files) -> Vector{InputFile}

Pick out the files a run needs that do not exist.

# Arguments
- `files`: the list from [`required_inputs`](@ref).

# Returns
The entries of `files` that are `required` and whose `path` is not a file. An empty vector means the run has all its
inputs.

# Example
```julia
files = ACORN.required_inputs(options, 1983; run_dir, series_dir, project_dir)   # as in its own example
isempty(ACORN.missing_inputs(files)) || error("some input files are missing")
```
"""
missing_inputs(files) = filter(f -> f.required && !isfile(f.path), files)

"""
    print_missing_inputs(io, files; show_path=identity)

Print `files` (from `missing_inputs`) grouped by the reason each is read, one path per line, as `show_path` gives it.
"""
function print_missing_inputs(io, files; show_path=identity)
    for reason in unique(f.reason for f in files)
        println(io, "  ", reason, ":")
        for f in files
            f.reason == reason && println(io, "    ", show_path(f.path))
        end
    end
end
