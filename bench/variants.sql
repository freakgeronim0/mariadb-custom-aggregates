-- Extra aggregates used only by the benchmark (bench/run.sh installs them).
--
--   median_v1 / mode_v1  the first version of median_of / mode_of: every row
--                        is appended with JSON_ARRAY_APPEND. Kept to show how
--                        much the text buffer in sql/10_aggregates.sql saves.
--   noop_agg / noop_agg_str
--                        aggregates that only count rows. They measure the
--                        fixed cost of the custom-aggregate machinery itself
--                        (one FETCH GROUP NEXT ROW per row): no aggregate
--                        written this way can be faster than these.

USE flightdb2;

DELIMITER //

DROP FUNCTION IF EXISTS median_v1 //
CREATE AGGREGATE FUNCTION median_v1(x DOUBLE) RETURNS DOUBLE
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
    SET skip = (n - 1) DIV 2;
    SET take = IF(n MOD 2 = 1, 1, 2);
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

DROP FUNCTION IF EXISTS mode_v1 //
CREATE AGGREGATE FUNCTION mode_v1(x VARCHAR(255)) RETURNS VARCHAR(255)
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
    RETURN result;
  END;
  LOOP
    FETCH GROUP NEXT ROW;
    IF x IS NOT NULL THEN
      SET vals = JSON_ARRAY_APPEND(vals, '$', x);
    END IF;
  END LOOP;
END //

-- median_tmp: the design used by the median example in the MariaDB
-- documentation (Stored Aggregate Functions page): values go into a
-- temporary table created inside the function, one INSERT per row.
-- Works for one call per query, but see bench/temp_table_pitfall.sql.
DROP FUNCTION IF EXISTS median_tmp //
CREATE AGGREGATE FUNCTION median_tmp(x DOUBLE) RETURNS DOUBLE
BEGIN
  DECLARE n      INT DEFAULT 0;
  DECLARE skip   INT;
  DECLARE take   INT;
  DECLARE result DOUBLE;
  DECLARE CONTINUE HANDLER FOR NOT FOUND
  BEGIN
    IF n = 0 THEN
      DROP TEMPORARY TABLE median_tmp_vals;
      RETURN NULL;
    END IF;
    SET skip = (n - 1) DIV 2;
    SET take = IF(n MOD 2 = 1, 1, 2);
    SELECT AVG(v) INTO result
      FROM (SELECT v FROM median_tmp_vals ORDER BY v LIMIT skip, take) AS middle;
    DROP TEMPORARY TABLE median_tmp_vals;
    RETURN result;
  END;
  CREATE TEMPORARY TABLE median_tmp_vals (v DOUBLE);
  LOOP
    FETCH GROUP NEXT ROW;
    IF x IS NOT NULL THEN
      INSERT INTO median_tmp_vals VALUES (x);
      SET n = n + 1;
    END IF;
  END LOOP;
END //

DROP FUNCTION IF EXISTS noop_agg //
CREATE AGGREGATE FUNCTION noop_agg(x DOUBLE) RETURNS INT
BEGIN
  DECLARE n INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND RETURN n;
  LOOP
    FETCH GROUP NEXT ROW;
    SET n = n + 1;
  END LOOP;
END //

DROP FUNCTION IF EXISTS noop_agg_str //
CREATE AGGREGATE FUNCTION noop_agg_str(x VARCHAR(255)) RETURNS INT
BEGIN
  DECLARE n INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND RETURN n;
  LOOP
    FETCH GROUP NEXT ROW;
    SET n = n + 1;
  END LOOP;
END //

DELIMITER ;

-- Synthetic data for the group-size experiment: 100 000 rows, and four
-- grouping columns that split them into groups of 10, 100, 1 000 and 10 000
-- rows. Values are deterministic, so every run sees the same data.
DROP TABLE IF EXISTS bench_rows;
CREATE TABLE bench_rows (
  id     INT PRIMARY KEY,
  g10    INT NOT NULL,
  g100   INT NOT NULL,
  g1000  INT NOT NULL,
  g10000 INT NOT NULL,
  v      DOUBLE,
  s      VARCHAR(10)
) ENGINE=InnoDB;

INSERT INTO bench_rows
SELECT seq,
       seq DIV 10, seq DIV 100, seq DIV 1000, seq DIV 10000,
       (seq * 7919 MOD 100003) / 10,
       CONCAT('k', seq * 31 MOD 50)
  FROM seq_0_to_99999;
