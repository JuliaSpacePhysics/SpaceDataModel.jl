using Dates
using Downloads: Downloads, request
using SHA: sha256

datadir() = get(ENV, "SPACE_DATA_DIR", joinpath(homedir(), ".cache", "spacedata"))

"""
    localize(url; dir=datadir(), update=false) :: String
    localize(urls; ntasks=4, kw...) :: Vector{String}
    localize(fetch, path; dir=datadir(), update=false) :: String

Path of a local copy of `url`, cached under `dir` and downloaded if absent.

For data without a fixed URL, `fetch(file)` writes the data to `file`,
which is then cached at `joinpath(dir, path)`:

    localize("example.org/latest.csv") do file
        Downloads.download(latest_url(), file)
    end

`update` refetches a cached copy: `true`, a max-age `Period`, a UTC `Date`/`DateTime`
(if fetched earlier), or a predicate `f(path, fetched)` on the cached file and its UTC download `DateTime`.
A failed refetch throws for `update = true`; otherwise it warns and returns the cached copy.
"""
localize(urls::AbstractVector; ntasks=4, kw...) =
    convert(Vector{String}, asyncmap(url -> localize(url; kw...), urls; ntasks))

localize(url; dir=datadir(), update=false) =
    localize(tmp -> _download(url, tmp), local_path(url); dir, update)

# `::F` forces specialization for `--trim`; removable once JuliaLang/julia#65299 lands.
function localize(fetch::F, path; dir=datadir(), update=false) where {F}
    path = joinpath(dir, path)
    _stale(_, update::Bool) = update
    _stale(path, age::Period) = unix2datetime(mtime(path)) + age < now(UTC)
    _stale(path, since::Union{Date,DateTime}) = unix2datetime(mtime(path)) < DateTime(since)
    function _stale(path, f)
        fetched = unix2datetime(mtime(path))
        if !applicable(f, path, fetched) && applicable(f, fetched)
            Base.depwarn("`localize(...; update = f)` with `f(fetched)` is deprecated; use `f(path, fetched)`.", :localize)
            return f(fetched)::Bool
        end
        return f(path, fetched)::Bool
    end

    isfile(path) || return _fetch_atomic(fetch, path)
    _stale(path, update) || return path
    try
        return _fetch_atomic(fetch, path)
    catch e
        (update === true || e isa InterruptException) && rethrow()
        @warn "Refresh failed; using the cached copy" path exception = e maxlog = 1 _id = path
        return path
    end
end

"""
    resolve_url(url; refresh=false, dir=datadir(), list=nothing)

Concrete URL for `url`, where each `*` in the file name is replaced with the highest version field
published in the directory, or `nothing` if the directory lists no such file.
When the directory cannot be listed (e.g., the server is down), the highest version cached under `dir` stands in;
without one, this throws, since the file may well be published.

A field matches any width and any separator (e.g., `v03`, `v03.06`, `v03_01`, `v1.1.10`). 
A name may carry more than one, as MAVEN's `…_v02_r00.cdf` does; fields rank left to right.

`{a,b}` in the file name matches either text; the highest version among them wins, then the first listed in the braces.

`list` overrides directory listing with a callable `dir -> Vector{String}` (such as [`S3Listing`](@ref));
`nothing` lists `s3://` buckets via S3 and other URLs via HTML directory index.
"""
function resolve_url(url; refresh=false, dir=datadir(), list=nothing)
    wild(s) = occursin('*', s) || occursin(_BRACES, s)
    wild(url) || return url
    parent, name = _split_url(url)
    wild(parent) &&
        throw(ArgumentError("wildcard outside the file name of $(repr(url)); a directory cannot be listed unless it is named"))
    listed = tryreaddir(parent; refresh, list)
    names = @something(listed, _cached_names(parent, dir), String[])
    best, bestkey = nothing, nothing
    for re in _name_regex.(_expand_braces(name)), n in names
        m = match(re, n)
        isnothing(m) && continue
        key = mapreduce(_numkey, vcat, m.captures; init=Int[])
        if isnothing(bestkey) || key > bestkey
            best, bestkey = n, key
        end
    end
    isnothing(best) || return parent * best
    isnothing(listed) && error("cannot list $parent, and no cached file matches $name")
    return nothing
end

const _BRACES = r"\{([^{}]*,[^{}]*)\}"

# Shell-style: `{a,b}_{c,d}` gives `a_c`, `a_d`, `b_c`, `b_d`.
function _expand_braces(s, out=String[])
    m = match(_BRACES, s)
    isnothing(m) && return push!(out, s)
    foreach(alt -> _expand_braces(replace(s, m.match => alt; count=1), out), split(something(m[1]), ','))
    return out
end

_cached_names(url, dir) = (path = local_path(url, dir); isdir(path) ? readdir(path) : nothing)

remotefiles(p::FilePattern, t0, t1; kw...) = String[u for (_, u) in _resolve_steps(p, t0, t1; kw...) if !isnothing(u)]
available(p::FilePattern, t0, t1; kw...) = DateTime[t for (t, u) in _resolve_steps(p, t0, t1; kw...) if !isnothing(u)]

# Each step start with its URL, `nothing` where unpublished.
function _resolve_steps(p::FilePattern, t0, t1; refresh=false, ntasks=8, version="*", dir=datadir(), list=nothing, kw...)
    q = p(; version, kw...)
    steps = _stepstarts(p, t0, t1)
    urls = map(q, steps)
    refresh && lock(_LISTINGS_LOCK) do
        foreach(u -> delete!(_LISTINGS, _listing_key(_dir_url(first(_split_url(u))), list)), urls)
    end
    return zip(steps, asyncmap(u -> resolve_url(u; dir, list), urls; ntasks))
end

_split_url(url) = (name = basename(url); (url[1:(end - ncodeunits(name))], name))

_time(t::AbstractString) = parse_datetime(t)
_time(t::Date) = DateTime(t)
_time(t) = t

# Starts of the cadence-aligned file bins covering `[t0, t1)`.
function _stepstarts(p::FilePattern, t0, t1)
    a, b = _time(t0), _time(t1)
    a < b || throw(ArgumentError("t1 must be after t0"))
    return floor(a, p.cadence):p.cadence:(ceil(b, p.cadence)-p.cadence)
end

@noinline function _no_files(p::FilePattern, t0, t1; version="*")
    n = length(_stepstarts(p, t0, t1))
    throw(NoDataError("""
        no files published over $t0 .. $t1 ($n steps of $(p.cadence)) for
          $(_pattern(p(; version)))
        `available(ds, t0, t1)` lists the steps this archive does publish."""))
end

const _LISTINGS = Dict{Any,Task}()
const _LISTINGS_LOCK = ReentrantLock()

# libcurl reports success as status 0 for schemes carrying no numeric status, such as file://.
_ok(resp) = resp isa Downloads.Response && (iszero(resp.status) || 200 <= resp.status < 300)

# An absent directory is a gap like an empty one. curl reports a missing and an unreadable
# `file://` path alike, as code 37.
_absent(url, resp) = resp isa Downloads.Response ? resp.status in (404, 410) :
    resp.code == 37 && !ispath(chopprefix(url, "file://"))

function _http_get(url; timeout=30)
    delays = ExponentialBackOff(n=2, first_delay=2)
    state = iterate(delays)
    while true
        io = IOBuffer()
        resp = request(url; output=io, throw=false, timeout)
        if !_retryable_response(resp) || isnothing(state)
            return resp, String(take!(io))
        end
        delay, next_state = state
        sleep(delay)
        state = iterate(delays, next_state)
    end
end

_retryable_response(resp::Downloads.Response) = resp.status in (429, 503)
_retryable_response(err::Downloads.RequestError) = _retryable(err)

function _unlisted(url, reason)
    @warn "Remote directory not listed" url reason
    return nothing
end
_reason(resp) = resp isa Downloads.Response ? "HTTP $(resp.status)" : resp.message

# File names in a remote directory; `nothing` for a failure that may be transient.
function _listing(url)
    resp, html = _http_get(url)
    _absent(url, resp) && return String[]
    _ok(resp) || return _unlisted(url, _reason(resp))
    names = _index_names(html)
    # A retired directory may redirect to a landing page, which is not an empty directory.
    isempty(names) && resp.url != url && return _unlisted(url, "redirected to $(resp.url)")
    return names
end

_dir_url(path) = endswith(path, '/') ? String(path) : string(path, '/')
_default_list(dir::AbstractString) = startswith(dir, "s3://") ? S3.list(dir) : _listing(dir)
_listing_key(dir, ::Nothing) = dir
_listing_key(dir, list) = (dir, list)
_evict_listing!(key, task) = lock(_LISTINGS_LOCK) do
    get(_LISTINGS, key, nothing) === task && delete!(_LISTINGS, key)
end

function tryreaddir(path; refresh=false, list=nothing)
    dir = _dir_url(path)
    key = _listing_key(dir, list)
    lister = isnothing(list) ? _default_list : list
    task = lock(_LISTINGS_LOCK) do
        refresh || !haskey(_LISTINGS, key) ?
            (_LISTINGS[key] = Threads.@spawn lister(dir)) : _LISTINGS[key]
    end
    names = try
        fetch(task)::Union{Nothing,Vector{String}}
    catch
        _evict_listing!(key, task)
        rethrow()
    end
    # Not memoized, so the next call retries rather than reading the directory as a gap for the session.
    isnothing(names) && _evict_listing!(key, task)
    return names
end

# Catch href attributes; ignore parent links, subdirectories and absolute site navigation.
function _index_names(html)
    names = String[m.captures[1] for m in eachmatch(r"<a href=\"([^\"]+)\"", html)]
    return filter!(
        n -> !startswith(n, '/') && !startswith(n, '?') && !endswith(n, '/') && !occursin("://", n),
        names
    )
end

# `*` stands for a version field, so it matches digits and the separators archives write between
# them -- not `[^/]*`, which would let a sibling like `…_v01_beta.cdf` answer for `…_v*.cdf`.
# `\Q…\E` quotes the literal pieces.
_name_regex(name) = Regex("^\\Q" * replace(name, "*" => "\\E([0-9][0-9._-]*)\\Q") * "\\E\\z")

# Ordering on the version's integer fields so `v1.1.10` outranks `v1.1.2`.
_numkey(v) = Int[parse(Int, m.match) for m in eachmatch(r"\d+", v)]

# Percent-encode characters invalid in Windows file names (e.g. a `host:port` colon), and in the
# query also `?` and `/`. Ordinary paths stay unchanged so existing caches remain valid.
function local_path(uri, dir="")
    s = string(uri)
    i = findfirst("//", s)
    isnothing(i) || (s = s[(last(i)+1):end])
    q = something(findfirst('?', s), lastindex(s) + 1)
    path = replace(s[begin:prevind(s, q)], r"[:*\"<>|]" => _percent)
    query = replace(s[q:end], r"[^A-Za-z0-9._~=&,+-]" => _percent)
    return joinpath([dir; _shorten.(split(path * query, '/'; keepempty=false))])
end

# File systems cap names at 255 bytes; a longer one keeps a prefix plus a hash of the whole.
_shorten(name) = ncodeunits(name) <= 255 ? String(name) :
    string(name[begin:thisind(name, 200)], '~', bytes2hex(sha256(name))[1:16])

_percent(c) = join("%" * uppercase(string(b; base=16, pad=2)) for b in codeunits(c))

function _fetch_atomic(fetch::F, path) where {F}
    dir = dirname(path)
    mkpath(dir)
    tmp = tempname(dir; cleanup=false)
    try
        fetch(tmp)
        isfile(tmp) || error("`fetch` wrote nothing to the file it was given")
        return mv(tmp, path; force=true)
    finally
        rm(tmp; force=true)
    end
end

_download(url, out) = startswith(url, "s3://") ? S3.download(url, out) : _download_http(url, out)

_download_http(url, out) = retry(Downloads.download;
    delays=ExponentialBackOff(n=2, first_delay=2), check=(_, e) -> _retryable(e))(url, out)

# curl 28/52/55/56: transfer timed out or cut. Unreachable hosts aren't retried: waiting only delays the cache fallback.
_retryable(e) = e isa Downloads.RequestError &&
    (e.response.status in (429, 503) || iszero(e.response.status) && e.code in (28, 52, 55, 56))
