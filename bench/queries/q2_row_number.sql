SELECT name, routes, hub
  FROM (SELECT al.alid,
               al.name,
               r.src_ap AS hub,
               SUM(COUNT(*)) OVER (PARTITION BY al.alid) AS routes,
               ROW_NUMBER()  OVER (PARTITION BY al.alid
                                   ORDER BY COUNT(*) DESC, r.src_ap) AS rn
          FROM routes r
          JOIN airlines al ON al.alid = r.alid
         GROUP BY al.alid, al.name, r.src_ap) AS ranked
 WHERE rn = 1
