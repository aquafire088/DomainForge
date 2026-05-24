#Requires -RunAsAdministrator
<#
.SYNOPSIS
    DomainForge SIMPLE - Enterprise Windows Server Setup (Hardcoded for DOMLABO.LOCAL)
.DESCRIPTION
    Automates: Active Directory, DNS, DHCP, WINS, File Server
    Domain:    DOMLABO.LOCAL
    IP Range:  192.168.1.x
    Run on:    Windows Server 2022 (Azure VM)
    Time:      ~15-20 minutes (vs 1-2 hours manual)
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ============================================================
# CONFIGURATION — Edit these values before running
# ============================================================
$Config = @{
    # Active Directory
    DomainName          = "DOMLABO.LOCAL"
    DomainNetBIOS       = "DOMLABO"
    SafeModePassword    = "P@ssw0rd!SafeMode2024"   # DSRM recovery password

    # Network / DHCP
    ServerIP            = "192.168.1.10"             # This server's static IP
    SubnetMask          = "255.255.255.0"
    DefaultGateway      = "192.168.1.1"
    DHCPScopeStart      = "192.168.1.100"
    DHCPScopeEnd        = "192.168.1.254"
    DHCPSubnet          = "192.168.1.0"
    DHCPScopeName       = "DOMLABO-LAN"
    DNSServer           = "192.168.1.10"             # Points to this server

    # File Server
    SharePath           = "C:\FileShare"
    ShareName           = "FileShare"

    # Logging
    LogFile             = "C:\DomainForge-Setup.log"
}

# ============================================================
# HELPER FUNCTIONS
# ============================================================

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$timestamp] [$Level] $Message"
    Add-Content -Path $Config.LogFile -Value $line
    switch ($Level) {
        "INFO"    { Write-Host $line -ForegroundColor Cyan }
        "SUCCESS" { Write-Host $line -ForegroundColor Green }
        "WARNING" { Write-Host $line -ForegroundColor Yellow }
        "ERROR"   { Write-Host $line -ForegroundColor Red }
    }
}

function Test-FeatureInstalled {
    param([string]$FeatureName)
    $feature = Get-WindowsFeature -Name $FeatureName
    return ($feature.InstallState -eq "Installed")
}

function Show-Progress {
    param([string]$Step, [int]$StepNumber, [int]$TotalSteps)
    $pct = [math]::Round(($StepNumber / $TotalSteps) * 100)
    Write-Progress -Activity "DomainForge Setup" -Status "Step $StepNumber/$TotalSteps: $Step" -PercentComplete $pct
    Write-Log "=== STEP $StepNumber/$TotalSteps: $Step ===" "INFO"
}

# ============================================================
# PRE-FLIGHT CHECKS
# ============================================================

function Invoke-PreFlightChecks {
    Show-Progress "Pre-flight checks" 1 8

    # Verify running as Administrator
    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($currentUser)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Log "Script must run as Administrator. Right-click > Run as Administrator." "ERROR"
        exit 1
    }

    # Verify OS is Windows Server
    $os = Get-CimInstance Win32_OperatingSystem
    if ($os.ProductType -ne 3) {
        Write-Log "This script requires Windows Server (ProductType=3). Detected: $($os.Caption)" "WARNING"
    }

    # Check available disk space (need at least 10 GB)
    $disk = Get-PSDrive C
    $freeGB = [math]::Round($disk.Free / 1GB, 1)
    if ($freeGB -lt 10) {
        Write-Log "Low disk space: ${freeGB}GB free. Recommend at least 10GB." "WARNING"
    }

    Write-Log "Pre-flight checks passed. OS: $($os.Caption), Free disk: ${freeGB}GB" "SUCCESS"
}

# ============================================================
# STEP 1 — INSTALL WINDOWS FEATURES
# ============================================================

function Install-RequiredFeatures {
    Show-Progress "Installing Windows Features" 2 8

    $features = @(
        "AD-Domain-Services",   # Active Directory
        "DNS",                  # DNS Server
        "DHCP",                 # DHCP Server
        "WINS",                 # WINS Server
        "FS-FileServer",        # File Server
        "RSAT-AD-Tools",        # AD management tools
        "RSAT-DNS-Server",      # DNS management tools
        "RSAT-DHCP"             # DHCP management tools
    )

    foreach ($feature in $features) {
        if (Test-FeatureInstalled $feature) {
            Write-Log "Feature already installed: $feature" "INFO"
        } else {
            Write-Log "Installing feature: $feature" "INFO"
            Install-WindowsFeature -Name $feature -IncludeManagementTools -IncludeAllSubFeature | Out-Null
            Write-Log "Installed: $feature" "SUCCESS"
        }
    }

    Write-Log "All required Windows features installed." "SUCCESS"
}

# ============================================================
# STEP 2 — PROMOTE TO DOMAIN CONTROLLER (Active Directory)
# ============================================================

function Install-ActiveDirectory {
    Show-Progress "Setting up Active Directory Domain Controller" 3 8

    # Check if already a domain controller
    $isDC = (Get-CimInstance Win32_ComputerSystem).DomainRole
    # DomainRole: 0=Standalone workstation, 1=Member workstation, 2=Standalone server,
    #             3=Member server, 4=Backup DC, 5=Primary DC
    if ($isDC -ge 4) {
        Write-Log "Server is already a Domain Controller (role=$isDC). Skipping AD promotion." "WARNING"
        return
    }

    Write-Log "Promoting server to Domain Controller for $($Config.DomainName)..." "INFO"
    Write-Log "This will trigger an automatic REBOOT. Script will need to be re-run after reboot." "WARNING"

    $safePwd = ConvertTo-SecureString $Config.SafeModePassword -AsPlainText -Force

    Install-ADDSForest `
        -DomainName          $Config.DomainName `
        -DomainNetbiosName   $Config.DomainNetBIOS `
        -SafeModeAdministratorPassword $safePwd `
        -InstallDns `
        -Force `
        -NoRebootOnCompletion:$false

    # Note: server will reboot here. After reboot, re-run the script.
    # The script detects DC role on second run and skips this step.
}

# ============================================================
# STEP 3 — CONFIGURE DHCP SERVER
# ============================================================

function Configure-DHCP {
    Show-Progress "Configuring DHCP Server" 4 8

    # Authorize DHCP in Active Directory
    try {
        Add-DhcpServerInDC -DnsName $Config.DomainName -IPAddress $Config.ServerIP
        Write-Log "DHCP server authorized in Active Directory." "SUCCESS"
    } catch {
        Write-Log "DHCP already authorized or authorization failed: $_" "WARNING"
    }

    # Create DHCP scope (pool of IPs to hand out)
    $scopeExists = Get-DhcpServerv4Scope -ErrorAction SilentlyContinue |
                   Where-Object { $_.ScopeId.ToString() -eq $Config.DHCPSubnet }

    if ($scopeExists) {
        Write-Log "DHCP scope $($Config.DHCPSubnet) already exists. Skipping." "WARNING"
    } else {
        Add-DhcpServerv4Scope `
            -Name       $Config.DHCPScopeName `
            -StartRange $Config.DHCPScopeStart `
            -EndRange   $Config.DHCPScopeEnd `
            -SubnetMask $Config.SubnetMask `
            -State      Active

        Write-Log "DHCP scope created: $($Config.DHCPScopeStart) - $($Config.DHCPScopeEnd)" "SUCCESS"
    }

    # Set DHCP scope options (gateway + DNS handed to clients)
    Set-DhcpServerv4OptionValue `
        -ScopeId    $Config.DHCPSubnet `
        -Router     $Config.DefaultGateway `
        -DnsServer  $Config.DNSServer `
        -DnsDomain  $Config.DomainName

    Write-Log "DHCP options set: gateway=$($Config.DefaultGateway), DNS=$($Config.DNSServer)" "SUCCESS"

    # Restart DHCP service to apply changes
    Restart-Service -Name DHCPServer -Force
    Write-Log "DHCP service restarted." "SUCCESS"
}

# ============================================================
# STEP 4 — CONFIGURE DNS SERVER
# ============================================================

function Configure-DNS {
    Show-Progress "Configuring DNS Server" 5 8

    # DNS zone is auto-created by AD promotion. We just verify and add a forwarder.
    $zone = Get-DnsServerZone -Name $Config.DomainName -ErrorAction SilentlyContinue
    if ($zone) {
        Write-Log "DNS zone $($Config.DomainName) exists." "SUCCESS"
    } else {
        Write-Log "DNS zone $($Config.DomainName) not found. Creating..." "WARNING"
        Add-DnsServerPrimaryZone -Name $Config.DomainName -ReplicationScope Domain
        Write-Log "DNS zone created." "SUCCESS"
    }

    # Add Google DNS as forwarder (for external internet resolution)
    $forwarders = Get-DnsServerForwarder -ErrorAction SilentlyContinue
    if ($forwarders.IPAddress -notcontains "8.8.8.8") {
        Add-DnsServerForwarder -IPAddress "8.8.8.8", "8.8.4.4"
        Write-Log "DNS forwarders added: 8.8.8.8, 8.8.4.4 (Google DNS)" "SUCCESS"
    } else {
        Write-Log "DNS forwarders already configured." "INFO"
    }

    # Add a PTR (reverse lookup) zone for 192.168.1.x
    $reverseZone = "1.168.192.in-addr.arpa"
    $existingReverse = Get-DnsServerZone -Name $reverseZone -ErrorAction SilentlyContinue
    if (-not $existingReverse) {
        Add-DnsServerPrimaryZone -NetworkId "192.168.1.0/24" -ReplicationScope Domain
        Write-Log "Reverse DNS zone created: $reverseZone" "SUCCESS"
    } else {
        Write-Log "Reverse DNS zone already exists." "INFO"
    }

    Write-Log "DNS configuration complete." "SUCCESS"
}

# ============================================================
# STEP 5 — CONFIGURE WINS SERVER
# ============================================================

function Configure-WINS {
    Show-Progress "Configuring WINS Server" 6 8

    $winsService = Get-Service -Name WINS -ErrorAction SilentlyContinue
    if (-not $winsService) {
        Write-Log "WINS service not found. Make sure WINS feature was installed." "WARNING"
        return
    }

    # Ensure WINS starts automatically
    Set-Service -Name WINS -StartupType Automatic
    Start-Service -Name WINS

    Write-Log "WINS server configured and running." "SUCCESS"
}

# ============================================================
# STEP 6 — CONFIGURE FILE SERVER
# ============================================================

function Configure-FileServer {
    Show-Progress "Configuring File Server" 7 8

    # Create the shared folder if it doesn't exist
    if (-not (Test-Path $Config.SharePath)) {
        New-Item -ItemType Directory -Path $Config.SharePath | Out-Null
        Write-Log "Created directory: $($Config.SharePath)" "SUCCESS"
    } else {
        Write-Log "Directory already exists: $($Config.SharePath)" "INFO"
    }

    # Create the SMB network share
    $existingShare = Get-SmbShare -Name $Config.ShareName -ErrorAction SilentlyContinue
    if ($existingShare) {
        Write-Log "SMB share '$($Config.ShareName)' already exists." "INFO"
    } else {
        New-SmbShare `
            -Name        $Config.ShareName `
            -Path        $Config.SharePath `
            -Description "DomainForge Enterprise File Share" `
            -FullAccess  "Everyone"

        Write-Log "SMB share created: \\$($Config.DomainName)\$($Config.ShareName)" "SUCCESS"
    }

    # Set NTFS permissions (Authenticated Users = Modify)
    $acl = Get-Acl $Config.SharePath
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        "Authenticated Users",
        "Modify",
        "ContainerInherit,ObjectInherit",
        "None",
        "Allow"
    )
    $acl.SetAccessRule($rule)
    Set-Acl -Path $Config.SharePath -AclObject $acl

    Write-Log "NTFS permissions set on $($Config.SharePath)." "SUCCESS"
    Write-Log "File Server configuration complete." "SUCCESS"
}

# ============================================================
# STEP 7 — VERIFICATION
# ============================================================

function Invoke-Verification {
    Show-Progress "Verifying installation" 8 8

    Write-Log "--- VERIFICATION REPORT ---" "INFO"

    $checks = @(
        @{ Name = "AD-Domain-Services"; Label = "Active Directory" },
        @{ Name = "DNS";                Label = "DNS Server" },
        @{ Name = "DHCP";               Label = "DHCP Server" },
        @{ Name = "WINS";               Label = "WINS Server" },
        @{ Name = "FS-FileServer";      Label = "File Server" }
    )

    $allPassed = $true
    foreach ($check in $checks) {
        $installed = Test-FeatureInstalled $check.Name
        $status = if ($installed) { "PASS" } else { "FAIL"; $allPassed = $false }
        $level  = if ($installed) { "SUCCESS" } else { "ERROR" }
        Write-Log "$($check.Label): $status" $level
    }

    # Check services
    $services = @("ADWS", "DHCPServer", "DNS", "WINS", "LanmanServer")
    foreach ($svc in $services) {
        $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
        if ($s) {
            $status = if ($s.Status -eq "Running") { "RUNNING" } else { "STOPPED"; $allPassed = $false }
            $level  = if ($s.Status -eq "Running") { "SUCCESS" } else { "WARNING" }
            Write-Log "Service $svc: $status" $level
        }
    }

    # Check file share
    $share = Get-SmbShare -Name $Config.ShareName -ErrorAction SilentlyContinue
    if ($share) {
        Write-Log "SMB Share '$($Config.ShareName)': ACTIVE at $($share.Path)" "SUCCESS"
    } else {
        Write-Log "SMB Share '$($Config.ShareName)': NOT FOUND" "ERROR"
        $allPassed = $false
    }

    if ($allPassed) {
        Write-Log "ALL CHECKS PASSED. Setup complete!" "SUCCESS"
    } else {
        Write-Log "Some checks failed. Review log: $($Config.LogFile)" "WARNING"
    }

    Write-Log "--- END VERIFICATION ---" "INFO"
}

# ============================================================
# MAIN EXECUTION
# ============================================================

function Main {
    # Create log file
    if (-not (Test-Path (Split-Path $Config.LogFile))) {
        New-Item -ItemType Directory -Path (Split-Path $Config.LogFile) -Force | Out-Null
    }
    New-Item -ItemType File -Path $Config.LogFile -Force | Out-Null

    Write-Log "============================================" "INFO"
    Write-Log "  DomainForge SIMPLE - Starting Setup" "INFO"
    Write-Log "  Domain: $($Config.DomainName)" "INFO"
    Write-Log "  Started: $(Get-Date)" "INFO"
    Write-Log "============================================" "INFO"

    try {
        Invoke-PreFlightChecks
        Install-RequiredFeatures
        Install-ActiveDirectory     # <-- REBOOTS after this on first run

        # Steps below run on the SECOND run (after reboot)
        Configure-DHCP
        Configure-DNS
        Configure-WINS
        Configure-FileServer
        Invoke-Verification
    }
    catch {
        Write-Log "FATAL ERROR: $_" "ERROR"
        Write-Log "Stack trace: $($_.ScriptStackTrace)" "ERROR"
        Write-Log "Check log file: $($Config.LogFile)" "ERROR"
        exit 1
    }

    Write-Log "============================================" "INFO"
    Write-Log "  DomainForge SIMPLE - Setup Complete!" "INFO"
    Write-Log "  Log saved to: $($Config.LogFile)" "INFO"
    Write-Log "============================================" "INFO"
}

# Run it
Main
