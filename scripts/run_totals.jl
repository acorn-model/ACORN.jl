# Prints the totals of one or more runs side by side: load shed, trade, generation, CO2, curtailment, and the
# solver's results and run time (ACORN.run_totals). From the repository root:
#
#     julia --project=. scripts/run_totals.jl [--out <file.csv>] [<label>=]<year folder> [...]
#
# Each year folder holds zonal.nc. A run's label heads its column; without one, the column has the folder's path. With
# --out, the script also writes the table. docs/analysis.md describes the quantities.
import ACORN
import CSV
using DataFrames
using Printf

const USAGE = "usage: julia --project=. scripts/run_totals.jl [--out <file.csv>] [<label>=]<year folder> [...]"

function parse_args(args)
    out, runs = nothing, Pair{String, String}[]
    i = 1
    while i <= length(args)
        if args[i] == "--out"
            i < length(args) || error("--out needs a file name\n$USAGE")
            out = args[i + 1]
            i += 2
        elseif startswith(args[i], "--")
            error("unknown option $(args[i])\n$USAGE")
        else
            parts = split(args[i], "="; limit=2)
            push!(runs, String(first(parts)) => String(last(parts)))
            i += 1
        end
    end
    isempty(runs) && error(USAGE)
    return out, runs
end

out, runs = parse_args(ARGS)
table = ACORN.run_totals(runs...)
out === nothing || CSV.write(out, table)

labels = first.(runs)
width = maximum(length, labels; init=14)
number(v) = abs(v) < 10 && !isinteger(v) ? @sprintf("%.3f", v) : @sprintf("%.1f", v)
for g in groupby(table, :quantity; sort=false)
    println("\n", rpad(first(g.quantity), 32), join(lpad.(labels, width), "  "))
    for r in eachrow(g)
        values = [r[label] for label in labels]
        all(iszero, values) || println("  ", rpad(r.item, 30), join(lpad.(number.(values), width), "  "))
    end
end
