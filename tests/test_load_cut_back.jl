# Tests of added loads that cut back when power is expensive (src/load_cut_back.jl), in a small model solved as
# ACORNProblem with HiGHS, whose cuts can be worked out by hand. From the repository root:
#
#     julia --project=. tests/test_load_cut_back.jl
using Test
using CSV, DataFrames, Dates, JuMP, HiGHS, TimeSeries
using InfrastructureSystems, PowerSystems, PowerSimulations, HydroPowerSimulations
import ACORN
import JSON
const PSI = PowerSimulations
include(joinpath(@__DIR__, "..", "src", "parsing_utils.jl"))       # _build_load, MODEL_HOURS
include(joinpath(@__DIR__, "..", "src", "network_options.jl"))     # add_shed_units!, add_shed_limits!
include(joinpath(@__DIR__, "..", "src", "neighbors.jl"))           # TIE_HURDLE, which ACORNProblem's build reads
include(joinpath(@__DIR__, "..", "src", "year_overlap.jl"))        # hydro_periods.jl's SeriesYears
include(joinpath(@__DIR__, "..", "src", "hydro_periods.jl"))       # ACORNProblem
include(joinpath(@__DIR__, "..", "src", "flexible_demand.jl"))
include(joinpath(@__DIR__, "..", "src", "added_loads.jl"))
include(joinpath(@__DIR__, "..", "src", "load_cut_back.jl"))

base_power = 100.0
MODEL_HOURS[] = DateTime(2019, 1, 1):Hour(1):DateTime(2019, 1, 1, 3)
const ELECTROLYZER = 50.0      # MW

# One bus with 100 MW at 20 $/MWh and `expensive` MW at 80 $/MWh, unserved load at 1,000 $/MWh, the other load `other`
# (MW in each of four hours) and an electrolyzer of 50 MW. `bus_load` is the bus's load when it isn't the sum of both.
function cut_model(other; expensive=200.0, bus_load=other .+ ELECTROLYZER, moving=nothing, horizon=4, settings...)
    loads = Any[(; name="electrolyzer", bus=1, mw=ELECTROLYZER, settings...)]
    moving === nothing || push!(loads, (; name="moving", bus=1, moving...))
    loads = ACORN.added_load_settings(loads, horizon)
    series = Dict(l.name => fill(l.mw, 4) for l in loads)
    sys = PSY.System(base_power)
    bus = PSY.ACBus(; number=1, name="A", available=true, bustype=PSY.ACBusTypes.REF, angle=0.0, magnitude=1.0,
                    voltage_limits=(min=0.9, max=1.1), base_voltage=345.0)
    PSY.add_component!(sys, bus)
    _build_load(sys, bus, "load_1", bus_load)
    add_shed_units!(sys, Dict(1 => bus_load), Dict(1 => "A"), 1000.0)
    for (name, mw, cost) in (("cheap", 100.0, 20.0), ("expensive", expensive, 80.0))
        PSY.add_component!(sys, PSY.ThermalStandard(; name=name, available=true, status=true, bus=bus,
            active_power=0.0, reactive_power=0.0, rating=mw / base_power,
            active_power_limits=(min=0.0, max=mw / base_power), reactive_power_limits=nothing, ramp_limits=nothing,
            operation_cost=PSY.ThermalGenerationCost(; variable=PSY.CostCurve(PSY.LinearCurve(cost)), fixed=0.0,
                                                     start_up=0.0, shut_down=0.0),
            base_power=base_power, time_limits=nothing, prime_mover_type=PSY.PrimeMovers.OT,
            fuel=PSY.ThermalFuels.OTHER))
    end
    add_cut_back_loads!(sys, loads, series, base_power)
    rows = add_flexible_demand!(sys, Dict(c => (fraction=0.0, max_advance_hours=0, max_delay_hours=0)
                                          for c in FLEX_COMPONENTS), Dict(), Dict(1 => bus_load), Dict(1 => "A"),
                                base_power)
    add_shifting_loads!(rows, sys, loads, series, Dict(1 => bus_load), Dict(1 => "A"), base_power)
    PSY.transform_single_time_series!(sys, Hour(horizon), Hour(horizon))
    template = PSI.ProblemTemplate(PSI.NetworkModel(PSI.CopperPlatePowerModel))
    PSI.set_device_model!(template, PSY.ThermalStandard, PSI.ThermalDispatchNoMin)
    PSI.set_device_model!(template, PSY.StandardLoad, PSI.StaticPowerLoad)
    PSI.set_device_model!(template, PSY.InterruptiblePowerLoad, LoadCutBack)
    nrow(rows) > 0 && PSI.set_device_model!(template, PSY.ShiftablePowerLoad, FlexibleLoadShift)
    return PSI.DecisionModel{ACORNProblem}(template, sys; name="UC",
        optimizer=JuMP.optimizer_with_attributes(HiGHS.Optimizer, "output_flag" => false), horizon=Hour(horizon))
end

function solved(other; kwargs...)
    model = cut_model(other; kwargs...)
    @test PSI.build!(model; output_dir=mktempdir()) == PSI.ModelBuildStatus.BUILT
    @test PSI.solve!(model) == PSI.RunStatus.SUCCESSFULLY_FINALIZED
    return PSI.get_optimization_container(model)
end
values_mw(container, V, D, name) = [JuMP.value(PSI.get_variable(container, V, D)[name, t]) * 100 for t in 1:4]
cut(container) = values_mw(container, LoadCut(), PSY.InterruptiblePowerLoad, "cut_electrolyzer")
output(container, unit) = values_mw(container, PSI.ActivePowerVariable(), PSY.ThermalStandard, unit)
cost(container) = JuMP.objective_value(PSI.get_jump_model(container))

@testset "a load cuts back while power costs more than its value" begin
    # 100 MW is cheap: in hour 2 the two loads need 130 MW, so 30 MW would cost 80 $/MWh
    c = solved([20.0, 80.0, 20.0, 50.0]; value=55)
    @test cut(c) ≈ [0, 30, 0, 0] atol = 1e-6
    @test output(c, "expensive") ≈ zeros(4) atol = 1e-6
    @test cost(c) ≈ 20 * (70 + 100 + 70 + 100) + 55 * 30 rtol = 1e-9
    # worth more than the expensive unit's power, the load never cuts back
    c = solved([20.0, 80.0, 20.0, 50.0]; value=90)
    @test cut(c) ≈ zeros(4) atol = 1e-6
    @test output(c, "expensive") ≈ [0, 30, 0, 0] atol = 1e-6
end

@testset "it keeps its minimum level" begin
    c = solved([20.0, 100.0, 20.0, 50.0]; value=55, min_level=0.1)
    @test cut(c) ≈ [0, 45, 0, 0] atol = 1e-6
    @test output(c, "expensive") ≈ [0, 5, 0, 0] atol = 1e-6
end

@testset "a cost of changing the level" begin
    # One hour's cut saves 80 - 55 = 25 $/MWh and changes the level twice
    @test cut(solved([20.0, 100.0, 20.0, 20.0]; value=55, ramp_cost=12)) ≈ [0, 50, 0, 0] atol = 1e-6
    @test cut(solved([20.0, 100.0, 20.0, 20.0]; value=55, ramp_cost=13)) ≈ zeros(4) atol = 1e-6
    # Two hours' cut saves 50 $/MW for the same two changes
    c = solved([20.0, 100.0, 100.0, 20.0]; value=55, ramp_cost=13)
    @test cut(c) ≈ [0, 50, 50, 0] atol = 1e-6
    @test cost(c) ≈ 20 * (70 + 100 + 100 + 70) + 55 * 100 + 13 * 100 rtol = 1e-9
end

@testset "cuts come before unserved load, and their sum is at most the bus's load" begin
    # 150 MW of other load and no expensive unit: the electrolyzer's 50 MW are cut, then 50 MW go unserved
    c = solved(fill(150.0, 4); expensive=0.001, value=55)
    @test cut(c) ≈ fill(50, 4) atol = 1e-6
    @test output(c, "Shed_1") ≈ fill(50, 4) atol = 0.01
    # Distributed solar leaves the bus a load of 30 MW, less than the electrolyzer's level
    c = solved(zeros(4); bus_load=fill(30.0, 4), value=1)
    @test cut(c) ≈ fill(30, 4) atol = 1e-6
    # with a load that moves at the same bus, what both take out is at most the bus's load
    c = solved(zeros(4); bus_load=fill(60.0, 4), value=1,
               moving=(mw=40.0, shift_fraction=1.0, max_delay_hours=2))
    moved = values_mw(c, FlexLoadDeferred(), PSY.ShiftablePowerLoad, "flex_added_moving")
    @test all(cut(c) .+ moved .<= 60 + 1e-6)
end

# Two steps of two hours. A cut in hour 2 saves 25 $/MWh and costs one change (20 $/MW) in the first step. In the second
# step, the load stays cut in hour 3 only because it starts from the first step's level: from its full level, one more
# hour's cut would need two changes.
@testset "in a simulation, the level carries into the next step" begin
    model = cut_model([20.0, 100.0, 100.0, 20.0]; horizon=2, value=55, ramp_cost=20)
    models = PSI.SimulationModels(decision_models=[model])
    sequence = PSI.SimulationSequence(models=models, ini_cond_chronology=PSI.InterProblemChronology())
    sim = PSI.Simulation(name="cut", steps=2, models=models, sequence=sequence, simulation_folder=mktempdir())
    @test PSI.build!(sim) == PSI.SimulationBuildStatus.BUILT
    @test PSI.execute!(sim; enable_progress_bar=false) == PSI.RunStatus.SUCCESSFULLY_FINALIZED
    results = PSI.get_decision_problem_results(PSI.SimulationResults(sim), "UC")
    c = PSI.read_realized_variable(results, "LoadCut__InterruptiblePowerLoad")
    @test ("value" in names(c) ? c.value : c[!, "cut_electrolyzer"]) ≈ [0, 50, 50, 0] atol = 1e-6
end
