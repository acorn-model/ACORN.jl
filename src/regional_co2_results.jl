# New York's consumption emissions in an ACORN results folder: reads zonal.nc, attributes each emitted gas with
# regional_co2 (src/regional_co2.jl), applies accounting conventions to the result, and builds the tables that
# scripts/co2_attribution.jl writes: co2_summary.csv, co2_hourly.csv and co2_accounting.csv (docs/analysis.md).

# Charging and discharging efficiencies by zonal.nc's storage_type, as FULL_SIMULATION.jl and neighbors.jl build the
# units (_add_storage): batteries 0.92 each way, pumped hydro 0.866 each way
const STORAGE_EFFICIENCY = Dict("battery" => (0.92, 0.92), "pumped_hydro" => (0.866, 0.866))

# The largest storage energy residual (MWh) accepted before the efficiencies are taken not to match the model's
const STORAGE_ENERGY_TOLERANCE = 1.0

# The label of New York's own units
const NY_ORIGIN = "NY"

# The physical components attributed, each in tonnes of its gas: fossil and biogenic stack CO2 (zonal.nc's co2_t and
# co2_biogenic_t), stack CH4 and N2O, and the upstream CO2 and CH4 of the fuel burned
const COMPONENTS = ["fossil_co2", "biogenic_co2", "ch4", "n2o", "upstream_co2", "upstream_ch4"]

# Stack CH4 and N2O, kg per MMBtu of fuel, from 40 CFR 98 subpart C, table C-2: the rows "Natural Gas", "Petroleum
# Products (All fuel types in Table C-1)" for the fuel oils and kerosene, and "Coal and Coke (All fuel types in Table
# C-1)" for coal's N2O. Coal's CH4 is 1.0e-3, the value that the table's note allows for coal burned in the IPCC
# "Energy Industry" category, to which power plants belong. Renewable natural gas ("rng") takes the row "Biomass
# Fuels—Gaseous (All fuel types in Table C-1)": upgraded RNG is near-pure methane, which we assume EPA's biomass-gas
# rows fit better than those of pipeline natural gas. Hydrogen's CH4 and N2O are 0 for want of a factor; we assume none.
const STACK_CH4_N2O_KG_PER_MMBTU = Dict(
    "Natural Gas" => (ch4=1.0e-3, n2o=1.0e-4), "rng" => (ch4=3.2e-3, n2o=6.3e-4),
    "Fuel Oil 2" => (ch4=3.0e-3, n2o=6.0e-4), "Kerosene" => (ch4=3.0e-3, n2o=6.0e-4),
    "Fuel Oil 6" => (ch4=3.0e-3, n2o=6.0e-4), "Coal" => (ch4=1.0e-3, n2o=1.6e-3), "hydrogen" => (ch4=0.0, n2o=0.0),
)

# Global warming potentials of CH4 and N2O by horizon (years), from IPCC AR5 (Myhre et al. 2013, WG1 chapter 8,
# table 8.7, without climate-carbon feedbacks): CH4 84 and N2O 264 over 20 years, CH4 28 and N2O 265 over 100 years.
# 6 NYCRR Part 496 uses the 20-year values.
const GWP = Dict(20 => (ch4=84.0, n2o=264.0), 100 => (ch4=28.0, n2o=265.0))

"""
    Convention(name, scope, gwp_horizon, biogenic_co2, upstream, ch4_n2o)

An accounting convention for [`co2_accounting`](@ref): `scope` is "production" (New York's units only: source-based,
as RGGI counts emissions) or "consumption" (New York's served load, imports included); `gwp_horizon` is 20 or 100
years; `biogenic_co2`, `upstream` and `ch4_n2o` say whether biogenic stack CO2, upstream emissions and CH4 and N2O
count. With `ch4_n2o` false only CO2 counts, so upstream CH4 counts only when both `upstream` and `ch4_n2o` are true.
"""
struct Convention
    name::String
    scope::String
    gwp_horizon::Int
    biogenic_co2::Bool
    upstream::Bool
    ch4_n2o::Bool
    function Convention(name, scope, gwp_horizon, biogenic_co2, upstream, ch4_n2o)
        scope in ("production", "consumption") ||
            throw(ArgumentError("convention $name: scope must be production or consumption, not $scope"))
        haskey(GWP, gwp_horizon) ||
            throw(ArgumentError("convention $name: gwp_horizon must be 20 or 100, not $gwp_horizon"))
        return new(String(name), String(scope), gwp_horizon, biogenic_co2, upstream, ch4_n2o)
    end
end

# The conventions co2_accounting applies by default; the script prints the first. A new convention is one more line
# here, or a vector of Conventions passed to co2_accounting as `conventions`.
const DEFAULT_CONVENTIONS = [
    # This study's: biogenic CO2 counts, with stack CH4 and N2O at 100 years and no upstream emissions
    Convention("study", "consumption", 100, true, false, true),
    # The CLCPA as amended in 2026: 100-year GWP; biogenic CO2 is reported separately (ECL 75-0105(2)(f)), so it is
    # left out; the out-of-state upstream emissions of imported fuels are left out, and since the model cannot split
    # upstream emissions between New York and other states, no upstream emissions count
    Convention("clcpa_2026", "consumption", 100, false, false, true),
    # The CLCPA of 2019 and 6 NYCRR Part 496, gross: 20-year GWP, with upstream emissions and biogenic CO2, which DEC
    # counts in the gross total that the 2030 and 2050 limits apply to
    Convention("clcpa_2019", "consumption", 20, true, true, true),
    # The same without biogenic CO2, which DEC's net total omits (the model has no sinks to subtract)
    Convention("clcpa_2019_net", "consumption", 20, false, true, true),
    Convention("co2_stack", "consumption", 100, false, false, false),
    # New York's units only: source-based, as RGGI counts emissions
    Convention("source_based", "production", 100, false, false, false),
]

# The weight of each of COMPONENTS in a convention's CO2e
function component_weights(c::Convention)
    gwp = GWP[c.gwp_horizon]
    return Dict("fossil_co2" => 1.0, "biogenic_co2" => c.biogenic_co2 ? 1.0 : 0.0,
                "ch4" => c.ch4_n2o ? gwp.ch4 : 0.0, "n2o" => c.ch4_n2o ? gwp.n2o : 0.0,
                "upstream_co2" => c.upstream ? 1.0 : 0.0, "upstream_ch4" => c.upstream && c.ch4_n2o ? gwp.ch4 : 0.0)
end

"""
    check_upstream(upstream; source="upstream")

Stops with an error unless each fuel of `upstream` (fuel => `(co2=, ch4=)`, kg per MMBtu) is one that ACORN names, a
key of `STACK_CH4_N2O_KG_PER_MMBTU`, and its factors are finite and at least 0.
"""
function check_upstream(upstream; source="upstream")
    for (fuel, f) in upstream
        haskey(STACK_CH4_N2O_KG_PER_MMBTU, fuel) ||
            error("$source: ACORN names no fuel $(repr(fuel)); its fuels are " *
                  join(sort(collect(keys(STACK_CH4_N2O_KG_PER_MMBTU))), ", "))
        for gas in (:co2, :ch4)
            x = getproperty(f, gas)
            x isa Real && isfinite(x) && x >= 0 ||
                error("$source: the upstream $gas factor of $fuel must be a finite number of at least 0, not $x")
        end
    end
    return upstream
end

# A number in a cell of an upstream factor file
function _factor(path, row, fuel, col, v)
    (ismissing(v) || isempty(strip(v))) && error("$path, row $row ($fuel): $col is blank")
    x = tryparse(Float64, strip(v))
    x === nothing && error("$path, row $row ($fuel): $col is not a number: $v")
    return x
end

"""
    read_upstream(path) -> Dict{String, NamedTuple}

Upstream emission factors from a CSV file with the columns `fuel` (one of the fuels ACORN names, as in zonal.nc's fuel
dimension), `co2_kg_per_mmbtu` and `ch4_kg_per_mmbtu`: the CO2 and CH4 emitted before the stack, per MMBtu burned. The
fuel names are stripped of spaces; each fuel may appear once, and [`check_upstream`](@ref) checks the factors.
"""
function read_upstream(path::AbstractString)
    df = CSV.read(path, DataFrame; types=String)
    missing_cols = setdiff(["fuel", "co2_kg_per_mmbtu", "ch4_kg_per_mmbtu"], names(df))
    isempty(missing_cols) || error("$path lacks the columns $(join(missing_cols, ", "))")
    factors = Dict{String, NamedTuple{(:co2, :ch4), Tuple{Float64, Float64}}}()
    for (row, r) in enumerate(eachrow(df))
        fuel = String(strip(coalesce(r.fuel, "")))
        isempty(fuel) && error("$path, row $row: the fuel is blank")
        haskey(factors, fuel) && error("$path names the fuel $fuel more than once")
        factors[fuel] = (co2=_factor(path, row, fuel, "co2_kg_per_mmbtu", r.co2_kg_per_mmbtu),
                         ch4=_factor(path, row, fuel, "ch4_kg_per_mmbtu", r.ch4_kg_per_mmbtu))
    end
    return check_upstream(factors; source=path)
end

"""
    check_import_co2_rates(rates; neighbors=nothing) -> Dict{String, Float64} or nothing

The CO2 rates of fixed-price imports (neighbor => t/MWh), or `nothing` if there are none. Stops with an error unless
each rate is a finite number of at least 0 and, with `neighbors`, belongs to one of them.
"""
function check_import_co2_rates(rates; neighbors=nothing)
    rates === nothing && return nothing
    rates isa AbstractDict ||
        error("import_co2_rates must give rates in t/MWh by neighbor, such as {\"PJM\": 0.4}, not $(repr(rates))")
    for (neighbor, rate) in rates
        neighbors === nothing || neighbor in neighbors ||
            error("import_co2_rates names $(repr(neighbor)); the fixed-price neighbors are " *
                  join(sort(String.(collect(neighbors))), ", "))
        rate isa Real && !(rate isa Bool) && isfinite(rate) && rate >= 0 ||
            error("import_co2_rates: the rate of $neighbor must be a number of at least 0 (t/MWh), not " *
                  "$(repr(rate)). Leave the neighbor out if its emissions are not modeled")
    end
    return isempty(rates) ? nothing : Dict{String, Float64}(rates)
end

# A zonal.nc array with time first, as xarray reads it (NCDatasets reverses the dimensions), in Float64
function _zonal_array(ds, name)
    a = Array(ds[name].var)
    return Float64.(ndims(a) > 1 ? permutedims(a, ndims(a):-1:1) : a)
end

# The run's options as timing.json beside zonal.nc records them; empty without the file
function _recorded_options(dir)
    path = joinpath(dir, "timing.json")
    return isfile(path) ? get(JSON.parsefile(path), "options", Dict{String, Any}()) : Dict{String, Any}()
end

# The run's neighbors option, or nothing. Runs from before ACORN 1.6 recorded the old names of its values.
function _neighbors_option(recorded)
    n = get(recorded, "neighbors", nothing)
    return n isa AbstractString ? _new_value(OLD_NEIGHBORS, String(n)) : nothing
end

# Fixed-price trade by neighbor, from ties.csv: the neighbors, and their imports and exports (hours × neighbors; MW).
# `total_import` and `total_export` are zonal.nc's sums over the ties, which the neighbors' must match.
function _fixed_price_trade(dir, time, total_import, total_export)
    if !any(isfile, joinpath.(dir, ("ties.csv", "ties.csv.gz")))
        any(>(0), total_import) || any(>(0), total_export) ||
            return String[], zeros(length(time), 0), zeros(length(time), 0)
        error("$dir has no ties.csv, which gives the fixed-price trade in zonal.nc by neighbor")
    end
    ties = _results_csv(dir, "ties.csv")
    # Before ACORN 1.7 ties.csv had no column for the neighbor, which is the first part of a tie's name (PJM in
    # Source_PJM_HTP_VFT_81)
    neighbor = "neighbor" in names(ties) ? String.(ties.neighbor) : String.(getindex.(split.(ties.source, "_"), 2))
    neighbors = sort(unique(neighbor))
    hour, column = Dict(t => i for (i, t) in enumerate(time)), Dict(n => k for (k, n) in enumerate(neighbors))
    import_mw, export_mw = zeros(length(time), length(neighbors)), zeros(length(time), length(neighbors))
    for (t, n, i, e) in zip(ties.DateTime, neighbor, ties.import_mw, ties.export_mw)
        haskey(hour, t) || error("$dir: ties.csv has the hour $t, which zonal.nc lacks")
        import_mw[hour[t], column[n]] += max(i, 0.0)
        export_mw[hour[t], column[n]] += max(e, 0.0)
    end
    for (what, mw, total) in (("imports", import_mw, total_import), ("exports", export_mw, total_export))
        gap = maximum(abs, vec(sum(mw; dims=2)) .- total; init=0.0)
        gap < 1 ||
            error("$dir: the fixed-price $what in ties.csv and zonal.nc differ by up to $(round(gap; digits=1)) MW")
    end
    return neighbors, import_mw, export_mw
end

# The pool's storage is one stock per storage type, and the function stops with an error if a stock's energy differs
# from its charging and discharging at `storage_efficiency` by more than STORAGE_ENERGY_TOLERANCE (1 MWh) in an hour.
# When the reference zone is in the pool, the reference bus's unserved load is taken from the served load and its
# excess generation leaves the pool as excess. The option `neighbors` comes from timing.json beside zonal.nc; without
# it, a run with load outside the pool is taken to have neighbors "modeled".
"""
    regional_co2_results(dir; storage_efficiency=STORAGE_EFFICIENCY, upstream=Dict(), import_co2_rates=nothing)
        -> NamedTuple

Attribute the emissions embodied in New York's electricity consumption in a results folder to New York's units and
to its imports.

It reads `zonal.nc` and `ties.csv` and applies [`regional_co2`](@ref) once for each of six components. Pass the
result to [`co2_accounting`](@ref) for totals in CO2e, or to `ACORN.co2_summary` and `ACORN.co2_hourly` for tables in
tonnes of each gas. `scripts/co2_attribution.jl` writes all three tables as CSV files.

# Arguments
- `dir`: a year's results folder.
- `storage_efficiency`: charging and discharging efficiencies by storage type. The default holds the model's own:
  0.92 each way for batteries and 0.866 for pumped hydro.
- `upstream`: emissions from producing and delivering the fuel, by fuel: a dictionary from fuel to `(co2=, ch4=)`
  in kg per MMBtu burned, as `ACORN.read_upstream` reads from a CSV file. A fuel without factors has none.
- `import_co2_rates`: the CO2 rate of fixed-price imports by neighbor, in t/MWh, such as `Dict("PJM" => 0.4)`. By
  default, the run's own option `import_co2_rates`, which `timing.json` records.

# What is attributed
Six components, each in tonnes of its gas:

| Component | From |
|:---|:---|
| `fossil_co2` | the units' stack CO2, `co2_t` |
| `biogenic_co2` | their stack CO2 from renewable natural gas, `co2_biogenic_t` |
| `ch4`, `n2o` | fuel burned (`fuel_mmbtu`) times EPA's stack factors by fuel |
| `upstream_co2`, `upstream_ch4` | fuel burned times `upstream` |

New York is one pool: its zones, plus any area outside New York that has no generation and no load and only passes
power on. Every other zone or region joined to the pool is a partner. Imports from a partner carry its units'
emissions per MWh of its generation in the hour; its storage is left out.

Each neighbor with fixed-price ties is also a partner: `"HQ"`, `"IESO"`, `"NEISO"` and `"PJM"` in a run with
`neighbors: "fixed_price"`, and only `"HQ"` with `"modeled"`. The model has no generators for them. Their imports carry
the fossil CO2 of the neighbor's rate in `import_co2_rates`. Without a rate, and for the other five components, their
emissions are not modeled: the tables leave them blank, and the totals leave them out.

# Returns
A named tuple. The fields most often used:
- `time`: the hours;
- `partners`: the partners' names; `fixed_price_partners`: those with fixed-price ties; and `mode`: `"modeled"` or
  `"fixed_price"`;
- `import_co2_rates`: the rates used, by neighbor (t/MWh);
- `ny_generation_mw`, `served_load_mw` (hours; MW) and the partners' `import_mw` and `export_mw` (hours × partners;
  MW);
- `by_component`: for each component, the result of `regional_co2`, with `ny_production_t` (hours; t),
  `region_production_t` (hours × regions outside the pool; t) and `partner_intensity` (hours × partners; t/MWh, and
  0 where emissions are not modeled);
- `checks`: the largest residual of the pool's hourly balance (MW) and of the storage energy (MWh).

It also holds `zones`, `in_ny`, `transit` (the areas that only pass power on), `regions_outside`, `storage_types`,
`upstream` and `components` (the components that `co2_hourly` writes).

# Example
```julia
res = ACORN.regional_co2_results("runs/test_run/output/historical/1983")
sum(res.by_component["fossil_co2"].consumption_co2_t)   # t of fossil CO2 in New York's consumption
```
"""
function regional_co2_results(dir::AbstractString; storage_efficiency=STORAGE_EFFICIENCY,
                              upstream::AbstractDict=Dict{String, Any}(), import_co2_rates=nothing)
    check_upstream(upstream)
    path = joinpath(dir, "zonal.nc")
    z = NCDatasets.NCDataset(path) do ds
        arr(name) = _zonal_array(ds, name)
        (; time=collect(ds["time"][:]), zones=String.(ds["zone"][:]), in_ny=ds["zone_in_new_york"][:] .== 1,
         storage_types=String.(ds["storage_type"][:]), fuels=String.(ds["fuel"][:]),
         pair_from=String.(ds["zone_pair_from"][:]), pair_to=String.(ds["zone_pair_to"][:]),
         reference_zones=String(get(ds.attrib, "reference_zones", "")),
         generation=dropdims(sum(arr("generation_mw"); dims=3); dims=3), co2=arr("co2_t"),
         co2_biogenic=haskey(ds, "co2_biogenic_t") ? arr("co2_biogenic_t") : nothing, fuel_mmbtu=arr("fuel_mmbtu"),
         load=arr("load_mw"), flow=arr("flow_mw"), load_after_flex=arr("load_after_flex_mw"),
         unserved=arr("unserved_mw"), slack_up=arr("reference_bus_unserved_mw"),
         slack_down=arr("reference_bus_excess_mw"), charge=arr("storage_charge_mw"),
         discharge=arr("storage_discharge_mw"), energy=arr("storage_energy_mwh"),
         source_import=arr("source_import_mw"), source_export=arr("source_export_mw"))
    end
    for (name, a) in (("generation_mw", z.generation), ("co2_t", z.co2), ("co2_biogenic_t", z.co2_biogenic),
                      ("fuel_mmbtu", z.fuel_mmbtu))
        a !== nothing && any(isnan, a) && error("$path: $name has NaN values")
    end
    T, N = length(z.time), length(z.zones)
    any(z.in_ny) || error("$path has no zone with zone_in_new_york 1")

    # The pool: New York's zones and the transit areas
    quiet(a, i) = all(==(0), selectdim(a, 2, i))
    transit = [!z.in_ny[i] && quiet(z.generation, i) && quiet(z.load, i) for i in 1:N]
    pool = z.in_ny .| transit
    members, outside = findall(pool), findall(.!pool)
    poolsum(a) = vec(sum(a[:, members]; dims=2))

    recorded = _recorded_options(dir)
    option = _neighbors_option(recorded)
    mode = option !== nothing ? option : (any(i -> any(>(0), @view z.load[:, i]), outside) ? "modeled" : "fixed_price")

    # Partners: the zones and regions joined to the pool, then the neighbors with fixed-price ties
    net = Dict{String, Vector{Float64}}()
    for (p, (a, b)) in enumerate(zip(z.pair_from, z.pair_to))
        ia, ib = findfirst(==(a), z.zones), findfirst(==(b), z.zones)
        (ia === nothing || ib === nothing) && error("$path: the zone pair $a->$b names a zone it does not have")
        pool[ia] == pool[ib] && continue
        # flow_mw is positive from a to b: into the pool when b is in it
        partner, sign = pool[ia] ? (b, -1.0) : (a, 1.0)
        net[partner] = get(net, partner, zeros(T)) .+ sign .* z.flow[:, p]
    end
    regions = [zn for zn in z.zones[outside] if haskey(net, zn)]
    fixed_price, fixed_import, fixed_export =
        _fixed_price_trade(dir, z.time, poolsum(z.source_import), poolsum(z.source_export))
    rates = something(import_co2_rates === nothing ?
                      check_import_co2_rates(get(recorded, "import_co2_rates", nothing)) :
                      check_import_co2_rates(import_co2_rates; neighbors=fixed_price), Dict{String, Float64}())
    filter!(((neighbor, _),) -> neighbor in fixed_price, rates)
    partners = vcat(regions, fixed_price)
    K = length(partners)
    import_mw, export_mw = zeros(T, K), zeros(T, K)
    for (k, r) in enumerate(regions)
        import_mw[:, k] .= max.(net[r], 0.0)
        export_mw[:, k] .= max.(.-net[r], 0.0)
    end
    fixed_columns = (length(regions) + 1):K
    import_mw[:, fixed_columns] .= fixed_import
    export_mw[:, fixed_columns] .= fixed_export

    # The pool's storage, one stock per type
    storage, storage_types = StorageStock[], String[]
    energy_residual = 0.0
    for (s, st) in enumerate(z.storage_types)
        ch, dis, en = poolsum(z.charge[:, :, s]), poolsum(z.discharge[:, :, s]), poolsum(z.energy[:, :, s])
        any(!=(0), ch) || any(!=(0), dis) || any(!=(0), en) || continue
        haskey(storage_efficiency, st) || error("no efficiencies for storage type $st (storage_efficiency)")
        ηc, ηd = storage_efficiency[st]
        push!(storage, StorageStock(ch, dis, en, ηc, ηd))
        push!(storage_types, st)
        for t in 2:T
            energy_residual = max(energy_residual, abs(en[t] - en[t - 1] - ηc * ch[t] + dis[t] / ηd))
        end
    end
    energy_residual > STORAGE_ENERGY_TOLERANCE &&
        error("$path: New York's stored energy differs from its charging and discharging by up to " *
              "$(round(energy_residual; sigdigits=3)) MWh in an hour; does storage_efficiency match the model's " *
              "efficiencies?")

    served = poolsum(z.load_after_flex .- z.unserved)
    excess = zeros(T)
    ref = [r for r in split(z.reference_zones, ",") if !isempty(r)]
    if any(r -> (i = findfirst(==(r), z.zones)) !== nothing && pool[i], ref)
        length(ref) > 1 && (any(!=(0), z.slack_up) || any(!=(0), z.slack_down)) &&
            @warn "$path has several reference zones ($(z.reference_zones)); its reference-bus slacks are counted " *
                  "in New York"
        served .-= z.slack_up
        excess .+= z.slack_down
    end

    # Each component's emissions by zone (hours × zones), in tonnes. check_upstream has stopped on any fuel ACORN
    # doesn't name; a known fuel that this run doesn't burn only warns.
    for (f, fuel) in enumerate(z.fuels)
        haskey(STACK_CH4_N2O_KG_PER_MMBTU, fuel) || all(==(0), z.fuel_mmbtu[:, :, f]) ||
            error("$path burns $fuel, which has no CH4 and N2O factors (STACK_CH4_N2O_KG_PER_MMBTU)")
    end
    unused = setdiff(keys(upstream), z.fuels)
    isempty(unused) ||
        @warn "$path burns none of $(join(sort(collect(unused)), ", ")), which have upstream factors; its fuels are " *
              "$(join(z.fuels, ", "))"
    stack(fuel, gas) = haskey(STACK_CH4_N2O_KG_PER_MMBTU, fuel) ? getproperty(STACK_CH4_N2O_KG_PER_MMBTU[fuel], gas) :
                       0.0
    up(fuel, gas) = haskey(upstream, fuel) ? Float64(getproperty(upstream[fuel], gas)) : 0.0
    function per_fuel(kg_per_mmbtu)
        out = zeros(T, N)
        for (f, fuel) in enumerate(z.fuels)
            kg = kg_per_mmbtu(fuel)
            kg == 0 || (out .+= z.fuel_mmbtu[:, :, f] .* (kg / 1000))
        end
        return out
    end
    emissions = Dict("fossil_co2" => z.co2, "biogenic_co2" => something(z.co2_biogenic, zeros(T, N)),
                     "ch4" => per_fuel(f -> stack(f, :ch4)), "n2o" => per_fuel(f -> stack(f, :n2o)),
                     "upstream_co2" => per_fuel(f -> up(f, :co2)), "upstream_ch4" => per_fuel(f -> up(f, :ch4)))
    components = ["fossil_co2"]
    z.co2_biogenic !== nothing && push!(components, "biogenic_co2")
    push!(components, "ch4", "n2o")
    any(f -> up(f, :co2) > 0, keys(upstream)) && push!(components, "upstream_co2")
    any(f -> up(f, :ch4) > 0, keys(upstream)) && push!(components, "upstream_ch4")

    generation = poolsum(z.generation)
    by_component = Dict{String, Any}()
    for c in COMPONENTS
        em = emissions[c]
        intensity = zeros(T, K)
        for (k, r) in enumerate(regions)
            i = findfirst(==(r), z.zones)
            intensity[:, k] .= [g > 0 ? v / g : 0.0 for (v, g) in zip(em[:, i], z.generation[:, i])]
        end
        if c == "fossil_co2"
            for (k, neighbor) in zip(fixed_columns, fixed_price)
                intensity[:, k] .= get(rates, neighbor, 0.0)
            end
        end
        res = regional_co2(generation, poolsum(em), served; partners, import_mw, export_mw,
                           partner_intensity=intensity, region=NY_ORIGIN, storage, excess_mw=excess)
        by_component[c] = merge(res, (; ny_production_t=poolsum(em), region_production_t=em[:, outside],
                                      partner_intensity=intensity))
    end
    checks = (; balance_residual_mw=maximum(abs, by_component["fossil_co2"].balance_residual_mw; init=0.0),
              storage_energy_residual_mwh=energy_residual)
    return (; time=z.time, zones=z.zones, in_ny=z.in_ny, transit=z.zones[transit], regions_outside=z.zones[outside],
            partners, fixed_price_partners=fixed_price, import_co2_rates=rates, mode, storage_types, upstream,
            components, ny_generation_mw=generation, served_load_mw=served, import_mw, export_mw, by_component, checks)
end

# Whether `res` has the emissions of `component` in a partner's exports to New York. For a neighbor with fixed-price
# ties, it has only the fossil CO2 of its rate.
_is_modeled(res, component, partner) = !(partner in res.fixed_price_partners) ||
                                       (component == "fossil_co2" && haskey(res.import_co2_rates, partner))

# The value of an origin's cell in the tables: blank for a partner whose emissions are not modeled
_origin_value(res, component, origin, value) =
    origin in res.partners && !_is_modeled(res, component, origin) ? missing : value

# The partners' part of a vector over `origins`: blank if no partner's emissions are modeled
function _external(res, component, origins, values)
    known = [i for (i, o) in enumerate(origins) if o in res.partners && _is_modeled(res, component, o)]
    return isempty(known) && !isempty(res.partners) ? missing : sum(values[known]; init=0.0)
end

_share(::Missing, total) = missing
_share(part, total) = total > 0 ? part / total : 0.0

# The rates of the fixed-price imports as one cell of the tables, and the MWh of those without a rate
_rates_text(res) = isempty(res.import_co2_rates) ? "none" :
    join(["$(n)=$(r)" for (n, r) in sort(collect(res.import_co2_rates); by=first)], "; ")
_import_without_rate(res) =
    sum(sum(res.import_mw[:, k]) for (k, p) in enumerate(res.partners) if !_is_modeled(res, "fossil_co2", p); init=0.0)

# The upstream factors as one cell of co2_summary.csv
_upstream_text(upstream) = isempty(upstream) ? "none" :
    join(["$(f)=$(u.co2),$(u.ch4)" for (f, u) in sort(collect(upstream); by=first)], "; ")

"""
    co2_summary(res) -> DataFrame

One row of totals over the hours of [`regional_co2_results`](@ref)'s result `res`. For each of the six components
`c` (`fossil_co2`, `biogenic_co2`, `ch4`, `n2o`, `upstream_co2` and `upstream_ch4`), in tonnes of its gas:

- `ny_production_<c>_t` and `production_<c>_<region>_t` for each zone or region outside the pool;
- `imported_<c>_<partner>_t` for each partner;
- `ny_consumption_<c>_t`, `ny_consumption_<c>_from_<origin>_t` for each origin, `ny_consumption_<c>_external_t` (the
  partners' part) and `ny_consumption_<c>_external_share` (as a fraction of the total);
- `ny_<c>_exported_t`, New York's own emissions in its exports to all partners, and `exported_<c>_to_<partner>_t` (all
  origins);
- `storage_<c>_start_t`, `storage_<c>_end_t` and `storage_<c>_change_from_<origin>_t`;
- `excess_<c>_t`, `unattributed_<c>_t` and `conservation_residual_<c>_t`: New York's and the imported emissions, less
  consumption, exports, excess, unattributed emissions and the change in the storage stock.

Also: `hours`, `ny_generation_mwh`, `ny_served_load_mwh`, `import_<partner>_mwh` and `export_<partner>_mwh`,
`import_co2_rates` (the rates of fixed-price imports, `<neighbor>=<t/MWh>`, or "none"), `import_without_co2_rate_mwh`
(the fixed-price imports without one), `upstream` (the factors, kg CO2 and CH4 per MMBtu, or "none"),
`max_balance_residual_mw` and `max_storage_energy_residual_mwh`.

The emissions of a partner's imports are `missing` for the components that are not modeled, and the totals leave them
out. `ny_consumption_<c>_external_t` and its share are `missing` if no partner's are modeled.
"""
function co2_summary(res)
    total(a) = sum(a; init=0.0)
    row = Pair{String, Any}["hours" => length(res.time), "ny_generation_mwh" => total(res.ny_generation_mw),
                            "ny_served_load_mwh" => total(res.served_load_mw)]
    for (k, p) in enumerate(res.partners)
        push!(row, "import_$(p)_mwh" => total(res.import_mw[:, k]), "export_$(p)_mwh" => total(res.export_mw[:, k]))
    end
    push!(row, "import_co2_rates" => _rates_text(res), "import_without_co2_rate_mwh" => _import_without_rate(res),
          "upstream" => _upstream_text(res.upstream))
    for c in COMPONENTS
        r = res.by_component[c]
        ri = Dict(o => i for (i, o) in enumerate(r.origins))
        push!(row, "ny_production_$(c)_t" => total(r.ny_production_t))
        for (j, zn) in enumerate(res.regions_outside)
            push!(row, "production_$(c)_$(zn)_t" => total(r.region_production_t[:, j]))
        end
        for (k, p) in enumerate(res.partners)
            push!(row, "imported_$(c)_$(p)_t" => _origin_value(res, c, p, total(r.imported_co2_t[:, k])))
        end
        consumption = vec(sum(r.consumption_co2_t; dims=1))
        external = _external(res, c, r.origins, consumption)
        push!(row, "ny_consumption_$(c)_t" => total(consumption))
        for (i, o) in enumerate(r.origins)
            push!(row, "ny_consumption_$(c)_from_$(o)_t" => _origin_value(res, c, o, consumption[i]))
        end
        push!(row, "ny_consumption_$(c)_external_t" => external,
              "ny_consumption_$(c)_external_share" => _share(external, total(consumption)))
        push!(row, "ny_$(c)_exported_t" => total(r.export_co2_t[:, :, ri[NY_ORIGIN]]))
        for (k, p) in enumerate(res.partners)
            push!(row, "exported_$(c)_to_$(p)_t" => total(r.export_co2_t[:, k, :]))
        end
        start_stock = vec(sum(r.storage_initial_co2_t; dims=1))
        end_stock = isempty(r.storage_co2_t) ? zeros(length(r.origins)) : vec(sum(r.storage_co2_t[end, :, :]; dims=1))
        push!(row, "storage_$(c)_start_t" => total(start_stock), "storage_$(c)_end_t" => total(end_stock))
        for (i, o) in enumerate(r.origins)
            push!(row, "storage_$(c)_change_from_$(o)_t" => _origin_value(res, c, o, end_stock[i] - start_stock[i]))
        end
        push!(row, "excess_$(c)_t" => total(r.excess_co2_t), "unattributed_$(c)_t" => total(r.unattributed_co2_t))
        push!(row, "conservation_residual_$(c)_t" =>
                   total(r.ny_production_t) + total(r.imported_co2_t) - total(consumption) - total(r.export_co2_t) -
                   total(r.excess_co2_t) - total(r.unattributed_co2_t) - (total(end_stock) - total(start_stock)))
    end
    push!(row, "max_balance_residual_mw" => res.checks.balance_residual_mw,
          "max_storage_energy_residual_mwh" => res.checks.storage_energy_residual_mwh)
    return DataFrame([k => [v] for (k, v) in row])
end

"""
    co2_hourly(res) -> DataFrame

One row per hour of [`regional_co2_results`](@ref)'s result `res`: `DateTime`, `ny_served_load_mw`, each partner's
`ny_import_<partner>_mw` and `ny_export_<partner>_mw`, and for each component `c` in `res.components`, in tonnes of
its gas: `ny_intensity_<c>_t_per_mwh` (x(t)), `ny_consumption_<c>_t` and `ny_consumption_<c>_from_<origin>_t`, each
partner's `intensity_<c>_<partner>_t_per_mwh`, and `ny_storage_<c>_<type>_t`, each stock at the end of the hour. The
emissions of a partner's imports are `missing` for the components that are not modeled.
"""
function co2_hourly(res)
    cols = Pair{String, Any}["DateTime" => res.time, "ny_served_load_mw" => res.served_load_mw]
    for (k, p) in enumerate(res.partners)
        push!(cols, "ny_import_$(p)_mw" => res.import_mw[:, k], "ny_export_$(p)_mw" => res.export_mw[:, k])
    end
    for c in res.components
        r = res.by_component[c]
        push!(cols, "ny_intensity_$(c)_t_per_mwh" => vec(sum(r.intensity; dims=2)),
              "ny_consumption_$(c)_t" => vec(sum(r.consumption_co2_t; dims=2)))
        for (i, o) in enumerate(r.origins)
            push!(cols, "ny_consumption_$(c)_from_$(o)_t" => _origin_value.(Ref(res), c, o, r.consumption_co2_t[:, i]))
        end
        for (k, p) in enumerate(res.partners)
            push!(cols, "intensity_$(c)_$(p)_t_per_mwh" => _origin_value.(Ref(res), c, p, r.partner_intensity[:, k]))
        end
        for (k, st) in enumerate(res.storage_types)
            push!(cols, "ny_storage_$(c)_$(st)_t" => vec(sum(r.storage_co2_t[:, k, :]; dims=2)))
        end
    end
    return DataFrame(cols)
end

"""
    co2_accounting(res; conventions=DEFAULT_CONVENTIONS) -> DataFrame

Add up New York's emissions over a run under each of several accounting conventions, in tonnes of CO2e.

The conventions differ in whose emissions count (New York's units, or New York's consumption with its imports), in
the time horizon of the warming potentials of CH4 and N2O, and in whether biogenic CO2 and upstream emissions count.

# Arguments
- `res`: the result of [`regional_co2_results`](@ref).
- `conventions`: a vector of [`Convention`](@ref)s. The default has six:

| Name | Whose emissions | CH4 and N2O | Biogenic CO2 | Upstream |
|:---|:---|:---|:---|:---|
| `study` | consumption | 100-year potentials | yes | no |
| `clcpa_2026` | consumption | 100-year potentials | no | no |
| `clcpa_2019` | consumption | 20-year potentials | yes | yes |
| `clcpa_2019_net` | consumption | 20-year potentials | no | yes |
| `co2_stack` | consumption | not counted | no | no |
| `source_based` | New York's units | not counted | no | no |

`study` is this project's own convention. The CLCPA is New York's Climate Leadership and Community Protection Act:
`clcpa_2019` follows the 2019 act and `clcpa_2026` the act as amended in 2026. Upstream emissions count only if
`regional_co2_results` was given upstream factors.

# Returns
A DataFrame with one row per convention:
- `convention`, `scope`, `gwp_horizon`, `biogenic_co2`, `upstream`, `ch4_n2o`: the convention;
- `upstream_factors`: the upstream factors of `res`, as `<fuel>=<kg CO2>,<kg CH4>` per MMBtu, or `"none"`;
- `import_co2_rates` and `import_without_co2_rate_mwh`: the rates used for fixed-price imports, and the MWh of those
  without a rate, whose emissions the totals leave out;
- `co2e_t`: the convention's total (t CO2e): New York's production with scope `"production"`, its consumption with
  `"consumption"`;
- `external_co2e_t` (t CO2e): the part from partners (0 with scope `"production"`), and `external_share`, its
  fraction of `co2e_t`;
- `ny_production_co2e_t`, `ny_consumption_co2e_t` and `ny_consumption_co2e_from_<origin>_t` (t CO2e): New York's
  production and its consumption, in total and by origin, under the convention's weights whatever its scope. A partner
  whose emissions are not modeled is `missing`, as is `external_co2e_t` when that holds for every partner.

The weights are 1 on fossil CO2, 1 or 0 on biogenic and upstream CO2, and the warming potential or 0 on CH4 and N2O
(IPCC AR5: CH4 84 and N2O 264 over 20 years, 28 and 265 over 100).

# Example
```julia
res = ACORN.regional_co2_results("runs/test_run/output/historical/1983")
acc = ACORN.co2_accounting(res)
acc[acc.convention .== "study", [:co2e_t, :external_share]]
```
"""
function co2_accounting(res; conventions::AbstractVector{Convention}=DEFAULT_CONVENTIONS)
    names_ = [c.name for c in conventions]
    length(unique(names_)) == length(names_) || throw(ArgumentError("conventions need distinct names"))
    origins = res.by_component["fossil_co2"].origins
    rows = map(conventions) do conv
        w = component_weights(conv)
        production = sum(w[c] * sum(res.by_component[c].ny_production_t) for c in COMPONENTS)
        consumption = sum(w[c] .* vec(sum(res.by_component[c].consumption_co2_t; dims=1)) for c in COMPONENTS)
        total = conv.scope == "production" ? production : sum(consumption)
        # Every convention counts fossil CO2, so a partner is modeled if its fossil CO2 is
        external = conv.scope == "production" ? 0.0 : _external(res, "fossil_co2", origins, consumption)
        row = Pair{String, Any}["convention" => conv.name, "scope" => conv.scope, "gwp_horizon" => conv.gwp_horizon,
                                "biogenic_co2" => conv.biogenic_co2, "upstream" => conv.upstream,
                                "ch4_n2o" => conv.ch4_n2o, "upstream_factors" => _upstream_text(res.upstream),
                                "import_co2_rates" => _rates_text(res),
                                "import_without_co2_rate_mwh" => _import_without_rate(res),
                                "co2e_t" => total, "external_co2e_t" => external,
                                "external_share" => _share(external, total),
                                "ny_production_co2e_t" => production, "ny_consumption_co2e_t" => sum(consumption)]
        for (i, o) in enumerate(origins)
            push!(row, "ny_consumption_co2e_from_$(o)_t" => _origin_value(res, "fossil_co2", o, consumption[i]))
        end
        DataFrame([k => [v] for (k, v) in row])
    end
    return reduce(vcat, rows)
end
