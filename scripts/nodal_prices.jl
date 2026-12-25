# Writes the hourly price at each bus, nodal_prices.csv, beside zonal.nc in each year folder (ACORN.nodal_prices), and
# prints the mean over the hours of each zone's lowest and highest bus price. From the repository root:
#
#     julia --project=. scripts/nodal_prices.jl [--base-power <MVA>] <year folder> [<year folder> ...]
#
# The runs need price_duals true and results_detail "full". --base-power is the runs' base_power option, 100 by
# default. docs/analysis.md describes the file.
import ACORN
import CSV
using DataFrames
using Printf

const USAGE = "usage: julia --project=. scripts/nodal_prices.jl [--base-power <MVA>] <year folder> [<year folder> ...]"

function parse_args(args)
    base_power, dirs = 100.0, String[]
    i = 1
    while i <= length(args)
        if args[i] == "--base-power"
            i < length(args) || error("--base-power needs a value\n$USAGE")
            base_power = something(tryparse(Float64, args[i + 1]), NaN)
            base_power > 0 || error("--base-power must be a positive number, not $(args[i + 1])\n$USAGE")
            i += 2
        elseif startswith(args[i], "--")
            error("unknown option $(args[i])\n$USAGE")
        else
            push!(dirs, args[i])
            i += 1
        end
    end
    isempty(dirs) && error(USAGE)
    return base_power, dirs
end

base_power, dirs = parse_args(ARGS)
for dir in dirs
    prices = ACORN.nodal_prices(dir; base_power)
    prices.lmp .= round.(prices.lmp; digits=3)
    file = joinpath(dir, "nodal_prices.csv")
    CSV.write(file, prices)
    println("\n$file")
    range = combine(groupby(prices, [:DateTime, :zone]), :lmp => minimum => :low, :lmp => maximum => :high)
    means = sort!(combine(groupby(range, :zone), [:low, :high] .=> (v -> sum(v) / length(v)) .=> [:low, :high]), :zone)
    println("zone       lowest bus  highest bus   (mean price, \$/MWh)")
    foreach(r -> @printf("%-10s %10.2f  %11.2f\n", r.zone, r.low, r.high), eachrow(means))
end
