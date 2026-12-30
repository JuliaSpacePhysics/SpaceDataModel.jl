struct Dataset{S,B,MD} <: AbstractDataset
    name::String
    selectors::S
    source::B
    metadata::MD
end

"""
    Dataset(name, source; selectors=(;), metadata=NoMetadata(), kw...)

A `name`d dataset with domains for its selectors and a source that materializes it
over a time range via [`getdata`](@ref).

`selectors` maps each selector name to its domain: a single value, a collection, or `Any` for open. Values are spelled as strings.

`name` may carry `{selector}` placeholders, filled when selection pins open domains; a source templates itself the same way.
"""
Dataset(name, source; selectors=(;), metadata=NoMetadata(), kwargs...) =
    Dataset(String(name), Selectors(selectors), source, _mergemeta(metadata, kwargs))

Base.getindex(ds::AbstractDataset, var::Union{AbstractString,Symbol}) = Product(ds, var)

selectors(ds) = ds.selectors

_getdata(ds::Dataset, t0, t1; kwargs...) = getdata(ds.source, t0, t1; kwargs...)
trygetdata(ds::Dataset, args...; kwargs...) = trygetdata(ds.source, args...; kwargs...)

available(ds::Dataset, args...; kwargs...) = available(ds.source, args...; kwargs...)
remotefiles(ds::Dataset, args...; kwargs...) = remotefiles(ds.source, args...; kwargs...)

"""
    Archive(pattern, reader=(paths, t0, t1; kw...) -> paths; list=nothing)

A source mirroring a URL-per-step archive: [`remotefiles`](@ref) enumerates,
[`localize`](@ref) caches, `reader` opens and returns data over `[t0, t1)`.

`list` overrides directory listing when resolving wildcards (see [`resolve_url`](@ref)).

[`getdata`](@ref) and [`trygetdata`](@ref) take `version`, `refresh`, `dir`, `update`
and `ntasks` for those two steps and pass other keywords to `reader`.

If no files resolve, `getdata` throws and `trygetdata` returns `nothing`.
"""
struct Archive{P,R,L} <: DataSource
    pattern::P
    reader::R
    list::L
end

_default_reader(paths, t0, t1) = paths
Archive(pattern, reader=_default_reader; list=nothing) = Archive(pattern, reader, list)

function _getdata(a::Archive, t0, t1, onempty=_no_files;
                  version="*", refresh=false, dir=datadir(), update=false, ntasks=4, kw...)
    urls = remotefiles(a, t0, t1; refresh, version, dir)
    isempty(urls) && return onempty(a.pattern, t0, t1; version)
    paths = localize(urls; dir, update, ntasks)
    return a.reader(paths, t0, t1; kw...)
end

trygetdata(a::Archive, t0, t1; kw...) =
    _getdata(a, _time(t0), _time(t1), Returns(nothing); kw...)

# The default `==` is `===`, which compares mutable fields (vectors, dicts) by identity.
# `isequal` defaults to `==`, which disagrees with `hash` on NaN and signed-zero fields.
const _ByField = Union{DatePart, FilePattern, Dataset, Archive}
_fields(x::_ByField) = ntuple(i -> getfield(x, i), nfields(x))
Base.:(==)(a::_ByField, b::_ByField) = typeof(a) === typeof(b) && _fields(a) == _fields(b)
Base.isequal(a::_ByField, b::_ByField) = typeof(a) === typeof(b) && isequal(_fields(a), _fields(b))
Base.hash(x::_ByField, h::UInt) = hash(_fields(x), hash(typeof(x), h))

available(a::Archive, args...; list=a.list, kw...) = available(a.pattern, args...; list, kw...)
remotefiles(a::Archive, args...; list=a.list, kw...) = remotefiles(a.pattern, args...; list, kw...)

# Selection pins a dataset by rebuilding its source with the pinned values (`pin`).
_bind(src, fills) = src
_bind(a::Archive, fills) = Archive(_bind(a.pattern, fills), a.reader, a.list)

Base.show(io::IO, ds::Dataset) = print(io, name(ds), " ", selectors(ds))
