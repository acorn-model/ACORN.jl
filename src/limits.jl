# The tables of interface and tie limits that the options interface_limits and tie_limits name (src/data/README.md
# gives their sources), and the checks of the two options' values. FULL_SIMULATION.jl applies them.

"""The named tables of interface and tie limits, each from one of NYISO's Reliability Needs Assessments."""
const LIMIT_TABLES = ("rna2026", "rna2020")
const DEFAULT_LIMITS = "rna2026"
# A tie_limits file is a series: its name ends in this suffix, and the run reads <name>_<year>.csv
const YEAR_SUFFIX = "_{year}.csv"

limits_path(kind, name) = joinpath(@__DIR__, "data", "$(kind)_limits_$(name).csv")

"""
    check_interface_limits(value)

The value of the option interface_limits: one of LIMIT_TABLES or the name of a CSV file in the run's config/grid.
"""
function check_interface_limits(value)
    value isa AbstractString && (value in LIMIT_TABLES || endswith(value, ".csv")) ||
        error("interface_limits must be $(join(repr.(LIMIT_TABLES), " or ")) or the name of a CSV file in the run's " *
              "config/grid, not $(repr(value))")
    return String(value)
end

"""
    check_tie_limits(value)

The value of the option tie_limits: one of LIMIT_TABLES, or the name of a file of hourly caps that ends in
`_{year}.csv`. ACORN 1.2's values still work, with a warning, and will be removed in 1.4: `"static"` keeps the caps of
external_interconnects.csv and the border branches' ratings, and `"hourly"` is the file `"tie_limits_{year}.csv"`, with
1.2's default of neighbor_tie_caps (the option's check).
"""
function check_tie_limits(value)
    if value == "static"
        @warn "tie_limits \"static\" is ACORN 1.2's value and will be removed in 1.4: it keeps the caps of " *
              "external_interconnects.csv and the border branches' ratings. The default, \"rna2026\", takes the ties' " *
              "limits from NYISO's 2026 Reliability Needs Assessment (docs/options.md)."
        return "static"
    elseif value == "hourly"
        @warn "tie_limits \"hourly\" is ACORN 1.2's value and will be removed in 1.4; its new name is " *
              "\"tie_limits$(YEAR_SUFFIX)\". With neighbors \"nodes\", \"hourly\" keeps ACORN 1.2's hourly caps on " *
              "the ties to ISO-NE, PJM and IESO; under the new name they take the limits of \"$(DEFAULT_LIMITS)\" " *
              "unless neighbor_tie_caps is \"hourly\" (docs/options.md)."
        return "tie_limits" * YEAR_SUFFIX
    end
    value isa AbstractString &&
        (value in LIMIT_TABLES || (endswith(value, YEAR_SUFFIX) && length(value) > length(YEAR_SUFFIX))) ||
        error("tie_limits must be $(join(repr.(LIMIT_TABLES), " or ")) or the name of a file of hourly caps ending in " *
              "\"$(YEAR_SUFFIX)\" (such as \"tie_limits$(YEAR_SUFFIX)\"), not $(repr(value))")
    return String(value)
end

"""Whether a tie_limits value (as check_tie_limits returns it) names a file of hourly caps."""
is_tie_file(value) = endswith(value, YEAR_SUFFIX)

"""The series name of a tie_limits file: the run reads `<name>_<year>.csv` where it reads its other series."""
tie_series(value) = value[1:end - length(YEAR_SUFFIX)]

"""
    interface_table(name)

The interface limits of the named table (LIMIT_TABLES): columns index, rating_lb, rating_ub and zones, the columns of
a run's interfaceflow_limits.csv, for New York's interfaces only.
"""
function interface_table(name)
    name in LIMIT_TABLES || error("no interface table $(repr(name))")
    return CSV.read(limits_path("interface", name), DataFrame; types=Dict(:zones => String))
end

"""
    interface_limits(run_table, value, grid_dir)

The interface limits a run uses, from `run_table` (the run's interfaceflow_limits.csv) and the option
interface_limits (`value`). A named table sets the limits of the interfaces it lists, matched by `zones`; the others,
such as the one between PJM_East and PJM_Rest, keep the run's limits. A file in `grid_dir` replaces the run's table
and must list the same interfaces (index and zones). Prints where the limits come from, and warns if a named table
replaces limits that differ from the run's or lists interfaces that the run's network lacks.
"""
function interface_limits(run_table, value, grid_dir)
    labels(t) = [(Int(i), strip(string(z))) for (i, z) in zip(t.index, t.zones)]
    if !(value in LIMIT_TABLES)
        file = joinpath(grid_dir, value)
        df = CSV.read(file, DataFrame; types=Dict(:zones => String))
        labels(df) == labels(run_table) ||
            error("$(file) lists other interfaces (index and zones) than interfaceflow_limits.csv")
        check_bounds(df, file)
        println("Interface limits: $(value)")
        return df
    end
    table = interface_table(value)
    check_bounds(table, limits_path("interface", value))
    by_zones = Dict(strip(string(z)) => r for (z, r) in zip(table.zones, eachrow(table)))
    df = copy(run_table)
    df.rating_lb = Float64.(df.rating_lb)
    df.rating_ub = Float64.(df.rating_ub)
    kept, changed = String[], String[]
    for r in eachrow(df)
        zones = strip(string(r.zones))
        t = get(by_zones, zones, nothing)
        if t === nothing
            push!(kept, "IF_$(r.index) ($(zones))")
            continue
        end
        (r.rating_lb, r.rating_ub) == (t.rating_lb, t.rating_ub) ||
            push!(changed, "IF_$(r.index) ($(zones)) [$(r.rating_lb), $(r.rating_ub)] MW")
        r.rating_lb, r.rating_ub = t.rating_lb, t.rating_ub
    end
    unused = setdiff(keys(by_zones), strip.(string.(df.zones)))
    isempty(unused) ||
        @warn "interface_limits $(repr(value)) has limits for zones that no interface of this run's " *
              "interfaceflow_limits.csv has, so they are not used: " * join(sort(collect(unused)), ", ") *
              " (interfaceflow_limits.csv and interfaceflow_mapping.csv define a run's interfaces)"
    println("Interface limits: $(value) for $(nrow(df) - length(kept)) interfaces" *
            (isempty(kept) ? "" : "; $(join(kept, ", ")) from interfaceflow_limits.csv"))
    isempty(changed) ||
        @warn "interface_limits $(repr(value)) replaces limits of interfaceflow_limits.csv that differ from it: " *
              join(changed, ", ") * ". Set interface_limits to \"interfaceflow_limits.csv\" to keep the file's limits."
    return df
end

"""Stop unless every interface of `df` has `rating_lb <= 0 <= rating_ub`, so that no flow is forced in any hour."""
function check_bounds(df, file)
    bad = [string(i) for (i, lb, ub) in zip(df.index, df.rating_lb, df.rating_ub)
           if ismissing(lb) || ismissing(ub) || !(lb <= 0 <= ub)]
    isempty(bad) || error("$(file): interfaces $(join(bad, ", ")) need rating_lb <= 0 <= rating_ub (MW; -9999 and " *
                          "9999 for no limit)")
    return nothing
end

"""
    tie_table(name)

The tie limits of the named table (LIMIT_TABLES), in MW into and out of New York. Each row has `applies_to`
("modeled" or "fixed_price"), `name`, `ties`, `import_mw`, `export_mw` and `nyiso`, the limit in NYISO's topology. A
"modeled" row, for neighbors "nodes", limits the total flow into and out of New York over `ties`: ACORN's border
branches (from-to, separated by ";") or one link (its name in hvdc_config.csv). A "fixed_price" row, for neighbors "sources",
caps the Source that `ties` names. Hydro-Québec's ties have no rows: their Sources keep the caps of
external_interconnects.csv.
"""
function tie_table(name)
    name in LIMIT_TABLES || error("no tie table $(repr(name))")
    file = limits_path("tie", name)
    df = CSV.read(file, DataFrame; types=Dict(:applies_to => String, :name => String, :ties => String, :nyiso => String))
    all(in(("modeled", "fixed_price")), df.applies_to) ||
        error("$(file): applies_to must be \"modeled\" or \"fixed_price\"")
    limits = vcat(collect(df.import_mw), collect(df.export_mw))
    all(x -> !ismissing(x) && x >= 0, limits) ||
        error("$(file): import_mw and export_mw must be given and not negative")
    allunique(zip(df.applies_to, df.ties)) && allunique(df.name[df.applies_to .== "modeled"]) ||
        error("$(file): two rows have the same ties, or two modeled rows the same name")
    return df
end

"""The ties of a tie table's row, split at ";"."""
row_ties(r) = String.(strip.(split(r.ties, ";")))
