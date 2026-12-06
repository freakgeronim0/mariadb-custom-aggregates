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
