"""
    ValidityChecks(T, fillval, validmin, validmax)
    ValidityChecks(x; fillval, validmin, validmax, dims = nothing)

Fill value and valid range `[validmin, validmax]` of data with `Real` element type `T`. Each is a value, a vector of one value per component, or
`nothing` to disable it. For `x`, `T = eltype(x)` and each defaults to its schema value (`get_schema(x)`); a uniform schema vector acts
as one value. Other vectors must match the component count along `dims` (by default `depend_1`) or are ignored.
"""
struct ValidityChecks{C}
    fillval::Vector{C}
    validmin::Vector{C}
    validmax::Vector{C}
    function ValidityChecks{C}(fillval, validmin, validmax) where {C}
        c = new{C}(fillval, validmin, validmax)
        n = _ncomponents(c)
        all(v -> length(v) in (1, n), _fields(c)) || throw(DimensionMismatch("incompatible component counts"))
        return c
    end
end

# Checks compare in the data's float type `C`: rounding a fill value to it matches a Float64 FILLVAL
# against Float32 data. Absent checks are a never-matching fill or unreachable bounds rather than
# `nothing`, keeping one type, and one set of compiled kernels, per `C`.
function ValidityChecks(::Type{T}, fillval, validmin, validmax) where {T <: Real}
    C = _float(T)
    return ValidityChecks{C}(_vec(C, fillval, C(NaN)), _vec(C, validmin, typemin(C)), _vec(C, validmax, typemax(C)))
end

function ValidityChecks(x; dims::Union{Nothing, Integer} = nothing, fillval = _schema_check(x, :fillval, dims), validmin = _schema_check(x, :validmin, dims), validmax = _schema_check(x, :validmax, dims))
    return ValidityChecks(eltype(x), fillval, validmin, validmax)
end

_schema_check(x, key, dims) = _fit(get_schema(x)(x, key), _ncomponents(x, dims))

function _ncomponents(x, dims)
    d = isnothing(dims) ? depend_1_dimnum(x) : dims
    return isnothing(d) ? 1 : size(x, d)
end

# Some CDAWeb masters give a length matching no dimension
function _fit(v, n)
    v isa AbstractVector && length(v) > 1 || return v
    allequal(v) && return first(v)
    return length(v) == n ? v : nothing
end

_fields(c::ValidityChecks) = (c.fillval, c.validmin, c.validmax)
function _ncomponents(c::ValidityChecks)
    vs = _fields(c)
    i = findfirst(v -> length(v) != 1, vs)
    return isnothing(i) ? 1 : length(vs[i])
end
Base.getindex(c::ValidityChecks{C}, i) where {C} = ValidityChecks{C}(map(v -> length(v) == 1 ? v : v[i isa Integer ? (i:i) : i], _fields(c))...)

"""
    mask_invalid(A; fillval, validmin, validmax, dims = nothing)
    mask_invalid(A, checks::ValidityChecks, dims = nothing)

Copy of `A` with elements equal to `fillval` or outside `[validmin, validmax]` replaced by `NaN`; see
[`ValidityChecks`](@ref) for their defaults and forms. For per-component checks, `dims` is a single axis number.
It defaults to `depend_1`, the first non-time dimension.

Mask before arithmetic or unit conversion: metadata describes stored values.

Int8/UInt8, Int16/UInt16 and Float16 promote to Float32, wider integers to Float64, so Int64/UInt64 beyond 2^53
compare after rounding. Non-`Real` arrays are returned unchanged by the keyword form. A `PermutedDimsArray` gives one
with the same permutation.
"""
mask_invalid(A; dims = nothing, kw...) = eltype(A) <: Real ? mask_invalid(A, ValidityChecks(A; dims, kw...), dims) : A
mask_invalid(A, c::ValidityChecks, dims = nothing) = mask_invalid!(_similar(A, _float(eltype(A))), A, c, dims)

# Same memory order as `A`: a copy in another order is a transpose, far slower than the masking.
_similar(A::PermutedDimsArray{<:Any, N, perm}, ::Type{F}) where {N, perm, F} = PermutedDimsArray(similar(parent(A), F), perm)
_similar(A, ::Type{F}) where {F} = similar(A, F)

"""
    mask_invalid!(B, A; fillval, validmin, validmax, dims = nothing)
    mask_invalid!(B, A, checks::ValidityChecks, dims = nothing)

[`mask_invalid`](@ref) written into `B`, which may be `A`.
"""
mask_invalid!(B::AbstractArray, A::AbstractArray; dims = nothing, kw...) = mask_invalid!(B, A, ValidityChecks(A; dims, kw...), dims)

function mask_invalid!(B::AbstractArray, A::AbstractArray, c::ValidityChecks, dims = nothing)
    size(B) == size(A) || throw(DimensionMismatch("source and destination sizes differ"))
    _mask_invalid!(_storage(B), _storage(A), c, _component_dim(A, _ncomponents(c), dims))
    return B
end

# A variable's Cartesian indexing would make the kernels' `reshape` a slow `ReshapedArray`.
_storage(A::AbstractDataVariable) = _storage(parent(A))
_storage(A) = A

# Like xarray's CF decoding: Float16 overflows sums past 65504.
_float(::Type{<:Union{Int8, UInt8, Int16, UInt16, Float16}}) = Float32
_float(::Type{T}) where {T} = float(T)

_vec(::Type{C}, ::Nothing, default) where {C} = C[default]
_vec(::Type{C}, v::AbstractVector, default) where {C} = C[_check(C, x, default) for x in v]
_vec(::Type{C}, x, default) where {C} = C[_check(C, x, default)]

# Some CDAWeb masters store checks of numeric data as strings ("-1.00E+31", "1997, 146, 0")
_check(::Type{C}, x, _) where {C} = C(x)
_check(::Type{C}, x::AbstractString, default) where {C} = something(tryparse(C, x), default)
_check(::Type{C}, ::Dates.AbstractTime, default) where {C} = default

_component_dim(A, n, d::Integer) = Int(d)
function _component_dim(A, n, ::Nothing)
    n == 1 && return 1
    d = depend_1_dimnum(A)
    !isnothing(d) && size(A, d) == n && return d
    throw(DimensionMismatch(lazy"$n components do not match `depend_1` of an array of size $(size(A))"))
end

# Mask the parents in memory order.
function _mask_invalid!(B::PermutedDimsArray{<:Any, N, perm}, A::PermutedDimsArray{<:Any, N, perm}, c, d) where {N, perm}
    _mask_invalid!(parent(B), parent(A), c, perm[d])
    return B
end

# Reshaped so the kernels compile once whatever `ndims(A)`: (before, components, after), or a vector for tiling.
function _mask_invalid!(B, A, c, d)
    # On storage, where `dataids` see the memory and `copy` keeps the type.
    B !== A && Base.mightalias(B, A) && return _mask_invalid!(B, copy(A), c, d)
    n = _ncomponents(c)
    sz(r) = (p = 1; for i in r; p *= size(A, i); end; p)
    shape = n == 1 ? (length(A), 1, 1) : (sz(1:(d - 1)), size(A, d), sz((d + 1):ndims(A)))
    n in (1, shape[2]) || throw(DimensionMismatch(lazy"$n components along dimension $d of an array of size $(size(A))"))
    f, lo, hi = _fill_to_compare(c, n), c.validmin, c.validmax
    if shape[1] == 1 && n > 1
        _mask_tiled!(vec(B), vec(A), n, f, lo, hi)
    else
        _mask_kernel!(reshape(B, shape), reshape(A, shape), f, lo, hi)
    end
    return B
end

_outside(y, l, h) = (y < l) | (y > h)

# NaN data failing every comparison stays NaN anyway.
@inline function _masked(::Type{F}, ::Type{C}, x, f, l, h) where {F, C}
    y = C(x)
    return ifelse(_isfill(y, f) | _outside(y, l, h), F(NaN), F(x))
end

_isfill(y, f) = y == f
_isfill(y, ::Nothing) = false

# `nothing` if the range check already masks the fill, as for most CDAWeb data: the kernels then compile without
# the fill comparison. A runtime flag in the loop would break vectorization.
function _fill_to_compare(c::ValidityChecks, n)
    for i in 1:n
        f, l, h = map(v -> _component(v, i), _fields(c))
        isnan(f) || _outside(f, l, h) || return c.fillval
    end
    return nothing
end

_component(v, c) = length(v) == 1 ? v[1] : v[c]
_component(::Nothing, c) = nothing

function _mask_kernel!(B::AbstractArray{F, 3}, A::AbstractArray{<:Any, 3}, fill, lo::Vector{C}, hi::Vector{C}) where {F, C}
    @inbounds for k in axes(A, 3), c in axes(A, 2)
        f, l, h = map(v -> _component(v, c), (fill, lo, hi))
        @simd ivdep for i in axes(A, 1)
            B[i, c, k] = _masked(F, C, A[i, c, k], f, l, h)
        end
    end
    return B
end

function _tile(v, L)
    out = similar(v, L)
    for i in 1:length(v):L
        copyto!(out, i, v, 1, length(v))
    end
    return out
end
_tile(::Nothing, L) = nothing

# Components along the first dimension (ISTP layout) would make the kernel's inner loop one element
# long, too short to vectorize; checks repeated over tiles of whole records keep it contiguous.
function _mask_tiled!(B::AbstractArray{F}, A, n, fill, lo::Vector{C}, hi::Vector{C}) where {F, C}
    L = n * cld(64, n)
    f, l, h = map(v -> _tile(v, L), (fill, lo, hi))
    N = length(A)
    @inbounds for s in 0:L:(N - 1)
        @simd ivdep for j in 1:min(L, N - s)
            B[s + j] = _masked(F, C, A[s + j], isnothing(f) ? f : f[j], l[j], h[j])
        end
    end
    return B
end
