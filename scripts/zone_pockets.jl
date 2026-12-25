# Prints the groups of New York's zones that transmission limits cut off from each other, for one or more runs
# (ACORN.zone_pockets): the most common ways the zones split, and each pocket's hours importing and exporting, over the
# run and while New York sheds load. From the repository root:
#
#     julia --project=. scripts/zone_pockets.jl [--run <run folder>] [--out <file.csv>] [<label>=]<year folder> [...]
#
# --run names the run's folder, which holds config/, for all the year folders; runs without price_duals need it. With --out, the script
# writes a row for each run, hour and pocket. docs/analysis.md describes the table.
import ACORN
import CSV
using DataFrames
using Printf

const USAGE = "usage: julia --project=. scripts/zone_pockets.jl [--run <run folder>] [--out <file.csv>] " *
              "[<label>=]<year folder> [...]"

function parse_args(args)
    options, runs = Dict{String, String}(), Pair{String, String}[]
    i = 1
    while i <= length(args)
        if args[i] in ("--run", "--out")
            i < length(args) || error("$(args[i]) needs a value\n$USAGE")
            options[args[i]] = args[i + 1]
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
    return options, runs
end

options, runs = parse_args(ARGS)
hourly = DataFrame[]
for (label, dir) in runs
    pockets = ACORN.zone_pockets(dir; run_dir=get(options, "--run", nothing))
    push!(hourly, insertcols(pockets, 1, :run => label))
    println("\n$label: New York's zones split in $(length(unique(pockets.time))) hours")
    isempty(pockets) && continue
    splits = combine(groupby(pockets, :time), :zones => (z -> join(z, " | ")) => :split)
    counts = sort!(combine(groupby(splits, :split), nrow => :hours), :hours; rev=true)
    println("  Most common splits (hours):")
    foreach(r -> @printf("  %6d  %s\n", r.hours, r.split), eachrow(first(counts, 8)))
    println("  Pockets:")
    println("   hours  while shedding  mean net import (MW)  zones")
    for r in eachrow(ACORN.zone_pocket_summary(pockets))
        @printf("  %6d  %14d  %20.0f  %s, %s\n", r.hours, r.shedding_hours, r.mean_net_import_mw, r.zones, r.direction)
    end
end
haskey(options, "--out") && CSV.write(options["--out"], reduce(vcat, hourly))
