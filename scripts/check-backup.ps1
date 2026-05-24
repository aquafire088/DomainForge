#Requires -RunAsAdministrator
<#
    DomainForge - Backup Diagnostic
    Checks actual DB sizes, what was backed up, and verifies backup integrity.
    Run ON the server.
#>

$SQLInstance = "localhost"      # change if different
$BackupRoot  = "D:\Backups"    # change if different
$Databases   = @("Prolab", "Dblog")

Write-Host ""
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host "  BACKUP DIAGNOSTIC REPORT" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan

# ── 1. Actual database sizes in SQL Server ────────────────────────────────────
Write-Host ""
Write-Host "--- Actual Database Sizes (SQL Server) ---" -ForegroundColor Yellow

$sizeQuery = @"
SELECT
    name AS DatabaseName,
    CAST(SUM(size) * 8.0 / 1024 / 1024 AS DECIMAL(10,2)) AS SizeGB
FROM sys.master_files
GROUP BY name
ORDER BY SizeGB DESC
"@

sqlcmd -S $SQLInstance -Q $sizeQuery -h -1

# ── 2. What is inside the latest backup ZIP ───────────────────────────────────
Write-Host ""
Write-Host "--- Latest Backup ZIP Contents ---" -ForegroundColor Yellow

$latestZip = Get-ChildItem -Path $BackupRoot -Filter "Backup_*.zip" |
             Sort-Object LastWriteTime -Descending |
             Select-Object -First 1

if ($latestZip) {
    Write-Host "  ZIP file : $($latestZip.Name)"
    Write-Host "  ZIP size : $([math]::Round($latestZip.Length / 1GB, 2)) GB"
    Write-Host "  Created  : $($latestZip.LastWriteTime)"
    Write-Host ""

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip     = [System.IO.Compression.ZipFile]::OpenRead($latestZip.FullName)
    $entries = $zip.Entries

    Write-Host ("  {0,-45} {1,10}" -f "File", "Size (MB)") -ForegroundColor DarkGray
    Write-Host ("  " + "-" * 58) -ForegroundColor DarkGray
    foreach ($e in $entries | Sort-Object Length -Descending) {
        $mb = [math]::Round($e.Length / 1MB, 2)
        Write-Host ("  {0,-45} {1,10}" -f $e.Name, $mb)
    }
    $zip.Dispose()

    # Check which databases are missing from the ZIP
    Write-Host ""
    foreach ($db in $Databases) {
        $found = $entries | Where-Object { $_.Name -like "DB_${db}_*.bak" }
        if ($found) {
            $mb = [math]::Round($found.Length / 1MB, 2)
            Write-Host "  [OK] $db backup found ($mb MB)" -ForegroundColor Green
        } else {
            Write-Host "  [MISSING] $db backup NOT found in ZIP" -ForegroundColor Red
        }
    }
} else {
    Write-Host "  No backup ZIP found in $BackupRoot" -ForegroundColor Red
}

# ── 3. Verify backup integrity ────────────────────────────────────────────────
Write-Host ""
Write-Host "--- Backup Integrity Check (RESTORE VERIFYONLY) ---" -ForegroundColor Yellow

$bakFiles = Get-ChildItem -Path $BackupRoot -Filter "*.bak" -Recurse -ErrorAction SilentlyContinue

if (-not $bakFiles) {
    Write-Host "  No .bak files found directly. Checking inside latest ZIP..." -ForegroundColor Yellow

    # Extract to temp for verification
    if ($latestZip) {
        $tempDir = Join-Path $BackupRoot "verify_temp"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        [System.IO.Compression.ZipFile]::ExtractToDirectory($latestZip.FullName, $tempDir)
        $bakFiles = Get-ChildItem -Path $tempDir -Filter "*.bak" -Recurse
    }
}

foreach ($bak in $bakFiles) {
    Write-Host "  Verifying: $($bak.Name)..." -ForegroundColor Cyan
    $verifyQuery = "RESTORE VERIFYONLY FROM DISK = N'$($bak.FullName)'"
    sqlcmd -S $SQLInstance -Q $verifyQuery
}

# Cleanup temp
if (Test-Path (Join-Path $BackupRoot "verify_temp")) {
    Remove-Item (Join-Path $BackupRoot "verify_temp") -Recurse -Force
}

# ── 4. Backup log (last 30 lines) ────────────────────────────────────────────
Write-Host ""
Write-Host "--- Last Backup Log Entries ---" -ForegroundColor Yellow
$logFile = Join-Path $BackupRoot "backup.log"
if (Test-Path $logFile) {
    Get-Content $logFile -Tail 30
} else {
    Write-Host "  Log file not found: $logFile" -ForegroundColor Red
}

Write-Host ""
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host "  END OF DIAGNOSTIC" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan
