# Running ACORN

This page covers installation, setting up a run, running it from the shell or from Julia, Windows, and the analysis
scripts. [Batch runs](../batch/README.md) covers many years on a cluster.

## Install

Install Julia 1.12. If you have a Gurobi license, save `gurobi.lic` in your home directory. Then:

```
git clone https://github.com/acorn-model/ACORN.jl.git
cd ACORN.jl
julia --project=. -e 'using Pkg; Pkg.instantiate()'
uv sync   # only for the Python tools: preprocessing and analysis scripts
```

`Manifest.toml` locks every Julia package:

| Package | Version |
|---|---|
| [PowerSystems.jl](https://github.com/Sienna-Platform/PowerSystems.jl) | 5.5.0 |
| [PowerSimulations.jl](https://github.com/Sienna-Platform/PowerSimulations.jl) | 0.33.5 |
| [HydroPowerSimulations.jl](https://github.com/Sienna-Platform/HydroPowerSimulations.jl) | 0.14.3 |
| [StorageSystemsSimulations.jl](https://github.com/Sienna-Platform/StorageSystemsSimulations.jl) | 0.15.1 |
| [Gurobi.jl](https://github.com/jump-dev/Gurobi.jl) (Gurobi 13.0.2) | 1.9.2 |
| [HiGHS.jl](https://github.com/jump-dev/HiGHS.jl) | 1.22.2 |

Gurobi needs a license; HiGHS needs none. The other tools:

- The preprocessing and analysis scripts need Python 3.12 or later with [uv](https://docs.astral.sh/uv/). `uv.lock`
  locks their packages.
- The load model is the separate package [NYLoadModel.jl](https://github.com/acorn-model/NYLoadModel.jl), installed on
  its own. Its README shows how it writes ACORN's load files.

The Julia tests are the scripts `tests/test_*.jl`, run one at a time (`julia --project=. tests/test_floors.jl`). The
Python tests run with `uv run --with pytest pytest tests`. GitHub runs all of them on every pull request and on
`main`.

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
```

## Set up a run

A run is a folder with two things: the tables in `config/`, and `simulation.json` with the weather years to
simulate and the [options](options.md). `runs/test_run` is an example.

To make your own, write a configuration file and let a script make the folder. `runs/example.toml` is a configuration
file with every option, its values and its default. Copy it:

```
cp runs/example.toml my_run.toml
```

Then set the run's name, the run to start from, the years, and the options you want to change. This file starts from
`test_run`, and changes the solver and the cost of unserved load:

```toml
name = "my_run"
from = "test_run"
years = 1983

[options]
solver = "highs"
load_shed_penalty = 10000
```

Write the run folder:

```
julia --project=. scripts/new_run.jl my_run.toml
```

This copies the tables of `test_run` to `runs/my_run/config/`, writes `runs/my_run/simulation.json`, and checks that
the options are valid and that no input file is missing.

- **Options:** an option you leave out keeps the value it has in `test_run`, or its default.
- **Changes:** to change an option later, edit `my_run.toml` and run the script again.
- **Tables:** edit the tables in `runs/my_run/config/` as you like. The script never overwrites them.
  [Inputs](inputs.md) describes each one.
- **A folder you already have:** leave out `from`, and give the folder's name. The script then sets the options over
  those of the folder's own `simulation.json`, which it keeps as `simulation_before.json`.

You can also edit `simulation.json` by hand, but running the script again replaces it. The hourly series are in `time_series/<climate>/`.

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

## Run several years at once

Each year runs in its own Julia process, one at a time by default. `--jobs 8` runs eight at a time. The solver in each
process may then use all of the computer's cores, so the processes compete for them. Set `threads` to give each solver a
fixed number:

```
julia --project=. scripts/run.jl runs/my_run 1983-1990 --jobs 8 threads=2
```

These speeds were recorded in September 2026, with Gurobi on a computer with 12 cores:

| Years at a time | Solver threads per year | Optimizations per minute, all years together | Compared with one year |
|---|---|---|---|
| 1 | 2 | 23.0 | 1.0 |
| 4 | solver's own choice | 78.0 | 3.4 |
| 4 | 2 | 82.0 | 3.6 |
| 8 | solver's own choice | 109.7 | 4.8 |
| 8 | 2 | 142.5 | 6.2 |
| 12 | 2 | 158.7 | 6.9 |

Two threads per solver are a good start, because Gurobi made little use of more in these runs. Every added year also
needs its own memory. On this computer, going from 8 to 12 years at a time was 11% faster and took 50% more memory.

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

`ACORN.run_script(<simulation.json>, <year>)` runs the model script in the current session, where its variables can
replace yours. It takes the folders from environment variables, which [its description](../src/ACORN.jl) lists.

## Windows

`scripts/run.jl` needs only Julia, so the same commands apply. On Windows the model also needs the package
`MbedTLS_jll`, which `Project.toml` lists and `instantiate` installs.

## Analysis scripts

[Analysis scripts](analysis.md) lists the scripts that read the results.
