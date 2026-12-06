import sys
from database import configure, get_connection

if __name__ == "__main__":
    configure()
    table = sys.argv[1]
    order = {"requests": "received_at", "request_errors": "request_time"}[table]
    with get_connection().cursor() as cursor:
        with cursor.copy(
            f"COPY (SELECT * FROM hw10.{table} ORDER BY {order}) TO STDOUT WITH CSV HEADER"
        ) as rows:
            for row in rows:
                sys.stdout.buffer.write(row)
