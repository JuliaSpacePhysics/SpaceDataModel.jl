@testitem "remote listing" begin
    using SpaceDataModel: _listing, tryreaddir, resolve_url, _LISTINGS
    f = tempname()
    write(f, "<a href=\"x.cdf\">x</a>")
    @test _listing("file://" * f) == ["x.cdf"]
    @test (@test_logs _listing("file://" * tempname())) == String[]
    chmod(f, 0o000)
    @test isnothing(@test_logs (:warn, "Remote directory not listed") _listing("file://" * f))
    chmod(f, 0o600)

    # Failed listings are evicted rather than cached for the session.
    url = "http://127.0.0.1:1/"
    @test isnothing(@test_logs (:warn, "Remote directory not listed") match_mode=:any tryreaddir(url))
    @test !haskey(_LISTINGS, url)

    # Custom listers do not collide in the cache, and throwing listers are evicted rather than poisoned.
    u = "https://custom.invalid/d/f_20200101_v*.nc"
    @test resolve_url(u; list=_ -> ["f_20200101_v1.nc"]) == "https://custom.invalid/d/f_20200101_v1.nc"
    @test resolve_url(u; list=_ -> ["f_20200101_v2.nc"]) == "https://custom.invalid/d/f_20200101_v2.nc"
    calls = Ref(0)
    flaky = _ -> (calls[] += 1) == 1 ? error("boom") : ["f_20200101_v3.nc"]
    @test_throws TaskFailedException resolve_url(u; list=flaky)
    @test resolve_url(u; list=flaky) == "https://custom.invalid/d/f_20200101_v3.nc"
end

@testitem "index parsing" begin
    using SpaceDataModel: _index_names
    # Apache FancyIndexing (ELFIN) and HTMLTable (TRACERS)
    fancy = """<tr><td><a href="/ela/l1/state/">Parent Directory</a></td></tr>
               <tr><td><a href="?C=N;O=D">Name</a></td></tr>
               <tr><td><a href="ela_l1_state_defn_20210808_v03.cdf">x</a></td></tr>"""
    table = """<td class="indexcolname"><a href="https://tracers.physics.uiowa.edu">Home</a></td>
               <td class="indexcolname"><a href="2026/">2026</a></td>
               <td class="indexcolname"><a href="ts2_l2_ace_def_20260401_v1.1.1.cdf">y</a></td>"""
    @test _index_names(fancy) == ["ela_l1_state_defn_20210808_v03.cdf"]
    @test _index_names(table) == ["ts2_l2_ace_def_20260401_v1.1.1.cdf"]
    @test isempty(_index_names(""))
end

@testitem "S3 and redirected listings" begin
    using SpaceDataModel: FilePattern, Archive, S3Listing, remotefiles, _listing, S3
    using Downloads: Response
    using Dates, Sockets

    page(body) = "<?xml version=\"1.0\"?>\n<ListBucketResult>$body</ListBucketResult>\n"
    key(name) = "<Contents><Key>$name</Key></Contents>"
    @test S3.parse_page(page(key("g/2020/") * key("g/2020/x.nc"))) == (["x.nc"], "")
    @test S3.parse_page(page(key("g/2020/a&amp;b.nc") * "<IsTruncated>true</IsTruncated><NextContinuationToken>t&amp;1</NextContinuationToken>")) == (["a&b.nc"], "t&1")
    @test isnothing(S3.parse_page(page("<IsTruncated>true</IsTruncated>")))
    @test isnothing(S3.parse_page("<ListBucketResult>" * key("g/x.nc")))  # cut transfer

    @test S3.https_url("s3://noaa-goes16/ABI/x.nc") == "https://noaa-goes16.s3.amazonaws.com/ABI/x.nc"
    @test S3.https_url("s3://archive.example.org/k/x.nc") == "https://s3.amazonaws.com/archive.example.org/k/x.nc"
    @test S3.redirect_region!("test-west-bucket", Response(nothing, "u", 301, "", ["x-amz-bucket-region" => "us-west-2"]))
    @test !S3.redirect_region!("test-west-bucket", Response(nothing, "u", 400, "", ["x-amz-bucket-region" => "us-west-2"]))
    @test S3.redirect_region!("archive.example.org", Response(nothing, "u", 400, "", ["X-Amz-Bucket-Region" => "eu-south-1"]))
    @test S3.https_url("s3://test-west-bucket/k/x.nc") == "https://test-west-bucket.s3.us-west-2.amazonaws.com/k/x.nc"
    @test S3.https_url("s3://archive.example.org/k/x.nc") == "https://s3.eu-south-1.amazonaws.com/archive.example.org/k/x.nc"
    delete!(S3.REGIONS, "test-west-bucket"); delete!(S3.REGIONS, "archive.example.org")

    @test_throws ArgumentError Archive(FilePattern("https://h/b-other/f_{t:yyyymmdd}.nc"); list=S3Listing("https://h/b"))
    @test Archive(FilePattern("https://h/{b}/f_{t:yyyymmdd}.nc"); list=S3Listing("https://h/b")) isa Archive

    # Serves `routes[target]`, a body or a redirect's location, and 404 otherwise.
    routes = Dict{String,Any}()
    port, server = listenany(ip"127.0.0.1", 8100)
    @async while isopen(server)
        sock = try accept(server) catch; break end
        @async begin
            target = split(readline(sock))[2]
            while !isempty(readline(sock)) end
            r = get(routes, target, nothing)
            status, header, body = r isa Pair ? ("301 Moved", "Location: $(r[2])\r\n", "") : isnothing(r) ? ("404 Not Found", "", "") : ("200 OK", "", r)
            write(sock, "HTTP/1.1 $status\r\n$(header)Content-Length: $(sizeof(body))\r\nConnection: close\r\n\r\n$body")
            close(sock)
        end
    end
    host = "http://127.0.0.1:$port"
    list(prefix, token="") = "/bucket/?list-type=2&delimiter=/&prefix=$prefix" * (isempty(token) ? "" : "&continuation-token=$token")
    dir = mktempdir()
    p = FilePattern("$host/bucket/g/{t:yyyy}/f_{t:yyyymmdd}_v{version}.nc")
    a = Archive(p; list=S3Listing("$host/bucket"))
    days(x; kw...) = remotefiles(x, Date(2020, 1, 1), Date(2020, 1, 3); dir, kw...)
    urls = ["$host/bucket/g/2020/f_20200101_v2.nc", "$host/bucket/g/2020/f_20200102_v1.nc"]

    routes[list("g/2020/")] = page(key("g/2020/f_20200101_v1.nc") * "<IsTruncated>true</IsTruncated><NextContinuationToken>a+/=</NextContinuationToken>")
    # A page that fails, or repeats, must not leave a partial listing behind.
    @test isempty(@test_logs (:warn, "Remote directory not listed") match_mode=:any days(a))
    routes[list("g/2020/", "a%2B%2F%3D")] = routes[list("g/2020/")]
    @test isempty(@test_logs (:warn, "Remote directory not listed") match_mode=:any days(a))
    routes[list("g/2020/", "a%2B%2F%3D")] = page(key("g/2020/f_20200101_v2.nc") * key("g/2020/f_20200102_v1.nc"))
    @test days(a) == urls
    # Direct S3Listing call normalizes missing trailing slash.
    @test S3Listing("$host/bucket")("$host/bucket/g/2020") == ["f_20200101_v1.nc", "f_20200101_v2.nc", "f_20200102_v1.nc"]
    routes[list("g/2020/")] = page("<KeyCount>0</KeyCount>")
    @test days(a) == urls
    @test isempty(@test_logs days(a; refresh=true))

    # A bucket that answers with something else, or a directory retired to a landing page, falls back to the cache.
    cached(path) = (f = joinpath(dir, "127.0.0.1%3A$port", path); mkpath(dirname(f)); touch(f))
    cached("bucket/g/2020/f_20200101_v1.nc"); cached("old/f_20200101_v1.nc")
    routes[list("g/2020/")] = "<html>maintenance</html>"
    @test (@test_logs (:warn, "Remote directory not listed") match_mode=:any days(a; refresh=true)) == ["$host/bucket/g/2020/f_20200101_v1.nc"]
    routes["/old/"] = "Location" => "$host/landing"
    routes["/landing"] = "<html>moved</html>"
    @test (@test_logs (:warn, "Remote directory not listed") match_mode=:any days(FilePattern("$host/old/f_{t:yyyymmdd}_v{version}.nc"))) == ["$host/old/f_20200101_v1.nc"]
    routes["/landing"] = "<a href=\"x.cdf\">x</a>"
    @test _listing("$host/old/") == ["x.cdf"]
    close(server)
end

@testitem "version matching" begin
    using SpaceDataModel: _numkey, _name_regex
    @test _numkey("1.1.10") > _numkey("1.1.2")
    @test _numkey("01_10") > _numkey("01_02")

    re = _name_regex("ela_l1_state_defn_20210808_v*.cdf")
    @test match(re, "ela_l1_state_defn_20210808_v03.cdf").captures == ["03"]
    # One field may carry its own separators
    @test match(re, "ela_l1_state_defn_20210808_v01_10.cdf").captures == ["01_10"]
    @test isnothing(match(re, "ela_l1_state_defn_20210808_v03_beta.cdf"))
    @test isnothing(match(re, "ela_l1_state_defn_20210808_v03xcdf"))
end

@testitem "resolve_url" begin
    using SpaceDataModel: resolve_url, _LISTINGS
    dir = "file://" * mktempdir() * "/"
    seed!(names) = _LISTINGS[dir] = Threads.@spawn names

    @test resolve_url("$(dir)f_20210808_v01.cdf") == "$(dir)f_20210808_v01.cdf"

    seed!(["f_20210808_v01.cdf", "f_20210808_v1.1.10.cdf", "f_20210808_v1.1.2.cdf",
        "other_20210808_v99.cdf", "f_20210809_v99.cdf"])
    @test resolve_url("$(dir)f_20210808_v*.cdf") == "$(dir)f_20210808_v1.1.10.cdf"

    # MAVEN names a version and a revision; the revision decides only among the highest version.
    seed!(["mvn_swi_l2_coarsearc3d_20200101_v01_r09.cdf", "mvn_swi_l2_coarsearc3d_20200101_v02_r00.cdf",
        "mvn_swi_l2_coarsearc3d_20200101_v02_r01.cdf"])
    @test resolve_url("$(dir)mvn_swi_l2_coarsearc3d_20200101_v*_r*.cdf") ==
          "$(dir)mvn_swi_l2_coarsearc3d_20200101_v02_r01.cdf"

    # GOES SGPS files were renamed, with both names published for several days.
    sgps(day, v="*") = "$(dir){dn,sci}_sgps_d$(day)_v$v.nc"
    seed!(["dn_sgps_d20220424_v2-0-0.nc", "dn_sgps_d20220425_v2-0-0.nc", "sci_sgps_d20220425_v3-0-0.nc"])
    @test resolve_url(sgps(20220424)) == "$(dir)dn_sgps_d20220424_v2-0-0.nc"
    @test resolve_url(sgps(20220425)) == "$(dir)sci_sgps_d20220425_v3-0-0.nc"
    @test resolve_url(sgps(20220425, "2-0-0")) == "$(dir)dn_sgps_d20220425_v2-0-0.nc"
    @test isnothing(resolve_url(sgps(20220426)))

    seed!(["unrelated.cdf"])
    @test isnothing(resolve_url("$(dir)f_20210808_v*.cdf"))

    # A directory that could not be listed is a gap: nothing to resolve, but not a failure.
    seed!(nothing)
    @test isnothing(resolve_url("$(dir)f_20210808_v*.cdf"))

    # Resolution reads one listing, so the directory it lists must be named outright.
    @test_throws ArgumentError resolve_url("file:///data/*/f_20210808_v*.cdf")
end

@testitem "localize" begin
    using SpaceDataModel: localize
    using Dates
    src, dst = mktempdir(), mktempdir()
    for i in 1:3
        write(joinpath(src, "f$i.cdf"), "data$i")
    end
    urls = ["file://" * joinpath(src, "f$i.cdf") for i in 1:3]
    want = [joinpath(dst, lstrip(src, '/'), "f$i.cdf") for i in 1:3]

    @test localize(urls; dir=dst) == want
    @test read(want[1], String) == "data1"
    @test readdir(dirname(want[1])) == ["f1.cdf", "f2.cdf", "f3.cdf"]

    # Removing the source proves the second call served the cache rather than refetching.
    rm(joinpath(src, "f1.cdf"))
    @test localize(urls; dir=dst, update=Day(1)) == want
    @test localize(urls[1]; dir=dst, update=Date(2000, 1, 1)) == want[1]
    @test (@test_logs (:warn, r"Refresh failed") localize(urls[1]; dir=dst, update=now(UTC) + Day(1))) == want[1]
    seen = Ref("")
    @test localize(urls[1]; dir=dst, update=(p, fetched) -> (seen[] = p; fetched < now(UTC) - Day(1))) == want[1]
    @test seen[] == want[1]
    @test (@test_deprecated localize(urls[1]; dir=dst, update=fetched -> fetched < now(UTC) - Day(1))) == want[1]
    @test_logs @test_throws MethodError localize(urls[1]; dir=dst, update=1)
    # An opportunistic refresh that fails keeps the cached copy usable (e.g. offline)
    @test (@test_logs (:warn, r"Refresh failed") localize(urls[1]; dir=dst, update=Second(0))) == want[1]
    @test_throws Exception localize(urls[1]; dir=dst, update=true)
    # ...without stranding a partial download or destroying the copy already cached.
    @test readdir(dirname(want[1])) == ["f1.cdf", "f2.cdf", "f3.cdf"]
    @test read(want[1], String) == "data1"

    # `fetch` form: its output is cached at `path`; any refresh error falls back to it.
    path = joinpath(dst, "q.csv")
    @test localize(f -> write(f, "q1"), "q.csv"; dir=dst) == path
    @test read(path, String) == "q1"
    @test (@test_logs (:warn,) localize(_ -> error(), path; update=Second(0))) == path
    @test_throws "wrote nothing" localize(_ -> nothing, joinpath(dst, "g.csv"))
end

@testitem "retry policy" begin
    using SpaceDataModel: _retryable, _retryable_response
    using Downloads: RequestError, Response
    resp(status) = Response(nothing, "u", status, "", [])
    err(code, status) = RequestError("u", code, "", resp(status))
    @test _retryable(err(0, 429)) && _retryable(err(28, 0))
    @test !_retryable(err(0, 404)) && !_retryable(err(7, 0))
    @test _retryable_response(resp(429)) && _retryable_response(resp(503))
    @test !_retryable_response(resp(404)) && !_retryable_response(resp(301))
end

@testitem "local_path" begin
    using SpaceDataModel: local_path
    @test local_path("https://h.org/a/b.cdf", "/c") == joinpath("/c", "h.org", "a", "b.cdf")
    @test local_path("s3://noaa-goes16/ABI/x.nc", "/c") == joinpath("/c", "noaa-goes16", "ABI", "x.nc")
    @test local_path("https://h.org:8080/q?t=00:00/x*", "/c") ==
          joinpath("/c", "h.org%3A8080", "q%3Ft=00%3A00%2Fx%2A")
    long = basename(local_path("https://h.org/q?" * "a"^300, "/c"))
    @test ncodeunits(long) <= 255 && long != basename(local_path("https://h.org/q?" * "a"^301, "/c"))
end

@testitem "remotefiles" begin
    using SpaceDataModel: FilePattern, remotefiles, _LISTINGS
    using Dates

    dir = "file://" * mktempdir() * "/"
    _LISTINGS[dir] = Threads.@spawn ["f_20201001_v01.cdf", "f_20201001_v02.cdf", "f_20201003_v01.cdf"]
    p = FilePattern("$(dir)f_{t:yyyymmdd}_v{version}.cdf")

    # The 2nd is unpublished: a gap in the archive drops out rather than erroring
    @test remotefiles(p, "2020-10-01", "2020-10-04"; version="*") ==
          ["$(dir)f_20201001_v02.cdf", "$(dir)f_20201003_v01.cdf"]

    hourly = FilePattern("file:///f_{t:yyyymmddHH}.cdf"; cadence=Hour(1))
    @test length(remotefiles(hourly, Date(2020, 10, 1), Date(2020, 10, 2))) == 24
end
