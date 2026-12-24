# thermal_commitment: which thermal units are on in each hour, with full_load_dispatch. The units of one row of the
# thermal tables form a group of identical units, and the model chooses how many of them are on, start and stop in each
# hour: units that are on run between their minimum and maximum output, stay on and off for a minimum number of hours,
# ramp within limits and pay for each start. The constraints follow C4.jl's (NatLabRockies/C4.jl,
# src/DispatchModel/dispatch.jl), a clustered unit commitment; what is on carries over from one step to the next.
#
# PowerSimulations builds and solves the problem as it does without commitment. add_commitment! adds the commitment's
# variables and constraints to the built problem, and the problem's optimize hook, solve_with_commitment!, sets them up
# for each step, solves it and keeps the results, which PowerSimulations doesn't know about (write_commitment).

const COMMITMENT_MODES = ("none", "fractional", "ny_whole")

"""The smallest capacity (MW) of a row of the thermal tables that has commitment; smaller units run without it."""
const MIN_COMMITTED_MW = 20.0

"""The path of the table of commitment parameters that `commitment_parameters` null stands for."""
default_commitment_parameters() = joinpath(@__DIR__, "..", "data", "commitment_parameters.csv")

const COMMITMENT_COLUMNS = ("unit_mw", "min_output", "hours_on", "hours_off", "ramp", "quick_start",
                            "start_cost_per_mw", "start_fuel_mmbtu_per_mw")

"""
    read_commitment_parameters(file)

The commitment parameters of each unit type and fuel (docs/options.md, `commitment_parameters`), from a CSV file with
the columns `unit_type`, `fuel` and `COMMITMENT_COLUMNS`. A row without values is for units that run without commitment.
Stops if a row has only some of the values, a value is out of range or two rows have the same unit type and fuel.
"""
function read_commitment_parameters(file)
    df = CSV.read(file, DataFrame; types=Dict(:unit_type => String, :fuel => String))
    absent = setdiff(["unit_type", "fuel", COMMITMENT_COLUMNS...], names(df))
    isempty(absent) || error("$(file) has no column $(join(absent, ", "))")
    allunique(_commitment_key(r.unit_type, r.fuel) for r in eachrow(df)) ||
        error("$(file): two rows have the same unit_type and fuel")
    for r in eachrow(df)
        given = [!ismissing(r[c]) for c in COMMITMENT_COLUMNS]
        any(given) || continue
        label = "$(file): $(r.unit_type), $(r.fuel)"
        all(given) || error("$(label): give all of $(join(COMMITMENT_COLUMNS, ", ")), or none for units without " *
                            "commitment")
        r.unit_mw > 0 || error("$(label): unit_mw must be above 0")
        0 <= r.min_output <= 1 || error("$(label): min_output must be a share of capacity from 0 to 1")
        all(h -> h >= 1 && isinteger(h), (r.hours_on, r.hours_off)) ||
            error("$(label): hours_on and hours_off must be whole hours, at least 1")
        0 < r.ramp <= 1 || error("$(label): ramp must be a share of capacity an hour, above 0 and at most 1")
        r.quick_start isa Bool || error("$(label): quick_start must be true or false")
        r.start_cost_per_mw >= 0 && r.start_fuel_mmbtu_per_mw >= 0 ||
            error("$(label): start_cost_per_mw and start_fuel_mmbtu_per_mw must not be negative")
    end
    return df
end

_commitment_key(unit_type, fuel) = (lowercase(strip(string(unit_type))), lowercase(strip(string(fuel))))

"""
    commitment_units(parameters; thermal, hydrogen, neighbor_units=nothing, neighbor_thermal=nothing)

One row per unit of the thermal tables that has commitment, with its `unit`, `region` ("NY", or the neighbor's),
`units`, the number of identical units it stands for (its capacity over the type's `unit_mw`, rounded, at least 1),
`unit_mw`, their size, the parameters of its type and fuel in `parameters` (`read_commitment_parameters`) and
`fuel_price`, its constant price in \\\$/MMBtu, or NaN for a unit whose price is a series. A unit's own Pmin, where it is
above 0, replaces its type's `min_output`. Units under `MIN_COMMITTED_MW` and those whose type and fuel have no values in
`parameters` have no commitment. Stops if a unit's type and fuel have no row in `parameters`. The tables are New York's
`thermal_config.csv` and `hydrogen_config.csv`, `build_neighbors!`'s table of units and config/neighbors' `thermal_config.csv`.
"""
function commitment_units(parameters::DataFrame; thermal, hydrogen, neighbor_units=nothing, neighbor_thermal=nothing)
    out = DataFrame(unit=String[], region=String[], unit_type=String[], fuel=String[], units=Int[], unit_mw=Float64[],
                    min_output=Float64[], hours_on=Int[], hours_off=Int[], ramp=Float64[], quick_start=Bool[],
                    start_cost_per_mw=Float64[], start_fuel_mmbtu_per_mw=Float64[], fuel_price=Float64[])
    rows = Dict(_commitment_key(r.unit_type, r.fuel) => r for r in eachrow(parameters))
    unknown = String[]
    function add!(unit, region, unit_type, fuel, capacity, pmin, fuel_price)
        capacity >= MIN_COMMITTED_MW || return
        r = get(rows, _commitment_key(unit_type, fuel), nothing)
        r === nothing && return push!(unknown, "$(unit) ($(unit_type), $(fuel))")
        ismissing(r.unit_mw) && return
        n = max(1, round(Int, capacity / r.unit_mw))
        floor = !ismissing(pmin) && pmin > 0 ? min(1.0, pmin / capacity) : Float64(r.min_output)
        push!(out, (string(unit), string(region), r.unit_type, r.fuel, n, capacity / n, floor, r.hours_on, r.hours_off,
                    r.ramp, r.quick_start, r.start_cost_per_mw, r.start_fuel_mmbtu_per_mw, fuel_price))
    end
    for r in eachrow(thermal)
        add!(r.Name, "NY", r.UnitType, r.FuelType, Float64(r.Pmax), r.Pmin, NaN)
    end
    for r in eachrow(hydrogen)
        add!(r.name, "NY", "Combined Cycle", "Hydrogen", Float64(r.pmax), r.pmin, NaN)
    end
    if neighbor_units !== nothing
        table = Dict(string(r.Name) => r for r in eachrow(neighbor_thermal))
        for u in eachrow(neighbor_units)
            u.technology == "thermal" || continue
            r = table[u.unit]
            series = !ismissing(r.fuel_price_column) && !isempty(strip(string(r.fuel_price_column)))
            # Without a price series, start fuel is priced at COST_1 / HeatRateLM_1
            price = series ? NaN : !ismissing(r.HeatRateLM_1) && r.HeatRateLM_1 > 0 ? r.COST_1 / r.HeatRateLM_1 : 0.0
            add!(u.unit, u.region, r.UnitType, r.FuelType, Float64(u.pmax_mw), r.Pmin, price)
        end
    end
    isempty(unknown) || error("the commitment parameters have no row for these units' type and fuel: " *
                              "$(join(unknown, ", ")). commitment_parameters names a table that has them; a row " *
                              "without values is for units that run without commitment")
    return out
end

"""What is on at the start of a step, by unit: `n` units on and their output `p` in the hour before (per unit of the
system's base), and `y` and `z`, the units started and stopped k hours before the step's first hour. `a` is the
hour before's availability."""
const CommitmentState = NamedTuple{(:n, :p, :y, :z, :a), Tuple{Vector{Float64}, Vector{Float64}, Matrix{Float64},
                                                             Matrix{Float64}, Vector{Float64}}}

"""The commitment of a run: its units, the variables and constraints that `add_commitment!` adds to the problem, what
carries over from the previous step, and the results so far. Arrays run over units, then hours."""
mutable struct Commitment
    const units::DataFrame
    const whole::Vector{Int}                       # the units whose numbers are whole
    const base::Float64                            # MW per unit of the problem's power
    const keep::Int                                # hours that each step keeps
    const own_binaries::Bool                       # whether the problem has binary variables of its own
    const container::PSI.OptimizationContainer
    const p::Matrix{JuMP.VariableRef}              # output (PowerSimulations' variable)
    const n::Matrix{JuMP.VariableRef}              # units on, started and stopped
    const y::Matrix{JuMP.VariableRef}
    const z::Matrix{JuMP.VariableRef}
    const n0::Vector{JuMP.VariableRef}             # the state before the step's first hour
    const p0::Vector{JuMP.VariableRef}
    const y0::Matrix{JuMP.VariableRef}
    const z0::Matrix{JuMP.VariableRef}
    const limits::Dict{Symbol, Matrix{JuMP.ConstraintRef}}   # the constraints whose coefficients follow availability
    state::Union{Nothing, CommitmentState}
    const steps::DataFrame
    const on_mw::Vector{Matrix{Float64}}           # one matrix per step: units by the hours it keeps
    const started_mw::Vector{Matrix{Float64}}
end

_has_binaries(m) = JuMP.num_constraints(m, JuMP.VariableRef, JuMP.MOI.ZeroOne) > 0

"""
    add_commitment!(container, units, mode; keep)

Add the commitment of `units` (`commitment_units`) to a built problem, PowerSimulations' OptimizationContainer, whose
ThermalStandard units use ThermalFullLoadDispatch. `mode` is "fractional", or `"ny_whole"` for whole numbers of units in
New York; `keep` is the number of hours that each step keeps, the simulation's interval. Returns the Commitment.

For each group of `N` units of size `s` with minimum output `l` (a share of `s`), in hour t with `n` units on, `y`
started and `z` stopped, output `p`, upward reserves `r` and availability `a` (`thermal_derating`; 1
without it):
- p + r <= a s n (without r for quick-start units, which can provide reserves while they are off) and p >= a l s n;
- n[t] - n[t-1] = y[t] - z[t];
- the units started in the last `hours_on` hours are on, and those stopped in the last `hours_off` hours are off;
- a unit that stays on changes its output by at most `ramp` s an hour, and one that starts or stops by at most the
  larger of that and its minimum output.
"""
function add_commitment!(container::PSI.OptimizationContainer, units::DataFrame, mode; keep)
    mode in ("fractional", "ny_whole") || error("no commitment to add with thermal_commitment $(repr(mode))")
    m = PSI.get_jump_model(container)
    base = PSI.get_base_power(container)
    power = PSI.get_variable(container, PSI.ActivePowerVariable(), PSY.ThermalStandard)
    absent = setdiff(units.unit, axes(power, 1))
    isempty(absent) || error("thermal_commitment: no thermal unit $(join(absent, ", ")) in the problem")
    hours = PSI.get_time_steps(container)
    G, T = nrow(units), length(hours)
    p = JuMP.VariableRef[power[u, t] for u in units.unit, t in hours]
    reserves = [JuMP.AffExpr(0.0) for _ in 1:G, _ in 1:T]
    for (key, v) in PSI.get_variables(container)
        PSI.get_entry_type(key) == PSI.ActivePowerReserveVariable || continue
        for (i, u) in enumerate(units.unit)
            u in axes(v, 1) || continue
            foreach(t -> JuMP.add_to_expression!(reserves[i, t], v[u, t]), hours)
        end
    end
    N = Float64.(units.units)
    before = max(maximum(units.hours_on; init=1), maximum(units.hours_off; init=1), 2) - 1    # hours of starts to carry
    count_variable(name) = JuMP.@variable(m, [i=1:G, 1:T], lower_bound=0, upper_bound=N[i], base_name=name)
    n, y, z = count_variable("units_on"), count_variable("units_started"), count_variable("units_stopped")
    # For the first step, the model chooses what was on before it, and nothing has just started or stopped
    n0 = JuMP.@variable(m, [i=1:G], lower_bound=0, upper_bound=N[i])
    p0 = JuMP.@variable(m, [i=1:G], lower_bound=0, upper_bound=N[i] * units.unit_mw[i] / base)
    y0 = JuMP.@variable(m, [1:G, 1:before], lower_bound=0, upper_bound=0)
    z0 = JuMP.@variable(m, [1:G, 1:before], lower_bound=0, upper_bound=0)
    at(a, a0, i, t) = t >= 1 ? a[i, t] : a0[i, 1 - t]
    limits = Dict(k => Matrix{JuMP.ConstraintRef}(undef, G, T) for k in (:max, :min, :up, :down))
    for i in 1:G, t in 1:T
        size, on, off = units.unit_mw[i] / base, units.hours_on[i], units.hours_off[i]
        lowest, ramp = units.min_output[i] * size, units.ramp[i] * size
        n1, p1 = t == 1 ? (n0[i], p0[i]) : (n[i, t - 1], p[i, t - 1])
        running = units.quick_start[i] ? 1.0 * p[i, t] : p[i, t] + reserves[i, t]
        limits[:max][i, t] = JuMP.@constraint(m, running - size * n[i, t] <= 0)
        limits[:min][i, t] = JuMP.@constraint(m, p[i, t] - lowest * n[i, t] >= 0)
        JuMP.@constraint(m, n[i, t] - n1 == y[i, t] - z[i, t])
        JuMP.@constraint(m, sum(at(y, y0, i, k) for k in (t - on + 1):t) <= n[i, t])
        JuMP.@constraint(m, sum(at(z, z0, i, k) for k in (t - off + 1):t) <= N[i] - n[i, t])
        units.ramp[i] < 1 || continue
        limits[:up][i, t] = JuMP.@constraint(m, p[i, t] - p1 - ramp * n[i, t] - (max(lowest, ramp) - ramp) * y[i, t] +
                                                lowest * z[i, t] <= 0)
        limits[:down][i, t] = JuMP.@constraint(m, p1 - p[i, t] - ramp * n[i, t] + (ramp + lowest) * y[i, t] -
                                                  max(lowest, ramp) * z[i, t] <= 0)
    end
    whole = mode == "ny_whole" ? findall(==("NY"), units.region) : Int[]
    steps = DataFrame(step=Int[], solve_seconds=Float64[], price_solve_seconds=Float64[], mip_gap=Float64[],
                      objective=Float64[])
    return Commitment(units, whole, base, keep, _has_binaries(m), container, p, n, y, z, n0, p0, y0, z0, limits,
                      nothing, steps, Matrix{Float64}[], Matrix{Float64}[])
end

# A parameter's container for the thermal units, or nothing if the problem doesn't have it
_thermal_parameter(c::Commitment, parameter) =
    PSI.has_container_key(c.container, typeof(parameter), PSY.ThermalStandard) ?
    PSI.get_parameter(c.container, parameter, PSY.ThermalStandard) : nothing

"""Each unit's available share of its capacity in the step's hours (`DERATING_SERIES`; 1 for a unit without one)."""
function _availability(c::Commitment)
    a = ones(size(c.n))
    param = _thermal_parameter(c, PSI.ActivePowerTimeSeriesParameter())
    param === nothing && return a
    derated = axes(PSI.get_multiplier_array(param), 1)
    for (i, u) in enumerate(c.units.unit)
        u in derated && (a[i, :] .= collect(PSI.get_parameter_column_values(param, u)))
    end
    return a
end

"""The cost in dollars of starting one unit of each group in the step's hours, with its fuel at the hour's price."""
function _start_costs(c::Commitment)
    price = repeat(c.units.fuel_price, 1, size(c.n, 2))
    param = _thermal_parameter(c, PSI.FuelCostParameter())
    if param !== nothing
        values, multiplier = PSI.get_parameter_array(param), PSI.get_multiplier_array(param)
        for (i, u) in enumerate(c.units.unit)
            u in axes(values, 1) && isnan(c.units.fuel_price[i]) || continue
            price[i, :] .= [PSI.jump_value(values[u, t]) * multiplier[u, t] for t in axes(values, 2)]
        end
    end
    any(isnan, price) && error("thermal_commitment: no fuel price for " *
                               join(c.units.unit[vec(any(isnan, price; dims=2))], ", "))
    return c.units.unit_mw .* (c.units.start_cost_per_mw .+ c.units.start_fuel_mmbtu_per_mw .* price)
end

# Writes the step's availability into the constraints' coefficients and its start costs into the objective, which
# PowerSimulations writes again for each step without them
function _set_coefficients!(m, c::Commitment, a)
    a0 = c.state === nothing ? a[:, 1] : c.state.a
    costs = _start_costs(c)
    for i in axes(c.n, 1), t in axes(c.n, 2)
        size = c.units.unit_mw[i] / c.base
        lowest, ramp = c.units.min_output[i] * size, c.units.ramp[i] * size
        JuMP.set_normalized_coefficient(c.limits[:max][i, t], c.n[i, t], -size * a[i, t])
        JuMP.set_normalized_coefficient(c.limits[:min][i, t], c.n[i, t], -lowest * a[i, t])
        JuMP.set_objective_coefficient(m, c.y[i, t], costs[i, t])
        c.units.ramp[i] < 1 || continue
        JuMP.set_normalized_coefficient(c.limits[:up][i, t], c.z[i, t], lowest * (t == 1 ? a0[i] : a[i, t - 1]))
        JuMP.set_normalized_coefficient(c.limits[:down][i, t], c.y[i, t], ramp + lowest * a[i, t])
    end
    return
end

function _fix_state!(c::Commitment)
    s = c.state
    s === nothing && return
    for (v, x) in ((c.n0, s.n), (c.p0, s.p), (c.y0, s.y), (c.z0, s.z))
        JuMP.fix.(v, x; force=true)
    end
    return
end

"""
    solve_with_commitment!(optimize!, m, c)

The optimize hook of a problem with the Commitment `c`: sets the step's availability, start costs and state, solves
`m` with `optimize!(m)`, a function that calls the solver without the hook, and records the step. With whole units, the
step is solved for the units on and then again with them fixed, which gives the prices. Stops if the solver finds no
solution.
"""
function solve_with_commitment!(optimize!, m::JuMP.Model, c::Commitment)
    # A problem with binary variables of its own is solved a second time by PowerSimulations, with them fixed, for the
    # prices. The units on stay as the step's first solve left them.
    if c.own_binaries && !_has_binaries(m)
        c.steps.price_solve_seconds[end] += @elapsed optimize!(m)
        return
    end
    step = nrow(c.steps) + 1
    counts = (c.n, c.y, c.z)
    a = _availability(c)
    _set_coefficients!(m, c, a)
    _fix_state!(c)
    for v in counts, i in c.whole, t in axes(v, 2)
        if JuMP.is_fixed(v[i, t])                                  # by the previous step's second solve
            JuMP.unfix(v[i, t])
            JuMP.set_lower_bound(v[i, t], 0)
            JuMP.set_upper_bound(v[i, t], c.units.units[i])
        end
        JuMP.set_integer(v[i, t])
    end
    solved() = JuMP.has_values(m) ||
        error("thermal_commitment: step $(step) has no solution ($(JuMP.termination_status(m)))")
    seconds = @elapsed optimize!(m)
    solved()
    price_seconds, gap = 0.0, c.own_binaries || !isempty(c.whole) ? JuMP.relative_gap(m) : 0.0
    if !isempty(c.whole)
        chosen = [round.(JuMP.value.(v[c.whole, :])) for v in counts]
        for (v, x) in zip(counts, chosen), (j, i) in enumerate(c.whole), t in axes(v, 2)
            JuMP.unset_integer(v[i, t])
            JuMP.fix(v[i, t], x[j, t]; force=true)
        end
        price_seconds = @elapsed optimize!(m)
        solved()
    end
    push!(c.steps, (step, seconds, price_seconds, gap, JuMP.objective_value(m)))
    push!(c.on_mw, JuMP.value.(c.n[:, 1:(c.keep)]) .* c.units.unit_mw)
    push!(c.started_mw, JuMP.value.(c.y[:, 1:(c.keep)]) .* c.units.unit_mw)
    c.state = _last_state(c, a)
    return
end

# What the hours that a step keeps leave for the next one. The solver's values hold only to its tolerance, so they are
# brought within their limits; otherwise the next step could have no solution.
function _last_state(c::Commitment, a)
    e, N = c.keep, Float64.(c.units.units)
    value(v, i) = clamp(JuMP.value(v), 0.0, N[i])
    n = [value(c.n[i, e], i) for i in eachindex(N)]
    # k hours before the next step's first hour; before this step's first hour, its own state
    past(v, v0) = [e - k + 1 >= 1 ? value(v[i, e - k + 1], i) : value(v0[i, k - e], i)
                   for i in eachindex(N), k in axes(v0, 2)]
    y, z = past(c.y, c.y0), past(c.z, c.z0)
    for x in (n, y, z), i in c.whole
        x[i, :] .= round.(x[i, :])
    end
    for i in eachindex(N)
        for (starts, hours, most) in ((y, c.units.hours_on[i], n[i]), (z, c.units.hours_off[i], N[i] - n[i]))
            recent = sum(starts[i, 1:(hours - 1)]; init=0.0)
            recent > most && (starts[i, :] .*= most / recent)
        end
    end
    on = n .* c.units.unit_mw ./ c.base .* a[:, e]
    p = [clamp(JuMP.value(c.p[i, e]), c.units.min_output[i] * on[i], on[i]) for i in eachindex(N)]
    return CommitmentState((n, p, y, z, a[:, e]))
end

"""
    write_commitment(path, c, times; skip=0, attrib=[])

Write commitment.nc and `commitment_steps.csv` (docs/outputs.md) to `path`, without the first `skip` steps (the
warm-up). `times` are the hours of the results; those of the last step after them are dropped.
"""
function write_commitment(path, c::Commitment, times; skip=0, attrib=Pair{String, Any}[])
    steps = c.steps[(skip + 1):end, :]
    steps.step .-= skip
    CSV.write(joinpath(path, "commitment_steps.csv"), steps)
    hours(results) = reduce(hcat, results[(skip + 1):end])[:, 1:length(times)]
    u = c.units
    NCDatasets.NCDataset(joinpath(path, "commitment.nc"), "c"; attrib=attrib) do ds
        NCDatasets.defDim(ds, "time", length(times))
        NCDatasets.defDim(ds, "unit", nrow(u))
        since = "hours since " * Dates.format(first(times), "yyyy-mm-dd HH:MM:SS")
        NCDatasets.defVar(ds, "time", Int64, ("time",);
                          attrib=["units" => since, "calendar" => "standard"])[:] = collect(times)
        put(name, a, dims, unit, long_name) = NCDatasets.defVar(ds, name, a, dims;
            attrib=unit === nothing ? ["long_name" => long_name] : ["units" => unit, "long_name" => long_name])
        put("unit", u.unit, ("unit",), nothing, "unit of the thermal tables")
        put("region", u.region, ("unit",), nothing, "NY, or the neighbor region")
        put("unit_type", u.unit_type, ("unit",), nothing, "unit type")
        put("fuel", u.fuel, ("unit",), nothing, "fuel")
        put("units", u.units, ("unit",), nothing, "number of identical units")
        put("unit_mw", u.unit_mw, ("unit",), "MW", "capacity of one unit")
        put("min_output", u.min_output, ("unit",), "1", "minimum output as a share of the capacity on")
        put("hours_on", u.hours_on, ("unit",), "h", "fewest hours on")
        put("hours_off", u.hours_off, ("unit",), "h", "fewest hours off")
        put("ramp", u.ramp, ("unit",), "1/h", "largest change in output in an hour as a share of the capacity on")
        put("quick_start", Int8.(u.quick_start), ("unit",), nothing, "1 for units that can provide reserves while off")
        put("whole", Int8[i in c.whole for i in 1:nrow(u)], ("unit",), nothing, "1 if the numbers of units are whole")
        put("start_cost_per_mw", u.start_cost_per_mw, ("unit",), "\$/MW", "cost of a start without its fuel")
        put("start_fuel_mmbtu_per_mw", u.start_fuel_mmbtu_per_mw, ("unit",), "MMBtu/MW", "fuel burned in a start")
        for (name, results, long_name) in (("on_mw", c.on_mw, "capacity on, before outages and temperature"),
                                           ("started_mw", c.started_mw, "capacity started in the hour"))
            NCDatasets.defVar(ds, name, Float32.(hours(results)), ("unit", "time"); deflatelevel=4, shuffle=true,
                              attrib=["units" => "MW", "long_name" => long_name])
        end
    end
    return
end
