-- A custom aggregate written in Oracle PL/SQL syntax (sql_mode=ORACLE), and
-- an example of a *streaming* aggregate: it keeps two numbers, not the values.
-- Run with:  mariadb flightdb2 < sql/50_oracle_mode.sql
--
-- geomean_of(x): the geometric mean of the positive values in a group,
-- EXP(average of LN(x)). Use it for skewed, positive data where a few huge
-- values make the arithmetic mean misleading.
--
-- Differences from the default syntax in sql/10_aggregates.sql:
--   RETURN instead of RETURNS, AS before the declarations, := for assignment,
--   and the end of the group arrives as the NO_DATA_FOUND exception instead
--   of a NOT FOUND handler.

USE flightdb2;

SET sql_mode = ORACLE;

DELIMITER //
CREATE OR REPLACE AGGREGATE FUNCTION geomean_of(x DOUBLE) RETURN DOUBLE AS
  log_sum DOUBLE := 0;
  n       INT    := 0;
BEGIN
  LOOP
    FETCH GROUP NEXT ROW;
    IF x > 0 THEN              -- LN is undefined for 0 and negatives: skip them
      log_sum := log_sum + LN(x);
      n := n + 1;
    END IF;
  END LOOP;
EXCEPTION
  WHEN NO_DATA_FOUND THEN
    IF n = 0 THEN
      RETURN NULL;
    END IF;
    RETURN EXP(log_sum / n);
END;
//
DELIMITER ;

-- The routine remembers the sql_mode it was created with, so it can be
-- called from a session in the default mode.
SET sql_mode = DEFAULT;

-- How big is a typical airline, in routes? Airline sizes are very skewed:
-- one giant pulls the arithmetic mean far above what most airlines fly.
SELECT al.country,
       COUNT(*)                       AS airlines,
       ROUND(AVG(c.routes), 1)        AS mean_routes,
       ROUND(geomean_of(c.routes), 1) AS geomean_routes,
       ROUND(median_of(c.routes), 1)  AS median_routes
  FROM (SELECT alid, COUNT(*) AS routes FROM routes GROUP BY alid) AS c
  JOIN airlines al ON al.alid = c.alid
 GROUP BY al.country
HAVING airlines >= 10
 ORDER BY airlines DESC
 LIMIT 8;

-- The plain-SQL equivalent is a one-liner, EXP(AVG(LN(x))), which is exactly
-- why the geometric mean is NOT a good reason to write a custom aggregate:
-- see README, "When to write one". Both give the same answer:
SELECT COUNT(*) AS countries,
       SUM(ABS(a.g - b.g) < 1e-9 * b.g) AS equal
  FROM (SELECT al.country, geomean_of(c.routes) AS g
          FROM (SELECT alid, COUNT(*) AS routes FROM routes GROUP BY alid) AS c
          JOIN airlines al ON al.alid = c.alid
         GROUP BY al.country) AS a
  JOIN (SELECT al.country, EXP(AVG(LN(c.routes))) AS g
          FROM (SELECT alid, COUNT(*) AS routes FROM routes GROUP BY alid) AS c
          JOIN airlines al ON al.alid = c.alid
         GROUP BY al.country) AS b
    USING (country);
