# Nuclear output

By default, New York's nuclear units run at full output in every hour. A run can let them reduce their output instead.

## Why full output

When New York's reactors run, they are usually close to full power. The table summarizes the power that the four
reactors still operating in 2025 reported to the Nuclear Regulatory Commission each morning from 2016 to 2025.

| Reactor | Average power | Days at zero power | Share of running days at 95% of full power or more |
|---|---|---|---|
| FitzPatrick | 92.6% | 4.1% | 86.9% |
| Ginna | 95.3% | 4.1% | 97.8% |
| Nine Mile Point 1 | 94.4% | 3.9% | 90.0% |
| Nine Mile Point 2 | 94.3% | 4.3% | 95.4% |
| All four | 94.1% | 4.1% | 92.5% |

Most of the days at zero power (85%) fell in March to May or in September and October, the usual refueling seasons.

Without a minimum output, the model runs nuclear units quite differently. Their energy costs about 11 $/MWh. Wind,
solar and hydro cost nothing, or close to it. When there is a surplus, the least-cost choice is therefore to reduce
nuclear output first, and to curtail wind and solar only where transmission limits leave no other choice.

The example run has 7.2 GW of nuclear capacity: 3.4 GW at the four reactors and 3.8 GW of new units. Without a
minimum, their output changed by more than 3 GW within the day on 290 of the year's 364 days.

The model applies the same default to new nuclear units, which have no operating record.

## When to choose a lower minimum

Choose a lower minimum if you assume that New York's reactors will reduce their output when there is a surplus of wind
and solar. The more wind and solar a run has, the more this matters, because at full output more of it is curtailed.

In the example run, going from no minimum to full output raises nuclear generation from 51.7 to 63.0 TWh a year.
Curtailment of wind, solar and hydro rises from 10.3 to 19.5 TWh. No load goes unserved in either case.

Two values have a source:

- **60%** of capacity: about the lowest output of the units at Ontario's Bruce station when there is a surplus of
  power. Each can cut its output by about 300 MW of roughly 790 MW. The reactor stays at full power, and some of its
  steam bypasses the turbine.
- **50%** of capacity: European utilities require new reactor designs to be able to run continuously at any output from
  50% to 100%. Some reactors in France and Germany do change their output by about half each day. The requirement does
  not cover New York's existing reactors.

## How to set it

| Setting | New York's nuclear units |
|---|---|
| default | full output |
| `"ny_output_floor": 0.6` | at least 60% of capacity |
| `"output_floor": "engineering"` | at least 50% of capacity |
| `"ny_output_floor": 0` | no minimum |

To give each unit its own minimum, add the column `floor_practice` to `config/gen/nuclear_config.csv`, as a fraction of
capacity, and leave `output_floor` at its default. A unit without a value runs at full output. `ny_output_floor`
overrides the column.

A unit with a minimum above 0 changes its output by at most its ramp limit from one hour to the next
([`floor_ramp`](options.md#floor_ramp)). A unit with no minimum has no ramp limit. `timing.json` lists each unit's minimum.

With modeled neighbors, the neighbors' units take their minimum from `config/neighbors/thermal_config.csv`: the column
`floor_practice` by default, and `floor_engineering` with `"output_floor": "engineering"`. A neighbor's unit without a
value has none. `ny_output_floor` does not affect them.

These settings need the default `thermal_formulation`, `"full_load_dispatch"`. The other formulations ignore them.

## What the default leaves out

- **Refueling.** At full output all year, a unit produces about 6% more than the four reactors averaged from 2016 to
  2025. The model has no refueling schedule. A `floor_practice` below 1 does not add one: it lets a unit reduce its
  output, but doesn't make it.
- **Forced outages and hot weather.** [`thermal_derating`](options.md#thermal_derating) takes out capacity for forced outages, and
  [`thermal_ratings`](options.md#thermal_ratings) set to `"temperature"` makes capacity follow the temperature. With either one, "full
  output" means the capacity available in the hour.

## Sources

- Daily power: Nuclear Regulatory Commission, Power Reactor Status Reports, 2016 to 2025.
  `docs/figures/nuclear_history.py` downloads them and computes the table.
- Refueling seasons: Energy Information Administration,
  [Today in Energy](https://www.eia.gov/todayinenergy/detail.php?id=60682).
- 60%: computed from the 300 MW reduction in International Atomic Energy Agency, Non-baseload Operation in Nuclear
  Power Plants: Load Following and Frequency Control Modes of Flexible Operation, Nuclear Energy Series NP-T-3.23,
  2018, pp. 140-141, and in IESO, 2015 Year-End Data.
- 50%: OECD Nuclear Energy Agency,
  [Technical and Economic Aspects of Load Following with Nuclear Power Plants](https://www.oecd-nea.org/ndd/reports/2011/load-following-npp.pdf),
  2011, pp. 10 and 17.
