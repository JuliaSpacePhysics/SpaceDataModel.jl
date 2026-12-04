# Interface
name(v) = @getproperty v (:name,) getmeta(v, "name", "")

# Dimension
# https://rafaqz.github.io/DimensionalData.jl/stable/api/dimensions
"""
    dims(x)
    dims(x, i)
    dims(x, name)

The dimensions of object `x`, its `i`-th dimension, or the dimension associated with the given `name` (a string or `Symbol`).
A dimension without coordinates is `nothing`, the default (see [`AbstractDataVariable`](@ref) for its `dims` field default).

A dimension may be time-varying or dependent on other dimensions; in such cases,
the effective size of the corresponding array dimension `ndims` can be greater than 1.
"""
function dims end

dims(x) = ntuple(i -> dims(x, i), ndims(x))
dims(x, i) = nothing

dims(x, s::Union{AbstractString, Symbol}) = dims(x, @something _dimnum(x, s) error("Dimension $s not found"))
_dimnum(x, s) = findfirst(i -> _isnamed(dims(x, i), s), 1:ndims(x))
_isnamed(c, s) = _samename(name(c), s)
_samename(n::Union{AbstractString, Symbol}, s) = (ns = string(n); !isempty(ns) && ns == string(s))
_samename(_, _) = false

# DEPEND_1 is the first non-time dimension, wherever time is stored; `nothing` for a time series vector.
depend_1_dimnum(x) = ndims(x) - hastimedim(x) < 1 ? nothing : tdimnum(x) == 1 ? 2 : 1
function depend_1(x)
    d = depend_1_dimnum(x)
    return isnothing(d) ? nothing : dims(x, d)
end

"""
    coords(x)
    coords(x, name)

Coordinates of `x` besides its [`dims`](@ref), `axes => values` with `axes` a tuple, e.g. the labels of a dimension that has values;
or the values of the one named `name` (a string or `Symbol`), throwing a `KeyError` if none matches and an `ArgumentError` if several do.
"""
coords(x) = ()
function coords(x, s::Union{AbstractString, Symbol})
    found = nothing
    for c in coords(x)
        _isnamed(last(c), s) || continue
        isnothing(found) || _dupcoord(x, s)
        found = c
    end
    isnothing(found) && throw(KeyError(s))
    return last(found)
end
@noinline _dupcoord(x, s) = throw(ArgumentError("coordinates along axes $(join((first(c) for c in coords(x) if _isnamed(last(c), s)), ", ")) are all named $s"))

# A DEPEND_1 of strings names its entries. Dimensions follow slicing, so the labels stay aligned.
dimlabels(x) = x isa AbstractArray ? _strings(depend_1(x)) : nothing
_strings(c) = c isa AbstractVector{<:AbstractString} ? c : nothing

"""
    getmeta(x)

Get metadata for object `x`. If `x` does not have metadata, return `NoMetadata()`. 

"""
getmeta(x) = @getproperty x (:meta, :metadata) NoMetadata()
getmeta(x::AbstractDict) = x

# String and Symbol keys are interchangeable on metadata keyed by one of them
_metakey(::Union{NamedTuple, AbstractDict{Symbol}}, key::String) = Symbol(key)
_metakey(::AbstractDict{String}, key::Symbol) = String(key)
_metakey(_, key) = key

# like `get`, with a safety net for key-type mismatches
# (some AbstractDicts, e.g. JSON.Object, error instead of returning default)
_get(x, key, default) = get(x, _metakey(x, key), default)
_get(x::AbstractDict, key, default) = (k = _metakey(x, key)) isa keytype(x) ? get(x, k, default) : default

"""
    getmeta(x, key, default=nothing)

Get metadata value associated with `key` for object `x`, or `default` if `key` is not present.
"""
getmeta(x, key, default = nothing) = _get(getmeta(x), key, default)

const meta = getmeta # not exported (to be removed)

units(v) = get_schema(v)(v, :unit)

"""
    setmeta!(x, key => value, ...; symbolkey => value2, ...)
    setmeta!(x, dict::AbstractDict)

Update metadata for object `x` in-place and return `x`; throws a `MethodError` if the metadata does not support `setindex!` (use `setmeta` then).
On String- or Symbol-keyed metadata, keys are converted to that key type.

# Examples
```julia
setmeta!(x, "UNITS" => "m/s", :source => "sensor")
setmeta!(x, Dict("UNITS" => "m/s"))
setmeta!(x; units = "m/s", calibrated = true)
```
"""
function setmeta!(x, args...; kw...)
    m = getmeta(x)
    for (k, v) in _entries(args, kw)
        m[_metakey(m, k)] = v
    end
    return x
end

"""
    setmeta(x, args...; kw...)

Like [`setmeta!`](@ref) but returns a copy of `x` with updated metadata, leaving `x` unchanged.
"""
function setmeta(x, args...; kw...)
    m = getmeta(x)
    metadata = _mergemeta(m, _entries(args, kw))
    metadata === m && m isa AbstractDict && (metadata = copy(m))
    return setproperties(x, (; metadata))
end

# Keys follow `m`'s key type; a plain `merge` would widen e.g. `Dict{String}` to `Any` with Symbol kwargs, even empty ones.
# Returns `m` itself when there are no entries.
function _mergemeta(m, entries)
    updates = Dict(_metakey(m, k) => v for (k, v) in entries)
    return isempty(updates) ? m : _merge(m, updates)
end

_entries(args, kw) = (kv for a in (args..., kw) for kv in _pairs(a))
_pairs(p::Pair) = (p,)
_pairs(x) = pairs(x)
