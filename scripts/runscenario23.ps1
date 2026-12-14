
$ErrorActionPreference = "Stop"

if (-not $KEY) {
    $KEY = "$HOME\Downloads\labsuser.pem"
}

if (-not $SHOP_IP) {
    throw "SHOP_IP не визначено."
}

$ScriptPath = ".\scripts\scenario23.sh"
$RemotePath = "~/scenario23.sh"

Write-Host "`nСЦЕНАРІЙ 2.3" -ForegroundColor Cyan

Write-Host "`n1. Копіювання сценарію 2.3 на Shop..." -ForegroundColor Cyan

scp -i $KEY $ScriptPath "ec2-user@${SHOP_IP}:$RemotePath"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося скопіювати сценарій."
}

Write-Host "`n2. Підготовка скрипту..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sed -i 's/\r$//' ~/scenario23.sh && chmod +x ~/scenario23.sh && bash -n ~/scenario23.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося підготувати скрипт."
}

Write-Host "`n3. Запуск сценарію 2.3..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "~/scenario23.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Сценарій 2.3 завершився з помилкою. Перевірте вивід вище."
}

Write-Host "`nСЦЕНАРІЙ 2.3 УСПІШНО ЗАВЕРШЕНО!" -ForegroundColor Green
