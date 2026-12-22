# Tests of the shedding-limits and run-comparison queries (src/queries/limits_in_shedding.jl) on small results folders,
# against values computed by hand. From the repository root:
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
using ACORN: compare_results, limits_in_shedding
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
              DataFrame(DateTime=times, source="Source_HQ", zone="E", import_mw=SOURCE, import_cap_mw=SOURCE_CAP))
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
