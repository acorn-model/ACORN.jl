# Analysis scripts

These scripts and functions read a year's results folder after a run. None of them reruns the model, and the files they
write are not part of the results schema. [Outputs](outputs.md) and [`zonal.nc`](zonal.md) describe the files they read.

| Script | What it gives |
|---|---|
| `scripts/plot_zone_flows.jl` | a plot of a week of flows between zones |
| `scripts/run_totals.jl` | totals of one or more runs, side by side |
| `scripts/compare_results.jl` | the change in each total between two runs or two batches |
| `scripts/shedding_events.jl` | the days on which each zone sheds load, for one or more runs |
| `scripts/zone_pockets.jl` | the groups of zones that transmission limits cut off from each other, for one or more runs |
| `scripts/co2_attribution.jl` | the emissions from making the electricity New York uses, imports included |
| `scripts/hydrogen_balance.jl` | hydrogen from curtailed wind and solar against hydrogen burned |
| `scripts/transmission_security_margin.jl` | New York City's hourly transmission security margin |
| `scripts/price_summary.jl` | each zone's prices without the hours in which a penalty sets them |
| `scripts/nodal_prices.jl` | hourly prices at each bus; needs `price_duals` and `results_detail: "full"` |

Each script's docstring or header gives its usage. The Julia scripts below run as
`julia --project=. scripts/<script>.jl <year folder> ...`. `run_totals.jl`, `compare_results.jl`,
`shedding_events.jl` and `zone_pockets.jl` print their tables and write them to a file with `--out`; the others write beside the year's
`zonal.nc`. `plot_zone_flows.jl` runs with `--project=docs` and writes to the current folder unless `--out` gives a path.

## Totals of a run

`scripts/run_totals.jl` prints the totals of one or more runs, with a column for each:

```
julia --project=. scripts/run_totals.jl base=<year folder> storage=<year folder>
```

The name before `=` heads the run's column. Without a name, the column has the folder's path. `--out <file.csv>` also
writes the table.

In Julia, `ACORN.run_totals("base" => dir_a, "storage" => dir_b)` returns the same table: the columns `quantity` and
`item`, then one for each run. The runs can cover different hours or years.

| Quantity | Items |
|---|---|
| `unserved_mwh` | load shed in New York's zones together (`NY`), each zone and each modeled neighbor; unserved load at the `reference bus`, which `NY` leaves out |
| `excess_mwh` | generation beyond load at the reference bus |
| `shedding_hours` | the hours in which New York, each zone and each modeled neighbor shed more than 0.01 MW |
| `peak_shed_mw` | the most load that each of them sheds in an hour |
| `net_import_mwh` | New York's net imports from each modeled neighbor, and from all the fixed-price ties together (`Sources`) |
| `import_mwh`, `export_mwh` | the same trade by direction, with each fixed-price tie on its own row |
| `generation_mwh` | New York's generation by type |
| `hydrogen_mwh` | generation of New York's hydrogen units, by zone |
| `hydrogen_peak_mw` | the most that New York's hydrogen units together generate in an hour |
| `co2_t`, `co2_biogenic_t` | New York's fossil and biogenic CO2 |
| `curtailed_share` | the fraction of New York's available energy that is curtailed, for `wind`, `solar_upv`, `hydro` and `behind_meter` (distributed solar and small hydro) |
| `run` | the number of steps, the number not solved to optimality, the objective summed over steps ($) and the seconds to simulate |

Reading the table:

- A run with `shedding: "reference_bus"` has all its unserved load in the item `reference bus`, and none in a zone.
- Imports from a modeled neighbor are the hourly net flow over all its lines and links, in the hours when that flow is
  into New York. Exports are the net flow in the other hours.
- Each step's objective covers its whole `horizon`. With a `horizon` of 48 hours and an `interval` of 24, most hours
  count twice in the sum, which is not the year's cost.
- For an item that a run does not have, its trade, generation and hydrogen are 0, and any other value is NaN.
- The script leaves out the items that are 0 in every run.

## Comparing two runs

`ACORN.compare_results(<year folder a>, <year folder b>)` compares two runs of the same hours. It returns the rows of
`run_totals`, with the runs' values in `a` and `b` and the difference, `b` less `a`, in `change`. It adds
`limit_mw`, `hours_at_limit` and `shedding_hours_at_limit` for each interface limit
([Interface limits during shedding](#interface-limits-during-shedding)).

Reading the table:

- For an item that only one run has, the other's trade, generation, hydrogen and hours at a limit are 0, and any other
  value is NaN.
- A lower limit is negative, so a negative `change` in it means a looser limit.
- The function does not compare the runs' options or input tables, so check those before naming a cause.
- It warns when the two runs simulate different years, since every run's hours are stamped 2019.

`julia --project=. scripts/compare_results.jl [--out <file.csv>] <results a> <results b>` prints this table without
the items that are 0 in both runs.

Given two folders that hold year folders, such as two batches, the script compares the years that both have at the
same path. It prints the averages, each over the pairs of year folders in which either run has the item, and how many
folders had no match. If any year folder in a batch has a `DONE` file, it uses only that batch's folders that have
one.

`--out` writes the table for every pair of year folders, before averaging, with the path in the column `run`.

## Shedding events

`scripts/shedding_events.jl` lists the days on which each of New York's zones sheds load. It takes one or more runs, as
`run_totals.jl` does. It prints the energy each run sheds by zone and day, then the number of shedding hours that each
pair of runs has in common.

`ACORN.shedding_events(<year folder>)` returns a row for each zone and day with unserved load. An event is one zone's
shedding on one day, so shedding that runs past midnight counts as two. It lists New York's zones by default;
`zones=["ISONE"]` lists that modeled neighbor's days instead.

| Column | Meaning |
|---|---|
| `zone`, `day` | the zone, and the date in New York's standard time |
| `hours` | hours in which the zone sheds more than 0.01 MW |
| `mwh`, `peak_mw` | the energy shed that day, and the most in an hour |
| `first_hour`, `last_hour` | the first and last of those hours, 0 to 23 |

The results' times are in UTC, five hours ahead of New York's standard time, and in 2019 whatever the weather year. The
first five hours of a full year therefore fall on December 31, 2018.

The function does not list unserved load at the reference bus.

## Interface limits during shedding

`ACORN.limits_in_shedding(<year folder>)` counts, for each interface and each of its two directions, the hours the
flow is at the limit, and how many of those are hours in which New York sheds load. With `zones=["A", "B", "C"]`, it
counts the shedding of those zones only.

The run needs `shedding: "every_bus"`, the default. With `"reference_bus"`, unserved load is at the reference bus,
which the function does not count; it warns when there is any.

| Column | Meaning |
|---|---|
| `interface` | the interface, line, link or fixed-price tie |
| `zone_pairs` | the zones its lines join, in its direction (`E-F+E-G`); for a tie, its zone |
| `side` | `upper` for flow in that direction, `lower` for flow against it; imports are `upper` |
| `mean_limit_mw` | the limit, averaged over the hours that have one; negative for `lower` |
| `hours_at_limit` | hours the flow is within 1 MW of the limit, or past it |
| `shedding_hours` | hours in which the zones shed more than 0.01 MW, the same in every row |
| `shedding_hours_at_limit` | hours at the limit in which the zones shed load |
| `shed_mwh_at_limit` | the energy the zones shed in those hours |
| `share_of_shed_mwh` | its share of all the energy they shed; NaN when they shed none |

Notes on the rows:

- After the interfaces of `interfaces.csv`, the function lists limits on imports: each link to a modeled neighbor and
  each rated line, at the rating in `neighbor_ties.csv`, and each fixed-price tie, at its import cap in `ties.csv`.
- The lines to modeled neighbors have no ratings of their own; their limits are the `IF_<name>_tie` interfaces.
- A line that `interfaces.csv` limits as `BR_<branch>` is listed under both names.
- A fixed-price tie is at its cap in any hour when the cap is 0, and in every hour when it has a schedule.
- `zone_pairs` is empty for the interfaces of a run without `price_duals`.
- A side with no limit has no row. The exception is `transmission_ratings: "dynamic"`: an unlimited side then has a
  row, because the hourly ratios scale the 9999 MW that stands for no limit.

An interface can be at its limit during shedding without causing it: when all of New York is short, a higher limit
may only move the shedding to another zone.

In a run with `price_duals`, compare the prices (`lmp_usd_per_mwh` in `zonal.nc`) of the zones at the interface's two
ends. Equal prices mean that a slightly higher limit would not have lowered the cost. Different prices mean that
something separates the zones, but it may be another limit, such as that of an overlapping interface, or `tie_hurdle`
at a border.

## Plot of the flows between zones

`scripts/plot_zone_flows.jl` draws a heatmap of the hourly net flow between zones for one week. It has a row for each pair
of New York's zones, or zone and neighbor, that lines join. Positive flow runs from the first to the second. A second
panel shows the unserved load when there is any in those hours.

```
julia --project=docs scripts/plot_zone_flows.jl <year folder>
```

It runs in the documentation's environment, `docs/`, which has CairoMakie. The script's header says how to install the
environment's packages.

| Option | Default | Meaning |
|---|---|---|
| `--start` | centers the plot on the hour of New York's highest load | the first day, as `yyyy-mm-dd`; the results carry 2019 dates whatever the weather year |
| `--days` | 7 | the number of days |
| `--out` | `zone_flows.png` | the file; its ending sets the format: `.png`, `.pdf` or `.svg` |

## Zones cut off by limits

`scripts/zone_pockets.jl` shows which of New York's zones transmission limits cut off from each other, and for how many
hours. It takes one or more runs, as `run_totals.jl` does:

```
julia --project=. scripts/zone_pockets.jl --run runs/<run> <year folder>
```

Two zones are connected in an hour when a line joins them that is below its rating and belongs to no interface at its
limit, or when a chain of such lines does. When the zones split, each group of connected zones is a pocket, including
the largest.

The script prints the most common ways the zones split, such as `AB | CDEFGHIJK`. For each pocket, it prints the hours
importing and exporting, how many of them are hours in which New York sheds load, and the mean net import.

`--run` names the run's folder, whose `config/` lists each interface's lines. It applies to every year folder given.
Runs with `price_duals` don't need it, because their results list the lines.

`ACORN.zone_pockets("<year folder>"; run_dir="runs/<run>")` returns a row for each pocket in each hour in which the
zones split, and `ACORN.zone_pocket_summary` counts the hours. `--out <file.csv>` writes the rows, with the run's label
in a first column, `run`.

| Column | Meaning |
|---|---|
| `time` | the hour, in UTC |
| `zones` | the pocket's zones, such as `AB` |
| `net_import_mw` | the net flow into the pocket from New York's other zones; negative when it exports |
| `ny_sheds` | whether any of New York's zones sheds load in that hour; always false with `shedding: "reference_bus"` |

Notes on the pockets:

- A flow within 1 MW of a limit, or past it, is at the limit.
- The lines to the neighbors are left out. Paths through them join the two sides of most interfaces, but power cannot
  be sent over such a path at will: it divides among parallel paths by their impedance.
- A line with hourly ratings is compared with its fixed rating, because the results don't hold the hourly ones.
- A limit that is reached cuts a line whether or not it changes the prices, so two pockets can have the same price.

## Prices at each bus

`zonal.nc` has each zone's price. `scripts/nodal_prices.jl <year folder> ...` computes the price at every bus with
`ACORN.nodal_prices` and writes `nodal_prices.csv`, rounded to three decimals. It prints the mean of each zone's lowest
and highest bus price. The run needs `price_duals: true` and `results_detail: "full"`.

| Column | Meaning |
|---|---|
| `DateTime` | the hour, in UTC |
| `bus`, `zone` | the bus's number, and its zone or modeled neighbor |
| `lmp` | the price, in $/MWh |

For a run whose `base_power` is not 100, give it with `--base-power`. The script stops if a zone's price in `zonal.nc`
is outside the range of its buses' prices, which happens when the base power is wrong.

[Outputs](outputs.md#prices) says how the prices are computed.

## Prices without penalty hours

`scripts/price_summary.jl <year folder> ...` reads the `zonal.nc` of a run made with `price_duals` and writes
`price_summary.csv`: each zone's prices by month and for the year, without the hours in which a penalty may set them.
With `--hours` it also writes `penalty_hours.csv`. The functions are `ACORN.price_summary` and `ACORN.penalty_hours`.

A price set by shedding or by a penalty for exceeding a limit is not a market price. While a `Shed_` unit sheds load,
the price at its bus is `load_shed_penalty`, and the penalty raises the prices of other buses too.

A penalty also raises prices in hours when none is in use. Storage and flexible demand link the hours of one
optimization, which looks `horizon` hours ahead, so a penalty in one hour enters the prices of the others.

An hour is flagged when either of these holds:

- a penalty is in use: New York's shedding, the modeled neighbors' shedding, the flow beyond the interfaces' limits or
  the shortfall or excess at the reference bus is above 0.01 MW;
- a zone's price, in New York or a modeled neighbor, is above the threshold, 1,000 $/MWh by default.

The default, 1,000 $/MWh, equals both PowerSimulations' penalty on a reserve shortfall with `base_power` 100 and FERC
Order No. 831's (2016) cap on offers whose costs are not verified. [The design note](design/outputs.md) gives the tests
behind it.

The flagging has limits:

- A price above the threshold comes from a penalty or from congestion, which can raise a bus's price above every
  unit's cost. The test cannot tell the two apart, so it also flags an hour whose price congestion alone raised.
- The script warns when a run has a unit type whose cost per MWh in some hour exceeds the threshold. The cost is an
  average over a zone's units of the type, so the warning can miss a costlier unit.
- The threshold and the cap act on high prices only. A price that a penalty pushed below zero in an hour without a
  penalty in use is kept.
- The script counts the hours with a reserve shortfall, but a shortfall alone does not flag an hour.

| Option | Default | Meaning |
|---|---|---|
| `--threshold` | 1000 | the price, in $/MWh, above which an hour is flagged; `inf` flags by penalties alone |
| `--cap` | 1000 | the price, in $/MWh, at which each zone's price is capped for the capped column; `none` leaves it NaN |
| `--exclude-reserve-shortfall` | off | leave the hours with a reserve shortfall out of the prices too |
| `--hours` | off | also write `penalty_hours.csv` |

### `price_summary.csv`

One row per zone and period. The zones are those of `zonal.nc`, the modeled neighbors included, then "NY". The
periods are each month, by the 2019 timestamps in `zonal.nc` (UTC), then the year.

| Column | Meaning |
|---|---|
| `zone`, `period` | the zone or "NY"; the month ("Jan" to "Dec") or "year" |
| `hours`, `flagged_hours`, `reserve_shortfall_hours` | the period's hours, and those flagged or with a reserve shortfall |
| `mean_usd_per_mwh` | the mean price over the hours that are kept |
| `load_weighted_usd_per_mwh` | the load-weighted mean over the hours that are kept |
| `max_usd_per_mwh` | the highest price over the hours that are kept |
| `raw_load_weighted_usd_per_mwh` | the load-weighted mean over all the period's hours, with the prices as the run wrote them |
| `capped_load_weighted_usd_per_mwh` | the same with each zone's price capped at `--cap`, for costs or revenues that need every hour |

The hours that are kept are those not flagged and, with `--exclude-reserve-shortfall`, without a reserve shortfall.

How the means are weighted:

- The prices are `lmp_usd_per_mwh`. The means over hours are weighted by `load_after_flex_mw`.
- New York's price in an hour is the mean of its zones' prices weighted by their loads, or the unweighted mean in an
  hour when they have no load. Its weight is their summed load.
- The weights include load that is shed, so the means over all hours count shed load as if it were consumed.
- A mean is NaN when no hour is kept or the weights sum to 0. Months the run did not simulate have counts of 0 and
  NaN prices.

### `penalty_hours.csv`

One row per hour:

| Column | Meaning |
|---|---|
| `time` | the hour, by the timestamps in `zonal.nc` |
| `ny_unserved_mw`, `neighbor_unserved_mw` | load shed in New York's zones and in the modeled neighbors' |
| `interface_slack_mw` | `interface_slack_up_mw` plus `interface_slack_down_mw`, summed over the interfaces |
| `reference_slack_mw` | `reference_bus_unserved_mw` plus `reference_bus_excess_mw` |
| `reserve_shortfall_mw` | `reserve_shortfall_mw` summed over the reserves |
| `max_lmp_usd_per_mwh` | the highest zonal price |
| `penalty_in_use`, `above_threshold`, `reserve_shortfall` | whether each holds in the hour |
| `flagged` | whether the hour is flagged: a penalty in use, or a price above the threshold |

For each year folder, the script prints the number of flagged hours and New York's load-weighted price for the year
three ways: without the flagged hours, over all hours as written, and capped.

## Emissions of New York's consumption

`scripts/co2_attribution.jl <year folder> ...` reads a year's `zonal.nc` and `ties.csv` and writes `co2_summary.csv`,
`co2_hourly.csv` and `co2_accounting.csv`. They split the emissions embodied in New York's consumption between New
York's own units and its imports, follow what New York's exports carry away, and give New York's emissions under
several accounting conventions.

| Option | Default | Meaning |
|---|---|---|
| `--import-co2-rates` | the run's [`import_co2_rates`](options.md#import_co2_rates) | the CO2 rates of fixed-price imports in t/MWh, as in `PJM=0.4,HQ=0` |
| `--upstream` | none | a CSV of upstream emission factors by fuel |

### Emissions of imports

How the script finds the emissions of an import depends on how the run represents the neighbor:

- **Modeled neighbors:** an import carries the emissions per MWh of the neighbor's own units in that hour.
- **Fixed-price trade:** the model has no units behind the tie. You can give each neighbor a CO2 rate, with the option
  `import_co2_rates` or `--import-co2-rates`. The same rate applies in every hour.

Without a rate, the emissions of a neighbor's fixed-price imports are not modeled, and the tables show that:

- the columns for the emissions of its imports are blank, where a rate of 0 would give 0;
- New York's totals leave these emissions out, so they equal the totals with a rate of 0;
- `import_without_co2_rate_mwh` gives the energy they came with.

A rate covers fossil CO2 only. The other five components of fixed-price imports are never modeled, and the totals leave
them out.

`--import-co2-rates` replaces all of the run's own rates, which `timing.json` records. The script stops if it names a
neighbor without fixed-price ties, such as PJM in a run with modeled neighbors.

### Components

The attribution carries six physical components, each in tonnes of its gas:

| Component | Emissions |
|---|---|
| `fossil_co2` | stack CO2, `co2_t` |
| `biogenic_co2` | biogenic stack CO2, `co2_biogenic_t` (0 in results without it) |
| `ch4`, `n2o` | stack CH4 and N2O: `fuel_mmbtu` times the factors of 40 CFR 98 subpart C, table C-2 |
| `upstream_co2`, `upstream_ch4` | CO2 and CH4 emitted before the stack: `fuel_mmbtu` times the `--upstream` factors |

The factors for CH4 and N2O:

- Coal's stack CH4 is 1.0e-3 kg/MMBtu, the value that table C-2's note allows for coal burned in the IPCC "Energy
  Industry" category, to which power plants belong.
- Renewable natural gas (`rng`) takes the table's row for gaseous biomass fuels, 3.2e-3 kg CH4 and 6.3e-4 kg N2O per
  MMBtu. Upgraded renewable natural gas is near-pure methane, which we assume EPA's biomass-gas rows fit better than
  those of pipeline natural gas.
- ACORN has no CH4 or N2O factor for hydrogen and counts none.

An `--upstream` file has the columns `fuel`, `co2_kg_per_mmbtu` and `ch4_kg_per_mmbtu`, one row per fuel, with the
factors per MMBtu at the higher heating value, as `fuel_mmbtu` is. Each fuel must be one that ACORN names: `Natural
Gas`, `Fuel Oil 2`, `Fuel Oil 6`, `Kerosene`, `Coal`, `hydrogen` or `rng`.

Each factor must be a number of at least 0. A fuel that the run does not burn gets a warning. Without the file, the
upstream components are 0.

Modeled neighbors' fuel goes through the same factors, so their imports carry their own CH4, N2O and upstream
emissions. Every accounting convention is a weighted sum of the components.

### Conventions

A convention sets:

- a `scope`: `production` (New York's units only: source-based, as the Regional Greenhouse Gas Initiative (RGGI) counts
  emissions) or `consumption` (New York's served load, imports included);
- a `gwp_horizon` of 20 or 100 years;
- whether biogenic CO2 (`biogenic_co2`), upstream emissions (`upstream`) and CH4 and N2O (`ch4_n2o`) count.

Its CO2e weights fossil CO2 by 1, biogenic and upstream CO2 by 1 or 0, and CH4 and N2O by their global warming
potentials or 0. Upstream CH4 counts only when both `upstream` and `ch4_n2o` are true.

The potentials are IPCC AR5's (table 8.7): CH4 84 and N2O 264 over 20 years, and CH4 28 and N2O 265 over 100 years.
6 NYCRR Part 496 uses the 20-year values.

| Convention | Scope | GWP horizon | Biogenic CO2 | Upstream | CH4 and N2O |
|---|---|---|---|---|---|
| `study` | consumption | 100 | yes | no | yes |
| `clcpa_2026` | consumption | 100 | no | no | yes |
| `clcpa_2019` | consumption | 20 | yes | yes | yes |
| `clcpa_2019_net` | consumption | 20 | no | yes | yes |
| `co2_stack` | consumption | 100 | no | no | no |
| `source_based` | production | 100 | no | no | no |

New York's climate law, the Climate Leadership and Community Protection Act (CLCPA), sets the state's limits. The
Department of Environmental Conservation (DEC) counts emissions under its rule, 6 NYCRR Part 496. ECL is the
Environmental Conservation Law. The conventions follow them:

- Under the CLCPA of 2019, 6 NYCRR Part 496 and DEC's inventory count biogenic CO2 in the gross total, to which the
  2030 and 2050 limits apply, and leave it out of the net total. `clcpa_2019` is the gross total and
  `clcpa_2019_net` the net one. Both use the 20-year GWP and upstream emissions, which count only when `--upstream`
  gives factors.
- The 2026 amendments (signed 26 May 2026) moved New York to a 100-year GWP, left out the out-of-state upstream
  emissions of imported fossil fuels, and have biogenic CO2 reported separately (ECL 75-0105(2)(f)). `clcpa_2026`
  therefore leaves biogenic CO2 out.
- The model cannot split upstream emissions between New York and other states, so `clcpa_2026` counts none.
- Whether DEC counts the fuel cycle of imported electricity under ECL 75-0101(13) as amended is not settled here.
- `study` counts biogenic CO2 at the 100-year GWP.

A new convention is one more line in `DEFAULT_CONVENTIONS` (`src/regional_co2_results.jl`), or a vector of
`ACORN.Convention`s passed to `ACORN.co2_accounting` as `conventions`.

### `co2_accounting.csv`

One row per convention, in the order of the conventions. The script prints the first, `study`.

| Columns | Meaning |
|---|---|
| `convention`, `scope`, `gwp_horizon`, `biogenic_co2`, `upstream`, `ch4_n2o` | the convention |
| `upstream_factors` | the upstream factors used, `<fuel>=<kg CO2>,<kg CH4>` per MMBtu, or "none" |
| `import_co2_rates` | the rates used for fixed-price imports, `<neighbor>=<t/MWh>`, or "none" |
| `import_without_co2_rate_mwh` | the fixed-price imports without a rate, whose emissions the totals leave out |
| `co2e_t` | its total over the hours, in t CO2e: production or consumption, by its scope |
| `external_co2e_t`, `external_share` | the partners' part of `co2e_t`, in tonnes and as a fraction (0 with scope `production`) |
| `ny_production_co2e_t` | New York's production, with the convention's weights whatever its scope |
| `ny_consumption_co2e_t`, `ny_consumption_co2e_from_<origin>_t` | New York's consumption, in all and by origin, likewise |

`upstream_factors` shows when a convention with `upstream` true had no factors. A partner's column is blank if its
emissions are not modeled. If that holds for every partner, `external_co2e_t` and `external_share` are blank too, except
with scope `production`, where they are 0.

### `co2_summary.csv`

One row, with totals over the hours in `zonal.nc`. Each `<c>` is one of the six components, in tonnes of its gas.

The emissions of a partner's imports are blank for the components that are not modeled.
`ny_consumption_<c>_external_t` and its share are blank if no partner's are modeled.

| Columns | Meaning |
|---|---|
| `hours` | the hours in `zonal.nc` |
| `ny_generation_mwh`, `ny_served_load_mwh` | New York's generation (without storage) and served load |
| `import_<partner>_mwh`, `export_<partner>_mwh` | each partner's imports and exports |
| `import_co2_rates`, `import_without_co2_rate_mwh` | the rates used for fixed-price imports, and the imports without one |
| `upstream` | the upstream factors, `<fuel>=<kg CO2>,<kg CH4>` per MMBtu, or "none" |
| `ny_production_<c>_t`, `production_<c>_<region>_t` | emissions of New York's units and of each other zone's or region's units |
| `imported_<c>_<partner>_t` | the emissions each partner's imports carry |
| `ny_consumption_<c>_t`, `ny_consumption_<c>_from_<origin>_t` | emissions embodied in New York's served load, in all and by origin |
| `ny_consumption_<c>_external_t`, `ny_consumption_<c>_external_share` | the partners' part of them, in tonnes and as a fraction |
| `ny_<c>_exported_t` | New York's own emissions in its exports to all partners |
| `exported_<c>_to_<partner>_t` | emissions of every origin in the exports to each partner |
| `storage_<c>_start_t`, `storage_<c>_end_t`, `storage_<c>_change_from_<origin>_t` | the storage stock's emissions at the start and end, and their change by origin |
| `excess_<c>_t`, `unattributed_<c>_t` | emissions in the reference bus's excess, and in hours with no supply |
| `conservation_residual_<c>_t` | emissions in less emissions out and the change in the stock; close to 0 |
| `max_balance_residual_mw` | the largest hourly imbalance of New York's pool |
| `max_storage_energy_residual_mwh` | the largest hourly gap between a stock's energy and its charging and discharging |

`conservation_residual_<c>_t` is New York's emissions plus the imported emissions, less consumption, exports, excess,
unattributed emissions and the change in the stock. `excess_<c>_t` applies when the reference zone is in New York.

### `co2_hourly.csv`

One row per hour. Its `<c>` columns cover `fossil_co2`, `ch4` and `n2o`, with `biogenic_co2` when `zonal.nc` has
`co2_biogenic_t` and the upstream gases when `--upstream` gives them factors. As in
`co2_summary.csv`, the emissions of a partner's imports are blank where they are not modeled.

| Columns | Meaning |
|---|---|
| `DateTime` | the hour |
| `ny_served_load_mw` | New York's served load |
| `ny_import_<partner>_mw`, `ny_export_<partner>_mw` | New York's imports from and exports to each partner |
| `ny_intensity_<c>_t_per_mwh` | the pool's intensity, x(t) |
| `ny_consumption_<c>_t`, `ny_consumption_<c>_from_<origin>_t` | emissions embodied in the hour's served load, in all and by origin |
| `intensity_<c>_<partner>_t_per_mwh` | each partner's intensity |
| `ny_storage_<c>_<type>_t` | each stock's emissions at the end of the hour |

### How the attribution is calculated

The attribution treats New York as one pool in each hour. Every MWh that leaves the pool carries the pool's
intensity, x(t), whatever unit, import or storage discharge supplied it. This is the proportional sharing of flow
tracing (Bialek 1996), applied to New York as a whole instead of to each bus.

The pool is New York's zones and the transit areas: the zones outside New York with no generation and no load in any
hour, such as the neighbors' areas of a run with `neighbor_buses`. In each hour,

```
supply = generation + storage discharge + imports
demand = served load + storage charging + exports + excess
```

Generation is `generation_mw` summed over types, and served load is `load_after_flex_mw` - `unserved_mw`. When the
reference zone is in New York, the reference bus's shortfall comes off the served load and its excess leaves the pool
as excess.

The pool trades with partners:

- Every other zone or region joined to the pool by a line or link is a partner. Its net flow into the pool is
  `flow_mw` summed over the zone pairs that join it to the pool; the positive part is an import and the negative part
  an export.
- A partner's intensity in an hour is its units' emissions over their generation, without its storage. Power that the
  partner itself imported is not followed further.
- Each neighbor with fixed-price ties is a partner, with its imports and exports from `ties.csv`. Its intensity is its
  rate in `import_co2_rates`. An import without a rate adds energy to the pool and no emissions.

With modeled neighbors, Hydro-Québec (`HQ`) is the only partner with fixed-price ties. With fixed-price trade, the
partners are `HQ`, `IESO`, `NEISO` and `PJM`.

The pool's intensity is

```
x(t) = (emissions of New York's units + emissions of storage discharge
        + sum over partners of imports × partner intensity) / supply
```

Served load, exports, excess and storage charging each carry x(t). In an hour with no supply, the hour's emissions
are counted as unattributed.

New York's storage is one stock per storage type, holding energy and the emissions embodied in it. Charging adds its
MWh times x(t). Discharge takes from the stock the same share of its emissions as of its energy:

```
share taken = (discharge / η) / energy stored at the start of the hour
```

η is 0.92 for batteries and 0.866 for pumped hydro, the efficiencies the model builds. The emissions of the energy
lost in charging stay in the stock, and those of the energy lost in discharging enter the pool with the discharge.

The energy stored at the start of the first hour is assigned that hour's intensity of New York's units and imports:

```
(emissions of New York's units + sum over partners of imports × partner intensity) / (generation + imports)
```

The script stops if a stock's energy differs from its charging and discharging at these efficiencies by more than
1 MWh in an hour, which most likely means the efficiencies are not the model's.

The emissions are tagged by origin: New York's units (`NY`), each partner (by its name), and the storage stock at the
start (`initial_storage`).

The result is an average: it assigns the emissions that occurred. It does not show how a change in New York would
change the neighbors' emissions. To get that change, compare
`production_<component>_<region>_t` between two runs with modeled neighbors that differ only in New York.

`ACORN.regional_co2` takes plain hourly arrays for one region and its partners, so it can be applied to other
simulations' results. `ACORN.regional_co2_results` builds the arrays from `zonal.nc`.

Bialek, J. (1996). Tracing the flow of electricity. *IEE Proceedings: Generation, Transmission and Distribution*
143(4), 313-320.

## Hydrogen from curtailed energy

`scripts/hydrogen_balance.jl <year folder> ...` reads a year's `zonal.nc` and writes `hydrogen_balance.csv`, using
`ACORN.hydrogen_balance`. It compares the hydrogen that electrolysis of New York's curtailed wind and solar energy
could make with the hydrogen New York's units burned.

The shortfall is the hydrogen New York would buy. The surplus is what it could spare for other uses, such as heating
or transport.

The query assumes that electrolyzers taking only energy the run curtailed would leave the run's dispatch and prices as
they are, and that they could take curtailed energy anywhere in their zone.

Each New York zone is a pool, and so is New York as a whole ("NY"), as if hydrogen made in one zone could be used in
any other without cost or loss. In each hour and zone, electrolysis takes the zone's curtailed energy of the chosen
types, up to the zone's electrolyzer capacity when `--electrolyzers` gives a table of them.

| Option | Default | Meaning |
|---|---|---|
| `--kwh-per-kg` | 55 | electricity per kg of hydrogen, in kWh |
| `--lhv` | off | count hydrogen at its lower heating value instead of its higher heating value |
| `--types` | `wind_onshore,wind_offshore,solar_upv` | the types whose curtailment counts: any of New York's curtailable types |
| `--electrolyzers` | none | a CSV with columns `zone` and `mw`, each New York zone's electrolyzer capacity |

Notes on the options:

- 55 kWh/kg is the 2022 status of a PEM (proton exchange membrane) electrolysis system's energy use in the U.S.
  Department of Energy's technical targets for PEM electrolysis. The 2026 target is 51 kWh/kg and the ultimate target
  46.
- Hydrogen's lower heating value is 51,585 Btu/lb and its higher heating value 61,013 Btu/lb, both from the
  Department of Energy's Alternative Fuels Data Center.
- A zone that the electrolyzer table leaves out has none. Without the table, every curtailed MWh counts.

`fuel_mmbtu` in `zonal.nc` comes from the units' heat rates. It is at the higher heating value if
[`heat_rate_basis`](options.md#heat_rate_basis) gives the basis of those heat rates, and the default counts hydrogen
at its higher heating value to match.

With `--lhv`, the same kilograms count as 15% fewer MMBtu. That suits a run made with `heat_rate_basis: "hhv"` whose
heat rates are in fact lower heating value rates.

With the defaults, each MWh that electrolysis uses makes 18.2 kg of hydrogen, or 2.45 MMBtu at the higher heating
value. To convert the MMBtu columns to kg, divide them by 0.1345 MMBtu/kg at the higher heating value or 0.1137
MMBtu/kg at the lower.

The file has one row per pool (the zones in `zonal.nc`'s order, then "NY") and period (each month, by the timestamps
in `zonal.nc`, then the year). Months the run did not simulate have rows of 0.

| Columns | Meaning |
|---|---|
| `pool`, `period` | the zone or "NY"; the month ("Jan" to "Dec") or "year" |
| `curtailed_mwh` | the curtailed energy of the chosen types |
| `electrolysis_mwh` | the part of it electrolysis uses, which is the electrolyzers' electricity demand |
| `electrolysis_peak_mw` | its largest hourly value |
| `production_mmbtu` | the hydrogen made |
| `use_mmbtu` | the hydrogen the pool's units burned: `fuel_mmbtu` of the fuel "hydrogen", and 0 with `hydrogen_fuel: "rng"` |
| `shortfall_no_storage_mmbtu`, `surplus_no_storage_mmbtu` | use beyond production and production beyond use, summed hour by hour, as if no hydrogen could be stored |
| `shortfall_with_storage_mmbtu`, `surplus_with_storage_mmbtu` | the same over the period's totals, as if hydrogen could be stored without loss within the period |

Without `--electrolyzers`, a zone's `electrolysis_peak_mw` is the capacity that would use every curtailed MWh of the
period. New York's is the largest hourly sum over its zones, which is less than the zones' peaks added together when
they fall in different hours.

With any storage that holds hydrogen only within the period, the shortfall and surplus would fall between the two
pairs. The script prints New York's row for the year.

## New York City's transmission security margin

`scripts/transmission_security_margin.jl <year folder> ...` writes `security_margin.csv`: New York City's hourly
N-1-1-0 transmission security margin, by the method NYISO uses in its Reliability Needs Assessments and Short-Term
Assessments of Reliability. The functions are `ACORN.transmission_security_margin` and
`ACORN.security_margin_summary`.

N-1-1-0 means two outages (contingencies), one after the other, and a return to normal limits after the second.
Requirement R1 of rule G.1 of the New York State Reliability Council reads "Certain areas of the Con Edison system
shall be designed and operated for the occurrence of a second contingency."

The script reads a year's `zonal.nc`, `unit_summary.csv` and `ties.csv` and, with modeled neighbors,
`neighbor_ties.csv` and `branches.csv`.

### Options and file

| Option | Default | Meaning |
|---|---|---|
| `--zones` | `J` | the zones of the area whose margin is computed, separated by commas |
| `--contingencies` | the pairs for New York City | a CSV of pairs; needed for zones other than J |
| `--eford` | `0.07,0.06` | the thermal units' forced outage rate (EFORd) in summer and winter |
| `--unavailable` | `0,0` | thermal capacity unavailable as well, in MW, in summer and winter |
| `--flexible-demand` | off | take the load after flexible demand moves it, `load_after_flex_mw`, in place of `load_mw` |
| `--nyiso` | off | count NYISO's fixed imports and start storage full each day |
| `--hourly` | off | also write the hourly margin as `security_margin_hourly.csv` |
| `--days` | 5 | the number of days with the lowest margin to print |

Notes on the options:

- NYISO's New York City locality is Zone J.
- A contingencies file has the columns `name`, `import_limit_summer_mw`, `import_limit_winter_mw`,
  `lost_unit_summer_mw`, `lost_unit_winter_mw` and `lost_imports`. `lost_imports` holds tie names as in
  `external_interconnects.csv` or `neighbor_ties.csv`, separated by semicolons, each connected to one of the zones.
- The default `--eford` is NYISO's EFORd derate for Zone J in 2030 as a share of its line "J Generation" in the 2026
  Reliability Needs Assessment: 647 of 9,015 MW in summer and 535 of 9,192 MW in winter. That line includes wind and
  solar capacity, so the thermal units' own rate is somewhat higher.
- `--unavailable` is for capacity such as the gas-only units without a firm gas contract, which NYISO counts as
  unavailable in winter: 1,650 MW in Zone J from 2030 in the 2026 Reliability Needs Assessment.
- The hourly file has the columns of `ACORN.transmission_security_margin`.

`security_margin.csv` has one row for each season and one for the year:

| Columns | Meaning |
|---|---|
| `period` | "summer", "winter" or "year" |
| `hours` | the number of the period's hours in the run |
| `negative_hours_no_storage`, `negative_hours` | the number of hours with a negative margin, without and with storage |
| `deficit_mwh` | the negative margin with storage, summed over the hours |
| `longest_run_h` | the longest run of consecutive negative hours with storage |
| `min_margin_no_storage_mw`, `min_margin_no_storage_time` | the smallest margin without storage, and its hour |
| `min_margin_mw`, `min_margin_time`, `limiting_pair` | the smallest margin with storage, its hour, and the pair that sets it |

When storage covers every deficit of the period, the smallest margin with storage is 0, at the first hour it covers.

The script prints the year's row and the days with the lowest margin, each with its lowest margin without storage.
Days that tie, such as days when storage covers every deficit, are listed in order of their margin without storage.

### How the margin is calculated

The margin is the AC import limit into the city after the two losses, less the units and imports lost with them, plus
the city's own resources and its imports from outside New York, less its load.

A negative margin is a deficiency: after the two losses, the city would need that many more MW of resources, or would
have to shed that much load. In each hour, the margin is the smallest of the contingency pairs' margins, as NYISO uses
the most limiting pair.

NYISO fixes most quantities at their peak-hour values. The script instead takes, hour by hour:

- the run's load, and its available wind, solar and hydro power;
- without `--nyiso`, the run's imports and its stored energy;
- the thermal units at their `Pmax`, derated by a forced outage rate, whatever the run dispatched.

### The contingency pairs

The pairs for New York City (`ACORN.NYC_CONTINGENCIES`) come from NYISO's 2026 Reliability Needs Assessment, for its
planned system of 2030 to 2036, and from its 2026 second-quarter Short-Term Assessment of Reliability, for the system
without CHPE:

| Pair | Import limit, summer / winter (MW) | Lost unit, summer / winter (MW) | Lost imports |
|---|---|---|---|
| CHPE, then Ravenswood 3 | 4,814 / 4,814 | 988 / 977 | the tie `HQ_J` (CHPE), at its hourly import |
| Ravenswood 3, then Q12 (summer) or 72 (winter) | 3,889 / 3,864 | 988 / 977 | none |

Q12 is the line Mott Haven-Rainey, and 72 the line Dunwoodie-Mott Haven. The names are those in `limiting_pair`. The
summer period is May to October, NYISO's summer capability period, and the winter period November to April.

Each import limit is NYISO's "Total J AC Import": its "I+K to J" limit after the pair plus its line "ABC PARs to J"
(PARs are phase angle regulators), -11 MW. Where ACORN departs from NYISO's values:

- NYISO gives no winter limit for the CHPE pair, since it schedules CHPE at 0 MW in winter. ACORN uses the summer
  limit in winter as well, which overstates this pair's winter margin if the winter limit is lower.
- The summer limit of the second pair is for the system without CHPE. ACORN applies it in every summer hour, including
  the hours when CHPE imports.
- In a run built from a GenX portfolio, one unit may stand for several generators, so the script cannot find the
  city's largest generator. It warns when a thermal unit there has a `Pmax` above the pairs' smallest lost unit.

### Imports and storage

The imports from outside New York are the run's: CHPE (the Champlain Hudson Power Express, an HVDC line from Québec to
New York City; the tie `HQ_J`), HTP and VFT, the city's only such ties in
ACORN's network. The ABC lines are not modeled, so their -11 MW enters only through the import limit.

If the imports left after a pair's losses are a net export, they count as 0. This assumes that exports could be cut
after the two losses, as NYISO allows HVDC and phase angle regulator control between contingencies.

NYISO instead counts fixed imports: 1,390 MW in summer (with CHPE at 1,250 MW) and 140 MW in winter,
when it schedules CHPE at 0 MW.

Storage does not discharge until the margin is negative. Through each stretch of consecutive negative hours it
discharges the smaller of its power and the deficit until it is empty. NYISO starts storage full on the peak day; ACORN
starts each stretch with the energy the run had stored at the end of the hour before.

With `--nyiso`, the script counts imports and storage as NYISO does:

- The imports are NYISO's in every hour of a season, and the CHPE pair loses CHPE's 1,250 MW in summer and nothing in
  winter.
- Storage is full at the start of each day and does not recharge during the day, as on NYISO's peak day.
- A full store holds, for each storage type, the most energy the run stored in the city. That is the type's energy
  capacity if the run filled it at some hour.
- The script writes `security_margin_nyiso.csv` (and, with `--hourly`, `security_margin_nyiso_hourly.csv`), so that
  both versions can sit in the year's folder.

`--nyiso` works with the pairs for New York City only. For other pairs, `ACORN.transmission_security_margin` takes
`imports`, `fixed_imports_mw`, `storage_start` and each pair's `fixed_lost_import_mw`.
