# The run options: the keys of a run's simulation.json. OPTIONS lists each key once, in the order and under the
# headings of docs/options.md, with its default (REQUIRED for a key every run sets), the check that its value must pass,
# its description and the input files it makes a run read. read_options checks a simulation.json against the table and
# fills in the defaults; required_inputs (src/inputs.jl) lists the files that a run with those options reads;
# options_page (src/options_page.jl) writes docs/options.md from the descriptions.

"""The default of an option that every simulation.json must set."""
struct Required end
const REQUIRED = Required()

"""
An input file that an option makes a run read. `file` is a path relative to `RUN_DIR` when `where` is `:run`, a series
name read as `<file>_<year>.csv` from `TIMESERIES_DIR` when it is `:series`, and a path relative to `PROJECT_DIR` when it
is `:project`; `required` is false for a file that the run reads only if it exists.
"""
const Input = NamedTuple{(:where, :file, :required), Tuple{Symbol, String, Bool}}

series(name; optional=false) = Input((:series, name, !optional))
run_table(parts...; optional=false) = Input((:run, joinpath(parts...), !optional))

_no_inputs(value, options, run_dir) = Input[]
_as_is(value, settings) = value

"""
    option(name, default, section; summary, shown, values, needs, details, notes, check, inputs)

One row of OPTIONS. `check(value, settings)` returns the value the run uses, or stops with an error if `value` is
invalid; `settings` holds every option's value as simulation.json gives it, or its default. `inputs(value, options,
run_dir)` returns the Inputs that the option's value (as `check` returned it) makes the run read; `options` holds every
option's checked value.

The other keywords are the option's description in docs/options.md, in Markdown (`options_page`):
- `summary`: one sentence on what the option does, also the option's line in its section's table;
- `shown`: how the page shows the default, where its JSON form would not say enough (as for `nothing`);
- `values`: the values the option takes, one item each, as "value: what it does";
- `needs`: the other options and the input files that the option needs;
- `details`: Markdown placed as it is after these, such as a JSON example or a table of columns;
- `notes`: short notes, one bullet each. Longer background belongs in the code or in docs/design/options.md.
"""
option(name, default, section; summary, shown=nothing, values=String[], needs="", details="", notes=String[],
       check=_as_is, inputs=_no_inputs) =
    (; name, default, section, summary, shown, values, needs, details, notes, check, inputs)

# What the option thermal_derating takes out of thermal units' capacity
const THERMAL_DERATINGS = ("none", "outages", "ambient", "both")
const THERMAL_FORMULATION_NAMES = ("basic_dispatch", "dispatch_no_min", "basic_uc", "full_load_dispatch")
# The fuel of the hydrogen units with each value of the option hydrogen_fuel
const HYDROGEN_FUELS = ("hydrogen", "rng")
# The fuel of New York's gas units with each value of the option ny_gas_fuel
const NY_GAS_FUELS = ("gas", "rng")
# The heating values at which the unit tables can give their heat rates (src/model/heat_rate_basis.jl)
const HEAT_RATE_BASES = ("hhv", "lhv")
const MAX_OVERLAP_DAYS = 31
# The hours of every simulated year (src/year_overlap.jl)
const YEAR_HOURS = 8760

"""
    check_overlap_days(days)

Stops unless `days`, simulation.json's `overlap_days`, is a whole number from 0 to `MAX_OVERLAP_DAYS`.
"""
function check_overlap_days(days)
    (days isa Integer && !(days isa Bool) && 0 <= days <= MAX_OVERLAP_DAYS) ||
        error("overlap_days must be a whole number of days from 0 to $(MAX_OVERLAP_DAYS), not $(repr(days))")
    return days
end

# The tables in config/neighbors/ and the neighbors' series (src/neighbors.jl). A capacity-factor series is read only
# for a kind with units: neighbor_wind and neighbor_solar for the kinds in renewable_config.csv, neighbor_hydro if
# hydro_config.csv has rows.
function _neighbor_inputs(run_dir)
    dir = joinpath("config", "neighbors")
    inputs = [run_table(dir, f) for f in ("loads.csv", "monthly_factors.csv", "thermal_config.csv",
                                          "renewable_config.csv", "hydro_config.csv")]
    push!(inputs, run_table(dir, "storage_config.csv"; optional=true), series("neighbor_load"))
    renewable = joinpath(run_dir, dir, "renewable_config.csv")
    if isfile(renewable)
        df = CSV.read(renewable, DataFrame)
        if "kind" in names(df)
            kinds = Set(string.(df.kind))
            append!(inputs, [series("neighbor_$(k)") for k in ("wind", "solar") if k in kinds])
        end
    end
    hydro = joinpath(run_dir, dir, "hydro_config.csv")
    isfile(hydro) && nrow(CSV.read(hydro, DataFrame)) > 0 && push!(inputs, series("neighbor_hydro"))
    return inputs
end

# A whole number of hours above 0, for the options horizon and interval
_hours(name, v) = v isa Real && !(v isa Bool) && isinteger(v) && v > 0 ? Int(v) :
                  error("$(name) must be a whole number of hours above 0, not $(repr(v))")

const OPTIONS = [
    # --- Required keys ---
    # sim_years is read by the run scripts and batch/job.py; src/FULL_SIMULATION.jl takes the year as an argument
    option("sim_years", nothing, "Required keys";
        summary="The years to simulate.",
        shown="none; the run scripts need it",
        values=[
            "one year: `1983`",
            "a list of years: `[1994, 2012, 2013]`",
            "a range of years: `{\"start\": 1982, \"end\": 2018}`",
        ],
        notes=[
            "The run scripts and `batch/job.py` read this key. `src/FULL_SIMULATION.jl` takes the year as an argument.",
        ]),
    option("load_scaling", REQUIRED, "Required keys";
        summary="Multipliers for the four load series, all four of which a run needs.",
        values=[
            "`base`: multiplies `load_baseline_<YEAR>.csv`",
            "`res`: multiplies `load_resstock_<YEAR>.csv`",
            "`com`: multiplies `load_comstock_<YEAR>.csv`",
            "`ev`: multiplies `load_ev_<YEAR>.csv`",
        ],
        details="""
            ```json
            "load_scaling": {"base": 1.0, "res": 0.0760, "com": 0.1000, "ev": 0.2166}
            ```""",
        notes=[
            """
                The series are in `time_series/<CLIMATE_SCENARIO>`. [Inputs](inputs.md) says what a
                multiplier of 1 means for each.""",
        ]),
    option("import_prices", REQUIRED, "Required keys";
        summary="The price of imports over the fixed-price ties, in \$/MWh.",
        values=[
            """
                one price each for `PJM`, `NEISO`, `IESO` and `HQ`, the values of the `interface` column
                of `config/grid/external_interconnects.csv`""",
        ],
        details="""
            ```json
            "import_prices": {"PJM": 50.0, "NEISO": 50.0, "IESO": 50.0, "HQ": 50.0}
            ```""",
        notes=[
            "A price is the same in every hour. A negative price is set to 0.",
            "Raise or lower the prices to test how much the results depend on imports.",
            """
                In `test_run` they are 50 \$/MWh, below the hydrogen units' marginal cost (about 178
                \$/MWh). The model therefore uses imports, up to the tie limits and transmission limits,
                before the hydrogen units.""",
            "The run prints the import prices and the hydrogen units' marginal costs when it starts.",
        ]),
    option("load_shed_penalty", REQUIRED, "Required keys";
        summary="The cost of unserved load, in \$/MWh.",
        values=[
            "a number: 5000 in `test_run`",
        ],
        notes=[
            "By default it is the cost of unserved load at each bus ([`shedding`](#shedding)).",
            """
                With [`shedding: "reference_bus"`](#shedding), unserved load has no location. The model lets supply fall
                short of load for the system as a whole, at one bus (the reference bus), and
                PowerSimulations sets the cost of that shortfall, not this key.""",
            """
                With [`soft_interface_limits: true`](#soft_interface_limits) and without
                [`interface_overload_cost`](#interface_overload_cost), the cost of exceeding an interface limit is this
                value divided by `base_power`.""",
        ]),
    option("fuel_price_file", REQUIRED, "Required keys";
        summary="The file of weekly fuel prices.",
        values=[
            "a path relative to the repository root: `time_series/fuelPriceWeekly_2023.csv` in `test_run`",
        ],
        inputs=(v, o, run_dir) -> [Input((:project, v, true))]),

    # --- Network and transmission ---
    option("transmission_ratings", "static", "Network and transmission";
        summary="Whether interface and line limits change from hour to hour with the weather.",
        values=[
            "`\"static\"`: each limit is the same in every hour",
            """
                `"dynamic"`: hourly ratios scale the limits of the interfaces inside New York and the
                ratings of the lines that have a rating of their own""",
        ],
        needs="""
            With `"dynamic"`: `interface_ratings_<YEAR>.csv` in `time_series/<CLIMATE_SCENARIO>`, and
            `line_ratings_<YEAR>.csv` if the lines' ratings should change too.
            `preprocessing/make_ratings.py` writes both.""",
        notes=[
            """
                In `test_run`'s network, only the border lines 29-37, 35-73 and 67-138 can have hourly ratings.
                They matter only with [`neighbor_buses: true`](#neighbor_buses): a default run does not build
                them, and with modeled neighbors the tie limits replace their ratings.""",
            "Without `line_ratings_<YEAR>.csv`, the lines' ratings stay static, and the run warns.",
            "The limit between PJM's two regions (`IF_14`) stays static.",
        ],
        check=(v, s) -> (v in ("static", "dynamic") ||
                         error("transmission_ratings must be \"static\" or \"dynamic\""); v),
        # without line_ratings_<year>.csv, the lines' ratings stay static, with a warning
        inputs=(v, o, run_dir) -> v == "dynamic" ?
            [series("interface_ratings"), series("line_ratings"; optional=true)] : Input[]),
    option("branch_flow_limits", "auto", "Network and transmission";
        summary="Whether the model writes flow limits for lines that have no rating.",
        values=[
            """
                `"auto"`: leaves those limits out, since they never bind, in a run with static ratings and no
                prices; otherwise the same as `"always"`""",
            "`\"always\"`: writes a flow limit for every line",
        ],
        notes=[
            """
                `"auto"` gives the same limits and solves faster: in tests with HiGHS, each step was 3
                to 5 times faster, with the same objective.""",
            """
                With `"auto"`, each rated line's limit appears in `interfaces.csv` as `BR_<branch>`, with `kind`
                `branch`. It cannot be exceeded.""",
            """
                [`transmission_ratings: "dynamic"`](#transmission_ratings) and [`price_duals:
                true`](#price_duals) keep the lines' own limits, because they need them: the first
                scales them by hour, and the second records their shadow prices.""",
            """
                A line with no rating in the network data has no limit under either value. Every line's
                flow is still computed and stored.""",
        ],
        check=(v, s) -> (v in ("auto", "always") || error("branch_flow_limits must be \"auto\" or \"always\""); v)),
    option("monitored_branches", "limited", "Network and transmission";
        summary="Which lines' flows are computed inside the optimization, the others being computed after it.",
        values=[
            """
                `"limited"`: only the lines that a limit uses, the lines that join two zones or regions,
                and parallel circuits""",
            "`\"all\"`: every line",
        ],
        notes=[
            """
                With [`branch_flow_limits`](#branch_flow_limits) at its default, both values give the same
                results, and `"limited"` is faster.""",
            """
                The other lines still carry power. `branch_flows.csv` has every line: the run computes
                the other lines' flows afterwards from the net injection at each bus.""",
            "`results.nc` (`results_detail: \"full\"`) has the monitored lines' flows only.",
            """
                If lines keep their own limits ([`branch_flow_limits`](#branch_flow_limits)),
                `"limited"` leaves out the limits of the unrated lines, which never bind. The model is
                then smaller, so the solver can stop at a different solution than with `"all"`, both
                within `mip_gap` of the optimum.""",
            "The [design note](design/options.md) lists which lines are monitored and gives a timing.",
        ],
        check=(v, s) -> (v in ("limited", "all") || error("monitored_branches must be \"limited\" or \"all\""); v)),
    option("interface_limits", DEFAULT_LIMITS, "Network and transmission";
        summary="Where the limits of New York's interfaces come from.",
        values=[
            """
                `"rna2026"`: NYISO's limits for 2030 to 2034, from its 2026 Reliability Needs
                Assessment, with the winter limit where it gives both a summer and a winter one""",
            "`\"rna2020\"`: NYISO's limits for 2024 to 2030, from its 2020 assessment",
            """
                a file name: a CSV file in the run's `config/grid`, whose limits replace those of
                `interfaceflow_limits.csv`""",
        ],
        needs="""
            A file needs the columns and interfaces of `interfaceflow_limits.csv`, with each `rating_lb` at
            most 0 and each `rating_ub` at least 0.""",
        notes=[
            """
                Where a table's limit differs from the one in the run's `interfaceflow_limits.csv`, the
                run uses the table's and warns.""",
            "`\"interfaceflow_limits.csv\"` keeps the run's own limits.",
            """
                The interface between `PJM_East` and `PJM_Rest` (`IF_14`) is not NYISO's, so it keeps its
                limits from `interfaceflow_limits.csv`.""",
            "GenXTools writes a limits file from a GenX solution.",
            "[Inputs](inputs.md) lists the limits, and `src/data/README.md` gives their sources.",
        ],
        check=(v, s) -> check_interface_limits(v),
        inputs=(v, o, run_dir) -> v in LIMIT_TABLES || v == "interfaceflow_limits.csv" ? Input[] :
                                  [run_table("config", "grid", v)]),
    option("soft_interface_limits", false, "Network and transmission";
        summary="Whether flows can exceed the limits of New York's interfaces at a penalty.",
        values=[
            "`false`: `IF_1` to `IF_16` are hard limits, which always hold",
            """
                `true`: a flow can exceed its limit, at the cost that
                [`interface_overload_cost`](#interface_overload_cost) sets""",
        ],
        notes=[
            """
                With `false`, load that the limits keep power from reaching goes unserved where it is
                ([`shedding`](#shedding)).""",
            """
                With `false` and `shedding: "reference_bus"`, load behind a binding interface cannot go
                unserved where it is, so steps may have no solution. The run warns.""",
            """
                The limits on the ties to the neighbors are hard under both values, except the import corridors of
                a run with [`neighbor_buses: true`](#neighbor_buses), which can be exceeded at the penalty.""",
        ],
        check=(v, s) -> (v isa Bool || error("soft_interface_limits must be true or false"); v)),
    option("interface_overload_cost", nothing, "Network and transmission";
        summary="The cost of exceeding an interface limit, in \$/MWh, in a run that allows it.",
        shown="none: `load_shed_penalty / base_power`",
        values=[
            "a number, in \$/MWh",
        ],
        needs="[`soft_interface_limits: true`](#soft_interface_limits); by default no limit can be exceeded.",
        notes=[
            """
                Without this key, exceeding a limit costs `load_shed_penalty / base_power` \$/MWh. In `test_run`
                that would be 50 \$/MWh, far less than unserved load (5,000 \$/MWh), so the model would exceed
                a limit before it left load unserved.""",
        ]),
    option("neighbor_buses", false, "Network and transmission";
        summary="Whether a run with fixed-price trade builds the neighbors' buses.",
        values=[
            "`false`: the network ends at New York's border buses",
            "`true`: the run builds the buses of ISO-NE, PJM and IESO and the lines to them",
        ],
        notes=[
            """
                A run with [`neighbors: "modeled"`](#neighbors) always builds them, and stops if you set this key
                to `false`.""",
            """
                With `true` and fixed-price trade, the neighbors' buses have no load or generators. Part of New
                York's own power then flows out over one border line and back over another (loop flow).""",
            """
                The lowest ratings on the border lines (200 MW on 29-37, 315 MW on 66-134 and 450 MW on
                48-100) then limit transfers inside New York, such as from Niagara to New York City.""",
        ],
        check=(v, s) -> (v isa Bool || error("neighbor_buses must be true or false"); v)),

    # --- Neighbors and ties ---
    option("neighbors", "fixed_price", "Neighbors and ties";
        summary="How ISO-NE, PJM and Ontario are represented.",
        values=[
            """
                `"fixed_price"`: each neighbor sells imports and takes exports at set prices, at New York's
                border buses""",
            "`\"modeled\"`: each neighbor has its own load, generators and storage on its own buses",
        ],
        needs="""
            With `"modeled"`: [`shedding: "every_bus"`](#shedding), the default; the tables in `config/neighbors/` and
            the `neighbor_*_<YEAR>.csv` series. [Neighbors](neighbors.md) lists them.""",
        notes=[
            """
                With `"modeled"`, PJM is two regions, `PJM_East` and `PJM_Rest`, and the links in
                `config/grid/hvdc_config.csv` are built.""",
            "Hydro-Québec stays fixed-price trade under both values.",
            """
                Only New York's load, wind and solar set the reserve requirements, and only New York's
                units provide reserves.""",
            "Unserved load in the neighbors is reported separately from New York's.",
        ],
        check=(v, s) -> (v in ("fixed_price", "modeled") ||
                         error("neighbors must be \"fixed_price\" or \"modeled\", not $(repr(v))"); v),
        inputs=(v, o, run_dir) -> v == "modeled" ? _neighbor_inputs(run_dir) : Input[]),
    option("neighbor_ev", false, "Neighbors and ties";
        summary="Adds electric-vehicle charging to the modeled neighbors' load.",
        values=[
            "`false`: the neighbors' load is `neighbor_load_<YEAR>.csv` alone",
            "`true`: each region's column of `neighbor_ev_<YEAR>.csv` is added to its load",
        ],
        needs="""
            With `true`: the series `neighbor_ev_<YEAR>.csv`, in MW, with the columns of
            `neighbor_load_<YEAR>.csv`.""",
        notes=[
            "The EV load is split over a region's buses in the same shares as its other load.",
            "The monthly load factors do not multiply it.",
            "With fixed-price trade the key has no effect.",
        ],
        check=(v, s) -> (v isa Bool || error("neighbor_ev must be true or false, not $(repr(v))"); v),
        inputs=(v, o, run_dir) -> v && o["neighbors"] == "modeled" ? [series("neighbor_ev")] : Input[]),
    option("neighbor_renewables", "units", "Neighbors and ties";
        summary="Whether the modeled neighbors' wind, solar and hydro units are merged by bus.",
        values=[
            "`\"units\"`: each row of the neighbors' tables is a unit",
            "`\"bus\"`: each bus has one wind unit, one solar unit and one hydro unit",
        ],
        needs="[`neighbors: \"modeled\"`](#neighbors).",
        notes=[
            """
                A merged unit has the summed capacity of its units and their capacity factors, averaged
                with capacity as the weight. The energy available at the bus is unchanged, and the model
                is smaller.""",
            "`zonal.nc` and `unit_summary.csv` report the merged wind and solar units as the types `wind` and `solar`.",
        ],
        check=(v, s) -> (v in ("units", "bus") ||
                         error("neighbor_renewables must be \"units\" or \"bus\", not $(repr(v))"); v)),
    option("tie_limits", DEFAULT_LIMITS, "Neighbors and ties";
        summary="The limits on trade with ISO-NE, PJM and Ontario.",
        values=[
            """
                `"rna2026"`: NYISO's limits from its 2026 Reliability Needs Assessment, with the winter limit
                where it gives both a summer and a winter one""",
            "`\"rna2020\"`: NYISO's limits from its 2020 assessment",
            """
                a file name that ends in `_{year}.csv`, such as `"tie_limits_{year}.csv"`: hourly import
                and export caps for each fixed-price tie""",
        ],
        needs="""
            A file name needs that series for the run's year in `time_series/<CLIMATE_SCENARIO>`
            (`tie_limits_<YEAR>.csv`), with the MW columns `<tie>_import` and `<tie>_export`, where `<tie>`
            is the tie's name in the model, such as `Source_HQ_D_48`.""",
        notes=[
            "With fixed-price trade, the table caps the imports and exports of each tie to ISO-NE, PJM and IESO.",
            """
                With modeled neighbors, the table's limits are hard limits on the flow into and out of
                New York on each border line and link, and on the groups of lines that NYISO limits
                together. They replace the border lines' ratings and the links' limits in
                `hvdc_config.csv`.""",
            "Hydro-Québec's ties keep their caps in `external_interconnects.csv` under both tables.",
            """
                A file's caps apply within the caps of `external_interconnects.csv`. With modeled
                neighbors, a file caps only Hydro-Québec's ties, and the ties to ISO-NE, PJM and IESO
                take the limits of `"rna2026"`.""",
            "GenXTools' `ties` writes a file from a GenX solution's flows.",
            "`src/data/README.md` describes the tables and their sources.",
        ],
        check=(v, s) -> check_tie_limits(v),
        inputs=(v, o, run_dir) -> is_tie_file(v) ? [series(tie_series(v))] : Input[]),
    option("tie_hurdle", 0.0, "Neighbors and ties";
        summary="A cost on the net flow between New York and each modeled neighbor, in \$/MWh.",
        values=[
            "a number of at least 0",
        ],
        needs="A value above 0 needs [`neighbors: \"modeled\"`](#neighbors).",
        notes=[
            """
                The cost applies to the net flow between New York and each of ISO-NE, PJM and IESO, in
                either direction. The objective includes it.""",
            """
                Unserved load costs the same in every region. At 0, the model is therefore indifferent
                between shedding load in New York and in a neighbor, and it can send power to a neighbor
                that is shedding while New York sheds too.""",
            """
                With a cost, a region that is shedding keeps its own power, as an operator cuts exports
                before it sheds its own load. Power still flows wherever the price difference exceeds
                the cost.""",
            "It has no effect on a scheduled flow ([`scheduled_ties`](#scheduled_ties)).",
        ],
        check=(v, s) -> (v isa Real && !(v isa Bool) && v >= 0 ||
                         error("tie_hurdle must be a non-negative number (\$/MWh)"); Float64(v))),
    option("scheduled_ties", false, "Neighbors and ties";
        summary="Fixes the flow of fixed-price ties to an hourly schedule.",
        values=[
            "`false`: the model chooses each tie's imports and exports",
            "`true`: each tie with a column in `tie_schedule_<YEAR>.csv` follows that column in every hour",
        ],
        needs="""
            With `true`: `tie_schedule_<YEAR>.csv`, with a `datetime` column as in
            `tie_limits_<YEAR>.csv`, then one MW column per tie, such as `Source_HQ_D_48`. Positive is into
            New York.""",
        notes=[
            "A scheduled flow costs nothing, and the caps of [`tie_limits`](#tie_limits) no longer apply to it.",
            "A schedule above the tie's caps in `external_interconnects.csv` is followed, with a warning.",
            "A tie without a column is unchanged.",
            "With modeled neighbors, only Hydro-Québec's ties are fixed-price ties.",
        ],
        check=(v, s) -> (v isa Bool || error("scheduled_ties must be true or false"); v),
        inputs=(v, o, run_dir) -> v ? [series("tie_schedule")] : Input[]),
    option("cut_scheduled_exports", false, "Neighbors and ties";
        summary="Lets the model cut a scheduled export to avoid unserved load.",
        values=[
            "`false`: the schedule holds even while load goes unserved",
            "`true`: the model can cut a scheduled export, by any amount in any hour, at half of `load_shed_penalty`",
        ],
        needs="""
            `true` needs [`scheduled_ties: true`](#scheduled_ties) and
            [`shedding: "every_bus"`](#shedding), the default.""",
        notes=[
            """
                The model cuts an export where a MWh of it saves more than half a MWh of unserved load.
                The load can be in New York or in a modeled neighbor, in that hour or, through storage,
                in another.""",
            """
                In `test_run`, a cut would cost 2,500 \$/MWh and a reserve shortfall costs 1,000 \$/MWh, so the
                model runs short of reserves before it cuts an export.""",
            "Scheduled imports are never cut.",
            "The cut is `export_cap_mw` less `export_mw` in `ties.csv`.",
            """
                A cut can set prices near its cost. `price_summary` leaves out hours priced above its
                threshold, 1,000 \$/MWh by default.""",
            "The [design note](design/options.md) compares the rule with NYISO's.",
        ],
        check=(v, s) -> (v isa Bool || error("cut_scheduled_exports must be true or false"); v)),
    option("export_price", 0.01, "Neighbors and ties";
        summary="What an export over a fixed-price tie earns, in \$/MWh.",
        values=[
            "a number of at least 0",
        ],
        notes=[
            "At the default, 0.01, the model exports only output it cannot use in New York.",
            """
                The run warns if the price is above the cheapest import price. The model could then
                import power and export it again for a profit, up to the tie limits and transmission
                limits.""",
        ],
        check=(v, s) -> (v isa Real && v >= 0 || error("export_price must be a non-negative number (\$/MWh)"); v)),
    option("import_co2_rates", nothing, "Neighbors and ties";
        summary="The CO2 emission rate of imports over the fixed-price ties, by neighbor, in t/MWh.",
        shown="none: the emissions of these imports are not modeled",
        values=[
            "`null`: the emissions of these imports are not modeled, and the emissions tables leave them blank",
            "a rate of at least 0 for any of the neighbors in `import_prices`",
        ],
        details="""
            The form, with made-up numbers:

            ```json
            "import_co2_rates": {"PJM": 0.4, "HQ": 0.0}
            ```""",
        notes=[
            """
                A neighbor without a rate is not the same as a neighbor with a rate of 0. The emissions
                of its imports stay blank, and the totals leave them out.""",
            """
                The rates don't change how the model runs. `scripts/co2_attribution.jl` uses them to find
                the emissions of the electricity New York consumes
                ([Analysis](analysis.md#emissions-of-new-yorks-consumption)).""",
            "With `neighbors: \"modeled\"`, only Hydro-Québec's rate is used. The others have modeled emissions.",
            "A rate of 1,000 lb/MWh is 0.454 t/MWh.",
        ],
        check=(v, s) -> check_import_co2_rates(v; neighbors=keys(s["import_prices"]))),
    option("one_way_trade", true, "Neighbors and ties";
        summary="Whether a fixed-price tie is kept from importing and exporting in the same hour.",
        values=[
            """
                `true`: an on/off variable per tie and hour allows only one direction, which makes each
                step a mixed-integer problem""",
            """
                `false`: no such variable; each step is then a linear problem, unless `one_way_storage`,
                `thermal_formulation: "basic_uc"` or `thermal_commitment: "ny_whole"` adds on/off or whole-number
                variables""",
        ],
        check=(v, s) -> (v isa Bool || error("one_way_trade must be true or false"); v)),

    # --- Load and shedding ---
    option("ny_load_multiplier", 1.0, "Load and shedding";
        summary="Multiplies New York's load after `load_scaling`.",
        values=[
            "a number of at least 0: `1.05` raises the load of every New York bus by 5% in every hour",
        ],
        notes=[
            "Use it in a sensitivity run to change the load by a share without restating the run's `load_scaling`.",
            "Distributed solar, small hydro and the neighbors' load are unchanged.",
        ],
        check=(v, s) -> begin
            v isa Real && !(v isa Bool) && isfinite(v) && v >= 0 ||
                error("ny_load_multiplier must be a number of at least 0, not $(repr(v))")
            Float64(v)
        end),
    option("added_loads", Any[], "Load and shedding";
        summary="Adds loads at single buses, such as a data center.",
        values=[
            "`name`: the load's name, which no other added load has",
            "`bus`: its bus, a `busIdx` of `config/grid/bus_config.csv` in New York",
            """
                `mw`: its load in every hour. Leave it out for a load that changes from hour to hour, whose
                MW are then read from a file""",
            """
                `value`: for a load that cuts back when power is expensive, what a MWh is worth to it, in \$/MWh.
                While power at its bus costs more than this, the load cuts back, as far as `min_level`. It must be
                below `load_shed_penalty`""",
            "`min_level`: with `value`, the share of its load that it never cuts, from 0 to 1. The default is 0",
            """
                `ramp_cost`: with `value`, the cost of changing the cut from one hour to the next, up or down, in \$
                per MW of change. The load may then not cut back for a short price rise. The default is 0""",
            """
                `shift_fraction`: for a load that can move in time, the share of each hour's load that can, from 0 to
                1. It needs one or both of the windows below""",
            """
                `max_advance_hours`, `max_delay_hours`: with `shift_fraction`, the most hours that load can be served
                before its own hour or after it, as whole numbers below `horizon`. The default is 0""",
        ],
        needs="""
            For a load without `mw`: the series `load_added_<YEAR>.csv`, in MW, with a column named after the
            load.""",
        details="""
            The value is a list with one object per load:

            ```json
            "added_loads": [
              {"name": "data center", "bus": 80, "mw": 1000},
              {"name": "chip factory", "bus": 51},
              {"name": "electrolyzer", "bus": 50, "mw": 200, "value": 55, "min_level": 0.1},
              {"name": "computing", "bus": 80, "mw": 300, "shift_fraction": 0.5, "max_delay_hours": 8}
            ]
            ```

            The data center uses 1,000 MW in every hour, and the chip factory's load comes from a file. The
            electrolyzer uses 200 MW while power costs less than \$55/MWh and 20 MW while it costs more. Up to half
            of the computing load's use in each hour can wait for up to 8 hours.""",
        notes=[
            """
                New York's own load series are by zone, and ACORN spreads them over each zone's buses by fixed
                shares. A load added to one of those series is spread in the same way.""",
            "[`load_scaling`](#load_scaling) and [`ny_load_multiplier`](#ny_load_multiplier) don't change added loads.",
            "An added load counts as part of its zone's load in the results, and it can go unserved like any other.",
            """
                No line inside New York has a limit of its own. A load's bus matters because it decides how the load's
                power splits over the interfaces between zones.""",
            """
                An electrolyzer's `value` is the price of its hydrogen divided by the electricity it needs: at \$3/kg
                and 55 kWh/kg, about \$55/MWh.""",
            """
                A load that cuts back doesn't make up for the energy later, and one that moves uses all of it. A load
                can have `value` or `shift_fraction`, but not both. For a site that does both, enter two loads at the
                same bus.""",
            """
                A load that cuts back can run at any level from `min_level` to its full load. A plant that must either
                run above some level or shut down can't be represented.""",
            """
                A load with `shift_fraction` moves by the same rules as [`flexible_demand`](#flexible_demand). Load
                still owed at the end of a step can be served up to `max_delay_hours` - 1 hours later than its window
                allows.""",
            """
                With `neighbors: "fixed_price"`, imports often set New York's price. In those hours, a load whose
                `value` is below the import price cuts back, and one whose `value` is above it doesn't.
                [`neighbors: "modeled"`](#neighbors) gives prices that follow the neighbors' own costs.""",
            """
                `added_loads.csv` and `added_loads_hourly.csv` in the results give what each load used and how much it
                cut or moved.""",
        ],
        check=(v, s) -> added_load_settings(v, _hours("horizon", s["horizon"])),
        inputs=(v, o, run_dir) -> any(l -> l.mw === nothing, v) ? [series("load_added")] : Input[]),
    option("flexible_demand", nothing, "Load and shedding";
        summary="The share of EV and residential heat-pump load that the model can serve earlier or later.",
        shown="on, with the values below",
        values=[
            "`ev` and `res`: the EV load and the residential load, which is the load that heat pumps add",
            "`fraction`: the flexible share of the component's load, from 0 to 1; 0 turns the component off",
            """
                `max_advance_hours`, `max_delay_hours`: how many hours early or late the load can be
                served, as whole numbers below `horizon`""",
        ],
        details="""
            The defaults:

            ```json
            "flexible_demand": {
              "ev":  {"fraction": 0.20, "max_advance_hours": 6, "max_delay_hours": 6},
              "res": {"fraction": 0.10, "max_advance_hours": 4, "max_delay_hours": 4}
            }
            ```""",
        notes=[
            """
                Flexible demand is on unless `simulation.json` sets both fractions to 0. A component or
                field that the key leaves out takes its default.""",
            "The defaults come from NYSERDA's State Energy Plan (2040, Current Policy case).",
            """
                At each load bus, a component's flexible load in an hour is `fraction` times its part of
                the bus's load. Moving it loses no energy.""",
            "Each MWh moved costs 0.01 \$/MWh, so that the model does not move load between hours of equal cost.",
            """
                No bus's load goes below 0, and a component adds at most its largest flexible load at
                the bus in any hour.""",
            """
                Load still owed at the end of a step is served within `max_delay_hours` of the next
                step's start, which can be up to `max_delay_hours` - 1 hours later than its own window
                allows.""",
            """
                `flexible_demand.csv` in the results lists the energy moved at each bus.
                `src/flexible_demand.jl` gives the formulation, and the [design note](design/options.md)
                the values for other years.""",
        ],
        check=(v, s) -> flexible_demand_settings(v, _hours("horizon", s["horizon"]))),
    option("shedding", "every_bus", "Load and shedding";
        summary="Where load can go unserved.",
        values=[
            """
                `"every_bus"`: at the bus where it is. Every load bus gets a `Shed_<bus>` unit that stands for
                unserved load, at `load_shed_penalty` \$/MWh""",
            """
                `"reference_bus"`: at one bus, the reference bus, for the whole system, so the results don't show
                where load went unserved""",
        ],
        notes=[
            """
                With `"every_bus"`, load that cannot be met goes unserved where it is, such as inside a zone
                whose imports are at their limit.""",
            "In each hour a `Shed_` unit sheds at most its bus's load, after flexible demand has moved any.",
            "In `results.nc`, the `Shed_` units appear among the thermal units.",
            """
                [`neighbors: "modeled"`](#neighbors) and [`cut_scheduled_exports`](#cut_scheduled_exports) need
                `"every_bus"`.""",
            """
                With hard interface limits (the default, [`soft_interface_limits: false`](#soft_interface_limits)),
                `"reference_bus"` can leave steps with no solution, and the run warns.""",
        ],
        check=(v, s) -> (v in ("every_bus", "reference_bus") ||
                         error("shedding must be \"every_bus\" or \"reference_bus\", not $(repr(v))"); v)),

    # --- Thermal units ---
    option("thermal_formulation", "full_load_dispatch", "Thermal units";
        summary="How thermal units' output is limited and priced.",
        values=[
            """
                `"full_load_dispatch"`: a unit runs anywhere from 0 to its capacity (`Pmax`), and each MWh is
                priced at the unit's heat rate at full output. Nuclear units have a minimum output
                ([Nuclear output](nuclear.md))""",
            """
                `"basic_dispatch"`: every thermal unit, nuclear and hydrogen units included, runs at or
                above its minimum output (`Pmin`) in every hour""",
            "`\"dispatch_no_min\"`: a unit runs anywhere from 0 to its capacity",
            "`\"basic_uc\"`: PowerSimulations' basic unit commitment, with an on/off variable per unit and hour",
        ],
        notes=[
            """
                Only `"full_load_dispatch"` has minimum outputs for nuclear units, `thermal_derating` and
                `thermal_commitment`.""",
            """
                With `"basic_dispatch"`, no unit can turn off, which overstates the output of units kept for
                reliability, such as a large gas fleet.""",
            """
                Under `"full_load_dispatch"`, a MWh costs the fuel price times (`HeatRateLM_1` + `HeatRateLM_0` /
                `Pmax`), and the outputs count fuel and CO2 at that rate. The run stops if a unit's rate is not
                positive.""",
            "Under `\"dispatch_no_min\"`, the objective charges only `HeatRateLM_1`.",
            """
                Without [`thermal_commitment`](#thermal_commitment), `"full_load_dispatch"` has no start costs and
                no minimum up or down times.""",
            """
                For unit commitment, `"basic_uc"` gives each row of the thermal tables one on/off variable per
                hour: the whole row is on, at or above its `Pmin`, or off. The units have no start costs, and
                their minimum times on and off are one hour. It applies to the neighbors' thermal units too.""",
            """
                `"full_load_dispatch"` with [`thermal_commitment`](#thermal_commitment) instead counts the
                units on within each row, with start costs, minimum hours on and off and ramp limits.""",
            "`src/model/full_load_dispatch.jl` gives the formulation.",
        ],
        check=(v, s) -> (v in THERMAL_FORMULATION_NAMES ||
                         error("thermal_formulation must be one of $(sort(collect(THERMAL_FORMULATION_NAMES)))"); v)),
    option("output_floor", "practice", "Thermal units";
        summary="Which minimum output applies to units that must keep running, such as nuclear units.",
        values=[
            """
                `"practice"`: the column `floor_practice` of the unit tables. A New York nuclear unit without a
                value runs at full output""",
            """
                `"engineering"`: the column `floor_engineering`. A New York nuclear unit without a value runs at
                50% of its capacity or more""",
            "`\"none\"`: no minimum",
        ],
        needs="""
            [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation); otherwise the run ignores
            the key, with a warning.""",
        notes=[
            "A floor is the smallest share of its capacity that a unit produces in any hour.",
            "[Nuclear output](nuclear.md) explains the default and says when to choose a lower floor.",
            """
                The columns are in `nuclear_config.csv` and the neighbors' `thermal_config.csv`. A neighbor's
                unit without a value has no floor.""",
            """
                The practice floor is the output a plant runs at in operation: its available capacity
                less any output it can reduce while still running. The engineering floor, the lowest
                output a unit can hold, is for sensitivity runs.""",
            "Cite the source of each nonzero floor beside it, in a source column or the run's README.",
            "[`ny_nuclear_floor`](#ny_nuclear_floor) replaces the column for New York's nuclear units.",
        ],
        check=(v, s) -> (v in OUTPUT_FLOORS ||
                         error("output_floor must be one of $(join(repr.(OUTPUT_FLOORS), ", ")), not $(repr(v)); " *
                               "a fraction of Pmax for New York's nuclear units goes in ny_nuclear_floor"); v)),
    option("ny_nuclear_floor", nothing, "Thermal units";
        summary="One floor for every New York nuclear unit, as a share of its capacity.",
        shown="none: `output_floor` sets the floors",
        values=[
            "a number from 0 to 1: `0` gives the units no floor, and `1.0` holds each at its capacity in every hour",
        ],
        needs="""
            [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation); otherwise the run ignores
            the key, with a warning.""",
        notes=[
            "It applies to each row of `nuclear_config.csv`, in place of the column that `output_floor` names.",
            "With modeled neighbors, the neighbors' units keep their floors from that column.",
            "`timing.json` records each unit's floor.",
        ],
        check=(v, s) -> check_ny_nuclear_floor(v)),
    option("floor_ramp", Dict{String, Any}(), "Thermal units";
        summary="The most that the output of a unit with a floor changes in an hour, by unit type.",
        shown="no entries",
        values=[
            """
                for each unit type, the largest rise (`up`) and fall (`down`) in an hour, as shares of
                capacity""",
        ],
        needs="""
            [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation); otherwise the run ignores
            the key, with a warning.""",
        details="""
            ```json
            "floor_ramp": {"nuclear": {"up": 0.25, "down": 0.25}}
            ```""",
        notes=[
            """
                In the example, a nuclear unit's output changes by at most 25% of its capacity in an hour.""",
            "A unit with a floor whose type has no entry keeps the ramp limit of its table (`maxRamp10`).",
        ],
        check=(v, s) -> (v isa AbstractDict || error("floor_ramp must map unit types to {\"up\": u, \"down\": d}"); v)),
    option("thermal_derating", "none", "Thermal units";
        summary="Whether forced outages, air temperature or both reduce thermal units' capacity.",
        values=[
            "`\"none\"`: every unit's full capacity (`Pmax`) is available in every hour",
            """
                `"outages"`: each unit loses a share of its capacity to forced (unplanned) outages. The
                share depends on the hour's temperature""",
            """
                `"ambient"`: a unit's capacity is its winter rating in the cold, and usually falls as the
                air in its zone or region warms""",
            "`\"both\"`: the outage rates apply to the capacity at the hour's temperature",
        ],
        needs="""
            every value except `"none"` needs
            [`thermal_formulation: "full_load_dispatch"`](#thermal_formulation) and the series
            `temperature_<YEAR>.csv`; with `overlap_days`, the previous and next years' files too. `"ambient"`
            and `"both"` also need `config/gen/rating_temperatures.csv` and the columns `winter_mw` and
            `summer_mw` in the thermal unit tables ([Inputs](inputs.md)).""",
        notes=[
            """
                In each hour a unit produces at most its available capacity, less its upward reserves. A
                unit with a floor produces at least its floor times the available share.""",
            """
                It applies to the units of `thermal_config.csv`, `nuclear_config.csv` and
                `hydrogen_config.csv` and, with modeled neighbors, to the neighbors' thermal units.""",
            """
                With `"outages"` and `"both"`, [`outage_severity`](#outage_severity) sets how much capacity
                is out. The outage rates are those of PJM's generators in 1995 to 2018, by generator type and
                temperature from -15 to 35 °C (Table 5 of
                [Murphy, Lavin and Apt 2020](https://doi.org/10.1016/j.apenergy.2019.114424)).""",
            """
                Combined cycles and hydrogen units take the combined-cycle rates; combustion turbines
                and jet engines the combustion-turbine rates; internal combustion units the diesel
                rates; steam turbines the steam rates; and nuclear units the nuclear rates.""",
            """
                The rates include outages for lack of fuel, so a run that also limits the fuel supply
                counts some shortages twice. They can understate outages in extreme cold.""",
            """
                The rates leave out the routine loss of capacity in hot air, so `"both"` does not count it
                twice.""",
            """
                With `"ambient"` and `"both"`, capacity is the winter rating at and below the winter
                temperature, `winter_c` in `rating_temperatures.csv`. Above it, capacity follows the
                straight line through the two ratings, which continues past the summer temperature,
                `summer_c`. Neither rating may be above `Pmax`.""",
            """
                If a unit's summer rating is above its winter rating, its capacity stays at the summer
                rating in hours hotter than the summer temperature.""",
            """
                A temperature file whose `datetime` column does not hold ACORN's 2019 timestamps, or
                with a value outside -60 to 60 °C, stops the run. The log prints the mean and lowest
                available share of each fleet (New York, ISO-NE, IESO and PJM).""",
            """
                The [design note](design/options.md) explains how the outage rates are used.
                `src/model/thermal_ratings.jl` gives the details of capacity by temperature.""",
        ],
        check=(v, s) -> (v in THERMAL_DERATINGS ||
                         error("thermal_derating must be one of $(join(repr.(THERMAL_DERATINGS), ", ")), not " *
                               "$(repr(v)); the outages' severity goes in outage_severity"); v),
        inputs=(v, o, run_dir) -> v == "none" ? Input[] :
            v == "outages" ? [series("temperature")] :
            [series("temperature"), run_table("config", "gen", "rating_temperatures.csv")]),
    option("outage_severity", 0.5, "Thermal units";
        summary="How much thermal capacity is out of service, where the run models forced outages.",
        values=[
            """
                a number above 0 and below 1; higher means more capacity out. At `0.5`, each unit loses the
                average share for its type at the hour's temperature. At `0.9`, each fleet loses, in every
                hour, an amount of capacity that would be exceeded one time in ten, which is a stress case
                and not an expected year""",
        ],
        needs="""
            [`thermal_derating`](#thermal_derating) `"outages"` or `"both"`; otherwise the run ignores the key,
            with a warning.""",
        notes=[
            "The fleets are New York, ISO-NE, IESO and PJM.",
            "The [design note](design/options.md) explains how the amount is computed.",
        ],
        check=(v, s) -> (v isa Real && !(v isa Bool) && 0 < v < 1 ||
                         error("outage_severity must be a number between 0 and 1 (such as 0.5 or 0.9), not " *
                               "$(repr(v))"); Float64(v))),
    option("thermal_commitment", "none", "Thermal units";
        summary="Whether the model decides which thermal units are on (unit commitment).",
        values=[
            "`\"none\"`: a unit without a floor can run at any output from 0 to its capacity in any hour",
            """
                `"fractional"`: the numbers of units on, started and stopped can be fractions, so
                commitment adds no integer variables""",
            "`\"ny_whole\"`: New York's numbers of units are whole, and the neighbors' are fractional",
        ],
        needs="""
            `"fractional"` and `"ny_whole"` need [`thermal_formulation:
            "full_load_dispatch"`](#thermal_formulation).""",
        notes=[
            """
                With commitment, a unit that is on runs between its minimum output and its capacity. It
                stays on or off for a minimum number of hours, ramps within a limit and pays for each
                start.""",
            """
                A unit with commitment provides reserves only while on. Quick-start units can also
                provide them while off.""",
            """
                Each row of the thermal tables stands for a group of identical units. Their number is
                the row's capacity divided by `unit_mw` for its type and fuel in
                [`commitment_parameters`](#commitment_parameters), rounded, and at least one.""",
            "Rows under 20 MW, nuclear units and biomass units run without commitment.",
            """
                With `"ny_whole"`, each step is a mixed-integer problem, solved to `mip_gap` within `time_limit`. It
                is then solved again with the on/off decisions fixed, to give the prices.""",
            """
                Both values take longer to solve. For a portfolio with modeled neighbors, with Gurobi on one
                core, a year takes roughly 40 minutes without commitment, roughly 6 hours with `"fractional"`
                and roughly 15 hours with `"ny_whole"`.""",
            """
                With [`thermal_derating`](#thermal_derating), the minimum and maximum
                output of the units that are on shrink with the hour's available share of capacity.""",
            """
                Each step starts from the units that the last step left on, started or stopped. For the first
                step, the model chooses which units were on before it, and none has just started or stopped.
                [`overlap_days`](#overlap_days) gives a year a realistic start.""",
            """
                Each MWh is priced at the unit's heat rate at full output, even at part load. The
                objective includes the cost of starts, but the CO2 and fuel outputs leave out the fuel
                that starts burn.""",
            """
                `commitment.nc` holds the capacity that is on and the capacity that starts in each hour.
                `commitment_steps.csv` holds the solve times of each step ([Outputs](outputs.md)).""",
            """
                `src/model/thermal_commitment.jl` gives the constraints, which follow the unit
                commitment in [C4.jl](https://github.com/NatLabRockies/C4.jl).""",
        ],
        check=(v, s) -> v in COMMITMENT_MODES ? v :
                        error("thermal_commitment must be one of $(join(repr.(COMMITMENT_MODES), ", "))")),
    option("commitment_parameters", nothing, "Thermal units";
        summary="The table of unit commitment parameters, by unit type and fuel.",
        shown="none: ACORN's table",
        values=[
            "`null`: ACORN's own table, `src/data/commitment_parameters.csv`",
            "a file name: a CSV file in the run's `config/gen` with the same columns",
        ],
        needs="""
            A file is read only with [`thermal_commitment`](#thermal_commitment); otherwise the run ignores
            the key, with a warning.""",
        details="""
            The table has one row per unit type and fuel:

            | Column | Meaning |
            |---|---|
            | `unit_type`, `fuel` | the `UnitType` and `FuelType` of the thermal tables; `Combined Cycle` and `Hydrogen` for New York's hydrogen units |
            | `unit_mw` | the typical size of one unit, in MW |
            | `min_output` | the minimum output, as a share of capacity |
            | `hours_on`, `hours_off` | the fewest hours a unit stays on and off |
            | `ramp` | the most a unit's output changes in an hour, as a share of capacity |
            | `quick_start` | `true` for units that can provide reserves while off |
            | `start_cost_per_mw` | the cost of a start, in \$/MW, without its fuel |
            | `start_fuel_mmbtu_per_mw` | the fuel a start burns, in MMBtu/MW, priced at the unit's fuel price |""",
        notes=[
            "A unit whose own table has a `Pmin` above 0 keeps that in place of `min_output`.",
            "A row without values is for units that run without commitment.",
            "The run stops if a unit of 20 MW or more has a type and fuel that the table lacks.",
            "`src/data/README.md` gives the sources of ACORN's table.",
        ],
        check=(v, s) -> v === nothing || (v isa AbstractString && endswith(v, ".csv") && basename(v) == v) ? v :
                        error("commitment_parameters must be null or the name of a CSV file in config/gen, not " *
                              repr(v)),
        inputs=(v, o, run_dir) -> v === nothing || o["thermal_commitment"] == "none" ? Input[] :
                                  [run_table("config", "gen", v)]),
    option("heat_rate_basis", "hhv", "Thermal units";
        summary="Whether the unit tables give heat rates at the higher or the lower heating value.",
        values=[
            "`\"hhv\"`: the heat rates are at the higher heating value (HHV), and the run uses them as given",
            """
                `"lhv"`: the heat rates are at the lower heating value (LHV), and the run multiplies
                each by its fuel's ratio of higher to lower heating value""",
        ],
        notes=[
            """
                The heat rates, in MMBtu per MWh, are `HeatRateLM_1` and `HeatRateLM_0` of
                `thermal_config.csv` and of the neighbors' `thermal_config.csv`, and
                `hydrogen_heat_rate` of `hydrogen_config.csv`.""",
            """
                ACORN's CO2 factors are per MMBtu at the higher heating value, and it takes every fuel
                price to be per HHV MMBtu too, as U.S. fuel prices are quoted.""",
            """
                Use `"lhv"` for a sensitivity run on inputs whose basis is not stated. Each fuel-burning
                unit's fuel use, fuel cost and CO2 per MWh then rise by its fuel's ratio, in the
                dispatch and in every output.""",
            """
                The ratios are 1.108 for natural gas and renewable natural gas, 1.070 for fuel oil and
                kerosene, 1.054 for coal and 1.183 for hydrogen.""",
            """
                A neighbor's unit with a constant cost (`COST_1`), a positive `HeatRateLM_1` and a fuel
                that has a ratio has its `COST_1` multiplied too. Nuclear and biomass units are
                unchanged.""",
            """
                With `"lhv"`, the run stops if a fuel has no ratio and is burned by one of New York's
                thermal units other than biomass, or by a neighbor's unit with a `fuel_price_column`.""",
            """
                The [design note](design/options.md) gives the sources of the ratios and what is known
                of the inputs' basis.""",
        ],
        check=(v, s) -> (v in HEAT_RATE_BASES || error("heat_rate_basis must be \"hhv\" or \"lhv\""); v)),
    option("ny_gas_fuel", "gas", "Thermal units";
        summary="The fuel that New York's gas units burn.",
        values=[
            "`\"gas\"`: natural gas, at the zone's gas price in `fuel_price_file`",
            "`\"rng\"`: renewable natural gas (biogas upgraded to pipeline quality), at `rng_fuel_price` in every hour",
        ],
        needs="`\"rng\"` needs [`rng_fuel_price`](#rng_fuel_price).",
        notes=[
            """
                The gas units are those with `FuelType` Natural Gas or NG in `thermal_config.csv`. Their
                heat rates are the same with both fuels.""",
            """
                With `"rng"`, `zonal.nc`, `unit_summary.csv` and `co2_by_unit.csv` label their fuel
                `rng` and count their CO2 as biogenic: in `co2_biogenic_t`, not in `co2_t`. The factor
                is EPA's 52.07 kg/MMBtu for biogas.""",
            """
                New York's hydrogen units keep the fuel that [`hydrogen_fuel`](#hydrogen_fuel) sets, and
                the neighbors' units keep theirs.""",
        ],
        check=(v, s) -> (v in NY_GAS_FUELS || error("ny_gas_fuel must be \"gas\" or \"rng\", not $(repr(v))"); v)),
    option("rng_fuel_price", nothing, "Thermal units";
        summary="The price of renewable natural gas for New York's gas units, in \$/MMBtu.",
        shown="none",
        values=[
            "a positive number; the price is the same in every hour",
        ],
        notes=[
            """
                [`ny_gas_fuel: "rng"`](#ny_gas_fuel) needs it. A run with `ny_gas_fuel: "gas"` ignores
                it, with a warning.""",
        ],
        check=(v, s) -> (v === nothing || (v isa Real && !(v isa Bool) && v > 0) ||
                         error("rng_fuel_price must be a positive number (\$/MMBtu), not $(repr(v))"); v)),

    # --- Storage and hydro ---
    option("storage_discharge_cost", 1.0, "Storage and hydro";
        summary="The cost of discharging storage, in \$/MWh, standing for wear.",
        values=[
            "a number of at least 0",
        ],
        notes=[
            "With a positive cost, storage cycles only when the price difference between hours covers it.",
            "Charging and discharging in the same hour, which wastes energy, then always costs something.",
            """
                The run warns at 0 without [`one_way_storage`](#one_way_storage): a unit could
                then charge and discharge in the same hour at no cost.""",
        ],
        check=(v, s) -> (v isa Real && v >= 0 ||
                         error("storage_discharge_cost must be a non-negative number (\$/MWh)"); v)),
    option("one_way_storage", false, "Storage and hydro";
        summary="Whether a storage unit is kept from charging and discharging in the same hour.",
        values=[
            "`false`: no such rule; a positive `storage_discharge_cost` makes it unnecessary",
            """
                `true`: an on/off variable per unit and hour allows only one of the two, which makes
                every step a mixed-integer problem""",
        ],
        notes=[
            """
                A default run's steps are mixed-integer problems even with `false`, because
                [`one_way_trade`](#one_way_trade) adds on/off variables.""",
        ],
        check=(v, s) -> (v isa Bool || error("one_way_storage must be true or false"); v)),
    option("storage_minimum", 0.0, "Storage and hydro";
        summary="The lowest level a storage unit can be discharged to, as a share of its energy capacity.",
        values=[
            "a number from 0 to 0.5",
        ],
        notes=[
            "It applies to batteries and pumped storage, in New York and in the modeled neighbors.",
            """
                The default is the lower limit that a typical grid battery in California is registered
                with ([design note](design/options.md)).""",
            "Every storage unit starts the run half full, so the minimum cannot be above 0.5.",
        ],
        check=(v, s) -> (v isa Real && !(v isa Bool) && 0 <= v <= 0.5 ||
                         error("storage_minimum must be a number from 0 to 0.5, not $(repr(v))"); Float64(v))),
    option("hydro_energy_periods", false, "Storage and hydro";
        summary="Limits large hydro plants by their energy per period instead of hour by hour.",
        values=[
            "`false`: each large hydro unit is limited in each hour by its series",
            """
                `true`: each unit named in `hydro_periods_<YEAR>.csv` can use a set amount of energy in each
                period of the year, in whichever hours are best""",
        ],
        needs="""
            With `true`: the series `hydro_periods_<YEAR>.csv`, with a `datetime` column and, per unit, the
            period of each hour. For the Niagara and St. Lawrence plants, the year has 48 periods, four to each
            month.""",
        notes=[
            """
                A unit's energy in a period is its `hydro_<YEAR>.csv` series times its capacity, summed
                over the period's hours. If a period's average output is above the unit's capacity,
                the capacity is raised to that average.""",
            """
                A step can use the energy that earlier steps of the period left unused, but not the
                energy of later steps.""",
            "Whatever is left at the end of a period is spilled.",
            "`hydro_energy_periods.csv` in the results lists each period's hours and energy.",
            """
                With `results_detail: "full"`, `results.nc` holds the reservoirs' levels
                (`EnergyVariable__HydroReservoir_UC`, in MWh) and their spills
                (`WaterSpillageVariable__HydroReservoir_UC`, per unit of the 100 MW base).""",
            "The [design note](design/options.md) says how each period's energy is spread over the steps.",
        ],
        check=(v, s) -> (v isa Bool || error("hydro_energy_periods must be true or false"); v),
        inputs=(v, o, run_dir) -> v ? [series("hydro_periods")] : Input[]),

    # --- Solver and steps ---
    option("solver", "gurobi", "Solver and steps";
        summary="The solver.",
        values=[
            "`\"gurobi\"`: Gurobi, which needs a license",
            "`\"highs\"`: HiGHS, which needs none",
        ],
        notes=[
            "Upper or lower case both work.",
        ],
        check=(v, s) -> begin
            v = lowercase(v)
            v in ("gurobi", "highs") || error("solver must be \"gurobi\" or \"highs\"")
            v
        end),
    option("mip_gap", 1e-2, "Solver and steps";
        summary="The solver's relative gap for mixed-integer problems.",
        values=[
            "a number; the default is 1%",
        ],
        check=(v, s) -> Float64(v)),
    option("time_limit", 10000.0, "Solver and steps";
        summary="The solver's time limit for each step, in seconds.",
        values=[
            "a number of seconds",
        ],
        check=(v, s) -> Float64(v)),
    option("threads", nothing, "Solver and steps";
        summary="The number of threads the solver uses.",
        shown="none: the solver's own choice",
        values=[
            "a whole number",
        ]),
    option("results_cache_mib", 128, "Solver and steps";
        summary="The memory that PowerSimulations uses to keep results it has already written, in MiB.",
        values=[
            "a whole number of at least 1; PowerSimulations' own default is 1024",
        ],
        notes=[
            """
                It sets how many written results stay in memory so that they can be read back, not how
                often results are written.""",
        ],
        check=(v, s) -> begin
            v isa Integer && v >= 1 ||
                error("results_cache_mib must be a whole number of MiB, at least 1, not $(repr(v))")
            Int(v)
        end),
    option("horizon", 48, "Solver and steps";
        summary="How many hours ahead each optimization looks.",
        values=[
            "a whole number of hours, at least `interval`",
        ],
        check=(v, s) -> _hours("horizon", v)),
    option("interval", 24, "Solver and steps";
        summary="The hours from the start of one optimization to the start of the next.",
        values=[
            "a whole number of hours above 0, at most `horizon`",
        ],
        notes=[
            """
                The model keeps the first `interval` hours of each optimization and discards the rest. The later hours
                are there so that decisions in the kept hours account for what comes next (a rolling horizon).""",
        ],
        check=(v, s) -> _hours("interval", v)),
    option("start_step", 1, "Solver and steps";
        summary="The first step to simulate.",
        values=[
            "a whole number, counting steps of `interval` hours from 1 January",
        ],
        check=(v, s) -> Int(v)),
    option("max_steps", nothing, "Solver and steps";
        summary="The most steps to simulate from `start_step`.",
        shown="none: to the end of the year",
        values=[
            "a whole number",
        ],
        notes=[
            """
                With [`start_step`](#start_step), it selects a part of the year. `"max_steps": 3` runs
                three days of `test_run`.""",
        ]),
    option("overlap_days", 0, "Solver and steps";
        summary="Days of the previous year simulated first, so that the year starts from a realistic state.",
        values=[
            "a whole number n of days, from 0 to 31",
        ],
        needs="""
            24n must be a multiple of `interval` and at least `horizon` - `interval`; otherwise the run stops and
            says how many days it needs. The overlap uses the previous and next years' series in the run's series
            folder (`<name>_<YEAR - 1>.csv` and `<name>_<YEAR + 1>.csv`). A year with no series there gives no
            overlap on its side.""",
        notes=[
            """
                Without it, the outputs do not cover the whole year. With `horizon` 48 and `interval` 24 they
                cover 364 days and end at 30 December 23:00, because 31 December falls only in the last step's
                look-ahead. With it and the next year's series, the last steps look ahead into that year, and the
                outputs cover the full year, in 365 steps.""",
            "Use it when each year runs on its own, as when years run in parallel.",
            """
                The run starts n days before 1 January, on the last n days of the previous year's
                series. The year then starts from the storage levels, the flexible demand still owed and
                the other states that these warm-up steps leave.""",
            "Every output covers the year's hours only. `timing.json` records the overlap.",
            """
                If the folder has none of the previous or next year's seven core series (`hydro`, `wind`,
                `solar` and the four `load_` series), there is no overlap on that side. The run prints a
                note, and `timing.json` records null for that year.""",
            """
                The run stops if the folder has some but not all of those series, or lacks that year's
                file of another series the run reads, such as `tie_limits`.""",
            "With `start_step` above 1, the run starts n days before the part of the year it simulates.",
            """
                The fuel price file serves every weather year, so the days before 1 January take its
                December prices and the days after 31 December its January prices.""",
            "The [design note](design/options.md) covers `hydro_energy_periods` and flexible demand in the overlap.",
        ],
        check=(v, s) -> check_overlap_days(v)),
    option("warm_start", false, "Solver and steps";
        summary="Whether the solver starts each step from the previous step's solution.",
        values=[
            "`false`: no starting point is passed",
            "`true`: the previous step's solution is the starting point",
        ],
        notes=[
            """
                With HiGHS, `true` made each linear step 5 to 10 times slower in tests.""",
            "Gurobi uses the starting point only in mixed-integer problems. Its effect there has not been measured.",
        ],
        check=(v, s) -> (v isa Bool || error("warm_start must be true or false"); v)),

    option("base_power", 100, "Solver and steps";
        summary="The base power of the system and its generators, in MVA.",
        values=[
            "a number above 0",
        ],
        notes=[
            "Sienna works in per-unit values of this base. The inputs and outputs are in MW.",
        ],
        check=(v, s) -> begin
            v isa Real && !(v isa Bool) && isfinite(v) && v > 0 ||
                error("base_power must be a number above 0, not $(repr(v))")
            Float64(v)
        end),

    # --- Outputs ---
    option("price_duals", false, "Outputs";
        summary="Whether the run records prices.",
        values=[
            "`false`: no prices",
            "`true`: each zone's hourly price (its locational marginal price, LMP) is added to `zonal.nc`",
        ],
        notes=[
            """
                `true` also writes `ptdf.csv` and `interface_branches.csv`, the tables that turn the limits'
                shadow prices into prices at each bus.""",
            "With `results_detail: \"full\"`, `scripts/nodal_prices.jl` turns them into hourly prices at each bus.",
            "[Outputs](outputs.md) says how the prices are computed.",
        ]),
    option("results_detail", "zonal", "Outputs";
        summary="How much of PowerSimulations' own results a run keeps.",
        values=[
            "`\"zonal\"`: `zonal.nc`, `unit_summary.csv` and ACORN's CSV files, which every run writes",
            "`\"full\"`: also PowerSimulations' tables, in `results.nc`",
        ],
        notes=[
            "`scripts/nodal_prices.jl` needs `results.nc`.",
            "For a year of a 2040 portfolio, `results.nc` takes about 37 MB.",
        ],
        check=(v, s) -> (v in ("zonal", "full") || error("results_detail must be \"zonal\" or \"full\""); v)),
    option("hydrogen_fuel", "hydrogen", "Outputs";
        summary="The fuel that the hydrogen units burn, in the CO2 outputs.",
        values=[
            "`\"hydrogen\"`: hydrogen",
            "`\"rng\"`: renewable natural gas, whose CO2 is counted as biogenic",
        ],
        notes=[
            """
                It applies to New York's hydrogen units and, with modeled neighbors, to the neighbors'
                units with `FuelType` Hydrogen.""",
            """
                With `"rng"`, `zonal.nc` labels their fuel `rng`, as `co2_by_unit.csv` does for New
                York's units. Their CO2 is in `co2_biogenic_t`, not in `co2_t`, at EPA's 52.07 kg/MMBtu
                for biogas.""",
            """
                The dispatch is the same under both values, except with
                [`heat_rate_basis: "lhv"`](#heat_rate_basis), which converts the units' heat rates at the
                ratio of the fuel they burn: 1.183 for hydrogen and 1.108 for renewable natural gas.""",
        ],
        check=(v, s) -> (v in HYDROGEN_FUELS || error("hydrogen_fuel must be \"hydrogen\" or \"rng\""); v)),
    option("save_system", false, "Outputs";
        summary="Whether the run saves the system it built, for use outside ACORN.",
        values=[
            "`false`: nothing is saved",
            """
                `true`: the grid as ACORN built it, with its units and hourly series, is saved in the year's
                folder as a PowerSystems.jl `System`""",
        ],
        notes=[
            """
                The files are `system.json`, `system_metadata.json` and `system_time_series_storage.h5`,
                about 36 MB for a year with modeled neighbors.""",
            """
                `PowerSystems.System("system.json")` loads it, for uses such as a resource adequacy study.""",
            "`ACORN.build_system` builds the System without simulating and, with `path`, saves it.",
        ],
        check=(v, s) -> (v isa Bool || error("save_system must be true or false"); v)),
]

# The fewest single-character edits (insertions, deletions, substitutions) that turn string a into string b (the
# Levenshtein distance)
function _edit_distance(a, b)
    a, b = collect(a), collect(b)
    d = collect(0:length(b))
    for i in eachindex(a)
        prev, d[1] = d[1], i
        for j in eachindex(b)
            prev, d[j + 1] = d[j + 1], min(d[j + 1] + 1, d[j] + 1, prev + (a[i] != b[j]))
        end
    end
    return d[end]
end

# The option to suggest for an unknown key: the shortest option name that starts with the key ("overlap" gives
# overlap_days), else the name the fewest edits away
function _closest_option(key)
    longer = [o.name for o in OPTIONS if startswith(o.name, key)]
    isempty(longer) || return longer[argmin(length.(longer))]
    return OPTIONS[argmin([_edit_distance(key, o.name) for o in OPTIONS])].name
end

# Stops if `config` has a key that is no option, naming the closest one. `file` is the file that the message names.
function _check_option_names(config, file)
    unknown = sort([k for k in keys(config) if !startswith(k, "_") && !any(o -> o.name == k, OPTIONS)])
    isempty(unknown) ||
        error("$(file): unknown key$(length(unknown) > 1 ? "s" : "") " *
              join(["$(repr(k)) (did you mean $(repr(_closest_option(k)))?)" for k in unknown], ", ") *
              "; docs/options.md lists the keys")
end

"""
    read_options(config) -> Dict{String, Any}

Check a run's options and fill in the defaults.

Call it on a `simulation.json` before a run to catch a misspelled key or an invalid value. The model script calls it
too, so a run with a bad option stops before it builds anything.

# Arguments
- `config`: the options as `JSON.parsefile` reads a `simulation.json`, a dictionary from key to value. Keys that
  start with `_`, such as `_comment`, are skipped.

# Returns
A dictionary from each option's name to the value the run uses: the one in `config`, or the option's default.
docs/options.md describes every option.

It stops with an error on:
- a key that is not an option, with the closest option's name;
- a missing required key;
- a value, or a combination of values, that fails its check.

It warns about combinations that the run ignores, or that can waste storage energy or leave a step without a
solution.

# Example
```julia
import JSON
config = JSON.parsefile(joinpath(pkgdir(ACORN), "runs", "test_run", "simulation.json"))
options = ACORN.read_options(config)
options["neighbors"]   # "fixed_price", the default
```
"""
function read_options(config::AbstractDict)
    config = _current_settings(config)
    _check_option_names(config, "simulation.json")
    absent = [o.name for o in OPTIONS if o.default === REQUIRED && !haskey(config, o.name)]
    isempty(absent) ||
        error("simulation.json has no $(join(repr.(absent), ", ", " or ")), which every run needs (docs/options.md)")
    settings = Dict{String, Any}(o.name => haskey(config, o.name) ? config[o.name] : deepcopy(o.default)
                                 for o in OPTIONS)
    options = Dict{String, Any}()
    for o in OPTIONS
        options[o.name] = o.check(settings[o.name], settings)
    end
    _check_combinations(options, config)
    return options
end

"""
The options that had another name before ACORN 1.6: the old name, the new one, and the new form of the old values where
that changed too.
"""
const OLD_NAMES = [
    (old="interconnect_prices", new="import_prices", values=nothing),
    (old="internal_interface_slack", new="soft_interface_limits", values=nothing),
    (old="interface_penalty", new="interface_overload_cost", values=nothing),
    (old="external_buses", new="neighbor_buses", values=nothing),
    (old="source_schedules", new="scheduled_ties", values=["none" => false, "fixed" => true]),
    (old="source_reservation", new="one_way_trade", values=nothing),
    (old="zonal_shedding", new="shedding", values=[true => "every_bus", false => "reference_bus"]),
    (old="ny_output_floor", new="ny_nuclear_floor", values=nothing),
    (old="storage_reservation", new="one_way_storage", values=nothing),
]

"""The values of `neighbors` before ACORN 1.6, with their new names."""
const OLD_NEIGHBORS = ["sources" => "fixed_price", "nodes" => "modeled"]

# The new form of `value` in a list of old => new values, or `value` itself if the list has no such value
function _new_value(values, value)
    i = values === nothing ? nothing : findfirst(p -> p.first === value || p.first == value, values)
    return i === nothing ? value : values[i].second
end

_setting(key, value) = "$(repr(key)): $(JSON.json(value))"

"""
    _current_settings(config)

`config` with its settings from before ACORN 1.6 in today's form, or `config` itself if it has none. One warning lists
each old setting with its new form. Stops if a setting is given in both forms.
"""
function _current_settings(config)
    new, changes = Dict{String, Any}(config), String[]
    for o in OLD_NAMES
        haskey(new, o.old) || continue
        haskey(new, o.new) && error("simulation.json sets both $(repr(o.new)) and $(repr(o.old)), its name before " *
                                    "ACORN 1.6: keep only $(repr(o.new))")
        value = pop!(new, o.old)
        new[o.new] = _new_value(o.values, value)
        push!(changes, o.values === nothing ? "$(repr(o.old)) is now $(repr(o.new))" :
                       "$(_setting(o.old, value)) is now $(_setting(o.new, new[o.new]))")
    end
    value = get(new, "neighbors", nothing)
    if any(p -> p.first == value, OLD_NEIGHBORS)
        new["neighbors"] = _new_value(OLD_NEIGHBORS, value)
        push!(changes, "$(_setting("neighbors", value)) is now $(_setting("neighbors", new["neighbors"]))")
    end
    _current_thermal!(new, changes)
    isempty(changes) && return config
    @warn "simulation.json has settings from before ACORN 1.6. The run reads them in their new form:\n" *
          join("  " .* changes, "\n")
    return new
end

# thermal_derating was false or the severity of the outages, and thermal_ratings, which is now part of it, was "static"
# or "temperature"
function _current_thermal!(config, changes)
    derating, ratings = get(config, "thermal_derating", nothing), get(config, "thermal_ratings", nothing)
    severity = derating isa Real && !(derating isa Bool) && 0 < derating < 1 ? derating : nothing
    old_derating = haskey(config, "thermal_derating") && (derating in (nothing, false) || severity !== nothing)
    old_derating || haskey(config, "thermal_ratings") || return
    haskey(config, "thermal_ratings") && !(ratings in ("static", "temperature")) &&
        error("thermal_ratings is now part of thermal_derating (\"ambient\" or \"both\"); its old values are " *
              "\"static\" and \"temperature\", not $(repr(ratings))")
    haskey(config, "thermal_ratings") && haskey(config, "thermal_derating") && !old_derating &&
        error("thermal_ratings is now part of thermal_derating, which is set to $(repr(derating)): remove " *
              "thermal_ratings, and use thermal_derating \"ambient\" or \"both\" for capacity by temperature")
    severity !== nothing && haskey(config, "outage_severity") &&
        error("thermal_derating $(derating) gives the outages' severity in the form before ACORN 1.6, and so does " *
              "outage_severity: use thermal_derating \"outages\" or \"both\" with outage_severity")
    old = join([_setting(k, config[k]) for k in ("thermal_derating", "thermal_ratings") if haskey(config, k)], ", ")
    ambient = ratings == "temperature"
    delete!(config, "thermal_ratings")
    config["thermal_derating"] = severity === nothing ? (ambient ? "ambient" : "none") : (ambient ? "both" : "outages")
    severity === nothing || (config["outage_severity"] = severity)
    push!(changes, "$(old) is now " * join([_setting(k, config[k]) for k in ("thermal_derating", "outage_severity")
                                            if k == "thermal_derating" || severity !== nothing], ", "))
    return
end

# The checks and warnings that involve more than one option
function _check_combinations(o, config)
    !o["one_way_storage"] && o["storage_discharge_cost"] == 0 &&
        @warn "storage_discharge_cost 0 without one_way_storage: a unit can charge and discharge in the same " *
              "hour at no cost, so the storage results may show cycling that wastes energy"
    nodes = o["neighbors"] == "modeled"
    nodes && haskey(config, "neighbor_buses") && !o["neighbor_buses"] &&
        error("neighbors \"modeled\" builds the buses of ISO-NE, PJM and IESO, so neighbor_buses can't be false")
    # Shedding at the external buses costs load_shed_penalty, as New York's does at its Shed_ units.
    every_bus = o["shedding"] == "every_bus"
    nodes && !every_bus &&
        error("neighbors \"modeled\" needs shedding \"every_bus\", so that the neighbors' load can go unserved at " *
              "their own buses, at load_shed_penalty")
    o["neighbor_ev"] && !nodes &&
        println("neighbor_ev: no neighbors' load with neighbors \"fixed_price\", so their EV load is not read")
    o["tie_hurdle"] > 0 && !nodes &&
        error("tie_hurdle needs neighbors \"modeled\": with \"fixed_price\", the ties' prices set the cost of trade")
    if o["cut_scheduled_exports"]
        o["scheduled_ties"] ||
            error("cut_scheduled_exports needs scheduled_ties true: without it no export is scheduled")
        every_bus ||
            error("cut_scheduled_exports needs shedding \"every_bus\", since a cut is weighed against the " *
                  "Shed_ units' cost, load_shed_penalty")
    end
    for l in o["added_loads"]
        l.value === nothing || l.value < o["load_shed_penalty"] ||
            error("added_loads, $(l.name): value ($(l.value) \$/MWh) must be below load_shed_penalty " *
                  "($(o["load_shed_penalty"]) \$/MWh), since above it the load would go unserved before it cuts back")
    end
    o["thermal_derating"] != "none" && o["thermal_formulation"] != "full_load_dispatch" &&
        error("thermal_derating $(repr(o["thermal_derating"])) needs thermal_formulation \"full_load_dispatch\": " *
              "PowerSimulations' other dispatch formulations ignore an availability series")
    haskey(config, "outage_severity") && !(o["thermal_derating"] in ("outages", "both")) &&
        @warn "outage_severity applies only with thermal_derating \"outages\" or \"both\"; this run ignores it"
    o["thermal_commitment"] != "none" && o["thermal_formulation"] != "full_load_dispatch" &&
        error("thermal_commitment $(repr(o["thermal_commitment"])) needs thermal_formulation \"full_load_dispatch\"")
    o["thermal_commitment"] == "none" && o["commitment_parameters"] !== nothing &&
        @warn "commitment_parameters applies only with thermal_commitment; this run ignores it"
    o["ny_gas_fuel"] == "rng" && o["rng_fuel_price"] === nothing &&
        error("ny_gas_fuel \"rng\" needs rng_fuel_price, the price of renewable natural gas in \$/MMBtu")
    o["ny_gas_fuel"] == "gas" && o["rng_fuel_price"] !== nothing &&
        @warn "rng_fuel_price applies only with ny_gas_fuel \"rng\"; this run ignores it"
    o["thermal_formulation"] != "full_load_dispatch" &&
        any(k -> haskey(config, k), ("output_floor", "ny_nuclear_floor", "floor_ramp")) &&
        @warn "output_floor, ny_nuclear_floor and floor_ramp apply only to thermal_formulation " *
              "\"full_load_dispatch\"; this run ignores them"
    if !o["soft_interface_limits"] && !every_bus
        @warn "shedding \"reference_bus\" with hard interface limits (soft_interface_limits false): load behind a " *
              "binding interface can only go unserved through the reference bus's slack, whose injection would have " *
              "to cross the same interface, so steps may have no solution."
    end
    # Before ACORN 1.6 the limits could be exceeded by default, so interface_overload_cost on its own had an effect
    haskey(config, "interface_overload_cost") && !haskey(config, "soft_interface_limits") && !o["neighbor_buses"] &&
        @warn "interface_overload_cost has no effect: the interfaces' limits are hard by default. Set " *
              "soft_interface_limits to true for flows that can exceed them at that cost, or to false to keep " *
              "hard limits without this warning."
    overlap_days, horizon, interval = o["overlap_days"], o["horizon"], o["interval"]
    horizon >= interval ||
        error("horizon ($(horizon) h) must be at least interval ($(interval) h), the hours that each step keeps")
    (24 * overlap_days) % interval == 0 ||
        error("overlap_days ($(overlap_days)) must be a whole number of steps of interval ($(interval) h)")
    # The year's last step starts in its last `interval` hours and needs `horizon` hours of series, some of them after
    # 31 December
    hours_after_needed = (cld(YEAR_HOURS, interval) - 1) * interval + horizon - YEAR_HOURS
    overlap_days == 0 || 24 * overlap_days >= hours_after_needed ||
        error("overlap_days ($(overlap_days)) must give the year's last step its horizon: at least " *
              "$(cld(hours_after_needed, 24)) days with horizon $(horizon) h and interval $(interval) h")
    return
end

###############################################################################
# flexible_demand (the formulation is in src/flexible_demand.jl)
###############################################################################

# The State Energy Plan's values for 2040 (NYSERDA, Current Policy case), used for a component or field that simulation.json leaves out.
# docs/design/options.md gives its values for other years.
const FLEX_COMPONENTS = ("ev", "res")
const FLEX_DEFAULTS = Dict(
    "ev" => (fraction=0.20, max_advance_hours=6, max_delay_hours=6),
    "res" => (fraction=0.10, max_advance_hours=4, max_delay_hours=4),
)
const FLEX_FIELDS = ("fraction", "max_advance_hours", "max_delay_hours")

const ADDED_LOAD_FIELDS = ("name", "bus", "mw", "value", "min_level", "ramp_cost", "shift_fraction",
                           "max_advance_hours", "max_delay_hours")

"""
    added_load_settings(spec, horizon)

The loads of simulation.json's `added_loads`, a list of objects with `name`, `bus` and, for a constant load, `mw`. A load
that cuts back when power is expensive has `value` and may have `min_level` and `ramp_cost`; one that moves within a
window has `shift_fraction` and `max_advance_hours`, `max_delay_hours` or both. Returns a vector of named tuples with all
of `ADDED_LOAD_FIELDS`: `mw` is nothing for a load whose MW come from the series `load_added`, `value` for one that doesn't
cut back, and `shift_fraction` is 0 for one that doesn't move. The windows must be shorter than `horizon`.
"""
function added_load_settings(spec, horizon)
    spec = JSON.parse(JSON.json(spec))      # a keyword's named tuples, as simulation.json would give them
    spec isa AbstractVector && all(l -> l isa AbstractDict, spec) ||
        error("added_loads must be a list of objects such as {\"name\": \"data center\", \"bus\": 80, \"mw\": 1000}")
    loads = NamedTuple{Symbol.(ADDED_LOAD_FIELDS),
                       Tuple{String, Int, Union{Nothing, Float64}, Union{Nothing, Float64}, Float64, Float64, Float64,
                             Int, Int}}[]
    for l in spec
        name = get(l, "name", nothing)
        name isa AbstractString && !isempty(strip(name)) || error("added_loads: every load needs a name, in quotes")
        bad = setdiff(collect(keys(l)), collect(ADDED_LOAD_FIELDS))
        isempty(bad) ||
            error("added_loads, $(name): unknown key(s) $(join(bad, ", ")); the keys are " *
                  "$(join(ADDED_LOAD_FIELDS, ", "))")
        any(x -> x.name == name, loads) && error("added_loads: two loads have the name $(name)")
        bus = get(l, "bus", nothing)
        bus isa Integer && !(bus isa Bool) ||
            error("added_loads, $(name): bus must be the number of a bus, not $(repr(bus))")
        number(k, default; max=Inf) = begin
            x = get(l, k, nothing)
            x === nothing && return default
            x isa Real && !(x isa Bool) && isfinite(x) && 0 <= x <= max ||
                error("added_loads, $(name): $(k) must be a number " *
                      (max == Inf ? "of at least 0" : "from 0 to $(max)") * ", not $(repr(x))")
            return Float64(x)
        end
        hours(k) = begin
            x = get(l, k, 0)
            x isa Integer && !(x isa Bool) && 0 <= x < horizon ||
                error("added_loads, $(name): $(k) must be a whole number of hours from 0 to $(horizon - 1), shorter " *
                      "than the horizon ($(horizon) h), not $(repr(x))")
            return Int(x)
        end
        load = (name=String(name), bus=Int(bus), mw=number("mw", nothing), value=number("value", nothing),
                min_level=number("min_level", 0.0; max=1), ramp_cost=number("ramp_cost", 0.0),
                shift_fraction=number("shift_fraction", 0.0; max=1), max_advance_hours=hours("max_advance_hours"),
                max_delay_hours=hours("max_delay_hours"))
        for k in ("min_level", "ramp_cost")
            haskey(l, k) && load.value === nothing &&
                error("added_loads, $(name): $(k) applies to a load that cuts back, which needs value")
        end
        window = load.max_advance_hours + load.max_delay_hours > 0
        load.shift_fraction > 0 && !window &&
            error("added_loads, $(name): shift_fraction needs max_delay_hours, max_advance_hours or both")
        window && load.shift_fraction == 0 &&
            error("added_loads, $(name): max_advance_hours and max_delay_hours need shift_fraction")
        load.shift_fraction > 0 && load.value !== nothing &&
            error("added_loads, $(name): a load can cut back (value) or move (shift_fraction), not both. Enter such a " *
                  "site as two loads at the same bus")
        load.shift_fraction > 0 && load.name in FLEX_COMPONENTS &&
            error("added_loads: $(name) is the name of a component of flexible_demand; give the load another name")
        push!(loads, load)
    end
    return loads
end

"""
    flexible_demand_settings(spec, horizon)

Read the settings of each flexible component (`ev`, `res`) from `spec`, simulation.json's `flexible_demand` object
(`nothing` when the key is absent). A component or field that `spec` leaves out takes its value from `FLEX_DEFAULTS`.
Stops with an error on an unknown component or field, a `fraction` outside [0, 1], or a window
(`max_advance_hours`, `max_delay_hours`) that is not a whole number of hours from 0 to `horizon` - 1. Returns a Dict
from component to (fraction, `max_advance_hours`, `max_delay_hours`).
"""
function flexible_demand_settings(spec, horizon)
    spec === nothing && (spec = Dict{String, Any}())
    spec isa AbstractDict || error("flexible_demand must be an object whose keys are \"ev\", \"res\" or both")
    unknown = setdiff(collect(keys(spec)), collect(FLEX_COMPONENTS))
    isempty(unknown) ||
        error("flexible_demand: unknown component(s) $(join(unknown, ", ")); the flexible components are ev and res")
    settings = Dict{String, NamedTuple{(:fraction, :max_advance_hours, :max_delay_hours), Tuple{Float64, Int, Int}}}()
    for c in FLEX_COMPONENTS
        s = get(spec, c, Dict{String, Any}())
        s isa AbstractDict ||
            error("flexible_demand.$(c) must be an object with any of the keys $(join(FLEX_FIELDS, ", "))")
        bad = setdiff(collect(keys(s)), collect(FLEX_FIELDS))
        isempty(bad) ||
            error("flexible_demand.$(c): unknown key(s) $(join(bad, ", ")); the keys are $(join(FLEX_FIELDS, ", "))")
        default = FLEX_DEFAULTS[c]
        fraction = get(s, "fraction", default.fraction)
        (fraction isa Real && !(fraction isa Bool) && 0 <= fraction <= 1) ||
            error("flexible_demand.$(c).fraction must be a number from 0 to 1, not $(repr(fraction))")
        hours = Int[]
        for k in ("max_advance_hours", "max_delay_hours")
            h = get(s, k, getproperty(default, Symbol(k)))
            (h isa Integer && !(h isa Bool) && 0 <= h < horizon) ||
                error("flexible_demand.$(c).$(k) must be a whole number of hours from 0 to $(horizon - 1), shorter " *
                      "than the horizon ($(horizon) h), not $(repr(h))")
            push!(hours, h)
        end
        settings[c] = (fraction=Float64(fraction), max_advance_hours=hours[1], max_delay_hours=hours[2])
    end
    return settings
end
