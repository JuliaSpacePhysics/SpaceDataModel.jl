@testitem "mask_invalid!" begin
    using SpaceDataModel: mask_invalid!, mask_invalid, ValidityChecks
    using Dates

    A = Float32[1 2; 3 4; 5 6]
    @test isnan.(mask_invalid(A; validmin = [1, 4], validmax = [3, 6], dims = 2)) == Bool[0 1; 0 0; 1 0]
    @test isnan.(mask_invalid(A, ValidityChecks(Float32, nothing, [1, 3, 5], [1, 3, 5]))) == Bool[0 1; 0 1; 0 1]

    B = [1.0, -1.0e31]
    @test mask_invalid!(B, B, ValidityChecks(Float64, [-1.0e31], nothing, nothing)) === B
    @test isnan(B[2])

    I = mask_invalid(Int16[-1, 3, 40], ValidityChecks(Int16, Int16(-1), 0, 32))
    @test I isa Vector{Float32}
    @test isequal(I, Float32[NaN, 3, NaN])

    @test isnan(mask_invalid(Float32[-1.0f31], ValidityChecks(Float32, -1.0e31, nothing, nothing))[1])
    @test isequal(mask_invalid(Float32[-99, 1]; fillval = -99, validmin = NaN), Float32[NaN, 1])

    R = reshape(Float64.(1:24), 2, 3, 4)
    @test_throws DimensionMismatch mask_invalid(R, ValidityChecks(Float64, nothing, nothing, 1:6))
    @test_throws DimensionMismatch mask_invalid(A; fillval = [0, 1, 2], validmax = [1, 2])
    @test size(mask_invalid(zeros(Float32, 0, 4), ValidityChecks(Float32, -1, [0, 1], [2, 3])[1:0], 1)) == (0, 4)
    @test isnan.(mask_invalid(R, ValidityChecks(Float64, nothing, nothing, [1, 100])))[:, :, 1] == Bool[0 1 1; 0 0 0]
    P = rand(Float32, 3, 100)
    P[2, 7] = 0.35  # a fill within the bounds of some components only
    tiles = ValidityChecks(Float32, P[2, 7], [0.2, 0.3, 0.4], 0.9)
    @test isnan(mask_invalid(P, tiles)[2, 7])
    @test isequal(mask_invalid(P, tiles), permutedims(mask_invalid(permutedims(P), tiles, 2)))

    D = PermutedDimsArray(rand(Float32, 5, 2, 3), (2, 3, 1))
    for (dims, n) in ((1, 2), (2, 3), (3, 5))
        checks = ValidityChecks(Float32, nothing, fill(0.2, n), fill(0.8, n) .- (0:(n - 1)) ./ 10)
        masked = mask_invalid(D, checks, dims)
        @test masked isa PermutedDimsArray{Float32, 3, (2, 3, 1)}
        @test isequal(masked, mask_invalid(collect(D), checks, dims))
    end

    c = ValidityChecks(Float64, -1, [0, 1, 2], nothing)
    @test c[2].validmin == [1.0]
    @test c[2].fillval == [-1.0]
    @test Base.return_types(ValidityChecks, (Type{Float32}, Any, Any, Any)) == [ValidityChecks{Float32}]

    s = ValidityChecks(Float32, "-1.00E+31", "1997, 146, 0", [DateTime(2030)])
    @test isequal(mask_invalid(Float32[-1.0f31, -1.0f30, 1.0f30], s), Float32[NaN, -1.0f30, 1.0f30])

    overlapping = Float32.(1:1025)
    mask_invalid!(view(overlapping, 2:1025), view(overlapping, 1:1024))
    @test overlapping[2:end] == Float32.(1:1024)
    @test_throws DimensionMismatch mask_invalid!(zeros(2, 3), zeros(3, 2))

    t = [DateTime(2000)]
    @test mask_invalid(t) === t
end
