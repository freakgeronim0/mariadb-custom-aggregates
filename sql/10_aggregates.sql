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
-- A median needs every value of the group. Stored programs have no arrays,
-- so we collect the values as text, "v1,v2,v3,...", and at the end turn the
-- text into a JSON array, unnest it with JSON_TABLE, sort it, and pick the
-- middle value (or the average of the two middle ones for an even count).
--
-- Why the small buffer: SET vals = CONCAT(vals, ...) copies the whole string
-- every time, so appending one value per row costs O(n^2) for a group of n
-- rows. We append to a short buffer instead and move the buffer into the big
-- string once the buffer is longer than 500 characters (dozens of values),
-- so the big string is copied far less often. The limit counts characters,
-- not values, because one value can be long: a 255-character string can
-- grow to ~1500 characters after JSON escaping, and the buffer (4000) always
-- has room for one more value on top of 500.
-- See bench/results.md for the measured effect.
-- ---------------------------------------------------------------------------
DROP FUNCTION IF EXISTS median_of //
CREATE AGGREGATE FUNCTION median_of(x DOUBLE) RETURNS DOUBLE
BEGIN
  DECLARE vals   LONGTEXT      DEFAULT '';  -- ",v1,v2,..." (leading comma)
  DECLARE buf    VARCHAR(4000) DEFAULT '';  -- the most recent values
  DECLARE n      INT           DEFAULT 0;   -- number of non-NULL values
  DECLARE skip   INT;
  DECLARE take   INT;
  DECLARE result DOUBLE;

  DECLARE CONTINUE HANDLER FOR NOT FOUND
  BEGIN
    IF n = 0 THEN
      RETURN NULL;
    END IF;
    SET vals = CONCAT('[', SUBSTRING(CONCAT(vals, buf), 2), ']');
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
      SET buf = CONCAT(buf, ',', x);
      SET n = n + 1;
      IF CHAR_LENGTH(buf) > 500 THEN
        SET vals = CONCAT(vals, buf);
        SET buf = '';
      END IF;
    END IF;
  END LOOP;
END //

-- ---------------------------------------------------------------------------
-- mode_of(x): the most frequent non-NULL value in a group.
-- Ties are broken by taking the smallest value, so the result is deterministic.
--
-- Same pattern as median_of. The values are strings, so each one is wrapped
-- with JSON_QUOTE before it goes into the text; at the end JSON_TABLE turns
-- the text into rows and GROUP BY counts them.
-- ---------------------------------------------------------------------------
DROP FUNCTION IF EXISTS mode_of //
CREATE AGGREGATE FUNCTION mode_of(x VARCHAR(255)) RETURNS VARCHAR(255)
BEGIN
  DECLARE vals   LONGTEXT      DEFAULT '';
  DECLARE buf    VARCHAR(4000) DEFAULT '';
  DECLARE n      INT           DEFAULT 0;
  DECLARE result VARCHAR(255);

  DECLARE CONTINUE HANDLER FOR NOT FOUND
  BEGIN
    IF n = 0 THEN
      RETURN NULL;
    END IF;
    SET vals = CONCAT('[', SUBSTRING(CONCAT(vals, buf), 2), ']');
    SELECT v INTO result
      FROM JSON_TABLE(vals, '$[*]' COLUMNS (v VARCHAR(255) PATH '$')) AS jt
     GROUP BY v
     ORDER BY COUNT(*) DESC, v
     LIMIT 1;
    RETURN result;
  END;

  LOOP
    FETCH GROUP NEXT ROW;
    IF x IS NOT NULL THEN
      SET buf = CONCAT(buf, ',', JSON_QUOTE(x));
      SET n = n + 1;
      IF CHAR_LENGTH(buf) > 500 THEN
        SET vals = CONCAT(vals, buf);
        SET buf = '';
      END IF;
    END IF;
  END LOOP;
END //

-- ---------------------------------------------------------------------------
-- percentile_of(x, p): the p-th percentile (0 <= p <= 1) of the non-NULL
-- values of x, interpolated between neighbours the same way as the built-in
-- PERCENTILE_CONT. percentile_of(x, 0.5) is the median.
--
-- Shows a custom aggregate with two arguments. Both are evaluated for every
-- row, so p could in principle change from row to row; we require it to be
-- the same in the whole group and raise an error otherwise.
-- ---------------------------------------------------------------------------
DROP FUNCTION IF EXISTS percentile_of //
CREATE AGGREGATE FUNCTION percentile_of(x DOUBLE, p DOUBLE) RETURNS DOUBLE
BEGIN
  DECLARE vals   LONGTEXT      DEFAULT '';
  DECLARE buf    VARCHAR(4000) DEFAULT '';
  DECLARE n      INT           DEFAULT 0;
  DECLARE pct    DOUBLE;                    -- p of the first row
  DECLARE pos    DOUBLE;                    -- 0-based position in sorted values
  DECLARE lo     INT;
  DECLARE lo_val DOUBLE;
  DECLARE hi_val DOUBLE;

  DECLARE CONTINUE HANDLER FOR NOT FOUND
  BEGIN
    IF n = 0 THEN
      RETURN NULL;
    END IF;
    SET vals = CONCAT('[', SUBSTRING(CONCAT(vals, buf), 2), ']');
    SET pos = pct * (n - 1);
    SET lo  = FLOOR(pos);
    -- the value at position lo and the one after it (the same one at the end)
    SELECT MIN(v), MAX(v) INTO lo_val, hi_val
      FROM (SELECT v
              FROM JSON_TABLE(vals, '$[*]' COLUMNS (v DOUBLE PATH '$')) AS jt
             ORDER BY v
             LIMIT lo, 2) AS around;
    RETURN lo_val + (pos - lo) * (hi_val - lo_val);
  END;

  LOOP
    FETCH GROUP NEXT ROW;
    IF pct IS NULL THEN
      IF p IS NULL OR p < 0 OR p > 1 THEN
        SIGNAL SQLSTATE '22003'
          SET MESSAGE_TEXT = 'percentile_of: p must be between 0 and 1';
      END IF;
      SET pct = p;
    ELSEIF NOT (p <=> pct) THEN
      SIGNAL SQLSTATE '22023'
        SET MESSAGE_TEXT = 'percentile_of: p must be the same for every row of a group';
    END IF;
    IF x IS NOT NULL THEN
      SET buf = CONCAT(buf, ',', x);
      SET n = n + 1;
      IF CHAR_LENGTH(buf) > 500 THEN
        SET vals = CONCAT(vals, buf);
        SET buf = '';
      END IF;
    END IF;
  END LOOP;
END //

DELIMITER ;
