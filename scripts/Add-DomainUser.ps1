# Runs LOCALLY. Prompts for user details interactively, then creates users on the VM via az CLI.
# No RDP or copy-paste needed.

$RESOURCE_GROUP = "DomainForge-RG"
$VM_NAME        = "DomainForge-DC01"

$users = [System.Collections.ArrayList]@()

do {
    Write-Host ""
    Write-Host "=== New Domain User ===" -ForegroundColor Cyan
    Write-Host ""

    $fn    = Read-Host "  First Name"
    $ln    = Read-Host "  Last Name"
    $sug   = ($fn.Substring(0, 1).ToLower() + $ln.ToLower()) -replace '[^a-z0-9]', ''
    $uIn   = Read-Host "  Username [$sug]"
    $un    = if ($uIn -eq "") { $sug } else { $uIn.ToLower() }

    Write-Host "  Departments: IT, HR, Finance, Management, Service Accounts" -ForegroundColor DarkGray
    $dept  = Read-Host "  Department"
    $title = Read-Host "  Job Title"

    Write-Host "  Groups: Domain Admins, Domain Users (blank = Domain Users)" -ForegroundColor DarkGray
    $grpIn = Read-Host "  Group"
    $grp   = if ($grpIn -eq "") { "Domain Users" } else { $grpIn }

    [void]$users.Add(@{
        FirstName  = $fn
        LastName   = $ln
        Username   = $un
        Department = $dept
        JobTitle   = $title
        Group      = $grp
    })

    Write-Host ""
    $more = Read-Host "  Add another user? (Y/N)"

} while ($more -match "^[Yy]")

# Show summary
Write-Host ""
Write-Host "  Users to create:" -ForegroundColor Yellow
foreach ($u in $users) {
    Write-Host ("    - {0,-12} {1,-22} {2,-15} {3}" -f $u.Username, "$($u.FirstName) $($u.LastName)", $u.Department, $u.Group)
}
Write-Host ""

# Build dynamic user array block (local expansion needed here)
$userLines = $users | ForEach-Object {
    "    @{ FirstName='$($_.FirstName)'; LastName='$($_.LastName)'; Username='$($_.Username)'; Department='$($_.Department)'; JobTitle='$($_.JobTitle)'; Group='$($_.Group)' }"
}
$userBlock = $userLines -join ",`n"

# Static parts of the remote script — single-quoted here-strings, no local variable expansion
$part1 = @'
Import-Module ActiveDirectory -ErrorAction SilentlyContinue

$Domain   = "DOMLABO.LOCAL"
$DomainDN = "DC=DOMLABO,DC=LOCAL"

$Users = @(
'@

$part2 = @'
)

foreach ($u in $Users) {
    $displayName = "$($u.FirstName) $($u.LastName)"
    $upn         = "$($u.Username)@$Domain"
    $ouPath      = "OU=$($u.Department),$DomainDN"

    if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$ouPath'" -ErrorAction SilentlyContinue)) {
        $ouPath = "CN=Users,$DomainDN"
        Write-Host "WARNING: OU '$($u.Department)' not found - using default Users container"
    }

    if (Get-ADUser -Filter "SamAccountName -eq '$($u.Username)'" -ErrorAction SilentlyContinue) {
        Write-Host "WARNING: User already exists: $($u.Username)"
    } else {
        New-ADUser -SamAccountName $u.Username -UserPrincipalName $upn -Name $displayName -GivenName $u.FirstName -Surname $u.LastName -DisplayName $displayName -Department $u.Department -Title $u.JobTitle -AccountPassword $null -PasswordNotRequired $true -ChangePasswordAtLogon $false -Enabled $false -Path $ouPath
        Write-Host "SUCCESS: Created (DISABLED): $($u.Username) ($displayName)"
        Write-Host "  To activate: Set-ADAccountPassword $($u.Username) ; Enable-ADAccount $($u.Username)"

        if ($u.Group) {
            try {
                Add-ADGroupMember -Identity $u.Group -Members $u.Username
                Write-Host "SUCCESS: Added $($u.Username) to group: $($u.Group)"
            } catch {
                Write-Host "WARNING: Could not add to group '$($u.Group)': $_"
            }
        }
    }
}

Write-Host ""
Write-Host "=== User creation complete. ==="
'@

$content = $part1 + "`n" + $userBlock + "`n" + $part2

# Write remote script to a temp file
$tmp = [System.IO.Path]::GetTempFileName() -replace '\.tmp$', '.ps1'
Set-Content -Path $tmp -Value $content -Encoding UTF8

Write-Host ">>> Sending to VM and creating users..." -ForegroundColor Cyan
Write-Host ""

az vm run-command invoke `
    --resource-group $RESOURCE_GROUP `
    --name           $VM_NAME `
    --command-id     RunPowerShellScript `
    --scripts        "@$tmp" `
    --query          "value[0].message" `
    --output         tsv

Remove-Item $tmp -ErrorAction SilentlyContinue
