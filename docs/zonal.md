# Hourly results by zone: `zonal.nc`

`zonal.nc` holds a run's hourly results by zone in one NetCDF file. Every run writes it, beside the other files that
[Outputs](outputs.md) describes. Values are stored as 32-bit floats
(about seven significant digits), compressed.

```python
import xarray as xr
ds = xr.open_dataset("zonal.nc")
ds["generation_mw"].sel(zone="J").to_pandas()                # time x type
ds["generation_mw"].sum("time").to_pandas() / 1e3            # GWh, zone x type
ds["lmp_usd_per_mwh"].to_pandas()                            # time x zone
```

The file's attributes give `schema_version`, `run_name`, `year`, `reference_buses` and `reference_zones`.

## Dimensions

| Dimension | Values |
|---|---|
| `time` | the simulated hours, as 2019 timestamps |
| `zone` | New York's zones with load (A to K), then the other areas of the network, each group sorted |
| `type` | the generation types, below |
| `storage_type` | `battery` and `pumped_hydro` |
| `fuel` | the fuels whose use is counted |
| `reserve` | `Reg_Up` (5% of New York's load, net of distributed solar and small hydro) and `Flex_Up` (10% of its available wind and solar output) |
| `interface` | the transmission interfaces |
| `zone_pair` | each pair of zones joined by a line or link, named `<from>-><to>` |

Notes on the dimensions:

- `zone`: with modeled neighbors, the other areas are the neighbor regions, as `config/neighbors/loads.csv` and
  `bus_config.csv` name them. With `neighbor_buses: true`, they are the
  neighbors' areas, which have no load or units. A unit belongs to the zone of its bus.
- `zone`: the coordinate `zone_in_new_york` is 1 for a New York zone and 0 for the others.
- `storage_type`: `battery` is `storage_config.csv` and the neighbors' storage; `pumped_hydro` is `pumped_config.csv`.
- `fuel`: the `FuelType` labels of `thermal_config.csv`, with NG counted as Natural Gas, and the hydrogen units' fuel,
  `hydrogen`. `ny_gas_fuel: "rng"` and `hydrogen_fuel: "rng"` change those units' label to `rng`.
- `zone_pair`: the coordinates `zone_pair_from` and `zone_pair_to` give the two zones.

## Generation types

Each unit's type comes from the table that builds it. For a thermal unit, in New York's or a neighbor's
`thermal_config.csv`, the first rule that fits sets the type:

| Type | Units |
|---|---|
| `nuclear` | `nuclear_config.csv`; a neighbor's unit with `FuelType` Nuclear or Uranium, or `UnitType` Nuclear |
| `hydrogen` | `hydrogen_config.csv`; a neighbor's unit with `FuelType` Hydrogen |
| `coal` | `FuelType` Coal |
| `gas_oil_steam` | `UnitType` Steam Turbine burning natural gas, renewable natural gas or oil |
| `oil` | any other unit burning oil |
| `gas_cc` | natural gas or renewable natural gas, `UnitType` Combined Cycle |
| `gas_ct` | natural gas or renewable natural gas, `UnitType` Combustion Turbine, Jet Engine or Internal Combustion |
| `other_thermal` | any other thermal unit |

Natural gas is `FuelType` Natural Gas or NG; renewable natural gas is `rng`; oil is Fuel Oil 2, Fuel Oil 6 or
Kerosene.

The other types:

| Type | Units |
|---|---|
| `hydro` | large hydro (the rows of `hydro_config.csv` that are not `is_small`), and the neighbors' hydro |
| `wind_onshore`, `wind_offshore` | New York's wind (`wind_config.csv`) and the neighbors' (`renewable_config.csv`), by technology |
| `solar_upv` | utility-scale solar: `solar_upv_config.csv`, and the neighbors' solar |
| `wind`, `solar` | with `neighbor_renewables: "bus"`, the neighbors' merged wind and solar units |

A wind unit's `technology` sets its type: `onshore_wind` or `offshore_wind`. A unit without a `technology` value gets
its type from the start of its name: `offshorewind_` for offshore wind, `landbasedwind_` or `onshore_wind_turbine_`
for onshore wind. The run stops before the simulation if a unit's `technology` is any other value, or if it has none
and its name starts with none of these prefixes.

`wind` and `solar` come last in the `type` dimension, and only in a run with `neighbor_renewables: "bus"`. A merged
unit may mix onshore and offshore wind, or utility-scale and distributed solar. New York's units keep the types above.

Distributed solar and small hydro are not generation types. ACORN subtracts them from the load, and `zonal.nc` gives
them as `dpv_mw` and `small_hydro_mw`.

## Generation and storage

| Variable | Dimensions | Unit | Meaning |
|---|---|---|---|
| `generation_mw` | time, zone, type | MW | output of the zone's units of each type |
| `available_mw` | time, zone, type | MW | power available to the curtailable types; NaN for the others |
| `curtailed_mw` | time, zone, type | MW | the part of `available_mw` not used |
| `storage_charge_mw` | time, zone, `storage_type` | MW | storage charging |
| `storage_discharge_mw` | time, zone, `storage_type` | MW | storage discharging |
| `storage_energy_mwh` | time, zone, `storage_type` | MWh | energy stored at the end of the hour |

The curtailable types are `hydro`, `wind_onshore`, `wind_offshore`, `solar_upv`, `wind` and `solar`.

## Load

| Variable | Dimensions | Unit | Meaning |
|---|---|---|---|
| `load_gross_mw` | time, zone | MW | the sum of the baseline, residential, commercial and EV load, each scaled by `load_scaling`, and any `added_loads`; for a neighbor region, its load |
| `dpv_mw` | time, zone | MW | distributed solar, subtracted from the zone's load |
| `small_hydro_mw` | time, zone | MW | small hydro, subtracted from the zone's load |
| `behind_meter_curtailed_mw` | time, zone | MW | distributed solar and small hydro lost when they exceed the zone's gross load without `added_loads` |
| `load_mw` | time, zone | MW | the load on the zone's buses, before any of it moves or is cut |
| `flex_deferred_mw` | time, zone | MW | load that flexible demand takes out of the hour |
| `flex_added_mw` | time, zone | MW | load that flexible demand adds in the hour |
| `flex_backlog_mwh` | time, zone | MWh | flexible demand still owed at the end of the hour; negative is load served early |
| `load_cut_mw` | time, zone | MW | load cut by `added_loads` that set `value`; only in runs that have one |
| `load_after_flex_mw` | time, zone | MW | `load_mw` - `flex_deferred_mw` + `flex_added_mw` - `load_cut_mw` |
| `unserved_mw` | time, zone | MW | load shed by the zone's `Shed_` units |
| `reference_bus_unserved_mw` | time | MW | unserved load at the reference bus |
| `reference_bus_excess_mw` | time | MW | excess generation at the reference bus |

The load variables are related:

- `load_mw` = `load_gross_mw` - `dpv_mw` - `small_hydro_mw` + `behind_meter_curtailed_mw`.
- The `flex_` variables include `added_loads` that set `shift_fraction`.
- `flex_deferred_mw` counts load taken out of the hour to serve later, and load that was already served earlier.
- `unserved_mw` is at most `load_after_flex_mw`, since each `Shed_` unit sheds at most its bus's load after flexible
  demand and cuts.
- The reference bus is the file's attribute `reference_buses`, in the zone `reference_zones`. With several separate
  networks, the two variables are sums over their reference buses.

## Flows and trade

| Variable | Dimensions | Unit | Meaning |
|---|---|---|---|
| `flow_mw` | time, `zone_pair` | MW | net flow over the lines and links between two zones, positive from the first to the second |
| `import_mw` | time, zone | MW | flow into the zone |
| `export_mw` | time, zone | MW | flow out of the zone |
| `source_import_mw` | time, zone | MW | imports over the fixed-price ties at the zone's buses |
| `source_export_mw` | time, zone | MW | exports over the fixed-price ties at the zone's buses |

For `import_mw` and `export_mw`, the net flow between the zone and each zone or region it is joined to counts as an
import or an export by its direction. The fixed-price ties' imports and exports at the zone's buses are added.

## Fuel and emissions

| Variable | Dimensions | Unit | Meaning |
|---|---|---|---|
| `co2_t` | time, zone | t | fossil CO2 emitted by the units whose fuel is counted |
| `co2_biogenic_t` | time, zone | t | CO2 from renewable natural gas, which is biogenic and not in `co2_t` |
| `fuel_mmbtu` | time, zone, fuel | MMBtu | fuel burned |

Notes:

- `zonal.nc` holds no CO2 for fixed-price imports. `scripts/co2_attribution.jl` counts it if
  [`import_co2_rates`](options.md#import_co2_rates) gives rates. The neighbor regions' CO2 is available only with
  modeled neighbors.
- Biomass CO2 is not counted. New York's tables hold no biomass units, and ACORN has no factor for the neighbors'.
- Renewable natural gas is the fuel of the neighbors' units with `FuelType` rng; with `hydrogen_fuel: "rng"`, of the
  hydrogen units; and with `ny_gas_fuel: "rng"`, of New York's gas units.
- Its factor is 52.07 kg/MMBtu, the row "Biogas (captured methane)" of 40 CFR 98 subpart C, table C-1. Upgraded
  renewable natural gas is near-pure methane, which we assume this row fits better than pipeline natural gas's 53.06.
- `fuel_mmbtu` is the heat rate times output, plus the no-load fuel in hours with output above 0.000001 MW. It is at
  the higher heating value if [`heat_rate_basis`](options.md#heat_rate_basis) gives the basis of the input heat rates.
- Under `thermal_formulation: "full_load_dispatch"`, fuel and CO2 are counted as the objective counts them: the heat
  rate at full output times output, with no no-load fuel. That holds for these variables, `co2_by_unit.csv`,
  `co2_hourly_by_zone.csv` and `unit_summary.csv`.

## Costs

| Variable | Dimensions | Unit | Meaning |
|---|---|---|---|
| `production_cost_usd` | time, zone, type | $ | fuel cost of fuel-burning units, and variable cost of the others |
| `storage_cost_usd` | time, zone, `storage_type` | $ | storage's discharge times `storage_discharge_cost` |
| `source_cost_usd` | time, zone | $ | import cost of the zone's fixed-price ties, less their export revenue |
| `unserved_cost_usd` | time, zone | $ | cost of the load shed by the zone's `Shed_` units, at `load_shed_penalty` |

`production_cost_usd` is PowerSimulations' production cost (`ProductionCostExpression`). `storage_cost_usd` is
storage's term in the objective, which StorageSystemsSimulations 0.15.1 does not record as a production cost.

## Reserves, interfaces and prices

| Variable | Dimensions | Unit | Meaning |
|---|---|---|---|
| `reserve_provision_mw` | time, zone, reserve | MW | reserve provided by the zone's units |
| `reserve_requirement_mw` | time, reserve | MW | each reserve's requirement |
| `reserve_shortfall_mw` | time, reserve | MW | the part of the requirement not met |
| `interface_slack_up_mw` | time, interface | MW | flow below the interface's lower limit |
| `interface_slack_down_mw` | time, interface | MW | flow above the interface's upper limit |
| `interface_kind` | interface | | `branch` for a `BR_<branch>` interface, `interface` for the others |
| `lmp_usd_per_mwh` | time, zone | $/MWh | the zone's price, with `price_duals` only |
| `system_lambda_usd_per_mwh` | time | $/MWh | the shadow price of the system balance, with `price_duals` only |

A zone's price is the mean of the prices of its buses, weighted by their load before flexible demand moves any. The
mean is unweighted in an hour when the zone has no load. [Outputs](outputs.md) says how a bus's price is computed.

## Energy balance

In each hour, each zone's energy balance is:

```
sum over types of generation_mw + sum over storage types of storage_discharge_mw + import_mw + unserved_mw
    + flex_deferred_mw + load_cut_mw
= load_mw + sum over storage types of storage_charge_mw + export_mw + flex_added_mw
```

For the zone of the reference bus, `reference_bus_unserved_mw` is added on the left and `reference_bus_excess_mw` on
the right.

The run prints the largest hourly residual of any zone and warns if it is above 0.1 MW. Summed from the file's 32-bit
values, the balance holds to about seven significant digits of its largest term.
