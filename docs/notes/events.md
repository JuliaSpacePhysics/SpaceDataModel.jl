# Why there is no `AbstractEvent`

Catalogs fit `DataSource` directly (returning native `NamedTuple` / `DataFrame` / column tables).

- **Tables over `Catalog` wrappers:** returning native `Tables.jl` rows/columns plugs directly into filtering, CSV/review joins, and `FlexiJoins`; bespoke `Catalog`/`EventList` wrappers (e.g. Speasy, ObsPy) force `.to_dataframe()`.
- **Keep catalog rows, analysis windows, and materialization separate:** never embed loaded data in an event (catalogs are filtered before fetching, and one event pulls multiple instruments on different windows). One physical event also has multiple valid epochs and paddings (onset vs. peak, propagation lag, per-instrument context, CME → shock → storm chains), so defaulting `getdata(ds, ev)` silently answers a scientific question.
