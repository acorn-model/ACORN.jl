# Writes a run folder from a configuration file, and checks it:
#
#     julia --project=. scripts/new_run.jl <configuration file>
#
#     cp runs/example.toml my_run.toml          # then change what you need in my_run.toml
#     julia --project=. scripts/new_run.jl my_run.toml
#     julia --project=. scripts/run.jl runs/my_run
#
# runs/example.toml is a configuration file with every option. The script copies the tables of the run it starts from to
# runs/<name>/config and writes runs/<name>/simulation.json. Change the file and run the script again at any time: it
# writes simulation.json anew and leaves the tables as they are.
import ACORN

usage() = join((l[3:end] for l in Iterators.takewhile(startswith("#"), eachline(@__FILE__)) if length(l) > 2), "\n")

function main(args)
    if isempty(args) || "--help" in args
        println(usage())
        return
    end
    length(args) == 1 || error("give one configuration file\n\n$(usage())")
    run_dir = ACORN.new_run(only(args))
    ACORN.check_run(run_dir)
    println("Run it with: julia --project=. scripts/run.jl $(run_dir)")
end

if abspath(PROGRAM_FILE) == @__FILE__
    try
        main(ARGS)
    catch e
        println(stderr, "ERROR: ", sprint(showerror, e))
        exit(1)
    end
end
