SELECT al.name,
       COUNT(*)          AS routes,
       mode_of(r.src_ap) AS hub
  FROM routes r
  JOIN airlines al ON al.alid = r.alid
 GROUP BY al.alid, al.name
