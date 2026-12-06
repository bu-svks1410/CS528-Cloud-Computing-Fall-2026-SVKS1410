import os
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent / "app"))
import database
from request_data import extract_request

if (
    os.environ.get("PGDATABASE") != "hw10_test"
    or os.environ.get("PGHOST") != "127.0.0.1"
):
    raise SystemExit("Use a separate local hw10_test database.")
barrier = threading.Barrier(2)


def start(code):
    barrier.wait()
    database.initialize()
    row = extract_request({"X-country": "Canada"}, "/data/0.html", "test")
    row.update(status_code=code, method="GET", zone="local")
    database.save_request(row)
    database.close_connection()
    return row["request_id"]


with ThreadPoolExecutor(2) as pool:
    ids = list(pool.map(start, [200, 404]))
database.initialize()
db = database.get_connection()
assert (
    db.execute(
        "SELECT count(*) FROM requests WHERE request_id=ANY(%s)", (ids,)
    ).fetchone()[0]
    == 2
)
assert db.execute(
    "SELECT request_id,error_code FROM request_errors WHERE request_id=ANY(%s)", (ids,)
).fetchall() == [(ids[1], 404)]
print("Concurrent initialization, preservation and error recording passed.")
