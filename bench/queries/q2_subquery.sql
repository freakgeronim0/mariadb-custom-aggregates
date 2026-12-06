SELECT al.name,
       COUNT(*) AS routes,
       (SELECT r2.src_ap
          FROM routes r2
         WHERE r2.alid = al.alid
         GROUP BY r2.src_ap
         ORDER BY COUNT(*) DESC, r2.src_ap
         LIMIT 1) AS hub
  FROM routes r
  JOIN airlines al ON al.alid = r.alid
 GROUP BY al.alid, al.name
