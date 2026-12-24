# Attributes the emissions of New York's consumption in ACORN results folders from average intensities
# (ACORN.regional_co2_results) and applies the accounting conventions of ACORN.DEFAULT_CONVENTIONS to them
# (ACORN.co2_accounting). Writes co2_summary.csv, co2_hourly.csv and co2_accounting.csv into each folder:
#
#     julia --project=. scripts/co2_attribution.jl [--upstream <csv>] [--import-co2-rates PJM=0.4,HQ=0] \
#                                                  <year folder> [...]
#
# Each year folder holds zonal.nc and ties.csv. --upstream gives upstream emission factors by fuel (none without it).
# --import-co2-rates gives the CO2 rates of fixed-price imports in t/MWh, in place of the run's own import_co2_rates,
# which timing.json records.
# docs/analysis.md describes the files. The script prints the first convention, "study".
import ACORN
import CSV

const USAGE = "usage: julia --project=. scripts/co2_attribution.jl [--upstream <csv>] " *
              "[--import-co2-rates PJM=0.4,HQ=0] <year folder> [...]"

# "PJM=0.4,HQ=0" as a dictionary
function parse_rates(text)
    rates = Dict{String, Float64}()
    for part in split(text, ",")
        m = match(r"^\s*(\w+)\s*=\s*(\S+)\s*$", part)
        rate = m === nothing ? nothing : tryparse(Float64, m[2])
        rate === nothing && error("--import-co2-rates: cannot read $(repr(part))\n$USAGE")
        haskey(rates, m[1]) && error("--import-co2-rates names $(m[1]) more than once")
        rates[m[1]] = rate
    end
    return rates
end

function parse_args(args)
    upstream, rates, dirs = Dict{String, Any}(), nothing, String[]
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--upstream"
            i < length(args) || error("--upstream needs a file\n$USAGE")
            upstream = ACORN.read_upstream(args[i + 1])
            i += 2
        elseif a == "--import-co2-rates"
            i < length(args) || error("--import-co2-rates needs the rates\n$USAGE")
            rates = parse_rates(args[i + 1])
            i += 2
        elseif startswith(a, "--")
            error("unknown option $a\n$USAGE")
        else
            push!(dirs, a)
            i += 1
        end
    end
    isempty(dirs) && error(USAGE)
    return upstream, rates, dirs
end

upstream, rates, dirs = parse_args(ARGS)
for dir in dirs
    res = ACORN.regional_co2_results(dir; upstream, import_co2_rates=rates)
    summary = ACORN.co2_summary(res)
    accounting = ACORN.co2_accounting(res)
    CSV.write(joinpath(dir, "co2_summary.csv"), summary)
    CSV.write(joinpath(dir, "co2_hourly.csv"), ACORN.co2_hourly(res))
    CSV.write(joinpath(dir, "co2_accounting.csv"), accounting)
    a, s = accounting[1, :], summary[1, :]
    println("$dir ($(a.convention)): New York's units $(round(Int, a.ny_production_co2e_t)) t CO2e, its ",
            "consumption $(round(Int, a.ny_consumption_co2e_t)) t CO2e (",
            ismissing(a.external_share) ? "without its imports' emissions" :
            "$(round(100 * a.external_share; digits=1))% from outside", "); ",
            a.import_without_co2_rate_mwh > 0 ? "the emissions of $(round(Int, a.import_without_co2_rate_mwh)) MWh " *
            "of fixed-price imports are not modeled; " : "",
            "largest storage energy residual $(round(s.max_storage_energy_residual_mwh; sigdigits=3)) MWh, ",
            "largest balance residual $(round(s.max_balance_residual_mw; sigdigits=3)) MW")
end
