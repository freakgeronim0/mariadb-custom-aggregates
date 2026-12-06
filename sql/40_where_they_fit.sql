-- Where a custom aggregate can be used in a query, and where it cannot.
-- Run with:  mariadb flightdb2 < sql/40_where_they_fit.sql
-- Tested on MariaDB 13.1.2. Every statement below works; the ones that do
-- not work are in comments, with the error MariaDB gives.

USE flightdb2;

-- WORKS: whole table, no GROUP BY.
-- (The built-in MEDIAN() needs OVER () and DISTINCT for this.)
SELECT median_of(elevation) AS median_elevation_all_airports
  FROM airports;

-- WORKS: WITH ROLLUP. The NULL row is the median over all airports,
-- computed from the rows, not from the per-country medians.
SELECT *
  FROM (SELECT country, median_of(elevation) AS m
          FROM airports
         GROUP BY country WITH ROLLUP) AS t
 WHERE country IS NULL OR country = 'Iceland';

-- WORKS: in an expression together with built-in aggregates.
-- Countries where the typical airport is much lower than the average one
-- (a few very high airports pull the average up).
SELECT country,
       COUNT(*)                                   AS airports,
       ROUND(AVG(elevation) - median_of(elevation)) AS avg_minus_median
  FROM airports
 GROUP BY country
HAVING airports >= 10
 ORDER BY avg_minus_median DESC
 LIMIT 5;

-- WORKS: an aggregate of an aggregate, through a derived table.
-- The median over countries of each country's median elevation.
SELECT median_of(m) AS median_of_country_medians
  FROM (SELECT median_of(elevation) AS m FROM airports GROUP BY country) AS t;

-- WORKS: HAVING through the select-list alias.
SELECT country, median_of(elevation) AS m
  FROM airports
 GROUP BY country
HAVING m > 5000;

-- DOES NOT WORK: the aggregate call written directly in HAVING.
--   SELECT country FROM airports GROUP BY country HAVING median_of(elevation) > 5000;
--   ERROR 1054 (42S22): Unknown column 'elevation' in 'HAVING'
-- Use the alias form above.

-- DOES NOT WORK: DISTINCT inside the call.
--   SELECT median_of(DISTINCT elevation) FROM airports;
--   ERROR 1064 (42000): You have an error in your SQL syntax ... near 'DISTINCT elevation)'
-- Workaround: take the distinct values in a derived table first.
SELECT median_of(e) AS median_of_distinct_elevations_iceland
  FROM (SELECT DISTINCT elevation AS e FROM airports WHERE country = 'Iceland') AS t;

-- DOES NOT WORK: as a window function.
--   SELECT name, median_of(elevation) OVER (PARTITION BY country) FROM airports;
--   ERROR 1064 (42000): You have an error in your SQL syntax ... near 'OVER (PARTITION BY country)'
-- Workaround: a correlated subquery (runs once per row, so it is slow on big
-- tables), or the built-in MEDIAN() OVER, which exists for exactly this case.
SELECT a.name,
       a.elevation,
       (SELECT median_of(b.elevation) FROM airports b WHERE b.country = a.country) AS country_median
  FROM airports a
 WHERE a.country = 'Iceland'
 LIMIT 3;
