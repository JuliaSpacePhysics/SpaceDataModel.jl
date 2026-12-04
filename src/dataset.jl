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

available(ds::Dataset, args...; kwargs...) = available(ds.source, args...; kwargs...)
remotefiles(ds::Dataset, args...; kwargs...) = remotefiles(ds.source, args...; kwargs...)

"""
    Archive(pattern, reader=(paths, t0, t1; kw...) -> paths)

A source mirroring a URL-per-step archive: [`remotefiles`](@ref) enumerates,
[`localize`](@ref) caches, `reader` opens and returns data over `[t0, t1)`.

[`getdata`](@ref) takes `version`, `refresh`, `dir`, `update` and `ntasks` for those two steps and
passes other keywords to `reader`. It throws if the range has no published file.
"""
struct Archive{P,R} <: DataSource
    pattern::P
    reader::R
end

Archive(pattern) = Archive(pattern, (paths, t0, t1) -> paths)

function _getdata(a::Archive, t0, t1; version="*", refresh=false, dir=datadir(), update=false, ntasks=4, kw...)
    urls = remotefiles(a, t0, t1; refresh, version, dir)
    isempty(urls) && _no_files(a.pattern, t0, t1; version)
    paths = localize(urls; dir, update, ntasks)
    return a.reader(paths, t0, t1; kw...)
end

# The default `==` is `===`, which compares mutable fields (vectors, dicts) by identity.
# `isequal` defaults to `==`, which disagrees with `hash` on NaN and signed-zero fields.
for T in (:DatePart, :FilePattern, :Dataset, :Archive)
    @eval Base.:(==)(a::$T, b::$T) = eqfields(a, b)
    @eval Base.isequal(a::$T, b::$T) = eqfields(a, b, isequal)
    @eval Base.hash(x::$T, h::UInt) = hashfields(x, h)
end

available(a::Archive, args...; kw...) = available(a.pattern, args...; kw...)
remotefiles(a::Archive, args...; kw...) = remotefiles(a.pattern, args...; kw...)

# Selection pins a dataset by rebuilding its source with the pinned values (`pin`).
_bind(src, fills) = src
_bind(a::Archive, fills) = Archive(_bind(a.pattern, fills), a.reader)

Base.show(io::IO, ds::Dataset) = print(io, name(ds), " ", selectors(ds))
