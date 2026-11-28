import csv
import json
import os
import sqlite3

os.makedirs(".danaflow", exist_ok=True)
conn = sqlite3.connect(".danaflow/academy.sqlite")
cur = conn.cursor()

for tbl in ("raw_students", "raw_courses", "raw_enrollments"):
    with open(f"data/{tbl}.csv", newline="", encoding="utf-8") as f:
        rows = list(csv.reader(f))
    cols, body = rows[0], rows[1:]
    col_defs = ", ".join(f'"{c}" TEXT' for c in cols)
    placeholders = ", ".join("?" for _ in cols)
    cur.execute(f'DROP TABLE IF EXISTS "{tbl}"')
    cur.execute(f'CREATE TABLE "{tbl}" ({col_defs})')
    cur.executemany(f'INSERT INTO "{tbl}" VALUES ({placeholders})', body)

conn.commit()
total = cur.execute('SELECT COUNT(*) FROM "raw_enrollments"').fetchone()[0]
conn.close()

meta_file = os.environ.get("DANAFLOW_META_FILE")
if meta_file:
    os.makedirs(os.path.dirname(meta_file), exist_ok=True)
    with open(meta_file, "w", encoding="utf-8") as mf:
        json.dump({"row_count": total}, mf)

print(json.dumps({"ok": True, "row_count": total}))
