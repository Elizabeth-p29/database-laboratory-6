#!/bin/bash

set -e

echo "ПОЧАТОК СЦЕНАРІЮ 2.6"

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

echo
echo "ПЕРЕВІРКА SHOP"

sudo systemctl is-active shop

sudo bash -c '
    set -a
    source /etc/shop.env
    set +a
    curl -sS http://localhost:8080/state \
        -H "X-Admin-Token: $ADMIN_TOKEN"
'
echo

# Запускаємо навантажувальний тест
echo
echo "ЗАПУСК НАВАНТАЖУВАЛЬНОГО ТЕСТУ"
echo "20 одночасних покупців, товар p1"

if [ ! -f /opt/app/scripts/loadtest.py ]; then
    echo "ПОМИЛКА: файл /opt/app/scripts/loadtest.py не знайдено."
    exit 1
fi

sudo bash -c '
    set -a
    source /etc/shop.env
    set +a
    python3 /opt/app/scripts/loadtest.py http://localhost:8080 sale
'

echo
echo "ФІНАЛЬНИЙ СТАН SHOP"

sudo bash -c '
    set -a
    source /etc/shop.env
    set +a
    curl -sS http://localhost:8080/state \
        -H "X-Admin-Token: $ADMIN_TOKEN"
'
echo

echo "СЦЕНАРІЙ 2.6 ЗАВЕРШЕНО"
