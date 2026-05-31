#Requires -RunAsAdministrator
<#
    DomainForge - SQL Server 2019 Express Setup
    Downloads and installs SQL Server 2019 Express silently.
    Creates lab databases and configures firewall + services.
    Run ON the Domain Controller (or any member server).
#>

# ============================================================
# CONFIGURATION - edit before running
# ============================================================

$SAPassword   = "CHANGE_ME"           # SA password (12+ chars, upper+lower+number+symbol)
$InstanceName = "MSSQLSERVER"         # MSSQLSERVER = default instance (connect as localhost)
$Databases    = @("Prolab","Dblog")   # databases to create
$SQLPort      = 1433

$TempDir  = "C:\Temp\SQL"
$MediaDir = "$TempDir\Media"
$LogFile  = "C:\DomainForge-SQL.log"

# ============================================================

$ErrorActionPreference = "Stop"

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

New-Item -ItemType Directory -Path $TempDir  -Force | Out-Null
New-Item -ItemType Directory -Path $MediaDir -Force | Out-Null
New-Item -ItemType File      -Path $LogFile  -Force | Out-Null

Write-Host ""
Write-Host "================================================" -ForegroundColor Cyan
Write-Host "  DomainForge - SQL Server 2019 Express Setup"  -ForegroundColor Cyan
Write-Host "================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================
# STEP 1/4 - DOWNLOAD SQL SERVER 2019 EXPRESS
# ============================================================

Write-Host ""
Write-Host "=== Step 1/4 : Downloading SQL Server 2019 Express ===" -ForegroundColor Magenta

$sqlExe = Get-ChildItem -Path $MediaDir -Filter "SQLEXPR*.exe" -ErrorAction SilentlyContinue | Select-Object -First 1

if ($sqlExe) {
    Write-Log "Full installer already downloaded: $($sqlExe.Name) - skipping download." "WARNING"
} else {
    $webInstallerUrl = "https://go.microsoft.com/fwlink/p/?linkid=866658"
    $webInstaller    = "$TempDir\SQL2019-SSEI-Expr.exe"

    Write-Log "Downloading SQL Server 2019 Express web installer..."
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $webInstallerUrl -OutFile $webInstaller -UseBasicParsing
    Write-Log "Web installer downloaded." "SUCCESS"

    Write-Log "Downloading full SQL Server 2019 Express package (may take several minutes)..."
    $proc = Start-Process -FilePath $webInstaller `
        -ArgumentList "/ACTION=Download /LANGUAGE=en-US /MEDIATYPE=Core /MEDIAPATH=`"$MediaDir`" /QUIET" `
        -Wait -PassThru
    if ($proc.ExitCode -ne 0) {
        Write-Log "Media download failed (exit code $($proc.ExitCode))." "ERROR"
        exit 1
    }

    $sqlExe = Get-ChildItem -Path $MediaDir -Filter "SQLEXPR*.exe" | Select-Object -First 1
    if (-not $sqlExe) {
        Write-Log "Installer not found in $MediaDir after download." "ERROR"
        exit 1
    }
    Write-Log "Full installer ready: $($sqlExe.Name)" "SUCCESS"
}

# ============================================================
# STEP 2/4 - INSTALL SQL SERVER
# ============================================================

Write-Host ""
Write-Host "=== Step 2/4 : Installing SQL Server 2019 Express ===" -ForegroundColor Magenta

$sqlService = Get-Service -Name $InstanceName -ErrorAction SilentlyContinue
if ($sqlService) {
    Write-Log "SQL Server service '$InstanceName' already exists - skipping installation." "WARNING"
} else {
    Write-Log "Installing SQL Server 2019 Express (this takes 10-15 minutes)..." "INFO"

    $installArgs = @(
        "/Q",
        "/IACCEPTSQLSERVERLICENSETERMS",
        "/ACTION=Install",
        "/FEATURES=SQLENGINE",
        "/INSTANCENAME=$InstanceName",
        "/SQLSYSADMINACCOUNTS=BUILTIN\Administrators",
        "/SECURITYMODE=SQL",
        "/SAPWD=$SAPassword",
        "/TCPENABLED=1",
        "/SQLSVCSTARTUPTYPE=Automatic",
        "/BROWSERSVCSTARTUPTYPE=Automatic",
        "/UPDATEENABLED=False"
    )

    $proc = Start-Process -FilePath $sqlExe.FullName -ArgumentList $installArgs -Wait -PassThru

    # 0 = success, 3010 = success + reboot pending
    if ($proc.ExitCode -notin @(0, 3010)) {
        Write-Log "SQL Server installation failed (exit code $($proc.ExitCode))." "ERROR"
        Write-Log "Check Windows Event Log > Application for details." "ERROR"
        exit 1
    }
    Write-Log "SQL Server 2019 Express installed successfully." "SUCCESS"
    if ($proc.ExitCode -eq 3010) {
        Write-Log "A reboot is recommended (exit code 3010) but not required for basic use." "WARNING"
    }
}

# ============================================================
# STEP 3/4 - CONFIGURE SERVICES + FIREWALL
# ============================================================

Write-Host ""
Write-Host "=== Step 3/4 : Configuring Services and Firewall ===" -ForegroundColor Magenta

foreach ($svcName in @($InstanceName, "SQLBrowser")) {
    $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
    if ($svc) {
        Set-Service  -Name $svcName -StartupType Automatic -ErrorAction SilentlyContinue
        if ($svc.Status -ne "Running") {
            Start-Service -Name $svcName -ErrorAction SilentlyContinue
        }
        Write-Log "Service configured: $svcName" "SUCCESS"
    }
}

# Firewall - SQL Server TCP 1433
if (-not (Get-NetFirewallRule -DisplayName "SQL Server TCP $SQLPort" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule `
        -DisplayName "SQL Server TCP $SQLPort" `
        -Direction   Inbound `
        -Protocol    TCP `
        -LocalPort   $SQLPort `
        -Action      Allow | Out-Null
    Write-Log "Firewall rule added: TCP $SQLPort" "SUCCESS"
} else {
    Write-Log "Firewall rule already exists: TCP $SQLPort" "INFO"
}

# Firewall - SQL Browser UDP 1434
if (-not (Get-NetFirewallRule -DisplayName "SQL Server Browser UDP 1434" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule `
        -DisplayName "SQL Server Browser UDP 1434" `
        -Direction   Inbound `
        -Protocol    UDP `
        -LocalPort   1434 `
        -Action      Allow | Out-Null
    Write-Log "Firewall rule added: UDP 1434 (SQL Browser)" "SUCCESS"
}

# Wait for SQL Server to be ready (up to 60 seconds)
Write-Log "Waiting for SQL Server to respond..."
$sqlReady = $false
for ($i = 0; $i -lt 12; $i++) {
    $result = sqlcmd -S "localhost" -Q "SELECT 1" 2>$null
    if ($LASTEXITCODE -eq 0) { $sqlReady = $true; break }
    Start-Sleep -Seconds 5
}
if ($sqlReady) { Write-Log "SQL Server is responding on localhost." "SUCCESS" }
else           { Write-Log "SQL Server did not respond within 60 seconds - it may still be starting." "WARNING" }

# ============================================================
# STEP 4/4 - CREATE DATABASES
# ============================================================

Write-Host ""
Write-Host "=== Step 4/4 : Creating Lab Databases ===" -ForegroundColor Magenta

foreach ($db in $Databases) {
    $check = sqlcmd -S "localhost" -Q "SET NOCOUNT ON; SELECT name FROM sys.databases WHERE name='$db'" -h -1 2>$null
    if ($check -match $db) {
        Write-Log "Database already exists: $db" "WARNING"
    } else {
        sqlcmd -S "localhost" -Q "CREATE DATABASE [$db]" 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Log "Database created: $db" "SUCCESS"
        } else {
            Write-Log "Could not create database: $db (SQL Server may still be starting - re-run if needed)" "WARNING"
        }
    }
}

# ============================================================
# REPORT
# ============================================================

Write-Host ""
Write-Host "=============================================" -ForegroundColor Green
Write-Host "  SQL SERVER SETUP COMPLETE"                  -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Edition    : SQL Server 2019 Express"
Write-Host "  Instance   : $InstanceName  (connect as: localhost)"
Write-Host "  Port       : $SQLPort"
Write-Host "  Auth       : Mixed Mode (Windows + SQL)"
Write-Host "  Databases  : $($Databases -join ', ')"
Write-Host ""
Write-Host "  Test connection:" -ForegroundColor Yellow
Write-Host "  sqlcmd -S localhost -U sa -P <password> -Q ""SELECT @@VERSION"""
Write-Host ""
Write-Host "  To install SQL Server Management Studio (SSMS):" -ForegroundColor Yellow
Write-Host "  https://aka.ms/ssmsfullsetup"
Write-Host ""
Write-Log "SQL Server setup complete." "SUCCESS"
