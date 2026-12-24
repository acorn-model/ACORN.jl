# Run folders from a configuration file, a TOML file that is easier to write than simulation.json: new_run writes the
# run folder that a configuration file describes, and configuration_page returns runs/example.toml, the commented
# configuration file with every option. scripts/new_run.jl calls new_run from the shell.

const CONFIGURATION_KEYS = ("name", "from", "years", "options")
# How a simulation.json written by new_run starts its "_comment"
const WRITTEN_BY = "Written by scripts/new_run.jl"

# `value` as JSON on one line, with the keys of an object in alphabetical order
_json_line(value) = value isa AbstractDict ?
    "{" * join(["$(JSON.json(string(k))): $(_json_line(value[k]))" for k in sort!(collect(keys(value)))], ", ") * "}" :
    JSON.json(value)

# `value` as TOML on one line
_toml_line(value) = JSON.json(value)
_toml_line(value::AbstractVector) = "[" * join(_toml_line.(value), ", ") * "]"
_toml_line(value::AbstractDict) = isempty(value) ? "{}" :
    "{ " * join(["$(k) = $(_toml_line(value[k]))" for k in sort!(collect(keys(value)))], ", ") * " }"

# The configuration's `years` as simulation.json's sim_years
function _configured_years(years)
    years isa Integer && return years
    years isa AbstractVector && !isempty(years) && all(y -> y isa Integer, years) && return years
    m = years isa AbstractString ? match(r"^(\d{4})-(\d{4})$", years) : nothing
    m === nothing && error("years must be a year (1983), a list ([1994, 2012]) or a range in quotes (\"1980-2019\"), " *
                           "not $(repr(years))")
    first_year, last_year = parse(Int, m[1]), parse(Int, m[2])
    first_year <= last_year || error("the years $(years) are in the wrong order")
    return Dict("start" => first_year, "end" => last_year)
end

# The name, starting run, years and options of a configuration file, after checking its keys
function _read_configuration(file)
    isfile(file) || error("there is no configuration file $(file)")
    config = TOML.tryparsefile(file)
    config isa TOML.ParserError && error("$(basename(file)) is not valid TOML: $(sprint(showerror, config))")
    for k in sort!(collect(keys(config)))
        k in CONFIGURATION_KEYS && continue
        any(o -> o.name == k, OPTIONS) && error("$(basename(file)): put $(k) below the line [options]")
        error("$(basename(file)): unknown key $(repr(k)); the keys are name, from, years and those below [options]")
    end
    name = get(config, "name", nothing)
    name isa AbstractString && occursin(r"^[\w.-]*\w$", name) ||
        error("$(basename(file)): name must be the name of the run's folder, of letters, digits, -, _ and .")
    options = get(config, "options", Dict{String, Any}())
    options isa AbstractDict || error("$(basename(file)): [options] must be a table of options")
    options = _current_settings(options)
    _check_option_names(options, basename(file))
    haskey(options, "sim_years") && error("$(basename(file)): give the years with the key years, not sim_years")
    haskey(config, "years") || error("$(basename(file)): add the years, such as years = 1983")
    from = get(config, "from", nothing)
    return (; name, from, years=_configured_years(config["years"]), options)
end

_written_by_new_run(config) = startswith(string(get(config, "_comment", "")), WRITTEN_BY)

"""
    new_run(file; runs_dir="runs")

Write the run folder that a configuration file describes: `runs/<name>/`, with the tables in `config/` and
`simulation.json`. `runs/example.toml` is a commented configuration file with every option.

# Arguments
- `file`: the configuration file, in TOML, with the keys
  - `name`: the name of the run's folder;
  - `from`: the run it starts from, as a name in `runs_dir` or a path to a run folder;
  - `years`: the years to simulate: one year, a list, or a range in quotes such as `"1980-2019"`;
  - `[options]`: the options to set (docs/options.md).
- `runs_dir`: the folder that holds the run folders.

The options are those of the run in `from`, with the file's in place of them. The tables are copied from it if the
run has none yet, and are never overwritten. So you can edit the tables, change the file and call `new_run` again.

Without `from`, the run folder must exist already, with its tables and a `simulation.json`. The file's options then go
over those. The first call keeps that `simulation.json` as `simulation_before.json`.

# Returns
The run's folder. It stops with an error, and writes nothing, if a key or an option is not valid.

# Example
```julia
run_dir = ACORN.new_run("runs/example.toml")
ACORN.check_run(run_dir)
```
"""
function new_run(file; runs_dir="runs")
    name, from, years, changes = _read_configuration(file)
    run_dir = joinpath(runs_dir, name)
    simulation, before = joinpath(run_dir, "simulation.json"), joinpath(run_dir, "simulation_before.json")
    own = isfile(simulation) ? JSON.parsefile(simulation) : nothing
    keep = own !== nothing && !_written_by_new_run(own)       # a simulation.json that someone wrote
    keep && isfile(before) && error("$(simulation) was not written by new_run, and there is a $(basename(before)) " *
                                    "already: move one of them away")
    if from === nothing
        source = keep ? simulation : before
        isfile(source) || error("$(basename(file)): add from = \"test_run\", or another run to start from; " *
                                "$(run_dir) has no simulation.json of its own")
    else
        from isa AbstractString || error("$(basename(file)): from must be the name or the folder of a run")
        from_dir = isdir(joinpath(runs_dir, from)) ? joinpath(runs_dir, from) : from
        source = joinpath(from_dir, "simulation.json")
        isfile(source) || error("$(basename(file)): $(from) is not a run: there is no $(source)")
        isdir(run_dir) && samefile(from_dir, run_dir) && error("$(basename(file)): a run cannot start from itself")
    end
    base = filter(p -> !startswith(p.first, "_"), JSON.parsefile(source))
    settings = merge(_current_settings(base), changes, Dict{String, Any}("sim_years" => years))
    read_options(settings)
    tables = joinpath(run_dir, "config")
    copied = !isdir(tables)
    if copied
        from === nothing && error("$(run_dir) has no tables: it needs a config/ folder")
        mkpath(run_dir)
        cp(joinpath(from_dir, "config"), tables)
    end
    keep && mv(simulation, before)
    comment = "$(WRITTEN_BY) from $(basename(file)): change that file and run the script again"
    lines = ["  $(repr(k)): $(_json_line(v))" for (k, v) in
             vcat(["_comment" => comment], [o.name => settings[o.name] for o in OPTIONS if haskey(settings, o.name)])]
    write(simulation, "{\n" * join(lines, ",\n") * "\n}\n")
    println("$(simulation): ", isempty(changes) ? "no options" : join(sort!(collect(keys(changes))), ", "),
            " set by $(basename(file)), the others as in $(source)")
    println("$(tables): ", copied ? "copied from $(joinpath(from_dir, "config"))" : "already there, not changed")
    return run_dir
end

const CONFIGURATION_INTRO = raw"""
# A configuration file for ACORN, with every option.
#
# 1. Copy it, for example to my_run.toml, and change what you need.
# 2. Write the run folder, runs/<name>, and check it:
#        julia --project=. scripts/new_run.jl my_run.toml
# 3. Run it:
#        julia --project=. scripts/run.jl runs/<name>
#
# You can change the file and write the run folder again. The tables in runs/<name>/config are yours to edit: they are
# copied once and never overwritten.

# The name of the run's folder
name = "my_run"

# The run it starts from. Its tables are copied. An option that is not set below keeps that run's value, or its default.
from = "test_run"

# The years to simulate: one year (1983), a list ([1994, 2012]) or a range in quotes ("1980-2019")
years = 1983

[options]
# To set an option, remove the # in front of its name and change the value. If nothing follows the =, write a value.
# Put text in quotes.
#
# The value shown is the default or, for the options that every run needs, the one in runs/test_run. docs/options.md
# describes each option in full.
"""

# `text` as comment lines of at most 120 characters, without code marks. A link to a page of docs/ becomes its path, and
# any other link its text.
function _comment_lines(text, first="# ", rest="# ")
    text = replace(text, r"\[[^\]]*\]\((\w+\.md)[^)]*\)" => s"docs/\1")
    return _wrap(replace(replace(text, r"\[([^\]]*)\]\([^)]*\)" => s"\1"), "`" => ""), first, rest)
end

# The value that the configuration file shows for an option: its default, or runs/test_run's (`example`) for an option
# that every run needs. Nothing for an option whose default is not a value.
function _shown_value(o, example)
    o.default === REQUIRED && return example[o.name]
    o.name == "flexible_demand" || return o.default
    return Dict(c => Dict(string(k) => v for (k, v) in pairs(FLEX_DEFAULTS[c])) for c in FLEX_COMPONENTS)
end

# The example that docs/options.md shows for an option, in TOML, or nothing. Its details give it as JSON.
function _example_line(o)
    m = match(r"```json\s*(.*?)\s*```"s, o.details)
    return m === nothing ? nothing : "# Example: $(o.name) = $(_toml_line(JSON.parse("{$(m[1])}")[o.name]))"
end

"""
    configuration_page()

The text of runs/example.toml: a configuration file for [`new_run`](@ref) with every option of OPTIONS as a comment, by
section, with its summary, its values and its default. For an option that every run needs, the value is runs/test_run's.
"""
function configuration_page()
    example = JSON.parsefile(joinpath(REPO, "runs", "test_run", "simulation.json"))
    out = [strip(CONFIGURATION_INTRO)]
    for section in unique(o.section for o in OPTIONS)
        options = [o for o in OPTIONS if o.section == section && o.name != "sim_years"]
        push!(out, "", "# " * rpad("--- $(section == "Required keys" ? "Every run needs these" : section) ", 100, '-'))
        for o in options
            value = _shown_value(o, example)
            push!(out, "", _comment_lines(o.summary))
            # TOML has no null: leaving an option out gives its default
            append!(out, [_comment_lines(v, "#   - ", "#     ") for v in o.values if !startswith(v, "`null`")])
            value === nothing && push!(out, _comment_lines("Default: " * replace(_default_text(o), r"^none: " => "")))
            no_value = value === nothing || (value isa Union{AbstractDict, AbstractVector} && isempty(value))
            example_line = no_value ? _example_line(o) : nothing
            example_line === nothing || push!(out, example_line)
            push!(out, value === nothing ? "# $(o.name) =" : "# $(o.name) = $(_toml_line(value))")
        end
    end
    return join(out, "\n") * "\n"
end
