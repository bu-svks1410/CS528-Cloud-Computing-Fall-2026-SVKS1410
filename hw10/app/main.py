import os
import traceback

from database import configure, initialize, save_request, close_connection
from http_core import Handler as BaseHandler, Server, storage_client
from request_data import extract_request


class Handler(BaseHandler):
    def download_file(self, name):
        blob = storage_client().bucket(os.environ["BUCKET_NAME"]).blob(name)
        return blob.download_as_bytes(timeout=20), blob.content_type or "text/html"

    def read_file(self, name):
        return self.download_file(name)

    def log_event(self, *args, **kwargs):
        try:
            super().log_event(*args, **kwargs)
        except Exception:
            traceback.print_exc()

    def reply(self, status, body, content_type="text/plain; charset=utf-8"):
        self.record["status_code"] = status
        try:
            save_request(self.record)
        except Exception:
            traceback.print_exc()
            close_connection()
            self.log_event("database_failed", "Request could not be saved", 503)
            return super().reply(503, "503 Database unavailable\n")
        super().reply(status, body, content_type)

    def dispatch(self):
        if self.command == "GET" and self.path == "/healthz":
            self.send_response(200)
            self.send_header("Content-Length", "3")
            self.end_headers()
            self.wfile.write(b"OK\n")
            return
        self.record = extract_request(
            self.headers, self.path, os.getenv("RUN_ID", "hw10")
        )
        self.record.update(method=self.command, zone=os.getenv("ZONE", "local"))
        self.request_id = str(self.record["request_id"])
        self.serve()

    do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = dispatch
    do_CONNECT = do_OPTIONS = do_TRACE = do_PATCH = dispatch


if __name__ == "__main__":
    configure()
    initialize()
    with Server(("0.0.0.0", 8080), Handler) as server:
        server.serve_forever()
