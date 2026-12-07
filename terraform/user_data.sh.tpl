#!/bin/bash
exec > /var/log/user-data.log 2>&1
dnf install -y python3-pip git mariadb105
git clone ${repo_url} /opt/app
pip3 install -r /opt/app/requirements.txt
cat > /etc/${service}.env <<'ENVEOF'
${env_lines}
ENVEOF
cat > /etc/systemd/system/${service}.service <<'UNITEOF'
[Unit]
Description=${service}
After=network-online.target
[Service]
WorkingDirectory=/opt/app
EnvironmentFile=/etc/${service}.env
Environment=PYTHONUNBUFFERED=1
ExecStart=/usr/bin/python3 /opt/app/${service}/app.py
Restart=always
RestartSec=2
[Install]
WantedBy=multi-user.target
UNITEOF
systemctl daemon-reload
systemctl enable --now ${service}
