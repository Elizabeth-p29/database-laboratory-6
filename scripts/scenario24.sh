#!/bin/bash

set -e


WAREHOUSE_IP=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=lab6-warehouse" "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text)

BANK_ID=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=lab6-bank" "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].InstanceId" \
    --output text)

BANK_IP=$(aws ec2 describe-instances \
    --instance-ids "$BANK_ID" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text)

BANK_AZ=$(aws ec2 describe-instances \
    --instance-ids "$BANK_ID" \
    --query "Reservations[0].Instances[0].Placement.AvailabilityZone" \
    --output text)


echo "Warehouse IP: $WAREHOUSE_IP"
echo "Bank IP: $BANK_IP"
echo "Bank ID: $BANK_ID"
echo "Bank AZ: $BANK_AZ"

STOP_CHECK=$(aws ec2 stop-instances --instance-ids "$BANK_ID" --dry-run 2>&1 || true)
START_CHECK=$(aws ec2 start-instances --instance-ids "$BANK_ID" --dry-run 2>&1 || true)

echo "AWS permissions: OK"


if sudo grep -q '^DECISION_DELAY=' /etc/shop.env; then
    sudo sed -i 's/^DECISION_DELAY=.*/DECISION_DELAY=30/' /etc/shop.env
else
    echo 'DECISION_DELAY=30' | sudo tee -a /etc/shop.env
fi

sudo systemctl restart shop
sleep 2

echo "SHOP STATUS:"
sudo systemctl is-active shop

OLD_TX=$(sudo journalctl -u shop -n 50 --no-pager -o cat | grep ' STARTED' | tail -1 | grep -oE '[0-9a-f]{8}-[0-9a-f-]{27,}' || true)

rm -f /tmp/scenario24_response.txt /tmp/scenario24_error.txt /tmp/scenario24_http.txt

curl -sS -o /tmp/scenario24_response.txt \
    -w '%{http_code}' \
    -X POST "http://localhost:8080/orders" \
    -H "Content-Type: application/json" \
    -d '{"user":"u3","product":"p1","qty":1}' \
    > /tmp/scenario24_http.txt 2>/tmp/scenario24_error.txt &

CURL_PID=$!

TX=""
W=""
B=""

echo "WAITING FOR PREPARED..."

for i in $(seq 1 180); do
    NEW_TX=$(sudo journalctl -u shop -n 30 --no-pager -o cat | grep ' STARTED' | tail -1 | grep -oE '[0-9a-f]{8}-[0-9a-f-]{27,}' || true)

    if [ -n "$NEW_TX" ] && [ "$NEW_TX" != "$OLD_TX" ]; then
        W=$(curl -sS --max-time 1 "http://$WAREHOUSE_IP:8081/tx/$NEW_TX" 2>/dev/null || true)
        B=$(curl -sS --max-time 1 "http://$BANK_IP:8082/tx/$NEW_TX" 2>/dev/null || true)

        if [[ "$W" == *PREPARED* && "$B" == *PREPARED* ]]; then
            TX="$NEW_TX"
            break
        fi
    fi

    sleep 0.2
done

echo "TX: $TX"

echo
echo "2PC VOTES"

sudo journalctl -u shop --no-pager -o cat \
    | grep "tx $TX votes:" \
    | tail -1

echo
echo "STOPPING BANK..."

aws ec2 stop-instances --instance-ids "$BANK_ID" > /tmp/scenario24_stop.txt

cat /tmp/scenario24_stop.txt

aws ec2 wait instance-stopped --instance-ids "$BANK_ID"

echo "BANK IS STOPPED"

echo
echo "WAITING FOR COORDINATOR COMMIT..."

COMMIT_FOUND=0

for i in $(seq 1 90); do
    TX_STATE=$(sudo env TX_ID="$TX" bash -c '
        set -a
        source /etc/shop.env
        set +a
        MYSQL_PWD="$DB_PASSWORD" mariadb -N -s \
            -h "$DB_HOST" -u "$DB_USER" shop \
            -e "SELECT state FROM tx_log WHERE tx_id = '\''$TX_ID'\'';"
    ' 2>/dev/null || true)

    W=$(curl -sS --max-time 2 "http://$WAREHOUSE_IP:8081/tx/$TX" 2>/dev/null || true)

    if [ "$TX_STATE" = "COMMIT" ] && [[ "$W" == *COMMITTED* ]]; then
        COMMIT_FOUND=1
        break
    fi

    sleep 1
done

if [ "$COMMIT_FOUND" -ne 1 ]; then
    echo "ERROR: COMMIT или подтверждение Warehouse не получены."
    echo "TX_LOG STATE: $TX_STATE"
    echo "WAREHOUSE: $W"
    echo "Bank останется остановленным."
    exit 1
fi

echo
echo "BANK STOPPED"

echo "WAREHOUSE:"
echo "$W"

echo "BANK:"
echo "Bank instance is stopped. Its last state before stopping was:"
echo "$B"

echo
echo "TX_LOG WHILE BANK IS STOPPED:"

sudo env TX_ID="$TX" bash -c '
    set -a
    source /etc/shop.env
    set +a
    MYSQL_PWD="$DB_PASSWORD" mariadb \
        -h "$DB_HOST" -u "$DB_USER" shop \
        -e "SELECT * FROM tx_log WHERE tx_id = '\''$TX_ID'\'';"
'

echo
echo "WAITING 60 SECONDS BEFORE STARTING BANK..."

sleep 60

echo
echo "STARTING BANK..."

aws ec2 start-instances --instance-ids "$BANK_ID"

aws ec2 wait instance-running --instance-ids "$BANK_ID"

echo "BANK INSTANCE IS RUNNING"

BANK_IP=$(aws ec2 describe-instances \
    --instance-ids "$BANK_ID" \
    --query "Reservations[0].Instances[0].PrivateIpAddress" \
    --output text)

echo "Bank IP: $BANK_IP"

echo
echo "WAITING FOR BANK COMMIT..."

BANK_COMMITTED=0

for i in $(seq 1 120); do
    B=$(curl -sS --max-time 2 "http://$BANK_IP:8082/tx/$TX" 2>/dev/null || true)

    if [[ "$B" == *COMMITTED* ]]; then
        BANK_COMMITTED=1
        break
    fi

    sleep 2
done

if [ "$BANK_COMMITTED" -ne 1 ]; then
    echo "ERROR: Bank не подтвердил COMMIT."
    echo "BANK RESPONSE:"
    echo "$B"
    exit 1
fi

W=$(curl -sS --max-time 3 "http://$WAREHOUSE_IP:8081/tx/$TX" 2>/dev/null || true)

echo
echo "FINAL RESULTS"

echo "TRANSACTION ID:"
echo "$TX"

echo
echo "WAREHOUSE AFTER BANK RESTART:"
echo "$W"

echo
echo "BANK AFTER RESTART:"
echo "$B"

echo
echo "TX_LOG AFTER RESTART:"

sudo env TX_ID="$TX" bash -c '
    set -a
    source /etc/shop.env
    set +a
    MYSQL_PWD="$DB_PASSWORD" mariadb \
        -h "$DB_HOST" -u "$DB_USER" shop \
        -e "SELECT * FROM tx_log WHERE tx_id = '\''$TX_ID'\'';"
'

echo
echo "SHOP STATUS:"
sudo systemctl is-active shop

echo
echo "GET /state"

sudo bash -c 'set -a; source /etc/shop.env; set +a; curl -i -sS -H "X-Admin-Token: $ADMIN_TOKEN" http://localhost:8080/state'

echo
echo "BUYER RESPONSE:"

wait "$CURL_PID" || true

echo "HTTP STATUS:"
cat /tmp/scenario24_http.txt 2>/dev/null || echo "000"

echo
echo "RESPONSE BODY:"
cat /tmp/scenario24_response.txt 2>/dev/null || echo "No response received"

echo
echo "CURL ERROR:"
cat /tmp/scenario24_error.txt 2>/dev/null || true
