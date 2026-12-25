# Tests of the cut_scheduled_exports option: its checks (src/options.jl), the cost of a cut (export_cut_cost) and the
# cuts in a small model solved as ACORNProblem with HiGHS (add_export_cuts! in src/network_options.jl). From the
# repository root:
#
#     julia --project=. tests/test_export_cuts.jl
using Test
using CSV, DataFrames, Dates, JuMP, HiGHS, TimeSeries
using InfrastructureSystems, PowerSystems, PowerSimulations, HydroPowerSimulations
import PowerNetworkMatrices as PNM
import ACORN
import JSON
const PSI = PowerSimulations
include(joinpath(@__DIR__, "..", "src", "parsing_utils.jl"))       # _build_load, MODEL_HOURS
include(joinpath(@__DIR__, "..", "src", "network_options.jl"))     # attach_source_schedules!, add_export_cuts!
include(joinpath(@__DIR__, "..", "src", "neighbors.jl"))           # TIE_HURDLE, which ACORNProblem's build reads
include(joinpath(@__DIR__, "..", "src", "year_overlap.jl"))        # hydro_periods.jl's SeriesYears
include(joinpath(@__DIR__, "..", "src", "hydro_periods.jl"))       # ACORNProblem
include(joinpath(@__DIR__, "..", "src", "flexible_demand.jl"))     # FlexLoadDeferred, which add_shed_limits! reads
include(joinpath(@__DIR__, "..", "src", "load_cut_back.jl"))       # LoadCut, which it reads too

base_power = 100.0
MODEL_HOURS[] = DateTime(2019, 1, 1):Hour(1):DateTime(2019, 1, 1, 3)
const LOAD = [100.0, 150.0, 170.0, 100.0]
const SCHEDULE = [-30.0, -30.0, -30.0, 20.0]        # MW into New York: three hours of export, one of import
const HQ = "Source_HQ_D_2"

# Bus 1 with LOAD, its Shed_ unit at 5,000 $/MWh and a 160 MW unit at 50 $/MWh, joined by a line to bus 2, where a
# Source follows SCHEDULE. The unit can serve the load and the export in the first hour only: with the export, hour 2
# is 20 MW short and hour 3 is 40 MW short, 10 MW of it from the load alone.
#
# With `loop`, the unit has 500 MW and sits at bus 3, joined to buses 1 and 2, and the line from 3 to 1 holds 100 MW.
# With reactances of 1 (3-1), 1 (1-2) and 3 (2-3), that line carries 4/5 of what bus 3 sends to bus 1 and 3/5 of what it
# sends to bus 2, so a MWh of export cut lets only 3/4 of a MWh more of the load be served.
function export_model(cut_cost; horizon=4, name="UC", loop=false)
    sys = PSY.System(base_power)
    for n in 1:(loop ? 3 : 2)
        PSY.add_component!(sys, PSY.ACBus(; number=n, name="bus$n", available=true,
            bustype=n == 1 ? PSY.ACBusTypes.REF : PSY.ACBusTypes.PV, angle=0.0, magnitude=1.0,
            voltage_limits=(min=0.9, max=1.1), base_voltage=345.0))
    end
    bus(n) = first(PSY.get_components(x -> PSY.get_number(x) == n, PSY.ACBus, sys))
    line(from, to, x, rating) = PSY.add_component!(sys, PSY.Line(; name="$from-$to", available=true,
        active_power_flow=0.0, reactive_power_flow=0.0, arc=PSY.Arc(; from=bus(from), to=bus(to)), r=0.0, x=x,
        b=(from=0.0, to=0.0), rating=rating, angle_limits=PSY.MinMax((-1.5, 1.5))))
    line(1, 2, 0.01, 10.0)
    if loop
        line(3, 1, 0.01, 1.0)
        line(2, 3, 0.03, 10.0)
    end
    g = loop ? (bus=3, mw=500.0) : (bus=1, mw=160.0)
    _build_load(sys, bus(1), "load_1", LOAD)
    add_shed_units!(sys, Dict(1 => LOAD), Dict(1 => "A"), 5000.0)
    PSY.add_component!(sys, PSY.ThermalStandard(; name="G", available=true, status=true, bus=bus(g.bus),
        active_power=0.0, reactive_power=0.0, rating=g.mw / 100, active_power_limits=(min=0.0, max=g.mw / 100),
        reactive_power_limits=nothing, ramp_limits=nothing,
        operation_cost=PSY.ThermalGenerationCost(; variable=PSY.CostCurve(PSY.LinearCurve(50.0)), fixed=0.0,
                                                 start_up=0.0, shut_down=0.0),
        base_power=100.0, time_limits=nothing, prime_mover_type=PSY.PrimeMovers.CC, fuel=PSY.ThermalFuels.NATURAL_GAS))
    curve(price) = PSY.CostCurve(; value_curve=PSY.PiecewiseIncrementalCurve(0.0, [0.0, 50.0], [price]))
    PSY.add_component!(sys, PSY.Source(; name=HQ, available=true, bus=bus(2), active_power=0.0, reactive_power=0.0,
        active_power_limits=(min=-50.0, max=50.0), reactive_power_limits=nothing, R_th=0.0, X_th=0.0001,
        base_power=100.0, operation_cost=PSY.ImportExportCost(; import_offer_curves=curve(20.0),
                                                              export_offer_curves=curve(0.01))))
    attach_source_schedules!(sys, DataFrame(HQ => SCHEDULE), "tie_schedule_2019.csv",
                             DataFrame(source=[HQ], import_mw=[50.0], export_mw=[50.0]))
    PSY.transform_single_time_series!(sys, Hour(horizon), Hour(horizon))
    template = PSI.ProblemTemplate(PSI.NetworkModel(PSI.PTDFPowerModel; PTDF_matrix=PNM.PTDF(sys)))
    PSI.set_device_model!(template, PSY.Line, PSI.StaticBranch)
    PSI.set_device_model!(template, PSY.ThermalStandard, PSI.ThermalDispatchNoMin)
    PSI.set_device_model!(template, PSY.StandardLoad, PSI.StaticPowerLoad)
    PSI.set_device_model!(template, PSI.DeviceModel(PSY.Source, PSI.ImportExportSourceModel;
                                                    attributes=Dict{String, Any}("reservation" => false)))
    EXPORT_CUT_COST[] = cut_cost
    return PSI.DecisionModel{ACORNProblem}(template, sys; name=name,
        optimizer=JuMP.optimizer_with_attributes(HiGHS.Optimizer, "output_flag" => false), horizon=Hour(horizon))
end

# Shedding, exports, imports (MW) and the objective ($) of the four hours solved at once
function solved(cut_cost; loop=false)
    model = export_model(cut_cost; loop=loop)
    @test PSI.build!(model; output_dir=mktempdir()) == PSI.ModelBuildStatus.BUILT
    @test PSI.solve!(model) == PSI.RunStatus.SUCCESSFULLY_FINALIZED
    container = PSI.get_optimization_container(model)
    mw(V, T, name) = [100 * JuMP.value(PSI.get_variable(container, V(), T)[name, t]) for t in 1:4]
    return (shed=mw(PSI.ActivePowerVariable, PSY.ThermalStandard, "Shed_1"),
            exports=mw(PSI.ActivePowerInVariable, PSY.Source, HQ),
            imports=mw(PSI.ActivePowerOutVariable, PSY.Source, HQ),
            objective=JuMP.objective_value(PSI.get_jump_model(container)), container)
end

@testset "cut_scheduled_exports option" begin
    test_run = JSON.parsefile(joinpath(@__DIR__, "..", "runs", "test_run", "simulation.json"))
    with(changes...) = merge(test_run, Dict{String, Any}(changes...))
    cut, fixed, shed = "cut_scheduled_exports" => true, "scheduled_ties" => true, "shedding" => "every_bus"
    @test ACORN.read_options(test_run)["cut_scheduled_exports"] === false
    @test ACORN.read_options(with(cut, fixed, shed))["cut_scheduled_exports"] === true
    @test_throws "needs scheduled_ties" ACORN.read_options(with(cut, shed))
    @test_throws "needs shedding \"every_bus\"" ACORN.read_options(with(cut, fixed, "shedding" => "reference_bus"))
end

@testset "a cut costs half as much as shedding" begin
    @test export_cut_cost(5000) == 2500
end

@testset "without cuts, load is shed to meet the exports" begin
    r = solved(0.0)
    @test r.shed ≈ [0, 20, 40, 0] atol = 1e-6
    @test r.exports ≈ [30, 30, 30, 0] atol = 1e-6
    @test r.imports ≈ [0, 0, 0, 20] atol = 1e-6
    @test !PSI.has_container_key(r.container, ScheduledExportCut, PSY.Source)
end

@testset "with cuts, exports fall before load is shed, and no further" begin
    r = solved(export_cut_cost(5000))
    @test r.shed ≈ [0, 0, 10, 0] atol = 1e-6
    @test r.exports ≈ [30, 10, 0, 0] atol = 1e-6      # hour 1's export is met in full
    @test r.imports ≈ [0, 0, 0, 20] atol = 1e-6
    # generation 130 + 160 + 160 + 80 MWh at 50 $, 50 MWh of cuts and 10 MWh of shedding
    @test r.objective ≈ 530 * 50 + 50 * 2500 + 10 * 5000 rtol = 1e-9
end

# In hour 2 the line holds 4/5 of the load served plus 3/5 of the export to 100 MW, so the load served is 125 MW without
# the export and 102.5 MW with it, and likewise in hour 3.
@testset "behind a line at its limit, exports are still cut before load is shed" begin
    tol = 1e-4   # MW; HiGHS meets constraints to 1e-7 of base_power, 1e-5 MW
    r = solved(export_cut_cost(5000); loop=true)
    @test r.exports ≈ [30, 0, 0, 0] atol = tol
    @test r.shed ≈ [0, 25, 45, 0] atol = tol
    # at a cost just below that of shedding, saving 3/4 of a MWh of load is not worth a MWh of cut
    r = solved(4999.5; loop=true)
    @test r.exports ≈ [30, 30, 30, 0] atol = tol
    @test r.shed ≈ [0, 47.5, 67.5, 0] atol = tol
end

# In a simulation, PowerSimulations sets the schedule's parameter again at each step and rebuilds the objective from
# the second step on, so the cuts must follow both
@testset "in a simulation, the cuts follow each step's schedule" begin
    model = export_model(export_cut_cost(5000); horizon=2)
    models = PSI.SimulationModels(decision_models=[model])
    sequence = PSI.SimulationSequence(models=models, ini_cond_chronology=PSI.InterProblemChronology())
    sim = PSI.Simulation(name="cuts", steps=2, models=models, sequence=sequence, simulation_folder=mktempdir())
    @test PSI.build!(sim) == PSI.SimulationBuildStatus.BUILT
    @test PSI.execute!(sim; enable_progress_bar=false) == PSI.RunStatus.SUCCESSFULLY_FINALIZED
    results = PSI.get_decision_problem_results(PSI.SimulationResults(sim), "UC")
    function column(variable, n)
        p = PSI.read_realized_variable(results, variable)
        return "name" in names(p) ? p[p.name .== n, :value] : p[!, n]
    end
    @test column("ActivePowerVariable__ThermalStandard", "Shed_1") ≈ [0, 0, 10, 0] atol = 1e-6
    @test column("ActivePowerInVariable__Source", HQ) ≈ [30, 10, 0, 0] atol = 1e-6
    @test column("ActivePowerOutVariable__Source", HQ) ≈ [0, 0, 0, 20] atol = 1e-6
end
