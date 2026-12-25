# Lists the days on which each zone sheds load (shedding_events), from a results folder's zonal.nc.
# scripts/shedding_events.jl prints them for one or more runs (docs/analysis.md).

"""New York's standard time less the outputs' time, which is UTC: 5 hours behind, all year."""
const EST_OFFSET = Dates.Hour(-5)

"""
    shedding_events(dir; zones=nothing, tol=PENALTY_TOL_MW) -> DataFrame

List each zone's days with unserved load, in New York's standard time.

Use it to see when each zone sheds load and how much. An event is one zone's shedding on one day, so shedding that runs
past midnight counts as two. Load that the model did not place in a zone, as in a run
with `shedding: "reference_bus"`, is not listed; [`run_totals`](@ref) gives its total.

# Arguments
- `dir`: a year's results folder.
- `zones`: the zones to list, New York's by default. Give a modeled neighbor's name, such as `"ISONE"`, to list the days
  on which it sheds load.
- `tol`: an hour counts when the zone sheds more than `tol` MW ($(`PENALTY_TOL_MW`) by default).

# Returns
A DataFrame with one row for each zone and day with unserved load, by zone and then by day:
- `zone`;
- `day`: the date in New York's standard time (UTC less 5 hours). The results' times are in 2019 whatever the weather
  year, so the first 5 hours of a full year fall on December 31, 2018;
- `hours`: the hours in which the zone sheds load;
- `mwh`, `peak_mw`: the energy shed on that day, and the most in an hour;
- `first_hour`, `last_hour`: the first and last of those hours, from 0 (midnight to 1 am) to 23.

# Example
```julia
events = ACORN.shedding_events("runs/my_run/output/historical/1983")
sort(events, :mwh; rev=true)
```
"""
function shedding_events(dir::AbstractString; zones=nothing, tol::Real=PENALTY_TOL_MW)
    tol >= 0 || error("tol must not be negative")
    path = joinpath(dir, "zonal.nc")
    isfile(path) || error("$dir has no zonal.nc")
    out = DataFrame(zone=String[], day=Dates.Date[], hours=Int[], mwh=Float64[], peak_mw=Float64[], first_hour=Int[],
                    last_hour=Int[])
    NCDatasets.NCDataset(path) do ds
        names = String.(ds["zone"][:])
        listed = zones === nothing ? names[ds["zone_in_new_york"][:] .== 1] :
                 unique(zones isa AbstractString ? [zones] : String.(collect(zones)))
        unknown = setdiff(listed, names)
        isempty(unknown) || error("$path has no zone $(join(unknown, ", "))")
        shed, time = _zonal_array(ds, "unserved_mw"), ds["time"][:] .+ EST_OFFSET
        any(isnan, shed) && error("$path: unserved_mw has NaN values")
        for zone in listed
            mw = shed[:, findfirst(==(zone), names)]
            hours = findall(>(tol), mw)
            days = Dates.Date.(time[hours])
            for day in unique(days)
                h = hours[days .== day]
                push!(out, (zone, day, length(h), sum(mw[h]), maximum(mw[h]), Dates.hour(time[first(h)]),
                            Dates.hour(time[last(h)])))
            end
        end
    end
    return out
end
