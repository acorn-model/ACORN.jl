# Tests of thermal_commitment (src/model/thermal_commitment.jl): the table of parameters, the units that have
# commitment, the cost of a step with whole units against every possible schedule, and the rules over several steps,
# solved with HiGHS. From the repository root:
#
#     julia --project=. tests/test_thermal_commitment.jl
using Test
using DataFrames
import ACORN
import CSV
import Dates
import HiGHS
import JuMP
import Logging
import NCDatasets
import PowerSimulations as PSI
import PowerSystems as PSY
import TimeSeries

const PARAMETERS = ACORN.read_commitment_parameters(ACORN.default_commitment_parameters())

@testset "read_commitment_parameters" begin
    values = PARAMETERS[.!ismissing.(PARAMETERS.unit_mw), :]
    # the fuels and types of the thermal tables that ACORN's other parts know
    @test issubset(lowercase.(PARAMETERS.unit_type), lowercase.(keys(ACORN.OUTAGE_TYPES)))
    @test all(values.quick_start .== (values.hours_on .== 1))
    header = "unit_type,fuel," * join(ACORN.COMMITMENT_COLUMNS, ",") * "\n"
    read_text(rows...) = mktempdir() do dir
        file = joinpath(dir, "parameters.csv")
        write(file, header * join(rows, "\n") * "\n")
        ACORN.read_commitment_parameters(file)
    end
    good = "Combined Cycle,Natural Gas,300,0.5,4,4,0.6,false,50,2"
    @test nrow(read_text(good, "Nuclear,Uranium,,,,,,,,")) == 2
    for bad in ("Combined Cycle,Natural Gas,0,0.5,4,4,0.6,false,50,2", "Combined Cycle,Natural Gas,300,1.5,4,4,0.6,false,50,2",
                "Combined Cycle,Natural Gas,300,0.5,0,4,0.6,false,50,2", "Combined Cycle,Natural Gas,300,0.5,4,2.5,0.6,false,50,2",
                "Combined Cycle,Natural Gas,300,0.5,4,4,0,false,50,2", "Combined Cycle,Natural Gas,300,0.5,4,4,0.6,3,50,2",
                "Combined Cycle,Natural Gas,300,0.5,4,4,0.6,false,-1,2", "Combined Cycle,Natural Gas,300,,4,4,0.6,false,50,2")
        @test_throws ErrorException read_text(bad)
    end
    @test_throws ErrorException read_text(good, "combined cycle,natural gas,300,0.5,4,4,0.6,false,50,2")
end

@testset "commitment_units" begin
    thermal = DataFrame(Name=["CC_big", "CT_small", "ST"], UnitType=["Combined Cycle", "Combustion Turbine", "Steam Turbine"],
                        FuelType=["Natural Gas", "Kerosene", "Fuel Oil 6"], Pmax=[1000.0, 19.0, 400.0], Pmin=[100.0, 5.0, 0.0])
    hydrogen = DataFrame(name=["H2", "H2_tiny"], pmax=[1300.0, 0.01], pmin=[0.0, 0.0])
    neighbor_units = DataFrame(unit=["PJM_coal", "PJM_h2", "PJM_nuclear", "PJM_wind"], region="PJM_Rest", bus=1,
                               technology=["thermal", "thermal", "thermal", "wind"], pmax_mw=[4400.0, 50.0, 9000.0, 500.0])
    neighbor_thermal = DataFrame(Name=["PJM_coal", "PJM_h2", "PJM_nuclear"], Pmin=0.0,
                                 UnitType=["Steam Turbine", "Combustion Turbine", "Nuclear"],
                                 FuelType=["Coal", "Hydrogen", "Uranium"], HeatRateLM_1=[10.0, 9.5, 10.4],
                                 COST_1=[0.0, 285.0, 11.0], fuel_price_column=["coal", missing, missing])
    u = ACORN.commitment_units(PARAMETERS; thermal, hydrogen, neighbor_units, neighbor_thermal)
    @test u.unit == ["CC_big", "ST", "H2", "PJM_coal", "PJM_h2"]
    @test u.region == ["NY", "NY", "NY", "PJM_Rest", "PJM_Rest"]
    @test u.units == [3, 1, 3, 10, 1]                       # 1000 / 330, 400 / 410, 1300 / 500, 4400 / 440, 50 / 100
    @test u.units .* u.unit_mw ≈ [1000, 400, 1300, 4400, 50]
    @test u.min_output == [0.1, 0.22, 0.2, 0.44, 0.3]       # CC_big's own Pmin, the types' values for the others
    @test all(isnan, u.fuel_price[1:4]) && u.fuel_price[5] ≈ 30
    thermal.FuelType[1] = "Peat"
    @test_throws ErrorException ACORN.commitment_units(PARAMETERS; thermal, hydrogen)
end

# One bus with load `load` (MW by hour) and thermal units that burn 10 MMBtu/MWh: `units`, a table with `unit`,
# `capacity` and `price` ($/MMBtu, by hour), and "P", without commitment, 1,000 MW at 100 $/MWh. `available` is the
# units' hourly availability, `reserve` an upward reserve in MW that the units with commitment provide. Runs `steps`
# steps of `keep` hours with a horizon of `horizon` hours, and returns the objectives, the Commitment (nothing without
# `commitment`, a table as commitment_units returns), and the units' output in the hours kept.
function run_model(load, units; commitment=nothing, mode="fractional", available=nothing, reserve=0.0, horizon, keep,
                   steps)
    # PowerSimulations simulates a System with two forecasts or more, so the series go on for another step
    longer(x) = vcat(x, selectdim(x, 1, 1:keep))
    load, available = longer(load), available === nothing ? nothing : longer(available)
    hours = collect(Dates.DateTime(2019, 1, 1) .+ Dates.Hour.(0:(length(load) - 1)))
    series(name, x; kw...) = PSY.SingleTimeSeries(name, TimeSeries.TimeArray(hours, Float64.(x)); kw...)
    sys = PSY.System(100.0)
    bus = PSY.ACBus(; number=1, name="bus1", available=true, bustype=PSY.ACBusTypes.REF, angle=0.0, magnitude=1.0,
                    voltage_limits=(min=0.9, max=1.1), base_voltage=345.0)
    PSY.add_component!(sys, bus)
    function add_unit!(name, capacity, price)
        d = PSY.ThermalStandard(; name, available=true, status=true, bus, active_power=0.0, reactive_power=0.0, rating=1.0,
            active_power_limits=(min=0.0, max=1.0), reactive_power_limits=nothing, ramp_limits=nothing,
            operation_cost=PSY.ThermalGenerationCost(; variable=PSY.FuelCurve(; value_curve=PSY.LinearCurve(10.0),
                fuel_cost=0.0, power_units=PSY.UnitSystem.NATURAL_UNITS), fixed=0.0, start_up=0.0, shut_down=0.0),
            base_power=capacity, time_limits=nothing, must_run=false, prime_mover_type=PSY.PrimeMovers.CC,
            fuel=PSY.ThermalFuels.NATURAL_GAS)
        PSY.add_component!(sys, d)
        PSY.set_fuel_cost!(sys, d, series("fuel_cost", price))
        return d
    end
    devices = [add_unit!(u.unit, u.capacity, longer(u.price)) for u in eachrow(units)]
    add_unit!("P", 1000.0, fill(10.0, length(load)))
    demand = PSY.PowerLoad(; name="L", available=true, bus, active_power=1.0, reactive_power=0.0, base_power=100.0,
                           max_active_power=1.0, max_reactive_power=0.0)
    PSY.add_component!(sys, demand)
    PSY.add_time_series!(sys, demand, series("max_active_power", load ./ 100;
                                             scaling_factor_multiplier=PSY.get_max_active_power))
    template = PSI.ProblemTemplate(PSI.NetworkModel(PSI.CopperPlatePowerModel))
    names = PSI.get_default_time_series_names(PSY.ThermalStandard, ACORN.ThermalFullLoadDispatch)
    if available !== nothing
        table = DataFrame(unit=units.unit, type="CC", column="A", fleet="NY", capacity_mw=units.capacity,
                          unit_mw=units.capacity)
        ACORN.attach_derating!(sys, table, available, hours)
        names = merge(names, Dict{Any, String}(PSI.ActivePowerTimeSeriesParameter => ACORN.DERATING_SERIES))
    end
    PSI.set_device_model!(template, PSI.DeviceModel(PSY.ThermalStandard, ACORN.ThermalFullLoadDispatch;
                                                    time_series_names=names))
    PSI.set_device_model!(template, PSY.PowerLoad, PSI.StaticPowerLoad)
    if reserve > 0
        service = PSY.VariableReserve{PSY.ReserveUp}(; name="Up", available=true, time_frame=60.0,
            requirement=reserve / 100, sustained_time=3600.0, max_output_fraction=1.0, max_participation_factor=1.0,
            deployed_fraction=0.0)
        PSY.add_service!(sys, service, devices)
        PSY.add_time_series!(sys, service, series("requirement", ones(length(load));
                                                  scaling_factor_multiplier=PSY.get_requirement))
        PSI.set_service_model!(template, PSI.ServiceModel(PSY.VariableReserve{PSY.ReserveUp}, PSI.RangeReserve, "Up"))
    end
    PSY.transform_single_time_series!(sys, Dates.Hour(horizon), Dates.Hour(keep))
    solver = JuMP.optimizer_with_attributes(HiGHS.Optimizer, "output_flag" => false, "mip_rel_gap" => 1e-7)
    models = PSI.SimulationModels(; decision_models=[PSI.DecisionModel(template, sys; name="UC", optimizer=solver,
                                                                       initialize_model=false)])
    sim = PSI.Simulation(; name="sim", steps, models, simulation_folder=mktempdir(),
        sequence=PSI.SimulationSequence(; models, ini_cond_chronology=PSI.InterProblemChronology()))
    @test PSI.build!(sim; console_level=Logging.Error) == PSI.SimulationBuildStatus.BUILT
    container = PSI.get_optimization_container(PSI.get_simulation_model(sim, :UC))
    m = PSI.get_jump_model(container)
    plain!(m; kwargs...) = (HiGHS.Highs_clearSolver(JuMP.unsafe_backend(m));
                            JuMP.optimize!(m; ignore_optimize_hook=true, kwargs...))
    c = commitment === nothing ? nothing : ACORN.add_commitment!(container, commitment, mode; keep)
    power = PSI.get_variable(container, PSI.ActivePowerVariable(), PSY.ThermalStandard)
    objective, output = Float64[], Matrix{Float64}[]
    JuMP.set_optimize_hook(m, (m; kwargs...) -> begin
        c === nothing ? plain!(m; kwargs...) : ACORN.solve_with_commitment!(m -> plain!(m; kwargs...), m, c)
        push!(objective, JuMP.objective_value(m))
        push!(output, [100 * JuMP.value(power[u, t]) for u in units.unit, t in 1:keep])
    end)
    @test PSI.execute!(sim; enable_progress_bar=false) == PSI.RunStatus.SUCCESSFULLY_FINALIZED
    return objective, c, reduce(hcat, output)
end

committed(; kw...) = DataFrame(; region="NY", unit_type="Combined Cycle", fuel="Natural Gas", fuel_price=NaN, kw...)

# The least cost of a step over every on/off schedule of the units (one per row of `units` and `commitment`, without
# ramp limits), found by dispatching each schedule in merit order: a schedule costs each start at the hour's fuel price
# and each MWh at 10 times it, and "P" serves what is left at 100 $/MWh.
function cheapest_schedule(load, units, commitment, available)
    G, T = nrow(units), length(load)
    best = Inf
    for bits in 0:(2^(G * T) - 1)
        on = [isodd(bits >> ((i - 1) * T + t - 1)) for i in 1:G, t in 1:T]
        cost = 0.0
        for i in 1:G
            c = commitment[i, :]
            for t in 2:T                                    # what is on in the first hour was free before it
                on[i, t] == on[i, t - 1] && continue
                until = min(T, t + (on[i, t] ? c.hours_on : c.hours_off) - 1)
                all(==(on[i, t]), on[i, t:until]) || (cost = Inf)
                on[i, t] && (cost += c.unit_mw * (c.start_cost_per_mw + c.start_fuel_mmbtu_per_mw * units.price[i][t]))
            end
        end
        cost < best || continue
        for t in 1:T
            high = [on[i, t] * units.capacity[i] * available[t, i] for i in 1:G]
            low = high .* commitment.min_output
            left = load[t] - sum(low)
            left < 0 && (cost = Inf; break)
            cost += sum(low[i] * 10 * units.price[i][t] for i in 1:G)
            for i in sortperm([units.price[i][t] for i in 1:G])
                extra = min(left, high[i] - low[i])
                cost += extra * 10 * units.price[i][t]
                left -= extra
            end
            cost += 100 * left
        end
        best = min(best, cost)
    end
    return best
end

@testset "whole units: the cheapest of all schedules" begin
    load = [150.0, 60, 40, 45, 90, 160, 170, 80]
    units = DataFrame(unit=["A", "B"], capacity=[100.0, 80.0],
                      price=[[2.0, 2, 2, 2, 3, 3, 3, 3], [5.0, 5, 5, 5, 5, 5, 6, 6]])
    available = [1.0 0.9; 1 0.9; 0.95 0.9; 0.95 0.8; 0.9 0.8; 0.9 0.85; 0.8 0.9; 0.8 1]
    for (start_cost, hours) in ((5.0, 3), (40.0, 2), (0.0, 4))
        table = committed(; unit=units.unit, units=1, unit_mw=units.capacity, min_output=[0.6, 0.5], hours_on=[hours, 2],
                          hours_off=[hours, 3], ramp=1.0, quick_start=false, start_cost_per_mw=[start_cost, 10.0],
                          start_fuel_mmbtu_per_mw=[2.0, 1.0])
        objective, c, _ = run_model(load, units; commitment=table, mode="ny_whole", available, horizon=8, keep=8, steps=1)
        @test only(objective) ≈ cheapest_schedule(load, units, table, available) rtol = 1e-6
        @test c.on_mw[1] ./ units.capacity ≈ round.(c.on_mw[1] ./ units.capacity) atol = 1e-6
        # fractions can only be cheaper, and a dispatch without commitment cheaper still
        fractional, _, _ = run_model(load, units; commitment=table, available, horizon=8, keep=8, steps=1)
        dispatch, _, _ = run_model(load, units; available, horizon=8, keep=8, steps=1)
        @test dispatch[1] - 1e-6 <= fractional[1] <= objective[1] + 1e-6
        @test dispatch[1] < objective[1] - 1
    end
end

# Whether the hours kept follow every rule, across the steps too
function check_rules(c, output, available, reserve)
    u = c.units
    n = reduce(hcat, c.on_mw) ./ u.unit_mw
    y = reduce(hcat, c.started_mw) ./ u.unit_mw
    z = hcat(zeros(nrow(u)), y[:, 2:end] .- diff(n; dims=2))
    ok = trues(6)
    for i in 1:nrow(u), t in axes(n, 2)
        s, tol = u.unit_mw[i], 1e-4
        a, a1 = available[t, i], available[max(t - 1, 1), i]
        low, high = u.min_output[i] * s, max(u.min_output[i], u.ramp[i]) * s
        ok[1] &= u.min_output[i] * a * s * n[i, t] - tol <= output[i, t] <= a * s * n[i, t] + tol
        ok[2] &= -tol <= n[i, t] <= u.units[i] + tol && z[i, t] >= -tol
        ok[3] &= sum(y[i, max(1, t - u.hours_on[i] + 1):t]) <= n[i, t] + tol
        ok[4] &= sum(z[i, max(1, t - u.hours_off[i] + 1):t]) <= u.units[i] - n[i, t] + tol
        t == 1 && continue
        stay_up, stay_down = n[i, t] - y[i, t], n[i, t] - y[i, t]
        ok[5] &= output[i, t] - output[i, t - 1] <=
                 u.ramp[i] * s * stay_up - low * a1 * z[i, t] + high * y[i, t] + tol || u.ramp[i] == 1
        ok[5] &= output[i, t - 1] - output[i, t] <=
                 u.ramp[i] * s * stay_down - low * a * y[i, t] + high * z[i, t] + tol || u.ramp[i] == 1
    end
    # the reserve comes from capacity that is on, or from quick-start units
    spare = [sum(u.quick_start[i] ? available[t, i] * u.units[i] * u.unit_mw[i] - output[i, t] :
                 available[t, i] * u.unit_mw[i] * n[i, t] - output[i, t] for i in 1:nrow(u)) for t in axes(n, 2)]
    ok[6] = all(spare .>= reserve - 1e-4)
    return ok
end

@testset "rules over several steps" begin
    T = 24 * 5
    load = [420 + 180 * sinpi((t - 8) / 12) + 40 * sin(t / 7) for t in 1:T]
    units = DataFrame(unit=["base", "mid", "quick"], capacity=[300.0, 250.0, 120.0],
                      price=[2 .+ 0.3 .* sin.((1:T) ./ 9), fill(4.0, T), fill(7.0, T)])
    available = hcat(0.95 .+ 0.05 .* cos.((1:T) ./ 11), 0.9 .+ 0.1 .* cos.((1:T) ./ 5), fill(0.97, T))
    table = committed(; unit=units.unit, units=[2, 5, 3], unit_mw=units.capacity ./ [2, 5, 3],
                      min_output=[0.6, 0.5, 0.5], hours_on=[24, 6, 1], hours_off=[24, 5, 1], ramp=[0.3, 0.6, 1.0],
                      quick_start=[false, false, true], start_cost_per_mw=[60.0, 50, 20],
                      start_fuel_mmbtu_per_mw=[10.0, 2, 3])
    for mode in ("fractional", "ny_whole")
        objective, c, output = run_model(load, units; commitment=table, mode, available, reserve=30.0, horizon=48,
                                         keep=24, steps=4)
        @test nrow(c.steps) == 4 && c.steps.objective ≈ objective
        @test all(check_rules(c, output, available, 30.0))
        @test any(>(1e-3), reduce(hcat, c.started_mw))      # units do start
        n = reduce(hcat, c.on_mw) ./ table.unit_mw
        mode == "ny_whole" && @test n ≈ round.(n) atol = 1e-6
        # the output files, without the first step and with the last one cut short
        dir = mktempdir()
        times = Dates.DateTime(2019, 1, 2) .+ Dates.Hour.(0:69)
        ACORN.write_commitment(dir, c, times; skip=1, attrib=["year" => 2019])
        @test CSV.read(joinpath(dir, "commitment_steps.csv"), DataFrame).step == 1:3
        NCDatasets.NCDataset(joinpath(dir, "commitment.nc")) do ds
            @test ds["time"][:] == times && ds["unit"][:] == table.unit
            @test ds["on_mw"][:, :] ≈ (n .* table.unit_mw)[:, 25:94]
            @test ds["whole"][:] == fill(mode == "ny_whole" ? 1 : 0, 3)
        end
    end
end

@testset "ny_whole: the neighbors' units stay fractional" begin
    load = [150.0, 60, 40, 45, 90, 160, 170, 80]
    units = DataFrame(unit=["A", "B"], capacity=[100.0, 80.0], price=[fill(2.0, 8), fill(5.0, 8)])
    table = committed(; unit=units.unit, units=1, unit_mw=units.capacity, min_output=0.6, hours_on=3, hours_off=3, ramp=1.0,
                      quick_start=false, start_cost_per_mw=40.0, start_fuel_mmbtu_per_mw=0.0)
    table.region = ["NY", "ISONE"]
    _, c, _ = run_model(load, units; commitment=table, mode="ny_whole", horizon=8, keep=8, steps=1)
    n = c.on_mw[1] ./ units.capacity
    @test c.whole == [1]
    @test n[1, :] ≈ round.(n[1, :]) atol = 1e-6
    @test any(abs.(n[2, :] .- round.(n[2, :])) .> 1e-3)
end
