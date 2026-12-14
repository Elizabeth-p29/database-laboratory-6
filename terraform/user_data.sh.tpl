#!/bin/bash
exec > /var/log/user-data.log 2>&1
set -euo pipefail
#встановлює Python pip, Git та клієнт MariaDB
dnf install -y python3-pip git mariadb105
git clone ${repo_url} /opt/app
pip3 install -r /opt/app/requirements.txt
%{ if db_bootstrap_env != "" ~}

#одноразово (лише на Магазині): окремі користувачі MySQL для shop/warehouse/bank/backup;
#склад і банк ретраять підключення, поки ці користувачі не з'являться
( umask 077
  cat > /root/db-bootstrap.env <<'BOOTEOF'
${db_bootstrap_env}
BOOTEOF
  set -a; . /root/db-bootstrap.env; set +a
  python3 /opt/app/scripts/create_db_users.py
  rm -f /root/db-bootstrap.env )
%{ endif ~}
%{ if backup_env != "" ~}

install -m 600 /dev/null /etc/backup.env
cat > /etc/backup.env <<'BKEOF'
${backup_env}
BKEOF
%{ endif ~}

install -m 600 /dev/null /etc/${service}.env
cat > /etc/${service}.env <<'ENVEOF'
${env_lines}
ENVEOF

#запуск Python-сервісу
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

#перечитує конфігурації systemd
systemctl daemon-reload
systemctl enable --now ${service}
