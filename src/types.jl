"""
    DataSource

A source of data over a time range. See [Implementing a data source](@ref).
"""
abstract type DataSource end

"""
    NoDataError(msg)

Thrown when a source has no data over the requested range and cannot materialize an empty result.
"""
struct NoDataError <: Exception
    msg::String
end
Base.showerror(io::IO, e::NoDataError) = print(io, "NoDataError: ", e.msg)

_isnodata(::NoDataError) = true
_isnodata(e::CapturedException) = _isnodata(e.ex)
_isnodata(e::TaskFailedException) = _isnodata(e.task.exception)
_isnodata(e::CompositeException) = !isempty(e.exceptions) && all(_isnodata, e.exceptions)
_isnodata(_) = false

# Public wrapper methods would compete with provider overrides on two axes
# (source and endpoint types). Try defaults only after dispatch on normalized times.
_default(f, x, t0, t1; kw...) = throw(ArgumentError(
    "$f not defined for $(typeof(x)); define $f(::$(typeof(x)), t0::DateTime, t1::DateTime)"))

for f in (:getdata, :available, :remotefiles)
    @eval function $f(x::DataSource, t0, t1; kwargs...)
        from, to = _time(t0), _time(t1)
        from === t0 && to === t1 && return _default($f, x, t0, t1; kwargs...)
        return $f(x, from, to; kwargs...)
    end
end
function getdata(x::DataSource, trange::Union{Tuple,Pair,AbstractVector}; kwargs...)
    Base.depwarn("`getdata(x, span)` is deprecated; use `getdata(x, span...)`.", :getdata)
    return getdata(x, trange...; kwargs...)
end
(x::DataSource)(args...; kwargs...) = getdata(x, args...; kwargs...)
"""
    AbstractDataset <: DataSource

A `DataSource` whose data is indexable by variable name `ds[var]`.
"""
abstract type AbstractDataset <: DataSource end

"""
    Registry(name, datasets; defaults=(;), metadata=NoMetadata(), kw...)

A relation of [`Dataset`](@ref)s: rows sharing a selector vocabulary. 
A mission, an instrument, or any other grouping is a `Registry`.
"""
struct Registry{D,MD}
    name::String
    datasets::D
    metadata::MD
    defaults::Selectors
end

function Registry(; name="", datasets=[], metadata=NoMetadata(), defaults=(;), kwargs...)
    Registry(name, datasets, _mergemeta(metadata, kwargs), Selectors(defaults))
end
Registry(name, datasets; kw...) = Registry(; name, datasets, kw...)

Base.getindex(reg::Registry; kw...) = select(reg, Selectors(kw))
Base.keys(reg::Registry) = [name(ds) for ds in values(reg)]
Base.values(reg::Registry) = values(reg.datasets)

function Base.getindex(reg::Registry, id::AbstractString)
    for ds in values(reg)
        name(ds) == id && return ds
    end
    _unknown_id(name(reg), keys(reg), id)
end

@noinline function _unknown_id(label, ids, id)
    near = filter(k -> occursin(lowercase(id), lowercase(k)), ids)
    hint = isempty(near) ? "$(length(ids)) ids, e.g. $(join(first(ids, 5), ", "))" : "did you mean $(join(first(near, 10), ", "))?"
    throw(ArgumentError("$label: no id $(repr(id)); $hint"))
end
