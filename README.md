# Lab 6 - Проєктування та розгортання хмарного сервісу з розподіленим зберіганням даних

Python 3 + Flask + waitress, MySQL (RDS), S3, Terraform. Режими Магазину: `MODE=simple` (рівень 1), `MODE=2pc` (рівень 2).

## Розгортання у Learner Lab
1. Оновіть AWS credentials (`~/.aws/credentials`) з вкладки AWS Details.
2. Запуште репозиторій у **публічний** GitHub/GitLab (див. «Публікація на GitHub» нижче).
3. `cd terraform && terraform init`
4. `export TF_VAR_db_password=LabPass12345 TF_VAR_my_ip_cidr=$(curl -s ifconfig.me)/32 TF_VAR_repo_url=https://github.com/<you>/<repo>.git`
5. `terraform apply -auto-approve` (RDS піднімається 5-10 хв; сервіси чекають на неї самі). За замовчуванням Магазин стартує в `MODE=2pc`; для рівня 1 додайте `-var mode=simple` або перемкніть режим, як описано в сценарії 1.2.
6. Токен адміністративних маршрутів і тест рівня 2 (2PC):
```bash
export ADMIN_TOKEN=$(terraform output -raw admin_token)
python3 scripts/loadtest.py $(terraform output -raw shop_url) sale
```

> `user_data` виконується лише при першому запуску інстансів, тому зміни у `terraform/` або в коді сервісів потребують повторного розгортання (`terraform destroy -auto-approve && terraform apply -auto-approve`).

## Безпека та ізоляція доступу
**Адміністративні маршрути.** `POST /admin/reset` і `GET /state` лишаються в API, але вимагають заголовок `X-Admin-Token`. Токен генерує Terraform (`random_password`) і передає Магазину як `ADMIN_TOKEN`; отримати його: `terraform output -raw admin_token`. Якщо `ADMIN_TOKEN` не заданий, ці маршрути вимкнені (HTTP 503), а з хибним токеном повертають 401. `scripts/loadtest.py` бере токен зі змінної середовища `ADMIN_TOKEN`. Публічні маршрути `/orders` не змінилися. Склад і Банк недоступні ззовні (SG приймає лише трафік від SG Магазину).
```bash
curl -H "X-Admin-Token: $ADMIN_TOKEN" $(terraform output -raw shop_url)/state
```

**Користувачі БД.** Кожен сервіс працює під власним користувачем MySQL з правами лише на свою базу:

| Користувач | База | Права |
|---|---|---|
| `shop` | `shop` | SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX |
| `warehouse` | `warehouse` | те саме, лише на `warehouse` |
| `bank` | `bank` | те саме, лише на `bank` |
| `backup` | `shop`, `warehouse`, `bank` | лише читання (SELECT, SHOW VIEW, TRIGGER, LOCK TABLES, EVENT) |

Користувачів створює `scripts/create_db_users.py` один раз із `user_data` Магазину під майстер-користувачем RDS `admin`; Склад і Банк пароля `admin` не отримують і чекають на своїх користувачів (повтор підключення до ~10 хв). Паролі генерує Terraform. Env-файли в `/etc/*.env` мають права 600. Перевірка: `mysql -h <rds> -u warehouse -p -e 'SHOW DATABASES'` бачить лише `warehouse`; `USE bank` дає `Access denied`.

> Примітка: `user_data` Магазину містить пароль `admin` (він же є у Terraform state), тому він доступний з інстансу через metadata. Для навчальної роботи це прийнятно; у production секрети беруть із AWS Secrets Manager.

## Видалення
`terraform destroy -auto-approve` (бакет з `force_destroy`, тож чеки теж видаляються).

## Скрипти та перевірки
- `scripts/loadtest.py URL reset|sale|double|buy u1 u2..|check|state` — навантаження і перевірки розділу 8 (потрібен `ADMIN_TOKEN`). Перед `sale`/`double` друкує `Config: shop MODE=..., warehouse NAIVE=...` і попереджає, якщо конфігурація не відповідає очікуваному сценарію.
- `scripts/backup.sh` — дамп трьох баз у `s3://<bucket>/backups/` (запускати на інстансі Магазину: `sudo bash /opt/app/scripts/backup.sh`).
- `scripts/create_db_users.py` — одноразове створення користувачів MySQL (викликається з `user_data`).

### Сценарій 1.2: наївна та атомарна реалізації
`NAIVE=1` працює лише у шляху `/reserve`, який викликає Магазин у режимі `MODE=simple`. У режимі `2pc` (значення за замовчуванням) Магазин викликає `/tx/.../prepare`, тому наївний алгоритм не використовується і гонки не буде. **Перед тестом рівня 1 переведіть Магазин на `MODE=simple`.**

1. На інстансі **Магазину** перемкніть режим:
```bash
sudo sed -i 's/^MODE=.*/MODE=simple/' /etc/shop.env
sudo systemctl restart shop
```
2. На інстансі **Складу** увімкніть наївний режим (команда замінює рядок, а не дублює його):
```bash
sudo sed -i '/^NAIVE=/d' /etc/warehouse.env
echo 'NAIVE=1' | sudo tee -a /etc/warehouse.env
sudo systemctl restart warehouse
```
3. Запустіть тест (з Магазину або свого комп'ютера, з `ADMIN_TOKEN`). У виводі має бути `Config: shop MODE=simple, warehouse NAIVE=True`; очікується **FAIL** (демонстрація гонки, точна кількість помилок залежить від планування запитів):
```bash
python3 scripts/loadtest.py http://<SHOP_IP>:8080 sale
```
4. Поверніть атомарний UPDATE і повторіть тест, очікується **PASS**:
```bash
sudo sed -i '/^NAIVE=/d' /etc/warehouse.env
sudo systemctl restart warehouse
python3 scripts/loadtest.py http://<SHOP_IP>:8080 sale
```
5. Для рівня 2 поверніть 2PC на Магазині:
```bash
sudo sed -i 's/^MODE=.*/MODE=2pc/' /etc/shop.env
sudo systemctl restart shop
```

## Імітація збоїв 2PC
`/etc/shop.env` містить змінні Магазину. Змініть затримку перед рішенням:
```bash
echo 'DECISION_DELAY=30' | sudo tee -a /etc/shop.env
sudo systemctl restart shop
```
Після завершення демонстрації поверніть `DECISION_DELAY=0` (або видаліть цей рядок) і перезапустіть `shop`.

- Аварійно завершити координатор: `sudo systemctl kill -s SIGKILL shop` (на інстансі Магазину).
- Зупинити Банк: `sudo systemctl stop bank` (на інстансі Банку).
- Запустити Банк: `sudo systemctl start bank` (на інстансі Банку).

### Примітки щодо надійності
- Замовлення та запис `STARTED` для 2PC створюються в одній транзакції БД, тому не залишається `PENDING` без запису в журналі координатора.
- Підтвердження `COMMIT` не залежить від доступності S3. Якщо завантаження чека тимчасово не вдалося, `finisher` повторює його; стан `receipt_written` показує, чи чек записано.

## Резервне копіювання
`sudo bash /opt/app/scripts/backup.sh` на інстансі Магазину. Скрипт читає `/etc/backup.env` (користувач `backup` лише з правами читання), працює з `set -euo pipefail`, тож збій `mysqldump` у конвеєрі з `gzip` зупиняє виконання, а не вантажить пошкоджений архів у S3. Перед завантаженням архів перевіряється (`gzip -t` і маркер `Dump completed`). Тимчасові файли лежать у приватному каталозі `mktemp -d` і видаляються за будь-якого завершення, пароль передається через файл із правами 600, а не аргументом `-p`.

## Публікація на GitHub
У репозиторій не потрапляють (див. `.gitignore`): `.venv/`, `Terraformik/terraform.exe` (~132 МБ, GitHub відхиляє файли понад 100 МБ; встановіть Terraform окремо), `*.zip`, `.terraform/`, `*.tfstate*` (містять паролі), `terraform.tfvars`, `*.env`, `*.pem`. Якщо якийсь із цих файлів уже був доданий до індексу, `.gitignore` не допоможе, треба `git rm -r --cached <шлях>`, а якщо він уже в історії комітів, перестворіть репозиторій (`rm -rf .git && git init`).
