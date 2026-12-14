$ErrorActionPreference = "Stop"

$ScriptPath = ".\scripts\scenario25.sh"
$RemotePath = "~/scenario25.sh"

Write-Host "`nSCENARIO 2.5" -ForegroundColor Cyan

Write-Host "`n1. COPYING SCENARIO 2.5 TO SHOP..." -ForegroundColor Cyan

scp -i $KEY $ScriptPath "ec2-user@${SHOP_IP}:$RemotePath"

if ($LASTEXITCODE -ne 0) {
    throw "Failed to copy the scenario."
}

Write-Host "`n2. PREPARING THE SCRIPT..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sed -i 's/\r$//' ~/scenario25.sh && chmod +x ~/scenario25.sh && bash -n ~/scenario25.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Failed to prepare the script."
}

Write-Host "`n3. RUNNING SCENARIO 2.5..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "~/scenario25.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Scenario 2.5 failed. Check the output above."
}

Write-Host "`nSCENARIO 2.5 COMPLETED SUCCESSFULLY!" -ForegroundColor Green