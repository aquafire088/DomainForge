#Requires -RunAsAdministrator
<#
    DomainForge - Windows Server Infrastructure Setup
    Run this ON the Azure VM (not locally) after RDP in.
    Sets up: Active Directory, DNS, DHCP, WINS, File Server
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Config = @{
    DomainName       = "DOMLABO.LOCAL"
    DomainNetBIOS    = "DOMLABO"
    SafeModePassword = "P@ssw0rd!SafeMode2024"
    ServerIP         = "192.168.1.10"
    SubnetMask       = "255.255.255.0"
    DefaultGateway   = "192.168.1.1"
    DHCPScopeStart   = "192.168.1.100"
    DHCPScopeEnd     = "192.168.1.254"
    DHCPSubnet       = "192.168.1.0"
    DHCPScopeName    = "DOMLABO-LAN"
    DNSServer        = "192.168.1.10"
    SharePath        = "C:\FileShare"
    ShareName        = "FileShare"
    LogFile          = "C:\DomainForge-Setup.log"
}

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] [$Level] $Message"
    Add-Content -Path $Config.LogFile -Value $line
    switch ($Level) {
        "INFO"    { Write-Host $line -ForegroundColor Cyan }
        "SUCCESS" { Write-Host $line -ForegroundColor Green }
        "WARNING" { Write-Host $line -ForegroundColor Yellow }
        "ERROR"   { Write-Host $line -ForegroundColor Red }
    }
}

function Test-FeatureInstalled { param([string]$Name)
    return ((Get-WindowsFeature -Name $Name).InstallState -eq "Installed")
}

function Show-Progress { param([string]$Step, [int]$N, [int]$Total)
    Write-Progress -Activity "DomainForge Setup" -Status "Step $N/$Total : $Step" -PercentComplete ([math]::Round($N/$Total*100))
    Write-Log "=== STEP $N/$Total : $Step ==="
}

# ── Pre-flight ───────────────────────────────────────────────────────
function Invoke-PreFlightChecks {
    Show-Progress "Pre-flight checks" 1 8
    $os    = Get-CimInstance Win32_OperatingSystem
    $freeG = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
    if ($freeG -lt 10) { Write-Log "Low disk: ${freeG}GB free. Need 10GB+." "WARNING" }
    Write-Log "OS: $($os.Caption) | Free disk: ${freeG}GB" "SUCCESS"
}

# ── Features ─────────────────────────────────────────────────────────
function Install-RequiredFeatures {
    Show-Progress "Installing Windows Features" 2 8
    $features = @("AD-Domain-Services","DNS","DHCP","WINS","FS-FileServer","RSAT-AD-Tools","RSAT-DNS-Server","RSAT-DHCP")
    foreach ($f in $features) {
        if (Test-FeatureInstalled $f) { Write-Log "Already installed: $f" }
        else {
            Install-WindowsFeature -Name $f -IncludeManagementTools -IncludeAllSubFeature | Out-Null
            Write-Log "Installed: $f" "SUCCESS"
        }
    }
}

# ── Active Directory ─────────────────────────────────────────────────
function Install-ActiveDirectory {
    Show-Progress "Active Directory Domain Controller" 3 8
    $role = (Get-CimInstance Win32_ComputerSystem).DomainRole
    if ($role -ge 4) { Write-Log "Already a Domain Controller. Skipping." "WARNING"; return }
    Write-Log "Promoting to DC for $($Config.DomainName)... Server will REBOOT." "WARNING"
    $pwd = ConvertTo-SecureString $Config.SafeModePassword -AsPlainText -Force
    Install-ADDSForest `
        -DomainName                    $Config.DomainName `
        -DomainNetbiosName             $Config.DomainNetBIOS `
        -SafeModeAdministratorPassword $pwd `
        -InstallDns `
        -Force `
        -NoRebootOnCompletion:$false
}

# ── DHCP ─────────────────────────────────────────────────────────────
function Configure-DHCP {
    Show-Progress "DHCP Server" 4 8
    try { Add-DhcpServerInDC -DnsName $Config.DomainName -IPAddress $Config.ServerIP; Write-Log "DHCP authorized in AD." "SUCCESS" }
    catch { Write-Log "DHCP already authorized: $_" "WARNING" }

    if (-not (Get-DhcpServerv4Scope -ErrorAction SilentlyContinue | Where-Object { $_.ScopeId -eq $Config.DHCPSubnet })) {
        Add-DhcpServerv4Scope -Name $Config.DHCPScopeName -StartRange $Config.DHCPScopeStart -EndRange $Config.DHCPScopeEnd -SubnetMask $Config.SubnetMask -State Active
        Write-Log "DHCP scope created: $($Config.DHCPScopeStart)-$($Config.DHCPScopeEnd)" "SUCCESS"
    }
    Set-DhcpServerv4OptionValue -ScopeId $Config.DHCPSubnet -Router $Config.DefaultGateway -DnsServer $Config.DNSServer -DnsDomain $Config.DomainName
    Restart-Service DHCPServer -Force
    Write-Log "DHCP configured." "SUCCESS"
}

# ── DNS ──────────────────────────────────────────────────────────────
function Configure-DNS {
    Show-Progress "DNS Server" 5 8
    if (-not (Get-DnsServerZone -Name $Config.DomainName -ErrorAction SilentlyContinue)) {
        Add-DnsServerPrimaryZone -Name $Config.DomainName -ReplicationScope Domain
    }
    if ((Get-DnsServerForwarder -ErrorAction SilentlyContinue).IPAddress -notcontains "8.8.8.8") {
        Add-DnsServerForwarder -IPAddress "8.8.8.8","8.8.4.4"
        Write-Log "DNS forwarders added: 8.8.8.8, 8.8.4.4" "SUCCESS"
    }
    if (-not (Get-DnsServerZone -Name "1.168.192.in-addr.arpa" -ErrorAction SilentlyContinue)) {
        Add-DnsServerPrimaryZone -NetworkId "192.168.1.0/24" -ReplicationScope Domain
        Write-Log "Reverse DNS zone created." "SUCCESS"
    }
    Write-Log "DNS configured." "SUCCESS"
}

# ── WINS ─────────────────────────────────────────────────────────────
function Configure-WINS {
    Show-Progress "WINS Server" 6 8
    $svc = Get-Service -Name WINS -ErrorAction SilentlyContinue
    if (-not $svc) { Write-Log "WINS service not found." "WARNING"; return }
    Set-Service -Name WINS -StartupType Automatic
    Start-Service -Name WINS
    Write-Log "WINS running." "SUCCESS"
}

# ── File Server ──────────────────────────────────────────────────────
function Configure-FileServer {
    Show-Progress "File Server" 7 8
    if (-not (Test-Path $Config.SharePath)) { New-Item -ItemType Directory -Path $Config.SharePath | Out-Null }
    if (-not (Get-SmbShare -Name $Config.ShareName -ErrorAction SilentlyContinue)) {
        New-SmbShare -Name $Config.ShareName -Path $Config.SharePath -Description "DomainForge File Share" -FullAccess "Everyone"
        Write-Log "SMB share created: \\$($Config.DomainName)\$($Config.ShareName)" "SUCCESS"
    }
    $acl  = Get-Acl $Config.SharePath
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule("Authenticated Users","Modify","ContainerInherit,ObjectInherit","None","Allow")
    $acl.SetAccessRule($rule)
    Set-Acl -Path $Config.SharePath -AclObject $acl
    Write-Log "File Server configured." "SUCCESS"
}

# ── Verification ─────────────────────────────────────────────────────
function Invoke-Verification {
    Show-Progress "Verification" 8 8
    Write-Log "--- VERIFICATION REPORT ---"
    $ok = $true
    foreach ($f in @("AD-Domain-Services","DNS","DHCP","WINS","FS-FileServer")) {
        $pass = Test-FeatureInstalled $f
        if (-not $pass) { $ok = $false }
        Write-Log "$f : $(if ($pass) { 'PASS' } else { 'FAIL' })" (if ($pass) { "SUCCESS" } else { "ERROR" })
    }
    foreach ($s in @("ADWS","DHCPServer","DNS","WINS","LanmanServer")) {
        $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
        if ($svc) {
            $running = ($svc.Status -eq "Running")
            if (-not $running) { $ok = $false }
            Write-Log "Service $s : $(if ($running) { 'RUNNING' } else { 'STOPPED' })" (if ($running) { "SUCCESS" } else { "WARNING" })
        }
    }
    $share = Get-SmbShare -Name $Config.ShareName -ErrorAction SilentlyContinue
    if ($share) { Write-Log "SMB Share '$($Config.ShareName)': ACTIVE" "SUCCESS" }
    else         { Write-Log "SMB Share '$($Config.ShareName)': NOT FOUND" "ERROR"; $ok = $false }

    if ($ok) { Write-Log "ALL CHECKS PASSED. Setup complete!" "SUCCESS" }
    else      { Write-Log "Some checks failed. Review: $($Config.LogFile)" "WARNING" }
}

# ── Main ─────────────────────────────────────────────────────────────
New-Item -ItemType File -Path $Config.LogFile -Force | Out-Null
Write-Log "DomainForge Setup starting. Domain: $($Config.DomainName)"

try {
    Invoke-PreFlightChecks
    Install-RequiredFeatures
    Install-ActiveDirectory     # reboots on first run

    Configure-DHCP
    Configure-DNS
    Configure-WINS
    Configure-FileServer
    Invoke-Verification
} catch {
    Write-Log "FATAL: $_ | $($_.ScriptStackTrace)" "ERROR"
    exit 1
}

Write-Log "Setup complete! Log: $($Config.LogFile)" "SUCCESS"
