#!/bin/bash

set -e

echo "ПОЧАТОК СЦЕНАРІЮ 2.2"

# Отримуємо ID та Availability Zone Bank
BANK_INFO=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=lab6-bank" \
              "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].[InstanceId,Placement.AvailabilityZone]" \
    --output text)

BANK_ID=$(echo "$BANK_INFO" | awk '{print $1}')
BANK_AZ=$(echo "$BANK_INFO" | awk '{print $2}')

# Отримуємо IP Warehouse
WAREHOUSE_IP=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=lab6-warehouse" \
              "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text)

if [ -z "$BANK_ID" ] || [ "$BANK_ID" = "None" ]; then
    echo "ПОМИЛКА: запущений Bank не знайдено."
    exit 1
fi

if [ -z "$WAREHOUSE_IP" ] || [ "$WAREHOUSE_IP" = "None" ]; then
    echo "ПОМИЛКА: запущений Warehouse не знайдено."
    exit 1
fi

echo "BANK_ID=$BANK_ID"
echo "BANK_AZ=$BANK_AZ"
echo "WAREHOUSE_IP=$WAREHOUSE_IP"

# Перевіряємо режим роботи
MODE=$(sudo bash -c 'set -a; source /etc/shop.env; set +a; echo "$MODE"')

if [ "$MODE" != "2pc" ]; then
    echo "ПОМИЛКА: сценарій потребує MODE=2pc, поточний MODE=$MODE"
    exit 1
fi

# Встановлюємо DECISION_DELAY=0
if sudo grep -q '^DECISION_DELAY=' /etc/shop.env; then
    sudo sed -i 's/^DECISION_DELAY=.*/DECISION_DELAY=0/' /etc/shop.env
else
    echo 'DECISION_DELAY=0' | sudo tee -a /etc/shop.env
fi

sudo systemctl restart shop
sleep 2

# Скидаємо стан системи
echo
echo "СКИДАННЯ СТАНУ"

sudo bash -c '
    set -a
    source /etc/shop.env
    set +a
    curl -sS -X POST http://localhost:8080/admin/reset \
        -H "X-Admin-Token: $ADMIN_TOKEN"
'
echo

# Зупиняємо Bank
echo
echo "ЗУПИНЯЄМО BANK"

aws ec2 stop-instances --instance-ids "$BANK_ID" --output text
aws ec2 wait instance-stopped --instance-ids "$BANK_ID"

echo "Bank зупинено."

# Запам'ятовуємо останню транзакцію
OLD_TX=$(sudo journalctl -u shop -n 50 --no-pager -o cat |
    grep ' STARTED' | tail -1 |
    grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' || true)

# Створюємо замовлення, коли Bank недоступний
echo
echo "СТВОРЮЄМО ЗАМОВЛЕННЯ ПРИ ВИМКНЕНОМУ BANK"

SCENARIO_FAILED=0

HTTP_STATUS=$(curl -sS --max-time 15 -o /tmp/scenario22_response.txt \
    -w '%{http_code}' \
    -X POST http://localhost:8080/orders \
    -H "Content-Type: application/json" \
    -d '{"user":"u1","product":"p1","qty":1}' || true)

echo "HTTP STATUS: $HTTP_STATUS"
echo "RESPONSE:"
cat /tmp/scenario22_response.txt
echo

if [ "$HTTP_STATUS" != "503" ]; then
    echo "ПОМИЛКА: очікувався HTTP 503, отримано $HTTP_STATUS."
    SCENARIO_FAILED=1
fi

# Знаходимо ID нової транзакції
TX=$(sudo journalctl -u shop --since "5 minutes ago" --no-pager -o cat |
    grep ' STARTED' | tail -1 |
    grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' || true)

echo "TX_ID=$TX"

if [ -z "$TX" ]; then
    echo "ПОМИЛКА: транзакцію не знайдено."
    SCENARIO_FAILED=1
else
    echo
    echo "СТАН ТРАНЗАКЦІЇ У WAREHOUSE:"
    curl -sS --max-time 5 "http://$WAREHOUSE_IP:8081/tx/$TX" || true
    echo
fi

# ОБОВ'ЯЗКОВО запускаємо Bank назад
echo
echo "ЗАПУСКАЄМО BANK"

aws ec2 start-instances --instance-ids "$BANK_ID" --output text
aws ec2 wait instance-running --instance-ids "$BANK_ID"

echo "Bank знову запущено."

echo
echo "ПОТОЧНИЙ СТАН SHOP:"
sudo bash -c '
    set -a
    source /etc/shop.env
    set +a
    curl -sS http://localhost:8080/state \
        -H "X-Admin-Token: $ADMIN_TOKEN"
'
echo

if [ "$SCENARIO_FAILED" -ne 0 ]; then
    echo "СЦЕНАРІЙ 2.2 ЗАВЕРШИВСЯ З ПОМИЛКАМИ."
    exit 1
fi

echo "СЦЕНАРІЙ 2.2 УСПІШНО ЗАВЕРШЕНО"
