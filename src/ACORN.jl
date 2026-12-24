"""
ACORN: an hourly production-cost model of New York's grid, built on Sienna (PowerSystems and PowerSimulations).

For now the package runs the model script `src/FULL_SIMULATION.jl` for a run folder (`run_year`, `run_years`) or only
as far as building its PowerSystems System (`build_system`), checks a run's options and input files (`check_run`,
`read_options`, `required_inputs`), holds the thermal formulation `ThermalFullLoadDispatch`, and attributes the
emissions of New York's consumption in a run's results under several accounting conventions (`regional_co2`,
`regional_co2_results`, `co2_accounting`). The queries in `src/queries/` compare the hydrogen that electrolysis of
curtailed wind and solar energy could make with the hydrogen New York's units burned (`hydrogen_balance`), compute New
York City's hourly N-1-1-0 transmission security margin by NYISO's method (`transmission_security_margin`), summarize
each zone's prices without the hours in which a penalty may set them (`penalty_hours`, `price_summary`), count the
hours each interface is at its limits while New York sheds load (`limits_in_shedding`), and set two runs' totals side
by side (`compare_results`).
docs/design/package.md sets the order in which the script's parts become the package's functions.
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

export run_year, run_years, check_run, run_script, build_system, regional_co2, regional_co2_results, co2_accounting,
       hydrogen_balance,
       transmission_security_margin, security_margin_summary, security_margin_days, penalty_hours, price_summary,
       limits_in_shedding, compare_results

const SCRIPT = joinpath(@__DIR__, "FULL_SIMULATION.jl")

include(joinpath("model", "full_load_dispatch.jl"))
include(joinpath("model", "thermal_derating.jl"))
include(joinpath("model", "thermal_ratings.jl"))
include(joinpath("model", "thermal_commitment.jl"))
include("limits.jl")
include("options.jl")
include("options_page.jl")
include("inputs.jl")
include("run.jl")
include("regional_co2.jl")
include("regional_co2_results.jl")
include(joinpath("queries", "hydrogen_balance.jl"))
include(joinpath("queries", "price_summary.jl"))
include(joinpath("queries", "limits_in_shedding.jl"))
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

"""
    run_script(config_path, year) -> Int

Run `src/FULL_SIMULATION.jl` for `year` with the run options in `config_path` (a simulation.json), as
`julia src/FULL_SIMULATION.jl config_path year` would, and return its exit code. `run_year` is simpler to use: it takes
a run folder and sets everything else. The script reads the environment variables RUN_DIR, PROJECT_DIR,
TIMESERIES_DIR, OUTPUT_DIR, RUN_NAME and CLIMATE_SCENARIO (config.env).

The script runs in `Main`, as `julia SCRIPT` runs it, and its names stay there. Run in another module, it would build
the same model with its parts in another order. PowerSimulations keeps the template's device models in a Dict keyed by
each type's printed name, which depends on whether `Main` has `using` for the type's package, and where a step has
several optimal solutions, the order can change the one the solver returns.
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

"""
    build_system(run_dir, year; path=nothing, climate="historical", series_dir=nothing, options...) -> System
    build_system(config_path, year; path=nothing) -> System

Build the PowerSystems System of `year` for the run in the folder `run_dir` and return it, without simulating. The
keywords other than `path` are those of `run_year`. With a `config_path` (a simulation.json) in place of a folder, the
folders come from the environment variables that `run_script` reads.

The model script runs as in `run_script`, but stops once the System is built. The options that set the System's
components and series are applied; those that set the formulation or the solver (such as `tie_hurdle` and
`branch_formulation`) take effect only in PowerSimulations' problem. The time series cover the year and, with
`overlap_days`, that many days of the years before and after it; the script has not yet made forecasts from them.
Nothing is written to OUTPUT_DIR. With `path` (a `.json` file), `PowerSystems.to_json` also saves the System there,
with its metadata and time series files beside it, as `save_system: true` does in a run's year folder
(docs/outputs.md); `PowerSystems.System(path)` loads it.

The script reads the same environment variables as for `run_script` and stops in the same way if an input file is
missing. Like `run_script`, it loads its packages by name, so the active environment must have them, as ACORN.jl's own
environment does, and it leaves the script's names in `Main`. Each call builds the System's components with the same
sequence of UUIDs, so two Systems built in one session share them.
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
