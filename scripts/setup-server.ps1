#Requires -RunAsAdministrator
<#
    DomainForge - Full Server Setup
    Run ON the Azure VM after RDP in.
    Order: Static IP -> Features + .NET 3.5 -> AD/DC -> DNS -> DHCP -> WINS -> FileServer

    On first run: reboots after AD promotion.
    On second run (after reboot): continues from DHCP onward.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Import-Module ServerManager -ErrorAction SilentlyContinue

# ============================================================
# CONFIGURATION — edit these before running
# ============================================================
$Config = @{
    # --- Network ---
    # Uncomment Set-StaticIP in the MAIN section below to assign a static IP
    NICIndex         = 1                    # NIC 1 = first physical adapter
    StaticIP         = "192.168.1.10"
    PrefixLength     = 24                   # 24 = 255.255.255.0
    DefaultGateway   = "192.168.1.1"
    DNSServer        = "192.168.1.10"       # points to itself after AD install

    # --- Active Directory ---
    DomainName       = "DOMLABO.LOCAL"
    DomainNetBIOS    = "DOMLABO"
    SafeModePassword = "CHANGE_ME"           # set before running (12+ chars, upper+lower+number+symbol)

    # --- DHCP ---
    DHCPScopeStart   = "192.168.1.100"
    DHCPScopeEnd     = "192.168.1.254"
    DHCPSubnet       = "192.168.1.0"
    SubnetMask       = "255.255.255.0"
    DHCPScopeName    = "DOMLABO-LAN"

    # --- File Server ---
    SharePath        = "C:\FileShare"
    ShareName        = "FileShare"

    # --- Logging ---
    LogFile          = "C:\DomainForge-Setup.log"
}

# ============================================================
# HELPERS
# ============================================================

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] [$Level] $Message"
    Add-Content -Path $Config.LogFile -Value $line -ErrorAction SilentlyContinue
    switch ($Level) {
        "INFO"    { Write-Host $line -ForegroundColor Cyan }
        "SUCCESS" { Write-Host $line -ForegroundColor Green }
        "WARNING" { Write-Host $line -ForegroundColor Yellow }
        "ERROR"   { Write-Host $line -ForegroundColor Red }
    }
}

function Show-Step {
    param([string]$Name, [int]$N, [int]$Total)
    Write-Progress -Activity "DomainForge" -Status "Step $N/$Total : $Name" -PercentComplete ([math]::Round($N/$Total*100))
    Write-Log "=== STEP $N/$Total : $Name ===" "INFO"
}

function Test-IsDomainController {
    return ((Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4)
}

# ============================================================
# STEP 1 — SET STATIC IP
# ============================================================

function Set-StaticIP {
    Show-Step "Setting Static IP Address" 1 8

    # Get the first physical NIC (excludes loopback and virtual adapters)
    $nic = Get-NetAdapter | Where-Object {
        $_.Status -eq "Up" -and $_.InterfaceDescription -notmatch "Loopback|Virtual|Hyper-V"
    } | Sort-Object InterfaceIndex | Select-Object -Index ($Config.NICIndex - 1)

    if (-not $nic) {
        Write-Log "No active NIC found at index $($Config.NICIndex). Check NIC settings." "ERROR"
        exit 1
    }

    Write-Log "NIC found: $($nic.Name) ($($nic.InterfaceDescription))" "INFO"

    # Remove existing IP config on this NIC
    $existing = Get-NetIPAddress -InterfaceIndex $nic.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    if ($existing) {
        Remove-NetIPAddress -InterfaceIndex $nic.InterfaceIndex -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue
    }

    # Remove existing default gateway
    Remove-NetRoute -InterfaceIndex $nic.InterfaceIndex -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue

    # Set static IP
    New-NetIPAddress `
        -InterfaceIndex  $nic.InterfaceIndex `
        -IPAddress       $Config.StaticIP `
        -PrefixLength    $Config.PrefixLength `
        -DefaultGateway  $Config.DefaultGateway | Out-Null

    # Set DNS to itself (required for AD)
    Set-DnsClientServerAddress `
        -InterfaceIndex $nic.InterfaceIndex `
        -ServerAddresses $Config.DNSServer

    Write-Log "Static IP set: $($Config.StaticIP)/$($Config.PrefixLength) GW=$($Config.DefaultGateway)" "SUCCESS"
}

# ============================================================
# STEP 2 — INSTALL WINDOWS FEATURES + .NET 3.5
# ============================================================

function Install-Features {
    Show-Step "Installing Windows Features and .NET Framework 3.5" 2 8

    $features = @(
        "AD-Domain-Services",
        "DNS",
        "DHCP",
        "WINS",
        "FS-FileServer",
        "RSAT-AD-Tools",
        "RSAT-DNS-Server",
        "RSAT-DHCP"
    )

    foreach ($f in $features) {
        $state = (Get-WindowsFeature -Name $f).InstallState
        if ($state -eq "Installed") {
            Write-Log "Already installed: $f" "INFO"
        } else {
            Write-Log "Installing: $f" "INFO"
            Install-WindowsFeature -Name $f -IncludeManagementTools -IncludeAllSubFeature | Out-Null
            Write-Log "Done: $f" "SUCCESS"
        }
    }

    # .NET Framework 3.5 (needed by many enterprise apps and SQL)
    $dotnet = Get-WindowsFeature -Name "NET-Framework-Core"
    if ($dotnet.InstallState -eq "Installed") {
        Write-Log ".NET Framework 3.5 already installed." "INFO"
    } else {
        Write-Log "Installing .NET Framework 3.5..." "INFO"
        Install-WindowsFeature -Name "NET-Framework-Core" | Out-Null
        Write-Log ".NET Framework 3.5 installed." "SUCCESS"
    }

    Write-Log "All features installed." "SUCCESS"
}

# ============================================================
# STEP 3 — ACTIVE DIRECTORY (reboots on first run)
# ============================================================

function Install-ActiveDirectory {
    Show-Step "Promoting to Domain Controller" 3 8

    if (Test-IsDomainController) {
        Write-Log "Already a Domain Controller. Skipping." "WARNING"
        return
    }

    Write-Log "Promoting to DC for $($Config.DomainName)..." "INFO"
    Write-Log "Server will REBOOT automatically. Re-run this script after reboot." "WARNING"

    $safePwd = ConvertTo-SecureString $Config.SafeModePassword -AsPlainText -Force

    Install-ADDSForest `
        -DomainName                    $Config.DomainName `
        -DomainNetbiosName             $Config.DomainNetBIOS `
        -SafeModeAdministratorPassword $safePwd `
        -InstallDns `
        -Force `
        -NoRebootOnCompletion:$false
}

# ============================================================
# STEP 4 — DHCP
# ============================================================

function Configure-DHCP {
    Show-Step "Configuring DHCP Server" 4 8

    # Use actual server IP (not config IP) when static IP step was skipped
    $serverIP = if ($Config.FixStaticIP) {
        $Config.StaticIP
    } else {
        (Get-NetIPAddress -AddressFamily IPv4 |
         Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.*" } |
         Select-Object -First 1).IPAddress
    }
    Write-Log "Using server IP for DHCP/DNS options: $serverIP" "INFO"

    try {
        Add-DhcpServerInDC -DnsName $Config.DomainName -IPAddress $serverIP
        Write-Log "DHCP server authorized in Active Directory." "SUCCESS"
    } catch {
        Write-Log "DHCP already authorized: $_" "WARNING"
    }

    $scopeExists = Get-DhcpServerv4Scope -ErrorAction SilentlyContinue |
                   Where-Object { $_.ScopeId.ToString() -eq $Config.DHCPSubnet }

    if (-not $scopeExists) {
        Add-DhcpServerv4Scope `
            -Name       $Config.DHCPScopeName `
            -StartRange $Config.DHCPScopeStart `
            -EndRange   $Config.DHCPScopeEnd `
            -SubnetMask $Config.SubnetMask `
            -State      Active
        Write-Log "DHCP scope created: $($Config.DHCPScopeStart) - $($Config.DHCPScopeEnd)" "SUCCESS"
    } else {
        Write-Log "DHCP scope already exists." "INFO"
    }

    Set-DhcpServerv4OptionValue `
        -ScopeId   $Config.DHCPSubnet `
        -Router    $Config.DefaultGateway `
        -DnsServer $serverIP `
        -DnsDomain $Config.DomainName

    Restart-Service DHCPServer -Force
    Write-Log "DHCP configured." "SUCCESS"
}

# ============================================================
# STEP 5 — DNS
# ============================================================

function Configure-DNS {
    Show-Step "Configuring DNS Server" 5 8

    if (-not (Get-DnsServerZone -Name $Config.DomainName -ErrorAction SilentlyContinue)) {
        Add-DnsServerPrimaryZone -Name $Config.DomainName -ReplicationScope Domain
        Write-Log "DNS zone created: $($Config.DomainName)" "SUCCESS"
    } else {
        Write-Log "DNS zone already exists." "INFO"
    }

    $fwds = Get-DnsServerForwarder -ErrorAction SilentlyContinue
    if ($fwds.IPAddress -notcontains "8.8.8.8") {
        Add-DnsServerForwarder -IPAddress "8.8.8.8", "8.8.4.4"
        Write-Log "DNS forwarders added: 8.8.8.8, 8.8.4.4" "SUCCESS"
    }

    if (-not (Get-DnsServerZone -Name "1.168.192.in-addr.arpa" -ErrorAction SilentlyContinue)) {
        Add-DnsServerPrimaryZone -NetworkId "192.168.1.0/24" -ReplicationScope Domain
        Write-Log "Reverse DNS zone created." "SUCCESS"
    }

    Write-Log "DNS configured." "SUCCESS"
}

# ============================================================
# STEP 6 — WINS
# ============================================================

function Configure-WINS {
    Show-Step "Configuring WINS Server" 6 8

    $svc = Get-Service -Name WINS -ErrorAction SilentlyContinue
    if (-not $svc) { Write-Log "WINS service not found - check WINS feature installed." "WARNING"; return }

    Set-Service  -Name WINS -StartupType Automatic
    Start-Service -Name WINS
    Write-Log "WINS running." "SUCCESS"
}

# ============================================================
# STEP 7 — FILE SERVER
# ============================================================

function Configure-FileServer {
    Show-Step "Configuring File Server" 7 8

    if (-not (Test-Path $Config.SharePath)) {
        New-Item -ItemType Directory -Path $Config.SharePath | Out-Null
    }

    if (-not (Get-SmbShare -Name $Config.ShareName -ErrorAction SilentlyContinue)) {
        New-SmbShare -Name $Config.ShareName -Path $Config.SharePath -FullAccess "Everyone"
        Write-Log "Share created: \\$($Config.DomainName)\$($Config.ShareName)" "SUCCESS"
    } else {
        Write-Log "Share already exists." "INFO"
    }

    $acl  = Get-Acl $Config.SharePath
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        "Authenticated Users", "Modify", "ContainerInherit,ObjectInherit", "None", "Allow"
    )
    $acl.SetAccessRule($rule)
    Set-Acl -Path $Config.SharePath -AclObject $acl
    Write-Log "File Server configured." "SUCCESS"
}

# ============================================================
# STEP 8 — VERIFICATION
# ============================================================

function Invoke-Verification {
    Show-Step "Verification" 8 8

    Write-Log "--- VERIFICATION REPORT ---" "INFO"

    $results = @(
        @{ Name = "AD-Domain-Services"; Label = "Active Directory" },
        @{ Name = "DNS";                Label = "DNS Server" },
        @{ Name = "DHCP";               Label = "DHCP Server" },
        @{ Name = "WINS";               Label = "WINS Server" },
        @{ Name = "FS-FileServer";      Label = "File Server" },
        @{ Name = "NET-Framework-Core"; Label = ".NET Framework 3.5" }
    )

    $allOk = $true
    foreach ($r in $results) {
        $ok  = ((Get-WindowsFeature -Name $r.Name).InstallState -eq "Installed")
        if (-not $ok) { $allOk = $false }
        Write-Log "$($r.Label): $(if ($ok) { 'PASS' } else { 'FAIL' })" (if ($ok) { "SUCCESS" } else { "ERROR" })
    }

    # Verify static IP
    $ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
          Where-Object { $_.IPAddress -eq $Config.StaticIP }
    if ($ip) { Write-Log "Static IP $($Config.StaticIP): CONFIRMED" "SUCCESS" }
    else      { Write-Log "Static IP $($Config.StaticIP): NOT FOUND" "ERROR"; $allOk = $false }

    if ($allOk) { Write-Log "ALL CHECKS PASSED." "SUCCESS" }
    else         { Write-Log "Some checks failed. Review: $($Config.LogFile)" "WARNING" }

    Write-Log "--- END REPORT ---" "INFO"
}

# ============================================================
# MAIN
# ============================================================

New-Item -ItemType File -Path $Config.LogFile -Force -ErrorAction SilentlyContinue | Out-Null
Write-Log "DomainForge Server Setup starting. Domain: $($Config.DomainName)" "INFO"

try {
    # Set-StaticIP    # uncomment this line when you need to fix the IP on a new server
    Install-Features
    Install-ActiveDirectory      # reboots here on first run

    # Second run continues here (DC role detected, AD step skipped)
    Configure-DHCP
    Configure-DNS
    Configure-WINS
    Configure-FileServer
    Invoke-Verification

    Write-Log "Setup complete! Log: $($Config.LogFile)" "SUCCESS"
} catch {
    Write-Log "FATAL ERROR: $_ | $($_.ScriptStackTrace)" "ERROR"
    exit 1
}
