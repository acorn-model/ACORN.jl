# Outputs

A run writes one folder of results per simulated year. This page says where the results are, which file answers which
question, and what each file holds.

The layout and columns described here are results schema version 5. Each year's `timing.json` records the version in
`schema_version`. A change to the layout, a file's name or a column's name or meaning raises the version;
[the design note](design/outputs.md) lists what each version changed.

## Where the results are

```
runs/<RUN_NAME>/output/<CLIMATE_SCENARIO>/<YEAR>/
```

By default `<OUTPUT_DIR>` is `runs/<RUN_NAME>/output/<CLIMATE_SCENARIO>`, and each year goes to
`<OUTPUT_DIR>/<YEAR>/`. A batch job writes to `<RESULTS_ROOT>/<batch>/<run>/<variant>/<climate>/<year>/` instead,
where `<batch>` is the batch's `name` ([Batch runs](../batch/README.md)).

While a year runs, its files go to a staging folder, `<OUTPUT_DIR>/.<YEAR>.partial/`. What happens at the end depends
on how the run ends:

- A run that finishes moves its outputs into `<OUTPUT_DIR>/<YEAR>/`, replacing an earlier run of that year, and
  deletes the staging folder.
- A run that fails while it writes its outputs ends with an error, leaves the earlier results in place and keeps the
  staging folder for inspection.
- If the simulation itself fails, for example at a step without a solution, the run stops before it writes any
  outputs.

A run stops before it builds the system if `<OUTPUT_DIR>/<YEAR>/` exists, isn't empty and has no `timing.json`. It
therefore never deletes a folder that it didn't write.

## Which file answers which question

| Question | File |
|---|---|
| How much did each type of unit generate in each zone and hour? | [`zonal.nc`](zonal.md): `generation_mw` |
| How much load went unserved, where and for how long? | `unserved_summary.csv`, then `unserved_by_zone.csv` |
| How much wind, solar and hydro energy was curtailed? | `curtailment_summary.csv`, then `curtailment_hourly.csv` |
| What did one unit do over the year? | `unit_summary.csv` |
| What were the emissions? | `zonal.nc`: `co2_t`; `co2_by_unit.csv` |
| Which transmission limits were binding? | `interfaces.csv`, `branches.csv` |
| How much did New York import and export? | `zonal.nc`: `import_mw`, `export_mw`; `ties.csv` |
| What were the prices? | `zonal.nc`: `lmp_usd_per_mwh`, with `price_duals` |
| What was the price at each bus? | `scripts/nodal_prices.jl` writes `nodal_prices.csv`; needs `price_duals` and `results_detail: "full"` |
| What did the modeled neighbors do? | `neighbors.csv`, `neighbor_ties.csv` |
| Did the run finish, and how long did it take? | `status.json`, `timing.json` |

`zonal.nc` and `unit_summary.csv` answer most questions. [`zonal.nc`](zonal.md) has its own page, with its variables
and the generation types. [Analysis scripts](analysis.md) describes the scripts that
read them and the files those scripts write.

## Conventions

- Times are in UTC, five hours ahead of New York's standard time. They are 2019 timestamps (`DateTime`) whatever the
  simulated year, because ACORN labels every input series with
  2019 timestamps. The hourly files have one row per simulated hour of the year.
- Power is in MW and energy in MWh unless a column's name says otherwise.
- New York's zones are A to K. With modeled neighbors, the neighbor regions are ISONE, `PJM_East`, `PJM_Rest` and IESO.
- With `overlap_days`, the run also simulates days of the previous and next years. The hourly files cover only the
  year's hours, and `optimizer_stats.csv` only the year's steps.
- Without `overlap_days`, a full year with the example's settings covers 364 days (8,736 hours) and ends on 30
  December.
- With `start_step` and `max_steps`, the files cover the part of the year that they select.
- Each load bus has a `Shed_<bus>` unit, whose output is the bus's unserved load, unless the run sets
  `shedding: "reference_bus"`. A run without them reports all its unserved load at the reference bus.
- A fixed-price tie imports and exports at set prices. Modeled neighbors have their own load and generators
  ([Neighbors](neighbors.md)). A link is an HVDC line between New York and a modeled neighbor.
- The reference bus is the one bus where the model lets the whole system's supply and load differ, at a cost. The
  files report that difference separately from the zones' unserved load.

## The files

| File | Written | One row per |
|---|---|---|
| [`zonal.nc`](zonal.md) | always | (hourly arrays by zone) |
| `unit_summary.csv` | always | unit |
| `branches.csv` | always | line |
| `branch_flows.csv` | always | hour |
| `zone_flows.csv` | always | hour |
| `interfaces.csv` | always | hour and interface |
| `ties.csv` | always | hour and fixed-price tie |
| `unserved_by_zone.csv` | always | hour |
| `unserved_by_bus.csv` | always | hour and shed unit, hours with shedding only |
| `unserved_summary.csv` | always | New York zone, plus two rows for the reference bus |
| `shed_units.csv` | always, unless `shedding: "reference_bus"` | shed unit |
| `co2_by_unit.csv` | always | New York thermal or hydrogen unit |
| `co2_hourly_by_zone.csv` | always | hour |
| `curtailment_by_unit.csv` | always | unit |
| `curtailment_hourly.csv` | always | hour, zone and type |
| `curtailment_summary.csv` | always | zone and type |
| `flexible_demand.csv` | flexible demand with a fraction above 0 (the default), or an added load with `shift_fraction` | load bus and component |
| `added_loads.csv` | `added_loads` | added load |
| `added_loads_hourly.csv` | `added_loads` | hour |
| `hydro_energy_periods.csv` | `hydro_energy_periods` | large hydro unit and period |
| `neighbors.csv` | `neighbors: "modeled"` | hour and region |
| `neighbor_ties.csv` | `neighbors: "modeled"` | hour and border line or link |
| `unserved_summary_neighbors.csv` | `neighbors: "modeled"` | neighbor region |
| `ptdf.csv`, `interface_branches.csv` | `price_duals` | line; interface and line |
| `tie_branches.csv` | `price_duals` with `tie_hurdle` | neighbor and border line |
| `commitment.nc`, `commitment_steps.csv` | `thermal_commitment` | (arrays); step |
| `results.nc` | `results_detail: "full"` | (PowerSimulations' tables) |
| `system.json` and two more | `save_system` | (the saved system) |
| `timing.json`, `status.json` | always | (the run's settings, times and status) |
| `optimizer_stats.csv`, `simulation.log` | always | step; (log) |

## `unit_summary.csv`

One row per unit that the model dispatches, with its totals over the simulated hours. The `Shed_` units, the
fixed-price ties and flexible demand have no rows.

| Column | Unit | Meaning |
|---|---|---|
| `unit` | | the unit's name |
| `type` | | its generation or storage type |
| `zone`, `bus` | | its bus, and that bus's zone |
| `capacity_mw` | MW | `Pmax`, or a storage unit's power |
| `generation_mwh` | MWh | output; for storage, its discharge |
| `charge_mwh` | MWh | a storage unit's charging; 0 for the others |
| `hours_running` | h | hours with output (for storage, discharge) above 0.001 MW |
| `fuel_mmbtu` | MMBtu | fuel burned; 0 for a unit whose fuel is not counted |
| `co2_t`, `co2_biogenic_t` | t | fossil and biogenic CO2; 0 for a unit whose fuel is not counted |
| `available_mwh`, `curtailed_mwh` | MWh | empty except for the curtailable types ([`zonal.nc`](zonal.md)) |
| `cost_usd` | $ | production cost; for storage, its discharge times `storage_discharge_cost` |

Fuel is counted for:

- New York's thermal and hydrogen units, as in `co2_by_unit.csv`;
- a neighbor's thermal unit with a fuel that ACORN has a CO2 factor for (`CO2_KG_PER_MMBTU` in `src/post_process.jl`)
  and either a `fuel_price_column` or a constant cost (`COST_1`) with a positive `HeatRateLM_1`.

The run warns about units with a fuel price column and a fuel that ACORN has no CO2 factor for. In
neighbors' tables written by GenXTools:

- gas and coal units have a fuel price column, so their fuel is counted;
- hydrogen units and the turbines that burn renewable natural gas have a constant cost and a heat rate, so their fuel
  is counted;
- nuclear and biomass units also have a heat rate, but ACORN has no factor for Uranium or Biomass, so neither their
  fuel nor their CO2 is counted.

## The network files

### `branches.csv`

| Column | Unit | Meaning |
|---|---|---|
| `branch` | | the line's or transformer's name |
| `kind` | | `Line` or `Transformer2W` |
| `from_bus`, `to_bus` | | its two buses |
| `from_zone`, `to_zone` | | their zones |
| `rating_mw` | MW | its rating in the network data, also when a `BR_` interface enforces it; empty if it has none |
| `hourly_rating` | | whether it has an hourly rating |
| `hours_at_limit` | h | hours within 0.1% of its rating; 0 for a line without one |

### `branch_flows.csv` and `zone_flows.csv`

| File | Columns after `DateTime` | Unit | Meaning |
|---|---|---|---|
| `branch_flows.csv` | one per line | MW | flow from its from-bus to its to-bus |
| `zone_flows.csv` | one per pair of zones or regions, `<from>-><to>` | MW | net flow from the first to the second |

`branch_flows.csv` has every line, whatever [`monitored_branches`](options.md#monitored_branches) is.
`zone_flows.csv` sums the lines and, with modeled neighbors, the links between each pair.

### `interfaces.csv`

| Column | Unit | Meaning |
|---|---|---|
| `DateTime`, `interface` | | the hour and the interface |
| `flow_mw` | MW | the directed sum of the flows on the interface's lines |
| `lb_mw`, `ub_mw` | MW | its lower and upper limits |
| `slack_up_mw` | MW | flow below `lb_mw` |
| `slack_down_mw` | MW | flow above `ub_mw` |
| `kind` | | `branch` for a `BR_<branch>` interface, `interface` for the others |

A `BR_<branch>` interface limits one line's flow to its rating
([`branch_flow_limits`](options.md#branch_flow_limits)). To count or sum over the named interfaces only, select the
rows whose `kind` is `interface`.

With modeled neighbors, the file includes the tie limits (`IF_<name>_tie`) and `IF_14`.

### `ties.csv`

| Column | Unit | Meaning |
|---|---|---|
| `DateTime`, `source` | | the hour, and the fixed-price tie as `Source_<tie>_<bus>`, such as `Source_HQ_J_81` |
| `neighbor` | | its neighbor, as in `import_prices`: `HQ`, `IESO`, `NEISO` or `PJM` |
| `bus`, `zone` | | its New York bus and zone |
| `import_mw`, `export_mw` | MW | its imports and exports |
| `import_cap_mw`, `export_cap_mw` | MW | its caps; for a tie with a schedule, the schedule's import and export |

With modeled neighbors, the file lists Hydro-Québec's ties only.

### `ptdf.csv`, `interface_branches.csv` and `tie_branches.csv`

A run with `price_duals` writes the tables that turn shadow prices into prices at buses.

| File | Columns | Meaning |
|---|---|---|
| `ptdf.csv` | `branch`, then one per bus number | each line's power transfer distribution factors |
| `interface_branches.csv` | `interface`, `branch`, `direction` | each interface's lines and their signs |
| `tie_branches.csv` | `neighbor`, `branch`, `direction` | with `tie_hurdle`: each neighbor's border lines |

In `tie_branches.csv`, `direction` is 1 when the line's flow from its from-bus counts as flow into New York.

## Unserved load

| File | Columns | Meaning |
|---|---|---|
| `unserved_by_zone.csv` | `DateTime`, one per New York zone, then one per neighbor region | load shed, in MW |
| | `reference_bus_unserved_mw`, `reference_bus_excess_mw` | the shortfall and excess at the reference bus, in MW |
| `unserved_by_bus.csv` | `DateTime`, `unit`, `bus`, `zone`, `shed_mw` | each `Shed_` unit's shedding, in hours with shedding |
| `shed_units.csv` | `unit`, `bus`, `zone`, `peak_load_mw` | the `Shed_` units and their buses' peak load |

`unserved_summary.csv` has one row per New York zone and two for the reference bus: `reference_bus_unserved_mw` (the
shortfall) and `reference_bus_excess_mw` (excess generation). Leave out the last row when you add up unserved energy.
`unserved_summary_neighbors.csv` has the same columns per neighbor region.

| Column | Unit | Meaning |
|---|---|---|
| `zone` | | the zone, region or reference bus |
| `unserved_mwh` | MWh | unserved energy |
| `hours` | h | hours with unserved load |
| `peak_mw` | MW | the largest hourly value |
| `longest_run_h` | h | the longest run of consecutive hours with unserved load |

## Emissions

| File | Columns | Meaning |
|---|---|---|
| `co2_by_unit.csv` | `unit`, `zone`, `fuel` | the unit, its zone and its fuel |
| | `generation_mwh`, `fuel_mmbtu` | its generation (MWh) and fuel (MMBtu) |
| | `co2_t`, `co2_biogenic_t` | its fossil CO2 and biogenic CO2, in tonnes |
| `co2_hourly_by_zone.csv` | `DateTime`, then one per zone | fossil CO2, in tonnes |

Both files cover New York's units only. Biogenic CO2 comes from renewable natural gas (`hydrogen_fuel: "rng"` or
`ny_gas_fuel: "rng"`).

## Curtailment

Curtailment is available energy that the model did not use. For wind, utility-scale solar and large hydro, available
energy is the hourly capacity factor times `Pmax`, and curtailment is that minus dispatch.

Distributed solar and small hydro are not dispatched: ACORN subtracts them from the bus loads before the optimization.
In hours when they exceed a zone's gross load, the zone's bus loads are set to 0 and the excess is lost. That loss has
the type `behind_meter` in `curtailment_hourly.csv` and `curtailment_summary.csv`.

| File | Columns |
|---|---|
| `curtailment_by_unit.csv` | `unit`, `type`, `zone`, `bus`, `pmax_mw`, `available_mwh`, `dispatched_mwh`, `curtailed_mwh`, `hours_curtailed`, `curtailed_share` |
| `curtailment_hourly.csv` | `DateTime`, `zone`, `type`, `available_mw`, `dispatched_mw`, `curtailed_mw` |
| `curtailment_summary.csv` | `zone`, `type`, `available_mwh`, `dispatched_mwh`, `curtailed_mwh`, `hours_curtailed`, `curtailed_share` |

The types in these files are `wind` (onshore and offshore together), `solar_upv`, `hydro` and `behind_meter`.
`zonal.nc` splits New York's wind into `wind_onshore` and `wind_offshore`.

With `hydro_energy_periods`, a large hydro unit's curtailment is the energy spilled at the end of each period. In a
single hour it need not equal available less dispatched energy.

`curtailed_share` is the curtailed share of the available energy. In the summary, `hours_curtailed` counts the hours
in which more than 0.001 MW of the type was curtailed in the zone. The files cover New York's units only.

## Files that one option adds

### `added_loads.csv` and `added_loads_hourly.csv`

`added_loads.csv` has one row per load of the option [`added_loads`](options.md#added_loads).

| Column | Unit | Meaning |
|---|---|---|
| `name`, `bus`, `zone` | | the load, its bus and its zone |
| `full_mwh` | MWh | the energy it would use without cutting back |
| `cut_mwh` | MWh | the energy it cut, for a load with `value` |
| `hours_cut` | h | the hours in which it cut more than 0.001 MW |
| `moved_mwh` | MWh | the energy served earlier or later than its own hour, for a load with `shift_fraction` |
| `used_mwh` | MWh | the energy it used |

`used_mwh` is `full_mwh` less `cut_mwh`. For a load that moves, `full_mwh` and `used_mwh` also differ by the energy
moved into or out of the output hours, such as energy still owed after the last one.

`added_loads_hourly.csv` has the column `datetime` and one column per load, with the MW it used in each hour.

If load goes unserved at the bus of an added load, the files don't show it, because the model doesn't say which of the
bus's loads is unserved. `unserved_by_bus.csv` has those hours.

### `flexible_demand.csv`

One row per flexible demand device: a load bus and a component, or an added load that can move.

| Column | Unit | Meaning |
|---|---|---|
| `device`, `component` | | the device, and `ev`, `res` or the added load's name |
| `bus`, `zone` | | its bus and zone |
| `capacity_mw` | MW | its largest flexible load over the run |
| `fraction`, `max_advance_hours`, `max_delay_hours` | | the settings the run used |
| `deferred_mwh` | MWh | the energy it took out of its hours |
| `added_mwh` | MWh | the energy it added |
| `backlog_end_mwh` | MWh | the load still owed after the last output hour |

`deferred_mwh` - `added_mwh` equals `backlog_end_mwh`. With `overlap_days`, the year starts with the load still owed
from the warm-up steps, and the difference equals `backlog_end_mwh` less that starting amount.

### `hydro_energy_periods.csv`

One row per large hydro unit and period of the year.

| Column | Unit | Meaning |
|---|---|---|
| `unit`, `period` | | the unit and the period |
| `hours` | h | the period's hours |
| `energy_mwh` | MWh | the energy the unit can use in the period |
| `pmax_mw` | MW | the unit's capacity |

### `neighbors.csv` and `neighbor_ties.csv`

`neighbors.csv` has one row per hour and region, in MW:

| Column | Meaning |
|---|---|
| `DateTime`, `region` | the hour and the region |
| `load_mw` | load |
| `thermal_mw`, `wind_mw`, `solar_mw`, `hydro_mw` | generation by technology |
| `storage_discharge_mw`, `storage_charge_mw` | storage |
| `shed_mw` | unserved load |
| `net_export_to_ny_mw` | the sum of the flows into New York on the region's border lines and links |
| `net_export_to_neighbors_mw` | `PJM_East`'s flow to `PJM_Rest`, and its negative for `PJM_Rest` |

`neighbor_ties.csv` has one row per hour and border line or link:

| Column | Meaning |
|---|---|
| `DateTime`, `region`, `tie` | the hour, the region and the line or link |
| `kind` | `branch` or `link` |
| `ext_bus`, `ny_bus` | its bus in the neighbor and its bus in New York |
| `rating_mw` | its rating, in MW; empty for a border line, whose limits are the `IF_<name>_tie` interfaces |
| `flow_to_ny_mw` | its flow into New York, in MW |

### `commitment.nc` and `commitment_steps.csv`

With `thermal_commitment`, `commitment.nc` has one entry on its `unit` dimension for each row of the thermal tables
that has commitment. A row is a group of identical units.

| Variable | Dimensions | Meaning |
|---|---|---|
| `on_mw` | time, unit | the capacity of the group's units that are on in the hour, in MW |
| `started_mw` | time, unit | the capacity of those that start in the hour, in MW |
| `region`, `unit_type`, `fuel` | unit | `NY` or the neighbor region; the group's type and fuel |
| `units`, `unit_mw` | unit | the number of units, and the size of each |
| `whole` | unit | 1 if the model requires whole numbers of units on, started and stopped |
| `min_output`, `hours_on`, `hours_off`, `ramp`, `quick_start`, `start_cost_per_mw`, `start_fuel_mmbtu_per_mw` | unit | the values the run used ([`commitment_parameters`](options.md#commitment_parameters)) |

`on_mw` and `started_mw` divided by `unit_mw` are numbers of units. They count capacity before `thermal_derating`
reduces it. `unit_mw` is the group's capacity divided by its number of units.

The starts burn `started_mw` times `start_fuel_mmbtu_per_mw` MMBtu, which the fuel and CO2 outputs leave out.

`commitment_steps.csv` has one row per step:

| Column | Meaning |
|---|---|
| `step` | the step |
| `solve_seconds` | the solve time |
| `price_solve_seconds` | the time of the second solve, with the on/off decisions fixed |
| `mip_gap` | the gap; 0 for a step without integer variables |
| `objective` | the objective, with the cost of starts |

With `thermal_commitment: "ny_whole"`, each step's row in `optimizer_stats.csv` describes only its second solve, so
`solve_seconds_total` in `timing.json` leaves out the first. `commitment_steps.csv` has the times of both.

### The saved system

With `save_system`, the year's folder holds `system.json`, `system_metadata.json` and
`system_time_series_storage.h5`. They hold the PowerSystems System as the run built it: the network, units, interfaces
and hourly series, with the options that set them applied.

- `PowerSystems.System(path)` loads the System from the path of `system.json`. The three files must stay together.
- Options that set the formulation or the solver, such as `tie_hurdle`, take effect only when the optimization is
  built, so the System doesn't hold them.
- The series cover the whole year whatever `start_step` and `max_steps` select. With `overlap_days` they include the
  days of the neighboring years.
- `ACORN.build_system` builds the same System without simulating.
- The save takes a few seconds for a year. It counts in `timing.json`'s `system` stage, and the three files count in
  `staging_gb`.

## The run's own records

`status.json` holds `run_status`, PowerSimulations' final status. `simulation.log` is PowerSimulations' log.
`optimizer_stats.csv` has PowerSimulations' statistics for each step: objective, termination status, solve time and
gap.

### `timing.json`

| Field | Meaning |
|---|---|
| `schema_version`, `run_name`, `climate_scenario`, `year` | the results schema and the run |
| `steps`, `start_step`, `horizon_h`, `interval_h` | the steps simulated and their length |
| `solver`, `mip_gap`, `solver_package_version`, `julia_threads` | the solver, and the version of HiGHS.jl or Gurobi.jl |
| `build_seconds`, `execute_seconds`, `solve_seconds_total` | the times to build, run and solve |
| `stage_seconds` | each stage's own seconds: `packages`, `system`, `build`, `execute`, `post_process` |
| `stage_peak_memory_gb` | the process's peak memory up to each stage's end |
| `peak_memory_gb` | the Julia process's peak memory, in GB of 2^30 bytes |
| `staging_gb` | the staging folder's size at its largest, in GB of 2^30 bytes |
| `objective_total` | the sum of the steps' objectives |
| `flexible_demand_shifted_mwh` | by component, the energy flexible demand moved out of its hour |
| `overlap` | what `overlap_days` did, below |
| `floors` | by region (`NY` for New York), each unit's floor as a share of its `Pmax`; null without `full_load_dispatch` |
| `options` | most of the run's options, below |
| `results_cache_mib` | the option of that name |

Notes on the fields:

- `steps` counts the year's steps, or those of the part simulated. `objective_total` and
  `flexible_demand_shifted_mwh` cover only those steps; `execute_seconds` and `solve_seconds_total` include the
  warm-up steps.
- The first stage starts at the script's first line.
- `staging_gb` is measured just before `timing.json` is written. It counts PowerSimulations' results file, its saved
  problems and the run's other outputs. If the staging folder is in memory, it adds to `peak_memory_gb`.
- `options` also holds values the run derived: `branch_formulation` (`StaticBranch` or `StaticBranchUnbounded`),
  `branch_rating_interfaces` (the number of `BR_` interfaces) and `monitored_branch_count` (the number of monitored
  lines, counting each circuit of a parallel pair).
- `options` leaves out `base_power`, `fuel_price_file`, `load_scaling`, `load_shed_penalty`, `neighbor_ev` and
  `neighbor_renewables`, so keep the run's `simulation.json` with its results. It adds `tie_table`, the tie table the
  run used.
- `objective_total` is not the year's cost. Each step's objective covers its whole horizon, so with `horizon` 48 and
  `interval` 24 most hours count twice. The cost variables in `zonal.nc` count each hour once.
- Results written before a field or option was added lack it.

`overlap` holds:

| Field | Meaning |
|---|---|
| `days` | `overlap_days` |
| `previous_year`, `next_year` | the neighboring years whose series the run used, or null |
| `hours_before`, `hours_after` | the hours taken from them |
| `warmup_steps`, `warmup_solve_seconds` | the warm-up steps, and their solve time |
| `output_start`, `output_hours` | the first hour of the outputs, and their number of hours |

## `results.nc`

With `results_detail: "full"`, PowerSimulations' own tables are in one NetCDF file: its variables, auxiliary
variables, parameters, shadow prices and expressions.

```python
import xarray as xr
ds = xr.open_dataset("results.nc")
ds["ActivePowerVariable__ThermalStandard_UC"].to_pandas()        # time x component
```

- Each table is one (time × component) array named `<key>_UC`, where `<key>` is PowerSimulations' name for the table.
  Characters other than letters, digits and underscores become `_`.
- The array's components (units, lines or buses) are its coordinate `<name>_component`.
- The array's attributes `key` and `kind` give PowerSimulations' key and the kind of table: `variable`,
  `aux_variable`, `parameter`, `dual` or `expression`.
- A component without a value in an hour is NaN.
- A table with no rows, or with columns other than `DateTime`, `name` and `value`, is written as `<key>_UC.csv`
  instead.
- The file's attributes give `schema_version`, `run_name` and `year`.

With `monitored_branches: "limited"` (the default), `PTDFBranchFlow__Line_UC` and `PTDFBranchFlow__Transformer2W_UC`
hold the flows of the monitored lines only. With `price_duals`, the `FlowRateConstraint` arrays hold their shadow
prices only. `branch_flows.csv` has every line's flow.

With flexible demand on, or an added load that can move, the file also holds five arrays whose components are the
flexible demand devices, `flex_<component>_<bus>`, and `flex_added_<name>` for an added load that can move:

| Array | Unit | Value in each hour |
|---|---|---|
| `FlexLoadDeferred__ShiftablePowerLoad_UC` | MW | load taken out of the hour, `d_t` |
| `FlexLoadAdded__ShiftablePowerLoad_UC` | MW | load added in the hour, `r_t` |
| `FlexLoadBacklog__ShiftablePowerLoad_UC` | MWh | load still owed at the end of the hour, `s_t`; negative is load served early |
| `ActivePowerTimeSeriesParameter__ShiftablePowerLoad_UC` | MW | the device's flexible load, `f_t`, the most it can take out of the hour |
| `FlexBusLoadParameter__ShiftablePowerLoad_UC` | MW | the bus's load before shifting, `L_t` |

`L_t` is net of distributed solar and small hydro, and at least 0. A bus's load after shifting is `L_t` minus the sum of
its devices' `d_t` plus the sum of their `r_t`. `src/flexible_demand.jl` gives the formulation.

With an added load that cuts back, `LoadCut__InterruptiblePowerLoad_UC` gives what it cut in each hour, in MW, for the
component `cut_<name>`. `src/load_cut_back.jl` gives the formulation.

To read the tables elsewhere:

- `ACORN.read_table("<year folder>", "ActivePowerVariable__ThermalStandard")` gives a table in the long form that
  PowerSimulations exports (`DateTime`, `name`, `value`). It reads `results.nc`, a `<key>_UC.csv` beside it, or the CSV
  files that older results hold. `ACORN.table_keys("<year folder>")` lists the tables.
- `scripts/psi_tables.py` has the same two functions in Python; its `table_keys` also takes a pattern for the names.
- To read an array directly, `ds = NCDataset("results.nc")` opens the file, and `ds["ActivePowerVariable__ThermalStandard_UC"][:, :]`
  reads one array as (component × time), since NCDatasets reverses the file's dimension order.

## Prices

With `price_duals`, the price (LMP) of bus b in an hour is the change in cost from serving one more MW at the bus:

```
LMP_b = (lambda + sum_l PTDF_lb (mu_ub_l + mu_lb_l)
         + sum_i (sum_(l in i) d_il PTDF_lb) (nu_ub_i + nu_lb_i)
         - sum_g (sum_(l in g) d_gl PTDF_lb) eta_g) / base_power
```

| Symbol | Meaning |
|---|---|
| lambda | the shadow price of the system balance |
| mu | the shadow prices of the line limits, upper and lower |
| nu | the shadow prices of the interface limits |
| `d_il` | the direction of line l in interface i |
| `eta_g` | with `tie_hurdle`, the shadow price of the cost's constraint for neighbor g |
| `d_gl` | the direction of g's border line l into New York |
| `PTDF_lb` | the change in line l's flow when 1 MW is injected at bus b and taken out at the reference bus (`ptdf.csv`) |
| `base_power` | the option of that name |

A run computes the bus prices this way and writes their load-weighted mean over each zone to `zonal.nc`, or their plain
mean in an hour when the zone has no load. `scripts/nodal_prices.jl` computes the bus prices from a results folder.
[The design note](design/outputs.md) derives the formula and its signs.

Two things to know when you use the prices:

- The shadow prices come from the linear problem with the integer variables fixed at their solution values.

- With `tie_hurdle`, the prices on the two sides of a border differ by the hurdle while the net flow across it is
  not 0.

Penalties enter the prices:

- While a flow exceeds an interface limit, the interface's term in a bus's price is the penalty for exceeding it
  times the bus's `sum_(l in i) d_il PTDF_lb`, with the sign of the limit that binds. Only
  [`soft_interface_limits: true`](options.md#soft_interface_limits) lets a flow exceed a limit. The penalty is
  `interface_overload_cost`, or `load_shed_penalty` / `base_power` $/MWh without that key.
- While a `Shed_` unit sheds part of its bus's load, the price at that bus is `load_shed_penalty`.
- While there is a shortfall or an excess at the reference bus, lambda is PowerSimulations' cost of it.

Negative prices occur when more load would lower the cost, for instance when a binding limit forces output that has
nowhere else to go. `scripts/price_summary.jl` summarizes prices without the hours in which a penalty may set them
([Analysis scripts](analysis.md)).

## Batch jobs

A batch job also writes `job.json`, `log.txt.gz`, and `DONE` or `FAILED` to its folder
([Batch runs](../batch/README.md)). It gzips the CSV files larger than 5 MB, and with `PACK_FLOAT32=1` it stores
`results.nc`'s tables as 32-bit floats.
