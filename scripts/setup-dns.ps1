#Requires -RunAsAdministrator
<#
    DomainForge - Full DNS Configuration
    Run ON the Domain Controller (DOMLABO.LOCAL)
    Configures zones, records, forwarders, security, scavenging, and logging.
#>

# ============================================================
# CONFIGURATION - edit these before running
# ============================================================

$ServerIP      = "192.168.1.10"        # your server static IP
$SubnetID      = "192.168.1.0"         # your network address
$SubnetCIDR    = "192.168.1.0/24"      # your subnet in CIDR notation
$DomainName    = "DOMLABO.LOCAL"        # your domain name
$ServerName    = "DForgeDC01"          # your server hostname

# Forwarders - public DNS servers used when domain cannot resolve
$Forwarders    = @("8.8.8.8", "8.8.4.4", "192.168.1.1")

# Extra DNS records to create (add/remove as needed)
$AliasRecords  = @(
    @{ Name = "fileserver"; IP = $ServerIP },   # fileserver.DOMLABO.LOCAL
    @{ Name = "sql";        IP = $ServerIP },   # sql.DOMLABO.LOCAL
    @{ Name = "backup";     IP = $ServerIP },   # backup.DOMLABO.LOCAL
    @{ Name = "lab";        IP = $ServerIP }    # lab.DOMLABO.LOCAL
)

$LogFile       = "C:\DomainForge-DNS.log"

# ============================================================
# HELPER
# ============================================================

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts][$Level] $Message"
    Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue
    switch ($Level) {
        "SUCCESS" { Write-Host $line -ForegroundColor Green }
        "WARNING" { Write-Host $line -ForegroundColor Yellow }
        "ERROR"   { Write-Host $line -ForegroundColor Red }
        default   { Write-Host $line -ForegroundColor Cyan }
    }
}

New-Item -ItemType File -Path $LogFile -Force | Out-Null
Write-Log "DomainForge DNS Setup starting on $DomainName"

# ============================================================
# STEP 1 - VERIFY DNS ROLE
# ============================================================

Write-Host ""
Write-Host "=== Step 1/7 : Verifying DNS Role ===" -ForegroundColor Cyan

$dnsRole = Get-WindowsFeature -Name DNS
if ($dnsRole.InstallState -ne "Installed") {
    Write-Log "DNS role not installed. Installing..." "WARNING"
    Install-WindowsFeature -Name DNS -IncludeManagementTools | Out-Null
    Write-Log "DNS role installed." "SUCCESS"
} else {
    Write-Log "DNS role: already installed." "SUCCESS"
}

# ============================================================
# STEP 2 - FORWARD LOOKUP ZONE
# ============================================================

Write-Host ""
Write-Host "=== Step 2/7 : Forward Lookup Zone ===" -ForegroundColor Cyan

if (Get-DnsServerZone -Name $DomainName -ErrorAction SilentlyContinue) {
    Write-Log "Forward zone already exists: $DomainName" "INFO"
} else {
    Add-DnsServerPrimaryZone -Name $DomainName -ReplicationScope Domain -DynamicUpdate Secure
    Write-Log "Forward zone created: $DomainName" "SUCCESS"
}

# ============================================================
# STEP 3 - REVERSE LOOKUP ZONE
# ============================================================

Write-Host ""
Write-Host "=== Step 3/7 : Reverse Lookup Zone ===" -ForegroundColor Cyan

# Build reverse zone name from subnet (e.g. 192.168.1.0/24 -> 1.168.192.in-addr.arpa)
$octets    = $SubnetID -split '\.'
$reverseZone = "$($octets[2]).$($octets[1]).$($octets[0]).in-addr.arpa"

if (Get-DnsServerZone -Name $reverseZone -ErrorAction SilentlyContinue) {
    Write-Log "Reverse zone already exists: $reverseZone" "INFO"
} else {
    Add-DnsServerPrimaryZone -NetworkId $SubnetCIDR -ReplicationScope Domain -DynamicUpdate Secure
    Write-Log "Reverse zone created: $reverseZone" "SUCCESS"
}

# Add PTR record for the server itself
$lastOctet = ($ServerIP -split '\.')[-1]
if (-not (Get-DnsServerResourceRecord -ZoneName $reverseZone -Name $lastOctet -ErrorAction SilentlyContinue)) {
    Add-DnsServerResourceRecordPtr -ZoneName $reverseZone -Name $lastOctet -PtrDomainName "$ServerName.$DomainName"
    Write-Log "PTR record added: $ServerIP -> $ServerName.$DomainName" "SUCCESS"
} else {
    Write-Log "PTR record already exists for $ServerIP" "INFO"
}

# ============================================================
# STEP 4 - DNS FORWARDERS
# ============================================================

Write-Host ""
Write-Host "=== Step 4/7 : DNS Forwarders ===" -ForegroundColor Cyan

$existingFwds = (Get-DnsServerForwarder).IPAddress.IPAddressToString

foreach ($fwd in $Forwarders) {
    if ($existingFwds -contains $fwd) {
        Write-Log "Forwarder already set: $fwd" "INFO"
    } else {
        Add-DnsServerForwarder -IPAddress $fwd
        Write-Log "Forwarder added: $fwd" "SUCCESS"
    }
}

# ============================================================
# STEP 5 - DNS RECORDS (A + PTR)
# ============================================================

Write-Host ""
Write-Host "=== Step 5/7 : Adding DNS Records ===" -ForegroundColor Cyan

# Server A record
if (-not (Get-DnsServerResourceRecord -ZoneName $DomainName -Name $ServerName -ErrorAction SilentlyContinue)) {
    Add-DnsServerResourceRecordA -ZoneName $DomainName -Name $ServerName -IPv4Address $ServerIP -CreatePtr
    Write-Log "A record: $ServerName.$DomainName -> $ServerIP" "SUCCESS"
} else {
    Write-Log "A record already exists: $ServerName" "INFO"
}

# Alias records
foreach ($rec in $AliasRecords) {
    if (-not (Get-DnsServerResourceRecord -ZoneName $DomainName -Name $rec.Name -ErrorAction SilentlyContinue)) {
        Add-DnsServerResourceRecordA -ZoneName $DomainName -Name $rec.Name -IPv4Address $rec.IP
        Write-Log "A record: $($rec.Name).$DomainName -> $($rec.IP)" "SUCCESS"
    } else {
        Write-Log "A record already exists: $($rec.Name)" "INFO"
    }
}

# ============================================================
# STEP 6 - DNS SECURITY AND PERFORMANCE SETTINGS
# ============================================================

Write-Host ""
Write-Host "=== Step 6/7 : DNS Security and Performance ===" -ForegroundColor Cyan

# Socket pool - protects against DNS spoofing attacks
Set-DnsServerSetting -SocketPoolSize 10000
Write-Log "Socket pool set to 10000 (anti-spoofing)" "SUCCESS"

# Cache locking - prevents cache poisoning (100 = lock for full TTL)
Set-DnsServerCache -LockingPercent 100
Write-Log "Cache locking set to 100% (anti-cache-poisoning)" "SUCCESS"

# Enable Round Robin - distributes load across multiple IPs for same name
Set-DnsServerSetting -RoundRobin $true
Write-Log "Round Robin enabled" "SUCCESS"

# Enable Netmask Ordering - returns closest IP to client first
Set-DnsServerSetting -LocalNetPriority $true
Write-Log "Local Net Priority (netmask ordering) enabled" "SUCCESS"

# DNS Scavenging - auto-removes stale records
Set-DnsServerScavenging `
    -ScavengingState    $true `
    -ScavengingInterval 7.00:00:00 `
    -RefreshInterval    7.00:00:00 `
    -NoRefreshInterval  7.00:00:00
Write-Log "DNS Scavenging enabled (removes stale records every 7 days)" "SUCCESS"

# Enable scavenging on the forward zone
Set-DnsServerZoneAging -ZoneName $DomainName -Aging $true -ScavengeServers $ServerIP
Write-Log "Scavenging enabled on zone: $DomainName" "SUCCESS"

# DNS Audit Logging
$dnsLog = "C:\Windows\System32\dns\dns.log"
Set-DnsServerDiagnostics `
    -Answers              $true `
    -QuestionTransactions $true `
    -SendPackets          $false `
    -ReceivePackets       $false `
    -UdpPackets           $false `
    -TcpPackets           $false `
    -EventLogLevel        4
Write-Log "DNS audit logging configured" "SUCCESS"

# ============================================================
# STEP 7 - VERIFICATION REPORT
# ============================================================

Write-Host ""
Write-Host "=== Step 7/7 : Verification Report ===" -ForegroundColor Cyan
Write-Host ""

# Zones
Write-Host "  DNS Zones:" -ForegroundColor Yellow
Get-DnsServerZone | Where-Object { $_.ZoneType -eq "Primary" } |
    Format-Table ZoneName, ZoneType, DynamicUpdate, ReplicationScope -AutoSize |
    Out-String | Write-Host

# Forwarders
Write-Host "  Forwarders:" -ForegroundColor Yellow
(Get-DnsServerForwarder).IPAddress | ForEach-Object { Write-Host "    -> $_" }

# Records
Write-Host ""
Write-Host "  A Records in $DomainName :" -ForegroundColor Yellow
Get-DnsServerResourceRecord -ZoneName $DomainName -RRType A |
    Format-Table HostName, @{L="IP";E={$_.RecordData.IPv4Address}} -AutoSize |
    Out-String | Write-Host

Write-Host ""
Write-Log "DNS configuration complete. Log: $LogFile" "SUCCESS"
Write-Host ""
Write-Host "=============================================" -ForegroundColor Green
Write-Host "  DNS SETUP COMPLETE" -ForegroundColor Green
Write-Host "  Domain    : $DomainName" -ForegroundColor Green
Write-Host "  Server IP : $ServerIP" -ForegroundColor Green
Write-Host "  Forwarders: $($Forwarders -join ', ')" -ForegroundColor Green
Write-Host "  Scavenging: every 7 days" -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green
