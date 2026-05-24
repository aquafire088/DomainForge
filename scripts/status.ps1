# Show VM status and details
. "$PSScriptRoot\_init.ps1"

$RESOURCE_GROUP = "DomainForge-RG"
$VM_NAME        = "DomainForge-DC01"

Write-Host ""
Write-Host "=== DomainForge - VM Status ===" -ForegroundColor Cyan

az vm show `
    --resource-group $RESOURCE_GROUP `
    --name           $VM_NAME `
    --show-details `
    --query          "{Name:name, State:powerState, PublicIP:publicIps, Size:hardwareProfile.vmSize, OS:storageProfile.imageReference.offer}" `
    --output         table

Write-Host ""
Write-Host "=== Resource Group Resources ===" -ForegroundColor Cyan
az resource list --resource-group $RESOURCE_GROUP --output table
Write-Host ""
