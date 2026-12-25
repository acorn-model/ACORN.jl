# Prints the days on which each New York zone sheds load, for one or more runs, and the shedding hours that each pair
# of runs has in common (ACORN.shedding_events). From the repository root:
#
#     julia --project=. scripts/shedding_events.jl [--out <file.csv>] [<label>=]<year folder> [...]
#
# Each year folder holds zonal.nc. A run's label heads its column; without one, the column has the folder's path. With
# --out, the script writes a row for each run, zone and day. docs/analysis.md describes the table.
import ACORN
import CSV
using DataFrames
using Printf

const USAGE = "usage: julia --project=. scripts/shedding_events.jl [--out <file.csv>] [<label>=]<year folder> [...]"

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
    allunique(first.(runs)) || error("two runs have the same label\n$USAGE")
    return out, runs
end

out, runs = parse_args(ARGS)
events = reduce(vcat, [insertcols!(ACORN.shedding_events(dir), 1, :run => label) for (label, dir) in runs])
out === nothing || CSV.write(out, events)

if isempty(events)
    println("No New York zone sheds load")
else
    labels = first.(runs)
    width = maximum(length, labels; init=10)
    println("MWh shed by zone and day (New York's standard time)\n")
    println("zone  day    ", join(lpad.(labels, width), "  "))
    for g in groupby(sort(events, [:zone, :day]), [:zone, :day])
        mwh = Dict(zip(g.run, g.mwh))
        println(rpad(first(g.zone), 6), ACORN.Dates.format(first(g.day), "mm-dd"), "  ",
                join([lpad(@sprintf("%.1f", get(mwh, l, 0.0)), width) for l in labels], "  "))
    end
    println()
    show(stdout, events; allrows=true, allcols=true, eltypes=false, summary=false)
    println()
end

hours = [Set(s.time[s.shed .> ACORN.PENALTY_TOL_MW]) for s in ACORN._shed_hours.(last.(runs), nothing)]
for i in eachindex(runs), j in i+1:length(runs)
    println("Shedding hours: $(length(hours[i])) in $(first(runs[i])), $(length(hours[j])) in $(first(runs[j])), ",
            "$(length(intersect(hours[i], hours[j]))) in both")
end
