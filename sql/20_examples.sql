-- Each question is answered several ways: with a custom aggregate and with
-- the workarounds you need without one. All answers to a question return
-- the same rows (checked by sql/30_check.sql).
-- Run with:  mariadb flightdb2 < sql/20_examples.sql

USE flightdb2;

-- ===========================================================================
-- Q1. Median airport elevation (feet) per country, with the airport count.
-- ===========================================================================

-- Q1-A: custom aggregate. It is an ordinary aggregate, so it sits next to
-- COUNT(*) in a plain GROUP BY.
SELECT country,
       COUNT(*)             AS airports,
       median_of(elevation) AS median_elevation
  FROM airports
 GROUP BY country
 ORDER BY airports DESC
 LIMIT 10;

-- Q1-B: built-in MEDIAN() window function. MariaDB has MEDIAN, but only as a
-- window function: it cannot be used with GROUP BY. It returns one row per
-- airport, so we need DISTINCT to get one row per country, and COUNT(*) has
-- to become a window function too.
SELECT DISTINCT
       country,
       COUNT(*)          OVER (PARTITION BY country) AS airports,
       MEDIAN(elevation) OVER (PARTITION BY country) AS median_elevation
  FROM airports
 ORDER BY airports DESC
 LIMIT 10;

-- Q1-C: portable SQL. Number the rows of each country in elevation order and
-- average the one or two rows in the middle.
SELECT country,
       MAX(cnt)       AS airports,
       AVG(elevation) AS median_elevation
  FROM (SELECT country,
               elevation,
               ROW_NUMBER() OVER (PARTITION BY country ORDER BY elevation) AS rn,
               COUNT(*)     OVER (PARTITION BY country)                    AS cnt
          FROM airports
         WHERE elevation IS NOT NULL) AS ranked
 WHERE rn IN (FLOOR((cnt + 1) / 2), CEIL((cnt + 1) / 2))
 GROUP BY country
 ORDER BY airports DESC
 LIMIT 10;

-- ===========================================================================
-- Q2. Each airline's hub: the airport most of its routes depart from.
--     (Ties go to the alphabetically first airport code.)
-- ===========================================================================

-- Q2-A: custom aggregate.
SELECT al.name,
       COUNT(*)           AS routes,
       mode_of(r.src_ap)  AS hub
  FROM routes r
  JOIN airlines al ON al.alid = r.alid
 GROUP BY al.alid, al.name
 ORDER BY routes DESC, al.alid
 LIMIT 10;

-- Q2-B: window function. Count routes per (airline, airport), rank the
-- airports inside each airline, keep rank 1.
SELECT name, routes, hub
  FROM (SELECT al.alid,
               al.name,
               r.src_ap AS hub,
               SUM(COUNT(*))  OVER (PARTITION BY al.alid) AS routes,
               ROW_NUMBER()   OVER (PARTITION BY al.alid
                                    ORDER BY COUNT(*) DESC, r.src_ap) AS rn
          FROM routes r
          JOIN airlines al ON al.alid = r.alid
         GROUP BY al.alid, al.name, r.src_ap) AS ranked
 WHERE rn = 1
 ORDER BY routes DESC, alid
 LIMIT 10;

-- Q2-C: correlated subquery. For every airline, run a separate query that
-- finds its most frequent departure airport.
SELECT al.name,
       COUNT(*) AS routes,
       (SELECT r2.src_ap
          FROM routes r2
         WHERE r2.alid = al.alid
         GROUP BY r2.src_ap
         ORDER BY COUNT(*) DESC, r2.src_ap
         LIMIT 1) AS hub
  FROM routes r
  JOIN airlines al ON al.alid = r.alid
 GROUP BY al.alid, al.name
 ORDER BY routes DESC, al.alid
 LIMIT 10;
