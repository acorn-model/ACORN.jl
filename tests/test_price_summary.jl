# Tests of the price queries (src/queries/price_summary.jl) on a small zonal.nc, against values computed by hand.
# From the repository root:
#
#     julia --project=. tests/test_price_summary.jl
#
# With year folders (each holding zonal.nc from a run made with price_duals) as arguments, the test also runs the
# queries on them, checks that the flags and the periods add up and that New York's prices lie within its zones', and
# prints the flagged hours and New York's prices for the year.
#
#     julia --project=. tests/test_price_summary.jl <year folder> [<year folder> ...]
using Test
import Dates
import NCDatasets
import ACORN
using ACORN: penalty_hours, price_summary
using DataFrames: nrow

const ZONES = ["A", "K", "PJM"]
# Seven hours across the end of January
const TIMES = [Dates.DateTime(2019, 1, 31, 22) + Dates.Hour(i) for i in 0:6]

# Hours × zones. Hour 1 is ordinary (with 0.005 MW shed in A, below the tolerance); hour 2 sheds in K; hour 3 has a
# price above the threshold and no penalty in use; hour 4 has a reserve shortfall; hour 5 sheds in PJM, a modeled
# neighbor; hour 6 uses two interfaces' slack, one up and one down; hour 7 the reference bus's, both ways. A has no
# load in hour 1.
const LMP = [30 40 20; 500 5000 25; 1200 4500 30; 900 950 30; 60 70 5000; 50 55 45; 10 12 8]
const LOAD = [0 300 1000; 100 300 1000; 100 300 1000; 100 300 1000; 100 300 1000; 100 300 1000; 100 300 1000]
const UNSERVED = [0.005 0 0; 0 10 0; 0 0 0; 0 0 0; 0 0 2; 0 0 0; 0 0 0]

# zonal.nc with the variables the queries read; `skip` leaves some out, to test the checks
function write_zonal(dir; skip=String[], cost_per_mwh=800.0)
    T, N = length(TIMES), length(ZONES)
    gen = zeros(T, N, 2)
    gen[:, 2, 1] .= 100                         # K's hydrogen units, at cost_per_mwh
    gen[1, 1, 2] = 0.5                          # below 1 MW, so its cost does not count
    cost = zeros(T, N, 2)
    cost[:, 2, 1] .= 100 * cost_per_mwh
    cost[1, 1, 2] = 1e6
    slack_up, slack_down = zeros(T, 2), zeros(T, 2)
    slack_up[6, 1] = 1
    slack_down[6, 2] = 2
    shortfall = zeros(T, 2)
    shortfall[4, 2] = 5
    ref_unserved, ref_excess = zeros(T), zeros(T)
    ref_unserved[7] = 0.25
    ref_excess[7] = 0.75
    NCDatasets.NCDataset(joinpath(dir, "zonal.nc"), "c") do ds
        put(name, a, dims) = name in skip ? nothing :
            NCDatasets.defVar(ds, name, Float32.(ndims(a) > 1 ? permutedims(a, ndims(a):-1:1) : a), reverse(dims))
        NCDatasets.defVar(ds, "time", TIMES, ("time",))
        NCDatasets.defVar(ds, "zone", ZONES, ("zone",))
        NCDatasets.defVar(ds, "zone_in_new_york", Int8[1, 1, 0], ("zone",))
        NCDatasets.defVar(ds, "type", ["hydrogen", "gas_ct"], ("type",))
        NCDatasets.defVar(ds, "interface", ["IF_1", "IF_PJM_corridor"], ("interface",))
        NCDatasets.defVar(ds, "reserve", ["Flex_Up", "Reg_Up"], ("reserve",))
        put("lmp_usd_per_mwh", LMP, ("time", "zone"))
        put("load_after_flex_mw", LOAD, ("time", "zone"))
        put("unserved_mw", UNSERVED, ("time", "zone"))
        put("interface_slack_up_mw", slack_up, ("time", "interface"))
        put("interface_slack_down_mw", slack_down, ("time", "interface"))
        put("reference_bus_unserved_mw", ref_unserved, ("time",))
        put("reference_bus_excess_mw", ref_excess, ("time",))
        put("reserve_shortfall_mw", shortfall, ("time", "reserve"))
        put("generation_mw", gen, ("time", "zone", "type"))
        put("production_cost_usd", cost, ("time", "zone", "type"))
    end
    return dir
end

row(out, zone, period) = only(filter(r -> r.zone == zone && r.period == period, out))
# hours, flagged, reserve shortfall, mean, load-weighted, max, raw load-weighted, capped load-weighted
vals(r) = (r.hours, r.flagged_hours, r.reserve_shortfall_hours, r.mean_usd_per_mwh, r.load_weighted_usd_per_mwh,
           r.max_usd_per_mwh, r.raw_load_weighted_usd_per_mwh, r.capped_load_weighted_usd_per_mwh)
same(a, b) = all(isnan(x) ? isnan(y) : isapprox(x, y; rtol=1e-6) for (x, y) in zip(a, b))

@testset "penalty_hours by hand" begin
    h = penalty_hours(write_zonal(mktempdir()))
    @test h.time == TIMES
    @test h.ny_unserved_mw ≈ [0.005, 10, 0, 0, 0, 0, 0]
    @test h.neighbor_unserved_mw ≈ [0, 0, 0, 0, 2, 0, 0]
    @test h.interface_slack_mw ≈ [0, 0, 0, 0, 0, 3, 0]
    @test h.reference_slack_mw ≈ [0, 0, 0, 0, 0, 0, 1]
    @test h.reserve_shortfall_mw ≈ [0, 0, 0, 5, 0, 0, 0]
    @test h.max_lmp_usd_per_mwh ≈ [40, 5000, 4500, 950, 5000, 55, 12]
    @test h.penalty_in_use == [false, true, false, false, true, true, true]
    @test h.above_threshold == [false, true, true, false, true, false, false]
    @test h.reserve_shortfall == [false, false, false, true, false, false, false]
    @test h.flagged == [false, true, true, false, true, true, true]
    # A higher threshold leaves hour 3, whose price no penalty in use sets; Inf flags by penalties alone
    @test penalty_hours(write_zonal(mktempdir()); threshold=5000).flagged ==
          [false, true, false, false, true, true, true]
    @test penalty_hours(write_zonal(mktempdir()); threshold=Inf).flagged == h.penalty_in_use
    @test penalty_hours(write_zonal(mktempdir()); tol=0.001).penalty_in_use[1]
end

@testset "price_summary by hand" begin
    out = price_summary(write_zonal(mktempdir()))
    @test unique(out.zone) == ["A", "K", "PJM", "NY"]
    @test unique(out.period) == vcat(Dates.monthabbr.(1:12), "year")
    @test size(out, 1) == 4 * 13
    # Hours 1 and 4 are kept. A has no load in hour 1, so its January load-weighted mean is NaN.
    @test same(vals(row(out, "A", "Jan")), (2, 1, 0, 30, NaN, 30, 500, 500))
    @test same(vals(row(out, "A", "Feb")), (5, 4, 1, 900, 900, 900, 444, 404))
    @test same(vals(row(out, "A", "year")), (7, 5, 1, 465, 900, 900, 272000 / 600, 252000 / 600))
    @test same(vals(row(out, "K", "Jan")), (2, 1, 0, 40, 40, 40, 2520, 520))
    @test same(vals(row(out, "K", "Feb")), (5, 4, 1, 950, 950, 950, 1117.4, 417.4))
    @test same(vals(row(out, "K", "year")), (7, 5, 1, 495, 495, 950, 10627 / 7, 3127 / 7))
    @test same(vals(row(out, "PJM", "year")), (7, 5, 1, 25, 25, 30, 5158 / 7, 1158 / 7))
    # New York's hourly price, weighted by A's and K's loads: [40, 3875, 3675, 937.5, 67.5, 53.75, 11.5], with
    # weights [300, 400, 400, 400, 400, 400, 400]; capped at 1,000 zone by zone, hour 2's is 875 and hour 3's 1,000
    @test same(vals(row(out, "NY", "Jan")), (2, 1, 0, 40, 40, 40, 1562000 / 700, 362000 / 700))
    @test same(vals(row(out, "NY", "Feb")), (5, 4, 1, 937.5, 937.5, 937.5, 949.05, 414.05))
    @test same(vals(row(out, "NY", "year")), (7, 5, 1, 488.75, 387000 / 700, 937.5, 3460100 / 2700, 1190100 / 2700))
    # Months the run did not simulate
    @test same(vals(row(out, "NY", "Mar")), (0, 0, 0, NaN, NaN, NaN, NaN, NaN))
end

@testset "options and checks" begin
    dir = write_zonal(mktempdir())
    # Without the reserve-shortfall hour only hour 1 is kept
    out = price_summary(dir; exclude_reserve_shortfall=true)
    @test same(vals(row(out, "NY", "year")), (7, 5, 1, 40, 40, 40, 3460100 / 2700, 1190100 / 2700))
    @test same(vals(row(out, "A", "Feb"))[4:6], (NaN, NaN, NaN))
    @test all(isnan, price_summary(dir; cap=nothing).capped_load_weighted_usd_per_mwh)
    @test row(price_summary(dir; cap=2000), "K", "year").capped_load_weighted_usd_per_mwh ≈
          (40 + 2000 + 2000 + 950 + 70 + 55 + 12) / 7
    # A unit type that costs more than the threshold
    @test_logs (:warn, r"hydrogen units in K cost up to 1200") price_summary(write_zonal(mktempdir();
                                                                                       cost_per_mwh=1200))
    @test_logs price_summary(dir)
    # Without the units' costs the check is skipped, with a warning
    @test_logs (:warn, r"costs are not checked") price_summary(write_zonal(mktempdir(); skip=["production_cost_usd"]))
    # A missing penalty variable is an error, not 0
    for v in ACORN.PENALTY_VARIABLES
        @test_throws ErrorException penalty_hours(write_zonal(mktempdir(); skip=[v]))
    end
    @test_throws ErrorException price_summary(write_zonal(mktempdir(); skip=["lmp_usd_per_mwh"]))
    @test_throws ErrorException price_summary(write_zonal(mktempdir(); skip=["load_after_flex_mw"]))
    @test_throws ErrorException price_summary(dir; cap=0)
    @test_throws ErrorException price_summary(dir; tol=-1)
    @test_throws ErrorException penalty_hours(dir; threshold=NaN)
    @test_throws ErrorException price_summary(mktempdir())
end

for dir in ARGS
    @testset "price queries on $dir" begin
        h = penalty_hours(dir)
        @test h.flagged == (h.penalty_in_use .| h.above_threshold)
        @test all(h.max_lmp_usd_per_mwh[.!h.flagged] .<= ACORN.PRICE_THRESHOLD_USD_PER_MWH)
        out = price_summary(dir)
        months = Dates.monthabbr.(1:12)
        for zone in unique(out.zone)
            y = row(out, zone, "year")
            for col in (:hours, :flagged_hours, :reserve_shortfall_hours)
                @test y[col] == sum(row(out, zone, m)[col] for m in months)
            end
            @test y.flagged_hours == count(h.flagged) && y.hours == nrow(h)
            @test y.capped_load_weighted_usd_per_mwh <= y.raw_load_weighted_usd_per_mwh + 1e-9
            @test y.max_usd_per_mwh <= ACORN.PRICE_THRESHOLD_USD_PER_MWH
        end
        # New York's load-weighted means lie within its zones'
        ny_zones = NCDatasets.NCDataset(joinpath(dir, "zonal.nc")) do ds
            String.(ds["zone"][:])[ds["zone_in_new_york"][:] .== 1]
        end
        for p in vcat(months, "year"), col in (:load_weighted_usd_per_mwh, :raw_load_weighted_usd_per_mwh,
                                               :capped_load_weighted_usd_per_mwh)
            zv = [row(out, z, p)[col] for z in ny_zones]
            any(isnan, zv) || @test minimum(zv) - 1e-6 <= row(out, "NY", p)[col] <= maximum(zv) + 1e-6
        end
        ny = row(out, "NY", "year")
        println(dir, ": ", nrow(h), " hours; flagged ", count(h.flagged), " (penalty in use ", count(h.penalty_in_use),
                ", above the threshold ", count(h.above_threshold), ", both ",
                count(h.penalty_in_use .& h.above_threshold), "); reserve shortfall ", count(h.reserve_shortfall),
                "; New York's load-weighted price: unflagged ", round(ny.load_weighted_usd_per_mwh; digits=1),
                ", raw ", round(ny.raw_load_weighted_usd_per_mwh; digits=1), ", capped ",
                round(ny.capped_load_weighted_usd_per_mwh; digits=1), " \$/MWh")
    end
end
