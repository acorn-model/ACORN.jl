# Tests of the limit on each Shed_ unit (add_shed_limits! in src/network_options.jl): a unit sheds at most its bus's
# load in the hour, after flexible demand, in a small model solved as ACORNProblem with HiGHS. From the repository root:
#
#     julia --project=. tests/test_shed_limits.jl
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
include(joinpath(@__DIR__, "..", "src", "flexible_demand.jl"))     # add_flexible_demand!, FlexibleLoadShift
include(joinpath(@__DIR__, "..", "src", "load_cut_back.jl"))       # LoadCut, which add_shed_limits! reads

base_power = 100.0
MODEL_HOURS[] = DateTime(2019, 1, 1):Hour(1):DateTime(2019, 1, 1, 3)
const LOAD_A = [20.0, 100.0, 60.0, 40.0]
const LOAD_B = fill(50.0, 4)

# Buses A and B, joined by a line on a copper plate, each with its load and its Shed_ unit and no generator: A's sheds
# at 1,000 $/MWh up to its peak of 100 MW, B's at 2,000 $/MWh. With `flex`, half of A's load can be served an hour
# earlier or later.
function shed_model(problem; flex=false, horizon=4, name="UC")
    sys = PSY.System(base_power)
    for (n, name) in ((1, "A"), (2, "B"))
        PSY.add_component!(sys, PSY.ACBus(; number=n, name=name, available=true,
            bustype=n == 1 ? PSY.ACBusTypes.REF : PSY.ACBusTypes.PV, angle=0.0, magnitude=1.0,
            voltage_limits=(min=0.9, max=1.1), base_voltage=345.0))
    end
    bus(n) = first(PSY.get_components(x -> PSY.get_number(x) == n, PSY.ACBus, sys))
    # the line joins the buses into one copper plate; without it each bus balances on its own
    PSY.add_component!(sys, PSY.Line(; name="A-B", available=true, active_power_flow=0.0, reactive_power_flow=0.0,
        arc=PSY.Arc(; from=bus(1), to=bus(2)), r=0.0, x=0.01, b=(from=0.0, to=0.0), rating=10.0,
        angle_limits=PSY.MinMax((-1.5, 1.5))))
    _build_load(sys, bus(1), "load_1", LOAD_A)
    _build_load(sys, bus(2), "load_2", LOAD_B)
    add_shed_units!(sys, Dict(1 => LOAD_A), Dict(1 => "A"), 1000.0)
    add_shed_units!(sys, Dict(2 => LOAD_B), Dict(2 => "B"), 2000.0)
    if flex
        settings = Dict("ev" => (fraction=0.5, max_advance_hours=1, max_delay_hours=1),
                        "res" => (fraction=0.0, max_advance_hours=1, max_delay_hours=1))
        add_flexible_demand!(sys, settings, Dict(("ev", 1) => LOAD_A), Dict(1 => LOAD_A, 2 => LOAD_B),
                             Dict(1 => "A", 2 => "B"), base_power)
    end
    PSY.transform_single_time_series!(sys, Hour(horizon), Hour(horizon))
    template = PSI.ProblemTemplate(PSI.NetworkModel(PSI.CopperPlatePowerModel))
    PSI.set_device_model!(template, PSY.ThermalStandard, PSI.ThermalDispatchNoMin)
    PSI.set_device_model!(template, PSY.StandardLoad, PSI.StaticPowerLoad)
    flex && PSI.set_device_model!(template, PSY.ShiftablePowerLoad, FlexibleLoadShift)
    return PSI.DecisionModel{problem}(template, sys; name=name,
        optimizer=JuMP.optimizer_with_attributes(HiGHS.Optimizer, "output_flag" => false), horizon=Hour(horizon))
end

function built_model(problem; kwargs...)
    model = shed_model(problem; kwargs...)
    @test PSI.build!(model; output_dir=mktempdir()) == PSI.ModelBuildStatus.BUILT
    return model
end

shed(container) = JuMP.value.(PSI.get_variable(container, PSI.ActivePowerVariable(), PSY.ThermalStandard)) .* 100

@testset "without the limit, A's cheaper unit sheds B's load too" begin
    model = built_model(PSI.GenericOpProblem)
    @test PSI.solve!(model) == PSI.RunStatus.SUCCESSFULLY_FINALIZED
    p = shed(PSI.get_optimization_container(model))
    @test p["Shed_1", 1] ≈ 70 atol = 1e-6                  # 50 MW above A's load of 20 MW
    @test JuMP.objective_value(PSI.get_jump_model(PSI.get_optimization_container(model))) ≈ 480_000 rtol = 1e-9
end

@testset "with the limit, each unit sheds its own bus's load" begin
    model = built_model(ACORNProblem)
    container = PSI.get_optimization_container(model)
    @test PSI.has_container_key(container, ShedLoadLimitConstraint, PSY.ThermalStandard)
    @test PSI.solve!(model) == PSI.RunStatus.SUCCESSFULLY_FINALIZED
    p = shed(container)
    for t in 1:4
        @test p["Shed_1", t] ≈ LOAD_A[t] atol = 1e-6
        @test p["Shed_2", t] ≈ LOAD_B[t] atol = 1e-6
    end
    @test JuMP.objective_value(PSI.get_jump_model(container)) ≈ 620_000 rtol = 1e-9
end

@testset "with flexible demand, the limit counts the load moved" begin
    model = built_model(ACORNProblem; flex=true)
    container = PSI.get_optimization_container(model)
    con = PSI.get_constraint(container, ShedLoadLimitConstraint(), PSY.ThermalStandard)
    p = PSI.get_variable(container, PSI.ActivePowerVariable(), PSY.ThermalStandard)
    d = PSI.get_variable(container, FlexLoadDeferred(), PSY.ShiftablePowerLoad)
    r = PSI.get_variable(container, FlexLoadAdded(), PSY.ShiftablePowerLoad)
    @test axes(d, 1) == ["flex_ev_1"]
    for t in 1:4
        c = con["Shed_1", t]
        @test JuMP.normalized_coefficient(c, p["Shed_1", t]) == 1.0
        @test JuMP.normalized_coefficient(c, d["flex_ev_1", t]) == 1.0
        @test JuMP.normalized_coefficient(c, r["flex_ev_1", t]) == -1.0
        @test JuMP.normalized_rhs(c) ≈ LOAD_A[t] / 100 atol = 1e-12
        # B has no flexible demand
        @test JuMP.normalized_rhs(con["Shed_2", t]) ≈ LOAD_B[t] / 100 atol = 1e-12
        @test JuMP.normalized_coefficient(con["Shed_2", t], d["flex_ev_1", t]) == 0.0
    end
end

# In a simulation the load's parameter is a fixed variable that PowerSimulations sets again at each step. With two steps
# of two hours, a limit left at the first step's loads (20 and 100 MW) would make the second step (60 and 40 MW)
# infeasible.
@testset "in a simulation, the limit follows each step's load" begin
    model = shed_model(ACORNProblem; horizon=2)
    models = PSI.SimulationModels(decision_models=[model])
    sequence = PSI.SimulationSequence(models=models, ini_cond_chronology=PSI.InterProblemChronology())
    sim = PSI.Simulation(name="shed", steps=2, models=models, sequence=sequence, simulation_folder=mktempdir())
    @test PSI.build!(sim) == PSI.SimulationBuildStatus.BUILT
    @test PSI.execute!(sim; enable_progress_bar=false) == PSI.RunStatus.SUCCESSFULLY_FINALIZED
    results = PSI.get_decision_problem_results(PSI.SimulationResults(sim), "UC")
    p = PSI.read_realized_variable(results, "ActivePowerVariable__ThermalStandard")
    column(n) = "name" in names(p) ? p[p.name .== n, :value] : p[!, n]
    @test column("Shed_1") ≈ LOAD_A atol = 1e-6
    @test column("Shed_2") ≈ LOAD_B atol = 1e-6
end
