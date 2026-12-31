# Interface

## Implementing a data source

A `SpaceDataModel.DataSource` fetches data over `[t0, t1)`, returning an empty variable on gaps or throwing [`NoDataError`](@ref) when no schema is known.

An `AbstractDataset <: DataSource` adds lazy variable selection: `ds[var] isa DataSource`, and `getdata(ds[var], t0, t1)` must match `getdata(ds, t0, t1)[var]`.

```jldoctest
using Dates, SpaceDataModel
using SpaceDataModel: DataVariable

struct Magnetometer <: SpaceDataModel.AbstractDataset
    time::Vector{DateTime}
    components::Dict{String,Vector{Float64}}
end

function SpaceDataModel.getdata(ds::Magnetometer, t0::DateTime, t1::DateTime)
    i = findall(t -> t0 <= t < t1, ds.time)
    Dict(k => DataVariable(v[i]; time=ds.time[i]) for (k, v) in ds.components)
end

t = DateTime(2020)
ds = Magnetometer([t, t + Second(1)], Dict("Bx" => [2.0, 3.0], "By" => [0.5, 0.7]))
only(getdata(ds["Bx"], t, t + Second(1)))

# output
2.0
```

Extension points:

- **Endpoints**: type `(t0::DateTime, t1::DateTime)` for automatic `String`/`Date` parsing, or leave untyped to accept provider-native timestamps.
- **Per-variable reads/availability**: specialize [`getdata`](@ref) or [`available`](@ref) on `Product{YourDataset}` (e.g. direct column fetch or per-channel gaps).
- **Verification**: load `Test` and call `SpaceDataModel.Testing.test_dataset(ds, var, t0, t1; empty)`.

## Metadata

Generic functions to extend for custom data types:

```@docs; canonical=false
getmeta
setmeta
setmeta!
```

## Time series

See [`AbstractDataVariable`](@ref) for what a variable type defines.

```@docs; canonical=false
SpaceDataModel.mask_invalid
SpaceDataModel.mask_invalid!
SpaceDataModel.ValidityChecks
```

## References

- [DataAPI.jl](https://github.com/JuliaData/DataAPI.jl): A data-focused namespace for packages to share functions
