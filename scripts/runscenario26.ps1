
$ErrorActionPreference = "Stop"

$ScriptPath = ".\scripts\scenario26.sh"
$RemotePath = "~/scenario26.sh"

Write-Host "`nСЦЕНАРІЙ 2.6" -ForegroundColor Cyan

Write-Host "`n1. Копіювання сценарію 2.6 на Shop..." -ForegroundColor Cyan

scp -i $KEY $ScriptPath "ec2-user@${SHOP_IP}:$RemotePath"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося скопіювати сценарій."
}

Write-Host "`n2. Підготовка скрипту..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sed -i 's/\r$//' ~/scenario26.sh && chmod +x ~/scenario26.sh && bash -n ~/scenario26.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося підготувати скрипт."
}

Write-Host "`n3. Запуск сценарію 2.6..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "~/scenario26.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Сценарій 2.6 завершився з помилкою. Перевірте вивід вище."
}

Write-Host "`nСЦЕНАРІЙ 2.6 УСПІШНО ЗАВЕРШЕНО!" -ForegroundColor Green
