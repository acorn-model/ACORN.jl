# Builds the documentation site with Documenter. From the repository root, with the repository's own environment
# instantiated (julia --project=. -e 'using Pkg; Pkg.instantiate()'):
#
#     julia --project=docs -e 'using Pkg; Pkg.instantiate()'
#     julia --project=docs docs/make.jl
#
# and open docs/build/index.html. The pages stay where they are (README.md, docs/*.md, docs/design/*.md and
# batch/README.md), so that they read the same on GitHub; this script copies them and docs/assets into docs/src, which
# git ignores, and writes the site to docs/build. On GitHub Actions (.github/workflows/docs.yml) it also publishes the
# site to the gh-pages branch.
#
# The tutorial is docs/tutorial.jl, a Literate.jl script. The build runs it, which simulates a week of the example
# three times and takes several minutes, and writes its page with the output and plots, and a notebook without output
# for readers to download. Two arguments change that:
#
#     julia --project=docs docs/make.jl draft      # build the site without running the tutorial's code
#     julia --project=docs docs/make.jl notebook   # run the tutorial and write notebooks/tutorial.ipynb, with its
#                                                  # output, which is committed so that GitHub shows it; no site
#
# Run the second after changing docs/tutorial.jl, and commit the notebook with it.

# ACORN and its dependencies load from the repository's environment, whose Manifest sets the versions of the Sienna
# packages (Project.toml has no upper bounds on them); Documenter loads from this folder's environment.
pushfirst!(LOAD_PATH, normpath(joinpath(@__DIR__, "..")))

using Documenter
import JSON
import Literate
import ACORN

const ROOT = normpath(joinpath(@__DIR__, ".."))
const SRC = joinpath(@__DIR__, "src")

const TUTORIAL = joinpath(@__DIR__, "tutorial.jl")

# The width and height that tables and other text output are printed to
const TEXT_SIZE = ("COLUMNS" => "120", "LINES" => "60")

if "notebook" in ARGS
    # The tutorial links to the site's pages; from notebooks/ the same pages are files in docs/
    in_repository(text) = replace(text, "[API reference](api.md)" => "API reference on the documentation site",
                                  r"\]\(([a-z_]+\.md(#[^)]*)?)\)" => s"](../docs/\1)")
    path = withenv(TEXT_SIZE...) do
        Literate.notebook(TUTORIAL, joinpath(ROOT, "notebooks"); name="tutorial", execute=true, credit=false,
                          preprocess=in_repository)
    end
    notebook = JSON.parsefile(path)
    for cell in notebook["cells"]
        outputs = get(cell, "outputs", [])
        for output in outputs
            # Makie shows a figure as a PNG image and as HTML that holds the same image; keeping only the PNG halves
            # the file
            data = get(output, "data", Dict())
            haskey(data, "image/png") && delete!(data, "text/html")
        end
        # run_year prints two lines per run with the folders it writes to, which are temporary folders of this computer,
        # and Julia lists the packages that it compiles
        filter!(o -> !(get(o, "output_type", "") == "stream" &&
                       occursin(r"^(\d{4}: running;|Precompiling packages)", join(o["text"]))), outputs)
    end
    write(path, JSON.json(notebook, 1))
    exit()
end

# Each page of the site and the file in the repository it comes from
const COPIED = ["index.md" => "README.md",
                "running.md" => joinpath("docs", "running.md"),
                "inputs.md" => joinpath("docs", "inputs.md"),
                "options.md" => joinpath("docs", "options.md"),
                "nuclear.md" => joinpath("docs", "nuclear.md"),
                "neighbors.md" => joinpath("docs", "neighbors.md"),
                "outputs.md" => joinpath("docs", "outputs.md"),
                "zonal.md" => joinpath("docs", "zonal.md"),
                "analysis.md" => joinpath("docs", "analysis.md"),
                "batch.md" => joinpath("batch", "README.md"),
                ["design/$(f).md" => joinpath("docs", "design", "$(f).md")
                 for f in ("options", "neighbors", "outputs", "package")]...]

# The tutorial's page, which write_tutorial makes, with the files whose links lead to it
const TUTORIAL_FILES = ["tutorial.md" => joinpath("docs", "tutorial.jl"),
                        "tutorial.md" => joinpath("notebooks", "tutorial.ipynb")]

"""
    escape_dollars(text)

`text` with each `\$` outside code escaped, since Documenter reads a bare `\$` in Markdown as Julia interpolation (as
in \$/MWh) and a pair of them as math. Code spans may run over a line break; a blank line or a code fence ends one.
"""
function escape_dollars(text)
    fenced = in_span = false
    lines = map(split(text, '\n')) do line
        if startswith(lstrip(line), "```")
            fenced = !fenced
            in_span = false
            return line
        end
        fenced && return line
        isempty(strip(line)) && (in_span = false)
        out = IOBuffer()
        for c in line
            c == '`' && (in_span = !in_span)
            c == '$' && !in_span && print(out, '\\')
            print(out, c)
        end
        return String(take!(out))
    end
    return join(lines, '\n')
end

"""
    site_link(link, page, source)

The address on the site of `link`, a link in the repository's file `source`, which becomes the site's `page`. A link to
a file that is a page of the site goes to that page, one to docs/assets to the site's copy, and one to any other file
to the file on GitHub. Web addresses and links within the page stay as they are.
"""
function site_link(link, page, source)
    (startswith(link, "#") || occursin(r"^[a-z]+:", link)) && return link
    path, anchor = match(r"^([^#]*)(#.*)?$", link)
    file = replace(normpath(joinpath(dirname(source), path)), '\\' => '/')
    pages = vcat(COPIED, TUTORIAL_FILES)
    at = findfirst(p -> replace(last(p), '\\' => '/') == file, pages)
    target = at !== nothing ? first(pages[at]) : startswith(file, "docs/assets/") ? file[6:end] : nothing
    target === nothing && return "https://github.com/acorn-model/ACORN.jl/blob/main/$(file)$(something(anchor, ""))"
    return replace(relpath(target, isempty(dirname(page)) ? "." : dirname(page)), '\\' => '/') * something(anchor, "")
end

"""
    github_anchors(text)

`text` with the anchor that GitHub gives each heading below the page's title, such as `data-sources` for
`## Data sources`, so that a link to a heading works on both sites. Documenter's own anchors keep capitals and
punctuation.
"""
function github_anchors(text)
    fenced = false
    lines = map(split(text, '\n')) do line
        startswith(lstrip(line), "```") && (fenced = !fenced)
        m = fenced ? nothing : match(r"^(##+) (.*)$", line)
        m === nothing && return line
        anchor = replace(replace(lowercase(m[2]), r"[^\w\- ]" => ""), ' ' => '-')
        return "$(m[1]) [$(m[2])](@id $(anchor))"
    end
    return join(lines, '\n')
end

"""
    copy_page(page, source)

Write `source` (a path relative to the repository root) to docs/src/`page`, with its dollar signs escaped
(`escape_dollars`), its relative links pointed at the site's pages (`site_link`), GitHub's anchors on its headings
(`github_anchors`), and the site's "Edit on GitHub" link pointed at `source`.
"""
function copy_page(page, source)
    text = escape_dollars(read(joinpath(ROOT, source), String))
    text = replace(text, r"(?<=\]\()[^()\s]+(?=\))" => link -> site_link(link, page, source))
    text = github_anchors(text)
    target = joinpath(SRC, page)
    mkpath(dirname(target))
    edit = replace(relpath(joinpath(ROOT, source), dirname(target)), '\\' => '/')
    write(target, "```@meta\nEditURL = \"$(edit)\"\n```\n\n", text)
    return
end

"""
    write_tutorial(; run)

Write the tutorial's page, docs/src/tutorial.md, and its notebook, docs/src/tutorial.ipynb, from docs/tutorial.jl.
With `run`, Literate runs the code and puts its output and plots in the page; the notebook has no output either way.
"""
function write_tutorial(; run)
    edit = replace(relpath(TUTORIAL, SRC), '\\' => '/')
    meta(text) = "# ```@meta\n# EditURL = \"$(edit)\"\n# ```\n\n" * text
    # The CommonMark flavor writes a table as text and a figure as a PNG file beside the page; Literate's Documenter
    # flavor would put both in the page as HTML, the figure as a large inline image
    withenv(TEXT_SIZE...) do
        Literate.markdown(TUTORIAL, SRC; name="tutorial", execute=run, flavor=Literate.CommonMarkFlavor(),
                          preprocess=meta, credit=false)
    end
    Literate.notebook(TUTORIAL, SRC; name="tutorial", execute=false, credit=false)
    return
end

# The functions of the API page, by task: each name, as it is called, with what it is for. Every other docstring of
# the package goes to the developers' page.
const API_GROUPS = [
    "Set up a run" => [
        "new_run" => "write a run folder from a configuration file",
    ],
    "Run a year" => [
        "run_year" => "simulate one weather year of a run folder and return its results folder",
        "run_years" => "simulate several years of a run folder, some at the same time",
        "build_system" => "build the network, units and hourly series without simulating",
        "run_script" => "run the model script with its folders in environment variables",
    ],
    "Check a run" => [
        "check_run" => "check a run's options and look for its input files",
        "ACORN.read_options" => "check a set of options and fill in the defaults",
        "ACORN.required_inputs" => "list every input file a run reads",
        "ACORN.missing_inputs" => "pick out the input files that are missing",
    ],
    "Emissions" => [
        "regional_co2_results" => "attribute the emissions of New York's consumption to its units and its imports",
        "co2_accounting" => "add up New York's emissions in CO2e under several accounting conventions",
        "ACORN.co2_summary" => "the totals of `regional_co2_results`, in tonnes of each gas",
        "ACORN.co2_hourly" => "the hourly values of `regional_co2_results`",
        "ACORN.read_upstream" => "read upstream emission factors from a CSV file",
        "ACORN.Convention" => "an accounting convention for `co2_accounting`",
        "regional_co2" => "attribute a region's emissions from plain hourly arrays, for any model's results",
        "ACORN.StorageStock" => "a region's storage, as an input of `regional_co2`",
        "hydrogen_balance" => "compare the hydrogen that curtailed energy could make with the hydrogen burned",
    ],
    "Reliability" => [
        "transmission_security_margin" => "compute New York City's hourly margin after the loss of two elements",
        "security_margin_summary" => "count the hours with a negative security margin, by season",
        "security_margin_days" => "list the days with the lowest security margin",
        "ACORN.NYC_CONTINGENCIES" => "the pairs of losses that the security margin uses for New York City",
        "limits_in_shedding" => "count the hours each transmission limit is reached while load is shed",
        "shedding_events" => "list the days on which each zone sheds load",
        "zone_pockets" => "find the groups of zones that limits cut off in each hour",
        "zone_pocket_summary" => "count the hours of each of those groups",
    ],
    "Prices" => [
        "price_summary" => "average each zone's prices by month, without the hours a penalty may set",
        "penalty_hours" => "flag the hours in which a penalty may set the prices",
        "nodal_prices" => "compute the hourly price at each bus",
    ],
    "Totals and comparing runs" => [
        "run_totals" => "list the totals of one or more runs, side by side",
        "compare_results" => "give the change in each total between two runs",
    ],
    "PowerSimulations' tables" => [
        "ACORN.read_table" => "read one of PowerSimulations' tables from a results folder",
        "ACORN.table_keys" => "list the names of those tables",
    ],
]

anchor(name) = replace(name, "ACORN." => "")

const API = """
```@meta
CurrentModule = ACORN
```

# API reference

ACORN is run through a script for now: [`run_year`](@ref) runs the model script, `src/FULL_SIMULATION.jl`, for one
weather year of a run folder. The model is not yet a set of functions that build, solve and return results in
memory. In practice:

- A run is a folder with a `simulation.json` file and input tables. Options are the keys of that file, and a call
  can replace any of them with a keyword ([Options](options.md)).
- A run writes a results folder, and `run_year` returns its path ([Outputs](outputs.md)). The functions below read
  that folder.
- By default the model runs in a separate Julia process. With `new_process=false`, and in `build_system`, it runs
  in your session, and its own variables stay in `Main`, where they replace any of yours with the same names.

The [tutorial](tutorial.md) shows a run and its results on the example. The functions marked `ACORN.` in the table
are not exported: call them with the module's name, as in `ACORN.read_options`.

## Functions by task

| Task | Function | What it is for |
|:---|:---|:---|
$(join(["| $(i == 1 ? task : "") | [`$(name)`](@ref $(anchor(name))) | $(what) |"
        for (task, rows) in API_GROUPS for (i, (name, what)) in enumerate(rows)], "\n"))

$(join(["## $(task)\n\n```@docs\n$(join([anchor(name) for (name, _) in rows], "\n"))\n```" for (task, rows) in API_GROUPS], "\n\n"))

## The module

```@docs
ACORN
```
"""

const INTERNALS = """
```@meta
CurrentModule = ACORN
```

# Internal functions

This page is for developers of ACORN.jl. It lists the docstrings of the package's other functions, types and
constants, in the order of the source files. They can change between versions without notice. The functions a user
calls are in the [API reference](api.md).

The model script's own functions (building the system, the model's formulations and the output files) are not part
of the package yet. Their docstrings are in the source files they are defined in.

```@autodocs
Modules = [ACORN]
Filter = x -> !any(y -> y === x, Main.ACORN_API)
```
"""

# The objects of the API page, which the developers' page leaves out
const ACORN_API = Any[ACORN; [getfield(ACORN, Symbol(anchor(name))) for (_, rows) in API_GROUPS for (name, _) in rows]]

rm(SRC; recursive=true, force=true)
mkpath(SRC)
foreach(p -> copy_page(p...), COPIED)
cp(joinpath(@__DIR__, "assets"), joinpath(SRC, "assets"))
write_tutorial(; run=!("draft" in ARGS))
write(joinpath(SRC, "api.md"), API)
write(joinpath(SRC, "internals.md"), INTERNALS)

makedocs(;
    sitename="ACORN.jl",
    modules=[ACORN],
    format=Documenter.HTML(;
        prettyurls=get(ENV, "CI", nothing) == "true",
        edit_link="main",
    ),
    pages=["Home" => "index.md",
           "Tutorial" => "tutorial.md",
           "User guide" => ["Running ACORN" => "running.md",
                            "Inputs" => "inputs.md",
                            "Options" => "options.md",
                            "Nuclear output" => "nuclear.md",
                            "Neighbors" => "neighbors.md",
                            "Outputs" => "outputs.md",
                            "Hourly results (zonal.nc)" => "zonal.md",
                            "Analysis scripts" => "analysis.md",
                            "Batch runs" => "batch.md"],
           "Design notes" => ["Options" => "design/options.md",
                              "Neighbors" => "design/neighbors.md",
                              "Outputs" => "design/outputs.md",
                              "Package" => "design/package.md"],
           "API reference" => "api.md",
           "For developers" => ["Internal functions" => "internals.md"]],
)

# makedocs takes the repository for its links from git; deploydocs needs it named
deploydocs(; repo="github.com/acorn-model/ACORN.jl.git", devbranch="main")
