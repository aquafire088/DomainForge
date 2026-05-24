# Deploy Azure Windows Server 2022 VM for DomainForge
. "$PSScriptRoot\_init.ps1"

$RESOURCE_GROUP = "DomainForge-RG"
$LOCATION       = "canadacentral"   # auto-selected below if unavailable
$VM_NAME        = "DomainForge-DC01"
$COMPUTER_NAME  = "DForgeDC01"      # max 15 chars — used as Windows hostname
$ADMIN_USER     = "DomainAdmin"
$ADMIN_PASSWORD = "CHANGE_ME"           # set a strong password before running (12+ chars, upper+lower+number+symbol)
$IMAGE          = "Win2022Datacenter"

# Preferred sizes — cheapest first. Script picks first available in the region.
$PREFERRED_SIZES = @(
    "Standard_B2s",    "Standard_B2ms",   "Standard_B2s_v2",
    "Standard_D2s_v3", "Standard_DS2_v2", "Standard_D2as_v4",
    "Standard_D2ads_v5","Standard_D2s_v5","Standard_D2s_v4",
    "Standard_D2as_v5","Standard_E2s_v3", "Standard_F2s_v2"
)

Write-Host ""
Write-Host "=== DomainForge - Windows Server Deployment ===" -ForegroundColor Cyan
Write-Host "  Resource Group : $RESOURCE_GROUP"
Write-Host "  Location       : $LOCATION"
Write-Host "  VM Name        : $VM_NAME"
Write-Host "  OS Image       : Windows Server 2022 Datacenter"
Write-Host "  Admin User     : $ADMIN_USER"
Write-Host ""

# ── Step 0: Find an available VM size (auto-tries multiple regions) ──
$FALLBACK_REGIONS = @("canadacentral", "westeurope", "northeurope", "centralus", "eastus", "eastus2")
# Put configured location first, then fallbacks
$REGIONS_TO_TRY  = @($LOCATION) + ($FALLBACK_REGIONS | Where-Object { $_ -ne $LOCATION })

$VM_SIZE = $null
foreach ($region in $REGIONS_TO_TRY) {
    Write-Host "[0/5] Checking available VM sizes in $region..." -ForegroundColor Yellow

    $allSKUs = az vm list-skus --location $region --resource-type virtualMachines --output json 2>$null | ConvertFrom-Json
    if (-not $allSKUs) { Write-Host "  Could not query SKUs for $region. Skipping." -ForegroundColor DarkGray; continue }

    # Check preferred sizes first
    $unrestricted = $allSKUs | Where-Object {
        -not ($_.restrictions | Where-Object { $_.reasonCode -eq "NotAvailableForSubscription" })
    }
    $unrestrictedNames = $unrestricted | Select-Object -ExpandProperty name

    foreach ($size in $PREFERRED_SIZES) {
        if ($unrestrictedNames -contains $size) {
            $VM_SIZE = $size
            $LOCATION = $region
            Write-Host "  Found: $size in $region" -ForegroundColor Green
            break
        }
    }

    # Fallback: any unrestricted 2-vCPU x64 size in this region
    if (-not $VM_SIZE) {
        $twoCore = $unrestricted | Where-Object {
            $vcpus = ($_.capabilities | Where-Object { $_.name -eq "vCPUs" }).value
            $arch  = ($_.capabilities | Where-Object { $_.name -eq "CpuArchitectureType" }).value
            [int]$vcpus -eq 2 -and $arch -ne "Arm64"
        } | Select-Object -ExpandProperty name -First 1

        if ($twoCore) {
            $VM_SIZE = $twoCore
            $LOCATION = $region
            Write-Host "  Found fallback: $twoCore in $region" -ForegroundColor Green
        }
    }

    if ($VM_SIZE) { break }
    Write-Host "  No 2-vCPU sizes available in $region." -ForegroundColor DarkGray
}

if (-not $VM_SIZE) {
    Write-Host "ERROR: No suitable VM size found in any region." -ForegroundColor Red
    Write-Host "  Your subscription may need a quota increase." -ForegroundColor Yellow
    exit 1
}

Write-Host "  Using: $VM_SIZE in $LOCATION" -ForegroundColor Green
Write-Host ""

# ── Step 1: Resource Group ───────────────────────────────────────────
Write-Host "[1/5] Creating Resource Group..." -ForegroundColor Yellow
Write-Host "  A Resource Group is a logical container for all related Azure resources."

$existingRG = az group show --name $RESOURCE_GROUP --output json 2>$null | ConvertFrom-Json
if ($existingRG) {
    $existingLocation = $existingRG.location
    if ($existingLocation -ne $LOCATION) {
        Write-Host "  Resource group exists in '$existingLocation' (not '$LOCATION')." -ForegroundColor Yellow
        Write-Host "  Deleting old resource group to recreate in '$LOCATION'..." -ForegroundColor Yellow
        az group delete --name $RESOURCE_GROUP --yes --output none
        if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: Failed to delete old resource group" -ForegroundColor Red; exit 1 }
        Write-Host "  Deleted. Recreating in $LOCATION..." -ForegroundColor DarkGray
        az group create --name $RESOURCE_GROUP --location $LOCATION --output table
    } else {
        Write-Host "  Resource group already exists in $LOCATION. Reusing." -ForegroundColor Green
    }
} else {
    az group create --name $RESOURCE_GROUP --location $LOCATION --output table
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: Failed to create resource group" -ForegroundColor Red; exit 1 }
}

# ── Step 2: Create VM ────────────────────────────────────────────────
Write-Host ""
Write-Host "[2/5] Creating Virtual Machine (3-5 minutes)..." -ForegroundColor Yellow
Write-Host "  Azure will create: VNet, Subnet, NIC, Public IP, NSG, and the VM."
Write-Host "  Enter a strong password when prompted (12+ chars, upper+lower+number+symbol)."

az vm create `
    --resource-group $RESOURCE_GROUP `
    --name           $VM_NAME `
    --computer-name  $COMPUTER_NAME `
    --image          $IMAGE `
    --size           $VM_SIZE `
    --admin-username $ADMIN_USER `
    --admin-password $ADMIN_PASSWORD `
    --public-ip-sku  Standard `
    --nsg-rule       RDP `
    --output         table

if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: Failed to create VM" -ForegroundColor Red; exit 1 }

# ── Step 3: RDP already open via --nsg-rule RDP ──────────────────────
Write-Host ""
Write-Host "[3/5] RDP port 3389 opened during VM creation." -ForegroundColor Green

# ── Step 4: Auto-shutdown at 11 PM to save cost ───────────────────────
Write-Host ""
Write-Host "[4/5] Setting auto-shutdown at 23:00 (saves ~60% cost)..." -ForegroundColor Yellow
az vm auto-shutdown `
    --resource-group $RESOURCE_GROUP `
    --name           $VM_NAME `
    --time           2300
if ($LASTEXITCODE -ne 0) { Write-Host "WARNING: Auto-shutdown not set. Remember to stop VM manually." -ForegroundColor Yellow }

# ── Step 5: Get Public IP ────────────────────────────────────────────
Write-Host ""
Write-Host "[5/5] Retrieving Public IP address..." -ForegroundColor Yellow
$IP = az vm show `
    --resource-group $RESOURCE_GROUP `
    --name           $VM_NAME `
    --show-details `
    --query          publicIps `
    --output         tsv

# Save IP for other scripts
$IP | Out-File -FilePath (Join-Path $PSScriptRoot "..\.vm-ip") -Encoding utf8 -NoNewline

Write-Host ""
Write-Host "=============================================" -ForegroundColor Green
Write-Host "  DEPLOYMENT COMPLETE!" -ForegroundColor Green
Write-Host "  Public IP  : $IP" -ForegroundColor Green
Write-Host "  RDP Command: mstsc /v:$IP" -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green
Write-Host ""
Write-Host "NEXT STEPS:" -ForegroundColor Yellow
Write-Host "  1. RDP in:  mstsc /v:$IP"
Write-Host "  2. Copy scripts\setup-infrastructure.ps1 to C:\ on the VM"
Write-Host "  3. Run it:  C:\setup-infrastructure.ps1"
Write-Host ""
Write-Host "Or run 'make status' to check VM state."
Write-Host ""
