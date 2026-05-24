# Delete all Azure resources for DomainForge
. "$PSScriptRoot\_init.ps1"

$RESOURCE_GROUP = "DomainForge-RG"

Write-Host ""
Write-Host "=== TEARDOWN WARNING ===" -ForegroundColor Red
Write-Host "  This will permanently delete all resources in:" -ForegroundColor Red
Write-Host "  Resource Group: $RESOURCE_GROUP" -ForegroundColor Red
Write-Host ""
Write-Host "  Resources that will be deleted:"
Write-Host "    - Virtual Machine (DomainForge-DC01)"
Write-Host "    - Public IP address"
Write-Host "    - Virtual Network"
Write-Host "    - Network Security Group"
Write-Host "    - Network Interface"
Write-Host "    - OS Disk"
Write-Host ""
$confirm = Read-Host "Type 'DELETE' to confirm teardown (or anything else to cancel)"

if ($confirm -eq "DELETE") {
    Write-Host ""
    Write-Host "Deleting resource group (runs in background)..." -ForegroundColor Yellow
    az group delete --name $RESOURCE_GROUP --yes --no-wait
    Write-Host "Deletion initiated. All resources will be removed in a few minutes." -ForegroundColor Green
    Write-Host "Tip: Run 'az group list --output table' to confirm deletion is complete."

    # Clear saved IP
    $ipFile = Join-Path $PSScriptRoot "..\.vm-ip"
    if (Test-Path $ipFile) { Clear-Content $ipFile }
} else {
    Write-Host ""
    Write-Host "Teardown cancelled. No resources were deleted." -ForegroundColor Green
}
Write-Host ""
