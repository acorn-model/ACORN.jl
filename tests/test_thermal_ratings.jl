# Tests of thermal_derating "ambient" and "both" (src/model/thermal_ratings.jl): the units' ratings and the temperatures
# at which they hold, capacity by temperature, and its combination with forced outages. test_thermal_derating.jl tests
# the outages, and the series and constraint that both parts use. From the repository root:
#
#     julia --project=. tests/test_thermal_ratings.jl
using Test
using DataFrames
import ACORN

thermal = DataFrame(Name=["CC_A", "ST_J"], UnitType=["Combined Cycle", "Steam Turbine"], zone=["A", "J"],
                    Pmax=[400.0, 200.0], summer_mw=[340.0, 200.0], winter_mw=[400.0, 190.0])
nuclear = DataFrame(Name=["Nuke_B"], zone=["B"], Pmax=[600.0], summer_mw=[590.0], winter_mw=[600.0])
hydrogen = DataFrame(name=["H2_J"], zone=["J"], pmax=[1000.0], summer_mw=[860.0], winter_mw=[1000.0])
neighbor_units = DataFrame(unit=["PJME_cc", "ISONE_wind"], technology=["thermal", "wind"],
                           region=["PJM_East", "ISONE"], bus=[1, 2], pmax_mw=[10_000.0, 500.0])
neighbor_thermal = DataFrame(Name=["PJME_cc"], UnitType=["Combined Cycle"], Pmax=[10_000.0], summer_mw=[8_800.0],
                             winter_mw=[10_000.0])
units = ACORN.derating_units(; thermal, nuclear, hydrogen, neighbor_units, neighbor_thermal)
points = DataFrame(region=["A", "B", "J", "PJM_East"], summer_c=[30.0, 29.0, 32.0, 34.0],
                   winter_c=[-10.0, -11.0, -8.0, -6.0])

@testset "unit_ratings" begin
    r = ACORN.unit_ratings(units; thermal, nuclear, hydrogen, neighbor_thermal)
    @test r.unit == units.unit
    share(name) = (row = r[only(findall(==(name), r.unit)), :]; (row.summer, row.winter))
    @test all(share("CC_A") .≈ (0.85, 1.0)) && all(share("ST_J") .≈ (1.0, 0.95))
    @test all(share("H2_J") .≈ (0.86, 1.0)) && all(share("PJME_cc") .≈ (0.88, 1.0))
    # New York only (neighbors "fixed_price")
    ny = ACORN.derating_units(; thermal, nuclear, hydrogen)
    @test nrow(ACORN.unit_ratings(ny; thermal, nuclear, hydrogen)) == 4
    # an empty table needs no ratings
    @test nrow(ACORN.unit_ratings(units[units.unit .!= "H2_J", :]; thermal, nuclear, neighbor_thermal,
                                  hydrogen=DataFrame(name=String[], zone=String[], pmax=Float64[]))) == 4
    @test_throws "needs the column winter_mw in nuclear_config.csv" ACORN.unit_ratings(units; thermal, hydrogen,
        neighbor_thermal, nuclear=select(nuclear, Not(:winter_mw)))
    for bad in (missing, 0.0, 401.0)
        t = copy(thermal)
        t.summer_mw = Union{Missing, Float64}[bad, 200.0]
        @test_throws "they are not for CC_A (thermal_config.csv)" ACORN.unit_ratings(units; thermal=t, nuclear,
                                                                                     hydrogen, neighbor_thermal)
    end
    @test_throws "no ratings for PJME_cc" ACORN.unit_ratings(units; thermal, nuclear, hydrogen)
end

@testset "check_rating_temperatures" begin
    at = ACORN.check_rating_temperatures(points, units.column)
    @test at["J"] == (summer=32.0, winter=-8.0)
    @test_throws "no row for J" ACORN.check_rating_temperatures(points[points.region .!= "J", :], units.column)
    @test_throws "more than once" ACORN.check_rating_temperatures(vcat(points, points[1:1, :]), units.column)
    @test_throws "lacks the column winter_c" ACORN.check_rating_temperatures(select(points, Not(:winter_c)), ["A"])
    @test_throws "must be above its winter" ACORN.check_rating_temperatures(
        DataFrame(region=["A"], summer_c=[-10.0], winter_c=[30.0]), ["A"])
end

@testset "rated_share" begin
    at = (summer=30.0, winter=-10.0)
    @test ACORN.rated_share(-10, 0.85, 1.0, at) ≈ 1.0
    @test ACORN.rated_share(30, 0.85, 1.0, at) ≈ 0.85
    @test ACORN.rated_share(10, 0.85, 1.0, at) ≈ 0.925            # halfway
    @test ACORN.rated_share(-25, 0.85, 1.0, at) ≈ 1.0             # held in the cold
    @test ACORN.rated_share(38, 0.85, 1.0, at) ≈ 0.82             # the line continues in the heat
    @test ACORN.rated_share(60, 0.1, 1.0, at) == 0.0              # never below 0
    # a summer rating above the winter one: up the line, then held
    @test ACORN.rated_share(10, 1.0, 0.95, at) ≈ 0.975
    @test ACORN.rated_share(38, 1.0, 0.95, at) ≈ 1.0
end

@testset "rated_shares and forced outages" begin
    ratings = ACORN.unit_ratings(units; thermal, nuclear, hydrogen, neighbor_thermal)
    at = ACORN.check_rating_temperatures(points, units.column)
    temps = DataFrame(A=[-20.0, 30.0], B=[-20.0, 29.0], J=[12.0, 36.0], PJM_East=[-6.0, 34.0])
    rated = ACORN.rated_shares(units, ratings, at, temps)
    column(name) = rated[:, only(findall(==(name), units.unit))]
    @test column("CC_A") ≈ [1.0, 0.85]
    @test column("H2_J") ≈ [0.93, 0.86 - 0.14 * 4 / 40]
    @test column("PJME_cc") ≈ [1.0, 0.88]
    @test all(0 .<= rated .<= 1)
    @test_throws "no column for J" ACORN.rated_shares(units, ratings, at, select(temps, Not(:J)))
    @test_throws "order of the units" ACORN.rated_shares(units, reverse(ratings), at, temps)

    # At the median the outage rates don't depend on capacity; above it, each fleet's capacity out is taken from its
    # capacity at the hour's temperature
    @test ACORN.availability(units, temps, 0.5; rated) ≈ ACORN.availability(units, temps, 0.5)
    scaled(t) = transform(units, [:capacity_mw, :unit_mw] .=> (c -> c .* rated[t, :]) .=> [:capacity_mw, :unit_mw])
    a = ACORN.availability(units, temps, 0.9; rated)
    for t in 1:2
        @test a[t, :] ≈ ACORN.availability(scaled(t), temps, 0.9)[t, :]
    end
    @test a != ACORN.availability(units, temps, 0.9)
end
