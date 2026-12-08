#!/bin/bash
set -euo pipefail

source /etc/backup.env
: "${DB_HOST:?DB_HOST is not set}" "${BACKUP_DB_USER:?}" "${BACKUP_DB_PASSWORD:?}" "${S3_BUCKET:?}"

TS=$(date +%Y%m%d-%H%M%S)
TMP=$(mktemp -d)            #приватний каталог (права 700), а не спільний /tmp

cleanup() {
  local rc=$?
  rm -rf "$TMP"             #тимчасові файли видаляються за будь-якого завершення
  if [ "$rc" -ne 0 ]; then
    echo "BACKUP FAILED (exit code $rc)" >&2
  fi
  exit "$rc"
}
trap cleanup EXIT

#Пароль не потрапляє в аргументи командного рядка (видно в ps) - лише у файлі з правами 600
CNF="$TMP/client.cnf"
( umask 077
  cat > "$CNF" <<CNFEOF
[client]
host=$DB_HOST
user=$BACKUP_DB_USER
password=$BACKUP_DB_PASSWORD
CNFEOF
)

for DB in shop warehouse bank; do
  FILE="$TMP/$DB-$TS.sql.gz"
  echo "Dumping $DB ..."
  mysqldump --defaults-extra-file="$CNF" --no-tablespaces --single-transaction "$DB" | gzip > "$FILE"

  #Перевірка архіву: цілісність gzip і маркер успішного завершення дампу в останньому рядку
  gzip -t "$FILE"
  if ! zcat "$FILE" | tail -n 1 | grep -q "Dump completed"; then
    echo "Dump of $DB is incomplete (no 'Dump completed' marker)" >&2
    exit 1
  fi

  aws s3 cp "$FILE" "s3://$S3_BUCKET/backups/$DB-$TS.sql.gz"
  rm -f "$FILE"
done

echo "Backup $TS finished OK"
