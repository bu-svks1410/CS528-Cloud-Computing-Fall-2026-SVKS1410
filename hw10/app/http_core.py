import json
import os
from datetime import datetime, timezone
from functools import lru_cache
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

from google.api_core.exceptions import NotFound
from google.cloud import logging as cloud_logging
from google.cloud import pubsub_v1, storage


from request_data import FORBIDDEN_COUNTRIES, country_name


def object_name(value, bucket):
    if not isinstance(value, str) or not value.strip():
        return None
    name = value.strip().lstrip("/")
    if name.startswith(bucket + "/"):
        name = name[len(bucket) + 1 :]
    if "/" not in name:
        name = "data/" + name
    if not name.startswith("data/"):
        return None
    if any(part in ("", ".", "..") for part in name.split("/")):
        return None
    if "\\" in name or "\x00" in name:
        return None
    return name


@lru_cache(maxsize=1)
def storage_client():
    return storage.Client(project=os.environ["PROJECT_ID"])


@lru_cache(maxsize=1)
def publisher_client():
    return pubsub_v1.PublisherClient()


@lru_cache(maxsize=1)
def cloud_logger():
    client = cloud_logging.Client(project=os.environ["PROJECT_ID"])
    return client.logger("hw10-web-server")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    server_version = "HW10HTTP/1.0"
    sys_version = ""
    timeout = 30

    def log_message(self, format, *args):
        return

    def log_event(self, event, message, status, **details):
        severity = {404: "WARNING", 400: "CRITICAL"}.get(status, "ERROR")
        record = {
            "event": event,
            "message": message,
            "status": status,
            "method": self.command,
            "path": self.path,
            "request_id": self.request_id,
            **details,
        }
        print(json.dumps({**record, "severity": severity}), flush=True)
        cloud_logger().log_struct(record, severity=severity)

    def reply(self, status, body, content_type="text/plain; charset=utf-8"):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.close_connection = True
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Request-ID", self.request_id)
        self.send_header("X-Server-Zone", os.environ.get("ZONE", "local"))
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)
            self.wfile.flush()
        print(
            json.dumps(
                {
                    "event": "http_response",
                    "timestamp": datetime.now(timezone.utc).isoformat(),
                    "request_id": self.request_id,
                    "method": self.command,
                    "status": status,
                    "body_bytes": 0 if self.command == "HEAD" else len(body),
                }
            ),
            flush=True,
        )

    def requested_file(self):
        if self.command == "GET":
            return unquote(urlsplit(self.path).path).lstrip("/")
        if self.headers.get("Transfer-Encoding"):
            raise ValueError("Transfer-Encoding is not supported")
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            raise ValueError("Invalid Content-Length") from None
        if not 0 <= length <= 65536:
            raise ValueError("POST payload must be at most 65536 bytes")
        body = self.rfile.read(length)
        if len(body) != length:
            raise ValueError("Incomplete POST payload")
        text = body.decode("utf-8")
        content_type = self.headers.get_content_type()
        if content_type == "application/json":
            payload = json.loads(text)
            return payload.get("file") if isinstance(payload, dict) else None
        if content_type == "application/x-www-form-urlencoded":
            return parse_qs(text).get("file", [None])[0]
        return text.strip()

    def serve(self):
        if self.command not in ("GET", "POST"):
            self.log_event("unsupported_method", "HTTP method is not implemented", 501)
            self.reply(501, "501 Not Implemented\n")
            return

        value = None
        invalid = False
        try:
            value = self.requested_file()
        except ValueError:
            invalid = True
        if isinstance(value, str):
            self.record["requested_file"] = value.replace(chr(0), "")
        country = country_name(self.headers.get("X-country", ""))
        if country in FORBIDDEN_COUNTRIES:
            event = {
                "event": "forbidden_request",
                "request_id": self.request_id,
                "timestamp": datetime.now(timezone.utc).isoformat(),
                "country": country,
                "method": self.command,
                "path": self.path,
                "status": 400,
                "message": f"Permission denied: request from forbidden country {country}",
            }
            self.log_event("forbidden_request", event["message"], 400, country=country)
            try:
                publisher = publisher_client()
                topic = publisher.topic_path(
                    os.environ["PROJECT_ID"], os.environ["TOPIC_ID"]
                )
                publisher.publish(topic, json.dumps(event).encode("utf-8")).result(
                    timeout=30
                )
            except Exception as error:
                self.log_event(
                    "publish_failed",
                    "Could not publish notification",
                    503,
                    error=str(error),
                )
                self.reply(503, "503 Notification service unavailable\n")
                return
            self.reply(400, "400 Permission denied: forbidden country\n")
            return

        bucket = os.environ["BUCKET_NAME"]
        try:
            if invalid:
                raise ValueError("Invalid request body")
            name = object_name(value, bucket)
        except (ValueError, UnicodeError) as error:
            self.log_event("invalid_request", str(error), 400)
            self.reply(400, "400 Invalid request\n")
            return

        if name is None:
            self.log_event("file_not_found", "No matching file in data/", 404)
            self.reply(404, "404 Not Found\n")
            return

        try:
            contents, content_type = self.read_file(name)
        except NotFound:
            self.log_event(
                "file_not_found", "Requested file does not exist", 404, object=name
            )
            self.reply(404, "404 Not Found\n")
            return
        except Exception as error:
            self.log_event(
                "storage_failed",
                "Could not read storage object",
                503,
                object=name,
                error=str(error),
            )
            self.reply(503, "503 Storage unavailable\n")
            return

        self.reply(200, contents, content_type)


class Server(HTTPServer):
    request_queue_size = 5
    allow_reuse_address = True
