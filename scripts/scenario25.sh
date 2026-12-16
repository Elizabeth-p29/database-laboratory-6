
#!/bin/bash

set -e

echo "START SCENARIO 2.5"

# Отримуємо IP-адреси учасників
WAREHOUSE_IP=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=lab6-warehouse" "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text)

BANK_IP=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=lab6-bank" "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text)

echo "Warehouse IP: $WAREHOUSE_IP"
echo "Bank IP: $BANK_IP"

# DECISION_DELAY=0 для перших дев'яти покупок
if sudo grep -q '^DECISION_DELAY=' /etc/shop.env; then
    sudo sed -i 's/^DECISION_DELAY=.*/DECISION_DELAY=0/' /etc/shop.env
else
    echo 'DECISION_DELAY=0' | sudo tee -a /etc/shop.env
fi

sudo systemctl restart shop
sleep 2

# 1. СКИДАННЯ СТАНУ
echo
echo "RESET"
sudo bash -c '
    set -a
    source /etc/shop.env
    set +a
    curl -sS -X POST http://localhost:8080/admin/reset \
        -H "X-Admin-Token: $ADMIN_TOKEN"
'
echo

# 2. Виконуємо покупки для користувачів u1-u9
echo
echo "BUYING 9 STATIONS"

for i in $(seq 1 9); do
    echo
    echo "USER u$i"

    curl -sS -w "\nHTTP: %{http_code}\n" \
        -X POST http://localhost:8080/orders \
        -H "Content-Type: application/json" \
        -d "{\"user\":\"u$i\",\"product\":\"p1\",\"qty\":1}"
done

# 3. Встановлюємо DECISION_DELAY=60
echo
echo "SETTING DECISION_DELAY=60"

sudo sed -i 's/^DECISION_DELAY=.*/DECISION_DELAY=60/' /etc/shop.env
sudo systemctl restart shop
sleep 2

sudo grep '^DECISION_DELAY=' /etc/shop.env
sudo systemctl is-active shop

# Запам'ятовуємо останню транзакцію
OLD_TX=$(sudo journalctl -u shop -n 50 --no-pager -o cat |
    grep ' STARTED' | tail -1 |
    grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' || true)

# 4. Запускаємо покупку u10 у фоновому режимі
echo
echo "STARTING ORDER u10"

rm -f /tmp/scenario25_u10_response.txt /tmp/scenario25_u10_http.txt

curl -sS -o /tmp/scenario25_u10_response.txt \
    -w '%{http_code}' \
    -X POST http://localhost:8080/orders \
    -H "Content-Type: application/json" \
    -d '{"user":"u10","product":"p1","qty":1}' \
    > /tmp/scenario25_u10_http.txt &

CURL_PID=$!

# 5. Очікуємо стан PREPARED
TX=""

echo
echo "WAITING FOR PREPARED..."

for i in $(seq 1 150); do
    NEW_TX=$(sudo journalctl -u shop -n 30 --no-pager -o cat |
        grep ' STARTED' | tail -1 |
        grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' || true)

    if [ -n "$NEW_TX" ] && [ "$NEW_TX" != "$OLD_TX" ]; then
        W=$(curl -sS --max-time 2 "http://$WAREHOUSE_IP:8081/tx/$NEW_TX" 2>/dev/null || true)
        B=$(curl -sS --max-time 2 "http://$BANK_IP:8082/tx/$NEW_TX" 2>/dev/null || true)

        if [[ "$W" == *PREPARED* && "$B" == *PREPARED* ]]; then
            TX="$NEW_TX"
            break
        fi
    fi

    sleep 0.2
done

echo
echo "TRANSACTION ID: $TX"
echo "WAREHOUSE DURING DELAY: $W"
echo "BANK DURING DELAY: $B"

if [ -z "$TX" ]; then
    echo "ERROR: PREPARED не отримано."
    wait "$CURL_PID" || true
    exit 1
fi

# 6. Поки u10 очікує рішення, запускаємо покупку u11
echo
echo "STARTING ORDER u11 WHILE u10 IS PREPARED"

rm -f /tmp/scenario25_u11_response.txt /tmp/scenario25_u11_http.txt

curl -sS -o /tmp/scenario25_u11_response.txt \
    -w '%{http_code}' \
    -X POST http://localhost:8080/orders \
    -H "Content-Type: application/json" \
    -d '{"user":"u11","product":"p1","qty":1}' \
    > /tmp/scenario25_u11_http.txt &

CURL2_PID=$!

echo "u11 request started."

# 7. Очікуємо завершення обох запитів
echo
echo "WAITING FOR u10 AND u11..."

wait "$CURL_PID" || true
wait "$CURL2_PID" || true

echo
echo "u10 HTTP STATUS:"
cat /tmp/scenario25_u10_http.txt

echo
echo "u10 RESPONSE:"
cat /tmp/scenario25_u10_response.txt

echo
echo "u11 HTTP STATUS:"
cat /tmp/scenario25_u11_http.txt

echo
echo "u11 RESPONSE:"
cat /tmp/scenario25_u11_response.txt

# 8. Перевіряємо фінальні стани транзакції u10
echo
echo "FINAL WAREHOUSE STATE:"
curl -sS "http://$WAREHOUSE_IP:8081/tx/$TX"

echo
echo "FINAL BANK STATE:"
curl -sS "http://$BANK_IP:8082/tx/$TX"

echo
echo "GET /state"

sudo bash -c 'set -a; source /etc/shop.env; set +a; curl -i -sS -H "X-Admin-Token: $ADMIN_TOKEN" http://localhost:8080/state'

echo
echo "SHOP STATUS:"
sudo systemctl is-active shop

echo
echo "TX_ID=$TX"
