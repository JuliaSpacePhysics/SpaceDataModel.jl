module SpaceDataModel
using ConstructionBase: ConstructionBase, setproperties
import TimeseriesUtilities: axiskeys, dimnum, rebuild, rekey, tdimnum, times, unwrap
import Base: ∘
using Base: @propagate_inbounds

export Registry, Dataset, Archive, Product, Transformed, NoDataError
export AbstractDataVariable
export getdata, trygetdata, available, remotefiles
export getmeta, setmeta!, setmeta, units
export getdim
VERSION >= v"1.11" && eval(Meta.parse("public NoMetadata, OverlayDict"))

# API

"""
    getdata(x, t0, t1; kwargs...)

Fetch `x` over `[t0, t1)`. Data sources also accept `x(t0, t1)`.
For sub-millisecond bounds use provider-native timestamps.

Gaps yield empty variables or [`NoDataError`](@ref) if the schema is unknown. See [`trygetdata`](@ref).
Plain functions receive arguments unchanged.
"""
function getdata end
getdata(f::Function, args...; kwargs...) = f(args...; kwargs...)

"""
    trygetdata(args...; kwargs...)

Like [`getdata`](@ref), but return `nothing` when [`NoDataError`](@ref) is thrown.
Other errors propagate.
"""
function trygetdata(x, args...; kwargs...)
    try
        getdata(x, args...; kwargs...)
    catch e
        _isnodata(e) || rethrow()
        return nothing
    end
end

"""
    available(x, t0, t1; kwargs...)

Times at which `x` has data over `[t0, t1)`, at the source's resolution. File archives
give the start of each published file, so the first may precede `t0`.
"""
function available end

"""
    remotefiles(x, t0, t1; version="*", refresh=false, dir=datadir(), kw...) :: Vector{String}

URLs of the source files covering `[t0, t1)`; steps with no published file are dropped.

`version` defaults to the highest listed, see [`resolve_url`](@ref). `refresh=true` rereads
directory listings, otherwise kept for the session. `kw` fill the [`FilePattern`](@ref)'s placeholders.
"""
function remotefiles end

module Testing
function test_dataset end
end

include("utils.jl")
include("metadata.jl")
include("filepattern.jl");  export FilePattern
include("selectors.jl")
include("types.jl")
include("select.jl")
include("dataset.jl")
include("product.jl")
include("variable_interface.jl")
const getdim = dims
include("variable.jl")
include("mask.jl")

include("schemas/schema.jl"); export get_schema, SchemaDict

include("times.jl");        using .Times
include("timeseries.jl")
include("remote.jl");       export localize, resolve_url
include("s3.jl");           using .S3: S3Listing; export S3Listing

include("show.jl")
include("workload.jl")

end
