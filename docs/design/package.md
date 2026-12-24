# ACORN.jl as a package that extends Sienna (design)

Status: partly implemented. The repository is a Julia package, `ACORN`, that for now runs the model script
(`run_script`, `build_system`), checks a run's options and inputs, and holds the thermal formulations and the queries
on results. The rest of this plan is proposed: functions that bring climate and weather data into a Sienna system and
set up the optimization in Sienna, with a default setup for New York.

New York is the only region for now; making the package independent of region comes later. This note maps the current
code onto that package, records what the pinned Sienna versions already provide, and sets the order of work.

ACORN is the power-system model. It takes the plant mix, operating data and climate inputs. RenewableCF is its climate
side, and GenXTools, outside it, writes its tables from GenX's cases (see the dependencies below).

## What the code does now

`src/FULL_SIMULATION.jl` is a script of about 1,500 lines that runs at top level. It reads `simulation.json` and six
environment variables (`RUN_DIR`, `PROJECT_DIR`, `TIMESERIES_DIR`, `OUTPUT_DIR`, `RUN_NAME`, `CLIMATE_SCENARIO`). It
builds a PowerSystems `System` from the CSV files in the run's `config/`, attaches one weather year's series, and runs a
PowerSimulations simulation of daily problems.

The script includes eight files of helpers:

| File | Holds |
|---|---|
| `parsing_utils.jl` | the component builders |
| `year_overlap.jl` | the series of the neighboring years, for `overlap_days` |
| `network_options.jl` | hourly ratings and tie limits, shedding units, interface models, and two workarounds for PowerSimulations 0.33.5 |
| `post_process.jl` | the CSV output files |
| `neighbors.jl` | the modeled neighbors |
| `hydro_periods.jl` | hydro energy per period |
| `flexible_demand.jl` | flexible demand |
| `zonal_results.jl` | `zonal.nc` and `unit_summary.csv` |

The package itself (`src/ACORN.jl`) holds the options and the input check (`options.jl`, `inputs.jl`, `limits.jl`), the
thermal formulations in `src/model/`, and the queries on results in `src/queries/` and `regional_co2*.jl`.

Most of the script is general. New York enters through the files in `runs/test_run/config/`, the fuel-price columns
(`NG_A2E` to `coal_NY`, assigned by `_fuel_price_column` in `parsing_utils.jl`), and the maps from NYgrid's names to
prime movers and fuels. The network, the interfaces and the fixed-price ties are specific to New York in the data only.

The Python in `preprocessing/` computes weather-dependent ratings from TGW (`ratings.py`, `make_ratings.py`,
`weather/tgw.py`), `batch/` runs years on clusters and AWS, and `scripts/` analyzes outputs.

Mapping the code turned up five problems. Two are fixed: `Statistics` is now listed in `Project.toml`, and the links of
`hvdc_config.csv` are built with modeled neighbors. Three remain:

- `add_reserves` runs after distributed PV and small hydro are netted from load, so the "gross load" in its comment
  is net load.
- The hydrogen units' comment gives a ramp of 38.4% of capacity per hour, but the code uses 10%.
- `test_run`'s `thermal_config.csv` has a header and no rows, so `test_run` never uses fuel prices or fossil emissions.

## What Sienna provides

The versions in `Manifest.toml` are PowerSystems 5.5.0, PowerSimulations 0.33.5, HydroPowerSimulations 0.14.3,
StorageSystemsSimulations 0.15.1, InfrastructureSystems 3.3.2 and PowerNetworkMatrices 0.19.0. Everything below was
read in their source unless marked otherwise.

The parts of Sienna that ACORN uses now or should adopt:
- Building the System: PowerSystems' table parser (`PowerSystemTableData`) exists in 5.5, but its docstring says it
  "is planned for deprecation" and that "users are recommended to write their own custom Julia code to import data".
  It also reads a single generator table, builds no interfaces or Sources, and takes a scalar fuel price. ACORN keeps
  its own builders, the approach PowerSystems' how-to on building a System from CSV files describes.
- Time series: `SingleTimeSeries` with `transform_single_time_series!` is already the approach. To adopt:
  `add_time_series!` given several components stores one shared copy (for the fuel-price series that the units of a
  zone and fuel share), and `with_units_base` replaces the global switches of the units base (in the script itself, in
  `add_reserves`, `attach_tie_limits!` and `add_shed_units!`, and in `post_process.jl`).
- Interfaces: `TransmissionInterface` with `ConstantMaxInterfaceFlow`, or `VariableMaxInterfaceFlow` for hourly
  limits. Both 0.33.5 bugs the repository works around are in the source (`services_constructor.jl` and
  `add_constraint_dual.jl`), and the first is unchanged in 0.38.5 (read on GitHub), so the workarounds stay, in one
  file that checks the PowerSimulations version before applying them.
- Line ratings: an hourly `dynamic_line_ratings` series with `StaticBranch`, as now.
- Neighbors: `Source` with `ImportExportSourceModel`. Its `ImportExportCost` also takes hourly offer curves, so hourly
  neighbor prices need no new formulation.
- Reserves: `VariableReserve` with a `requirement` series, and `RangeReserve`.
- Hydro and storage: `HydroDispatchRunOfRiver`, as now. HydroPowerSimulations also has `HydroDispatchRunOfRiverBudget`,
  which limits energy with a budget series, and models of pumped storage; either could carry climate-driven hydrology
  later.
- Simulation: `ProblemTemplate`, `NetworkModel` (PTDF, copper plate or area balance) and `SimulationSequence`.
  `SimulationPartitions` could replace the `start_step` and `max_steps` window and split a year across jobs.
- Outputs: `export_realized_results` writes every realized table. Its file names lack the `_UC` suffix that
  `scripts/` and `batch/pack_results.py` read, so adopting it renames the files.

Sienna does not do the following, so ACORN does:
- Anything with weather or climate: capacity factors (through RenewableCF, which also reads TGW), load from
  temperature (through NYLoadModel), ratings from weather (where they are computed is an open decision), and thermal
  units' forced outages and capacity from temperature (`thermal_derating`, in src/model/).
- Load at a bus as a sum of components, each scaled, net of distributed PV and small hydro by each bus's hourly share
  of its zone's load.
- Thermal derating under dispatch. PowerSimulations limits a thermal unit's output by a `max_active_power` series only
  under fixed output and the unit commitment formulations. Its dispatch formulations (`ThermalStandardDispatch`,
  `ThermalCompactDispatch` and the generic dispatch constructors, which `basic_dispatch` uses) add no such limit, so a
  derating series would be ignored without an error.
- For `thermal_derating`, which requires it, `full_load_dispatch` adds the limit and a floor that follows it. As in the
  commitment formulations, the limit applies to a unit's output plus its upward reserves, and the floor to its output
  minus its downward reserves.
- New York's rules: the map from zone and fuel to price column, the interconnect prices, CO2 factors, and the output
  files by zone, interface and tie.

Not adopted: PowerSystemCaseBuilder, which builds a System once, serializes it and reuses it, a pattern ACORN can copy
without the dependency; and PowerAnalytics, which is not in the Manifest and whose built-in metrics in version 1.6.0
(read on GitHub: power, production cost, storage, curtailment and capacity factor) include no branch or interface
flows.

## Package layout

This layout is proposed. Today `Project.toml` lists Gurobi and HiGHS as regular dependencies, and neither RenewableCF
nor NYLoadModel.

```
ACORN.jl/
  Project.toml          Sienna packages pinned exactly, with HiGHS and RenewableCF; NYLoadModel and Gurobi as weak
                        dependencies
  src/ACORN.jl
    config.jl           RunConfig: every simulation.json key, typed, with the defaults at the reference commit
    calendar.jl         the 2019 calendar rule, used by every reader and writer
    tables.jl           reading and checking the run's CSV files
    build/              network, interfaces, neighbors and fleet: build_system(tables, config)
    climate/            series attached to a System: capacity factors, hydro, bus loads, ratings, tie limits, derating
    model/              reserves, shedding, template and simulation: run_year(config, paths, year)
    patches/            the PowerSimulations 0.33.5 workarounds
    outputs/            the output files
    ny/                 New York's maps and the default run
  ext/                  ACORNGurobiExt, ACORNNYLoadModelExt
  data/ny/              runs/test_run's configuration
  scripts/run_year.jl   the command line that batch/ calls
```

The public functions, to be settled PR by PR, would be:
- `read_config(path)` returns a `RunConfig`, and `read_tables(run_dir)` the run's tables;
- `build_system(tables, config)` returns the System without series (today's `ACORN.build_system(config_path, year)`
  runs the script until the System is built, with its series);
- `attach_capacity_factors!(sys, cf)`, `attach_hydro!(sys, flows)`, `attach_load!(sys, components, configs; scaling)`,
  `attach_ratings!(sys, interfaces, lines)` and `attach_tie_limits!(sys, caps)` each take a table with an hourly time
  column and one column per zone, unit or site; `attach_derating!(sys, units, available, hours)` is written;
- `build_template(sys, config)` and `build_simulation(sys, template, config; dir)`;
- `run_year(config, paths, year)` does all of the above and writes the outputs;
- `ny_default()` gives the paths of the New York run shipped with the package.

`simulation.json` keeps its keys, so existing runs and ny-energy-transition's `workflow/build_run.sh` keep working. The
paths now read from environment variables become arguments, and `scripts/run_year.jl` reads the environment variables
for `batch/`. The CSV files keep their names and columns, written down as a versioned schema.

## Load, capacity factors and weather

ACORN and the packages that make its series use one table format: an hourly time column and one column per zone (load)
or unit (capacity factors), as in the series files now. ACORN reads such tables from files or takes them in memory.
- NYLoadModel is a weak dependency (not yet confirmed). It brings Lux, Zygote, Optimisers, Parquet2 and XLSX, which a
  run from existing series should not have to load. Its extension builds the load components from temperature in
  memory. Until the extension works, ACORN reads the load files that
  [NYLoadModel.jl](https://github.com/acorn-model/NYLoadModel.jl) writes.
- RenewableCF is a regular dependency, as the climate side of every run. ACORN calls it to make capacity factors for
  the run's wind and solar units from a gridded climate product (TGW in these experiments), which RenewableCF reads
  itself, with NCDatasets; ACORN has no TGW reader and no NCDatasets extension.
- GenXTools translates GenX's inputs and outputs into the run's tables (the plant mix and its operating data). It is
  not a dependency of ACORN, which reads the tables it writes.
- HiGHS is a regular dependency too, as the default solver and the one the reference outputs use; Gurobi, which needs a
  license, is a weak dependency.
- The line and interface ratings from weather are Python in `preprocessing/` now (`ratings.py`, `make_ratings.py`,
  `weather/tgw.py`), checked by `tests/test_ratings.py`. Forced outages by temperature and the loss of capacity in hot
  air (`thermal_derating`) are in ACORN and share one `max_active_power` series.
- Capacity lost to warm cooling water is not modeled. One way to add it is to estimate the water's temperature from the
  air's with the regression of Mohseni et al. (1998, Water Resources Research 34(10), 2685-2692). It was fitted to
  weekly stream temperatures, so intakes on lakes and the coast would need a check of their own. It would also need each
  plant's type of cooling, which EIA-860 lists.
- Where the line and interface ratings will be computed is an open decision: in ACORN itself, in RenewableCF, or in a
  sibling climate package for interfaces.

## New York's default setup

`runs/test_run` (128 KB) ships in `data/ny/`. The 1983 series in `time_series/` (27 MB) become a Julia artifact,
downloaded when first used, for the tests and examples. All weather years and TGW experiments, about 27 MB per year,
belong in a separate data deposit with a function that downloads them.

[Inputs](../inputs.md) says the series come from britols/sienna_ny, and the large hydro series from collaborators'
process-based model, but not how the others were made or under what license. Both need checking before the series are
redistributed.

## Order of work

Each step is a draft PR stacked on the one before, and through step 8 each must reproduce the reference outputs.
Steps 1 and 2 are done, and so is the thermal derating of step 10.
1. Reference outputs from the script at the reference commit (next section).
2. Package skeleton: the `ACORN` module runs the current script unchanged, in `Main` (see Risks),
   `scripts/run_year.jl` runs it, and `Statistics` is added to `Project.toml`.
3. `RunConfig`, paths as arguments, and `with_units_base` in place of the global switches.
4. The builders split out, adding components in the same order, since the order of variables can change which of
   several optimal solutions the solver returns.
5. The functions that attach series, and the calendar module.
6. Template, simulation and the Gurobi extension; the workarounds in `patches/`, with tests.
7. Outputs, with the same file names.
8. New York's defaults in `data/ny/` and the 1983 artifact.
9. Ratings from weather, in ACORN, in RenewableCF or in a sibling package (an open decision), checked against the
   Python code, which is then removed.
10. Thermal derating, with a constraint for the dispatch formulations (off by default): forced outages by temperature
    are written, and so is capacity by temperature (both in `thermal_derating`).
11. The NYLoadModel extension and the RenewableCF calls. (The load model's submodule is already removed: it is the
    separate package NYLoadModel.jl. Releases up to v0.6.0 include it as the submodule `ny-load-model/`; to use one,
    run `git checkout v0.6.0 && git submodule update --init`.)
12. `batch/` calls `run_year`.

Changes in behavior come after, each in its own PR with new reference outputs and a note on what changed: Source
limits in per unit (they are given times 100 now), one `base_power`, shedding as interruptible load, and the upgrade
from PowerSimulations 0.33.5.

ACORN has no CO2 cap: a capacity-expansion model's emission limit is a planning constraint, not an operating one. Two
generic options are planned, also as changes in behavior: a carbon price ($/t CO2, per region) added to the fuel costs,
and a list of units to retire in a run variant, for experiments that retire some gas plants.

## Moving the Python to Julia

The model is all in Julia. The Python around it is to move to Julia in version 1.7.0, so that ACORN no longer needs
Python. Each script's tests move with it. The order is:

1. The results scripts in `scripts/`. Parts of `compare_runs.py` and `shed_compare.py` are already in
   `compare_results` and `limits_in_shedding`, which gain whatever else is worth keeping. The other scripts are ported.
2. The line and interface ratings in `preprocessing/`. The Julia version has to reproduce the Python version's ratings
   before that one is removed.
3. The batch runner in `batch/`, and `tests/reference/reference.py`, which checks the reference outputs. The runner goes
   late because long batches in progress use it, and a batch should come from one version of the code.
4. The scripts in `docs/figures/` that draw the documentation's figures.

## Reference outputs

The first PR runs `FULL_SIMULATION.jl` unchanged at the reference commit, with HiGHS on one thread, and stores hashes
of its outputs with the Manifest's hash. The reference commit is `main` at eb744d1 with commit 8221760, which
seeds the UUIDs that InfrastructureSystems draws and hashes each service by its UUID, so that every run builds the
same model with its variables and constraints in the same order. The references cover five runs:
- `test_run` with the default options;
- `test_run` with the options the experiments use (hourly ratings, hourly tie limits, hard interfaces, an interface
  penalty of 5000, zonal shedding, price duals, `dispatch_no_min`, no source reservation and full results), from
  small synthetic rating and tie files;
- the same with `hydrogen_fuel: "rng"`, whose objectives must equal those of the run before;
- `test_run` with three fossil units and `basic_uc`, since `test_run` has none;
- `test_run` with `full_load_dispatch`, the same three fossil units, and test floors on its nuclear units.

Each run covers two windows of 1983: three daily steps from 15 January and three from 15 July. The comparison is
exact: every output file must be identical to the reference, byte for byte, except the three that record times
(`optimizer_stats.csv`, `simulation.log` and `timing.json`). For a run whose files differ, the check also reports the
largest relative difference in the steps' objectives and the five largest changes in `unit_summary.csv`.
`tests/reference/reference.py` runs the cases, checks them and saves new references.

A full 1983 run on a cluster is a second reference (annual totals), rerun before each change in behavior and each
release.

## Risks

- The workarounds override PowerSimulations internals, so an upgrade can break them. The Sienna versions stay pinned
  exactly, and an upgrade is its own PR.
- Units: the interface penalty multiplies a slack in per unit, Source limits are given times 100, and `base_power` is
  a global in some builders and hard-coded as 100 in others.
- The 2019 calendar rule and the UTC convention are spread over Julia and Python; `calendar.jl` gathers them.
- The order of the model's parts depends on the module the script runs in. PowerSimulations keeps the template's
  device models in a Dict keyed by `Symbol(T)`, the type's printed name, which is `ThermalStandard` when `Main` has
  `using PowerSystems` and `PowerSystems.ThermalStandard` when it does not, and the Dict's order follows the keys'
  hashes.
- Where a step has several optimal solutions, or stops within a MIP gap, the order can change the solution the
  solver returns: the script run in a module other than `Main` gave a different dispatch in `test_run`. So the
  package's entry points bring the same packages into `Main` with `using` as the script does, or the step that changes
  this makes new reference outputs.
- Overhead: in [the batch README](../../batch/README.md)'s test on a laptop without the batch image, a one-day job
  took 6.6 minutes, 1.2 of them in the simulation step. The rest was loading packages, compiling, building the model
  and packing. Precompiling the package may shorten the compiling.

## Open decisions

- The repository is still a GitHub fork of britols/sienna_ny. Keep it a fork, or detach it once the package diverges?
- Where all weather years and experiments are deposited: Zenodo, a data repository, or a cluster only.
- Where line and interface ratings from weather are computed: in ACORN itself, in RenewableCF, which starts from the
  same gridded weather, or in a sibling climate package for interfaces.
- Whether NYLoadModel is a weak dependency of ACORN.
- When to upgrade Sienna: after the refactor (proposed), or before it.
- Whether the shipped series can be redistributed.
