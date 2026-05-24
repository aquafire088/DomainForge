<#
.SYNOPSIS
    DomainForge - Create a minimal-cost Azure Windows Server VM
.DESCRIPTION
    Provisions a Windows Server 2022 VM on Azure at the lowest practical cost.
    Includes: Resource Group, VNet, NSG (RDP open), Public IP, NIC, VM, Auto-Shutdown.

    Estimated cost: ~$15-30 USD/month if left running 24/7
    With auto-shutdown (8 hours/day): ~$5-10 USD/month

.EXAMPLE
    .\New-AzureVM.ps1

.EXAMPLE
    .\New-AzureVM.ps1 -VMName "DomainForge-DC01" -Location "westeurope"
#>

param(
    [string]$VMName           = "DomainForge-DC01",
    [string]$ResourceGroup    = "DomainForge-RG",
    [string]$Location         = "eastus",
    [string]$VMSize           = "Standard_B2s",
    [string]$AdminUsername    = "DomainAdmin",
    [string]$AutoShutdownTime = "2300",
    [string]$AutoShutdownTZ   = "Eastern Standard Time"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ============================================================
# COST REFERENCE (East US, 2025)
# Standard_B1ms  - 1 vCPU,  2 GB RAM - ~$15/mo  (too small for AD)
# Standard_B2s   - 2 vCPU,  4 GB RAM - ~$30/mo  << RECOMMENDED MINIMUM
# Standard_B2ms  - 2 vCPU,  8 GB RAM - ~$60/mo
# Standard_B4ms  - 4 vCPU, 16 GB RAM - ~$120/mo
# ============================================================

function Write-Step { param([string]$M); Write-Host "`n>>> $M" -ForegroundColor Cyan }
function Write-OK   { param([string]$M); Write-Host "    OK  $M" -ForegroundColor Green }
function Write-Info { param([string]$M); Write-Host "    ... $M" -ForegroundColor Yellow }

# ============================================================
# STEP 0 - CHECK Az MODULE + LOGIN
# ============================================================

Write-Step "Step 0/7 - Checking Azure PowerShell module"

if (-not (Get-Module -ListAvailable -Name Az.Compute)) {
    Write-Info "Az module not found. Installing (takes ~2 minutes first time)..."
    Install-Module -Name Az -AllowClobber -Scope CurrentUser -Force -Repository PSGallery
    Write-OK "Az module installed."
} else {
    Write-OK "Az module already installed."
}

$context = Get-AzContext -ErrorAction SilentlyContinue
if (-not $context) {
    Write-Info "Not logged in. Opening Azure login window..."
    Connect-AzAccount
} else {
    Write-OK "Already logged in as: $($context.Account.Id)"
    Write-Info "Subscription: $($context.Subscription.Name)"
}

# ============================================================
# STEP 1 - RESOURCE GROUP
# ============================================================

Write-Step "Step 1/7 - Creating Resource Group: $ResourceGroup"

$rg = Get-AzResourceGroup -Name $ResourceGroup -ErrorAction SilentlyContinue
if ($rg) {
    Write-Info "Resource group already exists. Reusing."
} else {
    New-AzResourceGroup -Name $ResourceGroup -Location $Location | Out-Null
    Write-OK "Resource group created in $Location."
}

# ============================================================
# STEP 2 - VIRTUAL NETWORK + SUBNET
# ============================================================

Write-Step "Step 2/7 - Creating Virtual Network"

$vnetName   = "$VMName-VNet"
$subnetName = "default"

$existingVNet = Get-AzVirtualNetwork -Name $vnetName -ResourceGroupName $ResourceGroup -ErrorAction SilentlyContinue
if ($existingVNet) {
    Write-Info "VNet already exists. Reusing."
    $vnet = $existingVNet
} else {
    $subnetConfig = New-AzVirtualNetworkSubnetConfig `
        -Name          $subnetName `
        -AddressPrefix "10.0.0.0/24"

    $vnet = New-AzVirtualNetwork `
        -Name              $vnetName `
        -ResourceGroupName $ResourceGroup `
        -Location          $Location `
        -AddressPrefix     "10.0.0.0/16" `
        -Subnet            $subnetConfig

    Write-OK "VNet created: 10.0.0.0/16 (subnet: 10.0.0.0/24)"
}

# ============================================================
# STEP 3 - NETWORK SECURITY GROUP
# ============================================================

Write-Step "Step 3/7 - Creating Network Security Group (NSG)"

$nsgName     = "$VMName-NSG"
$existingNSG = Get-AzNetworkSecurityGroup -Name $nsgName -ResourceGroupName $ResourceGroup -ErrorAction SilentlyContinue

if ($existingNSG) {
    Write-Info "NSG already exists. Reusing."
    $nsg = $existingNSG
} else {
    $rdpRule = New-AzNetworkSecurityRuleConfig `
        -Name                     "Allow-RDP" `
        -Description              "Allow RDP from anywhere" `
        -Access                   Allow `
        -Protocol                 Tcp `
        -Direction                Inbound `
        -Priority                 1000 `
        -SourceAddressPrefix      "*" `
        -SourcePortRange          "*" `
        -DestinationAddressPrefix "*" `
        -DestinationPortRange     3389

    $nsg = New-AzNetworkSecurityGroup `
        -Name              $nsgName `
        -ResourceGroupName $ResourceGroup `
        -Location          $Location `
        -SecurityRules     $rdpRule

    Write-OK "NSG created. RDP port 3389 open."
}

# ============================================================
# STEP 4 - PUBLIC IP ADDRESS
# ============================================================

Write-Step "Step 4/7 - Creating Public IP Address"

$pipName     = "$VMName-PIP"
$existingPIP = Get-AzPublicIpAddress -Name $pipName -ResourceGroupName $ResourceGroup -ErrorAction SilentlyContinue

if ($existingPIP) {
    Write-Info "Public IP already exists. Reusing."
    $pip = $existingPIP
} else {
    $pip = New-AzPublicIpAddress `
        -Name              $pipName `
        -ResourceGroupName $ResourceGroup `
        -Location          $Location `
        -AllocationMethod  Dynamic `
        -Sku               Basic

    Write-OK "Public IP created. Dynamic - IP is assigned when VM starts."
}

# ============================================================
# STEP 5 - NETWORK INTERFACE CARD
# ============================================================

Write-Step "Step 5/7 - Creating Network Interface (NIC)"

$nicName     = "$VMName-NIC"
$existingNIC = Get-AzNetworkInterface -Name $nicName -ResourceGroupName $ResourceGroup -ErrorAction SilentlyContinue

if ($existingNIC) {
    Write-Info "NIC already exists. Reusing."
    $nic = $existingNIC
} else {
    $subnet = $vnet.Subnets | Where-Object { $_.Name -eq $subnetName }

    $ipConfig = New-AzNetworkInterfaceIpConfig `
        -Name                      "ipconfig1" `
        -SubnetId                  $subnet.Id `
        -PublicIpAddressId         $pip.Id `
        -PrivateIpAllocationMethod Dynamic

    $nic = New-AzNetworkInterface `
        -Name                   $nicName `
        -ResourceGroupName      $ResourceGroup `
        -Location               $Location `
        -IpConfiguration        $ipConfig `
        -NetworkSecurityGroupId $nsg.Id

    Write-OK "NIC created and connected to VNet + Public IP."
}

# ============================================================
# STEP 6 - CREATE THE VM
# ============================================================

Write-Step "Step 6/7 - Creating VM (takes 3-5 minutes)"

$existingVM = Get-AzVM -Name $VMName -ResourceGroupName $ResourceGroup -ErrorAction SilentlyContinue
if ($existingVM) {
    Write-Info "VM '$VMName' already exists. Skipping creation."
} else {
    Write-Host ""
    Write-Host "  Enter a password for the VM Administrator account." -ForegroundColor White
    Write-Host "  Requirements: 12+ chars, uppercase, lowercase, number, symbol." -ForegroundColor Gray
    $adminPassword = Read-Host "  Password" -AsSecureString

    $vmConfig = New-AzVMConfig -VMName $VMName -VMSize $VMSize

    $vmConfig = Set-AzVMOperatingSystem `
        -VM            $vmConfig `
        -Windows `
        -ComputerName  $VMName `
        -Credential    (New-Object PSCredential($AdminUsername, $adminPassword)) `
        -EnableAutoUpdate `
        -TimeZone      "Eastern Standard Time"

    $vmConfig = Set-AzVMSourceImage `
        -VM            $vmConfig `
        -PublisherName "MicrosoftWindowsServer" `
        -Offer         "WindowsServer" `
        -Skus          "2022-Datacenter" `
        -Version       "latest"

    $vmConfig = Set-AzVMOSDisk `
        -VM                 $vmConfig `
        -Name               "$VMName-OSDisk" `
        -StorageAccountType "Standard_LRS" `
        -DiskSizeInGB       128 `
        -CreateOption       FromImage `
        -Caching            ReadWrite

    $vmConfig = Add-AzVMNetworkInterface -VM $vmConfig -Id $nic.Id -Primary
    $vmConfig = Set-AzVMBootDiagnostic   -VM $vmConfig -Disable

    Write-Info "Deploying VM... (grab a coffee, takes 3-5 minutes)"
    New-AzVM -ResourceGroupName $ResourceGroup -Location $Location -VM $vmConfig | Out-Null

    Write-OK "VM '$VMName' created successfully!"
}

# ============================================================
# STEP 7 - AUTO-SHUTDOWN
# ============================================================

Write-Step "Step 7/7 - Configuring Auto-Shutdown"

if ($AutoShutdownTime -ne "") {
    $vm          = Get-AzVM -Name $VMName -ResourceGroupName $ResourceGroup
    $subId       = (Get-AzContext).Subscription.Id
    $shutdownUri = "https://management.azure.com/subscriptions/$subId/resourceGroups/$ResourceGroup" +
                   "/providers/microsoft.devtestlab/schedules/shutdown-computevm-$VMName" +
                   "?api-version=2018-09-15"

    $shutdownBody = @{
        location   = $Location
        properties = @{
            status          = "Enabled"
            taskType        = "ComputeVmShutdownTask"
            dailyRecurrence = @{ time = $AutoShutdownTime }
            timeZoneId      = $AutoShutdownTZ
            targetResourceId = $vm.Id
        }
    } | ConvertTo-Json -Depth 5

    $token   = (Get-AzAccessToken).Token
    $headers = @{ Authorization = "Bearer $token"; "Content-Type" = "application/json" }

    Invoke-RestMethod -Method Put -Uri $shutdownUri -Headers $headers -Body $shutdownBody | Out-Null
    Write-OK "Auto-shutdown set to $AutoShutdownTime ($AutoShutdownTZ) daily."
} else {
    Write-Info "Auto-shutdown disabled. Remember to stop the VM manually to avoid charges."
}

# ============================================================
# OUTPUT - CONNECTION INFO
# ============================================================

Start-Sleep -Seconds 5
$finalPIP = (Get-AzPublicIpAddress -Name $pipName -ResourceGroupName $ResourceGroup).IpAddress

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  VM READY - CONNECTION DETAILS" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  VM Name:        $VMName" -ForegroundColor White
Write-Host "  Resource Group: $ResourceGroup" -ForegroundColor White
Write-Host "  Size:           $VMSize" -ForegroundColor White
Write-Host "  Public IP:      $finalPIP" -ForegroundColor Yellow
Write-Host "  Username:       $AdminUsername" -ForegroundColor White
Write-Host "  RDP Command:    mstsc /v:$finalPIP" -ForegroundColor Cyan
Write-Host ""
Write-Host "  COST ESTIMATE:" -ForegroundColor White
Write-Host "    Running 24/7:       ~30-35 USD/month" -ForegroundColor White
Write-Host "    With auto-shutdown: ~8-12 USD/month" -ForegroundColor Green
Write-Host ""
Write-Host "  NEXT STEPS:" -ForegroundColor White
Write-Host "    1. RDP in:  mstsc /v:$finalPIP" -ForegroundColor Cyan
Write-Host "    2. Copy SetupInfrastructure-SIMPLE.ps1 to C:\ on the VM" -ForegroundColor Cyan
Write-Host "    3. Run:     C:\SetupInfrastructure-SIMPLE.ps1" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  MANAGEMENT COMMANDS:" -ForegroundColor Gray
Write-Host "    Stop VM:   Stop-AzVM  -Name '$VMName' -ResourceGroupName '$ResourceGroup' -Force" -ForegroundColor DarkGray
Write-Host "    Start VM:  Start-AzVM -Name '$VMName' -ResourceGroupName '$ResourceGroup'" -ForegroundColor DarkGray
Write-Host "    Delete ALL: Remove-AzResourceGroup -Name '$ResourceGroup' -Force" -ForegroundColor DarkGray
Write-Host ""
