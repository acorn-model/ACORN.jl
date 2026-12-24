# Computes the hourly N-1-1-0 transmission security margin of New York City, or of other New York zones, by NYISO's
# method for the city (ACORN.transmission_security_margin). Writes security_margin.csv, the negative hours by
# season and for the year, into each year folder, and with --hourly the hourly margin as security_margin_hourly.csv;
# prints the year's row and the days with the lowest margin. With --nyiso, the files are security_margin_nyiso.csv and
# security_margin_nyiso_hourly.csv. From the repository root:
#
#     julia --project=. scripts/transmission_security_margin.jl [--zones <zone,...>] [--contingencies <csv>]
#         [--eford <summer,winter>] [--unavailable <summer,winter>] [--flexible-demand] [--nyiso] [--hourly]
#         [--days <n>] <year folder> [...]
#
# Each year folder holds zonal.nc, unit_summary.csv, ties.csv and, with neighbors "modeled", neighbor_ties.csv.
# --zones lists the zones of the locality (default J); --contingencies is a CSV of contingency pairs with columns name,
# import_limit_summer_mw, import_limit_winter_mw, lost_unit_summer_mw, lost_unit_winter_mw and lost_imports (Source or
# tie names separated by semicolons, or empty), in place of NYISO's pairs for New York City; --eford is the thermal
# units' forced outage rate in summer and winter (default 0.07,0.06); --unavailable is the thermal capacity unavailable
# as well, in MW (default 0,0); --flexible-demand takes the load after flexible demand moves it; --nyiso counts NYISO's
# fixed imports into the city instead of the run's and starts storage full each day, as NYISO does on its peak day
# (with the pairs for New York City only); --days is the number of days to print (default 5). docs/analysis.md
# describes the files.
import ACORN
import CSV

const USAGE = "usage: julia --project=. scripts/transmission_security_margin.jl [--zones <zone,...>] " *
              "[--contingencies <csv>] [--eford <summer,winter>] [--unavailable <summer,winter>] " *
              "[--flexible-demand] [--nyiso] [--hourly] [--days <n>] <year folder> [...]"

function seasonal(s, name)
    v = parse.(Float64, split(s, ","))
    length(v) == 2 || error("$name takes two values, summer and winter, separated by a comma\n$USAGE")
    return (summer=v[1], winter=v[2])
end

function read_contingencies(path)
    t = CSV.File(path; types=Dict(:name => String, :lost_imports => String))
    return [(name=r.name, import_limit_mw=(summer=r.import_limit_summer_mw, winter=r.import_limit_winter_mw),
             lost_unit_mw=(summer=r.lost_unit_summer_mw, winter=r.lost_unit_winter_mw),
             lost_imports=ismissing(r.lost_imports) ? String[] :
                          filter(!isempty, strip.(split(r.lost_imports, ";")))) for r in t]
end

function parse_args(args)
    kw, opts, dirs = Dict{Symbol, Any}(), Dict{Symbol, Any}(:hourly => false, :days => 5, :name => "security_margin"),
                     String[]
    value(i) = i < length(args) ? args[i + 1] : error("$(args[i]) needs a value\n$USAGE")
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--zones"
            kw[:zones] = split(value(i), ",")
            i += 2
        elseif a == "--contingencies"
            kw[:contingencies] = read_contingencies(value(i))
            i += 2
        elseif a == "--eford"
            kw[:eford] = seasonal(value(i), a)
            i += 2
        elseif a == "--unavailable"
            kw[:unavailable_mw] = seasonal(value(i), a)
            i += 2
        elseif a == "--flexible-demand"
            kw[:flexible_demand] = true
            i += 1
        elseif a == "--nyiso"
            kw[:imports], kw[:storage_start], opts[:name] = :fixed, :full, "security_margin_nyiso"
            i += 1
        elseif a == "--hourly"
            opts[:hourly] = true
            i += 1
        elseif a == "--days"
            opts[:days] = parse(Int, value(i))
            i += 2
        elseif startswith(a, "--")
            error("unknown option $a\n$USAGE")
        else
            push!(dirs, a)
            i += 1
        end
    end
    isempty(dirs) && error(USAGE)
    get(kw, :imports, :run) === :fixed && (haskey(kw, :contingencies) || haskey(kw, :zones)) &&
        error("--nyiso works with the pairs for New York City only, not with --zones or --contingencies\n$USAGE")
    return kw, opts, dirs
end

kw, opts, dirs = parse_args(ARGS)
for dir in dirs
    df = ACORN.transmission_security_margin(dir; kw...)
    summary = ACORN.security_margin_summary(df)
    CSV.write(joinpath(dir, opts[:name] * ".csv"), summary)
    opts[:hourly] && CSV.write(joinpath(dir, opts[:name] * "_hourly.csv"), df)
    year = only(filter(r -> r.period == "year", summary))
    println(dir, ": ", year.negative_hours, " negative hours (", year.negative_hours_no_storage, " without storage), ",
            round(year.deficit_mwh; digits=1), " MWh short; lowest margin ", round(year.min_margin_mw; digits=1),
            " MW at ", year.min_margin_time, " (", year.limiting_pair, ")")
    for d in eachrow(ACORN.security_margin_days(df; n=opts[:days]))
        println("  ", d.date, ": lowest ", round(d.min_margin_mw; digits=1), " MW (",
                round(d.min_margin_no_storage_mw; digits=1), " without storage), ", d.negative_hours,
                " negative hours, ", round(d.deficit_mwh; digits=1), " MWh")
    end
end
