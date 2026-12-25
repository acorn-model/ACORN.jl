# How New York's reactors have run: the table in docs/nuclear.md.
#
#     julia docs/figures/nuclear_history.jl [folder]
#
# Downloads the Nuclear Regulatory Commission's daily Power Reactor Status Reports for 2016 to 2025 (one file for each
# year, about 1 MB each, kept in `folder` if given). For each of New York's four operating reactors, and for the
# four together, it prints the average power, the share of days at zero power, and the share of running days at 95% of
# full power or more. It also prints the share of the days at zero power that fall in March to May, September or October.

using Dates
using Downloads
using Printf

const URL = "https://www.nrc.gov/reading-rm/doc-collections/event-status/reactor-status"
const YEARS = 2016:2025
const REACTORS = ["FitzPatrick", "Ginna", "Nine Mile Point 1", "Nine Mile Point 2"]
const REFUELING_MONTHS = (3, 4, 5, 9, 10)

# Each reactor's power by date, in percent of full power
function read_power(folder)
    power = Dict(name => Dict{Date, Float64}() for name in REACTORS)
    for year in YEARS
        path = joinpath(folder, "$year.txt")
        if !isfile(path)
            Downloads.download("$URL/$year/$(year)PowerStatus.txt", path)
            sleep(2)
        end
        for line in Iterators.drop(eachline(path), 1)
            isempty(strip(line)) && continue
            date, unit, percent = strip.(split(line, "|")[1:3])
            haskey(power, unit) || continue
            power[unit][Date(first(split(date)), dateformat"m/d/y")] = parse(Float64, percent)
        end
    end
    return power
end

function print_row(name, values)
    running = filter(>(0), values)
    @printf("| %s | %.1f%% | %.1f%% | %.1f%% |\n", name, sum(values) / length(values),
            100 * (1 - length(running) / length(values)), 100 * count(>=(95), running) / length(running))
end

function main(folder)
    power = read_power(folder)
    days = sum(daysinyear, YEARS)
    for name in REACTORS
        length(power[name]) == days || error("$name: $(length(power[name])) days of $days")
        print_row(name, collect(values(power[name])))
    end
    print_row("All four", reduce(vcat, collect(values(power[name])) for name in REACTORS))
    off = [date for name in REACTORS for (date, percent) in power[name] if percent == 0]
    share = count(in(REFUELING_MONTHS) ∘ month, off) / length(off)
    @printf("days at zero power in March to May, September or October: %.0f%%\n", 100 * share)
end

isempty(ARGS) ? mktempdir(main) : main(only(ARGS))
