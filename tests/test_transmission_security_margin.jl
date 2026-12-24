# Tests of the transmission security margin query (src/queries/transmission_security_margin.jl) on a small results
# folder, against values computed by hand. From the repository root:
#
#     julia --project=. tests/test_transmission_security_margin.jl
#
# With year folders (each holding zonal.nc, unit_summary.csv, ties.csv and, with neighbors "modeled",
# neighbor_ties.csv) as arguments, the test also runs the query with the pairs for New York City on them and checks
# that every hour's margin adds up, that the external imports equal the ties' flows into the city, and that storage
# only fills deficits; and, with NYISO's fixed imports and storage full each day, that the margin adds up and storage
# stays within its power and energy.
#
#     julia --project=. tests/test_transmission_security_margin.jl <year folder> [<year folder> ...]
using Test
import CSV
import Dates
import NCDatasets
import ACORN
using DataFrames: DataFrame, nrow
using ACORN: transmission_security_margin, security_margin_summary, security_margin_days

const ZONES = ["I", "J", "PJM_East"]
const TYPES = ["gas_cc", "nuclear", "wind_offshore", "solar_upv"]
const STORAGE = ["battery", "pumped_hydro"]
# J's link is named from J, as ACORN names the pair in production, so its flow into J is negative
const PAIRS = ["I->J", "J->PJM_East", "I->PJM_East"]
# Two winter hours, then three summer hours, across the change of season
const TIMES = [Dates.DateTime(2019, 4, 30, 22), Dates.DateTime(2019, 4, 30, 23), Dates.DateTime(2019, 5, 1, 0),
               Dates.DateTime(2019, 5, 1, 1), Dates.DateTime(2019, 5, 1, 2)]

# Zone J's columns, by hour; zone I's should not count, and PJM_East is outside New York
const LOAD_J = [3700, 3700, 1000, 3000, 3830]
const HQ_J = (import_mw=[600, 600, 0, 700, 700], export_mw=[0, 0, 100, 0, 0])
const HTP = [200, -50, 300, -400, 100]                     # into J from PJM_East, the only link

function write_results(dir; times=TIMES, nan_flow=false)
    T, N = length(times), length(ZONES)
    load = fill(9999.0, T, N)
    load[:, 2] .= LOAD_J
    available = fill(NaN, T, N, length(TYPES))                     # NaN for the types that are not curtailable
    available[:, 1, 3:4] .= 777                                   # zone I's wind and solar
    available[:, 2, 3] .= [100, 0, 500, 200, 0]                   # J's offshore wind
    available[:, 2, 4] .= [0, 0, 0, 300, 0]                       # J's solar
    energy, charge, discharge = zeros(T, N, 2), zeros(T, N, 2), zeros(T, N, 2)
    energy[:, 2, 1] .= [50, 0, 0, 400, 300]                       # J's batteries, at the end of each hour
    energy[:, 2, 2] .= [50, 0, 0, 20, 20]                         # J's pumped hydro
    discharge[1, 2, 1] = 92                                       # so the batteries held 50 + 92 / 0.92 = 150 MWh
    charge[1, 2, 2] = 10                                          # and the pumped hydro 50 - 0.866 * 10 = 41.34 MWh
    energy[:, 1, :] .= 5000                                       # zone I's storage
    source_import, source_export = zeros(T, N), zeros(T, N)
    source_import[:, 2] .= HQ_J.import_mw
    source_export[:, 2] .= HQ_J.export_mw
    source_import[:, 1] .= 50
    flow = zeros(T, length(PAIRS))
    flow[:, 1] .= 4000                                            # I -> J, within New York
    flow[:, 2] .= .-HTP                                           # J -> PJM_East
    flow[:, 3] .= 300                                             # I -> PJM_East, not into J
    nan_flow && (flow[1, 2] = NaN)
    NCDatasets.NCDataset(joinpath(dir, "zonal.nc"), "c") do ds
        put(name, a, dims) = NCDatasets.defVar(ds, name, Float32.(ndims(a) > 1 ? permutedims(a, ndims(a):-1:1) : a),
                                               reverse(dims))
        NCDatasets.defVar(ds, "time", times, ("time",))
        NCDatasets.defVar(ds, "zone", ZONES, ("zone",))
        NCDatasets.defVar(ds, "zone_in_new_york", Int8[1, 1, 0], ("zone",))
        NCDatasets.defVar(ds, "type", TYPES, ("type",))
        NCDatasets.defVar(ds, "storage_type", STORAGE, ("storage_type",))
        NCDatasets.defVar(ds, "zone_pair", PAIRS, ("zone_pair",))
        # Plain Strings: NCDatasets writes string variables from String vectors
        NCDatasets.defVar(ds, "zone_pair_from", String.(first.(split.(PAIRS, "->"))), ("zone_pair",))
        NCDatasets.defVar(ds, "zone_pair_to", String.(last.(split.(PAIRS, "->"))), ("zone_pair",))
        put("load_mw", load, ("time", "zone"))
        put("load_after_flex_mw", load .- 100, ("time", "zone"))
        put("available_mw", available, ("time", "zone", "type"))
        put("storage_energy_mwh", energy, ("time", "zone", "storage_type"))
        put("storage_charge_mw", charge, ("time", "zone", "storage_type"))
        put("storage_discharge_mw", discharge, ("time", "zone", "storage_type"))
        put("source_import_mw", source_import, ("time", "zone"))
        put("source_export_mw", source_export, ("time", "zone"))
        put("flow_mw", flow, ("time", "zone_pair"))
    end
    CSV.write(joinpath(dir, "unit_summary.csv"),
              DataFrame(unit=["G1", "N1", "G2", "B1", "P1", "W1"],
                        type=["gas_cc", "nuclear", "gas_cc", "battery", "pumped_hydro", "wind_offshore"],
                        zone=["J", "J", "I", "J", "J", "J"], bus=[81, 82, 70, 81, 82, 81],
                        capacity_mw=[500, 1200, 9999, 300, 100, 800]))
    ties = DataFrame(DateTime=times, source="Source_HQ_J_81", bus=81, zone="J", import_mw=HQ_J.import_mw,
                     export_mw=HQ_J.export_mw)
    append!(ties, DataFrame(DateTime=times, source="Source_X_70", bus=70, zone="I", import_mw=50, export_mw=0))
    CSV.write(joinpath(dir, "ties.csv"), ties)
    # HTP lands at bus 81 in J; NEP at bus 79 in K, which zonal.nc does not hold
    neighbor_ties = DataFrame(DateTime=times, region="PJM_East", tie="HTP", kind="link", ext_bus=125, ny_bus=81,
                              rating_mw=660, flow_to_ny_mw=HTP)
    append!(neighbor_ties, DataFrame(DateTime=times, region="PJM_East", tie="NEP", kind="link", ext_bus=124, ny_bus=79,
                                     rating_mw=660, flow_to_ny_mw=500))
    CSV.write(joinpath(dir, "neighbor_ties.csv"), neighbor_ties)
    CSV.write(joinpath(dir, "branches.csv"),
              DataFrame(branch=["70-81", "79-70"], kind="Line", from_bus=[70, 79], to_bus=[81, 70],
                        from_zone=["I", "K"], to_zone=["J", "I"], rating_mw=missing, hourly_rating=false,
                        hours_at_limit=0))
    return dir
end

const TEST_PAIRS = [
    (name="a", import_limit_mw=(summer=3000, winter=2000), lost_unit_mw=500, lost_imports=["HQ_J"]),
    (name="b", import_limit_mw=1500, lost_unit_mw=(summer=400, winter=300), lost_imports=["HTP"]),
]

margin(dir; kw...) = transmission_security_margin(dir; merge((zones=["J"], contingencies=TEST_PAIRS,
                                                              eford=(summer=0.1, winter=0.0),
                                                              unavailable_mw=(summer=0, winter=100)), values(kw))...)

@testset "transmission_security_margin by hand" begin
    dir = write_results(mktempdir())
    df = @test_logs (:warn, r"N1 \(nuclear, 1200 MW\)") margin(dir)
    @test df.time == TIMES
    @test df.season == ["winter", "winter", "summer", "summer", "summer"]
    @test df.load_mw == LOAD_J
    # Thermal: 1,700 MW in J; winter 1,700 - 100 unavailable, summer 1,700 * 0.9
    @test df.thermal_mw ≈ [1600, 1600, 1530, 1530, 1530]
    @test df.renewable_mw == [100, 0, 500, 500, 0]
    # HQ_J's net import plus HTP's flow into J, which the zone pair J->PJM_East carries with the opposite sign
    @test df.external_import_mw == [800, 550, 200, 300, 800]
    # What remains after each pair's lost imports, floored at 0:
    #   a (loses HQ_J: 600, 600, 0, 700, 700):  200, -50 -> 0, 200, -400 -> 0, 100
    #   b (loses HTP: 200, 0, 300, 0, 100):     600, 550, -100 -> 0, 300, 700
    # Thermal + renewables - load: -2000, -2100, 1030, -970, -2300
    #   a: 2000 - 500 + ... = -300, -600, 3730, 1530, 300
    #   b: 1500 - unit + ... = -200, -350, 2130, 430, -500
    @test df.margin_mw ≈ [-300, -600, 2130, 430, -500]
    @test df.limiting_pair == ["a", "a", "b", "b", "b"]
    @test df.import_limit_mw == [2000, 2000, 1500, 1500, 1500]
    @test df.lost_unit_mw == [500, 500, 400, 400, 400]
    @test df.lost_import_mw == [600, 600, 300, 0, 100]
    # Hours 1-2: the batteries start with 150 MWh and give 138 MW in hour 1, and the pumped hydro its 41.34 MWh, 35.80
    # MW; both are then empty. Hour 5: the energy stored at the end of hour 4, 400 MWh of batteries at 300 MW and
    # 20 MWh of pumped hydro, 17.32 MW.
    @test df.storage_mw ≈ [138 + 41.34 * 0.866, 0, 0, 0, 300 + 20 * 0.866] atol = 1e-3
    @test df.margin_with_storage_mw ≈ [-300 + 138 + 41.34 * 0.866, -600, 2130, 430, -500 + 317.32] atol = 1e-3

    s = security_margin_summary(df)
    @test s.period == ["summer", "winter", "year"]
    @test s.hours == [3, 2, 5]
    @test s.negative_hours_no_storage == [1, 2, 3]
    @test s.negative_hours == [1, 2, 3]
    @test s.deficit_mwh ≈ [182.68, 726.19956, 908.87956] atol = 1e-3
    @test s.longest_run_h == [1, 2, 2]
    @test s.min_margin_no_storage_mw ≈ [-500, -600, -600]
    @test s.min_margin_no_storage_time == TIMES[[5, 2, 2]]
    @test s.min_margin_mw ≈ [-182.68, -600, -600] atol = 1e-3
    @test s.min_margin_time == TIMES[[5, 2, 2]]
    @test s.limiting_pair == ["b", "a", "a"]

    days = security_margin_days(df)
    @test days.date == [Dates.Date(2019, 4, 30), Dates.Date(2019, 5, 1)]
    @test days.negative_hours == [2, 1]
    @test days.deficit_mwh ≈ [726.19956, 182.68] atol = 1e-3
    @test days.min_margin_no_storage_mw == [-600, -500]
    @test nrow(security_margin_days(df; n=1)) == 1

    # Flexible demand lowers J's load by 100 MW in every hour
    flex = margin(dir; flexible_demand=true)
    @test flex.margin_mw ≈ df.margin_mw .+ 100

    # The pairs for New York City, with the default forced outage rates. Hour 1 (winter): thermal 1,700 * 0.94, so the
    # CHPE pair gives 4,814 - 977 + 200 - 2,002 = 2,035 and the cable pair 3,864 - 977 + 800 - 2,002 = 1,685. Hour 4
    # (summer): thermal 1,700 * 0.93, so 4,814 - 988 + 0 - 919 = 2,907 and 3,889 - 988 + 300 - 919 = 2,282.
    nyc = @test_logs (:warn,) transmission_security_margin(dir)
    @test nyc.limiting_pair[[1, 4]] == fill(ACORN.NYC_CONTINGENCIES[2].name, 2)
    @test nyc.margin_mw[[1, 4]] ≈ [1685, 2282]
    # With NYISO's fixed imports, 1,390 MW in summer and 140 MW in winter, of which the CHPE pair loses 1,250 MW in
    # summer: hour 1, 4,814 - 977 + 140 - 2,002 = 1,975 and 3,864 - 977 + 140 - 2,002 = 1,025; hour 4,
    # 4,814 - 988 + 140 - 919 = 3,047 and 3,889 - 988 + 1,390 - 919 = 3,372
    nyc_fixed = @test_logs (:warn,) transmission_security_margin(dir; imports=:fixed)
    @test nyc_fixed.limiting_pair[[1, 4]] == [p.name for p in ACORN.NYC_CONTINGENCIES[[2, 1]]]
    @test nyc_fixed.margin_mw[[1, 4]] ≈ [1025, 3047]
    @test nyc_fixed.lost_import_mw[[1, 4]] == [0, 1250]
end

@testset "transmission_security_margin with NYISO's fixed imports and full storage" begin
    dir = write_results(mktempdir())
    # The fixed imports need no tie flows
    rm(joinpath(dir, "ties.csv"))
    rm(joinpath(dir, "neighbor_ties.csv"))
    fixed_pairs = [merge(TEST_PAIRS[1], (fixed_lost_import_mw=(summer=1700, winter=0),)), TEST_PAIRS[2]]
    df = @test_logs (:warn, r"N1 \(nuclear, 1200 MW\)") margin(dir; contingencies=fixed_pairs, imports=:fixed,
                                                                 fixed_imports_mw=(summer=1600, winter=200))
    @test df.external_import_mw == [200, 200, 1600, 1600, 1600]
    # Winter: a 2,000 - 500 + 200 = 1,700, b 1,500 - 300 + 200 = 1,400. Summer: a 3,000 - 500 + max(1,600 - 1,700, 0)
    # = 2,500, b 1,500 - 400 + 1,600 = 2,700. Thermal + renewables - load: -2,000, -2,100, 1,030, -970, -2,300.
    @test df.margin_mw ≈ [-600, -700, 3530, 1530, 200]
    @test df.limiting_pair == ["b", "b", "a", "a", "a"]
    @test df.lost_import_mw == [0, 0, 1700, 1700, 1700]
    # Storage as the run stored it: hour 1 as before, then empty
    @test df.storage_mw ≈ [138 + 41.34 * 0.866, 0, 0, 0, 0] atol = 1e-3

    # Full each day: 400 MWh of batteries and 50 MWh of pumped hydro, the most the run stored. Margins -300, -600,
    # 2,130, 430, -500, as by hand above. Hour 1: 300 MW of batteries, leaving 400 - 300 / 0.92 MWh, 68 MW; hour 2:
    # those 68 MW and the pumped hydro's 50 * 0.866 = 43.3 MW. May 1: full again, so hour 5 gets 300 + 43.3 MW.
    full = @test_logs (:warn,) margin(write_results(mktempdir()); storage_start=:full)
    @test full.margin_mw ≈ [-300, -600, 2130, 430, -500]
    @test full.storage_mw ≈ [300, 68 + 43.3, 0, 0, 300 + 43.3] atol = 1e-6
    @test full.margin_with_storage_mw ≈ [0, -488.7, 2130, 430, -156.7] atol = 1e-6
    @test !signbit(full.margin_with_storage_mw[1])

    @test_throws "imports must be :run or :fixed" margin(dir; imports=:nyiso)
    @test_throws "storage_start must be :run or :full" margin(dir; storage_start=:empty)
    @test_throws "needs fixed_imports_mw" margin(dir; imports=:fixed)
    @test_throws "fixed_lost_import_mw must not be negative" margin(dir; imports=:fixed, fixed_imports_mw=0,
        contingencies=[merge(TEST_PAIRS[2], (fixed_lost_import_mw=-1,))])
end

@testset "transmission_security_margin's checks" begin
    dir = write_results(mktempdir())
    pair(lost; limit=1000) = [(name="x", import_limit_mw=limit, lost_unit_mw=0, lost_imports=lost)]
    @test_throws "has no zone Q" margin(dir; zones=["Q"])
    @test_throws "PJM_East is not a New York zone" margin(dir; zones=["PJM_East"])
    @test_throws "give contingencies for I" transmission_security_margin(dir; zones=["I"])
    @test_throws "eford must be at least 0" margin(dir; eford=1.0)
    @test_throws "unavailable_mw must be a number" margin(dir; unavailable_mw=(summer=1,))
    @test_throws "import_limit_mw must be finite" transmission_security_margin(dir; contingencies=pair([]; limit=NaN))
    @test_throws "is named NOPE" transmission_security_margin(dir; contingencies=pair(["NOPE"]))
    # A Source and a tie that land outside J
    @test_throws "X lands in I" transmission_security_margin(dir; contingencies=pair(["X"]))
    @test_throws "NEP lands in K" transmission_security_margin(dir; contingencies=pair(["NEP"]))
    @test_throws "same name" transmission_security_margin(dir; contingencies=[TEST_PAIRS[1], TEST_PAIRS[1]])
    gap = write_results(mktempdir(); times=TIMES .+ [Dates.Hour(0), Dates.Hour(0), Dates.Hour(1), Dates.Hour(1),
                                                     Dates.Hour(1)])
    @test_throws "not consecutive" margin(gap)
    nan = write_results(mktempdir(); nan_flow=true)
    @test_throws "the margin is NaN in 1 hours" margin(nan)
end

# The margin's parts add up in every hour, the external imports are the ties' flows into the city, and storage fills
# only deficits, within its power
function check_folder(dir)
    df = transmission_security_margin(dir)
    units = CSV.read(joinpath(dir, "unit_summary.csv"), DataFrame)
    j = units.zone .== "J"
    power = sum(units.capacity_mw[j .& in.(units.type, Ref(["battery", "pumped_hydro"]))]; init=0.0)
    @test df.margin_mw ≈ df.import_limit_mw .- df.lost_unit_mw .+
                         max.(df.external_import_mw .- df.lost_import_mw, 0) .+
                         df.thermal_mw .+ df.renewable_mw .- df.load_mw
    # The Sources at J's buses, and the ties that land at the buses of J's units
    ties = CSV.read(joinpath(dir, "ties.csv"), DataFrame)
    ties = ties[ties.zone .== "J", :]
    inflow = Dict{Dates.DateTime, Float64}()
    foreach(r -> inflow[r.DateTime] = get(inflow, r.DateTime, 0.0) + r.import_mw - r.export_mw, eachrow(ties))
    nt = filter(isfile, joinpath.(dir, ["neighbor_ties.csv", "neighbor_ties.csv.gz"]))
    if !isempty(nt)
        links = CSV.read(first(nt), DataFrame)
        links = links[in.(links.ny_bus, Ref(Set(units.bus[j]))), :]
        foreach(r -> inflow[r.DateTime] = get(inflow, r.DateTime, 0.0) + r.flow_to_ny_mw, eachrow(links))
    end
    @test df.external_import_mw ≈ [get(inflow, t, 0.0) for t in df.time] atol = 1e-2
    @test all(df.storage_mw .>= 0)
    @test all(df.storage_mw .<= power .+ 1e-6)
    @test all(df.storage_mw[df.margin_mw .>= 0] .== 0)
    @test all(df.margin_with_storage_mw[df.margin_mw .< 0] .<= 0)
    @test !any(signbit, df.margin_with_storage_mw[df.margin_with_storage_mw .== 0])   # 0, not -0, when covered
    @test df.margin_with_storage_mw ≈ df.margin_mw .+ df.storage_mw
    s = security_margin_summary(df)
    @test s.hours[3] == nrow(df)
    @test s.negative_hours[3] == count(<(0), df.margin_with_storage_mw)

    # NYISO's fixed imports, and storage full each day; each day's discharge draws at most the full energy
    ny = transmission_security_margin(dir; imports=:fixed, storage_start=:full)
    @test ny.external_import_mw == [s == "summer" ? 1390 : 140 for s in ny.season]
    @test ny.margin_mw ≈ ny.import_limit_mw .- ny.lost_unit_mw .+
                         max.(ny.external_import_mw .- ny.lost_import_mw, 0) .+
                         ny.thermal_mw .+ ny.renewable_mw .- ny.load_mw
    @test all(0 .<= ny.storage_mw .<= power .+ 1e-6)
    @test all(ny.storage_mw[ny.margin_mw .>= 0] .== 0)
    @test ny.margin_with_storage_mw ≈ ny.margin_mw .+ ny.storage_mw
    full_mwh = NCDatasets.NCDataset(joinpath(dir, "zonal.nc")) do ds
        e = ACORN._zonal_array(ds, "storage_energy_mwh")
        jz = findfirst(==("J"), String.(ds["zone"][:]))
        sum(maximum(e[:, jz, k]) for k in axes(e, 3))
    end
    days = Dates.Date.(ny.time)
    @test all(sum(ny.storage_mw[days .== d]) <= 0.92 * full_mwh + 1e-6 for d in unique(days))
    return s, security_margin_summary(ny)
end

if !isempty(ARGS)
    @testset "transmission_security_margin on $(basename(dir))" for dir in ARGS
        for (label, s) in zip(("run", "NYISO"), check_folder(dir))
            println(dir, " (", label, "): ", s.negative_hours_no_storage[3],
                    " negative hours without storage (lowest ", round(s.min_margin_no_storage_mw[3]), " MW at ",
                    s.min_margin_no_storage_time[3], "), ",
                    s.negative_hours[3], " with storage, ", round(s.deficit_mwh[3]), " MWh")
        end
    end
end
