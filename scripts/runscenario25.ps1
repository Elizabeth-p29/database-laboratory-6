$ErrorActionPreference = "Stop"

$ScriptPath = ".\scripts\scenario25.sh"
$RemotePath = "~/scenario25.sh"

Write-Host "`nСЦЕНАРІЙ 2.5" -ForegroundColor Cyan

Write-Host "`n1. Копіювання сценарію 2.5 на Shop..." -ForegroundColor Cyan

scp -i $KEY $ScriptPath "ec2-user@${SHOP_IP}:$RemotePath"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося скопіювати сценарій."
}

Write-Host "`n2. Підготовка скрипту..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sed -i 's/\r$//' ~/scenario25.sh && chmod +x ~/scenario25.sh && bash -n ~/scenario25.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Не вдалося підготувати скрипт."
}

Write-Host "`n3. Запуск сценарію 2.5..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "~/scenario25.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Сценарій 2.5 завершився з помилкою. Перевірте вивід вище."
}

Write-Host "`nСЦЕНАРІЙ 2.5 УСПІШНО ЗАВЕРШЕНО!" -ForegroundColor Green
