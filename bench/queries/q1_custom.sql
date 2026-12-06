SELECT country,
       COUNT(*)             AS airports,
       median_of(elevation) AS median_elevation
  FROM airports
 GROUP BY country
