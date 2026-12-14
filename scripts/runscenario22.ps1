
$ErrorActionPreference = "Stop"

$ScriptPath = ".\scripts\scenario22.sh"
$RemotePath = "~/scenario22.sh"

Write-Host "`nSCENARIO 2.2" -ForegroundColor Cyan

Write-Host "`n1. COPYING SCENARIO 2.2 TO SHOP..." -ForegroundColor Cyan

scp -i $KEY $ScriptPath "ec2-user@${SHOP_IP}:$RemotePath"

if ($LASTEXITCODE -ne 0) {
    throw "Failed to copy the scenario."
}

Write-Host "`n2. PREPARING THE SCRIPT..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sed -i 's/\r$//' ~/scenario22.sh && chmod +x ~/scenario22.sh && bash -n ~/scenario22.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Failed to prepare the script."
}

Write-Host "`n3. RUNNING SCENARIO 2.2..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "~/scenario22.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Scenario 2.2 failed. Check the output above."
}

Write-Host "`nSCENARIO 2.2 COMPLETED SUCCESSFULLY!" -ForegroundColor Green
