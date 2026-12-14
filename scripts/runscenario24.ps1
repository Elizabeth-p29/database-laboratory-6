
$ErrorActionPreference = "Stop"

$ScriptPath = ".\scripts\scenario24.sh"
$RemotePath = "~/scenario24.sh"

Write-Host "`nСЦЕНАРІЙ 2.4" -ForegroundColor Cyan

Write-Host "`n1. Копіювання сценарію 2.4 на Shop..." -ForegroundColor Cyan

scp -i $KEY $ScriptPath "ec2-user@${SHOP_IP}:$RemotePath"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося скопіювати сценарій."
}

Write-Host "`n2. Підготовка скрипту..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sed -i 's/\r$//' ~/scenario24.sh && chmod +x ~/scenario24.sh && bash -n ~/scenario24.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося підготувати скрипт."
}

Write-Host "`n3. Запуск сценарію 2.4..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "~/scenario24.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Сценарій 2.4 завершився з помилкою. Перевірте вивід вище."
}

Write-Host "`nСЦЕНАРІЙ 2.4 УСПІШНО ЗАВЕРШЕНО!" -ForegroundColor Green
