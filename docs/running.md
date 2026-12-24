# Running ACORN

This page covers the repository's layout, setting up and running a run, Windows, the analysis scripts and batch runs,
and known issues.

## Repository layout

```
src/                         the model: FULL_SIMULATION.jl and the files it includes
runs/
    <run_name>/
        simulation.json      the run's parameters and options
        config/
            gen/             generator and storage tables
            grid/            buses, branches, interfaces and interconnects
            load/            how each load component is spread over the buses
        output/              results, one folder per climate and year (not tracked by git)
time_series/
    fuelPriceWeekly_2023.csv
    <climate_scenario>/      hourly series, one file per series and year
preprocessing/               weather-dependent transmission ratings
docs/                        documentation and design notes
scripts/                     run.jl, which runs the model, and the analysis of results folders
batch/                       batch runs on SLURM clusters and AWS Batch
tests/                       Python and Julia tests
config.env, run_simulation*  the older run scripts (below)
```

## Set up a run

A run is a folder with two things: the tables in `config/`, and `simulation.json` with the weather years to
simulate and the [options](options.md). `runs/test_run` is an example.

To make your own, copy `config/` and `simulation.json` to a new folder, such as `runs/my_run`, and edit them.
[Inputs](inputs.md) describes every table. The hourly series are in `time_series/<climate>/`.

The repository holds the series of one weather year, 1983. Other years need their series first.

## Run the model

From the repository root:

```
julia --project=. scripts/run.jl runs/my_run
```

This runs each year in `sim_years` and writes its results to `runs/my_run/output/historical/<year>/`
([Outputs](outputs.md)).

You can name the years, and change any option without editing `simulation.json`:

```
julia --project=. scripts/run.jl runs/test_run 1983 solver=highs max_steps=7
```

This runs the first seven days of 1983 with the free solver HiGHS. In the example, each step is one day.

| Argument | What it does |
|---|---|
| `1983` or `1983-1990` | runs these years; you can give several |
| `option=value` | replaces an option in `simulation.json` for this call |
| `--jobs 4` | runs four years at a time |
| `--climate <name>` | reads the series in `time_series/<name>/` and writes to `output/<name>/<year>/` (default `historical`) |
| `--series <folder>` | reads the series in another folder |
| `--output <folder>` | writes the results to `<folder>/<year>/` |
| `--check` | checks the run and stops |

Running the same year again replaces its earlier results. To compare two settings, give each its own `--output`.

What the model prints goes to `runs/my_run/output/historical/logs/<year>.log`. `<year>.json` beside it holds the
settings it used.

The default solver, Gurobi, needs a license. HiGHS doesn't: use `solver=highs`.

## Check a run before it starts

```
julia --project=. scripts/run.jl runs/my_run 1983-1990 --check
```

This checks the options and looks for every input file the run would read. It says which option is wrong, or which
files each year lacks. The model makes the same check each time you run it.

A batch checks all of its jobs this way before any of them starts ([Batch runs](../batch/README.md)).

## Run from Julia

Start Julia in the repository root with `julia --project=.`, then:

```julia
import ACORN
results = ACORN.run_year("runs/test_run", 1983; solver="highs", max_steps=7)
```

`run_year` returns the folder with the results. Options are keywords, and so are `climate`, `series_dir` and
`output_dir`.

The model runs in a separate Julia process, so nothing is left behind in your session. Each call then compiles the
model again, which takes a minute or two. For many short runs, add `new_process=false`: the model runs in your session,
and only the first run compiles it. The model's variables then stay in `Main` and can replace yours, such as `options`
and `results`.

| Call | What it does |
|---|---|
| `ACORN.run_year(run_dir, year; ...)` | runs one year |
| `ACORN.run_years(run_dir, 1983:1990; jobs=4, ...)` | runs several years, four at a time |
| `ACORN.check_run(run_dir, year; ...)` | checks the options and input files |
| `ACORN.build_system(run_dir, year; ...)` | returns the PowerSystems `System` without simulating it |

`build_system` runs in your session. Its variables stay in `Main` and can replace yours. With `path="<file>.json"` it
also saves the System, which `PowerSystems.System("<file>.json")` loads. Keep the files it writes beside that one: the
System needs them.

## The older run scripts

`run_simulation.sh` and `run_simulation_parallel.sh`, and their `.ps1` versions for Windows, are older ways to run the
model. They read the run's name and climate from `config.env`. The shell versions need `jq`, and the parallel one also
needs GNU parallel. `scripts/run.jl` does the same work without these tools.

`ACORN.run_script(<simulation.json>, <year>)` runs the model script in the current session. It takes the folders from
the environment variables that `config.env` sets.

## Windows

`scripts/run.jl` needs only Julia, so the same commands apply. On Windows the model also needs the package
`MbedTLS_jll`, which `Project.toml` lists and `instantiate` installs.

## Analysis scripts and batch runs

`scripts/plot_zone_flows.py` draws a week of zone-to-zone flows. For comparing results folders,
`scripts/compare_runs.py` gives yearly totals side by side, `scripts/shed_compare.py` lists shedding events by zone
and the interfaces at a limit during shedding, and `scripts/pockets.py` finds the groups of zones that binding limits
(interfaces and branch ratings) cut off from each other. `scripts/compare_results.jl` compares two runs, or the runs
that two batches share, with the change in each total and the hours each interface is at its limits (`docs/outputs.md`);
it counts a flow as at its limit within 1 MW, and `shed_compare.py` within 0.1%. `scripts/co2_attribution.jl` splits
the emissions embodied in New York's consumption, at average intensities, between New York's own units and its imports,
gives New York's emissions under several accounting conventions, and writes `co2_summary.csv`, `co2_hourly.csv` and
`co2_accounting.csv` beside a year's `zonal.nc` (`docs/outputs.md`). `scripts/hydrogen_balance.jl` compares the
hydrogen that electrolysis of New York's curtailed wind and solar energy could make with the hydrogen New York's units
burned, by zone and month, and writes `hydrogen_balance.csv` beside a year's `zonal.nc` (`docs/outputs.md`).
`scripts/transmission_security_margin.jl` computes New York City's hourly N-1-1-0 transmission security margin by
NYISO's method, and writes its negative hours by season to `security_margin.csv` beside a year's `zonal.nc`
(`docs/outputs.md`). `scripts/price_summary.jl` summarizes each zone's prices, by month and for the year, without the
hours in which a penalty may set them, and writes `price_summary.csv` beside a year's `zonal.nc` (`docs/outputs.md`).
Each script's docstring or header gives its usage.

`batch/` runs sets of jobs on SLURM clusters and AWS Batch (see `batch/README.md`).

## Known issues

- The `-GurobiThreads` option of `run_simulation_parallel.ps1` sets the environment variable `GUROBI_THREADS`, which
  `src/FULL_SIMULATION.jl` does not read, so it does not change Gurobi's threads.
