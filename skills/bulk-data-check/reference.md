# reference.md

Python facts behind the bulk-data rule, checked against the documentation of numpy 2.5, pandas 3.1, pyarrow 26, numba 0.68 (numba publishes only a rolling `stable` tree) and polars 2.2, retrieved 2026-11-30. Every finding cites the line it rests on; nothing here is from memory. "Bulk data" is data whose size grows with the input: rows, candles, events, series, files. A loop over a fixed handful of things (columns, parameters, a dozen files) is not bulk.

## Per-element loops and what replaces them

- pandas itself warns: "Iterating through pandas objects is generally slow. In many cases, iterating manually over the rows is not needed" — look for a vectorized solution first — https://pandas.pydata.org/docs/user_guide/basics.html#iteration
- `DataFrame.iterrows()` yields each row as a new `Series`; it does not preserve dtypes across a row and is the slowest way to walk a frame — https://pandas.pydata.org/docs/reference/api/pandas.DataFrame.iterrows.html
- `DataFrame.apply(axis=1)` and `Series.apply` with a Python function call the interpreter once per row or element; they are loops, not vector operations — https://pandas.pydata.org/docs/reference/api/pandas.DataFrame.apply.html
- `groupby(...).apply` with a Python function calls it once per group; `.agg` / `.transform` with a built-in name (`"sum"`, `"mean"`, `"cumsum"`) run the compiled group kernels instead — https://pandas.pydata.org/docs/user_guide/groupby.html
- Building a frame by adding rows in a loop is the documented anti-pattern: "It is not recommended to build DataFrames by adding single rows in a for loop. Build a list of rows and make a DataFrame in a single concat." — https://pandas.pydata.org/docs/reference/api/pandas.concat.html
- `concat` of many pieces can itself turn quadratic (MultiIndex levels folded in one at a time since 2.1) — https://github.com/pandas-dev/pandas/issues/70884
- Object-dtype columns (Python strings, `Decimal`, mixed values) fall back to per-element Python operations; Arrow-backed dtypes keep them in compiled code — https://pandas.pydata.org/docs/user_guide/pyarrow.html
- Replacement: ufuncs operate element-wise over whole arrays in compiled loops, with broadcasting — https://numpy.org/doc/stable/reference/ufuncs.html
- Replacement: `np.where(cond, a, b)` for a two-way choice, `np.select(condlist, choicelist, default)` for many branches (first matching condition wins) — https://numpy.org/doc/stable/reference/generated/numpy.where.html https://numpy.org/doc/stable/reference/generated/numpy.select.html
- Replacement: `ufunc.accumulate` (`np.maximum.accumulate` is a running maximum, `np.add.accumulate` is `cumsum`) — https://numpy.org/doc/stable/reference/generated/numpy.ufunc.accumulate.html
- Replacement: `shift` and `diff` for lags and differences without a loop — https://pandas.pydata.org/docs/reference/api/pandas.Series.shift.html https://pandas.pydata.org/docs/reference/api/pandas.DataFrame.diff.html
- Replacement: `rolling` and `ewm` windows run in compiled code — https://pandas.pydata.org/docs/reference/window.html
- Replacement: `sliding_window_view` gives a zero-copy windowed view for a custom window function over a numpy array — https://numpy.org/doc/stable/reference/generated/numpy.lib.stride_tricks.sliding_window_view.html
- pandas' own performance guide names Cython and Numba as the way to speed up a function that cannot be expressed in vector operations — https://pandas.pydata.org/docs/user_guide/enhancingperf.html

## Path-dependent loops: compile them

- A path-dependent loop (each step depends on the state after the previous one: a trailing stop, an open position, a running drawdown) has no plain vector form; it belongs in a compiled kernel. `@numba.njit` is nopython mode, compiled lazily on the first call for the concrete argument types — https://numba.readthedocs.io/en/stable/reference/jit-compilation.html
- The first call pays the compilation; `cache=True` writes the compiled code to an on-disk cache so the next process skips it — https://numba.readthedocs.io/en/stable/reference/jit-compilation.html
- A loop inside an `@njit` kernel is compiled machine code, not an interpreted loop; it is the right shape for a recurrence and is not a finding — https://numba.readthedocs.io/en/stable/user/5minguide.html
- `parallel=True` with `prange` parallelises independent iterations only; a recurrence that carries state from step `i` to `i+1` stays a plain `range` loop — https://numba.readthedocs.io/en/stable/user/parallel.html
- Pass plain numpy arrays (`Series.to_numpy()`) into a kernel; pandas objects are not supported in nopython code — https://numba.readthedocs.io/en/stable/reference/pysupported.html
- Inside a kernel only the supported numpy subset compiles; reflected Python lists and sets are deprecated as "fraught with difficulty and often leads to code which does not have good performance" — use arrays or `numba.typed.List` — https://numba.readthedocs.io/en/stable/reference/numpysupported.html https://numba.readthedocs.io/en/stable/reference/deprecation.html

## Data larger than memory: batches and streams

- pandas' scaling guide: load less data (only the columns needed), use efficient dtypes, and use chunking for work that splits into independent pieces — https://pandas.pydata.org/docs/user_guide/scale.html
- `read_csv(chunksize=N)` returns an iterator of frames of `N` rows; `usecols` and an explicit `dtype` cut parse time and peak memory; pin `dtype` so type inference cannot differ between chunks — https://pandas.pydata.org/docs/reference/api/pandas.read_csv.html
- `pyarrow.parquet.ParquetFile.iter_batches(batch_size, columns=...)` streams record batches without materialising the file — https://arrow.apache.org/docs/python/generated/pyarrow.parquet.ParquetFile.html
- `pyarrow.dataset` scans larger-than-memory, multi-file data with column projection and filters pushed down to row-group statistics — https://arrow.apache.org/docs/python/dataset.html
- polars `scan_csv` / `scan_parquet` build a lazy query; `collect(engine="streaming")` executes it in batches so data that does not fit in memory can still be processed — https://docs.pola.rs/user-guide/concepts/streaming/
- `np.load(mmap_mode="r")` and `np.memmap` map an on-disk array and read only the slices touched — https://numpy.org/doc/stable/reference/generated/numpy.load.html https://numpy.org/doc/stable/reference/generated/numpy.memmap.html
- Parquet is columnar and typed: a reader that needs three columns of thirty reads three; CSV is parsed whole, text to numbers, at a peak several times the final frame — https://parquet.apache.org/docs/overview/

## State across batch borders

- The chunked reader carries no state: each chunk is an independent frame. A rolling window of width `w` needs the last `w-1` rows of the previous batch prepended; a cumulative value needs the previous batch's last accumulator — https://pandas.pydata.org/docs/user_guide/io.html#iterating-through-files-chunk-by-chunk
- The same overlap-then-trim pattern is what Dask's `map_overlap` does between partitions — https://docs.dask.org/en/stable/generated/dask.dataframe.map_overlap.html
- A compiled kernel run per batch takes its state (open position, stop level, accumulator) as arguments and returns it, and the caller threads it into the next call; a kernel that starts from a fresh state per batch is wrong whenever a trade or a window spans a border — https://numba.readthedocs.io/en/stable/reference/jit-compilation.html
- A batch size that divides the row count hides border bugs; a test of the batched path uses a size that does not, and compares with the whole-input result — https://pandas.pydata.org/docs/reference/api/pandas.read_csv.html

## Dtypes and memory

- `float32` halves memory against `float64` and keeps about 7 significant digits; long sums lose precision — https://numpy.org/doc/stable/reference/arrays.scalars.html https://numpy.org/doc/stable/user/basics.types.html
- `category` and Arrow-backed strings shrink repeated or string-heavy columns against object dtype; `dtype_backend="pyarrow"` on readers returns Arrow-backed columns — https://pandas.pydata.org/docs/user_guide/pyarrow.html https://pandas.pydata.org/docs/user_guide/categorical.html
- `memory_usage(deep=True)` counts what object columns really hold; the default undercounts them — https://pandas.pydata.org/docs/reference/api/pandas.DataFrame.memory_usage.html

## Money stays exact

- Most decimal fractions have no exact binary floating-point form, so prices and amounts stored as floats drift in sums and comparisons — https://docs.python.org/3/tutorial/floatingpoint.html
- Keep money in integer minor units (cents, or the exchange's tick and lot units) in `int64` vectors: exact and still vectorised — https://numpy.org/doc/stable/user/basics.types.html
- `decimal.Decimal` in a pandas column is object dtype: exact, but every operation is a Python call; a reported aggregation took 70 s against near-instant for a native dtype — https://github.com/pandas-dev/pandas/issues/25168

## Correctness of vectorised code

- `shift(1)` is what makes a value "the past": a decision at bar `t` that reads bar `t`'s own close without the shift sees the future (lookahead), and a backtest built on it looks better than any real trading — https://pandas.pydata.org/docs/reference/api/pandas.Series.shift.html
- A shift or a rolling window applied to the whole frame instead of per group leaks values across group borders (one instrument's data into another's); per-group `shift`/`diff` keep the index and the borders — https://pandas.pydata.org/docs/reference/api/pandas.api.typing.DataFrameGroupBy.shift.html
- So a vectorised rewrite of a loop is tested against the plain loop on a small input, including the first bars and a group border — https://pandas.pydata.org/docs/user_guide/enhancingperf.html

## Measuring

- Peak resident memory of a process: `resource.getrusage(...).ru_maxrss`, reported in bytes on macOS and kilobytes on Linux; the platform difference is a known CPython issue — https://docs.python.org/3/library/resource.html https://github.com/python/cpython/issues/74698
- Measure a child with `RUSAGE_CHILDREN` after it exits, so the measuring process's own memory is not counted — https://docs.python.org/3/library/resource.html
- `tracemalloc` sees numpy buffers (numpy registers its allocations in a separate tracemalloc domain), but not memory that other native libraries allocate; peak RSS is the number that decides whether a run fits — https://numpy.org/doc/stable/reference/c-api/data_memory.html https://docs.python.org/3/library/tracemalloc.html
- Time with `time.perf_counter()`; a numba kernel's first call includes compilation, so warm it on a small input or report the two numbers apart — https://docs.python.org/3/library/time.html#time.perf_counter https://numba.readthedocs.io/en/stable/reference/jit-compilation.html
