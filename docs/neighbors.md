# The neighboring systems

New York trades with New England (ISO-NE), PJM, Ontario (IESO) and Hydro-Québec. The option
[`neighbors`](options.md#neighbors) sets how ACORN represents the first three. Under
either value, trade with Hydro-Québec is at a fixed price, or follows an hourly schedule if you give one.

| | `"fixed_price"` (default) | `"modeled"` |
|---|---|---|
| A neighbor is | a seller and buyer at set prices | load, generators and storage on its own buses |
| Its price | `import_prices`, the same in every hour | set by its own units and load |
| Its load can go unserved | no | yes |
| Trade is limited by | a cap per tie | NYISO's limit on each tie and group of ties |
| Extra inputs | none | the neighbors' tables and series |

Use fixed-price trade for a quick run, or when the question is about New York's own system. Use modeled neighbors when
the question depends on what the neighbors can spare, such as a cold spell that covers the whole region.

The modeled neighbors have not been compared with historical flows or prices. [The design note](design/neighbors.md)
records the decisions behind them and their limits.

## Fixed-price trade

Each tie is a row of `config/grid/external_interconnects.csv`: a point on a New York bus that imports at the neighbor's
price in `import_prices` and exports at `export_price`. The model does not represent the neighbor's generation
or load.

The CO2 of the imports is therefore not modeled either, unless
[`import_co2_rates`](options.md#import_co2_rates) gives the neighbor an emission rate.

Exports earn almost nothing by default (0.01 $/MWh), so the model exports only output that New York cannot use. Under
the default `thermal_formulation`, every thermal unit runs at or above its minimum output. When load is below their
combined minimum, exports take the surplus. Any surplus beyond the ties' caps is reported as
`reference_bus_excess_mw`, at a penalty.

The ties and their caps, in MW (negative is export):

| Tie | New York bus (zone) | `external_interconnects.csv` | `tie_limits: "rna2026"` | `"rna2020"` |
|---|---|---|---|---|
| `NEISO` | 37 (F) | -1400 to 1400 | -1400 to 1400 | -1400 to 1400 |
| `IESO` | 54 (A) | -1600 to 1950 | -1800 to 2100 | -1600 to 2000 |
| `PJM` | 66 (C) | -315 to 315 | -200 to 600 | -200 to 600 |
| `PJM` | 67 (C) | -660 to 660 | -300 to 300 | -300 to 300 |
| `PJM` | 75 (G) | -2000 to 2000 | -1000 to 705 | -1000 to 1045 |
| `NEISO_HVDC` | 80 (K) | -530 to 530 | -744 to 734 | -744 to 734 |
| `PJM_HVDC_Neptune` | 79 (K) | -660 to 660 | 0 to 660 | 0 to 660 |
| `PJM_HTP_VFT` | 81 (J) | -1320 to 1320 | -315 to 975 | -315 to 975 |
| `HQ_D` | 48 (D) | -1250 to 1250 | no row | no row |
| `HQ_J` | 81 (J) | -1250 to 1250 | no row | no row |

[`tie_limits`](options.md#tie_limits) picks the caps, which always hold. `"rna2026"` (the default) and `"rna2020"` are
built-in tables of NYISO's tie limits, from its 2026 and 2020 Reliability Needs Assessments. A tie table replaces the
file's caps for every tie but Hydro-Québec's, which keep the file's.

`NEISO_HVDC`, `PJM_HVDC_Neptune` and `PJM_HTP_VFT` stand for the HVDC links of `hvdc_config.csv`, which this mode does
not build.

Three options change the ties' flows:

- a `tie_limits` file name, such as `"tie_limits_{year}.csv"`, gives each tie hourly caps, within the file's caps;
- [`scheduled_ties: true`](options.md#scheduled_ties) fixes a tie's flow to an hourly schedule;
- [`cut_scheduled_exports`](options.md#cut_scheduled_exports) lets the model cut a scheduled export to avoid unserved
  load.

The network ends at New York's border buses. [`neighbor_buses: true`](options.md#neighbor_buses) builds the neighbors'
buses and the lines to them without load or generators there. Those lines then carry only New York's own power, out over
one border line and back over another (loop flow), and three low ratings on border lines limit transfers inside New
York.

## Modeled neighbors

With `"modeled"`, the network includes the neighbors' buses: ISO-NE (21, 29, 35), IESO (100, 102, 103) and PJM as two
regions, `PJM_East` (124, 125) and `PJM_Rest` (132, 134, 138). On these buses the run builds:

| Part | How it is built |
|---|---|
| Load | each region's hourly series, split over its buses by fixed shares and scaled by a factor per month |
| Thermal units | priced by heat rate and a fuel price column, or at a constant cost per MWh |
| Wind and solar | capacity factors times capacity, at 0 $/MWh, as New York's |
| Hydro | capacity factors times capacity, at 3 $/MWh, as New York's large hydro |
| Storage | as New York's batteries, if the run has the table |
| Unserved load | a `Shed_<bus>` unit at each load bus, at `load_shed_penalty` |

The run needs [`shedding: "every_bus"`](options.md#shedding), the default. Only New York's load, wind and solar set the
reserve requirements, and only units at New York's buses provide reserves.

### Ties

Hydro-Québec's two ties stay fixed-price ties, with their caps, hourly caps or schedules as above. The other ties
become lines and links:

- The four links of `config/grid/hvdc_config.csv` (`NPX1385CSC`, `Neptune`, `HTP` and `VFT`) are built, without
  losses.
- Each border line, each link and each group that NYISO limits together takes its limit from the tie table. These are
  hard limits. [`src/data/README.md`](../src/data/README.md) lists them.
- A `tie_limits` file caps only Hydro-Québec's ties. The other ties then take the limits of `"rna2026"`.
- `IF_14` limits the flow between `PJM_East` and `PJM_Rest`: ±10,778 MW in `test_run`.
- [`tie_hurdle`](options.md#tie_hurdle) adds a cost on the net flow between New York and each neighbor.

The run stops if the tie table has no limit for one of the network's border lines or links.

Lines inside a neighbor have no limits. Paths through New York run in parallel with them, so a transfer between two
buses of one neighbor flows partly over New York's border lines, and counts against the tie limits.

To keep that flow small, place each region's generators near its load. Before it builds the model, the run prints the
flow that each border line would carry into New York if the region's thermal units met its mean load, and warns when a
flow exceeds half that line's limit.

### Input files

A run with modeled neighbors reads these files in `runs/<RUN_NAME>/config/neighbors/`, besides those of every run.
Each table has a `region` column: `ISONE`, `PJM_East`, `PJM_Rest` or `IESO`.

| File | One row per | Columns ACORN reads |
|---|---|---|
| `loads.csv` | load bus | `region`, `bus_id`, `share` |
| `monthly_factors.csv` | month, or region and month | `month`, `factor`; optionally `region` and `add_mw` |
| `thermal_config.csv` | thermal unit | those of `config/gen/thermal_config.csv`, with `region` and `fuel_price_column` |
| `renewable_config.csv` | wind or solar unit | `Name`, `bus_id`, `Pmax`, `region`, `kind` |
| `hydro_config.csv` | hydro unit | `Name`, `bus_id`, `Pmax`, `region` |
| `storage_config.csv` (optional) | storage unit | `Name`, `bus_id`, `EndCap`, `EndEnergyCap`, `region` |

Notes on the tables:

- `loads.csv`: each region's shares sum to 1.
- `monthly_factors.csv`: 12 rows for all regions, or 12 for each region of `loads.csv`. `add_mw` adds that many MW to
  the region's load in every hour of the month, split by the buses' shares.
- `thermal_config.csv`: the columns read are `Name`, `bus_id`, `UnitType`, `FuelType`, `Pmax`, `Pmin`, `maxRamp10`,
  `HeatRateLM_1`, `HeatRateLM_0`, `COST_1`, `region` and `fuel_price_column`. The optional `floor_practice` and
  `floor_engineering` are floors for [`output_floor`](options.md#output_floor). With
  [`thermal_derating`](options.md#thermal_derating) `"ambient"` or `"both"`, the columns `winter_mw` and `summer_mw`
  are read too.
- `fuel_price_column` names a column of the run's fuel price file. Leave it empty for a unit with a constant cost of
  `COST_1` $/MWh, such as a nuclear or hydrogen unit.
- A missing `Pmin` is 0. A missing `maxRamp10` gives a ramp limit that does not bind in hourly steps.
- `renewable_config.csv`: `kind` is `wind` or `solar`. A wind row needs `technology` `onshore_wind` or
  `offshore_wind`, or a name with one of the prefixes that [`zonal.nc`](zonal.md) lists.
- `hydro_config.csv`: every row is a dispatchable unit, whatever its `is_small`.

The hourly series are in `time_series/<CLIMATE_SCENARIO>/`, each with a `datetime` column on the 2019 calendar, in
UTC:

| Series | Columns | Unit |
|---|---|---|
| `neighbor_load_<YEAR>.csv` | `ISONE`, `PJM_East`, `PJM_Rest`, `IESO` | MW, at 2019's level of demand; `monthly_factors.csv` scales it |
| `neighbor_ev_<YEAR>.csv`, with `neighbor_ev: true` | the same | MW |
| `neighbor_wind_<YEAR>.csv`, `neighbor_solar_<YEAR>.csv`, `neighbor_hydro_<YEAR>.csv` | one per unit `Name` | capacity factor |

A capacity-factor series is read only if the table has units of that kind.

A bus's load in an hour is the region's load times the bus's share times the month's factor, plus its share of
`add_mw`. Growth added as `add_mw` leaves the load's hourly variation as it is, whereas a factor scales the variation
with the load. EV load ([`neighbor_ev`](options.md#neighbor_ev)) is added without the factor.

[GenXTools.jl](https://github.com/acorn-model/GenXTools.jl) writes the tables from a GenX solution, and
[NYLoadModel.jl](https://github.com/acorn-model/NYLoadModel.jl) the load series. The neighbors' units pay the prices
of the run's fuel price file, which are New York's.

### What stops a run

ACORN stops with an error if:

- a file or column is missing;
- `bus_config.csv` has a zone named `PJM`, in a run with either value of `neighbors`: PJM's buses belong to `PJM_East`
  or `PJM_Rest`;
- a row's region is not one of the four, or its bus is not in `bus_config.csv` or not in the region's zone;
- `loads.csv` lists a bus twice, a share is negative, or a region's shares do not sum to 1;
- `monthly_factors.csv` lacks a month, lists a region that is not a neighbor, has a factor that is not positive, or
  has an `add_mw` that is missing, not finite, or makes a bus's load negative in some hour;
- `neighbor_load_<YEAR>.csv` has a negative load;
- `neighbor_ev_<YEAR>.csv` lacks a region's column or has a missing, non-finite or negative value;
- a thermal row has neither a `fuel_price_column` nor a `COST_1`, or its `fuel_price_column` names no column of the
  fuel price file;
- a renewable row's `kind` is not `wind` or `solar`;
- a table has units in a region that has no rows in `loads.csv`;
- a capacity factor is missing, not finite or negative.

It warns if a capacity factor is above 1, or if a thermal unit's `FuelType` is not in ACORN's list of fuels. The unit's
fuel is then recorded as OTHER.

### Merging units by bus

[`neighbor_renewables: "bus"`](options.md#neighbor_renewables) builds each bus's wind units as one unit, and the same
for its solar and its hydro units, named `<region>_<kind>_<bus>` (`ISONE_wind_21`). The model is smaller, and the
energy available at each bus is unchanged.

A merged wind unit may mix onshore and offshore wind, and a merged solar unit utility-scale and distributed solar.
The outputs report them as the types `wind` and `solar`; a merged hydro unit is `hydro`.

### Outputs

A run with modeled neighbors writes three more files, and adds to others ([Outputs](outputs.md) and
[`zonal.nc`](zonal.md) have the columns):

- `neighbors.csv`: each region's hourly load, generation by technology, storage, unserved load and net exports.
- `neighbor_ties.csv`: the hourly flow into New York on each border line and link.
- `unserved_summary_neighbors.csv`: each region's unserved energy. `unserved_summary.csv` keeps New York's zones only.
- `unserved_by_zone.csv` gains a column per region, and `zone_flows.csv` includes the links' flows.
- `interfaces.csv` includes `IF_14` and the tie limits (`IF_<name>_tie`), with their limits.
- `ties.csv` lists Hydro-Québec's ties only.
- `zonal.nc` and `unit_summary.csv` cover the neighbors' units too. The CO2 and curtailment CSV files cover New
  York's units only.

Keep three things in mind when you read them:

- The objective includes the neighbors' production cost, so it cannot be compared with the objective of a run with
  fixed-price trade.
- A neighbor's fuel and CO2 are counted for units with a fuel price column, and for units with a constant cost and a
  positive heat rate. Nuclear and biomass units' fuel and CO2 are not counted.
- Neighbor pumped storage has no table of its own. It goes in `storage_config.csv`, so ACORN builds it
  like a battery, and `zonal.nc` gives it the type `battery`.

In `neighbors.csv`, each row balances: thermal + wind + solar + hydro + storage discharge - storage charge + unserved
load = load + net export to New York + net export to the other neighbors. The run prints the largest hourly residual.

A batch job's `DONE` file and `batch/collect.py` report New York's unserved energy. `DONE` reports the neighbors'
separately, as `unserved_neighbors_mwh`. `scripts/run_totals.jl` lists New York's imports from each region and its
exports to it, calculated from the hourly net flow between them.
