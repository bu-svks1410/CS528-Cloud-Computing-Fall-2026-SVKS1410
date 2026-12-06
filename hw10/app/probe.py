import http.client
import json
import os
import time
from datetime import datetime, timezone


def sample():
    now = datetime.now(timezone.utc)
    row = dict(
        sent=now.timestamp(), utc=now.isoformat(), status=None, zone=None, error=None
    )
    conn = http.client.HTTPConnection(os.environ["LB"], 8080, timeout=3)
    try:
        conn.request(
            "GET",
            "/data/0.html",
            headers={
                "X-country": "Canada",
                "X-client-IP": "203.0.113.20",
                "X-gender": "Male",
                "X-age": "26-35",
                "X-income": "60k-100k",
                "X-time": now.strftime("%F %T"),
            },
        )
        response = conn.getresponse()
        row.update(
            status=response.status,
            zone=response.getheader("X-Server-Zone"),
            request_id=response.getheader("X-Request-ID"),
        )
        response.read()
    except (OSError, http.client.HTTPException) as exc:
        row["error"] = type(exc).__name__ + " " + str(exc)
    finally:
        conn.close()
    row["received"] = time.time()
    return row


if __name__ == "__main__":
    end = time.monotonic() + 150
    while time.monotonic() < end:
        start = time.monotonic()
        print(json.dumps(sample()), flush=True)
        time.sleep(max(0, 1 + start - time.monotonic()))
