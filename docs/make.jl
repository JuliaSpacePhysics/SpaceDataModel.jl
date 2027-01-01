using SpaceDataModel
using JuliaSpacePhysicsDocs
using Documenter

build_docs(
    SpaceDataModel;
    pages = [
        "Home" => "index.md",
        "Interface" => "interface.md",
        "Metadata Schemas" => "schema_guide.md",
        "API" => "api.md",
    ],
    evaluate = 0,
    checkdocs = :exports,
    warnonly = Documenter.except(:doctest),
)
