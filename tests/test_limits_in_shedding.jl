# Tests of the shedding and run-comparison queries (src/queries/limits_in_shedding.jl and shedding_events.jl) on small
# results folders, against values computed by hand. From the repository root:
#
#     julia --project=. tests/test_limits_in_shedding.jl
#
# With year folders as arguments, the test also runs limits_in_shedding on them, checks its counts against a plain
# count over interfaces.csv, and prints the limits that bind while New York sheds.
#
#     julia --project=. tests/test_limits_in_shedding.jl <year folder> [<year folder> ...]
using Test
import CSV
import Dates
import NCDatasets
import ACORN
using ACORN: compare_results, limits_in_shedding, run_totals, shedding_events
using DataFrames

const ZONES = ["E", "G", "PJM"]
const TIMES = [Dates.DateTime(2019, 1, 1) + Dates.Hour(i) for i in 0:4]
# Hours × zones: E sheds in hours 2 and 3, G in hour 3, PJM in hour 5; hour 4's 0.005 MW is below the tolerance
const UNSERVED = [0 0 0; 100 0 0; 50 150 0; 0.005 0 0; 0 0 40]
# One line and one link from PJM into G: the line at its 500 MW rating in hours 2 and 5, the link in hour 3. The Source
# into E is at its cap, 30 MW, in hour 3, and at a cap of 0 in hour 4.
const LINE = [0.0, 500.0, 498.0, 0.0, 499.5]
const LINK = [-315.0, 0.0, 315.0, 0.0, 0.0]
const SOURCE = [10.0, 20.0, 30.0, 0.0, 10.0]
const SOURCE_CAP = [30.0, 30.0, 30.0, 0.0, 30.0]
# E-G: at -1600 in hour 2 and within 1 MW of it in hour 3; past 2300 in hour 1; 1.5 MW inside it in hour 4.
# The corridor has no lower limit, and its upper one binds in hours 3 and 5.
const EG = [2301.0, -1600.0, -1599.5, 2298.5, 0.0]
const CORRIDOR = [0.0, 900.0, 1000.0, -9999.0, 1000.0]

function write_results(dir; eg_lower=-1600.0, unserved=UNSERVED, times=TIMES, types=["hydro", "gas_ct"], gzip=false,
                       branches=true, iface_times=times, neighbors=true, year=1994, slack=0.0, line_rating=500.0)
    T, N = length(times), length(ZONES)
    NCDatasets.NCDataset(joinpath(dir, "zonal.nc"), "c") do ds
        put(name, a, dims) = NCDatasets.defVar(ds, name, Float32.(permutedims(a, ndims(a):-1:1)), reverse(dims))
        NCDatasets.defVar(ds, "time", times, ("time",))
        NCDatasets.defVar(ds, "zone", ZONES, ("zone",))
        NCDatasets.defVar(ds, "zone_in_new_york", Int8[1, 1, 0], ("zone",))
        NCDatasets.defVar(ds, "type", types, ("type",))
        NCDatasets.defVar(ds, "zone_pair_from", ["E", "G"], ("zone_pair",))
        NCDatasets.defVar(ds, "zone_pair_to", ["G", "PJM"], ("zone_pair",))
        ds.attrib["year"] = year
        put("unserved_mw", unserved, ("time", "zone"))
        put("reference_bus_unserved_mw", fill(slack, T), ("time",))
        put("flow_mw", hcat(fill(5.0, T), fill(-20.0, T)), ("time", "zone_pair"))     # 20 MW from PJM into G
        put("source_import_mw", hcat(SOURCE, zeros(T, 2)), ("time", "zone"))
        put("source_export_mw", hcat(zeros(T), ones(T), zeros(T)), ("time", "zone"))
        gen = zeros(T, N, 2)
        gen[:, 1, 1] .= 10
        gen[:, 2, 2] .= 7
        gen[:, 3, 2] .= 1000                    # a neighbor's, not New York's
        put("generation_mw", gen, ("time", "zone", "type"))
        put("co2_t", hcat(ones(T), 2 * ones(T), 100 * ones(T)), ("time", "zone"))
    end
    t = vcat(iface_times, iface_times)
    df = DataFrame(DateTime=t, interface=repeat(["IF_6", "IF_PJM_corridor"]; inner=T), flow_mw=vcat(EG, CORRIDOR),
                   lb_mw=vcat(fill(eg_lower, T), fill(-9999.0, T)), ub_mw=vcat(fill(2300.0, T), fill(1000.0, T)))
    CSV.write(joinpath(dir, "interfaces.csv" * (gzip ? ".gz" : "")), df; compress=gzip)
    CSV.write(joinpath(dir, "branches.csv"),
              DataFrame(branch=["1-2", "3-2"], from_bus=[1, 3], to_bus=[2, 2], from_zone=["E", "PJM"],
                                                    to_zone=["G", "G"]))
    branches && CSV.write(joinpath(dir, "interface_branches.csv"),
                          DataFrame(interface=["IF_6", "IF_PJM_corridor", "IF_link"], branch=["1-2", "3-2", "3-2"],
                                    direction=[1, -1, 0]))
    neighbors && CSV.write(joinpath(dir, "neighbor_ties.csv"),
                           DataFrame(DateTime=vcat(times, times), region="PJM", tie=repeat(["3-2", "LINK"]; inner=T),
                                     ny_bus=2, rating_mw=repeat([line_rating, 315.0]; inner=T),
                                     flow_to_ny_mw=vcat(LINE, LINK)))
    CSV.write(joinpath(dir, "ties.csv"),
              DataFrame(DateTime=times, source="Source_HQ", zone="E", import_mw=SOURCE, import_cap_mw=SOURCE_CAP,
                        export_mw=[0.0, 0.0, 0.0, 4.0, 0.0]))
    return dir
end

at(t, interface, side) = only(filter(r -> r.interface == interface && r.side == side, t))
item(t, quantity, item) = only(filter(r -> r.quantity == quantity && r.item == item, t))

@testset "limits_in_shedding" begin
    dir = write_results(mktempdir())
    t = limits_in_shedding(dir)
    @test nrow(t) == 6                          # the corridor has no lower limit
    north, south, corridor = at(t, "IF_6", "lower"), at(t, "IF_6", "upper"), at(t, "IF_PJM_corridor", "upper")
    @test north.zone_pairs == "E-G" && corridor.zone_pairs == "G-PJM"      # direction -1 reverses the branch's PJM-G
    @test (north.mean_limit_mw, south.mean_limit_mw, corridor.mean_limit_mw) == (-1600, 2300, 1000)
    @test (north.hours_at_limit, south.hours_at_limit, corridor.hours_at_limit) == (2, 1, 2)
    @test all(==(2), t.shedding_hours)          # not PJM's hour, nor the hour below the tolerance
    @test (north.shedding_hours_at_limit, south.shedding_hours_at_limit, corridor.shedding_hours_at_limit) == (2, 0, 1)
    @test (north.shed_mwh_at_limit, corridor.shed_mwh_at_limit) == (300, 200)
    @test north.share_of_shed_mwh ≈ 1 && corridor.share_of_shed_mwh ≈ 2 / 3 && south.share_of_shed_mwh == 0

    line, link, source = at(t, "3-2", "upper"), at(t, "LINK", "upper"), at(t, "Source_HQ", "upper")
    @test (line.zone_pairs, link.zone_pairs, source.zone_pairs) == ("PJM-G", "PJM-G", "E")
    @test (line.mean_limit_mw, link.mean_limit_mw, source.mean_limit_mw) == (500, 315, 24)
    @test (line.hours_at_limit, link.hours_at_limit, source.hours_at_limit) == (2, 1, 2)
    @test (line.shed_mwh_at_limit, link.shed_mwh_at_limit, source.shed_mwh_at_limit) == (100, 200, 200)
    @test nrow(limits_in_shedding(write_results(mktempdir(); neighbors=false))) == 4
    unrated = limits_in_shedding(write_results(mktempdir(); line_rating=missing))      # as with a tie table's limits
    @test nrow(unrated) == 5 && isempty(filter(r -> r.interface == "3-2", unrated))
    @test isempty(get(ACORN._interface_zones(dir, CSV.read(joinpath(dir, "branches.csv"), DataFrame;
                                                           types=Dict(:branch => String))), "IF_link", ""))
    @test limits_in_shedding(dir; zones="E") == limits_in_shedding(dir; zones=["E", "E"])
    @test_logs (:warn, r"500.0 MWh of unserved load at the reference bus") limits_in_shedding(
        write_results(mktempdir(); slack=100.0))
    @test_throws "NaN" limits_in_shedding(write_results(mktempdir(); unserved=fill(NaN, 5, 3)))

    @test at(limits_in_shedding(dir; tol=2), "IF_6", "upper").hours_at_limit == 2
    g = limits_in_shedding(dir; zones=["G"])
    @test all(==(1), g.shedding_hours) && at(g, "IF_6", "lower").shed_mwh_at_limit == 150
    @test at(limits_in_shedding(dir; zones=["PJM"]), "IF_PJM_corridor", "upper").shed_mwh_at_limit == 40
    wide = at(limits_in_shedding(write_results(mktempdir(); eg_lower=-10778.0)), "IF_6", "lower")
    @test wide.mean_limit_mw == -10778 && wide.hours_at_limit == 0     # a limit above 9999 MW is one
    @test_throws "no zone Z" limits_in_shedding(dir; zones=["Z"])
    @test_throws "tol must not be negative" limits_in_shedding(dir; tol=-1)

    calm = limits_in_shedding(write_results(mktempdir(); unserved=zeros(5, 3), branches=false, gzip=true))
    @test all(iszero, calm.shedding_hours) && all(isnan, calm.share_of_shed_mwh)
    @test all(isempty, calm.zone_pairs[startswith.(calm.interface, "IF_")])
    @test calm.hours_at_limit == t.hours_at_limit
    late = write_results(mktempdir(); iface_times=TIMES .+ Dates.Hour(1))
    @test_throws "the hours of IF_6 are not zonal.nc's" limits_in_shedding(late)
end

# What the full results add for run_totals: the steps' outcomes, the run's time, curtailment and biogenic CO2
function add_run_files(dir)
    write(joinpath(dir, "timing.json"), """{"steps": 2, "objective_total": 5.5e6, "execute_seconds": 90}""")
    CSV.write(joinpath(dir, "optimizer_stats.csv"), DataFrame(termination_status=[1, 7]))
    CSV.write(joinpath(dir, "curtailment_summary.csv"),
              DataFrame(zone=["E", "G", "E"], type=["solar_upv", "solar_upv", "wind"], available_mwh=[60.0, 40.0, 0.0],
                        curtailed_mwh=[10.0, 0.0, 0.0]))
    NCDatasets.NCDataset(joinpath(dir, "zonal.nc"), "a") do ds
        NCDatasets.defVar(ds, "co2_biogenic_t", Float32[3 3 3 3 3; 0 0 0 0 0; 50 50 50 50 50], ("zone", "time"))
        NCDatasets.defVar(ds, "reference_bus_excess_mw", Float32[0, 0, 0, 2, 0], ("time",))
    end
    return dir
end

@testset "run_totals" begin
    dir = add_run_files(write_results(mktempdir(); types=["hydrogen", "gas_ct"]))
    t = run_totals(dir)
    value(quantity, name) = item(t, quantity, name).value
    @test names(t) == ["quantity", "item", "value"] && allunique(eachrow(t[:, 1:2]))
    @test [value("shedding_hours", z) for z in ("NY", "E", "G", "PJM")] == [2, 2, 1, 1]
    @test [value("peak_shed_mw", z) for z in ("NY", "E", "G", "PJM")] == [200, 100, 150, 40]
    @test (value("import_mwh", "PJM"), value("export_mwh", "PJM")) == (100, 0)
    @test (value("import_mwh", "Source_HQ"), value("export_mwh", "Source_HQ")) == (70, 4)
    @test value("hydrogen_mwh", "E") == 50 && value("hydrogen_mwh", "G") == 0 && value("hydrogen_peak_mw", "NY") == 10
    @test !("PJM" in t.item[t.quantity .== "hydrogen_mwh"])
    @test (value("co2_t", "NY"), value("co2_biogenic_t", "NY")) == (15, 15)         # not PJM's
    @test value("curtailed_share", "solar_upv") ≈ 0.1
    @test !("wind" in t.item[t.quantity .== "curtailed_share"])                       # none available
    @test value("excess_mwh", "reference bus") == 2
    @test [value("run", i) for i in ("steps", "objective, summed over steps", "seconds to simulate",
                                     "steps not optimal")] == [2, 5.5e6, 90, 1]
    @test !any(startswith("limit"), t.quantity)

    # Runs of different hours, and items that one run lacks
    later = write_results(mktempdir(); times=TIMES .+ Dates.Day(1), unserved=zeros(5, 3))
    two = run_totals("base" => dir, :later => later)
    @test names(two) == ["quantity", "item", "base", "later"]
    @test all(r -> item(two, r.quantity, r.item).base == r.value, eachrow(t))
    @test (item(two, "unserved_mwh", "PJM").base, item(two, "unserved_mwh", "PJM").later) == (40, 0)
    @test item(two, "generation_mwh", "hydro").base == 0 && item(two, "hydrogen_mwh", "E").later == 0
    @test isnan(item(two, "run", "steps").later)
    @test_throws "label" run_totals("a" => dir, "a" => later)
    @test_throws "label" run_totals("item" => dir)
    @test_throws "needs a results folder" run_totals()
    @test_throws "no zonal.nc" run_totals(mktempdir())
end

@testset "shedding_events" begin
    # The first hour, midnight UTC on January 1, is 7 pm on December 31 in New York
    dir = write_results(mktempdir())
    e = shedding_events(dir)
    @test e.zone == ["E", "G"] && all(==(Dates.Date(2018, 12, 31)), e.day)
    @test (e.hours, e.mwh, e.peak_mw) == ([2, 1], [150, 150], [100, 150])
    @test (e.first_hour, e.last_hour) == ([20, 21], [21, 21])
    @test shedding_events(dir; tol=0.001).hours == [3, 1]
    @test only(shedding_events(dir; zones="PJM").mwh) == 40

    across = shedding_events(write_results(mktempdir(); times=TIMES .+ Dates.Hour(3)))      # from 3 am UTC
    @test across.day[across.zone .== "E"] == [Dates.Date(2018, 12, 31), Dates.Date(2019, 1, 1)]
    @test across.first_hour[across.zone .== "E"] == [23, 0]
    @test isempty(shedding_events(write_results(mktempdir(); unserved=zeros(5, 3))))
    @test_throws "no zone Z" shedding_events(dir; zones=["Z"])
    @test_throws "tol must not be negative" shedding_events(dir; tol=-1)
    @test_throws "NaN" shedding_events(write_results(mktempdir(); unserved=fill(NaN, 5, 3)))
end

@testset "compare_results" begin
    a = write_results(mktempdir())
    b = write_results(mktempdir(); eg_lower=-2600.0, unserved=[0 0 0; 0 0 0; 50 100 0; 0 0 0; 0 0 0],
                      types=["hydro", "nuclear"])
    t = compare_results(a, b)
    ny = item(t, "unserved_mwh", "NY")
    @test ny.a ≈ 300.005 atol=1e-4
    @test ny.b == 150
    @test ny.change ≈ -150.005 atol=1e-4
    @test item(t, "unserved_mwh", "PJM").change == -40
    @test (item(t, "shedding_hours", "NY").a, item(t, "shedding_hours", "NY").b) == (2, 1)
    @test item(t, "net_import_mwh", "PJM").a == 100
    @test item(t, "net_import_mwh", "Sources").a == 65     # 70 less G's 5 of exports
    @test item(t, "generation_mwh", "hydro").a == 50
    @test item(t, "generation_mwh", "gas_ct").change == -35            # the other run has no gas_ct: 0, not NaN
    @test item(t, "co2_t", "NY").a == 15
    @test item(t, "limit_mw", "IF_6 lower (E-G)").change == -1000
    @test item(t, "hours_at_limit", "IF_6 lower (E-G)").b == 0
    @test all(iszero, compare_results(a, a).change)

    idle = write_results(mktempdir(); types=["hydro", "idle"])              # 7 MW of "idle"; gas_ct absent
    @test item(compare_results(idle, a), "generation_mwh", "gas_ct").a == 0
    later = write_results(mktempdir(); year=2034, slack=2.0)
    u = @test_logs (:warn, r"reference bus") (:warn, r"different years: 1994 and 2034") compare_results(a, later)
    @test item(u, "unserved_mwh", "reference bus").change == 10

    # Without interface_branches.csv (no price_duals) in one run, the interfaces still match by name
    plain = write_results(mktempdir(); branches=false)
    for u in (compare_results(a, plain), compare_results(plain, a))
        @test all(iszero, u.change) && nrow(u) == nrow(compare_results(a, a))
        @test item(u, "hours_at_limit", "IF_6 lower (E-G)").a == 2
    end
    later = write_results(mktempdir(); times=TIMES .+ Dates.Day(1))
    @test_throws "do not have the same hours" compare_results(a, later)
end

# scripts/compare_results.jl on two batches: p1 and p2 are in both, p3 and p4 in one; p5 is unfinished in the first
@testset "compare_results.jl" begin
    batches = mktempdir()
    calm = zeros(5, 3)
    for (run, options) in ("a/p1" => (;), "a/p2" => (; unserved=calm), "a/p3" => (;), "a/p5" => (;),
                           "b/p1" => (; unserved=calm), "b/p2" => (; unserved=calm, types=["hydro", "nuclear"]),
                           "b/p4" => (;), "b/p5" => (;))
        dir = write_results(mkpath(joinpath(batches, run)); options...)
        run == "a/p5" || touch(joinpath(dir, "DONE"))
    end
    script = joinpath(@__DIR__, "..", "scripts", "compare_results.jl")
    out = joinpath(batches, "out.csv")
    printed = read(`$(Base.julia_cmd()) --startup-file=no --project=$(dirname(Base.active_project())) $script
                    --out $out $batches/a $batches/b`, String)
    @test occursin("2 pairs of year folders", printed)
    @test occursin("year folders without a match: 1 in a, 2 in b", printed)
    @test occursin(r"gas_ct +35\.0 +17\.5 +-17\.5", printed)       # 0 in one of b's two runs
    @test occursin(r"NY +150\.0 +0\.0 +-150\.0", printed)
    t = CSV.read(out, DataFrame)
    @test sort(unique(t.run)) == ["p1", "p2"]
end

@testset "run_totals.jl and shedding_events.jl" begin
    a, b = write_results(mktempdir()), write_results(mktempdir(); unserved=[0 0 0; 0 0 0; 50 0 0; 0 0 0; 0 0 0])
    calm = write_results(mktempdir(); unserved=zeros(5, 3))
    script(name) = `$(Base.julia_cmd()) --startup-file=no --project=$(dirname(Base.active_project()))
                    $(joinpath(@__DIR__, "..", "scripts", name))`
    out = joinpath(mktempdir(), "out.csv")
    printed = read(`$(script("run_totals.jl")) --out $out a=$a b=$b`, String)
    @test occursin(r"unserved_mwh +a +b\n  NY +300\.0 +50\.0\n", printed) && !occursin(r"^  wind"m, printed)
    @test names(CSV.read(out, DataFrame)) == ["quantity", "item", "a", "b"]
    printed = read(`$(script("shedding_events.jl")) --out $out a=$a b=$b`, String)
    @test occursin(r"E +12-31 +150\.0 +50\.0\n", printed) && occursin(r"G +12-31 +150\.0 +0\.0\n", printed)
    @test occursin("Shedding hours: 2 in a, 1 in b, 1 in both", printed)
    @test CSV.read(out, DataFrame).run == ["a", "a", "b"]
    @test occursin("No New York zone sheds load", read(`$(script("shedding_events.jl")) $calm`, String))
end

for dir in ARGS
    @testset "$dir" begin
        t = limits_in_shedding(dir)
        df = CSV.read(only(filter(isfile, joinpath.(dir, ["interfaces.csv", "interfaces.csv.gz"]))), DataFrame)
        for r in eachrow(t[startswith.(t.interface, "IF_"), :])
            x = df[df.interface .== r.interface, :]
            @test r.hours_at_limit == (r.side == "upper" ? count(x.flow_mw .>= x.ub_mw .- 1) :
                                       count(x.flow_mw .<= x.lb_mw .+ 1))
        end
        @test all(t.shedding_hours_at_limit .<= min.(t.hours_at_limit, t.shedding_hours))
        show(sort(t[t.shedding_hours_at_limit .> 0, :], :share_of_shed_mwh; rev=true); allrows=true, allcols=true)
        println()
    end
end
