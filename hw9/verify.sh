#!/usr/bin/env bash
cd "$(dirname "$0")"
source settings.sh
gc container clusters get-credentials "$CLUSTER" --zone="$ZONE"
IP=$(kubectl -n hw9 get service web -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
URL="http://$IP:8080"
START=$(date -u +%Y-%m-%dT%H:%M:%SZ)
OUT="evidence/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
exec > >(tee "$OUT/verification.txt") 2>&1
kubectl -n hw9 get deployments,pods,services -o wide
remote 'hostname && sudo systemctl is-active hw9-subscriber'
probe() {
    local name=$1 expected=$2 status
    shift 2
    printf '\n%s\n' "$name"
    printf 'curl '
    printf '%q ' "$@"
    printf '\n'
    status=$(curl --noproxy '*' --connect-timeout 10 --max-time 60 -sS -D "$OUT/$name.headers" -o "$OUT/$name.body" -w '%{http_code}' "$@")
    cat "$OUT/$name.headers"
    if [[ "$status" != "$expected" ]]; then echo "Expected $expected, received $status"; return 1; fi
}
probe GET 200 "$URL/data/0.html"
probe missing 404 "$URL/data/hw9-missing-$(date +%s).html"
for method in PUT DELETE HEAD CONNECT OPTIONS TRACE PATCH; do
    if [[ "$method" == HEAD ]]; then
        probe HEAD 501 -I "$URL/data/0.html"
    else
        probe "$method" 501 -X "$method" "$URL/data/0.html"
    fi
done
probe Iran 400 -H 'X-country: Iran' "$URL/data/0.html"
id_from() { awk 'tolower($1)=="x-request-id:" {gsub(/\r/,"",$2); print $2}' "$OUT/$1.headers"; }
IRAN_ID=$(id_from Iran)
[[ -n "$IRAN_ID" ]]
for attempt in {1..18}; do
    if remote "sudo journalctl -u hw9-subscriber --no-pager -o cat | grep -F '$IRAN_ID'" > "$OUT/subscriber.txt"; then break; fi
    sleep 5
done
grep -F "$IRAN_ID" "$OUT/subscriber.txt"
FILTER="logName=\"projects/$PROJECT_ID/logs/hw9-web-server\" AND timestamp>=\"$START\""
for attempt in {1..24}; do
    gc logging read "$FILTER" --limit=1000 --format=json > "$OUT/errors.json"
    complete=true
    for name in missing PUT DELETE HEAD CONNECT OPTIONS TRACE PATCH Iran; do
        expected=501
        method=$name
        if [[ "$name" == missing ]]; then expected=404; method=GET; fi
        if [[ "$name" == Iran ]]; then expected=400; method=GET; fi
        id=$(id_from "$name")
        if ! jq -e --arg id "$id" --arg method "$method" --argjson status "$expected" 'any(.[]; .jsonPayload.request_id==$id and .jsonPayload.method==$method and .jsonPayload.status==$status)' "$OUT/errors.json" >/dev/null; then complete=false; break; fi
    done
    if "$complete"; then break; fi
    sleep 5
done
"$complete" || { echo "Cloud Logging match missing for $name"; exit 1; }
echo "Matched 9 request IDs in Cloud Logging."
RUN_START=$(date -u +%Y-%m-%dT%H:%M:%S.%NZ)
remote "hostname && ./http-client -d '$IP' -b none -w data -n 300 -i 11999 -p 8080 -r 528 -t 30"
sleep 2
kubectl -n hw9 logs deployment/web --since-time="$RUN_START" > "$OUT/client-window.jsonl"
jq -Rs '[split("\n")[] | fromjson? | objects | select(.event=="http_response")] | group_by(.status) | map({status:.[0].status, count:length})' "$OUT/client-window.jsonl" | tee "$OUT/client-counts.json"
jq -e '([.[].count]|add)==300 and all(.[]; .status==200 or .status==400) and any(.[]; .status==200)' "$OUT/client-counts.json" >/dev/null
echo "Verified 300 server responses during the VM client run."
echo "Evidence: $OUT"
echo "Browser: $URL/data/0.html"
