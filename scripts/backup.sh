#!/bin/bash
#резервна копія трьох баз у S3 (запускаємо на інстансі Магазину: sudo bash backup.sh)
set -e
source /etc/shop.env
TS=$(date +%Y%m%d-%H%M%S)
for DB in shop warehouse bank; do
  mysqldump -h "$DB_HOST" -u "$DB_USER" -p"$DB_PASSWORD" --no-tablespaces "$DB" | gzip > /tmp/$DB-$TS.sql.gz
  aws s3 cp /tmp/$DB-$TS.sql.gz "s3://$S3_BUCKET/backups/$DB-$TS.sql.gz"
done
