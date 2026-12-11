using Documenter
using AtlasUtilities

DocMeta.setdocmeta!(AtlasUtilities, :DocTestSetup, :(using AtlasUtilities); recursive = true)

makedocs(;
    modules = [AtlasUtilities],
    checkdocs = :exports,   # internal helpers have docstrings too, not all of them belong on the page
    sitename = "AtlasUtilities.jl",
    authors = "Jonathan Mattingly",
    repo = Documenter.Remotes.GitHub("jonmjonm", "AtlasUtilities.jl"),
    format = Documenter.HTML(;
        canonical = "https://jonmjonm.github.io/AtlasUtilities.jl",
        edit_link = "main",
        assets = String[],
    ),
    pages = [
        "Home" => "index.md",
        "Library" => [
            "Reference guide" => "library.md",
            "Relabeling specification" => "relabel.md",
            "API" => "api.md",
        ],
        "Command line (`mapatlas`)" => [
            "Overview and installation" => "cli/index.md",
            "Inspecting and converting" => "cli/inspect.md",
            "Relabeling" => "cli/relabel.md",
            "Adding map data" => "cli/add.md",
            "Extracting data" => "cli/extract.md",
            "Viewing and movies" => "cli/view.md",
        ],
        "Example atlases" => "examples.md",
        "Development" => "development.md",
    ],
)

deploydocs(; repo = "github.com/jonmjonm/AtlasUtilities.jl", devbranch = "main")
