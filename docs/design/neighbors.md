# Neighbors as load and generators (design)

Status: implemented as the option `"neighbors": "modeled"`, off by default (`"fixed_price"`). The implementation was
tested on synthetic neighbor fleets and on 2 days of a GenX least-cost portfolio. It has not been validated against
historical flows or prices (decision 10).

[The neighboring systems](../neighbors.md) is the user page: the two ways to represent the neighbors, the input files
and the outputs. This note records how the option is built, the decisions behind it, the tests that informed them and
the open questions.

## How the two modes are built

With `"fixed_price"`, each neighbor is one or more `PSY.Source` units, each on a New York bus
(`config/grid/external_interconnects.csv`). A Source imports up to `if_max_mw` at `import_prices[interface]` and
exports up to `-if_min_mw` at `export_price` (`src/FULL_SIMULATION.jl`, the loop after "External interconnects"). It
works like a generator with no ramp limit and no minimum output.

With `"modeled"`, `src/FULL_SIMULATION.jl` and `src/neighbors.jl` build:

| Part | Built as |
|---|---|
| Hydro-Québec | the `HQ` rows of `external_interconnects.csv`, as Sources |
| Tie limits | one interface `IF_<name>_tie` for each `modeled` row of border branches in the tie table |
| PJM_East to PJM_Rest | `IF_14`, on the six branches between their buses |
| Links | each row of `hvdc_config.csv` with a nonzero `status`: a lossless `TwoTerminalGenericHVDCLine` (`HVDCTwoTerminalLossless`) |
| Load | a `StandardLoad` named `load_<bus>` at each bus of `loads.csv` |
| Thermal units | `ThermalStandard`, under the run's `thermal_formulation` |
| Wind and solar | `RenewableDispatch` |
| Hydro | `HydroDispatch`, run-of-river, whatever the row's `is_small` |
| Storage | `EnergyReservoirStorage`, by ACORN's storage builder unchanged |
| Shedding | a `Shed_<bus>` unit at each external load bus |

Details that the table leaves out:

- The tie table is the one `tie_limits` names, or `"rna2026"` when `tie_limits` names a file. Its limits are hard, with
  no slack, as the ratings they replace are: the border branches are built unrated.
- The corridors of a run with fixed-price trade and `neighbor_buses: true` (`IF_<area>_corridor`) are not built.
- A link runs from `from_bus` (external) to `to_bus` (New York). The tie table's limits replace its `Pmin` and `Pmax`.
- `IF_14` is built whenever the external buses are, and its limits stay static with `transmission_ratings:
  "dynamic"`. GenXTools sets it from each GenX solution.
- A missing `maxRamp10` sets a thermal unit's ramp limit to `Pmax` per minute.
- Storage has an efficiency of 0.92 each way and a state of charge between 10% and 100%, starting at 50%. It
  discharges at `storage_discharge_cost`.
- New York's small hydro is subtracted from its zones' load; the neighbors' hydro is all dispatchable.
- The Reg_Up requirement is 5% of New York's load and the Flex_Up requirement 10% of New York's available wind and
  solar.

The tie limits of `"rna2026"`, in MW into New York:

| Interface | Border branches | Limits |
|---|---|---|
| `IF_NEISO_F_tie` | 29-37 | -800 to 800 |
| `IF_NEISO_G_tie` | 35-73 | -800 to 600 |
| `IF_NEISO_tie` | both | -1400 to 1400 |
| `IF_IESO_A_tie` | 54-102, 54-103 | -1650 to 1800 |
| `IF_IESO_D_tie` | 48-100 | -300 to 300 |
| `IF_IESO_tie` | all three | -1800 to 2100 |
| `IF_PJM_66_tie` | 66-134 | -200 to 600 |
| `IF_PJM_67_tie` | 67-138 | -300 to 300 |
| `IF_PJM_75_tie` | 75-124 | -1000 to 705 |

`"rna2020"` differs for `IF_IESO_A_tie` (-1300 to 1700), `IF_IESO_tie` (-1650 to 2000) and `IF_PJM_75_tie` (-1000 to
1045).

In `test_run`, the links' `Pmin` and `Pmax` in `hvdc_config.csv` are NYISO's transfer capabilities, which no run uses:
`NPX1385CSC` at ±530 MW, Neptune and HTP at 0 to 660 MW and VFT at ±315 MW. The tie tables differ from these only for
`NPX1385CSC`, at -744 to 734 MW. The assessments give the 1385 cable 404 MW into New York and 414 MW out, and the
Cross-Sound Cable 330 MW each way.

The transfer capabilities come from two NYISO documents:

- [Technical Bulletin 223](https://www.nyiso.com/documents/20142/2931465/TB-223.pdf) (recertified 2026-09-08) gives
  Neptune (page 1) and HTP (page 2) 660 MW each, for imports to New York only, Linden VFT 315 MW in both directions
  (page 1), and the Cross-Sound Cable 330 MW in both directions (page 1). It does not cover the 1385 cable.
- The [transfer limitations report of 2026-12-15](https://mis.nyiso.com/public/pdf/ttcf/20261215ttcf.pdf) gives the
  1385 Northport-Norwalk cable 200 MW in both directions (`SCH - NPX_1385`, page 3). `NPX1385CSC`'s ±530 MW is the sum
  of the two cables.

The transfer limitations report gives the limits for scheduling. The assessments give those of NYISO's resource
adequacy model, for emergency conditions.

### Merging units by bus

`merge_by_bus` implements `neighbor_renewables: "bus"`. Merging happens in ACORN, not in the series, because the
weights depend on each run's capacities while a climate's `neighbor_*_<year>.csv` series serve every run.

### Outputs

For results written before schema version 3, `scripts/compare_runs.py` takes New York's hydrogen peak from every
thermal unit whose name starts with `Hydrogen_`, so a neighbor hydrogen unit needs a name that starts otherwise. ACORN
reads `FuelType` Hydrogen as its own `hydrogen`, which `hydrogen_fuel: "rng"` counts as renewable natural gas.

## The external buses in a run with fixed-price trade

With `neighbor_buses: true`, the external buses have no load or generators, and the lines between them are unrated
(`IF_14` limits the six between PJM_East and PJM_Rest together). They carry only flow that leaves New York at one
border branch and returns at another.

NYgrid rates the branches to the external buses. The three lowest ratings (29-37 at 200 MW, 66-134 at 315 MW and
48-100 at 450 MW) let that loop flow limit transfers inside New York. Of 1 MW moved from Niagara (bus 55) to New York
City (bus 82), 0.16 MW crosses 66-134 into PJM and 0.04 MW crosses 29-37 into ISO-NE.

In the GenX solution `max23` with 2014 weather, 29-37 was at its rating in 96% of the year's hours and 66-134 in 77%.
On 22 April, Niagara produced 10.5 GWh with the external buses, 14.6 GWh without them and 29.2 GWh with the three
ratings removed. The last lets about 1 GW of loop flow (the mean on 22 April) through PJM and ISO-NE, outside New
York's interfaces.

The border branches of each `interface` form a corridor interface (`IF_NEISO_corridor`, `IF_IESO_corridor`,
`IF_PJM_corridor`), limited to the sum of the limits of that interface's Sources that list border branches. It is
built only with the external buses, where its flow, the net flow into a region with no injections, is always zero.

## Placement of load and generators inside a region

The lines inside each neighbor are unrated, but paths through New York run in parallel with them. From the network's
power transfer distribution factors:

- of 1 MW moved from bus 124 (PJM_East) to bus 138 (PJM_Rest), 0.70 MW passes through New York, entering on 75-124
  (0.34 MW) and 66-134 (0.36 MW) and leaving on 67-138 (limited to 300 MW);
- of 1 MW moved from bus 29 to bus 35 inside ISO-NE, 0.33 MW crosses 29-37 (limited to 800 MW);
- of 1 MW moved from bus 100 to bus 102 inside IESO, 0.40 MW crosses 48-100 (limited to 300 MW).

Where a region's generators are at different buses from its load, the model has to dispatch them so that these flows
stay within the tie table's limits, or shed load in the neighbor, in New York or both.

A 3-day test with PJM as one region used a GenX least-cost portfolio and the first three days of weather year 1983. A
synthetic fleet put 75 of PJM's 77 GW of thermal capacity at buses 132, 134 and 138 while 45% of PJM's load was at bus
124. PJM shed 955 GWh and New York's zones C and A shed 129 GWh; how that shedding splits between PJM and New York may
depend on the solver. With the same fleet split over each region's buses by the load shares, no load was shed.

The check that each run with modeled neighbors prints before it builds the model leaves out the region's wind, solar,
hydro and storage. The branches 54-102 and 54-103 have only a joint limit, so they get no warning. For the first test
fleet the check gave -6593 MW on 75-124 (6593 MW from New York into PJM, where the limit is 1000 MW); for the split
fleet, 0 MW on every branch.

The reverse also holds: a transfer inside New York flows partly through the neighbors, so the ties' limits apply to
that loop flow together with the interchange. With `"modeled"` the neighbors' generators can be redispatched to offset
it, at the difference in their costs, but the limits still apply.

A test with the border branches' ratings, ACORN's tie limits before 1.3, showed this. On 22 April with 2014 weather,
66-134 was at its rating in all 24 hours, both with `"modeled"` and with `"fixed_price"` and the external buses. Its
shadow price averaged 1.7 $/MWh with `"modeled"` and 95 $/MWh with `"fixed_price"`.

With `"modeled"`, 29-37 was at its rating in 21 hours and 48-100 in 13. NYgrid prices each region's generators at that
region's LBMP, so the offset costs it nothing.

## Decisions

1. Each neighbor's load follows the same TGW weather as New York's.
2. Load and fleet go on the existing external buses, placed so that flows split across each neighbor's ties as they did
   historically.
3. The links in `hvdc_config.csv` are built between their external buses and New York's.
4. Neighbor load is scaled by New York's monthly load growth.
5. PJM is split into GenX's two regions, PJM_East (buses 124 and 125) and PJM_Rest (132, 134 and 138). ISO-NE is buses
   21, 29 and 35; IESO is buses 100, 102 and 103. Hydro-Québec stays a Source.
6. Load can go unserved at the external buses, at the same penalty as New York's, and that shedding is reported
   separately from New York's.
7. Neighbor storage is included, because ACORN's storage builder works at the external buses unchanged.
8. EV load does not enter the monthly factors. The monthly factors stand for the growth of the buildings' load, and
   the EV series for the growth in EV charging.
9. A region's load is split across its buses by the shares in `loads.csv`, which ny-energy-transition sets in
   proportion to the buses' tie ratings. Whether flows then split as they did historically (decision 2) has not been
   checked.
10. The validation below is not run yet.
11. The links' limits are those of the tie table (`tie_limits: "rna2026"` by default): NPX1385CSC -744 to 734 MW,
    Neptune and HTP 0 to 660 MW and VFT ±315 MW. A tie table limits each link on its own.
12. The HQ Sources keep a `tie_limits` file's caps, because their imports follow Hydro-Québec's contracts.
13. The ties to ISO-NE, PJM and IESO keep the tie table's limits in every hour, and the model chooses the direction of
    each flow.
14. Until ACORN 1.3, the limits of the ties to ISO-NE, PJM and IESO were the ratings of the border branches in
    `branch_config.csv`, the links' limits in `hvdc_config.csv` and the corridors of `external_interconnects.csv`. ACORN
    1.4 removed the options that kept them (`tie_limits: "static"` and `neighbor_tie_caps: "static"`).
15. With `scheduled_ties: true`, Hydro-Québec's ties follow fixed hourly schedules instead of priced imports
    under hourly caps. The schedule holds even while New York sheds load, unless `cut_scheduled_exports` is `true`.
    `tie_hurdle` has no effect on a schedule.
16. `tie_hurdle` is a cost on the net flow between New York and each neighbor, in either direction.
17. From ACORN 1.3, the ties to ISO-NE, PJM and IESO take NYISO's limits from its 2026 Reliability Needs Assessment by
    default (`tie_limits: "rna2026"`, [`src/data/README.md`](../../src/data/README.md)).

More on four of them:

- Decision 5: Juniata (132) has no tie to New York, so its share of load and capacity is 0. One interface on the six
  branches between the two PJM regions' buses limits the flow from PJM_East to PJM_Rest to the capacity of GenX's line
  between them: 9,980 MW existing plus what the GenX solution builds (798 MW in the least-cost solution and in every MGA
  solution of inputs_p3). The lines inside each region stay unrated.
- Decision 5, the load: NYLoadModel.jl's release data-2026-12-14 gives the two regions' load (PJM's total split by
  PJM_East's share, with no PJM column).
- Decision 13: until ACORN 1.4, `neighbor_tie_caps: "hourly"` could hold the ties within GenX's hourly flows instead.
  GenX's least-cost solution sends power from New York to IESO in nearly every hour. In that solution's
  `tie_limits_2012.csv`, the IESO Source's import cap is 0 in 8570 of 8760 hours, so with those caps New York could
  import from IESO, without slack, in only 190 hours.
- Decision 16, the problem: New York's and the neighbors' shedding have the same penalty, so in an hour when both
  shed, moving 1 MW of shedding from one to the other leaves the objective unchanged. In 28 reference cases with
  modeled neighbors, New York sent IESO a net 3,747 GWh in hours when both shed, while operators cut exports before
  shedding their own load.
- Decision 16, the choice: a higher penalty on New York's side alone would make the neighbors send New York power
  while they shed. The cost on the net flow makes a region that is shedding keep its own power, and it favors no
  region. Power that crosses New York from one neighbor to another pays the cost at both borders. With `price_duals`,
  the prices include the cost.
- Decision 17, the limits: they are hard limits in place of the border branches' ratings in NYgrid's network. NYgrid
  rates 29-37 at 200 MW, where NYISO's limit from ISO-NE into F is 800 MW, and 75-124 at 2000 MW, where NYISO's limit
  from PJM into G is 705 MW.
- Decision 17, their meaning: NYISO sets these limits for emergency conditions in its resource adequacy model; ACORN
  uses them as the limits on each hour's flows. The tables have no rows for Hydro-Québec, and they leave out NYISO's
  statewide limit on the emergency assistance New York can receive from its neighbors together.

## Where the inputs come from

ACORN reads no GenX output. ny-energy-transition writes the neighbors' files:

- Load: NYLoadModel.jl's neural networks for the neighbors (one each for NENG_Rest, IESO and PJM), run on TGW's
  population-weighted temperatures, at the level of the last training year (2019). PJM's total is split between
  PJM_East and PJM_Rest by PJM_East's share of PJM's load, fitted on EIA-930's load by PJM transmission zone.
- EV load (`neighbor_ev: true`): NYLoadModel.jl's `neighbor_ev` gives each region's increase in EFS's
  light-duty-vehicle load from 2018 to the model year, summed over its states, the same in every weather year. IESO
  takes New York's increase per unit of load.
- Temperatures: NYLoadModel.jl's release `inputs-2026-12-22` has the corrected zone temperatures of TGW's historical
  simulation and its four 2020–2059 futures, and its networks are fitted to ERA5 temperatures from that release on.
- Generators: GenX's neighbor zones, aggregated by region, technology and external bus (one row each, `Pmin` 0).
  GenX's PJM_East and PJM_Rest zones are the regions of the same names.
- Fuel prices: each thermal row names a column of the run's fuel price file (`fuel_price_column`). The columns of
  `time_series/fuelPriceWeekly_2023.csv` are New York's prices (`NG_A2E` to `coal_NY`), so neighbor units pay New
  York's fuel prices.
- Wind and solar: capacity factors at EIA-860 plant sites in ISO-NE and PJM and at Ontario's plant sites, scaled to
  GenX's capacity by technology and zone.

The monthly factors are f_m = L̄_run,m / L̄_base,m. L̄_run,m is New York's mean load in month *m* as the run scales it:
the baseline times `load_scaling.base`, plus the ResStock and ComStock components times `load_scaling.res` and
`load_scaling.com`, without EV (decision 8). L̄_base,m is New York's mean baseline load in month *m*. Both are means
over the years of the run's TGW experiment.

ny-energy-transition computes the factors and writes `monthly_factors.csv`. ACORN applies the factor of each hour's
month, without interpolating between months. With a `region` column, the file can give each region its own factors:
GenXTools' `--growth efs` scales New York's growth by each region's growth in an EFS scenario relative to New York's,
and IESO keeps New York's.

## Validation (not done)

In the historical climate (TGW's historical run, 2002-2019, the years NYLoadModel.jl trains on):

- each neighbor's price against NYISO's proxy-bus LBMPs for that neighbor;
- flows on each interface against NYISO's published interface flows, by hour and as monthly means;
- flows and prices against GenX's for the same portfolio.

The first two compare with the system as it was, so they need fleets and fuel prices for those years, while a run
uses one `fuel_price_file` for every weather year.

## Open questions

- Prices: `neighbors.csv` has no price column. A region's price would be the load-weighted mean of its buses' nodal
  prices, from the duals that `price_duals` records; `scripts/nodal_prices.py` has not been checked with load at the
  external buses.
- Link Sources with a `tie_limits` file: whether these Sources should take the tie table's limits is not decided.
  `external_interconnects.csv` gives `PJM_HVDC_Neptune` -660 to 660 MW and `PJM_HTP_VFT` -1320 to 1320 MW. Neptune
  imports only, and HTP and VFT together import up to 975 MW and export up to 315 MW, as the tie tables have them.
- In the least-cost run, the caps for 2012 let the Neptune Source export in 591 hours (up to 660 MW) and the HTP and
  VFT Source import 1230 MW in every hour.
- Neighbor pumped storage has no table of its own: GenXTools writes it into `storage_config.csv` with the batteries,
  so ACORN builds it like a battery and `zonal.nc` types it `battery`.
- The neighbors' CO2 and curtailment are in `zonal.nc` and `unit_summary.csv` only, and their CO2 leaves out biomass.
