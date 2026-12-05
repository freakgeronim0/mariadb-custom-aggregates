-- Custom aggregate functions for MariaDB.
-- Load with:  mariadb flightdb2 < sql/10_aggregates.sql

USE flightdb2;

DELIMITER //

-- ---------------------------------------------------------------------------
-- median_of(x): the median of the non-NULL values in a group.
--
-- How a custom aggregate works in MariaDB:
--   * The function body runs once per group.
--   * Every FETCH GROUP NEXT ROW hands the function the next row of the group;
--     the parameter x then holds that row's value.
--   * When the group has no more rows, FETCH GROUP NEXT ROW raises NOT FOUND.
--     The CONTINUE HANDLER catches it, computes the result and RETURNs it.
--
-- A median needs every value of the group, so we collect them in a JSON array
-- and, at the end, unnest it with JSON_TABLE, sort it, and pick the middle
-- one (or the average of the two middle ones for an even count).
-- ---------------------------------------------------------------------------
DROP FUNCTION IF EXISTS median_of //
CREATE AGGREGATE FUNCTION median_of(x DOUBLE) RETURNS DOUBLE
BEGIN
  DECLARE vals   LONGTEXT DEFAULT '[]';
  DECLARE n      INT      DEFAULT 0;
  DECLARE skip   INT;
  DECLARE take   INT;
  DECLARE result DOUBLE;

  DECLARE CONTINUE HANDLER FOR NOT FOUND
  BEGIN
    IF n = 0 THEN
      RETURN NULL;
    END IF;
    SET skip = (n - 1) DIV 2;          -- values below the middle
    SET take = IF(n MOD 2 = 1, 1, 2);  -- 1 middle value, or 2 for even n
    SELECT AVG(v) INTO result
      FROM (SELECT v
              FROM JSON_TABLE(vals, '$[*]' COLUMNS (v DOUBLE PATH '$')) AS jt
             ORDER BY v
             LIMIT skip, take) AS middle;
    RETURN result;
  END;

  LOOP
    FETCH GROUP NEXT ROW;
    IF x IS NOT NULL THEN
      SET vals = JSON_ARRAY_APPEND(vals, '$', x);
      SET n = n + 1;
    END IF;
  END LOOP;
END //

-- ---------------------------------------------------------------------------
-- mode_of(x): the most frequent non-NULL value in a group.
-- Ties are broken by taking the smallest value, so the result is deterministic.
--
-- Same pattern as median_of: collect the group's values in a JSON array,
-- then count them with JSON_TABLE + GROUP BY when the group is exhausted.
-- ---------------------------------------------------------------------------
DROP FUNCTION IF EXISTS mode_of //
CREATE AGGREGATE FUNCTION mode_of(x VARCHAR(255)) RETURNS VARCHAR(255)
BEGIN
  DECLARE vals   LONGTEXT DEFAULT '[]';
  DECLARE result VARCHAR(255);

  DECLARE CONTINUE HANDLER FOR NOT FOUND
  BEGIN
    SELECT v INTO result
      FROM JSON_TABLE(vals, '$[*]' COLUMNS (v VARCHAR(255) PATH '$')) AS jt
     GROUP BY v
     ORDER BY COUNT(*) DESC, v
     LIMIT 1;
    RETURN result;   -- stays NULL if the group had no non-NULL values
  END;

  LOOP
    FETCH GROUP NEXT ROW;
    IF x IS NOT NULL THEN
      SET vals = JSON_ARRAY_APPEND(vals, '$', x);
    END IF;
  END LOOP;
END //

DELIMITER ;
