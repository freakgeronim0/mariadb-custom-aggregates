-- Why median_of keeps its values in a variable and not in a temporary table.
--
-- median_tmp (bench/variants.sql) follows the design of the median example in
-- the MariaDB documentation: CREATE TEMPORARY TABLE inside the aggregate.
-- A temporary table belongs to the session, not to the function call, so:
--
-- Run with --force, so the client continues after the errors:
--   mariadb --force flightdb2 < bench/temp_table_pitfall.sql
-- (bench/run.sh or "mariadb < bench/variants.sql" must have run first.)

USE flightdb2;

SELECT '1. One call per query works:' AS step;
SELECT country, median_tmp(elevation) AS m
  FROM airports WHERE country = 'Iceland' GROUP BY country;

SELECT '2. Two calls in one query fail: both create the same table.' AS step;
-- expected: ERROR 1050 (42S01): Table 'median_tmp_vals' already exists
SELECT country, median_tmp(elevation) AS a, median_tmp(y) AS b
  FROM airports WHERE country = 'Iceland' GROUP BY country;

SELECT '3. ...and the failed call left its table behind, so even a single call now fails in this session:' AS step;
-- expected: ERROR 1050 (42S01) again, until the table is dropped or the client reconnects
SELECT median_tmp(elevation) FROM airports WHERE country = 'Iceland';

SELECT '4. Clean up the session by hand:' AS step;
DROP TEMPORARY TABLE IF EXISTS median_tmp_vals;
SELECT median_tmp(elevation) AS works_again FROM airports WHERE country = 'Iceland';

SELECT '5. median_of keeps its state in local variables, one set per call, so this just works:' AS step;
SELECT country,
       median_of(elevation)          AS median_elevation,
       median_of(y)                  AS median_latitude,
       percentile_of(elevation, 0.9) AS p90_elevation
  FROM airports WHERE country = 'Iceland' GROUP BY country;
