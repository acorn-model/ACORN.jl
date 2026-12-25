# Tests of the bus prices (src/bus_prices.jl, src/queries/nodal_prices.jl) and of the reader of PowerSimulations'
# tables (src/results_tables.jl) on a small results folder, against values computed by hand. From the repository root:
#
#     julia --project=. tests/test_nodal_prices.jl
#
# With year folders as arguments, from runs with price_duals and results_detail "full", the test also compares the
# prices with the marginal costs of the units that set them: in an hour when a fuel-burning unit runs between 1 MW and
# its capacity less 1 MW and carries no reserve, the price at its bus should be its fuel's cost per MWh, unless a ramp
# limit binds.
#
#     julia --project=. tests/test_nodal_prices.jl <year folder> [<year folder> ...]
using Test
import CSV
import Dates
import NCDatasets
import ACORN
using ACORN: nodal_prices, read_table, table_keys
using DataFrames
using Statistics: median

const TIMES = [Dates.DateTime(2019, 1, 1, h) for h in 0:1]

# A table as export_results_nc writes it: `values` has a row per component and a column per hour
function put_table(ds, key, components, values; attrib="key" => key)
    name = replace("$(key)_UC", r"[^A-Za-z0-9_]" => "_")
    NCDatasets.defVar(ds, "$(name)_component", components, ("$(name)_component",))
    NCDatasets.defVar(ds, name, Float64.(values), ("$(name)_component", "time"); attrib=[attrib])
end

# Three buses, 1 and 2 in zone A and 3, the reference bus, in B, with two parallel circuits from 2 to 3. In the second
# hour the circuits' summed flow is at its upper limit, the interface at its lower one, and tie_hurdle's constraint for
# the neighbor "X", which the line 1-2 stands for, has a shadow price. The interface has the line 1-2 with direction -1,
# a circuit from 2 to 3, and a link, which has direction 0 and no PTDF.
function write_results(dir; tie=true)
    NCDatasets.NCDataset(joinpath(dir, "results.nc"), "c") do ds
        NCDatasets.defVar(ds, "time", TIMES, ("time",))
        put_table(ds, "CopperPlateBalanceConstraint__System", ["3"], [3000 5000])
        put_table(ds, "FlowRateConstraint__Line__ub", ["1-2", "2-3double_circuit"], [0 0; 0 -1000])
        put_table(ds, "InterfaceFlowLimit__TransmissionInterface__lb", ["IF_1"], [NaN 400];
                  attrib="source_file" => "InterfaceFlowLimit__TransmissionInterface__lb_UC.csv")
        tie && put_table(ds, "TieNetFlowConstraint__Area", ["X"], [0 200])
    end
    CSV.write(joinpath(dir, "ptdf.csv"),
              DataFrame("branch" => ["1-2", "2-3", "2-3~2"], "1" => [0.5, 0.5, 0.25], "2" => [-0.25, 0.25, 0.5],
                        "3" => [0.0, 0.0, 0.0]))
    CSV.write(joinpath(dir, "interface_branches.csv"),
              DataFrame(interface=["IF_1", "IF_1", "IF_1", "IF_2"], branch=["1-2", "2-3", "LINK", "2-3"],
                        direction=[-1.0, 1.0, 0.0, 1.0]))
    CSV.write(joinpath(dir, "tie_branches.csv"), DataFrame(neighbor=["X", "Y"], branch=["1-2", "2-3"], direction=[1.0, 1.0]))
    CSV.write(joinpath(dir, "branches.csv"), DataFrame(branch=["1-2", "2-3", "2-3~2"], from_bus=[1, 2, 2],
                                                       to_bus=[2, 3, 3], from_zone="A", to_zone=["A", "B", "B"]))
    NCDatasets.NCDataset(joinpath(dir, "zonal.nc"), "c") do ds
        NCDatasets.defVar(ds, "time", TIMES, ("time",))
        NCDatasets.defVar(ds, "zone", ["A", "B"], ("zone",))
        NCDatasets.defVar(ds, "lmp_usd_per_mwh", Float32[30 (tie ? 42 : 43); 30 50], ("zone", "time"))
    end
    return dir
end

@testset "nodal_prices" begin
    p = nodal_prices(write_results(mktempdir()))
    @test names(p) == ["DateTime", "bus", "zone", "lmp"]
    @test p.DateTime == repeat(TIMES; inner=3) && p.bus == [1, 2, 3, 1, 2, 3] && p.zone == ["A", "A", "B", "A", "A", "B"]
    # Second hour, before dividing by 100 MVA: the circuits' rows add up to 0.75 at buses 1 and 2, the interface's row
    # is 0 at bus 1 and 0.5 at bus 2, and the tie's is -0.5 and 0.25
    @test p.lmp ≈ [30, 30, 30, (5000 - 750 - 100) / 100, (5000 - 750 + 200 + 50) / 100, 50]
    @test nodal_prices(write_results(mktempdir(); tie=false)).lmp ≈ [30, 30, 30, 42.5, 44.5, 50]

    dir = write_results(mktempdir())
    @test_throws "is base_power the run's?" nodal_prices(dir; base_power=50)
    rm(joinpath(dir, "zonal.nc"))
    @test nodal_prices(dir; base_power=50).lmp ≈ 2 .* p.lmp
    @test_throws "price_duals" nodal_prices(mktempdir())
end

@testset "nodal_prices.jl" begin
    dir = write_results(mktempdir())
    script = joinpath(@__DIR__, "..", "scripts", "nodal_prices.jl")
    printed = read(`$(Base.julia_cmd()) --startup-file=no --project=$(dirname(Base.active_project())) $script $dir`, String)
    @test occursin(r"A +35\.75 +37\.50", printed)
    @test CSV.read(joinpath(dir, "nodal_prices.csv"), DataFrame).lmp == [30, 30, 30, 41.5, 45, 50]
end

@testset "read_table and table_keys" begin
    dir = write_results(mktempdir())
    t = read_table(dir, "FlowRateConstraint__Line__ub")
    @test t == DataFrame(DateTime=repeat(TIMES; inner=2), name=repeat(["1-2", "2-3double_circuit"], 2),
                         value=[0.0, 0.0, 0.0, -1000.0])
    @test nrow(read_table(dir, "InterfaceFlowLimit__TransmissionInterface__lb")) == 1          # no value in hour 1
    @test read_table(dir, "ActivePowerVariable__ThermalStandard") === nothing
    # a table kept as a CSV file beside results.nc, as one with no rows is, and a folder with CSV tables only
    CSV.write(joinpath(dir, "ActivePowerVariable__HydroDispatch_UC.csv"), DataFrame(DateTime=[], name=[], value=[]))
    @test nrow(read_table(dir, "ActivePowerVariable__HydroDispatch")) == 0
    @test table_keys(dir) == ["ActivePowerVariable__HydroDispatch", "CopperPlateBalanceConstraint__System",
                              "FlowRateConstraint__Line__ub", "InterfaceFlowLimit__TransmissionInterface__lb",
                              "TieNetFlowConstraint__Area"]
    old = mktempdir()
    CSV.write(joinpath(old, "ActivePowerVariable__ThermalStandard_UC.csv"), t)
    @test read_table(old, "ActivePowerVariable__ThermalStandard") == t
    @test table_keys(old) == ["ActivePowerVariable__ThermalStandard"] && isempty(table_keys(mktempdir()))
end

for dir in ARGS
    @testset "$dir" begin
        prices = nodal_prices(dir)
        units = CSV.read(joinpath(dir, "unit_summary.csv"), DataFrame)
        units = units[coalesce.(units.fuel_mmbtu, 0.0) .> 0 .&& units.type .!= "nuclear", :]
        units.heat_rate = units.fuel_mmbtu ./ units.generation_mwh             # MMBtu per MWh
        running = innerjoin(read_table(dir, "ActivePowerVariable__ThermalStandard"),
                            rename(read_table(dir, "FuelCostParameter__ThermalStandard"), :value => :fuel_price);
                            on=[:DateTime, :name])
        running = innerjoin(running, select(units, :unit => :name, :bus, :capacity_mw, :heat_rate); on=:name)
        running = innerjoin(running, prices; on=[:DateTime, :bus])
        reserves = [read_table(dir, k) for k in table_keys(dir) if startswith(k, "ActivePowerReserveVariable__")]
        carrying = Set((r.DateTime, r.name) for t in reserves for r in eachrow(t) if r.value > 1e-3)
        setting = filter(r -> 1 < r.value < r.capacity_mw - 1 && !((r.DateTime, r.name) in carrying), running)
        gap = abs.(setting.lmp .- setting.heat_rate .* setting.fuel_price)
        println("$dir: $(nrow(setting)) unit-hours between 1 MW and capacity less 1 MW with no reserve",
                isempty(gap) ? "" : "; price less marginal cost, absolute: median $(round(median(gap); digits=3)), " *
                "largest $(round(maximum(gap); digits=3)) \$/MWh; $(round(Int, 100 * count(<(0.5), gap) / length(gap)))% within \$0.5")
        @test isempty(gap) || median(gap) < 0.5
    end
end
