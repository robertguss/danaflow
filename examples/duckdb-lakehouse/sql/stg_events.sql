SELECT
  event_id,
  student_id,
  term,
  department,
  score,
  status
FROM raw_events
WHERE score IS NOT NULL;
