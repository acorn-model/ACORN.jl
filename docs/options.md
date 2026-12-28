# Run options

A run's options are the keys of its `simulation.json`, in `runs/<RUN_NAME>/`. The easiest way to set them is a
configuration file, from which `scripts/new_run.jl` writes the run folder ([Running ACORN](running.md)).
`runs/example.toml` is a configuration file with every option.

`runs/test_run/simulation.json` is an example. A run needs the keys under [Required keys](#required-keys), and every
other key has a default.

A key that is not an option stops the run. The error suggests the option with the closest name, such as
`transmission_ratings` for `transmision_ratings`. Keys that start with `_`, such as `_comment`, are skipped.

Before it builds anything, a run checks every value and looks for every input file it will read. To run only these
checks, add `--check` to the command that runs a year ([Running ACORN](running.md)). From Julia, `ACORN.check_run`
runs them ([Tutorial](../notebooks/tutorial.ipynb)). `ACORN.read_options` checks the options alone,
`ACORN.required_inputs` lists the files a run reads, and `ACORN.missing_inputs` returns those that are missing.

Each section below starts with a table of its options. Each option then has its own entry.

## Common setups

Set these keys in the run's `simulation.json`. In a configuration file, write them below `[options]`, as in `solver =
"highs"`, but give the years as `years`, above `[options]`, instead of `sim_years`.

### A quick check with HiGHS

```json
"sim_years": 1983,
"solver": "highs",
"max_steps": 3
```

This runs the first three days of 1983, the year whose series the repository holds, with the solver that needs no
license. Use it to check that a run folder builds and solves before you run whole years. To leave `simulation.json` as
it is, give the same settings to `scripts/run.jl` ([Running ACORN](running.md)).

### Modeled neighbors

```json
"neighbors": "modeled"
```

ISO-NE, PJM and Ontario get their own load and generators, and load can go unserved at each bus, in New York and in the
neighbors. The run needs the neighbors' tables and series ([Neighbors](neighbors.md)). Consider
[`tie_hurdle`](#tie_hurdle) too, which keeps a region that is short of power from exporting.

### Prices

```json
"price_duals": true
```

`zonal.nc` gains each zone's hourly price. Unserved load is priced at the bus where it occurs.
`scripts/price_summary.jl` then summarizes the prices without the hours in which a penalty sets them ([Analysis
scripts](analysis.md)).

### Unit commitment

```json
"thermal_commitment": "fractional"
```

The model decides which thermal units are on, with minimum output, minimum up and down times and start costs. Both
`"fractional"` and `"ny_whole"` take longer to solve than a run without commitment. `"ny_whole"`, which commits whole
units in New York, takes the longest. Add [`overlap_days`](#overlap_days) so that the year starts with a realistic set
of units on.

## Required keys

| Option | Default | What it sets |
|---|---|---|
| [`sim_years`](#sim_years) | none; the run scripts need it | The years to simulate. |
| [`load_scaling`](#load_scaling) | required | Multipliers for the four load series, all four of which a run needs. |
| [`import_prices`](#import_prices) | required | The price of imports over the fixed-price ties, in $/MWh. |
| [`load_shed_penalty`](#load_shed_penalty) | required | The cost of unserved load, in $/MWh. |
| [`fuel_price_file`](#fuel_price_file) | required | The file of weekly fuel prices. |

### `sim_years`

The years to simulate.

- Default: none; the run scripts need it
- Values:
  - one year: `1983`
  - a list of years: `[1994, 2012, 2013]`
  - a range of years: `{"start": 1982, "end": 2018}`

Notes:

- The run scripts and `batch/job.py` read this key. `src/FULL_SIMULATION.jl` takes the year as an argument.

### `load_scaling`

Multipliers for the four load series, all four of which a run needs.

- Default: required
- Values:
  - `base`: multiplies `load_baseline_<YEAR>.csv`
  - `res`: multiplies `load_resstock_<YEAR>.csv`
  - `com`: multiplies `load_comstock_<YEAR>.csv`
  - `ev`: multiplies `load_ev_<YEAR>.csv`

```json
"load_scaling": {"base": 1.0, "res": 0.0760, "com": 0.1000, "ev": 0.2166}
```

Notes:

- The series are in `time_series/<CLIMATE_SCENARIO>`. [Inputs](inputs.md) says what a multiplier of 1 means for each.

### `import_prices`

The price of imports over the fixed-price ties, in $/MWh.

- Default: required
- Values:
  - one price each for `PJM`, `NEISO`, `IESO` and `HQ`, the values of the `interface` column of
    `config/grid/external_interconnects.csv`

```json
"import_prices": {"PJM": 50.0, "NEISO": 50.0, "IESO": 50.0, "HQ": 50.0}
```

Notes:

- A price is the same in every hour. A negative price is set to 0.
- Raise or lower the prices to test how much the results depend on imports.
- In `test_run` they are 50 $/MWh, below the hydrogen units' marginal cost (about 178 $/MWh). The model therefore uses
  imports, up to the tie limits and transmission limits, before the hydrogen units.
- The run prints the import prices and the hydrogen units' marginal costs when it starts.

### `load_shed_penalty`

The cost of unserved load, in $/MWh.

- Default: required
- Values:
  - a number: 5000 in `test_run`

Notes:

- By default it is the cost of unserved load at each bus ([`shedding`](#shedding)).
- With [`shedding: "reference_bus"`](#shedding), unserved load has no location. The model lets supply fall short of load
  for the system as a whole, at one bus (the reference bus), and PowerSimulations sets the cost of that shortfall, not
  this key.
- With [`soft_interface_limits: true`](#soft_interface_limits) and without
  [`interface_overload_cost`](#interface_overload_cost), the cost of exceeding an interface limit is this value divided
  by `base_power`.

### `fuel_price_file`

The file of weekly fuel prices.

- Default: required
- Values:
  - a path relative to the repository root: `time_series/fuelPriceWeekly_2023.csv` in `test_run`

## Network and transmission

| Option | Default | What it sets |
|---|---|---|
| [`transmission_ratings`](#transmission_ratings) | `"static"` | Whether interface and line limits change from hour to hour with the weather. |
| [`branch_flow_limits`](#branch_flow_limits) | `"auto"` | Whether the model writes flow limits for lines that have no rating. |
| [`monitored_branches`](#monitored_branches) | `"limited"` | Which lines' flows are computed inside the optimization, the others being computed after it. |
| [`interface_limits`](#interface_limits) | `"rna2026"` | Where the limits of New York's interfaces come from. |
| [`soft_interface_limits`](#soft_interface_limits) | `false` | Whether flows can exceed the limits of New York's interfaces at a penalty. |
| [`interface_overload_cost`](#interface_overload_cost) | none: `load_shed_penalty / base_power` | The cost of exceeding an interface limit, in $/MWh, in a run that allows it. |
| [`neighbor_buses`](#neighbor_buses) | `false` | Whether a run with fixed-price trade builds the neighbors' buses. |

### `transmission_ratings`

Whether interface and line limits change from hour to hour with the weather.

- Default: `"static"`
- Values:
  - `"static"`: each limit is the same in every hour
  - `"dynamic"`: hourly ratios scale the limits of the interfaces inside New York and the ratings of the lines that have
    a rating of their own
- Needs: With `"dynamic"`: `interface_ratings_<YEAR>.csv` in `time_series/<CLIMATE_SCENARIO>`, and
  `line_ratings_<YEAR>.csv` if the lines' ratings should change too. `preprocessing/make_ratings.py` writes both.

Notes:

- In `test_run`'s network, only the border lines 29-37, 35-73 and 67-138 can have hourly ratings. They matter only with
  [`neighbor_buses: true`](#neighbor_buses): a default run does not build them, and with modeled neighbors the tie
  limits replace their ratings.
- Without `line_ratings_<YEAR>.csv`, the lines' ratings stay static, and the run warns.
- The limit between PJM's two regions (`IF_14`) stays static.

### `branch_flow_limits`

Whether the model writes flow limits for lines that have no rating.

- Default: `"auto"`
- Values:
  - `"auto"`: leaves those limits out, since they never bind, in a run with static ratings and no prices; otherwise the
    same as `"always"`
  - `"always"`: writes a flow limit for every line

Notes:

- `"auto"` gives the same limits and solves faster: in tests with HiGHS, each step was 3 to 5 times faster, with the
  same objective.
- With `"auto"`, each rated line's limit appears in `interfaces.csv` as `BR_<branch>`, with `kind` `branch`. It cannot
  be exceeded.
- [`transmission_ratings: "dynamic"`](#transmission_ratings) and [`price_duals: true`](#price_duals) keep the lines' own
  limits, because they need them: the first scales them by hour, and the second records their shadow prices.
- A line with no rating in the network data has no limit under either value. Every line's flow is still computed and
  stored.

### `monitored_branches`

Which lines' flows are computed inside the optimization, the others being computed after it.

- Default: `"limited"`
- Values:
  - `"limited"`: only the lines that a limit uses, the lines that join two zones or regions, and parallel circuits
  - `"all"`: every line

Notes:

- With [`branch_flow_limits`](#branch_flow_limits) at its default, both values give the same results, and `"limited"` is
  faster.
- The other lines still carry power. `branch_flows.csv` has every line: the run computes the other lines' flows
  afterwards from the net injection at each bus.
- `results.nc` (`results_detail: "full"`) has the monitored lines' flows only.
- If lines keep their own limits ([`branch_flow_limits`](#branch_flow_limits)), `"limited"` leaves out the limits of the
  unrated lines, which never bind. The model is then smaller, so the solver can stop at a different solution than with
  `"all"`, both within `mip_gap` of the optimum.
- The [design note](design/options.md) lists which lines are monitored and gives a timing.

### `interface_limits`

Where the limits of New York's interfaces come from.

- Default: `"rna2026"`
- Values:
  - `"rna2026"`: NYISO's limits for 2030 to 2034, from its 2026 Reliability Needs Assessment, with the winter limit
    where it gives both a summer and a winter one
  - `"rna2020"`: NYISO's limits for 2024 to 2030, from its 2020 assessment
  - a file name: a CSV file in the run's `config/grid`, whose limits replace those of `interfaceflow_limits.csv`
- Needs: A file needs the columns and interfaces of `interfaceflow_limits.csv`, with each `rating_lb` at most 0 and each
  `rating_ub` at least 0.

Notes:

- Where a table's limit differs from the one in the run's `interfaceflow_limits.csv`, the run uses the table's and
  warns.
- `"interfaceflow_limits.csv"` keeps the run's own limits.
- The interface between `PJM_East` and `PJM_Rest` (`IF_14`) is not NYISO's, so it keeps its limits from
  `interfaceflow_limits.csv`.
- GenXTools writes a limits file from a GenX solution.
- [Inputs](inputs.md) lists the limits, and `src/data/README.md` gives their sources.

### `soft_interface_limits`

Whether flows can exceed the limits of New York's interfaces at a penalty.

- Default: `false`
- Values:
  - `false`: `IF_1` to `IF_16` are hard limits, which always hold
  - `true`: a flow can exceed its limit, at the cost that [`interface_overload_cost`](#interface_overload_cost) sets

Notes:

- With `false`, load that the limits keep power from reaching goes unserved where it is ([`shedding`](#shedding)).
- With `false` and `shedding: "reference_bus"`, load behind a binding interface cannot go unserved where it is, so steps
  may have no solution. The run warns.
- The limits on the ties to the neighbors are hard under both values, except the import corridors of a run with
  [`neighbor_buses: true`](#neighbor_buses), which can be exceeded at the penalty.

### `interface_overload_cost`

The cost of exceeding an interface limit, in $/MWh, in a run that allows it.

- Default: none: `load_shed_penalty / base_power`
- Values:
  - a number, in $/MWh
- Needs: [`soft_interface_limits: true`](#soft_interface_limits); by default no limit can be exceeded.

Notes:

- Without this key, exceeding a limit costs `load_shed_penalty / base_power` $/MWh. In `test_run` that would be 50
  $/MWh, far less than unserved load (5,000 $/MWh), so the model would exceed a limit before it left load unserved.

### `neighbor_buses`

Whether a run with fixed-price trade builds the neighbors' buses.

- Default: `false`
- Values:
  - `false`: the network ends at New York's border buses
  - `true`: the run builds the buses of ISO-NE, PJM and IESO and the lines to them

Notes:

- A run with [`neighbors: "modeled"`](#neighbors) always builds them, and stops if you set this key to `false`.
- With `true` and fixed-price trade, the neighbors' buses have no load or generators. Part of New York's own power then
  flows out over one border line and back over another (loop flow).
- The lowest ratings on the border lines (200 MW on 29-37, 315 MW on 66-134 and 450 MW on 48-100) then limit transfers
  inside New York, such as from Niagara to New York City.

## Neighbors and ties

| Option | Default | What it sets |
|---|---|---|
| [`neighbors`](#neighbors) | `"fixed_price"` | How ISO-NE, PJM and Ontario are represented. |
| [`neighbor_ev`](#neighbor_ev) | `false` | Adds electric-vehicle charging to the modeled neighbors' load. |
| [`neighbor_renewables`](#neighbor_renewables) | `"units"` | Whether the modeled neighbors' wind, solar and hydro units are merged by bus. |
| [`tie_limits`](#tie_limits) | `"rna2026"` | The limits on trade with ISO-NE, PJM and Ontario. |
| [`tie_hurdle`](#tie_hurdle) | `0.0` | A cost on the net flow between New York and each modeled neighbor, in $/MWh. |
| [`scheduled_ties`](#scheduled_ties) | `false` | Fixes the flow of fixed-price ties to an hourly schedule. |
| [`cut_scheduled_exports`](#cut_scheduled_exports) | `false` | Lets the model cut a scheduled export to avoid unserved load. |
| [`export_price`](#export_price) | `0.01` | What an export over a fixed-price tie earns, in $/MWh. |
| [`import_co2_rates`](#import_co2_rates) | none: the emissions of these imports are not modeled | The CO2 emission rate of imports over the fixed-price ties, by neighbor, in t/MWh. |
| [`one_way_trade`](#one_way_trade) | `true` | Whether a fixed-price tie is kept from importing and exporting in the same hour. |

### `neighbors`

How ISO-NE, PJM and Ontario are represented.

- Default: `"fixed_price"`
- Values:
  - `"fixed_price"`: each neighbor sells imports and takes exports at set prices, at New York's border buses
  - `"modeled"`: each neighbor has its own load, generators and storage on its own buses
- Needs: With `"modeled"`: [`shedding: "every_bus"`](#shedding), the default; the tables in `config/neighbors/` and the
  `neighbor_*_<YEAR>.csv` series. [Neighbors](neighbors.md) lists them.

Notes:

- With `"modeled"`, PJM is two regions, `PJM_East` and `PJM_Rest`, and the links in `config/grid/hvdc_config.csv` are
  built.
- Hydro-Québec stays fixed-price trade under both values.
- Only New York's load, wind and solar set the reserve requirements, and only New York's units provide reserves.
- Unserved load in the neighbors is reported separately from New York's.

### `neighbor_ev`

Adds electric-vehicle charging to the modeled neighbors' load.

- Default: `false`
- Values:
  - `false`: the neighbors' load is `neighbor_load_<YEAR>.csv` alone
  - `true`: each region's column of `neighbor_ev_<YEAR>.csv` is added to its load
- Needs: With `true`: the series `neighbor_ev_<YEAR>.csv`, in MW, with the columns of `neighbor_load_<YEAR>.csv`.

Notes:

- The EV load is split over a region's buses in the same shares as its other load.
- The monthly load factors do not multiply it.
- With fixed-price trade the key has no effect.

### `neighbor_renewables`

Whether the modeled neighbors' wind, solar and hydro units are merged by bus.

- Default: `"units"`
- Values:
  - `"units"`: each row of the neighbors' tables is a unit
  - `"bus"`: each bus has one wind unit, one solar unit and one hydro unit
- Needs: [`neighbors: "modeled"`](#neighbors).

Notes:

- A merged unit has the summed capacity of its units and their capacity factors, averaged with capacity as the weight.
  The energy available at the bus is unchanged, and the model is smaller.
- `zonal.nc` and `unit_summary.csv` report the merged wind and solar units as the types `wind` and `solar`.

### `tie_limits`

The limits on trade with ISO-NE, PJM and Ontario.

- Default: `"rna2026"`
- Values:
  - `"rna2026"`: NYISO's limits from its 2026 Reliability Needs Assessment, with the winter limit where it gives both a
    summer and a winter one
  - `"rna2020"`: NYISO's limits from its 2020 assessment
  - a file name that ends in `_{year}.csv`, such as `"tie_limits_{year}.csv"`: hourly import and export caps for each
    fixed-price tie
- Needs: A file name needs that series for the run's year in `time_series/<CLIMATE_SCENARIO>` (`tie_limits_<YEAR>.csv`),
  with the MW columns `<tie>_import` and `<tie>_export`, where `<tie>` is the tie's name in the model, such as
  `Source_HQ_D_48`.

Notes:

- With fixed-price trade, the table caps the imports and exports of each tie to ISO-NE, PJM and IESO.
- With modeled neighbors, the table's limits are hard limits on the flow into and out of New York on each border line
  and link, and on the groups of lines that NYISO limits together. They replace the border lines' ratings and the links'
  limits in `hvdc_config.csv`.
- Hydro-Québec's ties keep their caps in `external_interconnects.csv` under both tables.
- A file's caps apply within the caps of `external_interconnects.csv`. With modeled neighbors, a file caps only
  Hydro-Québec's ties, and the ties to ISO-NE, PJM and IESO take the limits of `"rna2026"`.
- GenXTools' `ties` writes a file from a GenX solution's flows.
- `src/data/README.md` describes the tables and their sources.

### `tie_hurdle`

A cost on the net flow between New York and each modeled neighbor, in $/MWh.

- Default: `0.0`
- Values:
  - a number of at least 0
- Needs: A value above 0 needs [`neighbors: "modeled"`](#neighbors).

Notes:

- The cost applies to the net flow between New York and each of ISO-NE, PJM and IESO, in either direction. The objective
  includes it.
- Unserved load costs the same in every region. At 0, the model is therefore indifferent between shedding load in New
  York and in a neighbor, and it can send power to a neighbor that is shedding while New York sheds too.
- With a cost, a region that is shedding keeps its own power, as an operator cuts exports before it sheds its own load.
  Power still flows wherever the price difference exceeds the cost.
- It has no effect on a scheduled flow ([`scheduled_ties`](#scheduled_ties)).

### `scheduled_ties`

Fixes the flow of fixed-price ties to an hourly schedule.

- Default: `false`
- Values:
  - `false`: the model chooses each tie's imports and exports
  - `true`: each tie with a column in `tie_schedule_<YEAR>.csv` follows that column in every hour
- Needs: With `true`: `tie_schedule_<YEAR>.csv`, with a `datetime` column as in `tie_limits_<YEAR>.csv`, then one MW
  column per tie, such as `Source_HQ_D_48`. Positive is into New York.

Notes:

- A scheduled flow costs nothing, and the caps of [`tie_limits`](#tie_limits) no longer apply to it.
- A schedule above the tie's caps in `external_interconnects.csv` is followed, with a warning.
- A tie without a column is unchanged.
- With modeled neighbors, only Hydro-Québec's ties are fixed-price ties.

### `cut_scheduled_exports`

Lets the model cut a scheduled export to avoid unserved load.

- Default: `false`
- Values:
  - `false`: the schedule holds even while load goes unserved
  - `true`: the model can cut a scheduled export, by any amount in any hour, at half of `load_shed_penalty`
- Needs: `true` needs [`scheduled_ties: true`](#scheduled_ties) and [`shedding: "every_bus"`](#shedding), the default.

Notes:

- The model cuts an export where a MWh of it saves more than half a MWh of unserved load. The load can be in New York or
  in a modeled neighbor, in that hour or, through storage, in another.
- In `test_run`, a cut would cost 2,500 $/MWh and a reserve shortfall costs 1,000 $/MWh, so the model runs short of
  reserves before it cuts an export.
- Scheduled imports are never cut.
- The cut is `export_cap_mw` less `export_mw` in `ties.csv`.
- A cut can set prices near its cost. `price_summary` leaves out hours priced above its threshold, 1,000 $/MWh by
  default.
- The [design note](design/options.md) compares the rule with NYISO's.

### `export_price`

What an export over a fixed-price tie earns, in $/MWh.

- Default: `0.01`
- Values:
  - a number of at least 0

Notes:

- At the default, 0.01, the model exports only output it cannot use in New York.
- The run warns if the price is above the cheapest import price. The model could then import power and export it again
  for a profit, up to the tie limits and transmission limits.

### `import_co2_rates`

The CO2 emission rate of imports over the fixed-price ties, by neighbor, in t/MWh.

- Default: none: the emissions of these imports are not modeled
- Values:
  - `null`: the emissions of these imports are not modeled, and the emissions tables leave them blank
  - a rate of at least 0 for any of the neighbors in `import_prices`

The form, with made-up numbers:

```json
"import_co2_rates": {"PJM": 0.4, "HQ": 0.0}
```

Notes:

- A neighbor without a rate is not the same as a neighbor with a rate of 0. The emissions of its imports stay blank, and
  the totals leave them out.
- The rates don't change how the model runs. `scripts/co2_attribution.jl` uses them to find the emissions of the
  electricity New York consumes ([Analysis](analysis.md#emissions-of-new-yorks-consumption)).
- With `neighbors: "modeled"`, only Hydro-Québec's rate is used. The others have modeled emissions.
- A rate of 1,000 lb/MWh is 0.454 t/MWh.

### `one_way_trade`

Whether a fixed-price tie is kept from importing and exporting in the same hour.

- Default: `true`
- Values:
  - `true`: an on/off variable per tie and hour allows only one direction, which makes each step a mixed-integer problem
  - `false`: no such variable; each step is then a linear problem, unless `one_way_storage`, `thermal_formulation:
    "basic_uc"` or `thermal_commitment: "ny_whole"` adds on/off or whole-number variables

## Load and shedding

| Option | Default | What it sets |
|---|---|---|
| [`ny_load_multiplier`](#ny_load_multiplier) | `1.0` | Multiplies New York's load after `load_scaling`. |
| [`added_loads`](#added_loads) | `[]` | Adds loads at single buses, such as a data center. |
| [`flexible_demand`](#flexible_demand) | on, with the values below | The share of EV and residential heat-pump load that the model can serve earlier or later. |
| [`shedding`](#shedding) | `"every_bus"` | Where load can go unserved. |

### `ny_load_multiplier`

Multiplies New York's load after `load_scaling`.

- Default: `1.0`
- Values:
  - a number of at least 0: `1.05` raises the load of every New York bus by 5% in every hour

Notes:

- Use it in a sensitivity run to change the load by a share without restating the run's `load_scaling`.
- Distributed solar, small hydro and the neighbors' load are unchanged.

### `added_loads`

Adds loads at single buses, such as a data center.

- Default: `[]`
- Values:
  - `name`: the load's name, which no other added load has
  - `bus`: its bus, a `busIdx` of `config/grid/bus_config.csv` in New York
  - `mw`: its load in every hour. Leave it out for a load that changes from hour to hour, whose MW are then read from a
    file
  - `value`: for a load that cuts back when power is expensive, what a MWh is worth to it, in $/MWh. While power at its
    bus costs more than this, the load cuts back, as far as `min_level`. It must be below `load_shed_penalty`
  - `min_level`: with `value`, the share of its load that it never cuts, from 0 to 1. The default is 0
  - `ramp_cost`: with `value`, the cost of changing the cut from one hour to the next, up or down, in $ per MW of
    change. The load may then not cut back for a short price rise. The default is 0
  - `shift_fraction`: for a load that can move in time, the share of each hour's load that can, from 0 to 1. It needs
    one or both of the windows below
  - `max_advance_hours`, `max_delay_hours`: with `shift_fraction`, the most hours that load can be served before its own
    hour or after it, as whole numbers below `horizon`. The default is 0
- Needs: For a load without `mw`: the series `load_added_<YEAR>.csv`, in MW, with a column named after the load.

The value is a list with one object per load:

```json
"added_loads": [
  {"name": "data center", "bus": 80, "mw": 1000},
  {"name": "chip factory", "bus": 51},
  {"name": "electrolyzer", "bus": 50, "mw": 200, "value": 55, "min_level": 0.1},
  {"name": "computing", "bus": 80, "mw": 300, "shift_fraction": 0.5, "max_delay_hours": 8}
]
```

The data center uses 1,000 MW in every hour, and the chip factory's load comes from a file. The
electrolyzer uses 200 MW while power costs less than $55/MWh and 20 MW while it costs more. Up to half
of the computing load's use in each hour can wait for up to 8 hours.

Notes:

- New York's own load series are by zone, and ACORN spreads them over each zone's buses by fixed shares. A load added to
  one of those series is spread in the same way.
- [`load_scaling`](#load_scaling) and [`ny_load_multiplier`](#ny_load_multiplier) don't change added loads.
- An added load counts as part of its zone's load in the results, and it can go unserved like any other.
- No line inside New York has a limit of its own. A load's bus matters because it decides how the load's power splits
  over the interfaces between zones.
- An electrolyzer's `value` is the price of its hydrogen divided by the electricity it needs: at $3/kg and 55 kWh/kg,
  about $55/MWh.
- A load that cuts back doesn't make up for the energy later, and one that moves uses all of it. A load can have `value`
  or `shift_fraction`, but not both. For a site that does both, enter two loads at the same bus.
- A load that cuts back can run at any level from `min_level` to its full load. A plant that must either run above some
  level or shut down can't be represented.
- A load with `shift_fraction` moves by the same rules as [`flexible_demand`](#flexible_demand). Load still owed at the
  end of a step can be served up to `max_delay_hours` - 1 hours later than its window allows.
- With `neighbors: "fixed_price"`, imports often set New York's price. In those hours, a load whose `value` is below the
  import price cuts back, and one whose `value` is above it doesn't. [`neighbors: "modeled"`](#neighbors) gives prices
  that follow the neighbors' own costs.
- `added_loads.csv` and `added_loads_hourly.csv` in the results give what each load used and how much it cut or moved.

### `flexible_demand`

The share of EV and residential heat-pump load that the model can serve earlier or later.

- Default: on, with the values below
- Values:
  - `ev` and `res`: the EV load and the residential load, which is the load that heat pumps add
  - `fraction`: the flexible share of the component's load, from 0 to 1; 0 turns the component off
  - `max_advance_hours`, `max_delay_hours`: how many hours early or late the load can be served, as whole numbers below
    `horizon`

The defaults:

```json
"flexible_demand": {
  "ev":  {"fraction": 0.20, "max_advance_hours": 6, "max_delay_hours": 6},
  "res": {"fraction": 0.10, "max_advance_hours": 4, "max_delay_hours": 4}
}
```

Notes:

- Flexible demand is on unless `simulation.json` sets both fractions to 0. A component or field that the key leaves out
  takes its default.
- The defaults come from NYSERDA's State Energy Plan (2040, Current Policy case).
- At each load bus, a component's flexible load in an hour is `fraction` times its part of the bus's load. Moving it
  loses no energy.
- Each MWh moved costs 0.01 $/MWh, so that the model does not move load between hours of equal cost.
- No bus's load goes below 0, and a component adds at most its largest flexible load at the bus in any hour.
- Load still owed at the end of a step is served within `max_delay_hours` of the next step's start, which can be up to
  `max_delay_hours` - 1 hours later than its own window allows.
- `flexible_demand.csv` in the results lists the energy moved at each bus. `src/flexible_demand.jl` gives the
  formulation, and the [design note](design/options.md) the values for other years.

### `shedding`

Where load can go unserved.

- Default: `"every_bus"`
- Values:
  - `"every_bus"`: at the bus where it is. Every load bus gets a `Shed_<bus>` unit that stands for unserved load, at
    `load_shed_penalty` $/MWh
  - `"reference_bus"`: at one bus, the reference bus, for the whole system, so the results don't show where load went
    unserved

Notes:

- With `"every_bus"`, load that cannot be met goes unserved where it is, such as inside a zone whose imports are at
  their limit.
- In each hour a `Shed_` unit sheds at most its bus's load, after flexible demand has moved any.
- In `results.nc`, the `Shed_` units appear among the thermal units.
- [`neighbors: "modeled"`](#neighbors) and [`cut_scheduled_exports`](#cut_scheduled_exports) need `"every_bus"`.
- With hard interface limits (the default, [`soft_interface_limits: false`](#soft_interface_limits)), `"reference_bus"`
  can leave steps with no solution, and the run warns.

## Thermal units

| Option | Default | What it sets |
|---|---|---|
| [`thermal_formulation`](#thermal_formulation) | `"full_load_dispatch"` | How thermal units' output is limited and priced. |
| [`output_floor`](#output_floor) | `"practice"` | Which minimum output applies to units that must keep running, such as nuclear units. |
| [`ny_nuclear_floor`](#ny_nuclear_floor) | none: `output_floor` sets the floors | One floor for every New York nuclear unit, as a share of its capacity. |
| [`floor_ramp`](#floor_ramp) | no entries | The most that the output of a unit with a floor changes in an hour, by unit type. |
| [`thermal_derating`](#thermal_derating) | `"none"` | Whether forced outages, air temperature or both reduce thermal units' capacity. |
| [`outage_severity`](#outage_severity) | `0.5` | How much thermal capacity is out of service, where the run models forced outages. |
| [`thermal_commitment`](#thermal_commitment) | `"none"` | Whether the model decides which thermal units are on (unit commitment). |
| [`commitment_parameters`](#commitment_parameters) | none: ACORN's table | The table of unit commitment parameters, by unit type and fuel. |
| [`heat_rate_basis`](#heat_rate_basis) | `"hhv"` | Whether the unit tables give heat rates at the higher or the lower heating value. |
| [`ny_gas_fuel`](#ny_gas_fuel) | `"gas"` | The fuel that New York's gas units burn. |
| [`rng_fuel_price`](#rng_fuel_price) | none | The price of renewable natural gas for New York's gas units, in $/MMBtu. |

### `thermal_formulation`

How thermal units' output is limited and priced.

- Default: `"full_load_dispatch"`
- Values:
  - `"full_load_dispatch"`: a unit runs anywhere from 0 to its capacity (`Pmax`), and each MWh is priced at the unit's
    heat rate at full output. Nuclear units have a minimum output ([Nuclear output](nuclear.md))
  - `"basic_dispatch"`: every thermal unit, nuclear and hydrogen units included, runs at or above its minimum output
    (`Pmin`) in every hour
  - `"dispatch_no_min"`: a unit runs anywhere from 0 to its capacity
  - `"basic_uc"`: PowerSimulations' basic unit commitment, with an on/off variable per unit and hour

Notes:

- Only `"full_load_dispatch"` has minimum outputs for nuclear units, `thermal_derating` and `thermal_commitment`.
- With `"basic_dispatch"`, no unit can turn off, which overstates the output of units kept for reliability, such as a
  large gas fleet.
- Under `"full_load_dispatch"`, a MWh costs the fuel price times (`HeatRateLM_1` + `HeatRateLM_0` / `Pmax`), and the
  outputs count fuel and CO2 at that rate. The run stops if a unit's rate is not positive.
- Under `"dispatch_no_min"`, the objective charges only `HeatRateLM_1`.
- Without [`thermal_commitment`](#thermal_commitment), `"full_load_dispatch"` has no start costs and no minimum up or
  down times.
- For unit commitment, `"basic_uc"` gives each row of the thermal tables one on/off variable per hour: the whole row is
  on, at or above its `Pmin`, or off. The units have no start costs, and their minimum times on and off are one hour. It
  applies to the neighbors' thermal units too.
- `"full_load_dispatch"` with [`thermal_commitment`](#thermal_commitment) instead counts the units on within each row,
  with start costs, minimum hours on and off and ramp limits.
- `src/model/full_load_dispatch.jl` gives the formulation.

### `output_floor`

Which minimum output applies to units that must keep running, such as nuclear units.

- Default: `"practice"`
- Values:
  - `"practice"`: the column `floor_practice` of the unit tables. A New York nuclear unit without a value runs at full
    output
  - `"engineering"`: the column `floor_engineering`. A New York nuclear unit without a value runs at 50% of its capacity
    or more
  - `"none"`: no minimum
- Needs: [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation); otherwise the run ignores the key, with a
  warning.

Notes:

- A floor is the smallest share of its capacity that a unit produces in any hour.
- [Nuclear output](nuclear.md) explains the default and says when to choose a lower floor.
- The columns are in `nuclear_config.csv` and the neighbors' `thermal_config.csv`. A neighbor's unit without a value has
  no floor.
- The practice floor is the output a plant runs at in operation: its available capacity less any output it can reduce
  while still running. The engineering floor, the lowest output a unit can hold, is for sensitivity runs.
- Cite the source of each nonzero floor beside it, in a source column or the run's README.
- [`ny_nuclear_floor`](#ny_nuclear_floor) replaces the column for New York's nuclear units.

### `ny_nuclear_floor`

One floor for every New York nuclear unit, as a share of its capacity.

- Default: none: `output_floor` sets the floors
- Values:
  - a number from 0 to 1: `0` gives the units no floor, and `1.0` holds each at its capacity in every hour
- Needs: [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation); otherwise the run ignores the key, with a
  warning.

Notes:

- It applies to each row of `nuclear_config.csv`, in place of the column that `output_floor` names.
- With modeled neighbors, the neighbors' units keep their floors from that column.
- `timing.json` records each unit's floor.

### `floor_ramp`

The most that the output of a unit with a floor changes in an hour, by unit type.

- Default: no entries
- Values:
  - for each unit type, the largest rise (`up`) and fall (`down`) in an hour, as shares of capacity
- Needs: [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation); otherwise the run ignores the key, with a
  warning.

```json
"floor_ramp": {"nuclear": {"up": 0.25, "down": 0.25}}
```

Notes:

- In the example, a nuclear unit's output changes by at most 25% of its capacity in an hour.
- A unit with a floor whose type has no entry keeps the ramp limit of its table (`maxRamp10`).

### `thermal_derating`

Whether forced outages, air temperature or both reduce thermal units' capacity.

- Default: `"none"`
- Values:
  - `"none"`: every unit's full capacity (`Pmax`) is available in every hour
  - `"outages"`: each unit loses a share of its capacity to forced (unplanned) outages. The share depends on the hour's
    temperature
  - `"ambient"`: a unit's capacity is its winter rating in the cold, and usually falls as the air in its zone or region
    warms
  - `"both"`: the outage rates apply to the capacity at the hour's temperature
- Needs: every value except `"none"` needs [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation) and the
  series `temperature_<YEAR>.csv`; with `overlap_days`, the previous and next years' files too. `"ambient"` and `"both"`
  also need `config/gen/rating_temperatures.csv` and the columns `winter_mw` and `summer_mw` in the thermal unit tables
  ([Inputs](inputs.md)).

Notes:

- In each hour a unit produces at most its available capacity, less its upward reserves. A unit with a floor produces at
  least its floor times the available share.
- It applies to the units of `thermal_config.csv`, `nuclear_config.csv` and `hydrogen_config.csv` and, with modeled
  neighbors, to the neighbors' thermal units.
- With `"outages"` and `"both"`, [`outage_severity`](#outage_severity) sets how much capacity is out. The outage rates
  are those of PJM's generators in 1995 to 2018, by generator type and temperature from -15 to 35 °C (Table 5 of
  [Murphy, Lavin and Apt 2020](https://doi.org/10.1016/j.apenergy.2019.114424)).
- Combined cycles and hydrogen units take the combined-cycle rates; combustion turbines and jet engines the
  combustion-turbine rates; internal combustion units the diesel rates; steam turbines the steam rates; and nuclear
  units the nuclear rates.
- The rates include outages for lack of fuel, so a run that also limits the fuel supply counts some shortages twice.
  They can understate outages in extreme cold.
- The rates leave out the routine loss of capacity in hot air, so `"both"` does not count it twice.
- With `"ambient"` and `"both"`, capacity is the winter rating at and below the winter temperature, `winter_c` in
  `rating_temperatures.csv`. Above it, capacity follows the straight line through the two ratings, which continues past
  the summer temperature, `summer_c`. Neither rating may be above `Pmax`.
- If a unit's summer rating is above its winter rating, its capacity stays at the summer rating in hours hotter than the
  summer temperature.
- A temperature file whose `datetime` column does not hold ACORN's 2019 timestamps, or with a value outside -60 to 60
  °C, stops the run. The log prints the mean and lowest available share of each fleet (New York, ISO-NE, IESO and PJM).
- The [design note](design/options.md) explains how the outage rates are used. `src/model/thermal_ratings.jl` gives the
  details of capacity by temperature.

### `outage_severity`

How much thermal capacity is out of service, where the run models forced outages.

- Default: `0.5`
- Values:
  - a number above 0 and below 1; higher means more capacity out. At `0.5`, each unit loses the average share for its
    type at the hour's temperature. At `0.9`, each fleet loses, in every hour, an amount of capacity that would be
    exceeded one time in ten, which is a stress case and not an expected year
- Needs: [`thermal_derating`](#thermal_derating) `"outages"` or `"both"`; otherwise the run ignores the key, with a
  warning.

Notes:

- The fleets are New York, ISO-NE, IESO and PJM.
- The [design note](design/options.md) explains how the amount is computed.

### `thermal_commitment`

Whether the model decides which thermal units are on (unit commitment).

- Default: `"none"`
- Values:
  - `"none"`: a unit without a floor can run at any output from 0 to its capacity in any hour
  - `"fractional"`: the numbers of units on, started and stopped can be fractions, so commitment adds no integer
    variables
  - `"ny_whole"`: New York's numbers of units are whole, and the neighbors' are fractional
- Needs: `"fractional"` and `"ny_whole"` need [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation).

Notes:

- With commitment, a unit that is on runs between its minimum output and its capacity. It stays on or off for a minimum
  number of hours, ramps within a limit and pays for each start.
- A unit with commitment provides reserves only while on. Quick-start units can also provide them while off.
- Each row of the thermal tables stands for a group of identical units. Their number is the row's capacity divided by
  `unit_mw` for its type and fuel in [`commitment_parameters`](#commitment_parameters), rounded, and at least one.
- Rows under 20 MW, nuclear units and biomass units run without commitment.
- With `"ny_whole"`, each step is a mixed-integer problem, solved to `mip_gap` within `time_limit`. It is then solved
  again with the on/off decisions fixed, to give the prices.
- Both values take longer to solve. For a portfolio with modeled neighbors, with Gurobi on one core, a year takes
  roughly 40 minutes without commitment, roughly 6 hours with `"fractional"` and roughly 15 hours with `"ny_whole"`.
- With [`thermal_derating`](#thermal_derating), the minimum and maximum output of the units that are on shrink with the
  hour's available share of capacity.
- Each step starts from the units that the last step left on, started or stopped. For the first step, the model chooses
  which units were on before it, and none has just started or stopped. [`overlap_days`](#overlap_days) gives a year a
  realistic start.
- Each MWh is priced at the unit's heat rate at full output, even at part load. The objective includes the cost of
  starts, but the CO2 and fuel outputs leave out the fuel that starts burn.
- `commitment.nc` holds the capacity that is on and the capacity that starts in each hour. `commitment_steps.csv` holds
  the solve times of each step ([Outputs](outputs.md)).
- `src/model/thermal_commitment.jl` gives the constraints, which follow the unit commitment in
  [C4.jl](https://github.com/NatLabRockies/C4.jl).

### `commitment_parameters`

The table of unit commitment parameters, by unit type and fuel.

- Default: none: ACORN's table
- Values:
  - `null`: ACORN's own table, `src/data/commitment_parameters.csv`
  - a file name: a CSV file in the run's `config/gen` with the same columns
- Needs: A file is read only with [`thermal_commitment`](#thermal_commitment); otherwise the run ignores the key, with a
  warning.

The table has one row per unit type and fuel:

| Column | Meaning |
|---|---|
| `unit_type`, `fuel` | the `UnitType` and `FuelType` of the thermal tables; `Combined Cycle` and `Hydrogen` for New York's hydrogen units |
| `unit_mw` | the typical size of one unit, in MW |
| `min_output` | the minimum output, as a share of capacity |
| `hours_on`, `hours_off` | the fewest hours a unit stays on and off |
| `ramp` | the most a unit's output changes in an hour, as a share of capacity |
| `quick_start` | `true` for units that can provide reserves while off |
| `start_cost_per_mw` | the cost of a start, in $/MW, without its fuel |
| `start_fuel_mmbtu_per_mw` | the fuel a start burns, in MMBtu/MW, priced at the unit's fuel price |

Notes:

- A unit whose own table has a `Pmin` above 0 keeps that in place of `min_output`.
- A row without values is for units that run without commitment.
- The run stops if a unit of 20 MW or more has a type and fuel that the table lacks.
- `src/data/README.md` gives the sources of ACORN's table.

### `heat_rate_basis`

Whether the unit tables give heat rates at the higher or the lower heating value.

- Default: `"hhv"`
- Values:
  - `"hhv"`: the heat rates are at the higher heating value (HHV), and the run uses them as given
  - `"lhv"`: the heat rates are at the lower heating value (LHV), and the run multiplies each by its fuel's ratio of
    higher to lower heating value

Notes:

- The heat rates, in MMBtu per MWh, are `HeatRateLM_1` and `HeatRateLM_0` of `thermal_config.csv` and of the neighbors'
  `thermal_config.csv`, and `hydrogen_heat_rate` of `hydrogen_config.csv`.
- ACORN's CO2 factors are per MMBtu at the higher heating value, and it takes every fuel price to be per HHV MMBtu too,
  as U.S. fuel prices are quoted.
- Use `"lhv"` for a sensitivity run on inputs whose basis is not stated. Each fuel-burning unit's fuel use, fuel cost
  and CO2 per MWh then rise by its fuel's ratio, in the dispatch and in every output.
- The ratios are 1.108 for natural gas and renewable natural gas, 1.070 for fuel oil and kerosene, 1.054 for coal and
  1.183 for hydrogen.
- A neighbor's unit with a constant cost (`COST_1`), a positive `HeatRateLM_1` and a fuel that has a ratio has its
  `COST_1` multiplied too. Nuclear and biomass units are unchanged.
- With `"lhv"`, the run stops if a fuel has no ratio and is burned by one of New York's thermal units other than
  biomass, or by a neighbor's unit with a `fuel_price_column`.
- The [design note](design/options.md) gives the sources of the ratios and what is known of the inputs' basis.

### `ny_gas_fuel`

The fuel that New York's gas units burn.

- Default: `"gas"`
- Values:
  - `"gas"`: natural gas, at the zone's gas price in `fuel_price_file`
  - `"rng"`: renewable natural gas (biogas upgraded to pipeline quality), at `rng_fuel_price` in every hour
- Needs: `"rng"` needs [`rng_fuel_price`](#rng_fuel_price).

Notes:

- The gas units are those with `FuelType` Natural Gas or NG in `thermal_config.csv`. Their heat rates are the same with
  both fuels.
- With `"rng"`, `zonal.nc`, `unit_summary.csv` and `co2_by_unit.csv` label their fuel `rng` and count their CO2 as
  biogenic: in `co2_biogenic_t`, not in `co2_t`. The factor is EPA's 52.07 kg/MMBtu for biogas.
- New York's hydrogen units keep the fuel that [`hydrogen_fuel`](#hydrogen_fuel) sets, and the neighbors' units keep
  theirs.

### `rng_fuel_price`

The price of renewable natural gas for New York's gas units, in $/MMBtu.

- Default: none
- Values:
  - a positive number; the price is the same in every hour

Notes:

- [`ny_gas_fuel: "rng"`](#ny_gas_fuel) needs it. A run with `ny_gas_fuel: "gas"` ignores it, with a warning.

## Storage and hydro

| Option | Default | What it sets |
|---|---|---|
| [`storage_discharge_cost`](#storage_discharge_cost) | `1.0` | The cost of discharging storage, in $/MWh, standing for wear. |
| [`one_way_storage`](#one_way_storage) | `false` | Whether a storage unit is kept from charging and discharging in the same hour. |
| [`storage_minimum`](#storage_minimum) | `0.0` | The lowest level a storage unit can be discharged to, as a share of its energy capacity. |
| [`hydro_energy_periods`](#hydro_energy_periods) | `false` | Limits large hydro plants by their energy per period instead of hour by hour. |

### `storage_discharge_cost`

The cost of discharging storage, in $/MWh, standing for wear.

- Default: `1.0`
- Values:
  - a number of at least 0

Notes:

- With a positive cost, storage cycles only when the price difference between hours covers it.
- Charging and discharging in the same hour, which wastes energy, then always costs something.
- The run warns at 0 without [`one_way_storage`](#one_way_storage): a unit could then charge and discharge in the same
  hour at no cost.

### `one_way_storage`

Whether a storage unit is kept from charging and discharging in the same hour.

- Default: `false`
- Values:
  - `false`: no such rule; a positive `storage_discharge_cost` makes it unnecessary
  - `true`: an on/off variable per unit and hour allows only one of the two, which makes every step a mixed-integer
    problem

Notes:

- A default run's steps are mixed-integer problems even with `false`, because [`one_way_trade`](#one_way_trade) adds
  on/off variables.

### `storage_minimum`

The lowest level a storage unit can be discharged to, as a share of its energy capacity.

- Default: `0.0`
- Values:
  - a number from 0 to 0.5

Notes:

- It applies to batteries and pumped storage, in New York and in the modeled neighbors.
- The default is the lower limit that a typical grid battery in California is registered with ([design
  note](design/options.md)).
- Every storage unit starts the run half full, so the minimum cannot be above 0.5.

### `hydro_energy_periods`

Limits large hydro plants by their energy per period instead of hour by hour.

- Default: `false`
- Values:
  - `false`: each large hydro unit is limited in each hour by its series
  - `true`: each unit named in `hydro_periods_<YEAR>.csv` can use a set amount of energy in each period of the year, in
    whichever hours are best
- Needs: With `true`: the series `hydro_periods_<YEAR>.csv`, with a `datetime` column and, per unit, the period of each
  hour. For the Niagara and St. Lawrence plants, the year has 48 periods, four to each month.

Notes:

- A unit's energy in a period is its `hydro_<YEAR>.csv` series times its capacity, summed over the period's hours. If a
  period's average output is above the unit's capacity, the capacity is raised to that average.
- A step can use the energy that earlier steps of the period left unused, but not the energy of later steps.
- Whatever is left at the end of a period is spilled.
- `hydro_energy_periods.csv` in the results lists each period's hours and energy.
- With `results_detail: "full"`, `results.nc` holds the reservoirs' levels (`EnergyVariable__HydroReservoir_UC`, in MWh)
  and their spills (`WaterSpillageVariable__HydroReservoir_UC`, per unit of the 100 MW base).
- The [design note](design/options.md) says how each period's energy is spread over the steps.

## Solver and steps

| Option | Default | What it sets |
|---|---|---|
| [`solver`](#solver) | `"gurobi"` | The solver. |
| [`mip_gap`](#mip_gap) | `0.01` | The solver's relative gap for mixed-integer problems. |
| [`time_limit`](#time_limit) | `10000.0` | The solver's time limit for each step, in seconds. |
| [`threads`](#threads) | none: the solver's own choice | The number of threads the solver uses. |
| [`results_cache_mib`](#results_cache_mib) | `128` | The memory that PowerSimulations uses to keep results it has already written, in MiB. |
| [`horizon`](#horizon) | `48` | How many hours ahead each optimization looks. |
| [`interval`](#interval) | `24` | The hours from the start of one optimization to the start of the next. |
| [`start_step`](#start_step) | `1` | The first step to simulate. |
| [`max_steps`](#max_steps) | none: to the end of the year | The most steps to simulate from `start_step`. |
| [`overlap_days`](#overlap_days) | `0` | Days of the previous year simulated first, so that the year starts from a realistic state. |
| [`warm_start`](#warm_start) | `false` | Whether the solver starts each step from the previous step's solution. |
| [`base_power`](#base_power) | `100` | The base power of the system and its generators, in MVA. |

### `solver`

The solver.

- Default: `"gurobi"`
- Values:
  - `"gurobi"`: Gurobi, which needs a license
  - `"highs"`: HiGHS, which needs none

Notes:

- Upper or lower case both work.

### `mip_gap`

The solver's relative gap for mixed-integer problems.

- Default: `0.01`
- Values:
  - a number; the default is 1%

### `time_limit`

The solver's time limit for each step, in seconds.

- Default: `10000.0`
- Values:
  - a number of seconds

### `threads`

The number of threads the solver uses.

- Default: none: the solver's own choice
- Values:
  - a whole number

### `results_cache_mib`

The memory that PowerSimulations uses to keep results it has already written, in MiB.

- Default: `128`
- Values:
  - a whole number of at least 1; PowerSimulations' own default is 1024

Notes:

- It sets how many written results stay in memory so that they can be read back, not how often results are written.

### `horizon`

How many hours ahead each optimization looks.

- Default: `48`
- Values:
  - a whole number of hours, at least `interval`

### `interval`

The hours from the start of one optimization to the start of the next.

- Default: `24`
- Values:
  - a whole number of hours above 0, at most `horizon`

Notes:

- The model keeps the first `interval` hours of each optimization and discards the rest. The later hours are there so
  that decisions in the kept hours account for what comes next (a rolling horizon).

### `start_step`

The first step to simulate.

- Default: `1`
- Values:
  - a whole number, counting steps of `interval` hours from 1 January

### `max_steps`

The most steps to simulate from `start_step`.

- Default: none: to the end of the year
- Values:
  - a whole number

Notes:

- With [`start_step`](#start_step), it selects a part of the year. `"max_steps": 3` runs three days of `test_run`.

### `overlap_days`

Days of the previous year simulated first, so that the year starts from a realistic state.

- Default: `0`
- Values:
  - a whole number n of days, from 0 to 31
- Needs: 24n must be a multiple of `interval` and at least `horizon` - `interval`; otherwise the run stops and says how
  many days it needs. The overlap uses the previous and next years' series in the run's series folder (`<name>_<YEAR -
  1>.csv` and `<name>_<YEAR + 1>.csv`). A year with no series there gives no overlap on its side.

Notes:

- Without it, the outputs do not cover the whole year. With `horizon` 48 and `interval` 24 they cover 364 days and end
  at 30 December 23:00, because 31 December falls only in the last step's look-ahead. With it and the next year's
  series, the last steps look ahead into that year, and the outputs cover the full year, in 365 steps.
- Use it when each year runs on its own, as when years run in parallel.
- The run starts n days before 1 January, on the last n days of the previous year's series. The year then starts from
  the storage levels, the flexible demand still owed and the other states that these warm-up steps leave.
- Every output covers the year's hours only. `timing.json` records the overlap.
- If the folder has none of the previous or next year's seven core series (`hydro`, `wind`, `solar` and the four `load_`
  series), there is no overlap on that side. The run prints a note, and `timing.json` records null for that year.
- The run stops if the folder has some but not all of those series, or lacks that year's file of another series the run
  reads, such as `tie_limits`.
- With `start_step` above 1, the run starts n days before the part of the year it simulates.
- The fuel price file serves every weather year, so the days before 1 January take its December prices and the days
  after 31 December its January prices.
- The [design note](design/options.md) covers `hydro_energy_periods` and flexible demand in the overlap.

### `warm_start`

Whether the solver starts each step from the previous step's solution.

- Default: `false`
- Values:
  - `false`: no starting point is passed
  - `true`: the previous step's solution is the starting point

Notes:

- With HiGHS, `true` made each linear step 5 to 10 times slower in tests.
- Gurobi uses the starting point only in mixed-integer problems. Its effect there has not been measured.

### `base_power`

The base power of the system and its generators, in MVA.

- Default: `100`
- Values:
  - a number above 0

Notes:

- Sienna works in per-unit values of this base. The inputs and outputs are in MW.

## Outputs

| Option | Default | What it sets |
|---|---|---|
| [`price_duals`](#price_duals) | `false` | Whether the run records prices. |
| [`results_detail`](#results_detail) | `"zonal"` | How much of PowerSimulations' own results a run keeps. |
| [`hydrogen_fuel`](#hydrogen_fuel) | `"hydrogen"` | The fuel that the hydrogen units burn, in the CO2 outputs. |
| [`save_system`](#save_system) | `false` | Whether the run saves the system it built, for use outside ACORN. |

### `price_duals`

Whether the run records prices.

- Default: `false`
- Values:
  - `false`: no prices
  - `true`: each zone's hourly price (its locational marginal price, LMP) is added to `zonal.nc`

Notes:

- `true` also writes `ptdf.csv` and `interface_branches.csv`, the tables that turn the limits' shadow prices into prices
  at each bus.
- With `results_detail: "full"`, `scripts/nodal_prices.jl` turns them into hourly prices at each bus.
- [Outputs](outputs.md) says how the prices are computed.

### `results_detail`

How much of PowerSimulations' own results a run keeps.

- Default: `"zonal"`
- Values:
  - `"zonal"`: `zonal.nc`, `unit_summary.csv` and ACORN's CSV files, which every run writes
  - `"full"`: also PowerSimulations' tables, in `results.nc`

Notes:

- `scripts/nodal_prices.jl` needs `results.nc`.
- For a year of a 2040 portfolio, `results.nc` takes about 37 MB.

### `hydrogen_fuel`

The fuel that the hydrogen units burn, in the CO2 outputs.

- Default: `"hydrogen"`
- Values:
  - `"hydrogen"`: hydrogen
  - `"rng"`: renewable natural gas, whose CO2 is counted as biogenic

Notes:

- It applies to New York's hydrogen units and, with modeled neighbors, to the neighbors' units with `FuelType` Hydrogen.
- With `"rng"`, `zonal.nc` labels their fuel `rng`, as `co2_by_unit.csv` does for New York's units. Their CO2 is in
  `co2_biogenic_t`, not in `co2_t`, at EPA's 52.07 kg/MMBtu for biogas.
- The dispatch is the same under both values, except with [`heat_rate_basis: "lhv"`](#heat_rate_basis), which converts
  the units' heat rates at the ratio of the fuel they burn: 1.183 for hydrogen and 1.108 for renewable natural gas.

### `save_system`

Whether the run saves the system it built, for use outside ACORN.

- Default: `false`
- Values:
  - `false`: nothing is saved
  - `true`: the grid as ACORN built it, with its units and hourly series, is saved in the year's folder as a
    PowerSystems.jl `System`

Notes:

- The files are `system.json`, `system_metadata.json` and `system_time_series_storage.h5`, about 36 MB for a year with
  modeled neighbors.
- `PowerSystems.System("system.json")` loads it, for uses such as a resource adequacy study.
- `ACORN.build_system` builds the System without simulating and, with `path`, saves it.
