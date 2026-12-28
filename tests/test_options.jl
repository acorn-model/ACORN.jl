# Tests of the run options and the input check (src/options.jl, src/inputs.jl): the defaults, each option's check and
# the checks of combinations, unknown and missing keys, the options page (src/options_page.jl), the files a run reads
# for combinations of options, and the batch check (scripts/check_inputs.jl). From the repository root:
#
#     julia --project=. tests/test_options.jl
using Test
import ACORN
import JSON

const REPO = normpath(joinpath(@__DIR__, ".."))
const TEST_RUN = JSON.parsefile(joinpath(REPO, "runs", "test_run", "simulation.json"))

config_with(changes...) = merge(TEST_RUN, Dict{String, Any}(changes...))
config_without(keys...) = filter(kv -> !(kv.first in keys), TEST_RUN)
# read_options's output on stdout (its notes; warnings go to the logger)
function printed(f)
    path, io = mktemp()
    redirect_stdout(f, io)
    close(io)
    return read(path, String)
end

@testset "defaults" begin
    o = ACORN.read_options(TEST_RUN)
    @test Set(keys(o)) == Set(opt.name for opt in ACORN.OPTIONS)
    for opt in ACORN.OPTIONS
        (opt.default === ACORN.REQUIRED || haskey(TEST_RUN, opt.name)) && continue
        opt.name == "flexible_demand" && continue
        @test o[opt.name] == opt.default
    end
    @test o["thermal_derating"] == "none" && o["outage_severity"] === 0.5
    @test o["ny_nuclear_floor"] === nothing
    @test o["flexible_demand"]["ev"] == (fraction=0.2, max_advance_hours=6, max_delay_hours=6)
    @test o["flexible_demand"]["res"] == (fraction=0.1, max_advance_hours=4, max_delay_hours=4)
    @test o["base_power"] === 100.0
    @test o["mip_gap"] === 0.01 && o["time_limit"] === 10000.0
    @test o["start_step"] === 1 && o["ny_load_multiplier"] === 1.0
    @test o["solver"] == "gurobi" && o["neighbors"] == "fixed_price" && o["overlap_days"] == 0
    @test o["fuel_price_file"] == "time_series/fuelPriceWeekly_2023.csv"
    # without the steps and the base power, a run takes the values that test_run sets
    @test ACORN.read_options(config_without("horizon", "interval", "base_power")) == o
    @test (o["horizon"], o["interval"]) === (48, 24)
    # conversions
    o = ACORN.read_options(config_with("solver" => "HiGHS", "mip_gap" => 0, "start_step" => 15.0,
                                       "ny_load_multiplier" => 2, "thermal_formulation" => "full_load_dispatch",
                                       "thermal_derating" => "outages", "outage_severity" => 0.9,
                                       "ny_nuclear_floor" => 1))
    @test o["solver"] == "highs" && o["mip_gap"] === 0.0 && o["start_step"] === 15
    @test o["ny_load_multiplier"] === 2.0 && o["outage_severity"] === 0.9 && o["ny_nuclear_floor"] === 1.0
    # a default that the run could change is a copy
    o = ACORN.read_options(TEST_RUN)
    o["floor_ramp"]["nuclear"] = 1
    @test isempty(ACORN.read_options(TEST_RUN)["floor_ramp"])
end

@testset "each option's check" begin
    cases = [
        "horizon" => (0, "horizon must be a whole number of hours above 0, not 0"),
        "interval" => (1.5, "interval must be a whole number of hours above 0, not 1.5"),
        "base_power" => ("100", "base_power must be a number above 0, not \"100\""),
        "transmission_ratings" => ("hourly", "transmission_ratings must be \"static\" or \"dynamic\""),
        "branch_flow_limits" => ("never", "branch_flow_limits must be \"auto\" or \"always\""),
        "monitored_branches" => ("some", "monitored_branches must be \"limited\" or \"all\""),
        "neighbor_buses" => ("yes", "neighbor_buses must be true or false"),
        "neighbors" => ("ties", "neighbors must be \"fixed_price\" or \"modeled\", not \"ties\""),
        "neighbor_ev" => (1, "neighbor_ev must be true or false, not 1"),
        "neighbor_renewables" => ("zone", "neighbor_renewables must be \"units\" or \"bus\", not \"zone\""),
        "tie_limits" => ("daily", "tie_limits must be \"rna2026\" or \"rna2020\" or the name of a file of hourly " *
                                  "caps ending in \"_{year}.csv\""),
        "tie_limits" => ("_{year}.csv", "tie_limits must be"),
        "interface_limits" => ("nyiso", "interface_limits must be \"rna2026\" or \"rna2020\" or the name of a CSV " *
                                        "file in the run's config/grid, not \"nyiso\""),
        "tie_limits" => ("static", "tie_limits must be"),
        "tie_limits" => ("hourly", "tie_limits must be"),
        "scheduled_ties" => ("hourly", "scheduled_ties must be true or false"),
        "soft_interface_limits" => ("no", "soft_interface_limits must be true or false"),
        "one_way_trade" => (1, "one_way_trade must be true or false"),
        "shedding" => (true, "shedding must be \"every_bus\" or \"reference_bus\", not true"),
        "cut_scheduled_exports" => (1, "cut_scheduled_exports must be true or false"),
        "export_price" => (-1, "export_price must be a non-negative number (\$/MWh)"),
        "ny_load_multiplier" => (-0.5, "ny_load_multiplier must be a number of at least 0, not -0.5"),
        "ny_load_multiplier" => (true, "ny_load_multiplier must be a number of at least 0, not true"),
        "flexible_demand" => (Dict("ev" => Dict("fraction" => 2)),
                              "flexible_demand.ev.fraction must be a number from 0 to 1, not 2"),
        "flexible_demand" => (Dict("pv" => Dict()), "flexible_demand: unknown component(s) pv"),
        "flexible_demand" => (Dict("res" => Dict("max_delay_hours" => 48)),
                              "flexible_demand.res.max_delay_hours must be a whole number of hours from 0 to 47"),
        "thermal_formulation" => ("uc", "thermal_formulation must be one of [\"basic_dispatch\", \"basic_uc\", " *
                                        "\"dispatch_no_min\", \"full_load_dispatch\"]"),
        "outage_severity" => (1.0, "outage_severity must be a number between 0 and 1 (such as 0.5 or 0.9), not 1.0"),
        "outage_severity" => (true, "outage_severity must be a number between 0 and 1"),
        "output_floor" => (0.6, "output_floor must be one of \"practice\", \"engineering\", \"none\", not 0.6; a " *
                                "fraction of Pmax for New York's nuclear units goes in ny_nuclear_floor"),
        "ny_nuclear_floor" => (1.5, "ny_nuclear_floor must be a number in [0, 1], a fraction of Pmax, not 1.5"),
        "floor_ramp" => (0.25, "floor_ramp must map unit types to {\"up\": u, \"down\": d}"),
        "thermal_derating" => (1.0, "thermal_derating must be one of \"none\", \"outages\", \"ambient\", \"both\", " *
                                    "not 1.0; the outages' severity goes in outage_severity"),
        "thermal_derating" => (true, "thermal_derating must be one of"),
        "thermal_derating" => ("0.9", "thermal_derating must be one of"),
        "thermal_ratings" => ("seasonal", "its old values are \"static\" and \"temperature\", not \"seasonal\""),
        "storage_discharge_cost" => (-1, "storage_discharge_cost must be a non-negative number (\$/MWh)"),
        "one_way_storage" => ("no", "one_way_storage must be true or false"),
        "storage_minimum" => (0.6, "storage_minimum must be a number from 0 to 0.5, not 0.6"),
        "storage_minimum" => (true, "storage_minimum must be a number from 0 to 0.5, not true"),
        "hydro_energy_periods" => (1, "hydro_energy_periods must be true or false"),
        "solver" => ("cplex", "solver must be \"gurobi\" or \"highs\""),
        "overlap_days" => (40, "overlap_days must be a whole number of days from 0 to 31, not 40"),
        "overlap_days" => (2.5, "overlap_days must be a whole number of days from 0 to 31, not 2.5"),
        "warm_start" => ("yes", "warm_start must be true or false"),
        "results_detail" => ("nodal", "results_detail must be \"zonal\" or \"full\""),
        "hydrogen_fuel" => ("ammonia", "hydrogen_fuel must be \"hydrogen\" or \"rng\""),
        "save_system" => ("yes", "save_system must be true or false"),
    ]
    for (key, (value, message)) in cases
        @test_throws message ACORN.read_options(config_with(key => value))
    end
    # a value that Float64 or Int can't convert throws Julia's own error
    @test_throws MethodError ACORN.read_options(config_with("time_limit" => "100"))
    @test_throws InexactError ACORN.read_options(config_with("start_step" => 1.5))
end

@testset "settings from before ACORN 1.6" begin
    warned = r"^simulation.json has settings from before ACORN 1\.6"
    # Each old name gives the new option its value, and the caller's settings stay as they are
    prices = TEST_RUN["import_prices"]
    old = [
        ("interconnect_prices" => prices) => ("import_prices" => prices),
        ("internal_interface_slack" => true) => ("soft_interface_limits" => true),
        ("interface_penalty" => 5000) => ("interface_overload_cost" => 5000),
        ("external_buses" => true) => ("neighbor_buses" => true),
        ("source_schedules" => "none") => ("scheduled_ties" => false),
        ("source_schedules" => "fixed") => ("scheduled_ties" => true),
        ("source_reservation" => false) => ("one_way_trade" => false),
        ("zonal_shedding" => true) => ("shedding" => "every_bus"),
        ("zonal_shedding" => false) => ("shedding" => "reference_bus"),
        ("ny_output_floor" => 0.6) => ("ny_nuclear_floor" => 0.6),
        ("storage_reservation" => true) => ("one_way_storage" => true),
        ("neighbors" => "sources") => ("neighbors" => "fixed_price"),
        ("neighbors" => "nodes") => ("neighbors" => "modeled"),
    ]
    @test Set(first(p.first) for p in old) == union(Set(o.old for o in ACORN.OLD_NAMES), ["neighbors"])
    for (setting, (name, value)) in old
        # soft limits, so that no other warning about the interfaces' limits is printed
        base = first(setting) == "internal_interface_slack" ? config_without("import_prices") :
               merge(config_without("import_prices"), Dict("soft_interface_limits" => true))
        base = first(setting) == "interconnect_prices" ? base : merge(base, Dict("import_prices" => prices))
        config = merge(base, Dict(setting))
        before = copy(config)
        o = @test_logs (:warn, warned) ACORN.read_options(config)
        @test o[name] == value && config == before
        @test o == ACORN.read_options(merge(base, Dict(name => value)))
    end
    @test isempty(intersect([o.old for o in ACORN.OLD_NAMES], [opt.name for opt in ACORN.OPTIONS]))
    @test issubset([o.new for o in ACORN.OLD_NAMES], [opt.name for opt in ACORN.OPTIONS])
    # thermal_derating and thermal_ratings => (thermal_derating, outage_severity) they are read as
    thermal = [
        ("thermal_derating" => false,) => ("none", 0.5),
        ("thermal_derating" => nothing,) => ("none", 0.5),
        ("thermal_derating" => 0.9,) => ("outages", 0.9),
        ("thermal_ratings" => "static",) => ("none", 0.5),
        ("thermal_ratings" => "temperature",) => ("ambient", 0.5),
        ("thermal_derating" => false, "thermal_ratings" => "temperature") => ("ambient", 0.5),
        ("thermal_derating" => 0.9, "thermal_ratings" => "static") => ("outages", 0.9),
        ("thermal_derating" => 0.5, "thermal_ratings" => "temperature") => ("both", 0.5),
    ]
    for (settings, (derating, severity)) in thermal
        config = config_with(settings...)
        before = copy(config)
        o = @test_logs (:warn, warned) ACORN.read_options(config)
        @test o["thermal_derating"] == derating && o["outage_severity"] === severity
        @test !haskey(o, "thermal_ratings") && config == before
    end
    # one warning lists them all
    message = "simulation.json has settings from before ACORN 1.6. The run reads them in their new form:\n" *
              "  \"interface_penalty\" is now \"interface_overload_cost\"\n" *
              "  \"zonal_shedding\": true is now \"shedding\": \"every_bus\"\n" *
              "  \"neighbors\": \"nodes\" is now \"neighbors\": \"modeled\"\n" *
              "  \"thermal_derating\": 0.5, \"thermal_ratings\": \"temperature\" is now " *
              "\"thermal_derating\": \"both\", \"outage_severity\": 0.5"
    @test_logs (:warn, message) ACORN.read_options(
        config_with("neighbors" => "nodes", "zonal_shedding" => true, "interface_penalty" => 5000,
                    "soft_interface_limits" => false, "thermal_derating" => 0.5, "thermal_ratings" => "temperature"))
    # a setting in both forms
    @test_throws "sets both \"shedding\" and \"zonal_shedding\"" ACORN.read_options(
        config_with("shedding" => "every_bus", "zonal_shedding" => true))
    @test_throws "thermal_ratings is now part of thermal_derating, which is set to \"outages\"" ACORN.read_options(
        config_with("thermal_derating" => "outages", "thermal_ratings" => "temperature"))
    @test_throws "thermal_derating 0.5 gives the outages' severity" ACORN.read_options(
        config_with("thermal_derating" => 0.5, "outage_severity" => 0.9))
    # an old name with an invalid value: the new option's check
    @test_logs (:warn, warned) @test_throws "scheduled_ties must be true or false" ACORN.read_options(
        config_with("source_schedules" => "hourly"))
    # nothing is printed for a run with today's settings
    @test_logs ACORN.read_options(config_with("thermal_derating" => "both"))
end

@testset "combinations of options" begin
    nodes = ("neighbors" => "modeled", "shedding" => "every_bus")
    @test ACORN.read_options(config_with(nodes...))["neighbors"] == "modeled"
    @test_throws "horizon (12 h) must be at least interval (24 h)" ACORN.read_options(config_with("horizon" => 12))
    @test_throws "neighbors \"modeled\" needs shedding \"every_bus\"" ACORN.read_options(
        config_with("neighbors" => "modeled", "shedding" => "reference_bus"))
    @test_throws "so neighbor_buses can't be false" ACORN.read_options(config_with(nodes..., "neighbor_buses" => false))
    basic = "thermal_formulation" => "basic_dispatch"
    for derating in ("outages", "ambient", "both")
        @test_throws "thermal_derating $(repr(derating)) needs thermal_formulation \"full_load_dispatch\"" begin
            ACORN.read_options(config_with(basic, "thermal_derating" => derating))
        end
    end
    @test_throws "thermal_commitment \"fractional\" needs thermal_formulation" ACORN.read_options(
        config_with(basic, "thermal_commitment" => "fractional"))
    @test ACORN.read_options(config_with("thermal_commitment" => "fractional", "thermal_derating" => "outages"))[
        "thermal_commitment"] == "fractional"
    for derating in ("none", "ambient")
        @test_logs (:warn, r"^outage_severity applies only with thermal_derating") ACORN.read_options(
            config_with("thermal_derating" => derating, "outage_severity" => 0.9))
    end
    for derating in ("outages", "both")
        @test_logs ACORN.read_options(config_with("thermal_derating" => derating, "outage_severity" => 0.9))
    end
    @test_logs (:warn, r"^commitment_parameters applies only with thermal_commitment") ACORN.read_options(
        config_with("commitment_parameters" => "mine.csv"))
    # overlap_days against horizon and interval: with horizon 48 and interval 24 the last step needs 1 day
    @test ACORN.read_options(config_with("overlap_days" => 1))["overlap_days"] == 1
    @test_throws "overlap_days (1) must be a whole number of steps of interval (36 h)" ACORN.read_options(
        config_with("overlap_days" => 1, "interval" => 36))
    @test_throws "at least 3 days with horizon 96 h and interval 24 h" ACORN.read_options(
        config_with("overlap_days" => 1, "horizon" => 96))
    # warnings and notes
    @test_logs (:warn, r"^storage_discharge_cost 0 without one_way_storage") ACORN.read_options(
        config_with("storage_discharge_cost" => 0))
    @test_logs ACORN.read_options(config_with("storage_discharge_cost" => 0, "one_way_storage" => true))
    @test_logs (:warn, r"apply only to thermal_formulation \"full_load_dispatch\"") ACORN.read_options(
        config_with(basic, "output_floor" => "none"))
    @test_logs ACORN.read_options(config_with("output_floor" => "none"))
    @test_logs (:warn, r"^shedding \"reference_bus\" with hard interface limits") ACORN.read_options(
        config_with("shedding" => "reference_bus"))
    @test_logs ACORN.read_options(config_with("shedding" => "reference_bus", "soft_interface_limits" => true))
    @test_logs (:warn, r"^interface_overload_cost has no effect") ACORN.read_options(
        config_with("interface_overload_cost" => 1000))
    for slack in (true, false)
        @test_logs ACORN.read_options(config_with("interface_overload_cost" => 1000, "soft_interface_limits" => slack))
    end
    @test printed(() -> ACORN.read_options(config_with("neighbor_ev" => true))) ==
          "neighbor_ev: no neighbors' load with neighbors \"fixed_price\", so their EV load is not read\n"
    @test printed(() -> ACORN.read_options(config_with(nodes..., "neighbor_ev" => true))) == ""
end

@testset "unknown and missing keys" begin
    @test_throws "simulation.json: unknown key \"transmision_ratings\" (did you mean \"transmission_ratings\"?)" *
                 "; docs/options.md lists the keys" ACORN.read_options(config_with("transmision_ratings" => "static"))
    @test_throws "unknown keys \"neighbour_ev\" (did you mean \"neighbor_ev\"?), \"overlap\" (did you mean " *
                 "\"overlap_days\"?)" ACORN.read_options(config_with("overlap" => 7, "neighbour_ev" => true))
    # keys that start with "_" and sim_years are accepted (test_run has both)
    @test haskey(TEST_RUN, "_comment") && haskey(TEST_RUN, "sim_years")
    @test ACORN.read_options(config_with("_note" => "anything"))["sim_years"] == TEST_RUN["sim_years"]
    @test_throws "simulation.json has no \"load_scaling\", which every run needs" ACORN.read_options(
        config_without("load_scaling"))
    @test_throws "simulation.json has no \"load_scaling\" or \"import_prices\"" ACORN.read_options(
        config_without("load_scaling", "import_prices"))
    @test_throws "has no \"fuel_price_file\"" ACORN.read_options(config_without("fuel_price_file"))
end

@testset "docs/options.md and runs/example.toml are the files the table gives" begin
    # after changing an option's description: julia --project=. scripts/write_options_page.jl
    @test read(joinpath(REPO, "docs", "options.md"), String) == ACORN.options_page()
    @test read(joinpath(REPO, "runs", "example.toml"), String) == ACORN.configuration_page()
    page = ACORN.options_page()
    for opt in ACORN.OPTIONS
        @test occursin("\n### `$(opt.name)`\n", page)
        @test occursin("\n## $(opt.section)\n", page)
        @test occursin("| [`$(opt.name)`](#$(opt.name)) |", page)
        # a summary is one sentence, short enough for its section's table
        summary = strip(opt.summary)
        @test !isempty(summary) && endswith(summary, ".") && !occursin(". ", summary)
        @test length(split(summary)) <= 20
        # a default of `nothing` says what the run does without the key
        opt.default === nothing && @test opt.shown !== nothing
        # every link to another option names one
        for text in [opt.summary; opt.needs; opt.details; opt.values; opt.notes]
            for m in eachmatch(r"\]\(#(\w+)\)", text)
                @test any(o -> o.name == m[1], ACORN.OPTIONS)
            end
        end
    end
end

@testset "docs/options.md: the common setups are valid options" begin
    for setup in ACORN.COMMON_SETUPS
        o = ACORN.read_options(config_with(setup.settings...))
        for (key, value) in setup.settings
            key == "sim_years" || @test o[key] == value
        end
    end
end

# A file at each path, with nothing in it
touch_all(dir, names) = (mkpath(dir); foreach(n -> touch(joinpath(dir, n)), names))
core(year) = ["$(n)_$(year).csv" for n in ACORN.CORE_SERIES]
inputs_for(config, year=1983; run_dir=joinpath(REPO, "runs", "test_run"),
           series_dir=joinpath(REPO, "time_series", "historical")) =
    ACORN.required_inputs(ACORN.read_options(config), year; run_dir, series_dir, project_dir=REPO)
reasons(files) = Dict(basename(f.path) => f.reason for f in files)

@testset "required_inputs: test_run" begin
    files = inputs_for(TEST_RUN)
    @test length(files) == length(ACORN.RUN_TABLES) + length(ACORN.CORE_SERIES) + 1 == 27
    @test isempty(ACORN.missing_inputs(files))
    @test all(f -> f.required, files)
    @test reasons(files)["fuelPriceWeekly_2023.csv"] == "fuel_price_file"
    @test reasons(files)["hvdc_config.csv"] == reasons(files)["load_ev_1983.csv"] == "every run"
    # a missing core series
    dir = mktempdir()
    touch_all(dir, filter(!=("wind_1983.csv"), core(1983)))
    absent = ACORN.missing_inputs(inputs_for(TEST_RUN; series_dir=dir))
    @test [basename(f.path) for f in absent] == ["wind_1983.csv"]
    @test sprint(ACORN.print_missing_inputs, absent) == "  every run:\n    $(joinpath(dir, "wind_1983.csv"))\n"
end

@testset "interface_limits and tie_limits: files" begin
    # neighbor_tie_caps was an option until 1.4
    @test_throws "neighbor_tie_caps" ACORN.read_options(config_with("neighbor_tie_caps" => "static"))
    nodes = ("neighbors" => "modeled", "shedding" => "every_bus")
    @test (@test_logs ACORN.read_options(config_with(nodes..., "tie_limits" => "tie_limits_{year}.csv")))[
        "tie_limits"] == "tie_limits_{year}.csv"
    @test ACORN.is_tie_file("caps_{year}.csv") && ACORN.tie_series("caps_{year}.csv") == "caps"
    @test !ACORN.is_tie_file("rna2026")
    # a file of interface limits is read from config/grid
    files = inputs_for(config_with("interface_limits" => "genx_limits.csv"))
    @test reasons(files)["genx_limits.csv"] == "interface_limits \"genx_limits.csv\""
    @test length(inputs_for(config_with("interface_limits" => "interfaceflow_limits.csv"))) == 27
end

@testset "the interface and tie tables" begin
    grid = joinpath(REPO, "runs", "test_run", "config", "grid")
    run_table = ACORN.CSV.read(joinpath(grid, "interfaceflow_limits.csv"), ACORN.DataFrame)
    # test_run's interfaces are rna2026's, and its IF_14 (PJM_East-PJM_Rest) isn't in the tables
    df = @test_logs redirect_stdout(() -> ACORN.interface_limits(run_table, "rna2026", grid), devnull)
    @test df.rating_lb == run_table.rating_lb && df.rating_ub == run_table.rating_ub
    @test occursin("IF_14 (PJM_East-PJM_Rest) from interfaceflow_limits.csv",
                   printed(() -> ACORN.interface_limits(run_table, "rna2026", grid)))
    for name in ACORN.LIMIT_TABLES
        t = ACORN.interface_table(name)
        @test sort(t.zones) == sort(filter(!=("PJM_East-PJM_Rest"), string.(run_table.zones)))
        @test all(t.rating_lb .<= 0 .<= t.rating_ub)
    end
    df = @test_logs (:warn, r"replaces limits of interfaceflow_limits.csv that differ") redirect_stdout(
        () -> ACORN.interface_limits(run_table, "rna2020", grid), devnull)
    @test df.rating_ub[df.zones .== "A-B"] == [2200.0] && df.rating_ub[df.zones .== "PJM_East-PJM_Rest"] == [10778.0]
    # a file replaces the run's table
    file = joinpath(mktempdir(), "limits.csv")
    ACORN.CSV.write(file, ACORN.interface_table("rna2020"))
    @test_throws "lists other interfaces" redirect_stdout(
        () -> ACORN.interface_limits(run_table, basename(file), dirname(file)), devnull)
    # and must not force a flow: rating_lb <= 0 <= rating_ub
    bad = copy(run_table)
    bad.rating_lb = Float64.(bad.rating_lb)
    bad.rating_lb[1] = 2050.0
    ACORN.CSV.write(file, bad)
    @test_throws "interfaces 1 need rating_lb <= 0 <= rating_ub" redirect_stdout(
        () -> ACORN.interface_limits(run_table, basename(file), dirname(file)), devnull)

    branches = ACORN.CSV.read(joinpath(grid, "branch_config.csv"), ACORN.DataFrame)
    buses = ACORN.CSV.read(joinpath(grid, "bus_config.csv"), ACORN.DataFrame)
    external = Set(buses.busIdx[in.(string.(buses.zone), Ref(("ISONE", "PJM_East", "PJM_Rest", "IESO")))])
    # the branches and links between New York and a neighbor, which FULL_SIMULATION.jl requires a table to cover
    border = Set(["$(f)-$(t)" for (f, t) in zip(branches.from, branches.to) if (f in external) != (t in external)])
    hvdc = ACORN.CSV.read(joinpath(grid, "hvdc_config.csv"), ACORN.DataFrame)
    links = Set([string(h.name) for h in eachrow(hvdc) if h.status != 0 && (h.from_bus in external) != (h.to_bus in external)])
    @test length(border) == 8 && length(links) == 4
    ext = ACORN.CSV.read(joinpath(grid, "external_interconnects.csv"), ACORN.DataFrame)
    sources = Dict("Source_$(r.name)_$(r.bus_id)" => string(r.interface) for r in eachrow(ext))
    # each fixed-price cap: the ties' limits summed, within the group's
    parts = Dict("Source_NEISO_37" => (["NEISO_F", "NEISO_G"], "NEISO"), "Source_NEISO_HVDC_80" => (["NEISO_HVDC"], ""),
                 "Source_IESO_54" => (["IESO_A", "IESO_D"], "IESO"), "Source_PJM_66" => (["PJM_66"], ""),
                 "Source_PJM_67" => (["PJM_67"], ""), "Source_PJM_75" => (["PJM_75"], ""),
                 "Source_PJM_HVDC_Neptune_79" => (["PJM_Neptune"], ""),
                 "Source_PJM_HTP_VFT_81" => (["PJM_HTP", "PJM_VFT"], ""))
    for name in ACORN.LIMIT_TABLES
        t = ACORN.tie_table(name)
        modeled = Dict(r.name => r for r in eachrow(t) if r.applies_to == "modeled")
        covered = Set(tie for r in values(modeled) for tie in ACORN.row_ties(r))
        @test covered == union(border, links)
        fixed = filter(r -> r.applies_to == "fixed_price", t)
        # every Source but Hydro-Québec's, once
        @test sort(fixed.ties) == sort([s for (s, area) in sources if area != "HQ"])
        for r in eachrow(fixed)
            ties, group = parts[r.ties]
            for (col, mw) in ((:import_mw, r.import_mw), (:export_mw, r.export_mw))
                cap = sum(modeled[x][col] for x in ties)
                isempty(group) || (cap = min(cap, modeled[group][col]))
                @test mw == cap
            end
        end
    end
end

@testset "required_inputs: options that read files" begin
    files = inputs_for(config_with("transmission_ratings" => "dynamic", "tie_limits" => "tie_limits_{year}.csv",
                            "scheduled_ties" => true, "hydro_energy_periods" => true,
                            "thermal_formulation" => "full_load_dispatch", "thermal_derating" => "both"))
    r = reasons(files)
    @test r["interface_ratings_1983.csv"] == r["line_ratings_1983.csv"] == "transmission_ratings \"dynamic\""
    @test r["tie_limits_1983.csv"] == "tie_limits \"tie_limits_{year}.csv\""
    @test r["tie_schedule_1983.csv"] == "scheduled_ties true"
    @test r["hydro_periods_1983.csv"] == "hydro_energy_periods true"
    @test r["temperature_1983.csv"] == r["rating_temperatures.csv"] == "thermal_derating \"both\""
    for (derating, read) in ("none" => (false, false), "outages" => (true, false), "ambient" => (true, true))
        r = reasons(inputs_for(config_with("thermal_derating" => derating)))
        @test (haskey(r, "temperature_1983.csv"), haskey(r, "rating_temperatures.csv")) == read
    end
    # the settings from before ACORN 1.6 need the same files
    old = config_with("thermal_derating" => 0.5, "thermal_ratings" => "temperature")
    r = @test_logs (:warn,) reasons(inputs_for(old))
    @test r["temperature_1983.csv"] == r["rating_temperatures.csv"] == "thermal_derating \"both\""
    # line_ratings is read only if it exists, so it is never missing
    @test sort([basename(f.path) for f in ACORN.missing_inputs(files)]) ==
          ["hydro_periods_1983.csv", "interface_ratings_1983.csv", "rating_temperatures.csv", "temperature_1983.csv",
           "tie_limits_1983.csv", "tie_schedule_1983.csv"]
    # commitment_parameters names a file in config/gen, read only with thermal_commitment
    committed = ("thermal_formulation" => "full_load_dispatch", "thermal_commitment" => "ny_whole")
    @test length(inputs_for(config_with(committed...))) == 27
    files = inputs_for(config_with(committed..., "commitment_parameters" => "mine.csv"))
    @test reasons(files)["mine.csv"] == "commitment_parameters \"mine.csv\""
    # neighbor_ev with neighbors "fixed_price" reads nothing more (read_options prints a note, tested above)
    @test length(redirect_stdout(() -> inputs_for(config_with("neighbor_ev" => true)), devnull)) == 27
end

@testset "required_inputs: neighbors \"modeled\"" begin
    run_dir = mktempdir()
    neighbors = joinpath(run_dir, "config", "neighbors")
    mkpath(neighbors)
    write(joinpath(neighbors, "renewable_config.csv"), "Name,bus_id,Pmax,region,kind\nw1,124,10,PJM_East,wind\n")
    write(joinpath(neighbors, "hydro_config.csv"), "Name,bus_id,Pmax,region\n")
    nodes = config_with("neighbors" => "modeled", "shedding" => "every_bus")
    files = inputs_for(nodes; run_dir)
    # reasons() keys files by name, and config/gen has tables with the same names as config/neighbors, so keep only
    # config/neighbors' tables and the series
    in_neighbors(fs) = filter(f -> dirname(f.path) == neighbors || !startswith(f.path, run_dir), fs)
    r = reasons(in_neighbors(files))
    for f in ("loads.csv", "monthly_factors.csv", "thermal_config.csv", "renewable_config.csv", "hydro_config.csv",
              "storage_config.csv", "neighbor_load_1983.csv", "neighbor_wind_1983.csv")
        @test r[f] == "neighbors \"modeled\""
    end
    # no solar or hydro units, so no capacity factors for them
    @test !haskey(r, "neighbor_solar_1983.csv") && !haskey(r, "neighbor_hydro_1983.csv")
    @test !only(f for f in files if f.path == joinpath(neighbors, "storage_config.csv")).required
    absent = Set(basename(f.path) for f in in_neighbors(ACORN.missing_inputs(files)))
    @test absent == Set(["loads.csv", "monthly_factors.csv", "thermal_config.csv", "neighbor_load_1983.csv",
                         "neighbor_wind_1983.csv"])
    # a hydro unit, a solar unit and neighbor_ev
    write(joinpath(neighbors, "renewable_config.csv"),
          "Name,bus_id,Pmax,region,kind\nw1,124,10,PJM_East,wind\ns1,124,10,PJM_East,solar\n")
    write(joinpath(neighbors, "hydro_config.csv"), "Name,bus_id,Pmax,region\nh1,124,10,PJM_East\n")
    r = reasons(inputs_for(merge(nodes, Dict("neighbor_ev" => true)); run_dir))
    @test r["neighbor_solar_1983.csv"] == r["neighbor_hydro_1983.csv"] == "neighbors \"modeled\""
    @test r["neighbor_ev_1983.csv"] == "neighbor_ev true"
end

@testset "required_inputs: overlap_days" begin
    dir = mktempdir()
    touch_all(dir, vcat(core(1982), core(1983), ["tie_limits_1983.csv", "line_ratings_1983.csv"]))
    config = config_with("overlap_days" => 7, "tie_limits" => "tie_limits_{year}.csv",
                         "transmission_ratings" => "dynamic")
    files = inputs_for(config; series_dir=dir)
    r = reasons(files)
    # 1982 has every core series, so each series the run reads is also read for 1982; 1984 has none, so no overlap
    @test r["wind_1982.csv"] == "every run (overlap_days 7, 1982)"
    @test r["tie_limits_1982.csv"] == "tie_limits \"tie_limits_{year}.csv\" (overlap_days 7, 1982)"
    @test !any(f -> occursin("1984", basename(f.path)), files)
    # line_ratings_1983.csv exists, so the run reads line_ratings for 1982 too
    @test only(f for f in files if endswith(f.path, "line_ratings_1982.csv")).required
    @test sort([basename(f.path) for f in ACORN.missing_inputs(files)]) ==
          ["interface_ratings_1982.csv", "interface_ratings_1983.csv", "line_ratings_1982.csv", "tie_limits_1982.csv"]
    # without line_ratings_1983.csv, no line_ratings file is read
    rm(joinpath(dir, "line_ratings_1983.csv"))
    files = inputs_for(config; series_dir=dir)
    @test !any(f -> occursin("line_ratings_1982", basename(f.path)), files)
    @test !only(f for f in files if endswith(f.path, "line_ratings_1983.csv")).required
    # 1984 with some of its core series: the run stops (plan_overlap), and the check lists all of 1984's series as
    # required
    touch(joinpath(dir, "hydro_1984.csv"))
    @test ACORN.core_series_status(dir, 1984) == (:partial, filter(!=("hydro"), collect(ACORN.CORE_SERIES)))
    @test ACORN.core_series_status(dir, 1982) == (:present, String[])
    @test ACORN.core_series_status(dir, 1985)[1] == :absent
    absent = ACORN.missing_inputs(inputs_for(config; series_dir=dir))
    absent_1984 = [f for f in absent if occursin("1984", basename(f.path))]
    @test sort(basename.(getfield.(absent_1984, :path))) ==
          sort(vcat(filter(!=("hydro_1984.csv"), core(1984)), ["interface_ratings_1984.csv", "tie_limits_1984.csv"]))
    @test only(f for f in absent_1984 if endswith(f.path, "wind_1984.csv")).reason ==
          "every run (overlap_days 7: the series folder has some of 1984's core series, so the run needs all of " *
          "1984's series)"
    # overlap_days 0 reads the year only
    @test !any(f -> occursin("1982", basename(f.path)), inputs_for(config_with("overlap_days" => 0); series_dir=dir))
end

module CheckInputs
include(joinpath(@__DIR__, "..", "scripts", "check_inputs.jl"))
end

@testset "scripts/check_inputs.jl" begin
    dir = mktempdir()
    manifest = joinpath(dir, "manifest.csv")
    header = "job,batch,run,variant,climate,year,solver,series,options,out"
    quoted(x) = "\"" * replace(JSON.json(x), "\"" => "\"\"") * "\""
    row(job, series, options) =
        "$(job),b,test_run,v$(job),historical,1983,site,$(quoted(series)),$(quoted(options)),b/$(job)"
    write(manifest, join([header,
        row(0, ["time_series/historical"], Dict()),
        row(1, ["time_series/historical"], Dict("transmission_ratings" => "dynamic",
                                                "tie_limits" => "tie_limits_{year}.csv")),
        row(2, ["time_series/historical", "time_series/ratings"], Dict()),
        row(3, ["time_series/historical"], Dict("tie_limit" => "hourly")),
        row(4, ["time_series/historical"], Dict("overlap_days" => 1))], "\n") * "\n")
    out = IOBuffer()
    @test CheckInputs.check_manifest(manifest, REPO; io=out) == 3
    text = String(take!(out))
    @test !occursin("job 0 ", text) && !occursin("job 4 ", text)
    @test occursin("job 1 (test_run, v1, historical, 1983):\n  2 of 30 input files missing (series folders: " *
                   "time_series/historical)\n  transmission_ratings \"dynamic\":\n    interface_ratings_1983.csv\n" *
                   "  tie_limits \"tie_limits_{year}.csv\":\n    tie_limits_1983.csv\n", text)
    @test occursin("job 2 (test_run, v2, historical, 1983):\n  series folder time_series/ratings is not under", text)
    @test occursin("job 3 (test_run, v3, historical, 1983):\n  simulation.json: unknown key \"tie_limit\" " *
                   "(did you mean \"tie_limits\"?)", text)
    @test endswith(text, "Input check of 5 jobs: 3 fail\n")
    # a later series folder replaces an earlier one's file, and a missing fuel price file is reported relative to the
    # data root
    root = mktempdir()
    mkpath(joinpath(root, "runs"))
    cp(joinpath(REPO, "runs", "test_run"), joinpath(root, "runs", "test_run"))
    touch_all(joinpath(root, "a"), core(1983))
    touch_all(joinpath(root, "b"), ["tie_limits_1983.csv"])
    write(manifest, join([header, row(0, ["a", "b"], Dict("tie_limits" => "tie_limits_{year}.csv"))], "\n") * "\n")
    out = IOBuffer()
    @test CheckInputs.check_manifest(manifest, root; io=out) == 1
    @test occursin("  fuel_price_file:\n    time_series/fuelPriceWeekly_2023.csv\n", String(take!(out)))
end
