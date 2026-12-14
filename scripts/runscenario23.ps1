$ErrorActionPreference = "Stop"

if (-not $KEY) {
    $KEY = "$HOME\Downloads\labsuser.pem"
}

if (-not $SHOP_IP) {
    throw "SHOP_IP is not defined."
}

$ScriptPath = ".\scripts\scenario23.sh"
$RemotePath = "~/scenario23.sh"

Write-Host "`nSCENARIO 2.3" -ForegroundColor Cyan

Write-Host "`n1. COPYING SCENARIO 2.3 TO SHOP..." -ForegroundColor Cyan

scp -i $KEY $ScriptPath "ec2-user@${SHOP_IP}:$RemotePath"

if ($LASTEXITCODE -ne 0) {
    throw "Failed to copy the scenario."
}

Write-Host "`n2. PREPARING THE SCRIPT..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sed -i 's/\r$//' ~/scenario23.sh && chmod +x ~/scenario23.sh && bash -n ~/scenario23.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Failed to prepare the script."
}

Write-Host "`n3. RUNNING SCENARIO 2.3..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "~/scenario23.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Scenario 2.3 failed. Check the output above."
}

Write-Host "`nSCENARIO 2.3 COMPLETED SUCCESSFULLY!" -ForegroundColor Green