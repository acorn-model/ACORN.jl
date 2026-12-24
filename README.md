# ACORN.jl

[![Documentation, latest version](https://img.shields.io/badge/docs-stable-blue.svg)](https://acorn-model.github.io/ACORN.jl/stable/)
[![Documentation, main branch](https://img.shields.io/badge/docs-dev-blue.svg)](https://acorn-model.github.io/ACORN.jl/dev/)
[![Tests](https://github.com/acorn-model/ACORN.jl/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/acorn-model/ACORN.jl/actions/workflows/tests.yml)
[![Coverage](https://codecov.io/gh/acorn-model/ACORN.jl/branch/main/graph/badge.svg)](https://codecov.io/gh/acorn-model/ACORN.jl)

ACORN (A Climate-informed Operational Reliability Network) is an hourly production-cost model of New York State's
power grid, written in Julia on the [Sienna](https://github.com/Sienna-Platform) packages. Given a set of generators
and storage units (a portfolio), a network and one year of weather, it simulates the least-cost operation of the
grid, day by day, through that year.

ACORN is built for questions such as:

- How often, where and for how long does a portfolio leave load unserved across many weather years?
- Which transmission limits bind in those hours, and how much wind, solar and hydro energy is curtailed?
- How much do the results depend on imports from the neighboring systems, and on shortages there?
- How do heat and cold change the results through load, line ratings and thermal units' capacity and outages?
- What are the emissions, the costs and, as an option, the hourly prices in each zone?

## The system

ACORN covers the 11 zones of the New York Independent System Operator (NYISO), A to K, on a reduced network of 46
buses. Power follows a DC power flow. Lines inside New York have no limits of their own. Flows inside the state are
limited on 15 interfaces, each a group of lines between zones, at NYISO's transfer limits.

![The buses and lines of ACORN's network, by zone, with the neighboring systems](docs/assets/network_map.png)

The map shows the network of the example run, with the buses where the network data puts them. The reduced network
is an equivalent of the grid, so its lines are not the actual transmission lines.

New York trades with four neighbors: New England (ISO-NE), PJM, Ontario (IESO) and Hydro-Québec. The option
`neighbors` sets how ISO-NE, PJM and Ontario are represented:

- `"fixed_price"`, the default: each neighbor sells imports at a set price and takes exports, up to the limits of its
  ties.
- `"modeled"`: each of the three has its own load, generators and storage on its own buses, and the model dispatches
  them together with New York's.

With either value, trade with Hydro-Québec is at a fixed price, or follows an hourly schedule if you give one.
[Neighbors](docs/neighbors.md) compares the two values of `neighbors`.

## What drives it

One weather year, observed or from a climate simulation, sets a run's hourly inputs:

| Input | Depends on | Made by |
|---|---|---|
| Load, by zone | temperature | [NYLoadModel.jl](https://github.com/acorn-model/NYLoadModel.jl) |
| Wind and solar output | wind speed and sunlight | [GridWeather.jl](https://github.com/acorn-model/GridWeather.jl) |
| Hydro output | river flow | an hourly series for each plant, from outside ACORN |
| Line and interface ratings (optional) | air temperature, wind and sunlight | `preprocessing/make_ratings.py` |
| Thermal units' capacity and outage rates (optional) | air temperature | ACORN, from an hourly temperature series |

The weather can come from any observed dataset or climate model. ACORN reads only the hourly series made from it.
GridWeather.jl takes an hourly weather table for each site, which you can make from any gridded dataset.

The portfolio and the network are tables in a run folder. You can write them by hand, or build them from a GenX
capacity-expansion solution with [GenXTools.jl](https://github.com/acorn-model/GenXTools.jl). ACORN does not choose
what to build.

The repository holds one example run (`runs/test_run`) and its series for one weather year, 1983.
[Inputs](docs/inputs.md) describes each table and series and its source.

![From a weather year and a portfolio to a run's inputs, its optimization and its results](docs/assets/workflow.svg)

## What the optimization does

ACORN solves one optimization per day, with PowerSimulations.jl. Each daily optimization is a step. It chooses the
hourly output of every unit over the next 48 hours at the lowest cost, which includes fuel, imports and penalties. The
48 hours and the daily step are the example's settings (`horizon` and `interval`).

Each optimization must keep the flow on each interface and each tie within its limit, and respect each unit's limits,
such as a storage unit's energy and a hydro plant's available water. By default these limits always hold.

It can miss two other targets, at a penalty:

- the load: load that cannot be met goes unserved at the bus where it is;
- the reserves: 5% of New York's load, and 10% of its available wind and solar output.

The option `soft_interface_limits` instead lets a flow exceed an interface limit at a penalty.

The model keeps the first 24 hours of each solution and then moves one day ahead. This is a rolling horizon. The
second day is there so that the first day's decisions account for the next day, and its results are discarded. The
next step starts from the storage levels that the last one left.

Each year runs on its own, so years can run in parallel.

## What comes out

Each year's results go to one folder:

- `zonal.nc`: hourly results by zone, such as generation by type, storage, load, flows, unserved energy, curtailment,
  CO2 and costs, and prices with the option `price_duals`;
- `unit_summary.csv`: each unit's totals for the year;
- CSV files of the flows on lines, interfaces and ties, unserved energy, curtailment and CO2 by unit.

Scripts in `scripts/` then compare runs, summarize prices and assign emissions to the power New York consumes. One
computes how much supply New York City would have to spare after two outages, one after the other (its transmission
security margin; [Analysis scripts](docs/analysis.md)). [Outputs](docs/outputs.md) says which file answers which
question.

## What it does not model

- Investment. The portfolio is an input.
- Voltage, reactive power and transmission losses. The network is a DC power flow on a reduced network.
- Forecast errors. Each optimization is given the actual weather of its whole horizon.
- Unit commitment, unless you turn on the option `thermal_commitment`.
- Forced outages, unless the option `thermal_derating` is `"outages"` or `"both"`.
- Refueling outages. New York's nuclear units run at full output all year, unless you set a lower minimum
  ([Nuclear output](docs/nuclear.md)).
- Transmission limits inside the neighbors, except between PJM's two regions, and the generators behind
  Hydro-Québec's ties.
- Leap days. Every year's series have 8,760 hours. With the example's settings, the outputs end on 30 December.
  The option `overlap_days` extends them to 31 December if you have the next year's series, which the repository does
  not hold.

A comparison of ACORN's results with historical operations is not published yet.

## Run the example

Install Julia 1.12, then:

```
git clone https://github.com/acorn-model/ACORN.jl.git
cd ACORN.jl
julia --project=. -e 'using Pkg; Pkg.instantiate()'
```

The example, `runs/test_run`, is a future New York system. The repository holds the hourly series of one weather year,
1983. To run its first seven days with the free solver HiGHS:

```
julia --project=. scripts/run.jl runs/test_run 1983 solver=highs max_steps=7
```

The results are in `runs/test_run/output/historical/1983/`. Any [option](docs/options.md) can be set the same way, as
`option=value`. Without `max_steps`, the whole year runs. Without `solver`, ACORN uses Gurobi, which needs a license.

From Julia, started in the repository root with `julia --project=.`:

```julia
import ACORN
results = ACORN.run_year("runs/test_run", 1983; solver="highs", max_steps=7)
```

To set up your own run, copy `runs/example.toml`, a configuration file with every option, and change what you need.
`scripts/new_run.jl` turns it into a run folder:

```
cp runs/example.toml my_run.toml
julia --project=. scripts/new_run.jl my_run.toml
julia --project=. scripts/run.jl runs/my_run
```

[Running ACORN](docs/running.md) explains the configuration file, running several years at a time and checking a run
before it starts.

## Documentation

The [documentation site](https://acorn-model.github.io/ACORN.jl/) holds these pages and the API reference.

- [Tutorial](notebooks/tutorial.ipynb): a week of the example run from Julia, from checking its inputs to reading
  its results and adding a new load.
- [Running ACORN](docs/running.md): installation, setting up a run, and running it from the shell or from Julia.
- [Inputs](docs/inputs.md): the run folder, the network, fuel prices, the hourly series and their sources.
- [Options](docs/options.md): every key of `simulation.json`.
- [Outputs](docs/outputs.md): the results files, and [`zonal.nc`](docs/zonal.md), the hourly results by zone.
- [Analysis scripts](docs/analysis.md): comparing runs, prices, emissions accounting and the security margin.
- [Nuclear output](docs/nuclear.md): why New York's nuclear units run at full output by default, and how to change it.
- [Neighbors](docs/neighbors.md): fixed-price trade and modeled neighbors.
- [Batch runs](batch/README.md): many years and scenarios on SLURM clusters and AWS Batch.
- Design notes, in `docs/design/`: the reasoning behind the [options](docs/design/options.md), the
  [neighbors](docs/design/neighbors.md) and the [outputs](docs/design/outputs.md), and the plan for the
  [package](docs/design/package.md).

## Sources and license

ACORN builds on [nygrid2sienna](https://github.com/NatLabRockies/nygrid2sienna), a translation into Sienna of the
Anderson Energy Lab's [NYgrid](https://github.com/AndersonEnergyLab-Cornell/NYgrid) model. The climate data in the
tutorial and the examples are the IM3/HyperFACETS Thermodynamic Global Warming (TGW) simulations (Jones et al. 2022,
https://doi.org/10.57931/1885756). [Inputs](docs/inputs.md) lists every source.

There is no journal reference yet. To report a bug or propose a change, open an issue or a pull request at
https://github.com/acorn-model/ACORN.jl.

ACORN.jl is licensed under the BSD 3-Clause License (`LICENSE`). The code and data taken from nygrid2sienna and NYgrid
keep their own licenses, listed in `THIRD_PARTY_NOTICES.md`.
