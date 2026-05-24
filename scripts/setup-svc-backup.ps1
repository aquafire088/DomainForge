#Requires -RunAsAdministrator
<#
    DomainForge - Backup Service Account + Nightly Backup Task
    Creates svc_backup in AD, writes backup script to VM, registers scheduled task.
    Run ON the Domain Controller (DOMLABO.LOCAL)
#>

Import-Module ActiveDirectory -ErrorAction SilentlyContinue

# ============================================================
# CONFIGURATION - edit before running
# ============================================================

$SvcPassword = "CHANGE_ME"                 # set a strong password before running (never expires)

# -- What to backup --
$SQLInstance  = "localhost"                # SQL Server instance name
$Databases    = @("Prolab","Dblog")                 # databases to backup - add more: @("LabDB","LabDB2")
$Directories  = @("C:\reports")          # folders to backup - add more as needed

# -- Where to store backups --
$BackupRoots  = @("D:\Backups", "E:\Backup")   # all destinations - ZIP is copied to each one
$KeepDays     = 7                          # delete ZIPs older than N days

# -- Schedule --
$BackupTime   = "02:00"                    # run every night at this time

# ============================================================

$Domain      = "DOMLABO.LOCAL"
$DomainDN    = "DC=DOMLABO,DC=LOCAL"
$ScriptsDir  = "C:\Scripts"
$ScriptPath  = "$ScriptsDir\DomainForge-Backup.ps1"

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    switch ($Level) {
        "SUCCESS" { Write-Host "[$ts][SUCCESS] $Message" -ForegroundColor Green }
        "WARNING" { Write-Host "[$ts][WARNING] $Message" -ForegroundColor Yellow }
        "ERROR"   { Write-Host "[$ts][ERROR]   $Message" -ForegroundColor Red }
        default   { Write-Host "[$ts][INFO]    $Message" -ForegroundColor Cyan }
    }
}

# ============================================================
# STEP 1 - CREATE SERVICE ACCOUNT
# ============================================================

Write-Host ""
Write-Host "=== Step 1/4 : Creating svc_backup Service Account ===" -ForegroundColor Cyan

$ouPath = "OU=Service Accounts,$DomainDN"
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$ouPath'" -ErrorAction SilentlyContinue)) {
    $ouPath = "CN=Users,$DomainDN"
    Write-Log "OU 'Service Accounts' not found - using default Users container" "WARNING"
}

if (Get-ADUser -Filter "SamAccountName -eq 'svc_backup'" -ErrorAction SilentlyContinue) {
    Write-Log "svc_backup already exists - skipping creation" "WARNING"
} else {
    $securePwd = ConvertTo-SecureString $SvcPassword -AsPlainText -Force
    New-ADUser `
        -SamAccountName       "svc_backup" `
        -UserPrincipalName    "svc_backup@$Domain" `
        -Name                 "Backup Service Account" `
        -DisplayName          "Backup Service Account" `
        -Description          "Nightly backup of SQL databases and directories" `
        -Department           "Service Accounts" `
        -Title                "Backup Service" `
        -AccountPassword      $securePwd `
        -PasswordNeverExpires $true `
        -CannotChangePassword $true `
        -Enabled              $true `
        -Path                 $ouPath

    Write-Log "svc_backup created (ENABLED, password never expires)" "SUCCESS"
}

# Add to Backup Operators so it can read all files regardless of permissions
try {
    Add-ADGroupMember -Identity "Backup Operators" -Members "svc_backup"
    Write-Log "Added svc_backup to Backup Operators group" "SUCCESS"
} catch {
    Write-Log "Backup Operators group: $_" "WARNING"
}

# ============================================================
# STEP 2 - WRITE BACKUP SCRIPT TO SERVER
# ============================================================

Write-Host ""
Write-Host "=== Step 2/4 : Writing Backup Script to $ScriptPath ===" -ForegroundColor Cyan

New-Item -ItemType Directory -Path $ScriptsDir -Force | Out-Null

# Build config lines to inject into backup script
$dbArray   = ($Databases   | ForEach-Object { '"' + $_ + '"' }) -join ", "
$dirArray  = ($Directories | ForEach-Object { '"' + $_ + '"' }) -join ", "
$rootArray = ($BackupRoots | ForEach-Object { '"' + $_ + '"' }) -join ", "
$primaryRoot = $BackupRoots[0]

$configBlock = @"
`$Config = @{
    SQLInstance  = "$SQLInstance"
    Databases    = @($dbArray)
    Directories  = @($dirArray)
    BackupRoots  = @($rootArray)
    KeepDays     = $KeepDays
    LogFile      = "$primaryRoot\backup.log"
}
"@

$backupBody = @'

function Write-Log {
    param([string]$Msg, [string]$Level = "INFO")
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts][$Level] $Msg"
    Add-Content -Path $Config.LogFile -Value $line -ErrorAction SilentlyContinue
    Write-Host $line
}

# Create all backup destination folders
foreach ($root in $Config.BackupRoots) {
    New-Item -ItemType Directory -Path $root -Force | Out-Null
}

$primaryRoot = $Config.BackupRoots[0]
$stamp       = Get-Date -Format "yyyy-MM-dd_HHmm"
$workDir     = Join-Path $primaryRoot "temp_$stamp"
$zipName     = "Backup_$stamp.zip"
$zipFile     = Join-Path $primaryRoot $zipName

New-Item -ItemType Directory -Path $workDir -Force | Out-Null

Write-Log "================================================="
Write-Log "Backup started - $stamp"
Write-Log "Destinations: $($Config.BackupRoots -join ' | ')"
Write-Log "================================================="

# -- SQL Server Backup --
$sqlcmd = Get-Command sqlcmd -ErrorAction SilentlyContinue
if ($sqlcmd) {
    foreach ($db in $Config.Databases) {
        $bakFile = Join-Path $workDir "DB_${db}_$stamp.bak"
        Write-Log "Backing up SQL database: $db"
        $sql = "BACKUP DATABASE [$db] TO DISK = N'$bakFile' WITH COMPRESSION, CHECKSUM, STATS = 25"
        sqlcmd -S $Config.SQLInstance -Q $sql
        if ($LASTEXITCODE -eq 0) {
            $sizeMB = [math]::Round((Get-Item $bakFile).Length / 1MB, 2)
            Write-Log "Database backup OK: $db ($sizeMB MB)" "SUCCESS"
        } else {
            Write-Log "Database backup FAILED: $db" "ERROR"
        }
    }
} else {
    Write-Log "sqlcmd not found - skipping SQL backup" "WARNING"
}

# -- Directory Backup --
foreach ($dir in $Config.Directories) {
    if (Test-Path $dir) {
        $dirName = Split-Path $dir -Leaf
        $destDir = Join-Path $workDir "DIR_$dirName"
        Write-Log "Copying directory: $dir"
        Copy-Item -Path $dir -Destination ([string]$destDir) -Recurse -Force
        Write-Log "Directory copy OK: $dirName" "SUCCESS"
    } else {
        Write-Log "Directory not found - skipping: $dir" "WARNING"
    }
}

# -- Compress to ZIP (once, in primary destination) --
Write-Log "Compressing backup to ZIP..."
Compress-Archive -Path "$workDir\*" -DestinationPath ([string]$zipFile) -CompressionLevel Optimal
$zipMB = [math]::Round((Get-Item $zipFile).Length / 1MB, 2)
Write-Log "ZIP created: $zipFile ($zipMB MB)" "SUCCESS"

# -- Cleanup temp folder --
Remove-Item -Path $workDir -Recurse -Force -ErrorAction SilentlyContinue

# -- Copy ZIP to all other destinations --
foreach ($root in $Config.BackupRoots | Select-Object -Skip 1) {
    $dest = Join-Path $root $zipName
    Write-Log "Copying ZIP to: $root"
    Copy-Item -Path ([string]$zipFile) -Destination ([string]$dest) -Force
    Write-Log "Copy OK: $dest" "SUCCESS"
}

# -- Retention: delete old backups from all destinations --
$cutoff = (Get-Date).AddDays(-$Config.KeepDays)
foreach ($root in $Config.BackupRoots) {
    Get-ChildItem -Path $root -Filter "Backup_*.zip" |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object {
            Write-Log "Deleting old backup: $($_.FullName)"
            Remove-Item $_.FullName -Force
        }
}

Write-Log "Backup finished successfully." "SUCCESS"
Write-Log "================================================="
'@

$fullScript = $configBlock + $backupBody
Set-Content -Path $ScriptPath -Value $fullScript -Encoding UTF8
Write-Log "Backup script written: $ScriptPath" "SUCCESS"

# ============================================================
# STEP 3 - ADD SQL SERVER LOGIN
# ============================================================

Write-Host ""
Write-Host "=== Step 3/4 : Configuring SQL Server Login ===" -ForegroundColor Cyan

$sqlcmdPath = Get-Command sqlcmd -ErrorAction SilentlyContinue
if ($sqlcmdPath) {
    $sqlLogin = @"
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = 'DOMLABO\svc_backup')
BEGIN
    CREATE LOGIN [DOMLABO\svc_backup] FROM WINDOWS
    ALTER SERVER ROLE [db_backupoperator] ADD MEMBER [DOMLABO\svc_backup]
    PRINT 'SQL login created for svc_backup'
END
ELSE
    PRINT 'SQL login already exists'
"@
    sqlcmd -S $SQLInstance -Q $sqlLogin
    Write-Log "SQL Server login configured for svc_backup" "SUCCESS"
} else {
    Write-Log "SQL Server not found on this machine - skipping SQL login setup" "WARNING"
}

# ============================================================
# STEP 4 - CREATE SCHEDULED TASK
# ============================================================

Write-Host ""
Write-Host "=== Step 4/4 : Creating Scheduled Task ===" -ForegroundColor Cyan

$action   = New-ScheduledTaskAction `
                -Execute  "powershell.exe" `
                -Argument "-NonInteractive -ExecutionPolicy Bypass -File `"$ScriptPath`""

$trigger  = New-ScheduledTaskTrigger -Daily -At $BackupTime

$settings = New-ScheduledTaskSettingsSet `
                -ExecutionTimeLimit (New-TimeSpan -Hours 3) `
                -RestartCount 2 `
                -RestartInterval (New-TimeSpan -Minutes 10) `
                -StartWhenAvailable

$taskUser = "DOMLABO\svc_backup"

Register-ScheduledTask `
    -TaskName    "DomainForge-NightlyBackup" `
    -Description "Nightly SQL + directory backup - runs as svc_backup" `
    -Action      $action `
    -Trigger     $trigger `
    -Settings    $settings `
    -RunLevel    Highest `
    -User        $taskUser `
    -Password    $SvcPassword `
    -Force | Out-Null

Write-Log "Scheduled task created: runs daily at $BackupTime as svc_backup" "SUCCESS"

# ============================================================
# REPORT
# ============================================================

Write-Host ""
Write-Host "=============================================" -ForegroundColor Green
Write-Host "  BACKUP SETUP COMPLETE" -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Service Account : svc_backup@$Domain"
Write-Host "  Group           : Backup Operators"
Write-Host "  Backup Script   : $ScriptPath"
Write-Host "  Schedule        : Every night at $BackupTime"
Write-Host "  Backup Locations: $($BackupRoots -join ' | ')"
Write-Host "  Retention       : $KeepDays days"
Write-Host "  Databases       : $($Databases -join ', ')"
Write-Host "  Directories     : $($Directories -join ', ')"
Write-Host ""
Write-Host "  To run a backup NOW (for testing):" -ForegroundColor Yellow
Write-Host "  powershell -File $ScriptPath"
Write-Host ""
