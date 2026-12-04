@testitem "FilePattern rendering" begin
    using SpaceDataModel: FilePattern
    using Dates

    p = FilePattern("https://data.elfin.ucla.edu/{probe}/l1/fgm/{t:yyyy}/{probe}_l1_fgs_{t:yyyymmdd}_v{version}.cdf")

    @test p(Date(2020, 10, 1); probe="ela", version="*") ==
          "https://data.elfin.ucla.edu/ela/l1/fgm/2020/ela_l1_fgs_20201001_v*.cdf"
    @test p("2020-275"; probe="ela", version="*") == p(Date(2020, 10, 1); probe="ela", version="*")

    @test_throws ArgumentError p(Date(2020, 10, 1); probe="ela")
    @test endswith(p(Date(2020, 10, 1); probe="ela", version="03"), "_v03.cdf")

    # One selector spelled two ways along the path: `|U`/`|L` case and `|0N` zero-padding modifiers
    two = FilePattern("{probe|U}/l2/{probe}_l2_{t:yyyymmdd}.cdf")
    @test two(Date(2026, 4, 1); probe = "ts2") == "TS2/l2/ts2_l2_20260401.cdf"
    @test_throws ArgumentError FilePattern("{probe|X}.cdf")
    @test_throws ArgumentError FilePattern("{probe|0}.cdf")
    @test_throws ArgumentError FilePattern("{probe|003}.cdf")
    @test_throws ArgumentError FilePattern("{probe|099999999999999999999}.cdf")
    @test repr(FilePattern("v{version|02}.cdf"; version = "*")) == "FilePattern(\"v*.cdf\")"
    @test repr(two) == "FilePattern(\"{probe|U}/l2/{probe}_l2_{t:yyyymmdd}.cdf\")"

    @test FilePattern("{dn,sci}_g{id}_{t:yyyymmdd}.nc"; id=16)(Date(2022, 4, 25)) == "{dn,sci}_g16_20220425.nc"

    # A Date carries no hour, but an hourly pattern must still render
    @test FilePattern("f_{t:yyyymmddHH}.cdf"; cadence=Hour(1))(Date(2020, 10, 1)) == "f_2020100100.cdf"

    # Separators inside a date field and day of year
    @test FilePattern("{t:yyyy-mm-dd}/{t:yyyy}/{t:jjj}/f_{t:yyyyjjj}.cdf")(Date(2020, 10, 1)) ==
          "2020-10-01/2020/275/f_2020275.cdf"
    @test FilePattern("f_{t:yyyy-mm-ddTHH:MM:SS}.cdf"; cadence=Hour(1))(DateTime(2020, 10, 1, 5, 30)) ==
          "f_2020-10-01T05:00:00.cdf"

    # GOES monthly averages name both ends of the bin; the end is inclusive, and leap years count.
    template = "https://www.ncei.noaa.gov/data/goes-space-environment-monitor/access/avg/{t:yyyy}/{t:mm}/goes{satellite|02}/netcdf/g{satellite|02}_xrs_1m_{t:yyyymm}01_{t1:yyyymmdd}.nc"
    goes = FilePattern(template; cadence=Month(1))
    @test repr(goes) == "FilePattern($(repr(template)); cadence = 1 month)"
    @test endswith(goes(Date(2000, 2); satellite=8), "/goes08/netcdf/g08_xrs_1m_20000201_20000229.nc")
    g13 = goes(; satellite="13")
    @test g13(Date(2012, 2, 15)) ==
          "https://www.ncei.noaa.gov/data/goes-space-environment-monitor/access/avg/2012/02/goes13/netcdf/g13_xrs_1m_20120201_20120229.nc"

    # All Dates specifiers and backslash escapes match `Dates.format`.
    fmt = "yy_yyyy_YY_m_mm_u_U_e_E_d_dd_HH_II_MM_SS_s_sss_p_\\y\\m"
    p_all = FilePattern("{t:$fmt}"; cadence=Millisecond(1))
    for dt in (DateTime(2020, 1, 2, 0, 5, 9, 0), DateTime(2020, 10, 15, 13, 45, 59, 40), DateTime(2020, 12, 31, 12, 0, 0, 123))
        @test p_all(dt) == Dates.format(dt, DateFormat(fmt))
    end
end

@testitem "FilePattern rejects bad patterns" begin
    using SpaceDataModel: FilePattern
    using Dates

    # An unfilled keyword must fail at the call, not render a URL with a hole in it.
    @test_throws ArgumentError FilePattern("f_{probe}.cdf")(Date(2020, 10, 1))
    @test_throws ArgumentError FilePattern("f_{t:}.cdf")

    # A step whose URL repeats the last would fetch one file for a whole range.
    @test_throws ArgumentError FilePattern("f_{t:yyyy}.cdf"; cadence=Day(7))
    @test_throws ArgumentError FilePattern("f_{t:dd}.cdf"; cadence=Month(1))
    @test_throws ArgumentError FilePattern("f_{t:yyyymmdd}.cdf"; cadence=Hour(5))
    @test FilePattern("f_{t:yyyymm}01.cdf"; cadence=Month(1)) isa FilePattern
    @test FilePattern("f_{t:yyyymmdd}.cdf"; cadence=Week(1)) isa FilePattern
end
