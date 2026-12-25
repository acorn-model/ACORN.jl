# Writes docs/assets/workflow.svg: how weather and a portfolio become ACORN's inputs, and what a run writes.
#
#     julia docs/figures/workflow_diagram.jl
#
# The fills are light tints from the Okabe-Ito palette. Each column also has a heading, so that the diagram reads
# without the colors.

const OUT = joinpath(@__DIR__, "..", "assets", "workflow.svg")
const WIDTH, HEIGHT = 1000, 600
const FILLS = Dict("given" => "#FBE9C6", "series" => "#D6ECF8", "model" => "#D3EFE3", "results" => "#F3D9E6")
const STROKE, TEXT, NOTE = "#444444", "#111111", "#444444"

const PARTS = String[]

escape(text) = replace(text, "&" => "&amp;", "<" => "&lt;", ">" => "&gt;")

# A rounded box with a bold title, plain lines and an italic note (the package or script that makes it)
function box(x, y, w, h, kind, title, lines, note=nothing)
    push!(PARTS, """<rect x="$x" y="$y" width="$w" height="$h" rx="8" fill="$(FILLS[kind])" stroke="$STROKE"/>""")
    ty = y + 22
    push!(PARTS, """<text x="$(x + 12)" y="$ty" font-weight="bold" fill="$TEXT">$(escape(title))</text>""")
    for line in lines
        ty += 18
        push!(PARTS, """<text x="$(x + 12)" y="$ty" fill="$TEXT">$(escape(line))</text>""")
    end
    if note !== nothing
        ty += 18
        push!(PARTS, """<text x="$(x + 12)" y="$ty" font-style="italic" fill="$NOTE">$(escape(note))</text>""")
    end
end

arrow(x1, y1, x2, y2) =
    push!(PARTS, """<line x1="$x1" y1="$y1" x2="$x2" y2="$y2" stroke="$STROKE" stroke-width="1.5" """ *
                 """marker-end="url(#head)"/>""")

heading(x, text) =
    push!(PARTS, """<text x="$x" y="28" font-size="15" font-weight="bold" fill="$TEXT">$(escape(text))</text>""")

heading(20, "You choose")
heading(240, "Inputs to a run")
heading(560, "ACORN.jl")
heading(800, "Results, per year")

box(20, 50, 180, 118, "given", "A weather year",
    ["hourly temperature,", "wind, sunlight and", "river flow, observed or", "from a climate model"])
box(20, 440, 180, 118, "given", "A portfolio",
    ["generators, storage,", "network limits and", "load growth, for New", "York and its neighbors"])

const SERIES = [
    ("Load by zone", "four components, each scaled", "NYLoadModel.jl"),
    ("Wind and solar output", "hourly capacity factors by unit", "GridWeather.jl"),
    ("Hydro output", "hourly, or energy per period", "a series for each plant"),
    ("Line and interface ratings", "optional, hourly", "preprocessing/make_ratings.py"),
    ("Thermal capacity and outages", "optional, by air temperature", "an hourly temperature series"),
]
for (i, (title, line, note)) in enumerate(SERIES)
    y = 50 + 82 * (i - 1)
    box(240, y, 270, 72, "series", title, [line], note)
    arrow(200, 109, 238, y + 36)
    arrow(510, y + 36, 558, 270 + (y - 50) / 10)
end
box(240, 468, 270, 90, "given", "The run folder",
    ["unit tables, network, limits", "and options (simulation.json)"], "by hand, or GenXTools.jl from GenX")
arrow(200, 499, 238, 510)
arrow(510, 510, 558, 330)

box(560, 175, 200, 250, "model", "One optimization a day",
    ["least-cost hourly dispatch", "for the next 48 hours:", "", "• load met, or shed at a cost", "• DC power flow",
     "• interface and tie limits", "• reserves", "• storage and hydro", "", "The first 24 hours are",
     "kept. Storage levels", "pass to the next day."])
arrow(760, 300, 798, 300)

box(800, 175, 180, 250, "results", "Hourly, by zone",
    ["generation by type,", "storage, load, flows,", "unserved energy,", "curtailment, CO2,", "costs and prices",
     "(zonal.nc)", "", "Totals by unit", "(unit_summary.csv)", "", "Flows on lines,", "interfaces and ties"])
box(800, 455, 180, 68, "results", "Analysis scripts", ["emissions, prices,", "security margin, ..."])
arrow(890, 425, 890, 453)

write(OUT, """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $WIDTH $HEIGHT" width="$WIDTH" height="$HEIGHT"
     font-family="Helvetica, Arial, sans-serif" font-size="13" role="img"
     aria-label="How weather and a portfolio become ACORN's inputs, and what a run writes">
<defs><marker id="head" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto">
<path d="M0,0 L10,5 L0,10 z" fill="$STROKE"/></marker></defs>
<rect width="$WIDTH" height="$HEIGHT" fill="white"/>
$(join(PARTS, "\n"))
</svg>
""")
