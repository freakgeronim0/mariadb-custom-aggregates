-- Correctness checks for median_of, mode_of, percentile_of and geomean_of.
-- Run with:  mariadb flightdb2 < sql/30_check.sql
-- Prints one PASS/FAIL line per check and a summary line at the end.
--
-- The reference answers come from plain SQL (window functions, correlated
-- subqueries) and from MariaDB's built-in MEDIAN() window function.

USE flightdb2;

CREATE OR REPLACE TEMPORARY TABLE checks (
  id    INT AUTO_INCREMENT PRIMARY KEY,
  name  VARCHAR(200),
  ok    BOOLEAN
);

-- ---------------------------------------------------------------------------
-- 1. Real data, median: elevation per country (237 groups)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TEMPORARY TABLE m_custom AS
  SELECT country AS g, median_of(elevation) AS m FROM airports GROUP BY country;

CREATE OR REPLACE TEMPORARY TABLE m_rownum AS
  SELECT country AS g, AVG(elevation) AS m
    FROM (SELECT country, elevation,
                 ROW_NUMBER() OVER (PARTITION BY country ORDER BY elevation) AS rn,
                 COUNT(*)     OVER (PARTITION BY country)                    AS cnt
            FROM airports WHERE elevation IS NOT NULL) AS r
   WHERE rn IN (FLOOR((cnt + 1) / 2), CEIL((cnt + 1) / 2))
   GROUP BY country;

CREATE OR REPLACE TEMPORARY TABLE m_builtin AS
  SELECT DISTINCT country AS g, MEDIAN(elevation) OVER (PARTITION BY country) AS m
    FROM airports;

INSERT INTO checks (name, ok)
SELECT 'airports: median_of = ROW_NUMBER() median, every country',
       COUNT(*) = (SELECT COUNT(*) FROM m_custom) AND SUM(c.m <=> r.m) = COUNT(*)
  FROM m_custom c JOIN m_rownum r USING (g);

INSERT INTO checks (name, ok)
SELECT 'airports: median_of = built-in MEDIAN() OVER, every country',
       COUNT(*) = (SELECT COUNT(*) FROM m_custom) AND SUM(ABS(c.m - b.m) < 1e-9) = COUNT(*)
  FROM m_custom c JOIN m_builtin b USING (g);

-- percentile_of against the built-in PERCENTILE_CONT, for several p
CREATE OR REPLACE TEMPORARY TABLE ps (p DOUBLE);
INSERT INTO ps VALUES (0), (0.1), (0.25), (0.37), (0.5), (0.9), (1);

CREATE OR REPLACE TEMPORARY TABLE p_custom AS
  SELECT ps.p, a.country AS g, percentile_of(a.elevation, ps.p) AS v
    FROM airports a CROSS JOIN ps
   GROUP BY ps.p, a.country;

CREATE OR REPLACE TEMPORARY TABLE p_builtin AS
  SELECT DISTINCT ps.p, a.country AS g,
         PERCENTILE_CONT(ps.p) WITHIN GROUP (ORDER BY a.elevation)
           OVER (PARTITION BY ps.p, a.country) AS v
    FROM airports a CROSS JOIN ps;

INSERT INTO checks (name, ok)
SELECT 'airports: percentile_of = built-in PERCENTILE_CONT, 7 values of p x every country',
       COUNT(*) = (SELECT COUNT(*) FROM p_custom) AND SUM(ABS(c.v - b.v) < 1e-9) = COUNT(*)
  FROM p_custom c JOIN p_builtin b USING (p, g);

INSERT INTO checks (name, ok)
SELECT 'airports: percentile_of(x, 0.5) = median_of(x), every country',
       SUM(c.v <=> m.m) = COUNT(*)
  FROM p_custom c JOIN m_custom m USING (g)
 WHERE c.p = 0.5;

-- ---------------------------------------------------------------------------
-- 2. Real data, mode: hub airport per airline (547 groups)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TEMPORARY TABLE h_custom AS
  SELECT r.alid AS g, mode_of(r.src_ap) AS h
    FROM routes r JOIN airlines al ON al.alid = r.alid GROUP BY r.alid;

CREATE OR REPLACE TEMPORARY TABLE h_rownum AS
  SELECT g, h
    FROM (SELECT r.alid AS g, r.src_ap AS h,
                 ROW_NUMBER() OVER (PARTITION BY r.alid ORDER BY COUNT(*) DESC, r.src_ap) AS rn
            FROM routes r JOIN airlines al ON al.alid = r.alid
           GROUP BY r.alid, r.src_ap) AS x
   WHERE rn = 1;

CREATE OR REPLACE TEMPORARY TABLE h_subq AS
  SELECT al.alid AS g,
         (SELECT r2.src_ap FROM routes r2 WHERE r2.alid = al.alid
           GROUP BY r2.src_ap ORDER BY COUNT(*) DESC, r2.src_ap LIMIT 1) AS h
    FROM airlines al
   WHERE EXISTS (SELECT 1 FROM routes r WHERE r.alid = al.alid);

INSERT INTO checks (name, ok)
SELECT 'routes: mode_of = ROW_NUMBER() mode, every airline',
       COUNT(*) = (SELECT COUNT(*) FROM h_custom) AND SUM(c.h <=> r.h) = COUNT(*)
  FROM h_custom c JOIN h_rownum r USING (g);

INSERT INTO checks (name, ok)
SELECT 'routes: mode_of = correlated-subquery mode, every airline',
       COUNT(*) = (SELECT COUNT(*) FROM h_custom) AND SUM(c.h <=> s.h) = COUNT(*)
  FROM h_custom c JOIN h_subq s USING (g);

-- geomean_of (sql/50_oracle_mode.sql) against EXP(AVG(LN(x))), relative error
CREATE OR REPLACE TEMPORARY TABLE airline_size AS
  SELECT al.country, COUNT(*) AS routes
    FROM routes r JOIN airlines al ON al.alid = r.alid
   GROUP BY al.alid, al.country;

INSERT INTO checks (name, ok)
SELECT 'airlines: geomean_of = EXP(AVG(LN(x))), every country',
       SUM(ABS(a.g - b.g) < 1e-9 * b.g) = COUNT(*) AND COUNT(*) > 100
  FROM (SELECT country, geomean_of(routes) AS g FROM airline_size GROUP BY country) AS a
  JOIN (SELECT country, EXP(AVG(LN(routes))) AS g FROM airline_size GROUP BY country) AS b
 USING (country);

-- ---------------------------------------------------------------------------
-- 3. Synthetic numbers: every group size from 1 to 300, with NULLs,
--    negative and fractional values. Group size 300 crosses the text buffer
--    limit several times.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TEMPORARY TABLE nums (g INT, v DOUBLE);
INSERT INTO nums
SELECT a.seq,
       IF(b.seq MOD 7 = 0, NULL, CAST(b.seq * 7919 MOD 1000 AS SIGNED) - 500 + b.seq / 3)
  FROM seq_1_to_300 a JOIN seq_1_to_300 b ON b.seq <= a.seq;

CREATE OR REPLACE TEMPORARY TABLE n_custom AS
  SELECT g, median_of(v) AS m FROM nums GROUP BY g;
CREATE OR REPLACE TEMPORARY TABLE n_rownum AS
  SELECT g, AVG(v) AS m
    FROM (SELECT g, v,
                 ROW_NUMBER() OVER (PARTITION BY g ORDER BY v) AS rn,
                 COUNT(*)     OVER (PARTITION BY g)            AS cnt
            FROM nums WHERE v IS NOT NULL) AS r
   WHERE rn IN (FLOOR((cnt + 1) / 2), CEIL((cnt + 1) / 2))
   GROUP BY g;

INSERT INTO checks (name, ok)
SELECT 'synthetic: median_of exact for group sizes 1..300 (NULLs, negatives)',
       COUNT(*) = 300 AND SUM(c.m <=> r.m) = 300
  FROM n_custom c LEFT JOIN n_rownum r USING (g);

-- ---------------------------------------------------------------------------
-- 4. Edge cases
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TEMPORARY TABLE edge (g INT, v DOUBLE, s VARCHAR(255) CHARACTER SET utf8mb4);
INSERT INTO edge VALUES
  (1, 5, NULL), (1, 1, NULL), (1, 3, NULL),         -- odd count
  (2, 4, NULL), (2, 1, NULL), (2, 2, NULL), (2, 10, NULL),  -- even count
  (3, NULL, NULL), (3, NULL, NULL),                 -- only NULLs
  (4, -2.5, NULL);                                  -- single value

INSERT INTO checks (name, ok)
SELECT 'median_of: {1,3,5} = 3',          median_of(v) = 3   FROM edge WHERE g = 1;
INSERT INTO checks (name, ok)
SELECT 'median_of: {1,2,4,10} = 3',       median_of(v) = 3   FROM edge WHERE g = 2;
INSERT INTO checks (name, ok)
SELECT 'median_of: only NULLs -> NULL',   median_of(v) IS NULL FROM edge WHERE g = 3;
INSERT INTO checks (name, ok)
SELECT 'median_of: single value',         median_of(v) = -2.5 FROM edge WHERE g = 4;
INSERT INTO checks (name, ok)
SELECT 'median_of: no rows at all -> NULL', median_of(v) IS NULL FROM edge WHERE g = 99;
INSERT INTO checks (name, ok)
SELECT 'mode_of: no rows at all -> NULL',   mode_of(s) IS NULL FROM edge WHERE g = 99;
INSERT INTO checks (name, ok)
SELECT 'mode_of: only NULLs -> NULL',       mode_of(s) IS NULL FROM edge WHERE g = 3;

-- Strings that could break the text/JSON encoding inside mode_of.
CREATE OR REPLACE TEMPORARY TABLE strs (g INT, s VARCHAR(255) CHARACTER SET utf8mb4);
INSERT INTO strs VALUES
  (1, 'a,b'), (1, 'a,b'), (1, 'c'),                                -- comma
  (2, 'say "hi"'), (2, 'say "hi"'), (2, 'x'),                      -- double quotes
  (3, CONCAT('C:', CHAR(92), 'dir')), (3, CONCAT('C:', CHAR(92), 'dir')), (3, 'y'),  -- backslash
  (4, CONCAT(CHAR(92), 'u0041')), (4, CONCAT(CHAR(92), 'u0041')), (4, 'A'),          -- looks like a JSON escape
  (5, 'Мюнхен'), (5, 'Мюнхен'), (5, 'München'),                    -- non-ASCII
  (6, ''), (6, ''), (6, 'z'),                                      -- empty string
  (7, 'b'), (7, 'a'), (7, 'b'), (7, 'a');                          -- tie -> smallest
INSERT INTO strs
SELECT 8, CONCAT(REPEAT('"', 200), LPAD(seq MOD 5, 55, '0')) FROM seq_1_to_500;
INSERT INTO strs
SELECT 8, CONCAT(REPEAT('"', 200), LPAD(3, 55, '0')) FROM seq_1_to_3;  -- 255 chars, 3 wins

CREATE OR REPLACE TEMPORARY TABLE s_custom AS
  SELECT g, mode_of(s) AS h FROM strs GROUP BY g;

INSERT INTO checks (name, ok)
SELECT 'mode_of: comma inside value',       BINARY h = 'a,b'      FROM s_custom WHERE g = 1;
INSERT INTO checks (name, ok)
SELECT 'mode_of: double quotes',            BINARY h = 'say "hi"' FROM s_custom WHERE g = 2;
INSERT INTO checks (name, ok)
SELECT 'mode_of: backslash',                BINARY h = CONCAT('C:', CHAR(92), 'dir') FROM s_custom WHERE g = 3;
INSERT INTO checks (name, ok)
SELECT 'mode_of: text that looks like a JSON escape', BINARY h = CONCAT(CHAR(92), 'u0041') FROM s_custom WHERE g = 4;
INSERT INTO checks (name, ok)
SELECT 'mode_of: non-ASCII text',           BINARY h = 'Мюнхен'   FROM s_custom WHERE g = 5;
INSERT INTO checks (name, ok)
SELECT 'mode_of: empty string is a value',  BINARY h = ''         FROM s_custom WHERE g = 6;
INSERT INTO checks (name, ok)
SELECT 'mode_of: tie goes to smallest',     BINARY h = 'a'        FROM s_custom WHERE g = 7;
INSERT INTO checks (name, ok)
SELECT 'mode_of: 503 values of 255 chars (buffer flushes)',
       BINARY h = CONCAT(REPEAT('"', 200), LPAD(3, 55, '0')) FROM s_custom WHERE g = 8;

-- ---------------------------------------------------------------------------
SELECT IF(ok, 'PASS', 'FAIL') AS result, name AS `check` FROM checks ORDER BY id;

SELECT IF(SUM(NOT ok OR ok IS NULL) = 0,
          CONCAT('ALL ', COUNT(*), ' CHECKS PASSED'),
          CONCAT(SUM(NOT ok OR ok IS NULL), ' OF ', COUNT(*), ' CHECKS FAILED')) AS summary
  FROM checks;
