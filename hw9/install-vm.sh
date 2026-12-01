#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get -o Acquire::Retries=3 update
apt-get -o DPkg::Lock::Timeout=300 install -y python3-venv
install -d /opt/hw9
install -m 644 subscriber.py requirements.txt /opt/hw9/
python3 -m venv /opt/hw9/venv
/opt/hw9/venv/bin/pip install -r /opt/hw9/requirements.txt
cat > /etc/systemd/system/hw9-subscriber.service <<UNIT
[Unit]
Description=HW9 forbidden-country subscriber
After=network-online.target
Wants=network-online.target

[Service]
DynamicUser=yes
ExecStart=/opt/hw9/venv/bin/python /opt/hw9/subscriber.py --project=$1 --bucket=$2 --subscription=$3
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable hw9-subscriber
systemctl restart hw9-subscriber
systemctl is-active hw9-subscriber
