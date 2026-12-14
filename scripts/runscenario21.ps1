
$ErrorActionPreference = "Stop"

Write-Host "`nSCENARIO 2.1" -ForegroundColor Cyan

# Check required variables
if (-not $KEY) {
    $KEY = "$HOME\Downloads\labsuser.pem"
}

if (-not $SHOP_IP) {
    throw "SHOP_IP is not defined."
}

# Always build SHOP URL from the current IP
$SHOP = "http://${SHOP_IP}:8080"

if (-not $env:ADMIN_TOKEN) {
    throw "ADMIN_TOKEN is not defined."
}

# Get Warehouse and Bank private IP addresses
$WAREHOUSE_IP = aws ec2 describe-instances `
    --filters "Name=tag:Name,Values=lab6-warehouse" "Name=instance-state-name,Values=running" `
    --query "Reservations[0].Instances[0].PrivateIpAddress" `
    --output text

if ($LASTEXITCODE -ne 0 -or !$WAREHOUSE_IP -or $WAREHOUSE_IP -eq "None") {
    throw "Could not get Warehouse IP."
}

$BANK_IP = aws ec2 describe-instances `
    --filters "Name=tag:Name,Values=lab6-bank" "Name=instance-state-name,Values=running" `
    --query "Reservations[0].Instances[0].PrivateIpAddress" `
    --output text

if ($LASTEXITCODE -ne 0 -or !$BANK_IP -or $BANK_IP -eq "None") {
    throw "Could not get Bank IP."
}

Write-Host "Warehouse: $WAREHOUSE_IP"
Write-Host "Bank: $BANK_IP"

# Set 2PC mode
Write-Host "`n1. SETTING 2PC MODE..."

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sudo sed -i 's/^MODE=.*/MODE=2pc/' /etc/shop.env && sudo systemctl restart shop && sudo grep '^MODE=' /etc/shop.env && sudo systemctl is-active shop"

if ($LASTEXITCODE -ne 0) {
    throw "Could not configure Shop."
}

# Reset initial state using Base64
Write-Host "`n2. RESETTING INITIAL STATE..."

$resetScript = @'
set -a
source /etc/shop.env
set +a

curl -sS -w '\nHTTP_STATUS:%{http_code}\n' \
-X POST \
-H "X-Admin-Token: ${ADMIN_TOKEN}" \
http://127.0.0.1:8080/admin/reset
'@

$resetScript = $resetScript -replace "`r`n", "`n"
$bytes = [System.Text.Encoding]::UTF8.GetBytes($resetScript)
$encoded = [Convert]::ToBase64String($bytes)

$reset = ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "printf '%s' '$encoded' | base64 -d | sudo bash"

if ($LASTEXITCODE -ne 0) {
    throw "Could not reset initial state."
}

$reset | Write-Host

if (($reset -join "`n") -notmatch "HTTP_STATUS:200") {
    throw "Initial state reset failed."
}

# Check initial state
Write-Host "`n3. INITIAL SYSTEM STATE..."

curl.exe -sS "$SHOP/state" -H "X-Admin-Token: $env:ADMIN_TOKEN"

if ($LASTEXITCODE -ne 0) {
    throw "Could not read initial Shop state."
}

# Prepare JSON body once
$orderBody = '{"user":"u1","product":"p1","qty":1}'

# First purchase
Write-Host "`n4. FIRST PURCHASE..."

$order1 = $orderBody | curl.exe -sS -i -X POST "$SHOP/orders" `
    -H "Content-Type: application/json" `
    --data-binary "@-"

if ($LASTEXITCODE -ne 0) {
    throw "First purchase request failed."
}

$order1Text = $order1 -join "`n"
$order1Text | Write-Host

if ($order1Text -notmatch '(?m)^HTTP/\d(?:\.\d)? 201\b') {
    throw "First purchase did not return HTTP 201."
}

# Second purchase
Write-Host "`n5. SECOND PURCHASE..."

$order2 = $orderBody | curl.exe -sS -i -X POST "$SHOP/orders" `
    -H "Content-Type: application/json" `
    --data-binary "@-"

if ($LASTEXITCODE -ne 0) {
    throw "Second purchase request failed."
}

$order2Text = $order2 -join "`n"
$order2Text | Write-Host

if ($order2Text -notmatch '(?m)^HTTP/\d(?:\.\d)? 402\b') {
    throw "Second purchase did not return the expected HTTP 402."
}

# Check final state
Write-Host "`n6. FINAL SHOP STATE..."

curl.exe -sS "$SHOP/state" -H "X-Admin-Token: $env:ADMIN_TOKEN"

if ($LASTEXITCODE -ne 0) {
    throw "Could not read final Shop state."
}

# Get transaction IDs from Shop journal
Write-Host "`n7. GETTING TRANSACTION IDS..."

$journal = ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sudo journalctl -u shop --since=-10min --no-pager -o cat"

if ($LASTEXITCODE -ne 0) {
    throw "Could not read Shop journal."
}

# Extract UUIDs only from STARTED lines
$startedLines = @($journal | Where-Object { $_ -match "STARTED" })

$uuidMatches = [regex]::Matches(
    ($startedLines -join "`n"),
    '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
)

$TX_IDS = @(
    $uuidMatches |
    ForEach-Object { $_.Value } |
    Select-Object -Unique |
    Select-Object -Last 2
)

if ($TX_IDS.Count -ne 2) {
    throw "Expected 2 transaction IDs, got $($TX_IDS.Count). Check Shop journal."
}

$TX1 = $TX_IDS[0]
$TX2 = $TX_IDS[1]

Write-Host "FIRST TRANSACTION: $TX1"
Write-Host "SECOND TRANSACTION: $TX2"

# Display Shop journal
Write-Host "`n8. SHOP JOURNAL..."

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sudo journalctl -u shop --since=-10min --no-pager -o short-iso"

if ($LASTEXITCODE -ne 0) {
    throw "Could not display Shop journal."
}

# Check transactions on Warehouse and Bank
Write-Host "`n9. CHECKING TRANSACTIONS WITH RETRIES..."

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
            echo "Attempt `$attempt of 3..."

            if curl -fsS --connect-timeout 5 --max-time 10 "`$url"; then
                success=1
                break
            fi

            if [ `$attempt -lt 3 ]; then
                echo "Connection failed. Retrying in 2 seconds..."
                sleep 2
            fi

            attempt=`$((attempt + 1))
        done

        if [ "`$success" -ne 1 ]; then
            echo "ERROR: Could not check transaction `$tx on `$service after 3 attempts."
            exit 1
        fi

    done
done

echo
echo "ALL TRANSACTION CHECKS COMPLETED"
"@

$remoteChecks = $remoteChecks -replace "`r`n", "`n"
$remoteChecks = $remoteChecks -replace "`r", "`n"
$remoteChecks = $remoteChecks.TrimStart([char]0xFEFF)

$bytes = [System.Text.Encoding]::UTF8.GetBytes($remoteChecks)
$encodedChecks = [Convert]::ToBase64String($bytes)

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "set -o pipefail; printf '%s' '$encodedChecks' | base64 -d | bash"

if ($LASTEXITCODE -ne 0) {
    throw "Transaction verification failed."
}

Write-Host "`nSCENARIO 2.1 COMPLETED SUCCESSFULLY!" -ForegroundColor Green
