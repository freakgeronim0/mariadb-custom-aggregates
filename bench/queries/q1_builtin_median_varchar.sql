SELECT DISTINCT
       country,
       COUNT(*)          OVER (PARTITION BY country) AS airports,
       MEDIAN(elevation) OVER (PARTITION BY country) AS median_elevation
  FROM (SELECT CAST(country AS CHAR(100)) AS country, elevation
          FROM airports) AS a
