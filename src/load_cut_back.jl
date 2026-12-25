# Added loads that cut back when power is expensive: the loads of the `added_loads` option that set `value`, such as an
# electrolyzer. The load is part of its bus's load at its full level (src/added_loads.jl), and one InterruptiblePowerLoad
# named `cut_<name>`, modeled with ACORN's formulation LoadCutBack, takes out what the load doesn't use. For one device,
# in hour t of a step's horizon, let l_t be the load's full level and m its `min_level`:
#
#   c_t >= 0, load cut in hour t:        c_t <= (1 - m) l_t
#   at each bus:                         the loads' cuts and the load that shiftable devices take out (d_t in
#                                        src/flexible_demand.jl) together are at most the bus's load
#   with a `ramp_cost`:                  c_t - c_{t-1} = u_t - v_t, with u_t, v_t >= 0
#
# The objective has `value` * c_t, what the load loses by not using the power, and `ramp_cost` * (u_t + v_t). So
# without a `ramp_cost`, the load runs in full while power at its bus costs less than `value`, and at its minimum level
# while it costs more. The cut at the end of a step's interval carries into the next step as c_0, which is 0 in the
# first step.

struct LoadCutBack <: PSI.AbstractLoadFormulation end

# c_t, u_t and v_t; their results are in MW
struct LoadCut <: PSI.VariableType end
struct LoadCutRise <: PSI.VariableType end
struct LoadCutFall <: PSI.VariableType end
const _CutVariable = Union{LoadCut, LoadCutRise, LoadCutFall}
PSI.convert_result_to_natural_units(::Type{<:_CutVariable}) = true

struct LoadCutLimitConstraint <: PSI.ConstraintType end
struct LoadCutBusLimitConstraint <: PSI.ConstraintType end
struct LoadCutRampConstraint <: PSI.ConstraintType end

# c_0, the cut at the end of the previous step's interval (0 in the first step)
struct InitialLoadCut <: PSI.InitialConditionType end

"""
    add_cut_back_loads!(sys, loads, series, base_power)

Add an InterruptiblePowerLoad `cut_<name>` for each of `loads` (from added_load_settings) that sets `value`. `series` is
each load's full level by name (MW, over the model's hours), from add_loads!. Returns the devices' names by load.
"""
function add_cut_back_loads!(sys, loads, series, base_power)
    devices = Dict{String, String}()
    for l in loads
        level = series[l.name]
        (l.value === nothing || maximum(level) <= 0) && continue
        cap = maximum(level)
        device = PSY.InterruptiblePowerLoad(; name="cut_$(l.name)", available=true,
            bus=first(PSY.get_components(x -> PSY.get_number(x) == l.bus, PSY.ACBus, sys)),
            active_power=0.0, reactive_power=0.0, max_active_power=cap / base_power, max_reactive_power=0.0,
            base_power=base_power,
            operation_cost=PSY.LoadCost(; variable=PSY.CostCurve(PSY.LinearCurve(0.0)), fixed=0.0),
            ext=Dict{String, Any}("value" => l.value, "min_level" => l.min_level, "ramp_cost" => l.ramp_cost))
        PSY.add_component!(sys, device)
        PSY.add_time_series!(sys, device, PSY.SingleTimeSeries("max_active_power",
            TimeArray(model_hours(), level ./ cap); scaling_factor_multiplier=PSY.get_max_active_power))
        devices[l.name] = PSY.get_name(device)
    end
    return devices
end

###############################################################################
# The formulation, through PowerSimulations' interface for device formulations
###############################################################################

const _CutLoad = PSY.InterruptiblePowerLoad

PSI.get_variable_binary(::_CutVariable, ::Type{_CutLoad}, ::LoadCutBack) = false
PSI.get_variable_lower_bound(::_CutVariable, ::_CutLoad, ::LoadCutBack) = 0.0
PSI.get_variable_upper_bound(::_CutVariable, d::_CutLoad, ::LoadCutBack) = PSY.get_max_active_power(d)
# In the power balance, a cut is a negative load
PSI.get_variable_multiplier(::LoadCut, ::Type{_CutLoad}, ::LoadCutBack) = 1.0

PSI.get_default_time_series_names(::Type{_CutLoad}, ::Type{LoadCutBack}) =
    Dict{Type{<:PSI.TimeSeriesParameter}, String}(PSI.ActivePowerTimeSeriesParameter => "max_active_power")
PSI.get_default_attributes(::Type{_CutLoad}, ::Type{LoadCutBack}) = Dict{String, Any}()
PSI.get_multiplier_value(::PSI.ActivePowerTimeSeriesParameter, d::_CutLoad, ::LoadCutBack) =
    PSY.get_max_active_power(d)

PSI.get_initial_conditions_device_model(::PSI.OperationModel, model::PSI.DeviceModel{_CutLoad, LoadCutBack}) = model
PSI.initial_condition_default(::InitialLoadCut, ::_CutLoad, ::LoadCutBack) = 0.0
PSI.initial_condition_variable(::InitialLoadCut, ::_CutLoad, ::LoadCutBack) = LoadCut()

# Between steps, c_0 becomes the cut at the end of the previous step's interval, which the simulation state holds
function PSI.update_initial_conditions!(
    ics::Vector{T},
    state::PSI.SimulationState,
    ::Dates.Millisecond,
) where {
    T <: Union{
        PSI.InitialCondition{InitialLoadCut, Float64},
        PSI.InitialCondition{InitialLoadCut, JuMP.VariableRef},
        PSI.InitialCondition{InitialLoadCut, Nothing},
    },
}
    for ic in ics
        cut = PSI.get_system_state_value(state, LoadCut(), PSI.get_component_type(ic))
        PSI.set_ic_quantity!(ic, cut[PSI.get_component_name(ic)])
    end
    return
end

# The devices whose load sets a ramp_cost, which alone have u_t, v_t and c_0
_with_ramp_cost(devices) = [dev for dev in devices if PSY.get_ext(dev)["ramp_cost"] > 0]

function PSI.construct_device!(
    container::PSI.OptimizationContainer,
    sys::PSY.System,
    ::PSI.ArgumentConstructStage,
    model::PSI.DeviceModel{_CutLoad, LoadCutBack},
    network_model::PSI.NetworkModel{<:PSI.PM.AbstractActivePowerModel},
)
    devices = PSI.get_available_components(model, sys)
    PSI.add_variables!(container, LoadCut, devices, LoadCutBack())
    PSI.add_parameters!(container, PSI.ActivePowerTimeSeriesParameter, devices, model)
    ramped = _with_ramp_cost(devices)
    if !isempty(ramped)
        PSI.add_variables!(container, LoadCutRise, ramped, LoadCutBack())
        PSI.add_variables!(container, LoadCutFall, ramped, LoadCutBack())
        PSI.add_initial_condition!(container, ramped, LoadCutBack(), InitialLoadCut())
    end
    PSI.add_to_expression!(container, PSI.ActivePowerBalance, LoadCut, devices, model, network_model)
    return
end

function PSI.construct_device!(
    container::PSI.OptimizationContainer,
    sys::PSY.System,
    ::PSI.ModelConstructStage,
    model::PSI.DeviceModel{_CutLoad, LoadCutBack},
    network_model::PSI.NetworkModel{<:PSI.PM.AbstractActivePowerModel},
)
    add_cut_back_constraints!(container, sys, PSI.get_available_components(model, sys))
    return
end

"""
    add_cut_back_constraints!(container, sys, devices)

Add the constraints and costs of LoadCutBack (see the top of this file).
"""
function add_cut_back_constraints!(container, sys, devices)
    D, L, F = _CutLoad, PSY.StandardLoad, PSY.ShiftablePowerLoad
    PSI.get_resolution(container) == Dates.Millisecond(Dates.Hour(1)) ||
        error("added_loads counts value and ramp_cost by the hour, so the model's resolution must be 1 hour")
    time_steps = PSI.get_time_steps(container)
    jm = PSI.get_jump_model(container)
    names = [PSY.get_name(dev) for dev in devices]
    ext = Dict(PSY.get_name(dev) => PSY.get_ext(dev) for dev in devices)
    c = PSI.get_variable(container, LoadCut(), D)

    # c_t <= (1 - m) l_t
    level = PSI.get_parameter(container, PSI.ActivePowerTimeSeriesParameter(), D)
    level_mult = PSI.get_parameter_multiplier_array(container, PSI.ActivePowerTimeSeriesParameter(), D)
    con = PSI.add_constraints_container!(container, LoadCutLimitConstraint(), D, names, time_steps)
    for n in names
        refs = PSI.get_parameter_column_refs(level, n)
        for t in time_steps
            con[n, t] = JuMP.@constraint(jm, c[n, t] <= (1 - ext[n]["min_level"]) * level_mult[n, t] * refs[t])
        end
    end

    # What the cuts and the shiftable devices at a bus take out is at most the bus's load. The bus's load can be below
    # the added loads' level, because distributed solar is subtracted from it.
    at_bus(devs) = foldl((d, x) -> (push!(get!(d, PSY.get_number(PSY.get_bus(x)), String[]), PSY.get_name(x)); d),
                         devs; init=Dict{Int, Vector{String}}())
    cuts, shifts, d = at_bus(devices), Dict{Int, Vector{String}}(), nothing
    if PSI.has_container_key(container, FlexLoadDeferred, F)
        d = PSI.get_variable(container, FlexLoadDeferred(), F)
        shifts = at_bus([PSY.get_component(F, sys, n) for n in axes(d)[1]])
    end
    load = PSI.get_parameter(container, PSI.ActivePowerTimeSeriesParameter(), L)
    load_mult = PSI.get_parameter_multiplier_array(container, PSI.ActivePowerTimeSeriesParameter(), L)
    buses = sort(collect(keys(cuts)))
    con = PSI.add_constraints_container!(container, LoadCutBusLimitConstraint(), D, string.(buses), time_steps)
    for b in buses
        refs, shifted = PSI.get_parameter_column_refs(load, "load_$(b)"), get(shifts, b, String[])
        for t in time_steps
            taken = sum(c[n, t] for n in cuts[b]) + sum(d[n, t] for n in shifted; init=zero(JuMP.AffExpr))
            # the load's multiplier is minus its largest value, since it enters the power balance as a withdrawal
            con[string(b), t] = JuMP.@constraint(jm, taken <= -load_mult["load_$(b)", t] * refs[t])
        end
    end

    # `value` in $/MWh and `ramp_cost` in $/MW, on variables in per unit of the system base, over hourly steps
    base = PSI.get_base_power(container)
    for n in names, t in time_steps
        PSI.add_to_objective_invariant_expression!(container, ext[n]["value"] * base * c[n, t])
    end

    # c_t - c_{t-1} = u_t - v_t
    ramped = [PSY.get_name(dev) for dev in _with_ramp_cost(devices)]
    isempty(ramped) && return
    u, v = PSI.get_variable(container, LoadCutRise(), D), PSI.get_variable(container, LoadCutFall(), D)
    c0 = Dict(PSI.get_component_name(ic) => PSI.get_value(ic)
              for ic in PSI.get_initial_condition(container, InitialLoadCut(), D))
    con = PSI.add_constraints_container!(container, LoadCutRampConstraint(), D, ramped, time_steps)
    for n in ramped, t in time_steps
        previous = t == first(time_steps) ? c0[n] : c[n, t - 1]
        con[n, t] = JuMP.@constraint(jm, c[n, t] - previous == u[n, t] - v[n, t])
        PSI.add_to_objective_invariant_expression!(container, ext[n]["ramp_cost"] * base * (u[n, t] + v[n, t]))
    end
    return
end
