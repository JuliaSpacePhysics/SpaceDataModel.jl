@testitem "Registry selection and filterings" begin
    using SpaceDataModel: select, selectors, vocabulary, FilePattern
    using Dates
    hz = Dataset("hz_{rate}", Archive(FilePattern("{probe|U}/{probe}_{rate}_{coord}_{t:yyyymmdd}.cdf"));
        selectors=(; probe=("ts1", "ts2"), rate=("64hz", "128hz"), coord=("dsi", "gse")))
    daily = Dataset("daily_{rate}", Archive(FilePattern("{rate}_{t:yyyymmdd}.cdf")); selectors=(; rate="8sec"))
    open = Dataset("open", Archive(FilePattern("{rate}_{level}_{t:yyyymmdd}.cdf")); selectors=(; rate="raw", level=Any))
    reg = Registry("MGF", [hz, daily, open]; defaults=(; rate="8sec", probe="ts1", coord="dsi"))

    @test sprint(show, open.selectors) == "(rate = \"raw\", level = Any)"
    @test vocabulary(reg) == [:probe, :rate, :coord, :level]
    @test reg[] == Dataset("daily_8sec", Archive(FilePattern("8sec_{t:yyyymmdd}.cdf")); selectors=(; rate="8sec"))
    @test reg[].source.pattern(Date(2017, 3, 27)) == "8sec_20170327.cdf"
    @test length(Set([reg[], reg[]])) == 1
    @test length(Set([Dataset("x", reg[].source; fill=NaN), Dataset("x", reg[].source; fill=NaN)])) == 1
    @test reg[] != Dataset("daily_8sec", reg[].source; selectors=(; rate="8sec"), note=1)
    # A default the dataset does not carry is ignored; a supplied selector it lacks excludes it.
    ds = reg[rate="64hz"]
    @test reg[rate = "64hz"] == Dataset("hz_64hz", Archive(FilePattern("TS1/ts1_64hz_dsi_{t:yyyymmdd}.cdf")); selectors=(; probe="ts1", rate="64hz", coord="dsi"))
    @test ds.source.pattern(Date(2017, 3, 27)) == "TS1/ts1_64hz_dsi_20170327.cdf"
    @test_throws ArgumentError reg[coord="gse"]
    @test NamedTuple(reg[rate="raw", level="l2"].selectors) == (; rate="raw", level="l2")
    @test_throws ArgumentError reg[rate="raw"]
    @test_throws ArgumentError reg[rate="1hz"]
    @test NamedTuple(reg[rate="64hz", probe=:ts2].selectors).probe == "ts2"
    @test reg[rate=SubString("64hz"), probe=[SubString("ts2")]] == reg[rate="64hz", probe="ts2"]
    # A spelling outside the domain is rejected, not coerced.
    @test_throws ArgumentError reg[rate="64hz", probe="TS2"]

    # Filtering narrows and pins but never throws on an unmatched value.
    f = filter(reg; probe="ts2")
    @test [ds.name for ds in f.datasets] == ["hz_{rate}"]
    @test NamedTuple(selectors(only(f.datasets))).probe == "ts2"
    @test isempty(filter(reg; rate="1hz").datasets)

    @test keys(reg) == ["hz_{rate}", "daily_{rate}", "open"]
    @test reg["open"] === open
    err = try reg["HZ"] catch e e end
    @test err isa ArgumentError && occursin("hz_{rate}", err.msg)
end

@testitem "getdata and variable pins" begin
    using SpaceDataModel: FilePattern, _LISTINGS
    using Dates

    src, dst = mktempdir(), mktempdir()
    names = ["f_20201001_v01.cdf", "f_20201002_v02.cdf"]
    foreach(n -> write(joinpath(src, n), "data"), names)
    dir = "file://" * src * "/"
    _LISTINGS[dir] = Threads.@spawn names
    # The reader receives the normalized range and owns the trim.
    reader(paths, t0, t1; scale=1) = Dict("b" => scale * length(paths), "trange" => (t0, t1))
    pattern = FilePattern("$(dir)f_{t:yyyymmdd}_v{version}.cdf")
    ds = Dataset("d", Archive(pattern, reader))

    span = ("2020-10-01", "2020-10-03")
    @test getdata(ds, span...; dir=dst, scale=10) ==
          Dict("b" => 20, "trange" => (DateTime(2020, 10, 1), DateTime(2020, 10, 3)))

    gap = ("2021-01-01", "2021-01-03")
    @test_throws NoDataError getdata(ds, gap...; dir=dst)
    @test isnothing(trygetdata(ds, gap...; dir=dst))
    @test available(ds, gap...) == DateTime[]
    @test_throws ArgumentError trygetdata(ds, reverse(span)...; dir=dst)
    bad = Archive(pattern, (paths, t0, t1) -> throw(ArgumentError("invalid file")))
    @test_throws "invalid file" trygetdata(bad, span...; dir=dst)
    @test isnothing(trygetdata(() -> @sync @async throw(NoDataError("gap"))))
    @test isnothing(trygetdata(() -> asyncmap(_ -> throw(NoDataError("gap")), 1:1)))
    @test_throws CompositeException trygetdata(() -> @sync begin
        @async throw(NoDataError("gap"))
        @async throw(ArgumentError("boom"))
    end)

    # The default reader hands back paths.
    files = Dataset("f", Archive(pattern))
    @test basename.(getdata(files, span...; dir=dst)) == names

    # An unlistable directory serves the newest version cached under `dir`; an uncached step is not a gap.
    touch(joinpath(SpaceDataModel.local_path(dir, dst), "f_20201002_v01.cdf"))
    _LISTINGS[dir] = Threads.@spawn nothing
    @test basename.(getdata(files, "2020-10-02", "2020-10-03"; dir=dst)) == ["f_20201002_v02.cdf"]
    _LISTINGS[dir] = Threads.@spawn nothing
    @test_throws "cannot list" trygetdata(files, "2020-10-03", "2020-10-04"; dir=dst)
    _LISTINGS[dir] = Threads.@spawn names

    # `f ∘ product` is lazy, and re-composing fuses rather than nesting. Queries on it reach
    # the archive through every layer: transformation, product, dataset.
    b = ds["b"]
    t = (x -> x + 1) ∘ ((x -> x * 2) ∘ b)
    @test t.source === b
    # A range starting mid-file reports that file's start.
    @test available(t, "2020-10-01T12:00", "2020-10-04") == [DateTime(2020, 10, 1), DateTime(2020, 10, 2)]
    @test remotefiles(t, span...) == dir .* names
    @test getdata(t, span...; dir=dst, scale=10) == 41
    @test trygetdata(t, span...; dir=dst, scale=10) == 41
    @test isnothing(trygetdata(t, gap...; dir=dst))
    @test sprint(show, abs ∘ b) == "Transformed(abs, b)"

    # A product layers its own metadata, e.g. plot labels.
    p = Product(ds, "b"; labels=["Y"], name="d/b")
    @test getdata(p, span...; dir=dst) == 2
    @test SpaceDataModel.getmeta(p, :labels) == ["Y"]
    @test SpaceDataModel.name(p) == "d/b"
end

@testitem "test_dataset" begin
    using Test
    using Dates
    using DimensionalData: DimArray, Ti
    using SpaceDataModel: SpaceDataModel, AbstractDataset, Product, getdata
    using SpaceDataModel.Testing: test_dataset

    # Records instead of throwing, so a violating dataset can be asserted to fail.
    # test_dataset's own @testset inherits this type, hence kw..., finish and recursive fails.
    struct Recorder <: Test.AbstractTestSet
        description::String
        results::Vector{Any}
    end
    Recorder(desc; kw...) = Recorder(desc, [])
    Test.record(ts::Recorder, r) = push!(ts.results, r)
    Test.finish(ts::Recorder) = (Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts); ts)
    fails(ts) = any(r -> r isa Recorder ? fails(r) : !(r isa Test.Pass), ts.results)
    check(ds) = fails(@testset Recorder "check" begin
        test_dataset(ds, "y", DateTime(2020, 1, 1), DateTime(2020, 1, 1, 3); empty=(DateTime(2021), DateTime(2021, 1, 2)))
    end)

    struct Toy <: AbstractDataset
        closed::Bool  # includes t1: violates the half-open contract
        direct::Int   # offset the direct path adds: violates whole[var] == ds[var]
        nodata::Bool  # throws NoDataError on gaps instead of returning empty
    end
    Toy(closed, direct) = Toy(closed, direct, false)
    ts = DateTime(2020, 1, 1):Hour(1):DateTime(2020, 1, 2)
    function series(ds, t0, t1, offset=0)
        sel = filter(t -> t0 <= t && (ds.closed ? t <= t1 : t < t1), ts)
        ds.nodata && isempty(sel) && throw(NoDataError("gap"))
        DimArray(collect(1.0:length(sel)) .+ offset, Ti(sel))
    end
    SpaceDataModel.getdata(ds::Toy, t0::DateTime, t1::DateTime) = Dict("y" => series(ds, t0, t1))
    SpaceDataModel.getdata(p::Product{Toy}, t0::DateTime, t1::DateTime) = series(parent(p), t0, t1, parent(p).direct)

    @test !check(Toy(false, 0))
    @test !check(Toy(false, 0, true))
    @test check(Toy(true, 0))
    @test check(Toy(false, 1))
    @test getdata(Toy(false, 1)["y"], "2020-01-01", Date(2020, 1, 2)) == getdata(Toy(false, 1)["y"], DateTime(2020, 1, 1), DateTime(2020, 1, 2))
end

@testitem "Daily waveform channels" begin
    using Dates
    using SpaceDataModel: SpaceDataModel, AbstractDataset, DataSource, Dataset, Product

    struct Waveform <: AbstractDataset
        day::DateTime
        channels::Dict{String,Vector{Pair{Time,Float64}}}
    end
    struct NoMethod <: DataSource end
    SpaceDataModel.available(ds::Waveform, a::DateTime, b::DateTime) = a <= ds.day < b ? [ds.day] : DateTime[]
    SpaceDataModel.available(p::Product{Waveform}, a::DateTime, b::DateTime) =
        isempty(parent(p).channels[p.variable]) ? DateTime[] : available(parent(p), a, b)
    SpaceDataModel.getdata(p::Product{Waveform}, a, b) =
        [v for (t, v) in parent(p).channels[p.variable] if Time(a) <= t < Time(b)]
    SpaceDataModel.remotefiles(p::Product{Waveform}, a::DateTime, b::DateTime) = [p.variable]

    day = DateTime(2020)
    ds = Waveform(day, Dict("x" => [Time(0) => 1.0, Time(0, 0, 0, 0, 500) => -2.0], "y" => Pair{Time,Float64}[]))
    span = ("2020-001", Date(2020, 1, 2))
    @test available(ds, span...) == [day]
    @test isempty(available(ds["y"], span...))
    @test remotefiles(ds["x"], span...) == ["x"]
    @test trygetdata(ds["x"], day, day + Millisecond(1)) == [1.0, -2.0]
    @test (only ∘ ds["x"])("00:00:00.0001", "00:00:00.0009") == -2.0
    @test getdata(Dataset("f", (a, b) -> (a, b)), "2020-01-01", Date(2020, 1, 2)) == (day, DateTime(2020, 1, 2))
    @test_throws ArgumentError getdata(NoMethod(), "2020-01-01", "2020-01-02")
end
