# Summarizes each zone's prices without the hours in which a penalty may set them, by month and for the year
# (ACORN.price_summary). Writes price_summary.csv into each year folder, with --hours also penalty_hours.csv (one row
# per hour, ACORN.penalty_hours), and prints, for each year folder, the year's flagged hours and New York's
# load-weighted price without them, over all hours, and capped. From the repository root:
#
#     julia --project=. scripts/price_summary.jl [--threshold <$/MWh>] [--cap <$/MWh | none>]
#         [--exclude-reserve-shortfall] [--hours] <year folder> [...]
#
# Each year folder holds zonal.nc from a run made with price_duals. --threshold is the price above which an hour is
# flagged (default 1000; inf flags by penalties alone); --cap is the price at which each zone's price is capped in
# capped_load_weighted_usd_per_mwh (default 1000; none leaves that column NaN); --exclude-reserve-shortfall leaves the
# hours with a reserve shortfall out of the prices too. docs/analysis.md describes both files.
import ACORN
import CSV

const USAGE = "usage: julia --project=. scripts/price_summary.jl [--threshold <\$/MWh>] [--cap <\$/MWh | none>] " *
              "[--exclude-reserve-shortfall] [--hours] <year folder> [...]"

function parse_args(args)
    kw, dirs, hours = Dict{Symbol, Any}(), String[], false
    value(i) = i < length(args) ? args[i + 1] : error("$(args[i]) needs a value\n$USAGE")
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--threshold"
            kw[:threshold] = parse(Float64, value(i))
            i += 2
        elseif a == "--cap"
            v = value(i)
            kw[:cap] = lowercase(v) == "none" ? nothing : parse(Float64, v)
            i += 2
        elseif a == "--exclude-reserve-shortfall"
            kw[:exclude_reserve_shortfall] = true
            i += 1
        elseif a == "--hours"
            hours = true
            i += 1
        elseif startswith(a, "--")
            error("unknown option $a\n$USAGE")
        else
            push!(dirs, a)
            i += 1
        end
    end
    isempty(dirs) && error(USAGE)
    return kw, dirs, hours
end

kw, dirs, hours = parse_args(ARGS)
for dir in dirs
    out = ACORN.price_summary(dir; kw...)
    CSV.write(joinpath(dir, "price_summary.csv"), out)
    if hours
        h = ACORN.penalty_hours(dir; threshold=get(kw, :threshold, ACORN.PRICE_THRESHOLD_USD_PER_MWH))
        CSV.write(joinpath(dir, "penalty_hours.csv"), h)
    end
    ny = only(filter(r -> r.zone == "NY" && r.period == "year", out))
    println(dir, ": ", ny.flagged_hours, " of ", ny.hours, " hours flagged; New York's load-weighted price ",
            round(ny.load_weighted_usd_per_mwh; digits=2), " \$/MWh without them, ",
            round(ny.raw_load_weighted_usd_per_mwh; digits=2), " with all hours as written and ",
            round(ny.capped_load_weighted_usd_per_mwh; digits=2), " capped")
end
