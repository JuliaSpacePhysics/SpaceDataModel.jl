module S3

using Downloads: Downloads
import ..SpaceDataModel: _check_list
using ..SpaceDataModel: FilePattern, _pattern, _dir_url, _percent,
    _http_get, _ok, _unlisted, _reason, _download_http

export S3Listing

"""
    S3Listing(root)

Directory lister for a custom-domain or path-style S3 bucket allowing anonymous listing,
where `root` is the bucket's base URL (e.g. `"https://archive.data.noaa.gov/satellite-spaceweather/"`).
Pass as `list = S3Listing(root)` to [`Archive`](@ref), [`resolve_url`](@ref), or [`remotefiles`](@ref).

Standard AWS buckets can use `s3://bucket/key` URLs directly without `S3Listing`.
"""
struct S3Listing
    root::String
    S3Listing(root::AbstractString) = new(_dir_url(root))
end

function (s::S3Listing)(dir::AbstractString)
    dir = _dir_url(dir)
    startswith(dir, s.root) || throw(ArgumentError("$(repr(dir)) is outside its S3 root $(repr(s.root))"))
    return list(s.root, chopprefix(dir, s.root))
end

function _check_list(p::FilePattern, s::S3Listing)
    !isempty(p.parts) && p.parts[1] isa String || return nothing
    head = p.parts[1]
    startswith(head, s.root) || startswith(s.root, head) ||
        throw(ArgumentError("pattern $(repr(_pattern(p))) does not start with its S3 root $(repr(s.root))"))
    return nothing
end

const REGIONS = Dict{String,String}()
const REGIONS_LOCK = ReentrantLock()

function split_uri(url::AbstractString)
    rest = chopprefix(url, "s3://")
    i = findfirst('/', rest)
    isnothing(i) && return String(rest), ""
    return String(rest[1:prevind(rest, i)]), String(rest[nextind(rest, i):end])
end

function endpoint(bucket::AbstractString)
    region = lock(REGIONS_LOCK) do
        get(REGIONS, bucket, nothing)
    end
    host = isnothing(region) ? "s3.amazonaws.com" : "s3.$region.amazonaws.com"
    return occursin('.', bucket) ? "https://$host/$bucket/" : "https://$bucket.$host/"
end

function https_url(url::AbstractString)
    bucket, key = split_uri(url)
    return string(endpoint(bucket), escape_path(key))
end

function redirect_region!(bucket, resp)
    resp isa Downloads.Response && resp.status in (301, 400) || return false
    for (k, v) in resp.headers
        if lowercase(k) == "x-amz-bucket-region" && !isempty(v)
            return lock(REGIONS_LOCK) do
                get(REGIONS, bucket, "") == v && return false
                REGIONS[bucket] = String(v)
                return true
            end
        end
    end
    return false
end

escape_path(s) = replace(s, r"[^A-Za-z0-9._~/-]" => _percent)
escape_query(s) = replace(s, r"[^A-Za-z0-9._~-]" => _percent)
list_url(root, prefix) = string(root, "?list-type=2&delimiter=/&prefix=", escape_path(prefix))

function list(dir::AbstractString)
    bucket, prefix = split_uri(_dir_url(dir))
    return list(endpoint(bucket), prefix; bucket)
end

function list(root::AbstractString, prefix::AbstractString; bucket=nothing)
    url = list_url(root, prefix)
    names = String[]
    token = ""
    while true
        resp, xml = _http_get(isempty(token) ? url : string(url, "&continuation-token=", escape_query(token)))
        if !isnothing(bucket) && isempty(token) && redirect_region!(bucket, resp)
            url = list_url(endpoint(bucket), prefix)
            bucket = nothing
            continue
        end
        _ok(resp) || return _unlisted(url, _reason(resp))
        page = parse_page(xml)
        isnothing(page) && return _unlisted(url, "incomplete S3 listing")
        append!(names, page[1])
        isempty(page[2]) && return names
        page[2] == token && return _unlisted(url, "S3 listing repeats a page")
        token = page[2]
    end
end

xml_unescape(s) = occursin('&', s) ?
    replace(s, "&amp;" => "&", "&lt;" => "<", "&gt;" => ">", "&quot;" => "\"", "&apos;" => "'") :
    String(s)

key_name(k) = (i = findlast('/', k); isnothing(i) ? k : k[nextind(k, i):end])

# File names in a page of an S3 listing and the token of the next page (empty: last); `nothing` if it is not a whole page.
function parse_page(xml)
    occursin("<ListBucketResult", xml) && endswith(rstrip(xml), "</ListBucketResult>") || return nothing
    names = String[key_name(xml_unescape(something(m[1]))) for m in eachmatch(r"<Key>([^<]+)</Key>", xml)]
    m = match(r"<NextContinuationToken>([^<]+)</NextContinuationToken>", xml)
    isnothing(m) && occursin("<IsTruncated>true<", xml) && return nothing
    # A key ending in `/` is a folder placeholder.
    return filter!(!isempty, names), isnothing(m) ? "" : xml_unescape(something(m[1]))
end

function download(url, out)
    bucket, _ = split_uri(url)
    try
        return _download_http(https_url(url), out)
    catch e
        e isa Downloads.RequestError && redirect_region!(bucket, e.response) &&
            return _download_http(https_url(url), out)
        rethrow()
    end
end

end
