# docs/options.md, written from OPTIONS (src/options.jl): options_page returns the page and write_options_page writes
# it, with runs/example.toml, the configuration file with every option (configuration_page in src/new_run.jl).
# tests/test_options.jl checks that the committed files are the ones the table gives; after changing an option's
# description or default, run
#
#     julia --project=. scripts/write_options_page.jl

# The page's introduction, before the sections of options
const OPTIONS_PAGE_INTRO = raw"""
# Run options

A run's options are the keys of its `simulation.json`, in `runs/<RUN_NAME>/`. The easiest way to set them is a
configuration file, from which `scripts/new_run.jl` writes the run folder ([Running ACORN](running.md)).
`runs/example.toml` is a configuration file with every option.

`runs/test_run/simulation.json` is an example. A run needs the keys under [Required keys](#required-keys), and every
other key has a default.

A key that is not an option stops the run. The error suggests the option with the closest name, such as
`transmission_ratings` for `transmision_ratings`. Keys that start with `_`, such as `_comment`, are skipped.

Before it builds anything, a run checks every value and looks for every input file it will read. To run only these
checks, add `--check` to the command that runs a year ([Running ACORN](running.md)). From Julia, `ACORN.check_run`
runs them ([Tutorial](../notebooks/tutorial.ipynb)). `ACORN.read_options` checks the options alone,
`ACORN.required_inputs` lists the files a run reads, and `ACORN.missing_inputs` returns those that are missing.

Each section below starts with a table of its options. Each option then has its own entry.
"""

"""
The setups that docs/options.md shows under "Common setups": a title, the keys to add to simulation.json, and a
paragraph on what the setup is for. `tests/test_options.jl` checks that `read_options` accepts each.
"""
const COMMON_SETUPS = [
    (title="A quick check with HiGHS",
     settings=["sim_years" => 1983, "solver" => "highs", "max_steps" => 3],
     text=raw"""
     This runs the first three days of 1983, the year whose series the repository holds, with the solver that needs
     no license. Use it to check that a run folder builds and solves before you run whole years. To leave
     `simulation.json` as it is, give the same settings to `scripts/run.jl` ([Running ACORN](running.md))."""),
    (title="Modeled neighbors",
     settings=["neighbors" => "modeled"],
     text=raw"""
     ISO-NE, PJM and Ontario get their own load and generators, and load can go unserved at each bus, in New York
     and in the neighbors. The run needs the neighbors' tables and series ([Neighbors](neighbors.md)). Consider
     [`tie_hurdle`](#tie_hurdle) too, which keeps a region that is short of power from exporting."""),
    (title="Prices",
     settings=["price_duals" => true],
     text=raw"""
     `zonal.nc` gains each zone's hourly price. Unserved load is priced at the bus where it occurs.
     `scripts/price_summary.jl` then summarizes the prices without the hours in which a penalty sets them
     ([Analysis scripts](analysis.md))."""),
    (title="Unit commitment",
     settings=["thermal_commitment" => "fractional"],
     text=raw"""
     The model decides which thermal units are on, with minimum output, minimum up and down times and start costs.
     Both `"fractional"` and `"ny_whole"` take longer to solve than a run without commitment. `"ny_whole"`, which
     commits whole units in New York, takes the longest. Add [`overlap_days`](#overlap_days) so that the year starts
     with a realistic set of units on."""),
]

_squeeze(text) = replace(strip(text), r"\s+" => " ")

# `text` as lines of at most 120 characters, the first after `first` and the others after `rest`
function _wrap(text, first="", rest=first)
    lines, line = String[], first
    for word in split(_squeeze(text))
        if line != first && line != rest && length(line) + 1 + length(word) > 120
            push!(lines, line)
            line = rest * word
        else
            line *= (line == first || line == rest ? "" : " ") * word
        end
    end
    push!(lines, line)
    return join(lines, "\n")
end

# How the page shows an option's default
function _default_text(o)
    o.shown === nothing || return _squeeze(o.shown)
    o.default === REQUIRED && return "required"
    return "`" * JSON.json(o.default) * "`"
end

# The entry of one option: its heading, summary, default, values and needs, then its details and notes
function _option_entry(o)
    out = ["### `$(o.name)`", "", _wrap(o.summary), "", _wrap("Default: $(_default_text(o))", "- ", "  ")]
    if !isempty(o.values)
        push!(out, "- Values:")
        append!(out, [_wrap(v, "  - ", "    ") for v in o.values])
    end
    isempty(o.needs) || push!(out, _wrap("Needs: $(o.needs)", "- ", "  "))
    isempty(o.details) || push!(out, "", strip(o.details))
    isempty(o.notes) || push!(out, "", "Notes:", "", [_wrap(n, "- ", "  ") for n in o.notes]...)
    return join(out, "\n")
end

"""
    options_page()

The text of docs/options.md: the introduction, the common setups, and for each section of OPTIONS a table of its
options (option, default and summary) and an entry for each option under a heading of its own.
"""
function options_page()
    out = [strip(OPTIONS_PAGE_INTRO), "", "## Common setups", "",
           _wrap("Set these keys in the run's `simulation.json`. In a configuration file, write them below `[options]`, " *
                 "as in `solver = \"highs\"`, but give the years as `years`, above `[options]`, instead of `sim_years`.")]
    for s in COMMON_SETUPS
        keys = join(["\"$(k)\": $(JSON.json(v))" for (k, v) in s.settings], ",\n")
        push!(out, "", "### $(s.title)", "", "```json", keys, "```", "", _wrap(s.text))
    end
    sections = unique(o.section for o in OPTIONS)
    for section in sections
        options = [o for o in OPTIONS if o.section == section]
        push!(out, "", "## $(section)", "", "| Option | Default | What it sets |", "|---|---|---|")
        append!(out, ["| [`$(o.name)`](#$(o.name)) | $(_default_text(o)) | $(_squeeze(o.summary)) |" for o in options])
        foreach(o -> push!(out, "", _option_entry(o)), options)
    end
    return join(out, "\n") * "\n"
end

"""
    write_options_page(dir=dirname(@__DIR__))

Write `options_page()` to `docs/options.md` and `configuration_page()` to `runs/example.toml`, both in `dir`.
"""
function write_options_page(dir=dirname(@__DIR__))
    write(joinpath(dir, "docs", "options.md"), options_page())
    write(joinpath(dir, "runs", "example.toml"), configuration_page())
end
