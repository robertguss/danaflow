SELECT
  event_id,
  student_id,
  term,
  department,
  score,
  status,
  CASE
    WHEN score >= 90.0 THEN 'high_honors'
    WHEN score >= 80.0 THEN 'honors'
    ELSE 'standard'
  END AS performance_band
FROM stg_events;
