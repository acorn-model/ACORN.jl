"""
ACORN simulates the hourly operation of New York's power grid for one weather year and reads the results.

[`run_year`](@ref) simulates a year of a run folder and returns the folder with its results. The other functions
check a run before it starts or read a results folder after it ends.

| Task | Functions |
|:---|:---|
| Run a year | [`run_year`](@ref), [`run_years`](@ref), [`build_system`](@ref) |
| Check a run | [`check_run`](@ref), [`read_options`](@ref), [`required_inputs`](@ref), [`missing_inputs`](@ref) |
| Emissions | [`regional_co2_results`](@ref), [`co2_accounting`](@ref), [`regional_co2`](@ref), [`hydrogen_balance`](@ref) |
| Reliability | [`transmission_security_margin`](@ref), [`security_margin_summary`](@ref), [`security_margin_days`](@ref), [`limits_in_shedding`](@ref), [`shedding_events`](@ref), [`zone_pockets`](@ref), [`zone_pocket_summary`](@ref) |
| Prices | [`price_summary`](@ref), [`penalty_hours`](@ref), [`nodal_prices`](@ref) |
| Totals and comparing runs | [`run_totals`](@ref), [`compare_results`](@ref) |
| PowerSimulations' tables | [`read_table`](@ref), [`table_keys`](@ref) |

`read_options`, `required_inputs`, `missing_inputs`, `read_table` and `table_keys` are not exported: call them as
`ACORN.read_options`.
"""
module ACORN

import CSV
import Distributions
using DataFrames: DataFrame, groupby, nrow
import Dates
import InfrastructureSystems as IS
import JSON
import JuMP
import NCDatasets
import PowerSimulations as PSI
import PowerSystems as PSY
import TimeSeries
import TOML

export run_year, run_years, check_run, new_run, run_script, build_system, regional_co2, regional_co2_results,
       co2_accounting, hydrogen_balance,
       transmission_security_margin, security_margin_summary, security_margin_days, penalty_hours, price_summary,
       nodal_prices, limits_in_shedding, shedding_events, zone_pockets, zone_pocket_summary, run_totals,
       compare_results

const SCRIPT = joinpath(@__DIR__, "FULL_SIMULATION.jl")

include(joinpath("model", "full_load_dispatch.jl"))
include(joinpath("model", "thermal_derating.jl"))
include(joinpath("model", "thermal_ratings.jl"))
include(joinpath("model", "thermal_commitment.jl"))
include("limits.jl")
include("results_tables.jl")
include("bus_prices.jl")
include("options.jl")
include("options_page.jl")
include("inputs.jl")
include("run.jl")
include("new_run.jl")
include("regional_co2.jl")
include("regional_co2_results.jl")
include(joinpath("queries", "hydrogen_balance.jl"))
include(joinpath("queries", "price_summary.jl"))
include(joinpath("queries", "limits_in_shedding.jl"))
include(joinpath("queries", "shedding_events.jl"))
include(joinpath("queries", "nodal_prices.jl"))
include(joinpath("queries", "zone_pockets.jl"))
include(joinpath("model", "heat_rate_basis.jl"))   # after hydrogen_balance.jl, whose heating values it takes
include(joinpath("queries", "transmission_security_margin.jl"))

# Thrown in place of the script's top-level exit(code), so that the script's exit ends run_script, not the Julia process
struct ScriptExit <: Exception
    code::Int
end
_end_run(ex) = Meta.isexpr(ex, :call) && ex.args[1] === :exit ?
    :(throw($ScriptExit($(length(ex.args) > 1 ? ex.args[2] : 0)))) : ex

# Set by build_system: the script then stops once its System is built, by throwing SystemBuilt with it. An exit there
# would end build_system too, but would not return the System.
const BUILD_ONLY = Ref(false)
struct SystemBuilt <: Exception
    sys::PSY.System
end

# The script runs in Main, as `julia SCRIPT` runs it. Run in another module, it would build the same model with its
# parts in another order. PowerSimulations orders the model's parts by each type's printed name, which depends on
# whether Main has `using` for its package. Where a step has several optimal solutions, that order can change the one
# the solver returns.
"""
    run_script(config_path, year) -> Int

Run the model script for one weather year, with its folders taken from environment variables.

[`run_year`](@ref) is simpler to use: it takes a run folder and sets everything else. `run_script` does in your
session what `julia src/FULL_SIMULATION.jl config_path year` does from the shell. By default `run_year` starts a new
`julia` on the script; it calls `run_script` only with `new_process=false`.

The script prints its progress and stops with an error if an option is invalid or an input file is missing.

# Arguments
- `config_path`: the path of the run's options file, a `simulation.json` (docs/options.md).
- `year`: the weather year to simulate. The options' `sim_years` is not used here.

The script reads six environment variables:

| Variable | Holds |
|:---|:---|
| `PROJECT_DIR` | the repository root, which the fuel price file's path is relative to |
| `RUN_DIR` | the run's folder, with its tables in `config/` |
| `TIMESERIES_DIR` | the folder of the hourly series, `<name>_<year>.csv` |
| `OUTPUT_DIR` | the folder that gets one results folder per year |
| `RUN_NAME`, `CLIMATE_SCENARIO` | labels written to the results |

# Returns
The script's exit code: 0 when the run finishes. The results are in `<OUTPUT_DIR>/<year>` (docs/outputs.md).

The script's own variables, among them `config`, `options`, `sys` and `results`, stay in `Main` and replace any of
yours with those names. It loads its packages by name, so the active environment must have them, as the
repository's environment does.

# Example
```julia
repo = pkgdir(ACORN)
variables = ("PROJECT_DIR" => repo, "RUN_DIR" => joinpath(repo, "runs", "test_run"),
             "TIMESERIES_DIR" => joinpath(repo, "time_series", "historical"), "OUTPUT_DIR" => mktempdir(),
             "RUN_NAME" => "test_run", "CLIMATE_SCENARIO" => "historical")
withenv(() -> ACORN.run_script("my_options.json", 1983), variables...)   # 0
```
"""
function run_script(config_path::AbstractString, year::Integer)
    saved = copy(ARGS)
    empty!(ARGS)
    append!(ARGS, [String(config_path), string(year)])
    try
        Base.include(_end_run, Main, SCRIPT)
    catch e
        err = e isa LoadError ? e.error : e
        err isa ScriptExit && return err.code
        rethrow()
    finally
        empty!(ARGS)
        append!(ARGS, saved)
    end
    return 0
end

# Each call builds the System's components with the same sequence of UUIDs (the script seeds them), so two Systems
# built in one session share them.
"""
    build_system(run_dir, year; path=nothing, climate="historical", series_dir=nothing, options...) -> System
    build_system(config_path, year; path=nothing) -> System

Build the network, units and hourly series of one weather year, without simulating it.

Use it to inspect what a run would simulate, or to pass the system to another Sienna tool. The model script runs in
your session and stops once the system is built. No results folder is written.

# Arguments
- `run_dir`: the run's folder, which holds `simulation.json` and `config/`.
- `year`: the weather year.
- `path`: a `.json` file to save the system to, with its metadata and time series files beside it, as the option
  `save_system` does in a run's results folder. `PowerSystems.System(path)` loads it.
- `climate`, `series_dir` and any option as a keyword: as for [`run_year`](@ref).

With `config_path`, the path of a `simulation.json`, in place of a folder, the folders come from the environment
variables that [`run_script`](@ref) reads, and only `path` is accepted.

# Returns
The `PowerSystems.System`. Its series cover the whole year and, with the option `overlap_days`, that many days of
the years before and after it. The system has the hourly series only, without the forecasts a simulation makes from
them.

The options that change the network, the units or the series are applied. The options that only change the
optimization, such as `tie_hurdle` and the solver, are not part of the system.

The script's own variables stay in `Main` and replace any of yours with the same names, such as `options`. The
function stops with an error if an option is invalid or an input file is missing.

# Example
```julia
import PowerSystems
sys = ACORN.build_system("runs/test_run", 1983)
length(PowerSystems.get_components(PowerSystems.RenewableDispatch, sys))
```
"""
function build_system(config_path::AbstractString, year::Integer; path=nothing, keywords...)
    isdir(config_path) && return _build_from_folder(config_path, year; path, keywords...)
    isempty(keywords) || error("build_system takes $(join(keys(keywords), ", ")) with a run folder, not with a " *
                               "settings file")
    args = [String(config_path), string(year)]
    saved = copy(ARGS)
    try
        empty!(ARGS)
        append!(ARGS, args)
        BUILD_ONLY[] = true
        Base.include(_end_run, Main, SCRIPT)
    catch e
        err = e
        while err isa LoadError
            err = err.error
        end
        if err isa SystemBuilt
            path === nothing || PSY.to_json(err.sys, path; force=true)
            return err.sys
        end
        err isa ScriptExit && error("the script stopped (exit code $(err.code)) before it built the System")
        rethrow()
    finally
        BUILD_ONLY[] = false
        empty!(ARGS)
        append!(ARGS, saved)
    end
    error("the script ended without stopping at the built System")
end

function _build_from_folder(run_dir, year; path, climate="historical", series_dir=nothing, options...)
    setup = _run_setup(run_dir, climate, series_dir, nothing, options)
    _check_run(setup, year)
    path = path === nothing ? nothing : abspath(path)
    return mktempdir() do folder
        settings = joinpath(folder, "simulation.json")
        write(settings, JSON.json(setup.config, 2))
        withenv(() -> build_system(settings, year; path), setup.env...)
    end
end

end
