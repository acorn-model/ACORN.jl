# Reads PowerSimulations' own tables from a results folder (read_table, table_keys): the arrays of results.nc, which
# export_results_nc (post_process.jl) writes with results_detail "full", and the tables kept as CSV files beside it.

# The array of results.nc that holds a table, as export_results_nc names it
_array_name(key, stage) = replace("$(key)_$(stage)", r"[^A-Za-z0-9_]" => "_")

"""
    read_table(dir, key; stage="UC") -> DataFrame or nothing

Read one of PowerSimulations' tables from a year's results folder, in the long form that PowerSimulations exports.

The run needs `results_detail: "full"`: with the default, `"zonal"`, ACORN writes none of these tables.

# Arguments
- `dir`: a year's results folder.
- `key`: the table's name, such as `"ActivePowerVariable__ThermalStandard"`; [`table_keys`](@ref) lists them.
- `stage`: what follows the key in the stored name, `UC` in `ActivePowerVariable__ThermalStandard_UC`.

# Returns
A DataFrame with the columns `DateTime`, `name` (the unit, branch, bus or constraint) and `value`, or `nothing` when the
folder has no such table. For a table in `results.nc`, hours without a value are left out. A table that
PowerSimulations exports with other columns is kept as a CSV file and keeps them.

# Example
```julia
gas = ACORN.read_table("runs/my_run/output/historical/1983", "ActivePowerVariable__ThermalStandard")
```
"""
function read_table(dir::AbstractString, key::AbstractString; stage::AbstractString="UC")
    file, name = joinpath(dir, "results.nc"), _array_name(key, stage)
    if isfile(file)
        table = NCDatasets.NCDataset(file) do ds
            haskey(ds, name) || return nothing
            components, times = String.(ds["$(name)_component"][:]), collect(ds["time"][:])
            values = Array(ds[name].var)                                    # component x time
            at = findall(!isnan, values)
            DataFrame(DateTime=times[last.(Tuple.(at))], name=components[first.(Tuple.(at))], value=values[at])
        end
        table === nothing || return table
    end
    csv = joinpath(dir, "$(key)_$(stage).csv")
    return isfile(csv) ? CSV.read(csv, DataFrame; types=Dict(:name => String), validate=false) : nothing
end

"""
    table_keys(dir; stage="UC") -> Vector{String}

List the names of PowerSimulations' tables in a year's results folder, for [`read_table`](@ref).

# Example
```julia
filter(startswith("ActivePowerReserveVariable"), ACORN.table_keys("runs/my_run/output/historical/1983"))
```
"""
function table_keys(dir::AbstractString; stage::AbstractString="UC")
    ending = "_$(stage).csv"
    keys = Set(chopsuffix(f, ending) for f in readdir(dir) if endswith(f, ending))
    file = joinpath(dir, "results.nc")
    isfile(file) && NCDatasets.NCDataset(file) do ds
        for name in Base.keys(ds)
            ndims(ds[name]) == 2 || continue
            # batch/pack_results.py gives the arrays it packs from CSV files the file's name instead of the key
            attrib = ds[name].attrib
            push!(keys, haskey(attrib, "key") ? attrib["key"] : chopsuffix(attrib["source_file"], ending))
        end
    end
    return sort!(String.(collect(keys)))
end
