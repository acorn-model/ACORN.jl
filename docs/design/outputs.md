# Outputs: schema history and derivations

[Outputs](../outputs.md) describes the results files, and [Analysis scripts](../analysis.md) the files that the
scripts write. This note holds the history of the results schema, the derivation of the price formula, and the tests
behind the rule that flags penalty hours.

## How `zonal.nc` is written

`src/zonal_results.jl` sums PowerSimulations' results in 64-bit floats and stores each array as 32-bit floats,
compressed with zlib and the shuffle filter. The run computes the largest residual of the zones' energy balance from
its 64-bit sums.

PowerSimulations works in the staging folder, which also holds its results file. The run deletes that file with the
staging folder once every output is written.

PowerSimulations 0.33.5 adds an interface's up slack to its flow and subtracts the down slack before it applies the
limits. `interface_slack_down_mw` is therefore flow above the upper limit, and `interface_slack_up_mw` flow below the
lower limit.

## The price formula

```
LMP_b = (lambda + sum_l PTDF_lb (mu_ub_l + mu_lb_l)
         + sum_i (sum_(l in i) d_il PTDF_lb) (nu_ub_i + nu_lb_i)
         - sum_g (sum_(l in g) d_gl PTDF_lb) eta_g) / base_power
```

The terms are duals of PowerSimulations' constraints:

| Symbol | Constraint |
|---|---|
| lambda | the system balance, `CopperPlateBalanceConstraint` |
| mu | the branch limits, `FlowRateConstraint`, upper and lower |
| nu | the interface limits, `InterfaceFlowLimit` |
| eta_g | with `tie_hurdle`, the cost's constraint for neighbor g, `TieNetFlowConstraint` |

With `monitored_branches: "limited"`, mu covers the monitored branches only. An unmonitored branch gets no 99999 MW
limit, whose dual would be 0.

PowerSimulations 0.33.5 minimizes cost and writes the balance as the sum of the injections equal to 0. It limits the
flow of each branch it builds (its PTDF times the injections) and each interface's directed sum of flows. All are in
per unit of the system base.

JuMP's dual of a constraint in a minimization is the derivative of the objective with respect to the constraint's
right-hand side. (JuMP 1.30.0, the docstring of `shadow_price`: for `MIN_SENSE`, the shadow price is `dual` for `<=`
and `-dual` for `>=`.) PowerSimulations stores `JuMP.dual` unchanged.

A MW of load at bus b lowers its injection, so it raises the cost by the expression in parentheses, in $ per unit of
the system base for the hour. Dividing by `base_power` gives $/MWh.

The duals come from the linear problem with the binary variables fixed at their solution values. Those are the
variables that `storage_reservation`, `source_reservation` and `thermal_formulation: "basic_uc"` add. An interface's
links have no PTDF and add nothing to a bus's price.

The hurdle's constraint sets each neighbor's net flow into New York equal to m - x, so the flows enter it with the
opposite sign of an interface limit's. While that net flow is not 0, |eta_g| / `base_power` is the hurdle, and the
prices on either side of the border differ by it.

While an interface's slack is in use, its dual divided by `base_power` is the slack's penalty: `interface_penalty`, or
`load_shed_penalty` / `base_power` $/MWh when `interface_penalty` is unset. While the reference bus's slack is in use,
lambda is PowerSimulations' cost of that slack.

## The rule that flags penalty hours

`scripts/price_summary.jl` flags an hour when a penalty is in use or a zone's price is above a threshold. The second
test is there because a penalty also sets prices in hours when none is in use.

We ran ACORN 1.0.0 on weather year 1994 with the least-cost portfolios of four GenX cases. The runs had modeled
neighbors, flexible demand, hard limits on the interfaces inside New York, and 5,000 $/MWh for `load_shed_penalty` and
`interface_penalty` (the import corridors' slack).

Flagging only the hours with a penalty in use left between 4 and 94 hours of the year, depending on the portfolio, in
which a New York zone's price was above 1,000 $/MWh and no reserve was short. All but 3 of those hours were within 24
hours before or after an hour with shedding, and in every one New York's flexible demand was moving load.

The threshold, 1,000 $/MWh, is PowerSimulations' penalty on a reserve shortfall with `base_power` 100, lower than the
other penalties in those runs. In those runs the costliest unit type was a modeled neighbor's hydrogen units, at
781 $/MWh averaged over a zone's units. A price above the threshold therefore came from a penalty or from congestion.

In those runs every hour with a reserve shortfall was flagged, so `--exclude-reserve-shortfall` changed nothing.

## Schema changes

### Version 5

Version 5 adds the option `hydrogen_fuel`.

- `zonal.nc` gains `co2_biogenic_t`, and `co2_by_unit.csv` and `unit_summary.csv` gain a `co2_biogenic_t` column.
  `co2_t` and `co2_hourly_by_zone.csv` hold fossil CO2 only.
- With `hydrogen_fuel: "rng"`, New York's hydrogen units' fuel is `rng` and their CO2 is biogenic. With the default,
  `"hydrogen"`, the new variable and columns are 0 and the other outputs are as in version 4.
- `scripts/compare_runs.py` counts the units with fuel `rng` as hydrogen units, labels its CO2 row fossil CO2, and
  adds a biogenic CO2 row for results that have it.

### Version 4

Version 4 moves the ratings in the network data from the branches to interfaces of their own when
`transmission_ratings` is `"static"`, `branch_flow_limits` is `"auto"` and `price_duals` is false.

- `BR_<branch>` limits a rated branch's flow to plus or minus its rating, without slack, as the branch's own limits
  did. The branches are built unrated, so none has flow limits (`StaticBranchUnbounded`).
- Parallel circuits rated in the network data (none in `test_run`) get one interface, named after the first circuit.
  It limits their summed flow to the lowest of their ratings, as PowerSimulations 0.33.5 limits their merged flow.
- The `BR_` interfaces appear in `interfaces.csv` and in `zonal.nc`'s `interface` dimension like the others.
  `interfaces.csv`'s new `kind` column and `zonal.nc`'s `interface_kind` mark them. A count or sum over all of
  `interfaces.csv`'s rows now includes them unless it selects the rows whose `kind` is `interface`.
- `branches.csv` keeps the ratings and their hours at the limit. `timing.json`'s options gain
  `branch_rating_interfaces`.
- A run with `transmission_ratings: "dynamic"`, `price_duals` or `branch_flow_limits: "always"` builds the branches'
  limits as before.

Version 4 also adds `monitored_branches`. With `"limited"`, the default, `results.nc`'s branch flows cover the
monitored branches only, and `branch_flows.csv` still has every branch. `timing.json`'s options gain
`monitored_branches` and `monitored_branch_count`. The other files are unchanged.

### Version 3

Version 3 adds `zonal.nc` and `unit_summary.csv` to every run and writes `results.nc` only with `results_detail:
"full"`; version 2 wrote `results.nc` in every run. `timing.json`'s options gain `results_detail`.

- `interfaces.csv`'s `slack_up_mw` and `slack_down_mw`, which earlier versions wrote as 0 in every hour, now hold the
  slacks.
- `interfaces.csv`'s `flow_mw` is the directed sum of the interface's branch flows. Earlier versions wrote
  PowerSimulations' `InterfaceTotalFlow`, which adds the up slack and subtracts the down slack, so it stayed within
  the limits even when the branch flows passed them.
- `zone_flows.csv` now counts merged parallel circuits between zones. That changes its values only for a network where
  such a circuit joins two zones (none in `test_run`).
- `scripts/compare_runs.py` reads New York's hydrogen generation from `co2_by_unit.csv` and its peak from `zonal.nc`,
  and `scripts/plot_zone_flows.py` reads New York's load from `zonal.nc`. Both still read the results of earlier
  versions.
- `scripts/nodal_prices.py` reads the duals from `results.nc`, so it needs a run with `results_detail: "full"`.

The other files are unchanged.

### Versions 1 and 2

Version 2 writes PowerSimulations' tables to `results.nc`. Version 1 wrote them as CSV files, `<key>_UC.csv`, in long
form (`DateTime`, `name`, `value`), and a batch job packed them into `results.nc`.

Version 1 replaced `runs/<run>/output/<year>/<run>_<year>/results/`, to which PowerSimulations added `-2`, `-3`, ...
when a year was run again.
