# Limit tables

This folder holds the tables that the options `interface_limits` and `tie_limits` name (`docs/options.md`);
`src/limits.jl` reads them. Each holds NYISO's transfer limits from one of its Reliability Needs Assessments (RNA), in
MW, for the interfaces and ties of ACORN's network (the buses and branches of `runs/test_run/config/grid`).

They are the limits of NYISO's resource adequacy model, a "bubble-and-pipe" model whose pipes are the connections
between New York's areas and between New York and its neighbors. NYISO sets each limit for the power that can be
transferred in emergency conditions (2026 RNA Appendices, page 37); ACORN uses them as the limits on each hour's flows.
There is one limit for each pipe and one for each group of pipes that NYISO limits together. We read each number as the
limit on the flow into the area at whose end of the pipe it sits. NYISO's Operating Study for winter 2025-26 (October
2025,
https://www.nyiso.com/documents/20142/3691300/Winter2025-26-Operating-Study-Report-APPROVED.pdf/2bd22be2-bd80-647a-c530-7943756cfe76)
agrees: its limit from Ontario into New York is larger than the reverse, and its limit from New York to Hydro-Québec at
Châteauguay is 1,000 MW, the number at Châteauguay's end of that pipe.

- 2026 RNA: https://www.nyiso.com/documents/20142/59749217/2026-RNA-Appendices-Final.pdf/ba8f75b7-0fea-53ee-6308-27db5a1edad0,
  the interfaces' limits for 2030 to 2034 in the Appendices' Fig. 13 (page 38) and, for the ties and for the
  interfaces that Fig. 13 leaves out (`IF_6`, `IF_9`, `IF_10`, `IF_11` and `IF_13`, marked in `docs/inputs.md`), the
  topology for 2030 to 2036 in Fig. 15 (page 40). Where NYISO gives a summer and a winter limit, the tables have the
  winter one.
- 2020 RNA: https://www.nyiso.com/documents/20142/2248793/2020-RNAReport-Nov2020.pdf/64053a7b-194e-17b0-20fb-f2489dec330d,
  the topology for 2024 to 2030 in Fig. 46 (page 63). It gives one limit for each direction, with no seasons.

## Interfaces

`interface_limits_rna2026.csv` and `interface_limits_rna2020.csv` have the columns of a run's
`interfaceflow_limits.csv` (`index`, `rating_lb`, `rating_ub`, `zones`; -9999 is unlimited) for New York's interfaces,
`IF_1` to `IF_13`, `IF_15` and `IF_16`. `docs/inputs.md` lists each with NYISO's name. The 2026 table assumes that
Propel NY, the Long Island public policy transmission project, is in service, and the 2020 table assumes the AC
Transmission projects in service from 2024. In the 2020 table, ConEd-LIPA's 220 MW toward New York City is its limit
with both Barrett steam units available (the 2020 RNA's Appendices, Fig. 24, page 55). The interface between PJM_East
and PJM_Rest (`IF_14`) is not NYISO's, so neither table has it, and a run keeps its limits from
`interfaceflow_limits.csv`.

## Ties

`tie_limits_rna2026.csv` and `tie_limits_rna2020.csv` have two kinds of rows. `modeled` rows, for modeled neighbors
(`neighbors: "nodes"`), hold NYISO's limits, one for each tie or group of ties to ISO-NE, PJM and IESO. `fixed_price`
rows, for fixed-price trade (`"sources"`), hold the cap derived from them for each Source. The columns:

- `applies_to`: `modeled` or `fixed_price`;
- `name`: a `modeled` row of border branches becomes the interface `IF_<name>_tie`;
- `ties`: for a `modeled` row, ACORN's border branches (from-to, separated by ";") or one link (its name in
  `hvdc_config.csv`); for a `fixed_price` row, the Source it caps;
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
- A `fixed_price` row caps a Source with the sum of the limits of the ties it stands for, within their group's limit:
  `Source_NEISO_37` stands for all of ISO-NE's AC ties, `Source_IESO_54` for IESO's ties to A and D, and
  `Source_PJM_HTP_VFT_81` for HTP and VFT. `tests/test_options.jl` checks the sums.

Hydro-Québec's ties have no rows, so their Sources keep the caps of `external_interconnects.csv` or follow their
schedules (`source_schedules`). In the 2026 RNA, NYISO sets the limit from Châteauguay into New York to 0 in winter
(Fig. 13) and counts CHPE in summer only ("1250 MW (summer only)", Appendices, page 48): it counts no Hydro-Québec
capacity in winter, though energy still flows then. The tables also leave out NYISO's statewide limit on the emergency
assistance New York can receive from all its neighbors together (3,500 MW in the 2020 RNA; in the 2026 RNA, 3,400 MW
in its first study year, 2027, falling by 100 MW a year, Fig. 13), which NYISO applies in addition to the limits of the
individual ties.
