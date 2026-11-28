SELECT
  e.student_id,
  CAST(s.cohort_year AS INTEGER) AS cohort_year,
  e.course_id,
  c.department,
  e.term,
  CAST(e.gpa AS REAL) AS gpa,
  e.status
FROM raw_enrollments e
JOIN raw_students s ON s.student_id = e.student_id
JOIN raw_courses c ON c.course_id = e.course_id
