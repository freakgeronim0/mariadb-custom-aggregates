SELECT DISTINCT
       country,
       COUNT(*)          OVER (PARTITION BY country) AS airports,
       MEDIAN(elevation) OVER (PARTITION BY country) AS median_elevation
  FROM airports
