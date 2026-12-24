# Compares the hydrogen that electrolysis of New York's curtailed wind and solar energy could make with the hydrogen
# New York's units burned, from a results folder's zonal.nc, by zone and statewide, by month and for the year
# (hydrogen_balance). scripts/hydrogen_balance.jl writes the table as hydrogen_balance.csv (docs/analysis.md).

const LB_PER_KG = 2.20462262

"""Hydrogen's higher heating value, 61,013 Btu/lb (U.S. DOE Alternative Fuels Data Center, fuel properties), in
MMBtu per kg."""
const HYDROGEN_HHV_MMBTU_PER_KG = 61_013 * LB_PER_KG / 1e6

"""Hydrogen's lower heating value, 51,585 Btu/lb (the same source), in MMBtu per kg."""
const HYDROGEN_LHV_MMBTU_PER_KG = 51_585 * LB_PER_KG / 1e6

"""Electricity a PEM (proton exchange membrane) electrolysis system uses per kg of hydrogen, 55 kWh/kg: the 2022 status
in the U.S. Department of Energy's technical targets for PEM electrolysis (the 2026 target is 51 kWh/kg and the
ultimate target 46)."""
const ELECTROLYSIS_KWH_PER_KG = 55.0

"""The curtailable types whose curtailed energy `hydrogen_balance` counts by default: wind and utility-scale solar."""
const HYDROGEN_SOURCE_TYPES = ("wind_onshore", "wind_offshore", "solar_upv")

# New York's curtailable types, whose curtailed_mw in zonal.nc is not NaN (docs/zonal.md); the neighbors' wind and
# solar types are not in New York's zones
const CURTAILABLE_TYPES = ("hydro", "wind_onshore", "wind_offshore", "solar_upv")

const HYDROGEN_PERIODS = vcat(Dates.monthabbr.(1:12), "year")

# fuel_mmbtu is at the higher heating value if heat_rate_basis gives the basis of the units' heat rates: "hhv" takes
# them as higher heating value rates, and "lhv" converts them from the lower heating value
# (src/model/heat_rate_basis.jl). The default mmbtu_per_kg counts hydrogen at its higher heating value to match.
"""
    hydrogen_balance(dir; kwh_per_kg=ELECTROLYSIS_KWH_PER_KG, mmbtu_per_kg=HYDROGEN_HHV_MMBTU_PER_KG,
                     types=HYDROGEN_SOURCE_TYPES, electrolyzer_mw=nothing) -> DataFrame

Compare the hydrogen that New York's curtailed wind and solar energy could make by electrolysis with the hydrogen
its units burned.

It answers whether a run's surplus energy could supply its own hydrogen units, by month and for the year. Each
New York zone is counted on its own, and New York as a whole (`"NY"`) as if hydrogen made in one zone could be used in
any other without cost or loss. It reads `zonal.nc` in `dir`.

# Arguments
- `dir`: a year's results folder.
- `kwh_per_kg`: the electricity an electrolyzer uses per kg of hydrogen. The default is 55 kWh/kg, the U.S.
  Department of Energy's 2022 status for electrolysis with a proton exchange membrane (PEM).
- `mmbtu_per_kg`: the energy in a kg of hydrogen. The default is the higher heating value, 0.1345 MMBtu/kg.
  Use `ACORN.HYDROGEN_LHV_MMBTU_PER_KG`, the lower heating value, for a run made with `heat_rate_basis: "hhv"` whose
  hydrogen heat rates are in fact lower heating value rates.
- `types`: the generation types whose curtailed energy counts. The default is wind and utility-scale solar; large
  hydro (`"hydro"`) can be added.
- `electrolyzer_mw`: electrolyzer capacity by zone, a dictionary from zone to MW; a zone it leaves out has none.
  Without it, every curtailed MWh counts.

# Returns
A DataFrame with one row per pool (each zone, then `"NY"`) and period (`"Jan"` to `"Dec"`, then `"year"`). A month
the run did not simulate has rows of 0. The columns are:
- `pool`, `period`;
- `curtailed_mwh`: the curtailed energy of `types`;
- `electrolysis_mwh`: the part electrolysis uses;
- `electrolysis_peak_mw`: its largest hourly value. Without `electrolyzer_mw`, this is the capacity that would use
  every curtailed MWh of the period;
- `production_mmbtu`: the hydrogen made;
- `use_mmbtu`: the hydrogen the units burned. It is 0 in a run with `hydrogen_fuel: "rng"`, where the hydrogen units
  burn renewable natural gas;
- `shortfall_no_storage_mmbtu`, `surplus_no_storage_mmbtu`: use beyond production, and production beyond use,
  summed hour by hour, as if no hydrogen could be stored;
- `shortfall_with_storage_mmbtu`, `surplus_with_storage_mmbtu`: the same from the period's totals, as if hydrogen
  could be stored without loss within the period.

The shortfall is the hydrogen to buy, and the surplus what is left for other uses. New York's `electrolysis_peak_mw`
is the largest hourly sum over its zones, which is less than the zones' peaks added together when they fall in
different hours.

# Example
```julia
h = ACORN.hydrogen_balance("runs/test_run/output/historical/1983")
h[(h.pool .== "NY") .& (h.period .== "year"), [:production_mmbtu, :use_mmbtu, :shortfall_with_storage_mmbtu]]
```
"""
function hydrogen_balance(dir::AbstractString; kwh_per_kg::Real=ELECTROLYSIS_KWH_PER_KG,
                          mmbtu_per_kg::Real=HYDROGEN_HHV_MMBTU_PER_KG, types=HYDROGEN_SOURCE_TYPES,
                          electrolyzer_mw::Union{Nothing, AbstractDict}=nothing)
    kwh_per_kg > 0 || error("kwh_per_kg must be above 0, not $kwh_per_kg")
    mmbtu_per_kg > 0 || error("mmbtu_per_kg must be above 0, not $mmbtu_per_kg")
    types = String.(collect(types))
    bad = setdiff(types, CURTAILABLE_TYPES)
    isempty(bad) || error("types $(join(bad, ", ")) have no curtailment; choose from $(join(CURTAILABLE_TYPES, ", "))")
    path = joinpath(dir, "zonal.nc")
    z = NCDatasets.NCDataset(path) do ds
        (; time=collect(ds["time"][:]), zones=String.(ds["zone"][:]), in_ny=ds["zone_in_new_york"][:] .== 1,
         types=String.(ds["type"][:]), fuels=String.(ds["fuel"][:]), curtailed=_zonal_array(ds, "curtailed_mw"),
         fuel=_zonal_array(ds, "fuel_mmbtu"))
    end
    ny = findall(z.in_ny)
    isempty(ny) && error("$path has no zone with zone_in_new_york 1")
    if electrolyzer_mw !== nothing
        unknown = setdiff(String.(collect(keys(electrolyzer_mw))), z.zones[ny])
        isempty(unknown) || error("electrolyzer_mw names $(join(unknown, ", ")), which are not New York zones in $path")
        all(v -> v >= 0, values(electrolyzer_mw)) || error("electrolyzer_mw must not be negative")
    end

    # Hourly curtailment of the chosen types, electrolysis, production and use, hours × New York's zones
    ti = [findfirst(==(t), z.types) for t in types]
    present = filter(!isnothing, ti)
    curtailed = isempty(present) ? zeros(length(z.time), length(ny)) :
                dropdims(sum(z.curtailed[:, ny, present]; dims=3); dims=3)
    any(isnan, curtailed) && error("$path: curtailed_mw has NaN values for $(join(types, ", "))")
    cap = electrolyzer_mw === nothing ? fill(Inf, length(ny)) :
          [Float64(get(electrolyzer_mw, zone, 0.0)) for zone in z.zones[ny]]
    # Rounding can leave curtailment a little below 0 (hydro's, by about 1e-11 MW)
    electrolysis = clamp.(curtailed, 0.0, permutedims(cap))
    production = electrolysis .* (1000 / kwh_per_kg * mmbtu_per_kg)
    hi = findfirst(==("hydrogen"), z.fuels)
    use = hi === nothing ? zeros(size(production)) : z.fuel[:, ny, hi]
    any(isnan, use) && error("$path: fuel_mmbtu has NaN values for hydrogen")

    pools = vcat(z.zones[ny], "NY")
    column(a, j) = j <= length(ny) ? a[:, j] : vec(sum(a; dims=2))
    month = Dates.month.(z.time)
    out = DataFrame(pool=String[], period=String[], curtailed_mwh=Float64[], electrolysis_mwh=Float64[],
                    electrolysis_peak_mw=Float64[], production_mmbtu=Float64[], use_mmbtu=Float64[],
                    shortfall_no_storage_mmbtu=Float64[], surplus_no_storage_mmbtu=Float64[],
                    shortfall_with_storage_mmbtu=Float64[], surplus_with_storage_mmbtu=Float64[])
    for (j, pool) in enumerate(pools)
        c, e, p, u = column(curtailed, j), column(electrolysis, j), column(production, j), column(use, j)
        for (k, period) in enumerate(HYDROGEN_PERIODS)
            h = period == "year" ? eachindex(month) : findall(==(k), month)
            net = sum(p[h]; init=0.0) - sum(u[h]; init=0.0)
            push!(out, (pool, period, sum(c[h]; init=0.0), sum(e[h]; init=0.0), maximum(e[h]; init=0.0),
                        sum(p[h]; init=0.0),
                        sum(u[h]; init=0.0), sum(max.(u[h] .- p[h], 0); init=0.0),
                        sum(max.(p[h] .- u[h], 0); init=0.0), max(-net, 0.0), max(net, 0.0)))
        end
    end
    return out
end
