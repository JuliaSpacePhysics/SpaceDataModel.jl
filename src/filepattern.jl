using Dates

# A `{}` date format, tokenized into literal strings and `(code, width)` specifiers so
# formatting stays concretely typed (no dynamic `DateFormat` construction/dispatch) and
# handles `j` (day of year) uniformly.
const _DateToken = Union{String,Tuple{Char,Int}}

struct DatePart
    body::String  # As written: what `show` reproduces.
    tokens::Vector{_DateToken}
    stop::Bool  # `{t1:…}`: the step's end rather than its start.
end
DatePart(body::AbstractString, stop::Bool=false) = DatePart(body, _tokens(body), stop)


struct KeyPart
    name::Symbol
    modifier::Union{Nothing,Char,Int}  # Case code or minimum width.
end

function _apply(k::KeyPart, v)
    s = string(v)
    m = k.modifier
    m === 'U' && return uppercase(s)
    m === 'L' && return lowercase(s)
    # A wildcard must stay bare for resolve_url.
    return m isa Int && s != "*" ? lpad(s, m, '0') : s
end

function _kpstr(k::KeyPart)
    m = k.modifier
    isnothing(m) && return string(k.name)
    return string(k.name, m isa Int ? "|0" : "|", m)
end

const _Part = Union{String,DatePart,KeyPart}

"""
    FilePattern(pattern; cadence=Day(1), kw...)

A template for the names of an archive's files, one per `cadence`.

Text in `{}` is a placeholder: `{t:fmt}` renders the step's start through the `Dates` format `fmt`
(`{t:mm-dd}`, `{t:yyyyjjj}` with `j` for day of year) and `{t1:fmt}` the last instant it covers, for
archives naming both ends. A name without a format is a keyword; `{name|U}`, `{name|L}`, and `{name|0N}`
render its value uppercased, lowercased, or zero-padded to a minimum width of `N`. Everything else is literal.

Keywords may be filled at construction, when specializing, or at the call; every one must be filled
before a name is rendered. Filling a keyword with `"*"` leaves a wildcard for [`resolve_url`](@ref)
to match against the archive's listing. `{a,b}` in the file name
matches either text, still resolving to one file per step.

```jldoctest
julia> using Dates

julia> FilePattern("g13_xrs_1m_{t:yyyymm}01_{t1:yyyymmdd}.nc"; cadence=Month(1))(Date(2012, 2))
"g13_xrs_1m_20120201_20120229.nc"
```
"""
struct FilePattern{P<:Period}
    parts::Vector{_Part}
    cadence::P
end


function FilePattern(pattern::AbstractString; cadence=Day(1), kw...)
    parts = _parse_pattern(pattern)
    _repeats(parts, cadence) &&
        throw(ArgumentError("consecutive $cadence steps name the same file in $(repr(pattern)); its date fields cannot tell them apart"))
    return FilePattern(parts, cadence)(; kw...)
end

_fill_keys(parts, fills) =
    _fuse(x isa KeyPart && haskey(fills, x.name) ? _apply(x, fills[x.name]) : x for x in parts)
_bind(p::FilePattern, fills) = FilePattern(_fill_keys(p.parts, fills), p.cadence)
(p::FilePattern)(; kw...) = _bind(p, kw)

# Fuse adjacent literals so rendering walks fewer parts.
function _fuse(parts)
    out = _Part[]
    for x in parts
        last = isempty(out) ? nothing : out[end]
        x isa String && last isa String ? (out[end] = last * x) : push!(out, x)
    end
    return out
end

(p::FilePattern)(t; kw...) = isempty(kw) ? _render(p, t) : p(; kw...)(t)

const _DATE_CODES = ('y', 'Y', 'm', 'u', 'U', 'e', 'E', 'd', 'H', 'I', 'M', 'S', 's', 'p', 'j')

function _tokens(body::AbstractString)
    ts = _DateToken[]
    lit = IOBuffer()
    i, n = firstindex(body), lastindex(body)
    while i <= n
        c = body[i]
        if c == '\\' && i < n
            i = nextind(body, i)
            write(lit, body[i])
            i = nextind(body, i)
        elseif c in _DATE_CODES
            position(lit) > 0 && push!(ts, String(take!(lit)))
            w = 1
            j = nextind(body, i)
            while j <= n && body[j] == c
                w += 1
                j = nextind(body, j)
            end
            push!(ts, (c, w))
            i = j
        else
            write(lit, c)
            i = nextind(body, i)
        end
    end
    position(lit) > 0 && push!(ts, String(take!(lit)))
    return ts
end

function _format(io::IO, d::DatePart, dt)
    for tok in d.tokens
        tok isa String ? write(io, tok) : _format_field(io, tok[1], tok[2], dt)
    end
end

function _format_field(io::IO, c::Char, w::Int, dt)
    if c == 'y'
        str = string(year(dt); pad=w)
        l = lastindex(str)
        print(io, l == w ? str : SubString(str, l - (w - 1), l))
    elseif c == 'Y'
        print(io, string(year(dt); pad=w))
    elseif c == 'm'
        print(io, string(month(dt); pad=w))
    elseif c == 'd'
        print(io, string(day(dt); pad=w))
    elseif c == 'j'
        print(io, string(dayofyear(dt); pad=w))
    elseif c == 'H'
        print(io, string(hour(dt); pad=w))
    elseif c == 'I'
        h = hour(dt)
        print(io, string(h > 12 ? h - 12 : h == 0 ? 12 : h; pad=w))
    elseif c == 'M'
        print(io, string(minute(dt); pad=w))
    elseif c == 'S'
        print(io, string(second(dt); pad=w))
    elseif c == 's'
        ms = millisecond(dt)
        str = ms % 100 == 0 ? string(div(ms, 100)) :
              ms % 10 == 0 ? string(div(ms, 10); pad=2) :
              string(ms; pad=3)
        print(io, rpad(str, w, '0'))
    elseif c == 'u'
        print(io, monthabbr(month(dt)))
    elseif c == 'U'
        print(io, monthname(month(dt)))
    elseif c == 'e'
        print(io, dayabbr(dayofweek(dt)))
    elseif c == 'E'
        print(io, dayname(dayofweek(dt)))
    elseif c == 'p'
        print(io, hour(dt) < 12 ? "AM" : "PM")
    end
end

# Whether one step's name equals the next's, which would make a whole range fetch a single file.
function _repeats(parts, cadence)
    dates = [x for x in parts if x isa DatePart]
    isempty(dates) && return false
    at(t) = sprint(io -> foreach(d -> _format(io, d, d.stop ? t + cadence - Millisecond(1) : t), dates))
    t = DateTime(2001)  # Aligned to every usual cadence; a Monday, so `Week` steps land on boundaries.
    return at(t) == at(t + cadence)
end

function _parse_pattern(s::AbstractString)
    parts = _Part[]
    i = firstindex(s)
    while true
        j = findnext('{', s, i)
        if isnothing(j)
            i <= lastindex(s) && push!(parts, s[i:end])
            return parts
        end
        k = findnext('}', s, j)
        isnothing(k) && throw(ArgumentError("unterminated '{' in pattern $(repr(s))"))
        j > i && push!(parts, s[i:prevind(s, j)])
        push!(parts, _placeholder(s[nextind(s, j):prevind(s, k)], s))
        i = nextind(s, k)
    end
end

function _placeholder(body, s)
    isempty(body) && throw(ArgumentError("empty placeholder '{}' in pattern $(repr(s))"))
    i = findfirst(':', body)
    if isnothing(i)
        occursin(',', body) && return "{$body}"  # Alternatives, left for `resolve_url`.
        j = findfirst('|', body)
        isnothing(j) && return KeyPart(Symbol(body), nothing)
        name = Symbol(body[1:prevind(body, j)])
        mod = body[nextind(body, j):end]
        mod in ("U", "L") && return KeyPart(name, only(mod))
        m = match(r"^0([1-9][0-9]*)$", mod)
        w = isnothing(m) ? 0 : something(tryparse(Int, something(m[1])), 0)
        w > 0 || throw(ArgumentError("unknown modifier in {$body} of pattern $(repr(s)); use |U, |L, or |0N"))
        return KeyPart(name, w)
    end
    name = body[1:prevind(body, i)]
    name in ("t", "t1") ||
        throw(ArgumentError("unknown time {$name} in pattern $(repr(s)); use {t:…} or {t1:…} for times, {name|U}, {name|L}, or {name|0N} for keywords"))
    spec = body[nextind(body, i):end]
    isempty(spec) && throw(ArgumentError("empty date format in {$body} of pattern $(repr(s))"))
    return DatePart(spec, name == "t1")
end

function _render(p::FilePattern, t)
    start = floor(DateTime(_time(t)), p.cadence)
    stop = start + p.cadence - Millisecond(1)  # `{t1:…}`: a monthly file reads `…_20101201_20101231.nc`.
    io = IOBuffer()
    for x in p.parts
        x isa String ? write(io, x) :
        x isa DatePart ? _format(io, x, x.stop ? stop : start) :
        throw(ArgumentError("unfilled placeholder {$(_kpstr(x))} in pattern $(repr(_pattern(p)))"))
    end
    return String(take!(io))
end

_pattern(p::FilePattern) = _pattern(p.parts)
_pattern(parts) = join(x isa String ? x : x isa DatePart ? "{$(x.stop ? "t1" : "t"):$(x.body)}" : "{$(_kpstr(x))}" for x in parts)

Base.show(io::IO, p::FilePattern) = print(io, "FilePattern(", repr(_pattern(p)), p.cadence == Day(1) ? "" : "; cadence = $(p.cadence)", ")")
