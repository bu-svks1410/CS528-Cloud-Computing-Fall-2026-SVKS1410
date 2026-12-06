set -euo pipefail
cd /opt/hw10
source config
export DEBIAN_FRONTEND=noninteractive
apt-get -o Acquire::Retries=5 update
apt-get -o DPkg::Lock::Timeout=300 -o Acquire::Retries=5 install -y python3-venv curl ca-certificates
token=$(curl -fsS --retry 5 -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token | python3 -c 'import sys,json; print(json.load(sys.stdin)["access_token"])')
for f in $FILES; do
  curl -fsS --retry 8 --retry-all-errors -H "Authorization: Bearer $token" "https://storage.googleapis.com/$CODE/$REV/$f" -o "$f"
done
unset token
python3 -m venv env
env/bin/pip install --retries 5 -r requirements.txt
id hw10 >/dev/null 2>&1 || useradd --system --create-home hw10
if [[ $ROLE == listener ]]; then
  echo '1c4f429609445da8d31270c36f23732b2c81b449639b2efefb7a777f1213bcc6  http-client' | sha256sum -c -
  chmod 755 http-client
  command="/opt/hw10/env/bin/python -u subscriber.py --project $PROJECT_ID --bucket $LOGS --subscription $SUB"
else
  curl -fsSL --retry 5 https://storage.googleapis.com/cloud-sql-connectors/cloud-sql-proxy/v2.18.2/cloud-sql-proxy.linux.amd64 -o proxy
  echo '07d61ae3876cf51377317d87996927a97beee5d1210fd33ef6dbcd6a2d8b1185  proxy' | sha256sum -c -
  chmod 755 proxy
  cat >>config <<'DB'
PGHOST=127.0.0.1
PGPORT=5432
PGUSER=hw10
PGDATABASE=hw10
DB
  cat >/etc/systemd/system/hw10-proxy.service <<UNIT
[Unit]
After=network-online.target
StartLimitIntervalSec=0
[Service]
User=hw10
ExecStart=/opt/hw10/proxy --address 127.0.0.1 --port 5432 $SQL
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable hw10-proxy
  systemctl restart hw10-proxy
  command="/opt/hw10/env/bin/python -u main.py"
fi
cat >/etc/systemd/system/hw10.service <<UNIT
[Unit]
Wants=network-online.target
After=network-online.target hw10-proxy.service
StartLimitIntervalSec=0
[Service]
User=hw10
WorkingDirectory=/opt/hw10
EnvironmentFile=/opt/hw10/config
ExecStart=$command
Restart=always
RestartSec=8
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable hw10
systemctl restart hw10
