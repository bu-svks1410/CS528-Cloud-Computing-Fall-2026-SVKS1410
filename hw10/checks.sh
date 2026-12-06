set -euo pipefail
cd /opt/hw10
source config
printf 'Client VM %s\n' "$(hostname)"
./http-client -d "$LB" -b none -w data -n 15 -i 11999 -p 8080 -r 528 -t 30 -v | awk 'length($0) < 1024 {print}'
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
check() {
  local method=$1 path=$2 expected=$3 country=$4
  shift 4
  printf '\n%s %s %s\n' "$method" "$path" "$country"
  local flags=(-X "$method")
  if [[ $method == HEAD ]]; then flags=(-I); fi
  curl -sS --max-time 40 --http1.1 "${flags[@]}" -D "$tmp/headers" -o "$tmp/body" \
    -H "X-country: $country" -H 'X-client-IP: 203.0.113.10' -H 'X-gender: Female' \
    -H 'X-age: 26-35' -H 'X-income: 60k-100k' -H "X-time: $(date -u '+%F %T')" \
    "$@" "http://$LB:8080/$path"
  cat "$tmp/headers"
  head -c 100 "$tmp/body"
  printf '\n'
  test "$(awk 'NR==1 {print $2}' "$tmp/headers")" = "$expected"
  grep -qi '^X-Server-Zone:' "$tmp/headers"
}
check GET data/0.html 200 Canada
check POST '' 200 Canada -H 'Content-Type: application/json' -d '{"file":"data/0.html"}'
check GET data/missing-hw10.html 404 Canada
for m in PUT DELETE HEAD CONNECT OPTIONS TRACE PATCH; do
  check "$m" data/0.html 501 Canada
done
check GET data/0.html 400 Iran
