import sqlite3
import sys

conn = sqlite3.connect(".danaflow/academy.sqlite")
row = conn.execute(
    "SELECT COUNT(*), SUM(CASE WHEN student_id IS NULL OR gpa IS NULL THEN 1 ELSE 0 END) FROM stg_enrollments"
).fetchone()
conn.close()

total, bad_nulls = int(row[0] or 0), int(row[1] or 0)
if total < 20 or bad_nulls > 0:
    print(f"stg_enrollments sanity check failed: total={total}, bad_nulls={bad_nulls}", file=sys.stderr)
    sys.exit(1)

print(f"stg_enrollments ok: {total} rows, 0 nulls")
