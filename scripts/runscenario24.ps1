$ErrorActionPreference = "Stop"

$ScriptPath = ".\scripts\scenario24.sh"
$RemotePath = "~/scenario24.sh"

Write-Host "`nSCENARIO 2.4" -ForegroundColor Cyan

Write-Host "`n1. COPYING SCENARIO 2.4 TO SHOP..." -ForegroundColor Cyan

scp -i $KEY $ScriptPath "ec2-user@${SHOP_IP}:$RemotePath"

if ($LASTEXITCODE -ne 0) {
    throw "Failed to copy the scenario."
}

Write-Host "`n2. PREPARING THE SCRIPT..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" `
    "sed -i 's/\r$//' ~/scenario24.sh && chmod +x ~/scenario24.sh && bash -n ~/scenario24.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Failed to prepare the script."
}

Write-Host "`n3. RUNNING SCENARIO 2.4..." -ForegroundColor Cyan

ssh -i $KEY -o IdentitiesOnly=yes "ec2-user@$SHOP_IP" "~/scenario24.sh"

if ($LASTEXITCODE -ne 0) {
    throw "Scenario 2.4 failed. Check the output above."
}

Write-Host "`nSCENARIO 2.4 COMPLETED SUCCESSFULLY!" -ForegroundColor Green