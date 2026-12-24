# One day of the example with the options on that change its limits from hour to hour, multi-day hydro limits, prices and
# the full results file, on made-up series. From the repository root:
#
#     julia --project=. tests/test_hourly_limits.jl
# The model's variables stay in Main (new_process=false), so the test keeps its own in a module.
module HourlyLimits
using Test
using NCDatasets
include(joinpath(@__DIR__, "made_up_inputs.jl"))

limits = CSV.read(joinpath(REPO, "src", "data", "interface_limits_rna2026.csv"), DataFrame)
interconnects = CSV.read(joinpath(GRID, "external_interconnects.csv"), DataFrame)
const LINES = ["29-37", "35-73", "67-138"]      # the lines with a rating of their own
const PERIOD = 12                               # hours in each of the made-up hydro periods

# Ratios of the static limits, highest at a different hour for each interface and line
interface_ratio = Dict("IF_$(r.index)" => daily(0.7, 1.0, 3i) for (i, r) in enumerate(eachrow(limits)))
line_ratio = Dict(l => daily(0.8, 1.0, 6i) for (i, l) in enumerate(LINES))
tie_cap = Dict{String, Vector{Float64}}()
for (i, r) in enumerate(eachrow(interconnects))
    tie_cap["Source_$(r.name)_$(r.bus_id)_import"] = r.if_max_mw .* daily(0.5, 1.0, 5i)
    tie_cap["Source_$(r.name)_$(r.bus_id)_export"] = -r.if_min_mw .* daily(0.5, 1.0, 5i + 12)
end

series = series_folder()
write_series(series, "interface_ratings", interface_ratio)
write_series(series, "line_ratings", line_ratio)
write_series(series, "tie_limits", tie_cap)
write_series(series, "hydro_periods", ["hydro_00" => repeat(1:(length(HOURS) ÷ PERIOD); inner=PERIOD)])

# one_way_trade=false leaves no whole-number decisions, so the solution and its prices are exact
folder = ACORN.run_year(TEST_RUN, 1983; solver="highs", max_steps=1, series_dir=series, output_dir=mktempdir(),
                        new_process=false, transmission_ratings="dynamic", neighbor_buses=true,
                        tie_limits="tie_limits_{year}.csv", hydro_energy_periods=true, price_duals=true,
                        results_detail="full", one_way_trade=false)
const TOLERANCE = 1e-3      # MW

result(file) = CSV.read(joinpath(folder, file), DataFrame)
"The table `key` of results.nc: each unit's or limit's hourly values, by name"
function psi_table(key)
    NCDataset(joinpath(folder, "results.nc")) do data
        names = String.(data["$(key)_UC_component"][:])
        values = Float64.(data["$(key)_UC"][:, :])
        return Dict(n => values[i, :] for (i, n) in enumerate(names))
    end
end

@testset "interfaces: hourly limits, which the flows respect" begin
    interfaces = result("interfaces.csv")
    @test nrow(interfaces) >= 24 * nrow(limits)
    for r in eachrow(limits)
        x = interfaces[interfaces.interface .== "IF_$(r.index)", :]
        ratio = interface_ratio["IF_$(r.index)"][1:24]
        @test x.lb_mw ≈ r.rating_lb .* ratio rtol = 1e-6
        @test x.ub_mw ≈ r.rating_ub .* ratio rtol = 1e-6
        @test all(x.lb_mw .- TOLERANCE .<= x.flow_mw .<= x.ub_mw .+ TOLERANCE)
    end
end

@testset "ties: hourly caps, which the trade respects" begin
    ties = result("ties.csv")
    for g in groupby(ties, :source), (flow, cap) in ((:import_mw, "import"), (:export_mw, "export"))
        expected = tie_cap["$(first(g.source))_$(cap)"][1:24]
        @test g[!, "$(cap)_cap_mw"] ≈ expected rtol = 1e-6
        @test all(-TOLERANCE .<= g[!, flow] .<= expected .+ TOLERANCE)
    end
    @test length(unique(ties.source)) == nrow(interconnects)
end

@testset "lines: hourly ratings, which the flows respect" begin
    branches, flows = result("branches.csv"), result("branch_flows.csv")
    for l in LINES
        r = only(eachrow(branches[branches.branch .== l, :]))
        @test r.hourly_rating
        @test all(abs.(flows[!, l]) .<= r.rating_mw .* line_ratio[l][1:24] .+ TOLERANCE)
    end
end

@testset "hydro periods: the energy of each period, in the hours the model chooses" begin
    hydro = CSV.read(joinpath(TEST_RUN, "config", "gen", "hydro_config.csv"), DataFrame)
    pmax = only(hydro.Pmax[hydro.Name .== "hydro_00"])
    available = pmax .* CSV.read(joinpath(series, "hydro_1983.csv"), DataFrame).hydro_00[1:24]
    output = psi_table("ActivePowerVariable__HydroTurbine")["hydro_00"]
    spill = 100 .* psi_table("WaterSpillageVariable__HydroReservoir")["hydro_00"]      # per unit of 100 MW
    @test all(-TOLERANCE .<= output .<= pmax + TOLERANCE)
    for p in 1:2
        hours = ((p - 1) * PERIOD + 1):(p * PERIOD)
        @test sum(output[hours]) + sum(spill[hours]) ≈ sum(available[hours]) atol = 0.1
    end
    @test maximum(abs.(output .- available)) > 100      # not the hourly series
end

@testset "prices: a tie that imports below its cap sets the price at its bus" begin
    ptdf = result("ptdf.csv")
    row = Dict(String(r.branch) => collect(Float64, r[2:end]) for r in eachrow(ptdf))
    buses = parse.(Int, names(ptdf)[2:end])
    # each limit's effect on the price at each bus is its dual times the share of a MW there that flows over it
    for g in groupby(result("interface_branches.csv"), :interface)
        row[first(g.interface)] = sum(d .* row[b] for (b, d) in zip(g.branch, g.direction))
    end
    price = repeat(only(values(psi_table("CopperPlateBalanceConstraint__System"))), 1, length(buses))
    for key in ("FlowRateConstraint__Line", "FlowRateConstraint__Transformer2W",
                "InterfaceFlowLimit__TransmissionInterface"), side in ("ub", "lb")
        for (name, dual) in psi_table("$(key)__$(side)")
            any(!iszero, dual) && (price .+= dual .* row[name]')
        end
    end
    price ./= 100      # the model's base power

    ties = result("ties.csv")
    ties.hour = hour.(ties.DateTime) .+ 1
    partial = ties[1.0 .< ties.import_mw .< ties.import_cap_mw .- 1.0, :]
    @test nrow(partial) >= 5
    for r in eachrow(partial)
        @test price[r.hour, findfirst(==(r.bus), buses)] ≈ 50.0 atol = 0.01      # import_prices of simulation.json
    end
    # a zone's price is an average over its buses
    zone_of = Dict(r.busIdx => r.zone for r in CSV.File(joinpath(GRID, "bus_config.csv")))
    NCDataset(joinpath(folder, "zonal.nc")) do data
        zonal, zones = data["lmp_usd_per_mwh"], String.(data["zone"][:])
        for (i, z) in enumerate(zones)
            at = price[:, [zone_of[b] == z for b in buses]]
            lmp = dimnames(zonal)[1] == "zone" ? zonal[i, :] : zonal[:, i]
            @test all(minimum(at; dims=2)[:] .- 0.01 .<= lmp .<= maximum(at; dims=2)[:] .+ 0.01)
        end
    end
end

end
