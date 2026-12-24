# Data tables

This folder holds NYISO's transfer limits and the default parameters of `thermal_commitment`.


## Limit tables


The options [`interface_limits`](../../docs/options.md#interface_limits) and
[`tie_limits`](../../docs/options.md#tie_limits) name these tables, and `src/limits.jl` reads them. Each holds NYISO's
transfer limits from one of its Reliability Needs Assessments (RNA), in MW, for the interfaces and ties of ACORN's
network (the buses and lines of `runs/test_run/config/grid`).

They are the limits of NYISO's resource adequacy model, a "bubble-and-pipe" model whose pipes are the connections
between New York's areas and between New York and its neighbors. NYISO sets each limit for the power that can be
transferred in emergency conditions (2026 RNA Appendices, page 37). ACORN uses them as the limits on each hour's flows.

There is one limit for each pipe and one for each group of pipes that NYISO limits together. NYISO's diagram has a
number at each end of a pipe. We read the number at an area's end as the limit on the flow into that area.

NYISO's
[Operating Study for winter 2025-26](https://www.nyiso.com/documents/20142/3691300/Winter2025-26-Operating-Study-Report-APPROVED.pdf/2bd22be2-bd80-647a-c530-7943756cfe76)
(October 2025) agrees with that reading. Its limit from Ontario into New York is larger than the reverse, and its limit
from New York to Hydro-Québec at Châteauguay is 1,000 MW, the number at Châteauguay's end of that pipe.

- 2026 RNA:
  https://www.nyiso.com/documents/20142/59749217/2026-RNA-Appendices-Final.pdf/ba8f75b7-0fea-53ee-6308-27db5a1edad0, the
  interfaces' limits for 2030 to 2034 in the Appendices' Fig. 13 (page 38) and, for the ties and for the interfaces that
  Fig. 13 leaves out (`IF_6`, `IF_9`, `IF_10`, `IF_11` and `IF_13`, marked in [Inputs](../../docs/inputs.md)), the
  topology for 2030 to 2036 in Fig. 15 (page 40). Where NYISO gives a summer and a winter limit, the tables have the
  winter one.
- 2020 RNA:
  https://www.nyiso.com/documents/20142/2248793/2020-RNAReport-Nov2020.pdf/64053a7b-194e-17b0-20fb-f2489dec330d, the
  topology for 2024 to 2030 in Fig. 46 (page 63). It gives one limit for each direction, with no seasons.


### Interfaces


`interface_limits_rna2026.csv` and `interface_limits_rna2020.csv` have the columns of a run's
`interfaceflow_limits.csv` (`index`, `rating_lb`, `rating_ub`, `zones`; -9999 is unlimited) for New York's interfaces,
`IF_1` to `IF_13`, `IF_15` and `IF_16`. [Inputs](../../docs/inputs.md) lists each with NYISO's name.

- The 2026 table assumes that Propel NY, the Long Island public policy transmission project, is in service.
- The 2020 table assumes the AC Transmission projects in service from 2024.
- In the 2020 table, ConEd-LIPA's 220 MW toward New York City is its limit with both Barrett steam units available (the
  2020 RNA's Appendices, Fig. 24, page 55).
- The interface between PJM_East and PJM_Rest (`IF_14`) is not NYISO's, so neither table has it, and a run keeps its
  limits from `interfaceflow_limits.csv`.


### Ties


`tie_limits_rna2026.csv` and `tie_limits_rna2020.csv` have two kinds of rows:

- `modeled` rows, for modeled neighbors (`neighbors: "nodes"`), hold NYISO's limits, one for each tie or group of ties
  to ISO-NE, PJM and IESO;
- `fixed_price` rows, for fixed-price trade (`"sources"`), hold the cap derived from them for each fixed-price tie.

The columns:

- `applies_to`: `modeled` or `fixed_price`;
- `name`: a `modeled` row of border branches becomes the interface `IF_<name>_tie`;
- `ties`: for a `modeled` row, ACORN's border branches (from-to, separated by ";") or one link (its name in
  `hvdc_config.csv`); for a `fixed_price` row, the fixed-price tie it caps;
- `import_mw`, `export_mw`: the limits on the row's ties' total flow into and out of New York;
- `nyiso`: the pipe or group in NYISO's topology.

| Limit (MW into / out of New York) | 2020 RNA | 2026 RNA, winter (summer) |
|---|---|---|
| ISO-NE to F | 800 / 800 | the same |
| ISO-NE to G | 600 / 800 | the same |
| New England-New York group (ISO-NE to F and G) | 1,400 / 1,400 | the same |
| 1385 cable, ISO-NE to K | 404 / 414 | the same |
| Cross-Sound Cable, ISO-NE to K | 330 / 330 | the same |
| IESO to A | 1,700 / 1,300 | **1,800 / 1,650 (1,650 / 1,450)** |
| IESO to D | 300 / 300 | the same |
| ON-NY group (IESO to A and D) | 2,000 / 1,650 | **2,100 / 1,800 (1,950 / 1,600)** |
| PJM West to C | 600 / 200 | the same |
| PJM to C | 300 / 300 | the same |
| 5018 line, PJM to G | 1,000 / 1,000 | the same |
| PJM-G group (the 5018 line and the JK lines, into G) | 1,045 | **705** |
| Neptune, PJM to K | 660 / 0 | the same |
| HTP, PJM to J | 660 / 0 | the same |
| VFT, PJM to J | 315 / 315 | the same |

The three limits in bold differ between the two assessments. In both, the 1385 cable's 404 MW into New York is its
limit with any of the Northport steam units out; with all of them available it is 260 MW (the 2020 RNA's Appendices,
Fig. 24, page 55). ACORN's one link `NPX1385CSC` stands for the 1385 cable and the Cross-Sound Cable together, at 734 /
744 MW.

How NYISO's pipes map to ACORN's ties:

- Zone C has two branches to PJM, and NYISO has two pipes there, from PJM West and from PJM. The matching is ours, by
  substation: the branch from Watercure to Homer City (66-134) is PJM West's, since Homer City is in Penelec, and the
  branch from Hillside to East Towanda (67-138) is PJM's, since East Towanda is in PPL.
- ACORN's branch from Ramapo to Branchburg (75-124) stands for both of NYISO's pipes from PJM into G: the 5018 line and
  the JK lines (150 MW into G). Its import limit is therefore the PJM-G group's, and its export limit the 5018 line's.
- ACORN has no branch for three of NYISO's pipes: PJM West to A (550 MW each way), ISO-NE to D (0 MW in the 2020 RNA;
  no value in 2026) and the ABC lines into J (a group of 105 MW).
- A `fixed_price` row caps a fixed-price tie with the sum of the limits of the ties it stands for, within their group's
  limit: the tie `Source_NEISO_37` stands for all of ISO-NE's AC ties, `Source_IESO_54` for IESO's ties to A and D, and
  `Source_PJM_HTP_VFT_81` for HTP and VFT. `tests/test_options.jl` checks the sums.

Hydro-Québec's ties have no rows, so they keep the caps of `external_interconnects.csv` or follow their schedules
(`source_schedules`). In the 2026 RNA, NYISO sets the limit from Châteauguay into New York to 0 in winter (Fig. 13)
and counts CHPE in summer only ("1250 MW (summer only)", Appendices, page 48). It counts no Hydro-Québec capacity in
winter, though energy still flows then.

The tables also leave out NYISO's statewide limit on the emergency assistance New York can receive from all its
neighbors together, which NYISO applies in addition to the limits of the individual ties. That limit is 3,500 MW in the
2020 RNA. In the 2026 RNA it is 3,400 MW in the first study year, 2027, and falls by 100 MW a year (Fig. 13).


## Commitment parameters


`commitment_parameters.csv` holds the parameters that `thermal_commitment` uses for each unit type and fuel unless
[`commitment_parameters`](../../docs/options.md#commitment_parameters) names another table. That entry describes the
columns.

- Existing units' minimum output and size come from the generators that EIA lists as operating in 2019 in NYISO,
  ISO-NE and PJM, with at least 20 MW of winter capacity and a reported minimum load (Form EIA-860, 2019,
  https://www.eia.gov/electricity/data/eia860/). `min_output` is the sum of their minimum loads divided by the sum of
  their winter capacities, and `unit_mw` is their median capacity, rounded:

  | | Generators | Minimum output | Median MW |
  |---|---|---|---|
  | Combined cycle, natural gas | 406 | 0.49 | 333 (of 150 blocks) |
  | Combustion turbine, natural gas | 406 | 0.49 | 60 |
  | Combustion turbine, oil | 139 | 0.48 | 26 |
  | Steam turbine, natural gas | 66 | 0.26 | 230 |
  | Steam turbine, oil | 17 | 0.22 | 410 |
  | Steam turbine, coal | 115 | 0.44 | 443 |

  Oil-burning combustion turbines, jet engines and internal combustion engines take the size of the gas-burning
  turbines. The engines also take the turbines' other values, steam turbines burning Fuel Oil 2 those of gas steam, and
  combined cycles with carbon capture those of combined cycles without it.
- Hydrogen units' minimum output and size, and every unit's `hours_on`, `hours_off`, `ramp` and
  `start_fuel_mmbtu_per_mw`, are the values in the GenX cases that ny-energy-transition builds runs from
  (`Thermal.csv`). `quick_start` is `true` for the units that these cases let start and stop from one hour to the next.
- `start_cost_per_mw` starts from the same GenX cases, whose values are for a cold start: 112 $/MW for existing
  combined cycles, 145 for combustion turbines, 106 for gas steam and 150 for coal. New combined cycles and combustion
  turbines, whose values the hydrogen units take, are 156 and 202.
- What a start costs depends on how long the unit has been off. Kumar et al. (2012), Power Plant Cycling Costs,
  NREL/SR-5500-55433 (https://docs.nlr.gov/docs/fy12osti/55433.pdf), Table 1-1, calls a start warm after 5 to 40 hours
  off for combined cycles, 4 to 48 for gas steam and 12 to 40 for large subcritical coal units. It calls a start cold
  after more than 3 hours for large combustion turbines.
- ACORN takes warm starts for the first three, which are usually off overnight or over a weekend. It multiplies GenX's
  value by the ratio of the report's median warm start to its median cold start: 55/79, 58/75 and 65/105. Combustion
  turbines keep GenX's value, since they are usually off for more than 3 hours.
- Nuclear and biomass units run without commitment. `ny_output_floor` and `output_floor` set nuclear units' lowest
  output.
