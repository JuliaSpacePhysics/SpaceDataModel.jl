"""
    Product(dataset, variable; metadata=NoMetadata(), kw...)

A `variable` of a `dataset`: with optional layered metadata (e.g. a plot label override).
"""
struct Product{D,V,MD} <: DataSource
    dataset::D
    variable::V
    metadata::MD
end

Product(dataset, variable; metadata=NoMetadata(), kwargs...) =
    Product(dataset, variable, _mergemeta(metadata, kwargs))

Base.parent(p::Product) = p.dataset
name(p::Product) = getmeta(p, "name", p.variable)
_default(::typeof(getdata), p::Product, t0, t1; kwargs...) = getdata(parent(p), t0, t1; kwargs...)[p.variable]
_default(f, p::Product, t0, t1; kwargs...) = f(parent(p), t0, t1; kwargs...)


"""
    Transformed(f, source; metadata=NoMetadata(), kw...)

A derived product: [`getdata`](@ref) materializes `source` and applies `f` to the result.
"""
struct Transformed{F,S,MD} <: DataSource
    f::F
    source::S
    metadata::MD
end

Transformed(f, source; metadata=NoMetadata(), kwargs...) =
    Transformed(f, source, _mergemeta(metadata, kwargs))

getdata(t::Transformed, t0, t1; kwargs...) = t.f(getdata(t.source, t0, t1; kwargs...))
available(t::Transformed, t0, t1; kwargs...) = available(t.source, t0, t1; kwargs...)
remotefiles(t::Transformed, t0, t1; kwargs...) = remotefiles(t.source, t0, t1; kwargs...)

∘(f, s::DataSource) = Transformed(f, s)
∘(f, t::Transformed) = Transformed(f ∘ t.f, t.source, t.metadata)
