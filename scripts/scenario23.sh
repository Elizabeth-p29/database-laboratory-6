#!/bin/bash

set -e

WAREHOUSE_IP=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=lab6-warehouse" "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text)

BANK_IP=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=lab6-bank" "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text)

if [ "$WAREHOUSE_IP" = "None" ] || [ "$BANK_IP" = "None" ]; then
    echo "ERROR: Warehouse або Bank не знайдені."
    exit 1
fi

echo "Warehouse IP: $WAREHOUSE_IP"
echo "Bank IP: $BANK_IP"

# Затримка 30 секунд
if sudo grep -q '^DECISION_DELAY=' /etc/shop.env; then
    sudo sed -i 's/^DECISION_DELAY=.*/DECISION_DELAY=30/' /etc/shop.env
else
    echo 'DECISION_DELAY=30' | sudo tee -a /etc/shop.env
fi

sudo systemctl restart shop
sleep 2

echo "SHOP STATUS"
sudo systemctl is-active shop

OLD_TX=$(sudo journalctl -u shop -n 50 --no-pager -o cat | grep ' STARTED' | tail -1 | grep -oE '[0-9a-f]{8}-[0-9a-f-]{27,}' || true)

rm -f /tmp/scenario23_response.txt /tmp/scenario23_error.txt /tmp/scenario23_http.txt

curl -sS -o /tmp/scenario23_response.txt \
    -w '%{http_code}' \
    -X POST "http://localhost:8080/orders" \
    -H "Content-Type: application/json" \
    -d '{"user":"u3","product":"p1","qty":1}' \
    > /tmp/scenario23_http.txt 2>/tmp/scenario23_error.txt &

CURL_PID=$!

TX=""
W=""
B=""

for i in $(seq 1 180); do
    NEW_TX=$(sudo journalctl -u shop -n 30 --no-pager -o cat | grep ' STARTED' | tail -1 | grep -oE '[0-9a-f]{8}-[0-9a-f-]{27,}' || true)

    if [ -n "$NEW_TX" ] && [ "$NEW_TX" != "$OLD_TX" ]; then
        W=$(curl -sS --max-time 1 "http://$WAREHOUSE_IP:8081/tx/$NEW_TX" 2>/dev/null || true)
        B=$(curl -sS --max-time 1 "http://$BANK_IP:8082/tx/$NEW_TX" 2>/dev/null || true)

        if [[ "$W" == *PREPARED* && "$B" == *PREPARED* ]]; then
            TX="$NEW_TX"

            echo "TX: $TX"
            echo "WAREHOUSE BEFORE CRASH: $W"
            echo "BANK BEFORE CRASH: $B"

            echo "TX_LOG BEFORE CRASH"

            sudo env TX_ID="$TX" bash -c '
                set -a
                source /etc/shop.env
                set +a
                MYSQL_PWD="$DB_PASSWORD" mariadb \
                    -h "$DB_HOST" -u "$DB_USER" shop \
                    -e "SELECT * FROM tx_log WHERE tx_id = '\''$TX_ID'\'';"
            '

            echo "KILL SHOP COORDINATOR"
            sudo systemctl kill -s SIGKILL shop

            break
        fi
    fi

    sleep 0.2
done

if [ -z "$TX" ]; then
    echo "ERROR: PREPARED не вдалося піймати. Shop не завершився."
    exit 1
fi

sleep 5

echo "SHOP STATUS AFTER RESTART"
sudo systemctl is-active shop

echo "SHOP LOG"
sudo journalctl -u shop -n 25 --no-pager -o short-iso

echo "WAITING FOR ABORT"

for i in $(seq 1 30); do
    W=$(curl -sS --max-time 2 "http://$WAREHOUSE_IP:8081/tx/$TX" 2>/dev/null || true)
    B=$(curl -sS --max-time 2 "http://$BANK_IP:8082/tx/$TX" 2>/dev/null || true)

    if [[ "$W" == *ABORTED* && "$B" == *ABORTED* ]]; then
        break
    fi

    sleep 1
done

echo "WAREHOUSE AFTER RESTART"
echo "$W"

echo "BANK AFTER RESTART"
echo "$B"

echo
echo "TX_LOG AFTER RESTART"

sudo env TX_ID="$TX" bash -c '
    set -a
    source /etc/shop.env
    set +a
    MYSQL_PWD="$DB_PASSWORD" mariadb \
        -h "$DB_HOST" -u "$DB_USER" shop \
        -e "SELECT * FROM tx_log WHERE tx_id = '\''$TX_ID'\'';"
'


echo
echo "GET /state"

sudo bash -c 'set -a; source /etc/shop.env; set +a; curl -i -sS -H "X-Admin-Token: $ADMIN_TOKEN" http://localhost:8080/state'

echo
echo "BUYER RESPONSE"

wait "$CURL_PID" || true

echo "HTTP STATUS:"
cat /tmp/scenario23_http.txt 2>/dev/null || echo "000"

echo
echo "RESPONSE BODY:"
cat /tmp/scenario23_response.txt 2>/dev/null || echo "No response received"

echo
echo "CURL ERROR:"
cat /tmp/scenario23_error.txt 2>/dev/null || true