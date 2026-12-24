# Runs a run folder of ACORN:
#
#     julia --project=. scripts/run.jl <run folder> [years] [option=value ...] [flags]
#
#     julia --project=. scripts/run.jl runs/test_run 1983 solver=highs
#     julia --project=. scripts/run.jl runs/my_run 1983-1990 --jobs 4
#
# Years are single years or ranges (1983 1990-1995); without any, sim_years in the run's simulation.json is used.
# option=value replaces an option of simulation.json (docs/options.md) for this call.
#
# Flags:
#     --check          check the options and the input files, and stop there
#     --jobs N         run N years at a time (default 1)
#     --climate NAME   use the hourly series in time_series/NAME (default historical)
#     --series DIR     use the hourly series in DIR
#     --output DIR     write the results to DIR/<year> (default <run folder>/output/<climate>/<year>)
import ACORN
import JSON

const FLAGS = Dict("--jobs" => :jobs, "--climate" => :climate, "--series" => :series_dir, "--output" => :output_dir)

usage() = join((l[3:end] for l in Iterators.takewhile(startswith("#"), eachline(@__FILE__)) if length(l) > 2), "\n")

# A value is read as JSON where it is JSON (7, 0.5, true, {"ev": ...}) and as text otherwise (highs)
parse_value(text) = try
    JSON.parse(text)
catch
    String(text)
end

function parse_arguments(args)
    run_dir, check, years, keywords = nothing, false, Int[], Dict{Symbol, Any}()
    args = copy(args)
    while !isempty(args)
        a = popfirst!(args)
        if a == "--check"
            check = true
        elseif haskey(FLAGS, a)
            isempty(args) && error("$(a) needs a value")
            value = popfirst!(args)
            keywords[FLAGS[a]] = a == "--jobs" ? parse(Int, value) : value
        elseif startswith(a, "--")
            error("unknown flag $(a)\n\n$(usage())")
        elseif (m = match(r"^(\d{4})(?:-(\d{4}))?$", a)) !== nothing
            first_year, last_year = parse(Int, m[1]), parse(Int, something(m[2], m[1]))
            first_year <= last_year || error("the years $(a) are in the wrong order")
            append!(years, first_year:last_year)
        elseif occursin('=', a)
            key, value = split(a, '='; limit=2)
            keywords[Symbol(key)] = parse_value(value)
        elseif run_dir === nothing
            run_dir = a
        else
            error("\"$(a)\" is not a year, a range of years or option=value\n\n$(usage())")
        end
    end
    return run_dir, isempty(years) ? nothing : unique(years), check, keywords
end

function main(args)
    if isempty(args) || "--help" in args
        println(usage())
        return
    end
    run_dir, years, check, keywords = parse_arguments(args)
    run_dir === nothing && error("name a run folder, such as runs/test_run\n\n$(usage())")
    if check
        delete!(keywords, :jobs)
        delete!(keywords, :output_dir)
        ACORN.check_run(run_dir, years; keywords...)
    else
        ACORN.run_years(run_dir, years; keywords...)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    try
        main(ARGS)
    catch e
        println(stderr, "ERROR: ", sprint(showerror, e))
        exit(1)
    end
end
