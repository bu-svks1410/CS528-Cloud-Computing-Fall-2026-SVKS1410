import os
import threading
import psycopg

_local = threading.local()


def configure():
    if os.getenv("SECRET"):
        import google.auth
        from google.auth.transport.requests import AuthorizedSession
        import base64

        credentials, _ = google.auth.default(
            scopes=["https://www.googleapis.com/auth/cloud-platform"]
        )
        url = f"https://secretmanager.googleapis.com/v1/projects/{os.environ['PROJECT_ID']}/secrets/{os.environ['SECRET']}/versions/latest:access"
        with AuthorizedSession(credentials) as session:
            response = session.get(url, timeout=20)
            response.raise_for_status()
            os.environ["PGPASSWORD"] = base64.b64decode(
                response.json()["payload"]["data"]
            ).decode()


def get_connection():
    db = getattr(_local, "db", None)
    if db is None or db.closed:
        db = psycopg.connect(
            connect_timeout=10,
            autocommit=True,
            options="-c timezone=UTC -c statement_timeout=30000 -c search_path=hw10",
        )
        _local.db = db
    return db


def initialize():
    db = get_connection()
    with db.transaction():
        db.execute("SELECT pg_advisory_xact_lock(52810)")
        db.execute("CREATE SCHEMA IF NOT EXISTS hw10")
        db.execute("""CREATE TABLE IF NOT EXISTS hw10.requests (
            request_id uuid PRIMARY KEY, run_id text NOT NULL, received_at timestamptz NOT NULL,
            country text, client_ip text, gender text, age_group text, income_group text,
            is_banned boolean NOT NULL, client_time timestamp, requested_file text NOT NULL,
            status_code integer NOT NULL, method text NOT NULL, zone text NOT NULL)""")
        db.execute("""CREATE TABLE IF NOT EXISTS hw10.request_errors (
            request_id uuid PRIMARY KEY REFERENCES hw10.requests(request_id),
            request_time timestamptz NOT NULL, requested_file text NOT NULL,
            error_code integer NOT NULL CHECK (error_code <> 200))""")


def save_request(row):
    db = get_connection()
    with db.transaction():
        db.execute(
            """INSERT INTO hw10.requests
            (request_id,run_id,received_at,country,client_ip,gender,age_group,income_group,
             is_banned,client_time,requested_file,status_code,method,zone)
            VALUES (%(request_id)s,%(run_id)s,%(received_at)s,%(country)s,%(client_ip)s,
            %(gender)s,%(age_group)s,%(income_group)s,%(is_banned)s,%(client_time)s,
            %(requested_file)s,%(status_code)s,%(method)s,%(zone)s)""",
            row,
        )
        if row["status_code"] != 200:
            db.execute(
                """INSERT INTO hw10.request_errors
                (request_id,request_time,requested_file,error_code)
                VALUES (%(request_id)s,%(received_at)s,%(requested_file)s,%(status_code)s)""",
                row,
            )


def close_connection():
    db = getattr(_local, "db", None)
    if db is not None:
        db.close()
