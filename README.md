# Lab 6 - Проєктування та розгортання хмарного сервісу з розподіленим зберіганням даних

Python 3 + Flask + waitress, MySQL (RDS), S3, Terraform. Режими Магазину: `MODE=simple` (рівень 1), `MODE=2pc` (рівень 2).

## Розгортання у Learner Lab
1. Оновіть AWS credentials (`~/.aws/credentials`) з вкладки AWS Details.
2. Запуште репозиторій у **публічний** GitHub/GitLab.
3. `cd terraform && terraform init`
4. `export TF_VAR_db_password=LabPass12345 TF_VAR_my_ip_cidr=$(curl -s ifconfig.me)/32 TF_VAR_repo_url=https://github.com/<you>/<repo>.git`
5. `terraform apply -auto-approve` (RDS піднімається 5-10 хв; сервіси чекають на неї самі).
6. `python3 scripts/loadtest.py $(terraform output -raw shop_url) sale`

## Видалення
`terraform destroy -auto-approve` (бакет з `force_destroy`, тож чеки теж видаляються).

## Скрипти та перевірки
- `scripts/loadtest.py URL reset|sale|double|buy u1 u2..|check|state` — навантаження і перевірки розділу 8.
- `scripts/backup.sh` — дамп трьох баз у `s3://<bucket>/backups/` (запускати на інстансі Магазину).

### Сценарій 1.2: наївна та атомарна реалізації
На інстансі Складу перемикайте режим у `/etc/warehouse.env`:
```bash
# Наївний SELECT → пауза 0,2 с → UPDATE
echo 'NAIVE=1' | sudo tee -a /etc/warehouse.env
sudo systemctl restart warehouse

# З інстансу Магазину або свого комп'ютера
python3 scripts/loadtest.py http://<SHOP_IP>:8080 sale

# Повернути атомарний UPDATE
sudo sed -i '/^NAIVE=/d' /etc/warehouse.env
sudo systemctl restart warehouse
python3 scripts/loadtest.py http://<SHOP_IP>:8080 sale
```
Якщо `NAIVE` уже є у файлі, змініть його значення замість додавання другого рядка. Для наївного режиму очікується демонстрація гонки; точна кількість помилкових результатів залежить від планування паралельних запитів.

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
