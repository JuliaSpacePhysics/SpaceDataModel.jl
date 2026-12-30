macro getproperty(value, names::Expr, default = nothing)
    v = esc(value)
    tests = Expr[]
    for name in names.args
        push!(tests, :(hasproperty($v, $name) && (return getproperty($v, $name))))
    end
    return quote
        $(tests...)
        return $(esc(default))
    end
end

print_name(io::IO, var) = printstyled(io, name(var); color = 37)

# like merge to avoid privacy issues
# https://github.com/rafaqz/DimensionalData.jl/issues/1142
_merge(a, b...) = merge(a, b...)
