# Compares two runs of the same hours, or two batches of runs: the totals of ACORN.run_totals, and each interface's
# limits and the hours at each limit (ACORN.compare_results). From the repository root:
#
#     julia --project=. scripts/compare_results.jl [--out <file.csv>] <results a> <results b>
#
# Each argument is a year folder (one that holds zonal.nc) or a folder with year folders anywhere below it, such as a
# batch's. For two batches, the script compares the year folders that both have at the same path. If any year folder in
# a batch has a DONE file, the script leaves out that batch's folders without one, which are unfinished. It prints each
# quantity averaged over the pairs of year folders in which either run has it. With --out, it writes a row for each year
# folder, quantity and item.
# docs/analysis.md describes the table.
import ACORN
import CSV
using DataFrames
using Printf

const USAGE = "usage: julia --project=. scripts/compare_results.jl [--out <file.csv>] <results a> <results b>"

function parse_args(args)
    out, dirs = nothing, String[]
    i = 1
    while i <= length(args)
        if args[i] == "--out"
            i < length(args) || error("--out needs a file name\n$USAGE")
            out = args[i + 1]
            i += 2
        elseif startswith(args[i], "--")
            error("unknown option $(args[i])\n$USAGE")
        else
            push!(dirs, args[i])
            i += 1
        end
    end
    length(dirs) == 2 || error(USAGE)
    foreach(d -> isdir(d) || error("$d is not a folder"), dirs)
    return out, dirs[1], dirs[2]
end

# The year folders below `root`, as paths within it ("." for root itself)
function year_folders(root)
    found = [(relpath(d, root), "DONE" in files) for (d, _, files) in walkdir(root) if "zonal.nc" in files]
    marked = any(last, found)
    return Set(path for (path, done) in found if done || !marked)
end

out, a, b = parse_args(ARGS)
in_a, in_b = year_folders(a), year_folders(b)
runs = sort!(collect(intersect(in_a, in_b)))
isempty(runs) && error("$a and $b have no year folder in common")
length(runs) == length(in_a) == length(in_b) ||
    println("year folders without a match: ", length(in_a) - length(runs), " in a, ",
            length(in_b) - length(runs), " in b")
table = reduce(vcat, map(runs) do run
    insertcols!(ACORN.compare_results(joinpath(a, run), joinpath(b, run)), 1, :run => run)
end)
out === nothing || CSV.write(out, table)

# Averages over the pairs in which either run has the item; a NaN in one of them makes the average NaN
average(v) = sum(v) / length(v)
means = combine(groupby(table, [:quantity, :item]; sort=false), [:a, :b] .=> average .=> [:a, :b])
number(v) = abs(v) < 10 && !isinteger(v) ? @sprintf("%.3f", v) : @sprintf("%.1f", v)       # shares need the decimals
println(length(runs), length(runs) == 1 ? " pair of year folders" : " pairs of year folders, averaged")
for g in groupby(means, :quantity; sort=false)
    @printf("\n%-42s %14s %14s %14s\n", first(g.quantity), "a", "b", "change")
    for r in eachrow(g)
        r.a == 0 == r.b && continue
        println("  ", rpad(r.item, 40), join(" " .* lpad.(number.((r.a, r.b, r.b - r.a)), 14)))
    end
end
