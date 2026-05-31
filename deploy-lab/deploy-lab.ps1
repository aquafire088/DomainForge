<#
    DomainForge - Lab-as-a-Service Orchestrator
    Single command that deploys and configures a complete lab environment.
    Reads all settings from lab-config.ps1 - no manual steps needed.
    Usage: ..\run.ps1 deploy-lab
#>

$ErrorActionPreference = "Stop"
$StartTime = Get-Date

# Load config
. "$PSScriptRoot\lab-config.ps1"
$C = $LabConfig

# ============================================================
# HELPERS
# ============================================================

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts][$Level] $Message"
    Add-Content -Path $C.LogFile -Value $line -ErrorAction SilentlyContinue
    switch ($Level) {
        "SUCCESS" { Write-Host $line -ForegroundColor Green }
        "WARNING" { Write-Host $line -ForegroundColor Yellow }
        "ERROR"   { Write-Host $line -ForegroundColor Red }
        "STEP"    { Write-Host ""; Write-Host $line -ForegroundColor Magenta }
        default   { Write-Host $line -ForegroundColor Cyan }
    }
}

function Invoke-RemoteScript {
    param([string]$ScriptPath, [string]$Label)
    Write-Log "Running on VM: $Label"
    $result = az vm run-command invoke `
        --resource-group $C.ResourceGroup `
        --name           $C.VMName `
        --command-id     RunPowerShellScript `
        --scripts        "@$ScriptPath" `
        --query          "value[0].message" `
        --output         tsv 2>&1
    Write-Host $result
    return $LASTEXITCODE
}

function Invoke-PatchedScript {
    param([string]$ScriptPath, [string]$Label, [hashtable]$Patches)
    $content = Get-Content $ScriptPath -Raw
    foreach ($pattern in $Patches.Keys) {
        $content = $content -replace $pattern, $Patches[$pattern]
    }
    $tmp = [IO.Path]::GetTempFileName() -replace '\.tmp$', '.ps1'
    Set-Content -Path $tmp -Value $content -Encoding UTF8
    Invoke-RemoteScript $tmp $Label
    Remove-Item $tmp -ErrorAction SilentlyContinue
}

function Wait-VMRunning {
    param([int]$TimeoutSec = 300)
    Write-Log "Waiting for VM to come back online..."
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $view = az vm get-instance-view `
            --resource-group $C.ResourceGroup `
            --name           $C.VMName `
            --output         json 2>$null | ConvertFrom-Json
        $state = $view.instanceView.statuses |
            Where-Object { $_.code -like "PowerState/*" } |
            Select-Object -ExpandProperty displayStatus
        if ($state -match "running") {
            Write-Log "VM is running." "SUCCESS"
            return $true
        }
        Write-Host "  VM state: $state - waiting..." -ForegroundColor DarkGray
        Start-Sleep -Seconds 15
    }
    Write-Log "Timeout waiting for VM." "ERROR"
    return $false
}

# ============================================================
# BANNER
# ============================================================

New-Item -ItemType File -Path $C.LogFile -Force | Out-Null
Write-Host ""
Write-Host "================================================" -ForegroundColor Cyan
Write-Host "   DomainForge - Lab-as-a-Service Deploy" -ForegroundColor Cyan
Write-Host "================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Domain   : $($C.DomainName)"
Write-Host "  VM       : $($C.VMName) in $($C.Location)"
Write-Host "  Users    : $($C.Users.Count) lab accounts"
Write-Host "  Backup   : $($C.BackupDatabases -join ', ') at $($C.BackupTime)"
Write-Host ""

# ============================================================
# STEP 0 - VALIDATE CONFIG
# ============================================================

Write-Log "=== STEP 0/9 : Validating Configuration ===" "STEP"

$missing = @()
if ($C.AdminPassword -eq "CHANGE_ME") { $missing += "AdminPassword" }
if ($C.SafeModePass  -eq "CHANGE_ME") { $missing += "SafeModePass" }
if ($C.SvcPassword   -eq "CHANGE_ME") { $missing += "SvcPassword" }
if ($C.SqlSAPassword -eq "CHANGE_ME") { $missing += "SqlSAPassword" }

if ($missing.Count -gt 0) {
    Write-Log "BLOCKED: Passwords not set in lab-config.ps1: $($missing -join ', ')" "ERROR"
    Write-Log "Edit deploy-lab\lab-config.ps1 and replace CHANGE_ME values." "ERROR"
    exit 1
}
Write-Log "Config valid." "SUCCESS"

# ============================================================
# STEP 1 - DEPLOY AZURE VM
# ============================================================

Write-Log "=== STEP 1/9 : Deploying Azure VM ===" "STEP"

$existingVM = $null
try { $existingVM = az vm show --resource-group $C.ResourceGroup --name $C.VMName --output json 2>$null | ConvertFrom-Json } catch {}

if ($existingVM) {
    Write-Log "VM already exists: $($C.VMName) - skipping creation." "WARNING"
} else {
    $rgExists = $null
    try { $rgExists = az group show --name $C.ResourceGroup --output json 2>$null | ConvertFrom-Json } catch {}
    if (-not $rgExists) {
        az group create --name $C.ResourceGroup --location $C.Location --output none
        Write-Log "Resource group created: $($C.ResourceGroup)" "SUCCESS"
    }

    Write-Log "Finding available VM size in $($C.Location)..." "INFO"
    $preferredSizes = @(
        "Standard_B2s","Standard_B2ms",
        "Standard_D2s_v3","Standard_D2as_v4","Standard_D2s_v5",
        "Standard_DS2_v2","Standard_D2_v3","Standard_D2a_v4",
        "Standard_DC2ds_v3","Standard_DC2s_v3",
        "Standard_A2_v2","Standard_F2s_v2"
    )
    $allSKUs = az vm list-skus --location $C.Location --resource-type virtualMachines --output json 2>$null | ConvertFrom-Json
    $unrestricted = $allSKUs | Where-Object { -not ($_.restrictions | Where-Object { $_.reasonCode -eq "NotAvailableForSubscription" }) }
    $unrestrictedNames = $unrestricted | Select-Object -ExpandProperty name

    $vmSize = $null
    foreach ($size in $preferredSizes) {
        if ($unrestrictedNames -contains $size) { $vmSize = $size; break }
    }
    if (-not $vmSize) {
        $vmSize = $unrestricted | Where-Object {
            $vcpus = ($_.capabilities | Where-Object { $_.name -eq "vCPUs" }).value
            $arch  = ($_.capabilities | Where-Object { $_.name -eq "CpuArchitectureType" }).value
            [int]$vcpus -ge 2 -and [int]$vcpus -le 4 -and $arch -ne "Arm64"
        } | Select-Object -ExpandProperty name -First 1
    }
    if (-not $vmSize) { Write-Log "No suitable VM size found." "ERROR"; exit 1 }
    Write-Log "Using VM size: $vmSize" "SUCCESS"

    az vm create `
        --resource-group $C.ResourceGroup `
        --name           $C.VMName `
        --computer-name  $C.ComputerName `
        --image          Win2022Datacenter `
        --size           $vmSize `
        --admin-username $C.AdminUser `
        --admin-password $C.AdminPassword `
        --public-ip-sku  Standard `
        --nsg-rule       RDP `
        --output         table

    if ($LASTEXITCODE -ne 0) {
        Write-Log "VM creation FAILED (exit code $LASTEXITCODE)." "ERROR"
        Write-Log "Common cause: password must be 12-123 chars with uppercase, lowercase, number, and special char." "ERROR"
        Write-Log "Fix AdminPassword in deploy-lab\lab-config.ps1 and re-run." "ERROR"
        exit 1
    }

    az vm auto-shutdown --resource-group $C.ResourceGroup --name $C.VMName --time 2300 | Out-Null
    Write-Log "VM deployed: $($C.VMName)" "SUCCESS"
}

$script:IP = az vm show --resource-group $C.ResourceGroup --name $C.VMName --show-details --query publicIps --output tsv
Write-Log "VM IP: $script:IP" "SUCCESS"

# ============================================================
# STEP 2 - INSTALL FEATURES + PROMOTE TO DC
# ============================================================

Write-Log "=== STEP 2/9 : Installing Server Roles + Active Directory ===" "STEP"
Write-Log "This takes 10-15 minutes. VM will reboot after AD promotion." "INFO"

$prefix = ($C.SubnetCIDR -split '/')[1]
$script:serverPatches = @{
    'SafeModePassword\s*=\s*"[^"]*"'              = "SafeModePassword = `"$($C.SafeModePass)`""
    'DomainName\s*=\s*"DOMLABO\.LOCAL"'            = "DomainName       = `"$($C.DomainName)`""
    'DomainNetBIOS\s*=\s*"DOMLABO"'               = "DomainNetBIOS    = `"$($C.DomainNetBIOS)`""
    'StaticIP\s*=\s*"192\.168\.1\.10"'             = "StaticIP         = `"$($C.ServerIP)`""
    'DNSServer\s*=\s*"192\.168\.1\.10"'            = "DNSServer        = `"$($C.ServerIP)`""
    'DefaultGateway\s*=\s*"192\.168\.1\.1"'        = "DefaultGateway   = `"$($C.Gateway)`""
    'PrefixLength\s*=\s*\d+'                       = "PrefixLength     = $prefix"
    'DHCPScopeStart\s*=\s*"192\.168\.1\.100"'      = "DHCPScopeStart   = `"$($C.DHCPStart)`""
    'DHCPScopeEnd\s*=\s*"192\.168\.1\.254"'        = "DHCPScopeEnd     = `"$($C.DHCPEnd)`""
    'DHCPSubnet\s*=\s*"192\.168\.1\.0"'            = "DHCPSubnet       = `"$($C.SubnetID)`""
    'DHCPScopeName\s*=\s*"DOMLABO-LAN"'            = "DHCPScopeName    = `"$($C.DHCPScopeName)`""
}
Invoke-PatchedScript "$PSScriptRoot\..\scripts\setup-server.ps1" "setup-server.ps1 (phase 1)" $script:serverPatches

# ============================================================
# STEP 3 - WAIT FOR REBOOT
# ============================================================

Write-Log "=== STEP 3/9 : Waiting for AD Reboot ===" "STEP"
Write-Log "Waiting $($C.RebootWaitSec) seconds for VM to reboot..." "INFO"
Start-Sleep -Seconds $C.RebootWaitSec
Wait-VMRunning -TimeoutSec 300
Start-Sleep -Seconds 30

# ============================================================
# STEP 4 - COMPLETE SERVER SETUP
# ============================================================

Write-Log "=== STEP 4/9 : Completing Server Setup (DHCP/DNS/WINS/FileServer) ===" "STEP"
Invoke-PatchedScript "$PSScriptRoot\..\scripts\setup-server.ps1" "setup-server.ps1 (phase 2)" $script:serverPatches

# ============================================================
# STEP 5 - INSTALL SQL SERVER
# ============================================================

Write-Log "=== STEP 5/9 : Installing SQL Server 2019 Express ===" "STEP"
Write-Log "This takes 10-15 minutes (download + install)." "INFO"

$dbArray = ($C.BackupDatabases | ForEach-Object { "`"$_`"" }) -join ","
Invoke-PatchedScript "$PSScriptRoot\..\scripts\setup-sql.ps1" "setup-sql.ps1" @{
    '\$SAPassword\s*=\s*"[^"]*"'        = "`$SAPassword   = `"$($C.SqlSAPassword)`""
    '\$InstanceName\s*=\s*"[^"]*"'      = "`$InstanceName = `"$($C.SqlInstance)`""
    '\$Databases\s*=\s*@\([^)]*\)'      = "`$Databases    = @($dbArray)"
}

# ============================================================
# STEP 6 - CREATE LAB USERS
# ============================================================

Write-Log "=== STEP 6/9 : Creating Lab Users ===" "STEP"

$userLines = $C.Users | ForEach-Object {
    "    @{ FirstName='$($_.FirstName)'; LastName='$($_.LastName)'; Username='$($_.Username)'; Department='$($_.Department)'; JobTitle='$($_.JobTitle)'; Group='$($_.Group)' }"
}
$userBlock = $userLines -join ",`n"

$uniqueDepts = ($C.Users | ForEach-Object { $_.Department } | Sort-Object -Unique | ForEach-Object { "'$_'" }) -join ", "

$usersScript = @"
Import-Module ActiveDirectory -ErrorAction SilentlyContinue
`$Domain   = "$($C.DomainName)"
`$DomainDN = "$(($C.DomainName.Split('.') | ForEach-Object { 'DC=' + $_ }) -join ',')"

foreach (`$ou in @($uniqueDepts)) {
    `$ouDN = "OU=`$ou,`$DomainDN"
    if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '`$ouDN'" -ErrorAction SilentlyContinue)) {
        New-ADOrganizationalUnit -Name `$ou -Path `$DomainDN -ProtectedFromAccidentalDeletion `$false
        Write-Host "OU created: `$ou"
    }
}

`$Users = @(
$userBlock
)

foreach (`$u in `$Users) {
    `$displayName = "`$(`$u.FirstName) `$(`$u.LastName)"
    `$upn         = "`$(`$u.Username)@`$Domain"
    `$ouPath      = "OU=`$(`$u.Department),`$DomainDN"
    if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '`$ouPath'" -ErrorAction SilentlyContinue)) { `$ouPath = "CN=Users,`$DomainDN" }
    if (Get-ADUser -Filter "SamAccountName -eq '`$(`$u.Username)'" -ErrorAction SilentlyContinue) {
        Write-Host "EXISTS: `$(`$u.Username)"
    } else {
        New-ADUser -SamAccountName `$u.Username -UserPrincipalName `$upn -Name `$displayName -GivenName `$u.FirstName -Surname `$u.LastName -DisplayName `$displayName -Department `$u.Department -Title `$u.JobTitle -AccountPassword `$null -PasswordNotRequired `$true -ChangePasswordAtLogon `$false -Enabled `$false -Path `$ouPath
        Write-Host "CREATED: `$(`$u.Username) (`$displayName)"
    }
}
Write-Host "Users done."
"@

$tmpUsers = [IO.Path]::GetTempFileName() -replace '\.tmp$', '.ps1'
Set-Content -Path $tmpUsers -Value $usersScript -Encoding UTF8
Invoke-RemoteScript $tmpUsers "Create lab users"
Remove-Item $tmpUsers -ErrorAction SilentlyContinue

# ============================================================
# STEP 7 - CONFIGURE DNS
# ============================================================

Write-Log "=== STEP 7/9 : Configuring DNS ===" "STEP"
Invoke-RemoteScript "$PSScriptRoot\..\scripts\setup-dns.ps1" "setup-dns.ps1"

# ============================================================
# STEP 8 - SETUP BACKUP
# ============================================================

Write-Log "=== STEP 8/9 : Setting Up Nightly Backup ===" "STEP"

$dbArray   = ($C.BackupDatabases | ForEach-Object { "`"$_`"" }) -join ","
$dirArray  = ($C.BackupDirs      | ForEach-Object { "`"$_`"" }) -join ","
$rootArray = ($C.BackupRoots     | ForEach-Object { "`"$_`"" }) -join ","

Invoke-PatchedScript "$PSScriptRoot\..\scripts\setup-svc-backup.ps1" "setup-svc-backup.ps1" @{
    '\$SvcPassword\s*=\s*"[^"]*"'        = "`$SvcPassword = `"$($C.SvcPassword)`""
    '\$Databases\s*=\s*@\([^)]*\)'       = "`$Databases   = @($dbArray)"
    '\$Directories\s*=\s*@\([^)]*\)'     = "`$Directories = @($dirArray)"
    '\$BackupRoots\s*=\s*@\([^)]*\)'     = "`$BackupRoots = @($rootArray)"
    '\$KeepDays\s*=\s*\d+'               = "`$KeepDays    = $($C.BackupKeepDays)"
    '\$BackupTime\s*=\s*"[^"]*"'         = "`$BackupTime  = `"$($C.BackupTime)`""
}

# ============================================================
# STEP 9 - HEALTH CHECK
# ============================================================

Write-Log "=== STEP 9/9 : Health Check ===" "STEP"

$healthScript = @'
Import-Module ActiveDirectory -ErrorAction SilentlyContinue
$checks = @()
$checks += @{ Name="Active Directory"; OK=(Get-ADDomain -ErrorAction SilentlyContinue) -ne $null }
$checks += @{ Name="DNS Server";       OK=(Get-WindowsFeature DNS).InstallState -eq "Installed" }
$checks += @{ Name="DHCP Server";      OK=(Get-WindowsFeature DHCP).InstallState -eq "Installed" }
$checks += @{ Name="WINS Server";      OK=(Get-Service WINS -ErrorAction SilentlyContinue) -ne $null }
$checks += @{ Name="File Server";      OK=(Get-SmbShare -ErrorAction SilentlyContinue) -ne $null }
$checks += @{ Name="SQL Server";       OK=((Get-Service MSSQLSERVER -ErrorAction SilentlyContinue) -ne $null -and (Get-Service MSSQLSERVER -ErrorAction SilentlyContinue).Status -eq "Running") }
$checks += @{ Name="Backup Task";      OK=(Get-ScheduledTask -TaskName "DomainForge-NightlyBackup" -ErrorAction SilentlyContinue) -ne $null }
$users   = Get-ADUser -Filter * | Where-Object { $_.SamAccountName -notin @("Administrator","Guest","krbtgt") }
$checks += @{ Name="Lab Users ($($users.Count))"; OK=$users.Count -gt 0 }

Write-Host ""
Write-Host "  HEALTH CHECK:" -ForegroundColor Cyan
foreach ($c in $checks) {
    $status = if ($c.OK) { "PASS" } else { "FAIL" }
    $color  = if ($c.OK) { "Green" } else { "Red" }
    Write-Host ("  [{0}] {1}" -f $status, $c.Name) -ForegroundColor $color
}
$failed = ($checks | Where-Object { -not $_.OK }).Count
Write-Host ""
if ($failed -eq 0) { Write-Host "  ALL CHECKS PASSED" -ForegroundColor Green }
else               { Write-Host "  $failed CHECK(S) FAILED - review log" -ForegroundColor Red }
'@

$tmpHealth = [IO.Path]::GetTempFileName() -replace '\.tmp$', '.ps1'
Set-Content -Path $tmpHealth -Value $healthScript -Encoding UTF8
Invoke-RemoteScript $tmpHealth "Health check"
Remove-Item $tmpHealth -ErrorAction SilentlyContinue

# ============================================================
# SUMMARY
# ============================================================

$elapsed = [math]::Round(((Get-Date) - $StartTime).TotalMinutes, 1)

Write-Host ""
Write-Host "================================================" -ForegroundColor Green
Write-Host "   LAB DEPLOYMENT COMPLETE" -ForegroundColor Green
Write-Host "================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Domain     : $($C.DomainName)"
Write-Host "  Server IP  : $script:IP"
Write-Host "  Admin      : $($C.AdminUser)"
Write-Host "  RDP        : mstsc /v:$script:IP"
Write-Host "  Users      : $($C.Users.Count) accounts created (disabled - no password)"
Write-Host "  Backup     : every night at $($C.BackupTime)"
Write-Host "  Duration   : $elapsed minutes"
Write-Host "  Log        : $($C.LogFile)"
Write-Host ""
Write-Log "Deployment completed in $elapsed minutes." "SUCCESS"
