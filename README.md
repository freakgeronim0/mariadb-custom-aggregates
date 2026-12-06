A project for area 2, "Custom aggregate functions in SQL" for the [MariaDB student database projects, 2026-09](https://mariadb.org/bachelor_hackathon_2026-09/).

# Middle Ground: custom aggregate functions in MariaDB

Team **Middle Ground**: Evgeny Khrupov (solo). Developed on MariaDB 13.1.2.

SQL has no `GROUP BY` aggregate for the median, the mode or a percentile.
MariaDB lets you write one in SQL with `CREATE AGGREGATE FUNCTION`. I wrote
four, ran them on real flight data next to the SQL they replace, and measured
the cost.

**Findings**

- The query becomes half as long and reads like the question, but runs 2-3x
  slower than a hand-written window query. Just calling a custom aggregate
  costs 1-2 µs per row.
- How the function stores a group's values decides its speed. The obvious
  `JSON_ARRAY_APPEND` is quadratic; a text buffer is 3-6.6x faster. The
  temporary table from the [MariaDB docs example](https://mariadb.com/docs/server/server-usage/stored-routines/stored-functions/stored-aggregate-functions.md)
  is 2.5x slower and fails when called twice in one query.
- Custom aggregates cannot be window functions, take `DISTINCT`, or be called
  directly in `HAVING`.
- The built-in `MEDIAN() OVER` is 11x slower when the grouping column is
  `TEXT` instead of `VARCHAR`: the `DISTINCT` it needs falls back to a
  row-by-row duplicate scan for BLOB columns, as the server source shows.

## Run it

Needs MariaDB 10.6+ (for `JSON_TABLE`), `git` and `bash` (Git Bash on Windows), with
`local_infile` enabled on the server (the default).

```sh
git clone https://github.com/freakgeronim0/mariadb-custom-aggregates.git
cd mariadb-custom-aggregates
./setup.sh                          # or: MARIADB="mariadb -u root -p" ./setup.sh
```

`setup.sh` downloads [mariadb/openflights](https://github.com/mariadb/openflights)
at a pinned commit, **drops and recreates the database `flightdb2`**, loads
the data, installs the functions and runs the checks:

```text
      7698 airports, 6162 airlines, 67663 routes
[4/4] Installing custom aggregates and running checks...
      ALL 23 CHECKS PASSED
```

Credentials come from `$MARIADB` or your client config, never from the repo.
Then: `mariadb flightdb2 < sql/20_examples.sql` for the comparisons,
`bench/run.sh` for the benchmark (~2 minutes).

## The functions

| Function | Returns | File |
|---|---|---|
| `median_of(x)` | median; mean of the two middle values for an even count | [sql/10_aggregates.sql](sql/10_aggregates.sql) |
| `mode_of(x)` | most frequent value; ties go to the smallest | [sql/10_aggregates.sql](sql/10_aggregates.sql) |
| `percentile_of(x, p)` | `p`-th percentile, interpolated like `PERCENTILE_CONT` | [sql/10_aggregates.sql](sql/10_aggregates.sql) |
| `geomean_of(x)` | geometric mean of positive values, in Oracle syntax | [sql/50_oracle_mode.sql](sql/50_oracle_mode.sql) |

All ignore NULLs and return NULL for an empty group.

```sql
SELECT country, ROUND(AVG(elevation)) AS avg, median_of(elevation) AS median,
       ROUND(percentile_of(elevation, 0.9)) AS p90
  FROM airports GROUP BY country HAVING COUNT(*) >= 200 ORDER BY median DESC LIMIT 5;
```

```text
| country       | avg  | median | p90  |
| Brazil        | 1126 |  772.5 | 2609 |
| Canada        |  847 |  708.5 | 2139 |
| United States | 1109 |    601 | 3294 |
| France        |  656 |    433 | 1301 |
| China         | 1987 |    387 | 5696 |
```

China's average airport is at 1 987 ft, its typical one at 387 ft: twelve
airports on the Tibetan Plateau pull the average up.

## How a custom aggregate works

The body runs once per group. `FETCH GROUP NEXT ROW` waits for the next row
and fills the parameters; when the group ends it raises `NOT FOUND`, and the
handler returns the result. Local variables belong to one call.

```sql
CREATE AGGREGATE FUNCTION noop_agg(x DOUBLE) RETURNS INT
BEGIN
  DECLARE n INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND RETURN n;   -- group ended
  LOOP
    FETCH GROUP NEXT ROW;                            -- x = next row's value
    SET n = n + 1;
  END LOOP;
END
```

In Oracle mode ([sql/50_oracle_mode.sql](sql/50_oracle_mode.sql)) the end of
the group is the `NO_DATA_FOUND` exception. The function keeps its
`sql_mode`, so it is callable from default-mode sessions.

A median needs every value of the group, and stored programs have no arrays.
I tried three designs ([bench/variants.sql](bench/variants.sql)):

1. **JSON array**, `JSON_ARRAY_APPEND` per row: rewrites the whole array
   every row, O(n²).
2. **Temporary table**, as in the docs: linear, but creates a table per
   group, and the table belongs to the session, not the call.
3. **Text buffer** (kept): append `,value` to a `VARCHAR(4000)`, move it into
   a `LONGTEXT` every 500 characters, and at the end unnest with `JSON_TABLE`
   and take the middle with `ORDER BY v LIMIT skip, take`. Strings are stored
   as `JSON_QUOTE(x)`.

## Data

[OpenFlights](https://openflights.org/data.php) via mariadb/openflights,
commit `1608b8d`, schema unchanged:

| Table | Rows | Used for |
|---|---:|---|
| `airports` | 7 698 | median `elevation` per `country`: groups of 1 to 1 512 rows |
| `routes` | 67 663 | mode of `src_ap` (departure airport) per airline (`alid`) |
| `airlines` | 6 162 | airline names; airline size per country for `geomean_of` |

Real data because it is skewed (airlines average 123 routes, the median
airline flies 34, Ryanair 2 484), so median and mode visibly differ from
`AVG`, and group sizes vary, which storing aggregates are sensitive to. I
kept `country` as `TEXT`, as the dataset ships it, and measured the effect.
Controlled runs use `bench_rows`: 100 000 formula-generated `DOUBLE` rows,
grouped by 10, 100, 1 000 or 10 000.

## Side by side

**Q1. Median elevation per country.** With the aggregate:

```sql
SELECT country, COUNT(*) AS airports, median_of(elevation) AS median_elevation
  FROM airports
 GROUP BY country
```

Without it:

```sql
SELECT country, MAX(cnt) AS airports, AVG(elevation) AS median_elevation
  FROM (SELECT country, elevation,
               ROW_NUMBER() OVER (PARTITION BY country ORDER BY elevation) AS rn,
               COUNT(*)     OVER (PARTITION BY country)                    AS cnt
          FROM airports
         WHERE elevation IS NOT NULL) AS ranked
 WHERE rn IN (FLOOR((cnt + 1) / 2), CEIL((cnt + 1) / 2))
 GROUP BY country
```

**Q2. Each airline's hub**, the airport most of its routes leave from:

```sql
SELECT al.name, COUNT(*) AS routes, mode_of(r.src_ap) AS hub
  FROM routes r JOIN airlines al ON al.alid = r.alid
 GROUP BY al.alid, al.name
```

Without it:

```sql
SELECT name, routes, hub
  FROM (SELECT al.alid, al.name, r.src_ap AS hub,
               SUM(COUNT(*)) OVER (PARTITION BY al.alid) AS routes,
               ROW_NUMBER()  OVER (PARTITION BY al.alid
                                   ORDER BY COUNT(*) DESC, r.src_ap) AS rn
          FROM routes r JOIN airlines al ON al.alid = r.alid
         GROUP BY al.alid, al.name, r.src_ap) AS ranked
 WHERE rn = 1
```

The timed files are in [bench/queries/](bench/queries/) (characters counted
without indentation):

| Q1: median | Lines | Chars | ms |
|---|---:|---:|---:|
| `median_of` | 5 | 110 | 61 |
| built-in `MEDIAN() OVER` + `DISTINCT` | 5 | 155 | 177 |
| same, `country` cast to `VARCHAR` | 6 | 223 | 16 |
| `ROW_NUMBER()` | 11 | 343 | 33 |

| Q2: mode | Lines | Chars | ms |
|---|---:|---:|---:|
| `mode_of` | 6 | 138 | 393 |
| `ROW_NUMBER()` | 11 | 317 | 209 |
| correlated subquery | 11 | 239 | 140 |

## Measurements

**Method.** [bench/run.sh](bench/run.sh) runs every query 7 times in one
session, timed by the server (`NOW(6)` before and after), and reports the
median with min-max in [bench/results.md](bench/results.md). All variants
return the same rows from the same data. Machine: AMD Ryzen AI 9 HX 370,
Windows 11, MariaDB 13.1.2 with default settings. Compare ratios, not
absolute times.

**Where the time goes** (Q1/Q2 reduced to key + one aggregate, ms):

| Aggregate | Q1 | Q2 |
|---|---:|---:|
| built-in `COUNT` | 12 | 13 |
| custom aggregate that only counts (`noop_agg`) | 28 | 66 |
| JSON array (v1) | 151 | 1 494 |
| temporary table (docs design) | 124 | — |
| text buffer (`median_of` / `mode_of`) | 49 | 226 |

Calling costs 16 ms over 7 698 rows and 53 ms over 67 184: 0.8-2 µs per row.
The rest is storage.

**Group size** (100 000 rows, median per group, ms):

| Group size | `median_of` | JSON array | temp table | `ROW_NUMBER()` | `MEDIAN() OVER` |
|---:|---:|---:|---:|---:|---:|
| 10 | 483 | 465 | 2 801 | 78 | 65 |
| 100 | 374 | 637 | 972 | 73 | 50 |
| 1 000 | 371 | 3 639 | 695 | 70 | 49 |
| 10 000 | 421 | skipped | 700 | 73 | 56 |

The JSON array grows quadratically, the temp table suffers from many groups,
`median_of` stays flat, and the built-ins on a numeric key are 5-8x faster
throughout.

**Streaming vs. storing** (groups of 1 000, ms): `EXP(AVG(LN(v)))` 16,
`noop_agg` 89, `geomean_of` 154, `median_of` 369. An aggregate that keeps two
numbers costs under 2x the call overhead; one that keeps every value about 4x.

**The `TEXT` key.** Q1 with built-in `MEDIAN() OVER`, split apart (ms,
first N airports):

| Rows | `TEXT`: windows only | `TEXT`: + `DISTINCT` | `VARCHAR`: + `DISTINCT` |
|---:|---:|---:|---:|
| 1 000 | 8 | 12 | 5 |
| 2 000 | 14 | 25 | 7 |
| 4 000 | 22 | 76 | 10 |
| 7 698 | 36 | 172 | 17 |

The windows are only 2x slower on `TEXT`; the `DISTINCT` after them grows
much faster than the row count. The server source explains why
([`JOIN_TAB::remove_duplicates`](https://github.com/MariaDB/server/blob/mariadb-13.1.2/sql/sql_select.cc#L28805),
13.1.2): duplicates are removed with a hash index only if the temporary table
is in memory or has no BLOB fields. A `TEXT` column is a BLOB, so the table
goes to disk (`Created_tmp_disk_tables` 2 vs. 0) and `remove_dup_with_compare`
runs instead: for each distinct row it reads the rest of the table and deletes
the matches, about rows × groups comparisons. The built-in median cannot
avoid that `DISTINCT`; `median_of` needs none.

## Limits

From [sql/40_where_they_fit.sql](sql/40_where_they_fit.sql), on 13.1.2:

| Use | Result |
|---|---|
| `GROUP BY`, no `GROUP BY`, `WITH ROLLUP`, inside expressions, two in one query, median of medians via a derived table | works |
| `HAVING m > 5000` (select alias) | works |
| `HAVING median_of(elevation) > 5000` | `ERROR 1054: Unknown column 'elevation' in 'HAVING'` |
| `median_of(DISTINCT x)` | `ERROR 1064`; use a `SELECT DISTINCT` derived table |
| `median_of(x) OVER (...)` | `ERROR 1064`; use the built-in `MEDIAN() OVER` |

**The docs design breaks.** Two `median_tmp` calls in one query both create
the same session-level table: `ERROR 1050: Table 'median_tmp_vals' already
exists`. The failed call leaves the table behind, so every later call in the
session fails until it is dropped or the client reconnects. See it:
`mariadb --force flightdb2 < bench/temp_table_pitfall.sql`.

**Other notes.** The built-in `MEDIAN()` and `PERCENTILE_CONT()` round to 10
decimals (13 of 301 test groups differ in the 11th). `percentile_of` raises
SQLSTATE `22003` for `p` outside [0, 1] and `22023` if `p` changes within a
group. A group's values are held in memory as text.

## Correctness

[sql/30_check.sql](sql/30_check.sql): 23 checks against the window-function,
subquery and built-in versions on every country and airline, synthetic groups
of 1-300 rows with NULLs and negatives, empty and single-value groups, and
strings with commas, quotes, backslashes, `A`, Cyrillic, ties and
503 × 255-character values. Each bug I planted was caught:

| Planted bug | Result |
|---|---|
| median index off by one | 5 checks fail |
| mode ties go to the largest | 3 fail |
| last buffer not added (median / mode) | 7 / 9 fail |
| buffer never flushed | 4 fail |
| strings quoted without `JSON_QUOTE` | `ERROR 4038`, setup fails |

## When to write one

**Yes:** a statistic with no built-in aggregate whose plain-SQL form needs
window functions and a subquery (median, mode, percentiles); queries written
and read by people, where readability beats a 2-3x slowdown; places windows
reach badly (`WITH ROLLUP`, several statistics in one `GROUP BY`); groups of
thousands of rows, not millions.

**No:** anything with a short plain-SQL form (geometric mean is
`EXP(AVG(LN(x)))`, 10x faster than `geomean_of`); hot queries; per-row results
(use the built-in window functions); state in a temporary table.

Data: OpenFlights, [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/),
downloaded by `setup.sh`, not stored here.
