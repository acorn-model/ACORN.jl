# Background to the options

This note holds the reasoning, sources and measurements behind some options. [Options](../options.md) says what each
option does and how to set it.

## `branch_flow_limits`

A line with no rating in the network data gets a rating of 99999 MW, which never binds. PowerSimulations still writes
two limit constraints for every such line in every hour, and these held most of the entries of the model's constraint
matrix.

With `"auto"`, the lines are built without flow limits (`StaticBranchUnbounded`). Each line with a rating in the network
data gets an interface of its own, `BR_<branch>`, that limits its flow to that rating (`branch_rating_interfaces` in
`src/network_options.jl`). The interface limits, which sum the lines' flows, still apply.

Parallel circuits rated in the network data get one interface, named after the first circuit. It limits their summed
flow to the lowest of their ratings, as PowerSimulations 0.33.5 limits their merged flow. `test_run` has none.

## `monitored_branches`

`monitored_branch_set` in `src/network_options.jl` picks the monitored lines:

- every line whose flow a constraint other than a 99999 MW limit uses: a line with a rating in the network data, a
  line of an interface (the `BR_` interfaces, `IF_1` to `IF_16`, the `IF_<name>_tie` interfaces and the corridors) and
  a line with an hourly rating;
- every line that joins two zones or regions;
- every circuit in parallel with another.

The other lines, unrated and within one zone or region, stay in the PTDF network and still carry flow. The option
relies on the PTDF network model, the only one ACORN builds.

With no line limits (the default, in which the `BR_` interfaces hold the ratings), the solver gets the same model with
`"limited"` and with `"all"`, and `"limited"` saves only time outside the solver. In a 21-day test of a GenX least-cost
portfolio with modeled neighbors (Gurobi on one thread, every step solved from scratch), a step took 17.4 s instead of
21.9 s: 9.6 s instead of 13.9 s outside the solver, and 7.8 s instead of 8.0 s in it.

With line limits and `price_duals`, `"limited"` also leaves out the shadow prices of the unmonitored lines' limits,
which would be 0.

## `neighbor_buses`

With fixed-price trade, New York buys and sells at its own border, so the buses in ISO-NE, PJM and Ontario have no load
or generators. Building them only adds lines that New York's own power can take. Part of the power sent from Niagara to
New York City then leaves over one border line and comes back over another, and the low ratings on those lines limit how
much can be sent.

The effect can be large, because the network model rates some border lines well below NYISO's limits: 200 MW on the line
29-37, against 800 MW. In a test with one future portfolio and 2014 weather, Niagara produced 10.5 GWh on 22 April with
the neighbors' buses and 14.6 GWh without them. The default is therefore `false`. The
[design note on neighbors](neighbors.md) gives the measurements.

## `tie_limits`

NYISO's 2026 assessment sets Hydro-Québec's imports to 0 in winter because it counts no Hydro-Québec capacity then,
though energy still flows. The tie tables therefore have no rows for Hydro-Québec, and its ties keep their caps in
`external_interconnects.csv`.

## `cut_scheduled_exports`

NYISO's Emergency Operations Manual allows cuts in an alert or major emergency state: exports "may be curtailed [...]
to avoid involuntary load curtailment" in New York. The option differs from the manual in two ways:

- the manual exempts exports served by suppliers that sell New York no capacity, and the option does not;
- the manual does not cover cuts that serve a neighbor's load, and the option allows them.

## `flexible_demand`

The formulation follows GenX's flexible demand. The `res` component is the load that residential heat pumps add
(ResStock), so it takes the State Energy Plan's figures for residential heating.

The defaults come from NYSERDA's State Energy Plan. They are its values for 2040 in the Current Policy case, which are
the same for 2050. Of the EV charging, 20% can move by up to 6 hours, earlier or later. Of the residential heat-pump
load, 10% can move by up to 4 hours.

The plan's shares for 2030 and 2035 are lower, with the same hours. The share for EV charging is 0.125. The share for
residential heating is given as "0.033%". As written, that is a fraction of 0.00033, but it may be a misprint for 0.033.

A bus's flexible load is computed on its load before distributed solar and small hydro are subtracted. The components
at a bus together take out at most the bus's load net of distributed solar and small hydro.

Within a step, the windows are cut at the end of the horizon, so no load is still owed, or served early, at the
horizon's end. Between steps:

- load still owed at the end of a step's interval must be added within `max_delay_hours` hours of the next step's
  start;
- load served early must be taken out within `max_advance_hours` hours of it.

Load deferred late in an interval, whose window reaches past the interval's end, can therefore be added up to
`max_delay_hours` - 1 hours later than its window allows. Load served early can be taken out up to `max_advance_hours`
- 1 hours later.

The cost of moving load is `FLEX_SHIFT_COST`, 0.01 $/MWh, charged on each MWh taken out of its hour, whether it is
served later or was served earlier.

## `output_floor`

[Nuclear output](../nuclear.md) explains the default for New York's nuclear units.

Which floor to use is a modeling choice. The PTDF and the interfaces model the network, so a floor binds only in hours
when a surplus of other supply reaches the unit with no binding constraint between them.

The availability factor in the practice floor is below 1 for refueling outages.

## `thermal_derating`

### The rates

The rates are Table 5 of [Murphy, Lavin and Apt (2020)](https://doi.org/10.1016/j.apenergy.2019.114424), Applied
Energy 262, 114424. They are capacity-weighted rates for PJM's generators in 1995 to 2018, from -15 to 35 °C in 5 °C
steps, with each forced derating counted by the capacity it takes. ACORN interpolates between the steps and holds the
end values outside them.

The rates are shares of nameplate capacity. ACORN applies them to a unit's `Pmax`, or with `"both"` to its
capacity at the hour's temperature. PJM's steam turbines are mostly coal.

They leave out the routine loss of capacity in hot air and warm cooling water, which the generators' outage reports do
not count as deratings. `"ambient"` models the loss in hot air.

### Fuel shortages

The rates include outages for lack of fuel. The models behind the table are from
[Murphy, Sowell and Apt (2019)](https://doi.org/10.1016/j.apenergy.2019.113513), Applied Energy 253, 113513. They are
fitted to all unscheduled outages and deratings in the generators' reports, with no exclusion by cause described. NERC's
reporting instructions give fuel shortages their own cause codes (9130 and 9131).

The 2020 paper attributes gas generators' lower availability in the cold partly to fuel shortages. Neither paper gives
fuel's share of the rates, so it can't be taken out of them. Hydrogen units take the combined-cycle rates, so theirs
include gas generators' fuel shortages too.

The rates can understate outages in extreme cold. The 2019 paper's models underpredict those of the January 2014 polar
vortex, which it attributes to fuel shortages that their inputs, temperature and load, don't capture.

### `outage_severity`

In each hour, the capacity out in each fleet (New York, ISO-NE, IESO, PJM) is a quantile of its distribution.
`outage_severity` sets which one: 0.9 gives the 0.9 quantile. The distribution is approximated as normal, with
generators that fail independently given the temperatures. The capacity out is shared among the fleet's units in
proportion to their rates.

ACORN treats each row of a table as generators of the mean size of PJM's generators of its type: 238 MW for combined
cycles, 68 for combustion turbines, 3.4 for diesel units, 270 for steam turbines and 1,063 for nuclear units. A row with
less capacity than that is one generator. `src/model/thermal_derating.jl` gives the computation.

### Capacity in hot air

New York's reserve margin study also applies temperature curves to gas turbines and combined cycles in addition to
their outage rates (New York State Reliability Council, 2025–2026 Installed Reserve Margin study, Appendices, A.3,
item 10).

## `heat_rate_basis`

### The basis of the inputs

ACORN's CO2 factors are per MMBtu at the higher heating value, as the EPA GHG Emission Factors Hub gives them
(`src/post_process.jl`). The sources of the fuel prices do not state a basis. Neither does GenX's fuel table, the source
of the hydrogen prices in runs built from GenX's portfolios.

GenX's gas and renewable natural gas prices are those of the 2025 New York State Energy Plan's pathways analysis.
NYSERDA's New York State Hydrogen Assessment (April 2025, appendix A.3.1) converts the hydrogen burned for power to mass
at hydrogen's higher heating value, 134.4 kBtu/kg. That suggests, but does not state, a higher heating value basis for
the plan's prices.

The prices taken to be per HHV MMBtu are those of the fuel price file, the hydrogen units' `hydrogen_fuel_price`,
`rng_fuel_price`, and the `COST_1` of the neighbors' hydrogen and renewable natural gas units.

### The ratios

The ratios of higher to lower heating value come from GREET's heating values (Argonne National Laboratory), as the
Hydrogen Analysis Resource Center publishes them
(https://h2tools.org/hyarc/calculator-tools/lower-and-higher-heating-values-fuels, accessed 18 December 2026), with
coal's for electric power production.

| Fuel | Ratio | Source |
|---|---|---|
| Natural gas, renewable natural gas | 1.108 | GREET |
| Fuel Oil 2 (distillate) | 1.070 | GREET |
| Kerosene | 1.070 | conventional diesel's ratio; the table does not list kerosene |
| Fuel Oil 6 (residual oil) | 1.070 | GREET derives its lower heating value with diesel's ratio |
| Coal | 1.054 | GREET |
| Hydrogen | 1.183 | the heating values that `hydrogen_balance` uses, from the Alternative Fuels Data Center, which GREET's table matches |

The hydrogen and renewable natural gas units that GenXTools writes for the neighbors have no `fuel_price_column`:
their `COST_1` is the heat rate times the fuel price, which is why `"lhv"` multiplies it too. Uranium and biomass have
no ratio. `src/model/heat_rate_basis.jl` holds the conversion.

## `storage_minimum`

The default is 0 because that is the lower limit a typical grid battery in California is registered with. The
California ISO's market monitor gives the example of a 100 MW, 4-hour battery with a lower limit of 0 MWh and an upper
limit of 400 MWh ([Department of Market Monitoring,
2026](https://www.caiso.com/documents/2025-special-report-on-battery-storage-oct-28-2026.pdf), section 2.10.2).

Operators can narrow that range by reporting an outage. In 2025 such outages withheld about 3% of the fleet's range on
average, mostly at the top. The 3% doesn't count the limits that operators can add to their daily bids.

The report covers only batteries. Using the same default for pumped storage is an assumption.

A minimum above 0 shortens the time that a unit can run at its rated output. In ACORN, a full 4-hour battery can do so
for 3.7 hours, because its discharge efficiency is 0.92. With a minimum of 0.1, it can do so for 3.3 hours.

## `hydro_energy_periods`

Before the simulation, each period's energy is split across its hours by peak shaving against New York's net load
(load less available wind and utility-scale solar). Each unit is a `HydroTurbine` fed by a `HydroReservoir` whose level
is energy (HydroPowerSimulations' `HydroEnergyModelReservoir`).

Each step's share of a period flows into the reservoir in the step's first hour of that period. A step can therefore
use the energy that earlier steps of the period left unused, but not the energy of later steps. In the last hour of each
period the reservoir empties, and whatever is left is spilled; it spills at no other time.

## `overlap_days`

No step starts after 31 December, since such a step cannot change the year's results. The next year's hours serve only
as the horizon of the year's last steps.

With `start_step` above 1, any of the n days that fall before 1 January come from the previous year's series, or the
run starts on 1 January if the folder has none.

With `hydro_energy_periods`:

- each neighboring year's periods are numbered apart from the year's, so the previous year's last quarter-month does
  not merge with the year's own, and the reservoirs still start the year empty;
- only the year's periods can raise a unit's `Pmax`, and an overlap period whose mean is above `Pmax` has its energy cut
  to `Pmax` in each of its hours.

Each flexible demand device's capacity and each `Shed_` unit's size are the largest values over the overlap's hours and
the year's.

## `warm_start`

Gurobi uses the start values (its `Start` attribute) only in mixed-integer problems.

## `results_cache_mib`

PowerSimulations' results cache is the memory that keeps results already written to the run's results file so that they
can be read back. ACORN's default is 128 MiB; PowerSimulations' own is 1024.
