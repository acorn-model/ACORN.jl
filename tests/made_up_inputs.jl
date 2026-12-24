# Made-up hourly inputs for the tests of options that the example run has no data for. The example's own series and
# tables are used for the rest.
import ACORN
using CSV, DataFrames, Dates

const REPO = normpath(joinpath(@__DIR__, ".."))
const TEST_RUN = joinpath(REPO, "runs", "test_run")
const GRID = joinpath(TEST_RUN, "config", "grid")
const HOURS = DateTime(2019):Hour(1):DateTime(2019, 12, 31, 23)

"A value for each hour of the year that varies between `low` and `high` over a day, highest at the hour `peak` (UTC)"
daily(low, high, peak) = [(low + high) / 2 + (high - low) / 2 * cos(2pi * (hour(t) - peak) / 24) for t in HOURS]

"A temporary folder with a copy of the example's hourly series"
function series_folder()
    dir = mktempdir()
    for file in readdir(joinpath(REPO, "time_series", "historical"); join=true)
        cp(file, joinpath(dir, basename(file)))
    end
    return dir
end

"Write the series `name` of 1983 to `dir`, from pairs of a column's name and its hourly values"
write_series(dir, name, columns) =
    CSV.write(joinpath(dir, "$(name)_1983.csv"), DataFrame("datetime" => HOURS, columns...); dateformat="yyyy-mm-dd HH:MM:SS")
