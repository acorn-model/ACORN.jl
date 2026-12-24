# thermal_derating "ambient" and "both": each thermal unit's capacity in each hour, from its summer and winter ratings and
# the hour's temperature.

"""The columns of the unit tables that hold a unit's ratings (MW)."""
const RATING_COLUMNS = ("summer_mw", "winter_mw")

"""
    unit_ratings(units; thermal, nuclear, hydrogen, neighbor_thermal=nothing)

The summer and winter ratings of each unit of `units` (from `derating_units`) as shares of its capacity in the unit
tables (`Pmax`, `pmax` in `hydrogen_config.csv`): a table with `unit`, `summer` and `winter`, in the order of `units`.
The tables give the ratings in MW (`summer_mw` and `winter_mw`). Stops if a table lacks a column, or if a rating is
missing, is 0 or less, or is above the unit's capacity.
"""
function unit_ratings(units::DataFrame; thermal, nuclear, hydrogen, neighbor_thermal=nothing)
    found = Dict{String, NTuple{2, Float64}}()
    bad = String[]
    function add!(table, file, name, pmax)
        nrow(table) == 0 && return
        lacking = setdiff(RATING_COLUMNS, names(table))
        isempty(lacking) || error("thermal_derating \"ambient\" or \"both\" needs the column " *
                                  "$(join(lacking, " and ")) in $(file)")
        for r in eachrow(table)
            cap, summer, winter = r[pmax], r.summer_mw, r.winter_mw
            ok(x) = !ismissing(x) && 0 < x <= cap * (1 + 1e-6)
            ok(summer) && ok(winter) || (push!(bad, "$(r[name]) ($(file))"); continue)
            found[string(r[name])] = (min(summer / cap, 1.0), min(winter / cap, 1.0))
        end
    end
    add!(thermal, "thermal_config.csv", :Name, :Pmax)
    add!(nuclear, "nuclear_config.csv", :Name, :Pmax)
    add!(hydrogen, "hydrogen_config.csv", :name, :pmax)
    neighbor_thermal === nothing || add!(neighbor_thermal, "the neighbors' thermal_config.csv", :Name, :Pmax)
    isempty(bad) || error("thermal_derating \"ambient\" or \"both\": summer_mw and winter_mw must be above 0 and at " *
                          "most the unit's capacity; they are not for $(join(bad, ", "))")
    absent = [u for u in units.unit if !haskey(found, u)]
    isempty(absent) || error("thermal_derating \"ambient\" or \"both\": no ratings for $(join(absent, ", "))")
    return DataFrame(unit=units.unit, summer=[found[u][1] for u in units.unit],
                     winter=[found[u][2] for u in units.unit])
end

"""
    check_rating_temperatures(points, columns)

`config/gen/rating_temperatures.csv`: the temperatures (°C) at which the units' ratings hold, `summer_c` and `winter_c`,
for each zone or region of `columns` (its column `region`). Returns a Dict from each region to its two temperatures.
Stops if a region is missing or repeated, if its summer temperature is not above its winter temperature, or if either is
outside -60 to 60 °C.
"""
function check_rating_temperatures(points::DataFrame, columns)
    lacking = setdiff(("region", "summer_c", "winter_c"), names(points))
    isempty(lacking) || error("rating_temperatures.csv lacks the column $(join(lacking, " and "))")
    regions = string.(points.region)
    allunique(regions) || error("rating_temperatures.csv gives a region more than once")
    absent = sort(setdiff(unique(columns), regions))
    isempty(absent) || error("rating_temperatures.csv has no row for $(join(absent, ", "))")
    out = Dict(string(r.region) => (summer=Float64(r.summer_c), winter=Float64(r.winter_c)) for r in eachrow(points))
    for (region, t) in out
        -60 <= t.winter < t.summer <= 60 ||
            error("rating_temperatures.csv: $(region)'s summer temperature ($(t.summer) °C) must be above its winter " *
                  "temperature ($(t.winter) °C), both from -60 to 60")
    end
    return out
end

"""
    rated_share(temperature, summer, winter, at)

A unit's capacity at `temperature` (°C), as a share of its capacity in the unit tables. `summer` and `winter` are its
ratings as shares, and `at.summer` and `at.winter` are the temperatures at which they hold. At and below the winter
temperature, capacity is the winter rating. Above it, capacity follows the straight line through both ratings. Past the
summer temperature a falling line continues, but not below 0; if the summer rating is the higher one, capacity stays at
the summer rating.
"""
function rated_share(temperature::Real, summer::Real, winter::Real, at)
    x = max(0.0, (temperature - at.winter) / (at.summer - at.winter))
    summer > winter && (x = min(x, 1.0))
    return max(0.0, winter + (summer - winter) * x)
end

"""
    rated_shares(units, ratings, at, temperature)

`rated_share` for each hour (the rows of `temperature`, a table with a column for each of `units.column`) and each unit
of `units` (from `derating_units`), with its `ratings` (from `unit_ratings`) and its zone's or region's rating
temperatures (`at`, from `check_rating_temperatures`).
"""
function rated_shares(units::DataFrame, ratings::DataFrame, at, temperature::DataFrame)
    ratings.unit == units.unit || error("the ratings are not in the order of the units")
    absent = setdiff(unique(units.column), names(temperature))
    isempty(absent) || error("the temperature series has no column for $(join(sort(absent), ", "))")
    out = Matrix{Float64}(undef, nrow(temperature), nrow(units))
    for (j, u) in enumerate(eachrow(units))
        out[:, j] .= rated_share.(temperature[!, u.column], ratings.summer[j], ratings.winter[j], Ref(at[u.column]))
    end
    return out
end
