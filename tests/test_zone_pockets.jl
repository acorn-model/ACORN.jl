# Tests of the zones that limits cut off (src/queries/zone_pockets.jl) on a small results folder, against values worked
# out by hand. From the repository root:
#
#     julia --project=. tests/test_zone_pockets.jl
using Test
import CSV
import Dates
import NCDatasets
import ACORN
using ACORN: zone_pocket_summary, zone_pockets
using DataFrames

const TIMES = [Dates.DateTime(2019, 1, 1, h) for h in 0:4]
const ZONES = ["B", "A", "C", "PJM"]             # zonal.nc's order need not be alphabetical

# New York's zones in a line, A (bus 1) - B (2) - C (3), with two circuits from B to C, and PJM (4) joined to A and C.
# IF_1 is the line A-B, with the limits -500 and 800 MW; the two circuits have ratings of 300 and 320 MW.
#   hour 1: nothing binds      2: IF_1 at its upper limit, 0.5 MW inside it      3: the circuits' summed flow at 300 MW
#   hour 4: both, with A-B at its lower limit and shedding in C      5: PJM sheds, and IF_2, its border's limit, binds
const AB = [100.0, 799.5, 0.0, -500.0, 100.0]
const BC = [50.0, 0.0, 300.0, -300.0, 298.0]

function write_results(dir; price_duals=true)
    NCDatasets.NCDataset(joinpath(dir, "zonal.nc"), "c") do ds
        NCDatasets.defVar(ds, "time", TIMES, ("time",))
        NCDatasets.defVar(ds, "zone", ZONES, ("zone",))
        NCDatasets.defVar(ds, "zone_in_new_york", Int8[1, 1, 1, 0], ("zone",))
        NCDatasets.defVar(ds, "zone_pair_from", ["A", "B", "A"], ("zone_pair",))
        NCDatasets.defVar(ds, "zone_pair_to", ["B", "C", "PJM"], ("zone_pair",))
        NCDatasets.defVar(ds, "flow_mw", Float32.(permutedims(hcat(AB, BC, fill(1000.0, 5)))), ("zone_pair", "time"))
        NCDatasets.defVar(ds, "unserved_mw", Float32[0 0 0 0 0; 0 0 0 0 0; 0 0 0 20 0; 0 0 0 0 30], ("zone", "time"))
    end
    CSV.write(joinpath(dir, "branches.csv"),
              DataFrame(branch=["1-2", "2-3", "2-3~2", "1-4", "3-4"], from_zone=["A", "B", "B", "A", "C"],
                        to_zone=["B", "C", "C", "PJM", "PJM"], rating_mw=[missing, 300.0, 320.0, missing, missing]))
    CSV.write(joinpath(dir, "branch_flows.csv"),
              DataFrame("DateTime" => TIMES, "1-2" => AB, "2-3double_circuit" => BC, "1-4" => 1000.0, "3-4" => 0.0))
    CSV.write(joinpath(dir, "interfaces.csv"),
              DataFrame(DateTime=repeat(TIMES, 2), interface=repeat(["IF_1", "IF_2"]; inner=5),
                        flow_mw=vcat(AB, fill(1000.0, 5)), lb_mw=vcat(fill(-500.0, 5), fill(-9999.0, 5)),
                        ub_mw=vcat(fill(800.0, 5), [9999.0, 9999.0, 9999.0, 9999.0, 1000.0])))
    price_duals && CSV.write(joinpath(dir, "interface_branches.csv"),
                             DataFrame(interface=["IF_1", "IF_2"], branch=["1-2", "1-4"], direction=[1.0, -1.0]))
    return dir
end

@testset "zone_pockets" begin
    dir = write_results(mktempdir())
    p = zone_pockets(dir)
    @test names(p) == ["time", "zones", "net_import_mw", "ny_sheds"]
    @test p.time == TIMES[[2, 2, 3, 3, 4, 4, 4]]            # not hour 5, when only PJM is cut off
    @test p.zones == ["A", "BC", "AB", "C", "A", "B", "C"]
    @test p.net_import_mw ≈ [-799.5, 799.5, -300, 300, 500, -200, -300]
    @test p.ny_sheds == (p.time .== TIMES[4])               # not PJM's shedding
    @test zone_pockets(dir; tol=0.1).time == TIMES[[3, 3, 4, 4, 4]]
    @test zone_pockets(dir; tol=2).zones[end-1:end] == ["AB", "C"]        # 298 MW is within 2 MW of the rating
    @test_throws "tol must not be negative" zone_pockets(dir; tol=-1)

    s = zone_pocket_summary(p)
    @test s.hours == sort(s.hours; rev=true) && sum(s.hours) == nrow(p)
    row(zones, direction) = only(filter(r -> r.zones == zones && r.direction == direction, s))
    @test (row("A", "exporting").hours, row("A", "importing").hours) == (1, 1)
    @test (row("A", "importing").shedding_hours, row("C", "importing").shedding_hours) == (1, 0)
    @test row("C", "exporting").mean_net_import_mw ≈ -300
    @test isempty(zone_pocket_summary(p[1:0, :]))

    # Without price_duals, the interfaces' lines come from the run's folder
    plain, run = write_results(mktempdir(); price_duals=false), mktempdir()
    grid = mkpath(joinpath(run, "config", "grid"))
    CSV.write(joinpath(grid, "interfaceflow_mapping.csv"), DataFrame(index=[1], mapping=["2-1"], sign=[-1]))
    @test zone_pockets(plain; run_dir=run) == p
    @test_throws "run_dir" zone_pockets(plain)

    script = joinpath(@__DIR__, "..", "scripts", "zone_pockets.jl")
    out = joinpath(run, "out.csv")
    printed = read(`$(Base.julia_cmd()) --startup-file=no --project=$(dirname(Base.active_project())) $script
                    --run $run --out $out a=$plain`, String)
    @test occursin("a: New York's zones split in 3 hours", printed) && occursin("1  A | B | C", printed)
    @test CSV.read(out, DataFrame; types=Dict(:zones => String))[:, 2:end] == p
end
