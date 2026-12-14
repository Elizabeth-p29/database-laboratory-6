
$ErrorActionPreference = "Stop"

Write-Host "`nСЦЕНАРІЙ 2.1" -ForegroundColor Cyan

# Перевірка необхідних змінних
if (-not $KEY) {
    $KEY = "$HOME\Downloads\labsuser.pem"
}

if (-not $SHOP_IP) {
    throw "SHOP_IP не визначено."
}

if (-not $SHOP) {
    $SHOP = "http://$SHOP_IP`:8080"
}

if (-not $env:ADMIN_TOKEN) {
    throw "ADMIN_TOKEN не визначено. Задайте його перед запуском сценарію."
}

# Отримання IP Warehouse і Bank
$WAREHOUSE_IP = aws ec2 describe-instances `
    --filters "Name=tag:Name,Values=lab6-warehouse" "Name=instance-state-name,Values=running" `
    --query "Reservations[0].Instances[0].PrivateIpAddress" `
    --output text

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося отримати IP-адресу Warehouse."
}

$BANK_IP = aws ec2 describe-instances `
    --filters "Name=tag:Name,Values=lab6-bank" "Name=instance-state-name,Values=running" `
    --query "Reservations[0].Instances[0].PrivateIpAddress" `
    --output text

if ($LASTEXITCODE -ne 0 -or !$WAREHOUSE_IP -or !$BANK_IP) {
    throw "Не вдалося отримати IP-адресу Warehouse або Bank."
}

Write-Host "Warehouse: $WAREHOUSE_IP"
Write-Host "Bank: $BANK_IP"

# Перевірка і встановлення режиму 2PC
Write-Host "`n1. Встановлення режиму 2PC..."

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sudo sed -i 's/^MODE=.*/MODE=2pc/' /etc/shop.env && sudo systemctl restart shop && sudo grep '^MODE=' /etc/shop.env && sudo systemctl is-active shop"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося налаштувати Shop."
}

# Скидання початкового стану
Write-Host "`n2. Скидання початкового стану..."

$reset = ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sudo bash -c 'set -a; source /etc/shop.env; set +a; curl -sS -w ""\nHTTP_STATUS:%{http_code}"" -X POST -H ""X-Admin-Token: `$ADMIN_TOKEN"" http://localhost:8080/admin/reset'"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося виконати команду скидання стану."
}

$reset | Write-Host

if (($reset -join "`n") -notmatch "HTTP_STATUS:200") {
    throw "Не вдалося скинути стан системи. Зупинка сценарію."
}

# Перевірка початкового стану
Write-Host "`n3. Початковий стан системи..."

curl.exe -sS "$SHOP/state" -H "X-Admin-Token: $env:ADMIN_TOKEN"

# Перша покупка
Write-Host "`n4. ПЕРША ПОКУПКА..."

curl.exe -i -X POST "$SHOP/orders" `
    -H "Content-Type: application/json" `
    -d '{"user":"u1","product":"p1","qty":1}'

# Друга покупка
Write-Host "`n5. ДРУГА ПОКУПКА..."

curl.exe -i -X POST "$SHOP/orders" `
    -H "Content-Type: application/json" `
    -d '{"user":"u1","product":"p1","qty":1}'

# Перевірка стану
Write-Host "`n6. ПІДСУМКОВИЙ СТАН SHOP..."

curl.exe -sS "$SHOP/state" -H "X-Admin-Token: $env:ADMIN_TOKEN"

# Отримання ID транзакцій
Write-Host "`n7. ОТРИМАННЯ ID ТРАНЗАКЦІЙ..."

$journal = ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    'sudo journalctl -u shop --since "10 minutes ago" --no-pager -o cat'

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося прочитати журнал Shop."
}

# Беремо UUID тільки з рядків STARTED
$startedLines = @($journal | Where-Object { $_ -match "STARTED" })

$matches = [regex]::Matches(
    ($startedLines -join "`n"),
    '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
)

$TX_IDS = @(
    $matches | ForEach-Object { $_.Value } | Select-Object -Unique | Select-Object -Last 2
)

if ($TX_IDS.Count -ne 2) {
    throw "Очікувалося 2 ID транзакцій, отримано $($TX_IDS.Count). Перевірте журнал Shop."
}

$TX1 = $TX_IDS[0]
$TX2 = $TX_IDS[1]

Write-Host "ПЕРША ТРАНЗАКЦІЯ: $TX1"
Write-Host "ДРУГА ТРАНЗАКЦІЯ: $TX2"

# Вивід журналу
Write-Host "`n8. ЖУРНАЛ SHOP..."

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    'sudo journalctl -u shop --since "10 minutes ago" --no-pager -o short-iso'

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося відобразити журнал Shop."
}

# Перевірка транзакцій з Shop через SSH
Write-Host "`n9. ПЕРЕВІРКА ТРАНЗАКЦІЙ З ПОВТОРНИМИ СПРОБАМИ..."

$remoteChecks = @"
for tx in '$TX1' '$TX2'; do
    for service in warehouse bank; do

        if [ "`$service" = "warehouse" ]; then
            url="http://${WAREHOUSE_IP}:8081/tx/`$tx"
        else
            url="http://${BANK_IP}:8082/tx/`$tx"
        fi

        echo
        echo "`$service`: `$tx"

        attempt=1
        success=0

        while [ `$attempt -le 3 ]; do
            echo "Спроба `$attempt із 3..."

            if curl -fsS --connect-timeout 5 --max-time 10 "`$url"; then
                success=1
                break
            fi

            if [ `$attempt -lt 3 ]; then
                echo "Не вдалося підключитися. Повторна спроба через 2 секунди..."
                sleep 2
            fi

            attempt=`$((attempt + 1))
        done

        if [ "`$success" -ne 1 ]; then
            echo "ПОМИЛКА: не вдалося перевірити транзакцію `$tx у `$service після 3 спроб."
            exit 1
        fi

    done
done

echo
echo "УСІ ПЕРЕВІРКИ ТРАНЗАКЦІЙ ЗАВЕРШЕНО"
"@

$remoteChecks = $remoteChecks -replace "`r`n", "`n"
$remoteChecks = $remoteChecks -replace "`r", "`n"

$remoteChecks | ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "bash -s"

if ($LASTEXITCODE -ne 0) {
    throw "Перевірка транзакцій завершилася помилкою після повторних спроб."
}

Write-Host "`nСЦЕНАРІЙ 2.1 УСПІШНО ЗАВЕРШЕНО!" -ForegroundColor Green
