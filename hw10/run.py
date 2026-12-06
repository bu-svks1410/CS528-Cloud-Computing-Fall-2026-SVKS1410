import threading
import collections
import csv
import datetime
import json
import os
import pathlib
import subprocess
import sys
import time

os.umask(0o077)
root = pathlib.Path(__file__).resolve().parent
os.chdir(root)
e = root / "evidence"
e.mkdir(exist_ok=True)


def run(*args):
    return subprocess.check_output(args, text=True)


def save(name, text, show=True):
    (e / name).write_text(text)
    if show:
        print(text, flush=True)


def cloud(*args):
    return ["gcloud", *args, "--project", project]


def ssh(vm, command):
    zone = "us-central1-b" if vm == "b" else "us-central1-a"
    return cloud(
        "compute",
        "ssh",
        prefix + "-" + vm,
        "--zone",
        zone,
        "--tunnel-through-iap",
        "--command",
        command,
    )


def health():
    raw = run(
        *cloud(
            "compute",
            "backend-services",
            "get-health",
            prefix + "-backend",
            "--region",
            "us-central1",
            "--format=json",
        )
    )
    save("health.json", raw)
    states = {
        s["instance"].split("/")[-1]: s["healthState"]
        for group in json.loads(raw)
        for s in (group.get("status") or {}).get("healthStatus", [])
    }
    if states != {prefix + "-a": "HEALTHY", prefix + "-b": "HEALTHY"}:
        raise SystemExit(
            "Wait for both backends to become healthy and repeat this step."
        )
    for vm in ("a", "b", "listener"):
        print(vm, run(*ssh(vm, "systemctl is-active hw10")).strip())


def tables(stage):
    for table in ("requests", "request_errors"):
        cmd = (
            "cd /opt/hw10 && set -a && . ./config && env/bin/python export.py " + table
        )
        raw = run(*ssh("b", cmd))
        if not raw.startswith("request_id,"):
            raise SystemExit("Unexpected database export output")
        save(stage + "-" + table + ".csv", raw, stage == "functional")
    rows = list(csv.DictReader((e / (stage + "-requests.csv")).open()))
    errors = list(csv.DictReader((e / (stage + "-request_errors.csv")).open()))
    expected = {
        r["request_id"]: r["status_code"] for r in rows if r["status_code"] != "200"
    }
    if expected != {r["request_id"]: r["error_code"] for r in errors}:
        raise SystemExit("Error rows do not match the requests.")
    if any(r["requested_file"] == "/healthz" for r in rows):
        raise SystemExit("Health probe found in the database.")
    print(
        len(rows),
        "requests,",
        len(errors),
        "errors",
        collections.Counter(r["status_code"] for r in rows),
    )
    return rows


def logs():
    rows = tables("functional")
    if len(rows) < 26:
        raise SystemExit(
            "Fewer than 15 client and 11 curl records. Inspect the client output."
        )
    save(
        "listener.txt",
        run(*ssh("listener", "sudo journalctl -u hw10 --no-pager -o cat")),
    )
    events = run(
        *cloud(
            "storage",
            "cat",
            f"gs://{project}-{prefix}-logs/hw10-logs/forbidden-requests.jsonl",
        )
    )
    save("notifications.jsonl", events)
    raw = run(
        *cloud(
            "logging",
            "read",
            'log_id("hw10-web-server")',
            "--freshness=24h",
            "--limit=1000",
            "--format=json",
        )
    )
    wanted = {
        r["request_id"]: {"400": "CRITICAL", "404": "WARNING", "501": "ERROR"}.get(
            r["status_code"]
        )
        for r in rows
        if r["status_code"] != "200"
    }
    entries = [
        v
        for v in json.loads(raw)
        if v.get("jsonPayload", {}).get("request_id") in wanted
    ]
    save("logs.json", json.dumps(entries, indent=2), False)
    seen = {(v["jsonPayload"]["request_id"], v["severity"]) for v in entries}
    notified = {json.loads(line)["request_id"] for line in events.splitlines() if line}
    print(collections.Counter(v["severity"] for v in entries))
    if not set(wanted.items()) <= seen or any(
        r["request_id"] not in notified
        for r in rows
        if r["is_banned"] == "t" and r["status_code"] == "400"
    ):
        raise SystemExit(
            "Check the logs and notifications. Allow time for delivery and rerun logs."
        )
    save(
        "verified.txt",
        "Database errors, Cloud Logging severities and forbidden notifications verified.\n",
    )


def summary(rows, stop):
    after = [r for r in rows if r["sent"] >= stop]

    def ok(r):
        return r["status"] == 200 and not r["error"]

    stable = []
    for r in after:
        if ok(r) and r["zone"] == "us-central1-b":
            stable.append(r)
        else:
            stable.clear()
    elapsed = round(stable[0]["received"] - stop, 3) if len(stable) >= 10 else None
    return dict(
        stop_requested_utc=datetime.datetime.fromtimestamp(
            stop, datetime.timezone.utc
        ).isoformat(),
        before=dict(
            collections.Counter(r["zone"] for r in rows if r["sent"] < stop and ok(r))
        ),
        after=dict(collections.Counter(r["zone"] for r in after if ok(r))),
        errors=sum(not ok(r) for r in after),
        timeouts=sum(
            "timeout" in str(r["error"]).lower()
            or "timed out" in str(r["error"]).lower()
            for r in after
        ),
        consecutive_final_b=len(stable),
        elapsed_seconds=elapsed,
        tenth_success_seconds=(
            round(stable[9]["received"] - stop, 3) if elapsed is not None else None
        ),
        within_60_seconds=elapsed is not None and elapsed <= 60,
    )


def track_health(stop):
    with (e / "outage-health.jsonl").open("w") as out:
        while time.time() - stop < 85:
            try:
                raw = run(
                    *cloud(
                        "compute",
                        "backend-services",
                        "get-health",
                        prefix + "-backend",
                        "--region",
                        "us-central1",
                        "--format=json",
                    )
                )
                groups = json.loads(raw)
                states = {
                    g["backend"].split("/")[-1]: [
                        s["healthState"]
                        for s in (g.get("status") or {}).get("healthStatus", [])
                    ]
                    for g in groups
                }
                row = dict(seconds=round(time.time() - stop, 3), states=states)
            except Exception as error:
                row = dict(seconds=round(time.time() - stop, 3), error=str(error))
            print(json.dumps(row), file=out, flush=True)
            time.sleep(3)


def failover():
    health()
    if (e / "probes.jsonl").exists():
        raise SystemExit(
            "A probe file already exists. Preserve it before repeating the experiment."
        )
    rows = []
    stop = None
    process = subprocess.Popen(
        ssh("listener", "cd /opt/hw10 && set -a && . ./config && python3 -u probe.py"),
        stdout=subprocess.PIPE,
        text=True,
    )
    with (e / "probes.jsonl").open("x") as out:
        for line in process.stdout:
            row = json.loads(line)
            rows.append(row)
            print(line.strip(), flush=True)
            out.write(line)
            out.flush()
            if (
                stop is None
                and len(rows) >= 15
                and {r["zone"] for r in rows if r["status"] == 200 and not r["error"]}
                >= {"us-central1-a", "us-central1-b"}
            ):
                stop = time.time()
                task = subprocess.Popen(
                    cloud(
                        "compute",
                        "instances",
                        "stop",
                        prefix + "-a",
                        "--zone",
                        "us-central1-a",
                        "--quiet",
                    )
                )
                save("stop.txt", str(stop))
                monitor = threading.Thread(target=track_health, args=(stop,))
                monitor.start()
    if process.wait() != 0 or stop is None:
        raise SystemExit("Incomplete probe run. Inspect both backends.")
    monitor.join()
    if task.wait() != 0:
        raise SystemExit("Stop failed.")
    state = run(
        *cloud(
            "compute",
            "instances",
            "describe",
            prefix + "-a",
            "--zone",
            "us-central1-a",
            "--format=json",
        )
    )
    info = json.loads(state)
    save(
        "stopped.json",
        json.dumps(
            {k: info.get(k) for k in ("name", "status", "lastStopTimestamp")}, indent=2
        ),
    )
    if info["status"] != "TERMINATED":
        raise SystemExit("Server A is still running.")
    save("failover.json", json.dumps(summary(rows, stop), indent=2))
    tables("final")


def inventory(stage):
    commands = [
        "compute instances list",
        "compute disks list",
        "compute addresses list",
        "compute forwarding-rules list",
        "compute backend-services list",
        "compute health-checks list",
        "compute instance-groups list",
        "compute firewall-rules list",
        "compute networks list",
        "compute networks subnets list",
        "sql instances list",
        "pubsub topics list",
        "pubsub subscriptions list",
        "iam service-accounts list",
        "secrets list",
        "storage buckets list",
    ]
    found = {}
    for cmd in commands:
        data = json.loads(run(*cloud(*cmd.split(), "--format=json")))
        names = [v.get("email") or v.get("name", "") for v in data]
        found[cmd] = [name for name in names if prefix in name]
    for label, cmd in [
        ("project", ["projects", "get-iam-policy", project]),
        ("input", ["storage", "buckets", "get-iam-policy", "gs://" + bucket]),
    ]:
        policy = json.loads(run(*cloud(*cmd, "--format=json")))
        found[label + " IAM"] = [
            m for b in policy.get("bindings", []) for m in b["members"] if prefix in m
        ]
    save(stage + "-inventory.json", json.dumps(found, indent=2))
    save(
        stage + "-input.txt",
        run(*cloud("storage", "ls", "gs://" + bucket + "/data/0.html")),
    )
    if stage == "after":
        state = run("terraform", "state", "list")
        save("remaining-state.txt", state)
        if state.strip() or any(found.values()):
            raise SystemExit(
                "Resources still listed. Review the inventory and repeat after propagation."
            )
        print(
            "Terraform state is empty. No matching active resources found. HW2 input is present."
        )


def main():
    global project, prefix, bucket
    action = sys.argv[1]
    if action == "after":
        project, prefix, bucket = json.loads((e / "deployment.json").read_text())
    else:
        project, prefix, bucket = [
            run("terraform", "output", "-raw", k).strip()
            for k in ("project", "prefix", "input_bucket")
        ]
        save("deployment.json", json.dumps([project, prefix, bucket]), False)
    if action == "before":
        inventory("before")
        health()
    elif action == "test":
        health()
        with (e / "client-curl.txt").open("w") as output:
            result = subprocess.run(
                ssh("listener", "bash /opt/hw10/checks.sh"),
                stdout=output,
                stderr=subprocess.STDOUT,
            )
        if result.returncode:
            print((e / "client-curl.txt").read_text()[-3000:])
            raise SystemExit("The functional run failed. Inspect the saved output.")
        print((e / "client-curl.txt").read_text()[-3600:])
    elif action == "logs":
        logs()
    elif action == "failover":
        failover()
    elif action == "after":
        inventory("after")
    elif action == "export":
        tables("final")
    else:
        raise SystemExit("Choose before, test, logs, failover, export or after.")


if __name__ == "__main__":
    main()
