# Writes docs/options.md and runs/example.toml from the table of options, OPTIONS in src/options.jl. From the repository
# root:
#
#     julia --project=. scripts/write_options_page.jl
import ACORN

ACORN.write_options_page()
println("wrote docs/options.md and runs/example.toml")
