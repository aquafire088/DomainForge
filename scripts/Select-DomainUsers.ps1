# Runs LOCALLY. Fetches user list from VM, lets you pick who to delete.

$RESOURCE_GROUP = "DomainForge-RG"
$VM_NAME        = "DomainForge-DC01"

# ── Step 1: Get user list from VM ────────────────────────────────────────────

Write-Host ""
Write-Host ">>> Fetching users from VM..." -ForegroundColor Cyan

$listScript = @'
Import-Module ActiveDirectory -ErrorAction SilentlyContinue
$BuiltIn = @("Administrator", "Guest", "krbtgt")
Get-ADUser -Filter * -Properties DisplayName, Department |
    Where-Object { $BuiltIn -notcontains $_.SamAccountName } |
    ForEach-Object { "USER:$($_.SamAccountName)|$($_.DisplayName)|$($_.Department)" }
'@

$tmpList = [System.IO.Path]::GetTempFileName() -replace '\.tmp$', '.ps1'
Set-Content -Path $tmpList -Value $listScript -Encoding UTF8

$raw = az vm run-command invoke `
    --resource-group $RESOURCE_GROUP `
    --name           $VM_NAME `
    --command-id     RunPowerShellScript `
    --scripts        "@$tmpList" `
    --query          "value[0].message" `
    --output         tsv

Remove-Item $tmpList -ErrorAction SilentlyContinue

# ── Step 2: Parse output ──────────────────────────────────────────────────────

$lines     = if ($raw -is [array]) { $raw } else { $raw -split "`n" }
$userLines = $lines | Where-Object { $_ -match '^USER:' }

if (-not $userLines) {
    Write-Host "No custom users found on the VM." -ForegroundColor Yellow
    exit 0
}

$userList = @($userLines | ForEach-Object {
    $parts = ($_ -replace '^USER:', '') -split '\|'
    @{ Username = $parts[0].Trim(); DisplayName = $parts[1].Trim(); Department = $parts[2].Trim() }
})

# ── Step 3: Show numbered menu ────────────────────────────────────────────────

Write-Host ""
Write-Host "  Found $($userList.Count) user(s):" -ForegroundColor Yellow
Write-Host ""
for ($i = 0; $i -lt $userList.Count; $i++) {
    $u = $userList[$i]
    Write-Host ("  [{0}] {1,-15} {2,-25} {3}" -f ($i + 1), $u.Username, $u.DisplayName, $u.Department)
}

Write-Host ""
Write-Host "  Enter numbers to delete (e.g. 1,3) or type 'all' to delete everyone:" -ForegroundColor DarkGray
$choice = Read-Host "  Choice"

if ($choice -match '^\s*$') { Write-Host "Cancelled." -ForegroundColor DarkGray; exit 0 }

$toDelete = if ($choice -match '^all$') {
    $userList
} else {
    @($choice -split ',' | ForEach-Object {
        $idx = [int]$_.Trim() - 1
        if ($idx -ge 0 -and $idx -lt $userList.Count) { $userList[$idx] }
    } | Where-Object { $_ })
}

if (-not $toDelete -or $toDelete.Count -eq 0) {
    Write-Host "No valid selection. Cancelled." -ForegroundColor Yellow
    exit 0
}

# ── Step 4: Confirm ───────────────────────────────────────────────────────────

Write-Host ""
Write-Host "  About to delete:" -ForegroundColor Red
foreach ($u in $toDelete) {
    Write-Host "    - $($u.Username)  ($($u.DisplayName))"
}
Write-Host ""
$confirm = Read-Host "  Confirm delete? (Y/N)"
if ($confirm -notmatch '^[Yy]') { Write-Host "Cancelled." -ForegroundColor DarkGray; exit 0 }

# ── Step 5: Build and send deletion script ────────────────────────────────────

$usernameList = ($toDelete | ForEach-Object { "'$($_.Username)'" }) -join ", "

$delPart1 = @'
Import-Module ActiveDirectory -ErrorAction SilentlyContinue
$ToDelete = @(
'@

$delPart2 = @'
)
foreach ($name in $ToDelete) {
    try {
        Remove-ADUser -Identity $name -Confirm:$false
        Write-Host "DELETED: $name"
    } catch {
        Write-Host "ERROR: $name - $_"
    }
}
Write-Host ""
Write-Host "=== Done. ==="
'@

$deleteContent = $delPart1 + "`n    " + $usernameList + "`n" + $delPart2

$tmpDel = [System.IO.Path]::GetTempFileName() -replace '\.tmp$', '.ps1'
Set-Content -Path $tmpDel -Value $deleteContent -Encoding UTF8

Write-Host ""
Write-Host ">>> Deleting selected users on VM..." -ForegroundColor Cyan
Write-Host ""

az vm run-command invoke `
    --resource-group $RESOURCE_GROUP `
    --name           $VM_NAME `
    --command-id     RunPowerShellScript `
    --scripts        "@$tmpDel" `
    --query          "value[0].message" `
    --output         tsv

Remove-Item $tmpDel -ErrorAction SilentlyContinue
