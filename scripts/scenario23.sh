#!/bin/bash

# 1. Встановлюємо затримку 30 секунд
if sudo grep -q '^DECISION_DELAY=' /etc/shop.env; then
    sudo sed -i 's/^DECISION_DELAY=.*/DECISION_DELAY=30/' /etc/shop.env
else
    echo 'DECISION_DELAY=30' | sudo tee -a /etc/shop.env
fi

echo "DECISION_DELAY=30"

# Перезапускаємо Shop із новою конфігурацією
sudo systemctl restart shop
sleep 2

echo "SHOP STATUS"
sudo systemctl is-active shop

# 2. Запам'ятовуємо останню транзакцію
OLD_TX=$(sudo journalctl -u shop -n 50 --no-pager -o cat | grep ' STARTED' | tail -1 | grep -oE '[0-9a-f]{8}-[0-9a-f-]{27,}')

# Очищаємо попередні результати
rm -f /tmp/scenario23_response.txt /tmp/scenario23_error.txt /tmp/scenario23_http.txt

# 3. Запускаємо покупку у фоновому режимі
curl -sS -o /tmp/scenario23_response.txt \
  -w '%{http_code}' \
  -X POST "http://localhost:8080/orders" \
  -H "Content-Type: application/json" \
  -d '{"user":"u3","product":"p1","qty":1}' \
  > /tmp/scenario23_http.txt 2>/tmp/scenario23_error.txt &

CURL_PID=$!

# 4. Очікуємо PREPARED на обох учасниках
TX=""
W=""
B=""

for i in $(seq 1 180); do
    NEW_TX=$(sudo journalctl -u shop -n 30 --no-pager -o cat | grep ' STARTED' | tail -1 | grep -oE '[0-9a-f]{8}-[0-9a-f-]{27,}')

    if [ -n "$NEW_TX" ] && [ "$NEW_TX" != "$OLD_TX" ]; then
        W=$(curl -sS --max-time 1 "http://172.31.7.106:8081/tx/$NEW_TX" 2>/dev/null)
        B=$(curl -sS --max-time 1 "http://172.31.6.90:8082/tx/$NEW_TX" 2>/dev/null)

        if [[ "$W" == *PREPARED* && "$B" == *PREPARED* ]]; then
            TX="$NEW_TX"

            echo "TX: $TX"
            echo "WAREHOUSE BEFORE CRASH: $W"
            echo "BANK BEFORE CRASH: $B"

            # 5. Зберігаємо tx_log ДО аварії
            echo "TX_LOG BEFORE CRASH"

            sudo env TX_ID="$TX" bash -c '
                set -a
                source /etc/shop.env
                set +a
                MYSQL_PWD="$DB_PASSWORD" mariadb \
                  -h "$DB_HOST" -u "$DB_USER" shop \
                  -e "SELECT * FROM tx_log WHERE tx_id = '\''$TX_ID'\'';"
            '

            # 6. Аварійно завершуємо координатор
            echo "KILL SHOP COORDINATOR"
            sudo systemctl kill -s SIGKILL shop

            break
        fi
    fi

    sleep 0.2
done

# 7. Перевіряємо, чи вдалося зловити PREPARED
if [ -z "$TX" ]; then
    echo "ERROR: PREPARED не вдалося зловити. Shop не завершували."
else
    sleep 5

    echo "SHOP STATUS AFTER RESTART"
    sudo systemctl is-active shop

    echo "SHOP LOG"
    sudo journalctl -u shop -n 25 --no-pager -o short-iso

    # 8. Стан учасників після перезапуску
    echo "WAREHOUSE AFTER RESTART"
    curl -sS "http://172.31.7.106:8081/tx/$TX"

    echo
    echo "BANK AFTER RESTART"
    curl -sS "http://172.31.6.90:8082/tx/$TX"

    # 9. tx_log після відновлення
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

    # 10. GET /state
    echo
    echo "GET /state"

    sudo bash -c 'set -a; source /etc/shop.env; set +a; curl -i -sS -H "X-Admin-Token: $ADMIN_TOKEN" http://localhost:8080/state'

    # 11. Відповідь покупця
    echo
    echo "BUYER RESPONSE"

    wait "$CURL_PID"
    cat /tmp/scenario23_http.txt
    cat /tmp/scenario23_response.txt
    cat /tmp/scenario23_error.txt
fi