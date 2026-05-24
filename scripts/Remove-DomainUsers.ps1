#Requires -RunAsAdministrator
# DomainForge - Delete all domain users except built-in accounts
# Run ON the Domain Controller (DOMLABO.LOCAL)

Import-Module ActiveDirectory -ErrorAction SilentlyContinue

$BuiltIn = @("Administrator", "Guest", "krbtgt")

$users = Get-ADUser -Filter * -Properties DisplayName, Department |
         Where-Object { $BuiltIn -notcontains $_.SamAccountName }

if (-not $users) {
    Write-Host "No custom users found. Nothing to delete."
    exit 0
}

Write-Host ""
Write-Host "Users to be deleted:" -ForegroundColor Yellow
foreach ($u in $users) {
    Write-Host ("  - {0,-15} {1}" -f $u.SamAccountName, $u.DisplayName)
}
Write-Host ""

foreach ($u in $users) {
    try {
        Remove-ADUser -Identity $u.SamAccountName -Confirm:$false
        Write-Host "DELETED: $($u.SamAccountName) ($($u.DisplayName))" -ForegroundColor Green
    } catch {
        Write-Host "ERROR deleting $($u.SamAccountName): $_" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "=== Done. All custom users removed. ==="
