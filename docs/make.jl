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
                                  r"\]\(([a-z_]+\.md)\)" => s"](../docs/\1)")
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
        # run_year prints two lines per run with the folders it writes to, which are temporary folders of this computer
        filter!(o -> !(get(o, "output_type", "") == "stream" && occursin(r"^\d{4}: running;", join(o["text"]))),
                outputs)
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
    copy_page(page, source)

Write `source` (a path relative to the repository root) to docs/src/`page`, with its dollar signs escaped
(`escape_dollars`), its relative links pointed at the site's pages (`site_link`), and the site's "Edit on GitHub" link
pointed at `source`.
"""
function copy_page(page, source)
    text = escape_dollars(read(joinpath(ROOT, source), String))
    text = replace(text, r"(?<=\]\()[^()\s]+(?=\))" => link -> site_link(link, page, source))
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

const API = """
# API reference

The docstrings of the package `ACORN`. For now the package runs the model script, `src/FULL_SIMULATION.jl`, whose own
functions (building the system, the model's formulations and the output files) are documented in its source files;
[Package design](design/package.md) sets the order in which they become the package's functions.

## Exported

```@autodocs
Modules = [ACORN]
Private = false
```

## Internal

```@autodocs
Modules = [ACORN]
Public = false
```
"""

rm(SRC; recursive=true, force=true)
mkpath(SRC)
foreach(p -> copy_page(p...), COPIED)
cp(joinpath(@__DIR__, "assets"), joinpath(SRC, "assets"))
write_tutorial(; run=!("draft" in ARGS))
write(joinpath(SRC, "api.md"), API)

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
           "API reference" => "api.md"],
)

# makedocs takes the repository for its links from git; deploydocs needs it named
deploydocs(; repo="github.com/acorn-model/ACORN.jl.git", devbranch="main")
