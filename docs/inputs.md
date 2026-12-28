# Run inputs

A run reads three things:

- its tables, from `runs/<RUN_NAME>/config/`;
- its options, from `runs/<RUN_NAME>/simulation.json` ([Options](options.md));
- its hourly series, from `time_series/<CLIMATE_SCENARIO>/`.

The repository holds one example of each: `runs/test_run` and the 1983 series in `time_series/historical/`.

## The run folder

| Folder | Tables |
|---|---|
| `config/gen/` | the units: `thermal_config.csv`, `nuclear_config.csv`, `hydrogen_config.csv`, `hydro_config.csv`, `wind_config.csv`, `solar_upv_config.csv`, `solar_dpv_config.csv`, `storage_config.csv`, `pumped_config.csv` |
| `config/grid/` | the network: `bus_config.csv`, `branch_config.csv`, `hvdc_config.csv`, `interfaceflow_limits.csv`, `interfaceflow_mapping.csv`, `external_interconnects.csv` |
| `config/load/` | how each load component is spread over the buses: one `load_<component>_config.csv` each |
| `config/neighbors/` | the modeled neighbors, only with `neighbors: "modeled"` ([Neighbors](neighbors.md)) |

You will rarely need to edit the network tables, except to add a line or a tie.

You can write the unit tables by hand or from the results of any capacity-expansion model. For the GenX model,
[GenXTools.jl](https://github.com/acorn-model/GenXTools.jl) does this: it places the new capacity at buses and writes
the unit tables and the limits.

## Network

The network is the reduced New York network of Cornell's NYgrid model, as nygrid2sienna translated it into Sienna
([Data sources](#data-sources)). Power flows are DC. Lines inside New York have no
rating of their own. Fifteen interfaces limit the flows inside the state: `IF_1` to `IF_13`, `IF_15` and `IF_16`.

With fixed-price trade (the default), the network ends at New York's border buses. The buses of ISO-NE, PJM and IESO
and the lines to them are built only with modeled neighbors or [`neighbor_buses`](options.md#neighbor_buses).
[Neighbors](neighbors.md) describes the limits on the ties.

### Interface tables

Two tables in `config/grid/` define the interfaces:

- `interfaceflow_limits.csv`: each interface's limits in MW, with the zones it crosses. A lower limit of -9999 or an
  upper limit of 9999 stands for no limit: the model applies it as a limit of that size.
- `interfaceflow_mapping.csv`: each interface's lines, with the sign that counts flow in the named direction.

`IF_1` to `IF_12` are nygrid2sienna's interfaces. `IF_1` to `IF_11` are the zonal interfaces from A-B to I-K, and
`IF_12` is E-F and E-G together.

ACORN adds three interfaces:

- `IF_13` is the line from Long Island to New York City (79-82), which nygrid2sienna's network lacks.
- `IF_15` is the lines from I and J into K together.
- `IF_16` is the lines into G from E, F and ISO-NE together.

The ties to ISO-NE, IESO and PJM are not among the interfaces: [`tie_limits`](options.md#tie_limits) sets their limits.

### NYISO's limits

By default ([`interface_limits: "rna2026"`](options.md#interface_limits)), New York's interfaces take NYISO's limits for
2030 to 2034 from its
[2026 Reliability Needs Assessment](https://www.nyiso.com/documents/20142/59749217/2026-RNA-Appendices-Final.pdf/ba8f75b7-0fea-53ee-6308-27db5a1edad0).
Most are in the table of transfer limits in the Appendices' Fig. 13 (page 38). The interfaces that it leaves out come
from the topology for 2030 to 2036 in Fig. 15 (page 40).

The limits are in `src/data/interface_limits_rna2026.csv`, and `test_run`'s `interfaceflow_limits.csv` has the same
ones. Where NYISO gives a summer and a winter limit, the file has the winter limit; the table below gives the summer
limit in parentheses.

| Interface | Zones | NYISO's interface | Reverse limit, MW | Forward limit, MW |
|---|---|---|---|---|
| `IF_1` | A-B | Dysinger East | 2,050 | 2,475 (2,000) |
| `IF_2` | B-C | West Central | 2,900 (2,550) | 2,000 (1,800) |
| `IF_3` | C-E | Volney East | unlimited | 4,975 |
| `IF_4` | D-E | Moses South | 2,200 (1,100) | 3,350 |
| `IF_5` | E-F | Central East | unlimited | 4,125 (3,700) |
| `IF_6` | E-G | Marcy South (Fig. 15) | 1,600 | 2,300 |
| `IF_7` | F-G | Capital-Hudson Valley | unlimited | 4,100 (5,400) |
| `IF_8` | G-H | UPNY-ConEd | unlimited | 7,575 (8,025) |
| `IF_9` | H-I | Millwood South (Fig. 15) | unlimited | 8,450 |
| `IF_10` | I-J | Dunwoodie South (Fig. 15) | unlimited | 4,400 |
| `IF_11` | I-K | Y49/Y50/Y57/Y58 (Fig. 15) | 2,100 | 2,700 |
| `IF_12` | E-F+E-G | Central East and Marcy group | 3,400 | 5,150 (5,650) |
| `IF_13` | K-J | 901/903/Y54 (Fig. 15) | 800 | 1,150 |
| `IF_15` | I-K+J-K | ConEd-LIPA | 3,625 | 3,250 |
| `IF_16` | E-G+F-G+ISONE-G | UPNY-SENY | unlimited | 5,500 (6,400) |

The forward direction runs from the first zone to the second: `IF_13`'s is from Long Island to New York City, and
`IF_15`'s is into Long Island.

NYISO's limits into and out of Long Island for 2030 and later assume that the Long Island public policy transmission
project (Propel NY) is in service. For 2027 to 2029 (Fig. 14, page 39), they are lower:

| Interface | Limits for 2027 to 2029 |
|---|---|
| `IF_11` (Y49/Y50) | 1,293 MW from I to K, 460 MW back |
| `IF_13` (the Jamaica ties) | 505 MW into J, 305 MW into K |
| `IF_15` (ConEd-LIPA) | 1,598 MW into Long Island, 170 MW out |

`IF_16`'s line from ISO-NE into G (35-73) is built only with the neighbors' buses. Without them, `IF_16` limits the
flow into G from E and F. The ISO-NE tie is then at bus 37, in F, so its imports reach G across `IF_16` too.

Two of NYISO's groups are left out:

- LI West (3,800 MW into Long Island and 2,975 MW out) includes the Neptune cable, an HVDC link in ACORN that an
  interface cannot include.
- Dunwoodie South with Y49/Y50 (7,100 MW) is the sum of the limits of `IF_10` and `IF_11` (4,400 and 2,700 MW), so it
  adds no constraint to theirs.

### The interface inside PJM

`IF_14` (`PJM_East-PJM_Rest`) is outside New York. It limits the six lines between the buses of `PJM_East` (124, 125)
and `PJM_Rest` (132, 134, 138) to the transfer capability between the two regions. In `test_run` that is 10,778 MW each
way: 9,980 MW today plus 798 MW that the example's portfolio adds.

`PJM_East` and `PJM_Rest` are zones of `bus_config.csv`. `IF_14` is built only with the neighbors' buses, and its limits
stay static even with `transmission_ratings: "dynamic"`. It is not NYISO's, so neither `"rna2026"` nor `"rna2020"` has
it, and a run keeps its limits from `interfaceflow_limits.csv`.

### HVDC links

The HVDC links in `config/grid/hvdc_config.csv` are built only with modeled neighbors. Their limits come from the tie
table that [`tie_limits`](options.md#tie_limits) names, not from the file's `Pmin` and `Pmax`. In MW, positive into New
York:

| Link | Buses | Limits, MW |
|---|---|---|
| `Neptune` | 124-79 | 0 to 660 |
| `HTP` | 125-81 | 0 to 660 |
| `VFT` (Linden VFT) | 125-81 | -315 to 315 |
| `NPX1385CSC` | 21-80 | -744 to 734 |

`NPX1385CSC` stands for two ties between Connecticut and Long Island, both at bus 80 (Northport) in the network: the
Cross-Sound Cable and the 1385 Northport-Norwalk cable. The run stops if the tie table has no limit for a link.
[`src/data/README.md`](../src/data/README.md) gives the sources, and [the design note](design/neighbors.md) the
values in `test_run`'s file.

## Units and fuel prices

The tables in `config/gen/` hold the fossil-fuel, biomass, nuclear and hydrogen units, hydro, wind, solar, storage and
pumped storage. Wind and solar cost 0 $/MWh, as in NYgrid.

| Units | Cost |
|---|---|
| Fossil-fuel units (`thermal_config.csv`) | heat rate times the weekly fuel price of the unit's zone and fuel |
| Biomass units (`thermal_config.csv`, with `FuelType` Biomass) | the `COST_1` column, in $/MWh |
| Hydrogen units (`hydrogen_config.csv`) | the table's columns for the fuel price and the heat rate |
| Nuclear units (`nuclear_config.csv`) | the `COST_1` column, in $/MWh |

A run stops if a nuclear or biomass unit has no `COST_1`. The model doesn't use the fossil-fuel units' `COST_1`.
`test_run` has no fossil-fuel units, so its CO2 is 0.

In `test_run`, a nuclear unit's cost is the one behind the example's portfolio, a GenX solution for New York's Current
Policy case. It is the uranium price (0.82 $/MMBtu) times the heat rate (10.45 MMBtu/MWh), plus variable operation and
maintenance: 2.47 $/MWh for the existing units and 2.86 $/MWh for new ones. That gives about 11.04 and 11.43 $/MWh.

The fuel prices in `time_series/fuelPriceWeekly_2023.csv` are weekly, in $/MMBtu, with 2019 dates:

- natural gas, for zones A to E, F to I, J and K;
- fuel oils 2 and 6, upstate and downstate;
- coal.

The file is nygrid2sienna's `Data/fuelPriceWeekly_2019.csv` with each natural gas column and the coal column set to
one price for all 53 weeks: 3.5695 to 4.3897 $/MMBtu for natural gas, by zone group, and 2.2 for coal. The source of
those prices is not documented. `src/parsing_utils.jl` assigns the columns to zones and fuels as nygrid2sienna does.

ACORN takes these prices, and the hydrogen units' fuel price, to be per MMBtu at the higher heating value, as U.S.
fuel prices are quoted ([`heat_rate_basis`](options.md#heat_rate_basis)).

## Time series

A run's series are in `time_series/<CLIMATE_SCENARIO>`. You choose the name of a climate scenario's folder, and each
folder holds the series of one climate. The weather behind the series can come from any observed dataset or climate
model.

The examples use the Thermodynamic Global Warming (TGW) climate simulations. Their scenarios are `historical`,
`rcp45cooler`, `rcp45hotter`, `rcp85cooler` and `rcp85hotter`.

Every run reads these files for each weather year:

| File | Contents | Columns |
|---|---|---|
| `wind_<YEAR>.csv`, `solar_<YEAR>.csv`, `hydro_<YEAR>.csv` | capacity factors | one per unit |
| `load_baseline_<YEAR>.csv` | baseline load | one per zone |
| `load_resstock_<YEAR>.csv` | load that heat pumps add in homes | one per zone |
| `load_comstock_<YEAR>.csv` | load that heat pumps add in commercial buildings | one per zone |
| `load_ev_<YEAR>.csv` | EV charging load | one per zone |

Some options read further series:

| File | Option |
|---|---|
| `interface_ratings_<YEAR>.csv`, `line_ratings_<YEAR>.csv` | [`transmission_ratings: "dynamic"`](options.md#transmission_ratings) |
| `tie_limits_<YEAR>.csv` | a [`tie_limits`](options.md#tie_limits) file name |
| `tie_schedule_<YEAR>.csv` | [`scheduled_ties: true`](options.md#scheduled_ties) |
| `hydro_periods_<YEAR>.csv` | [`hydro_energy_periods`](options.md#hydro_energy_periods) |
| `temperature_<YEAR>.csv` | [`thermal_derating`](options.md#thermal_derating) |
| `neighbor_*_<YEAR>.csv` | [`neighbors: "modeled"`](options.md#neighbors) |
| `load_added_<YEAR>.csv` | [`added_loads`](options.md#added_loads), for a load that changes from hour to hour |

Each file starts with a `datetime` column, in UTC on the 2019 calendar. There is no leap day: every file has exactly
8760 rows.

A timestamp marks the start of its hour. The row `2019-07-01 17:00:00` holds the average from 17:00 to 18:00 UTC, which
is noon to 1 p.m. in New York's standard time. Data sets that mark the end of the hour, as many weather and load records
do, need their timestamps moved an hour earlier.

To recover a unit's available generation, multiply its capacity factor by its `Pmax` in the run's `config/gen`
tables. Runs with different capacities can therefore share the series and differ only in `Pmax`.

> [!WARNING]
> The model labels every file in `time_series` with 2019 timestamps, whatever year it holds. A run for the
> year 2000 reads the `_2000.csv` files and labels their hours with 2019 timestamps. With `overlap_days`, the hours
> taken from the previous and next years are labeled with the hours just before and after 2019, and no output holds
> them.

### Load

The load model is the separate package [NYLoadModel.jl](https://github.com/acorn-model/NYLoadModel.jl). It writes the
four load series, and the load tables (`config/load/`) of the baseline, residential and commercial components. It
writes no EV table, so a run keeps its own `load_ev_config.csv`.

What a [`load_scaling`](options.md#load_scaling) multiplier of 1 means depends on how the series were written:

| Component | Series | Multiplier |
|---|---|---|
| `base` | at the load level of the model's last training year (2019 with the commands in its README) | 1.0 keeps that level |
| `res`, `com` | with the electrification level built in | 1.0 |
| `res`, `com` | at full adoption (level 1) | the electrification level |
| `ev` | the charging load of a fleet of vehicles (3 million unless another fleet is given) | a multiple of that fleet: 2 is twice as many vehicles |

NYLoadModel.jl's README gives the commands.

### Ratings

`preprocessing/make_ratings.py` writes `interface_ratings_<YEAR>.csv` and `line_ratings_<YEAR>.csv` from hourly
weather. `uv run python -m preprocessing.make_ratings --help` lists its arguments, and its docstring has examples.

It has a reader for the TGW simulations, `preprocessing/weather/tgw.py`. The option `--source-arg root=<TGW directory>`
gives their directory, which holds one folder per experiment, such as `historical_1980_2019`. Weather from another
product needs a reader of its own: a module with the methods in `preprocessing/weather/base.py`, and a branch for it
in `get_source` (`preprocessing/weather/__init__.py`).

The conductor data in `preprocessing/data/conductor_types.csv` are
`Data/Cablemodel.csv` from ny-clcpa2050.

### Tie limits and schedules

Hourly tie limits (`tie_limits_<YEAR>.csv`) and tie schedules (`tie_schedule_<YEAR>.csv`) are made outside this
repository. If your portfolio comes from GenX, GenXTools' `ties` can write them from the solution's flows.

### Temperatures

`temperature_<YEAR>.csv` has a `datetime` column, then one column each for New York's zones A to K and the regions
ISONE, IESO, `PJM_East` and `PJM_Rest`, in °C. A region's temperature is the population-weighted mean of its zones'. Use
the same temperatures that the load series were made from, so that hot and cold hours match.

[`thermal_derating`](options.md#thermal_derating) `"ambient"` and `"both"` also need two things in `config/gen/`
(GenXTools writes both):

- the columns `summer_mw` and `winter_mw` in the unit tables: a unit's capacity in MW at the summer and winter peaks;
- `rating_temperatures.csv`, with the columns `region`, `summer_c` and `winter_c`: the temperatures in °C at which
  those ratings hold. The regions are New York's zones and, with modeled neighbors, the neighbors' regions.

Form EIA-860 gives both ratings for nearly all generators at U.S. plants of 1 MW or more. Each is the output
demonstrated at the time of the season's peak demand, so it holds at the temperature of the peak hours.

Correct a climate product's temperatures before you use them here or in the load model. The outage rates of
`thermal_derating` were fitted to observed temperatures. NYLoadModel.jl's neural networks were fitted to ERA5
temperatures.

TGW is too cold in winter. From December to February it is 1.8 to 4.5 °C colder than NOAA's nClimGrid-Daily, depending
on the New York zone (2010–2019, averaged over each zone's area).

The scripts of [temperature-correction](https://github.com/acorn-model/temperature-correction) correct a product to the
ERA5 reanalysis by location, day of the year and hour, and keep its warming. NYLoadModel.jl's
[releases](https://github.com/acorn-model/NYLoadModel.jl/releases) hold the corrected zone temperatures of TGW's
historical simulation and its four 2020–2059 futures. The transmission ratings use TGW's own temperatures.

## Data sources

The repository holds the inputs for one run and one weather year: the tables in `runs/test_run/config/`, the 1983
series in `time_series/historical/`, the weekly fuel prices and the conductor table. Series for other weather years
and climates, the weather itself and the hourly tie limits come from outside the repository.

| Input | Source |
|---|---|
| Network, units and load tables | nygrid2sienna |
| 1983 wind, solar, hydro and load series | [`sienna_ny`](https://github.com/britols/sienna_ny), an earlier version of this model |
| Load series for other years | NYLoadModel.jl |
| Weather for ratings and temperatures, in the examples | the TGW simulations |

nygrid2sienna is a translation into Sienna of the [NYgrid](https://github.com/AndersonEnergyLab-Cornell/NYgrid) model
of the Anderson Energy Lab at Cornell. Its README notes that the network does not represent the actual transmission
network. `THIRD_PARTY_NOTICES.md` lists the code and data taken from it and reproduces nygrid2sienna's and NYgrid's
licenses.

For how its 2040 renewable and load profiles were made, nygrid2sienna points to Liu et al., "Heterogeneous
Vulnerability of Zero-Carbon Power Grids under Climate-Technological Changes"
([arXiv:2307.15079](https://arxiv.org/abs/2307.15079)), and to the scripts in
[ny-clcpa2050](https://github.com/AndersonEnergyLab-Cornell/ny-clcpa2050).

The 1983 series use the weather of TGW's historical simulation. The wind and solar capacity factors were computed from
it without bias correction.

NYLoadModel.jl writes the load series from NYISO's historical zonal load, NREL's ResStock and ComStock load profiles,
NREL's EVI-Pro Lite charging profiles, and zonal temperatures that
[acorn-julia](https://github.com/srikrishnan-lab/acorn-julia) computes from the TGW simulations.

The TGW simulations are: Jones, A. D., Rastogi, D., Vahmani, P., Stansfield, A., Reed, K., Thurber, T., Ullrich, P., and
Rice, J. S. (2022). IM3/HyperFACETS Thermodynamic Global Warming (TGW) Simulation Datasets [Data set].
[doi.org/10.57931/1885756](https://doi.org/10.57931/1885756). They are available under the
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) license.
