#Requires -RunAsAdministrator
<#
    DomainForge - Create AD Users and Set Password Policy
    Run ON the Domain Controller (DOMLABO.LOCAL)
#>

Import-Module ActiveDirectory -ErrorAction SilentlyContinue

# ============================================================
# CONFIGURATION
# ============================================================

$Domain     = "DOMLABO.LOCAL"
$DomainDN   = "DC=DOMLABO,DC=LOCAL"
$LogFile    = "C:\DomainForge-Users.log"

# --- Password Policy ---
$PasswordPolicy = @{
    MinLength         = 8           # minimum password length
    MaxAge            = 90          # days before password expires (0 = never expires)
    MinAge            = 0           # days before user can change password again
    HistoryCount      = 5           # remember last N passwords
    ComplexityEnabled = $true       # require uppercase + lowercase + number + symbol
    LockoutThreshold  = 5           # failed attempts before lockout
    LockoutDuration   = 30          # minutes locked out
    LockoutWindow     = 30          # minutes to count failed attempts
}

# --- Users to Create ---
# Add or remove users from this list
$Users = @(
    @{
        FirstName   = "John"
        LastName    = "Smith"
        Username    = "jsmith"
        Department  = "IT"
        JobTitle    = "IT Administrator"
        Group       = "Domain Admins"        # leave empty "" for standard user
    },
    @{
        FirstName   = "Sara"
        LastName    = "Jones"
        Username    = "sjones"
        Department  = "HR"
        JobTitle    = "HR Manager"
        Group       = "Domain Users"
    },
    @{
        FirstName   = "Mohamed"
        LastName    = "Ali"
        Username    = "mali"
        Department  = "IT"
        JobTitle    = "System Engineer"
        Group       = "Domain Admins"
    }
)

# ============================================================
# HELPER
# ============================================================

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] [$Level] $Message"
    Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue
    switch ($Level) {
        "INFO"    { Write-Host $line -ForegroundColor Cyan }
        "SUCCESS" { Write-Host $line -ForegroundColor Green }
        "WARNING" { Write-Host $line -ForegroundColor Yellow }
        "ERROR"   { Write-Host $line -ForegroundColor Red }
    }
}

# ============================================================
# STEP 1 - SET PASSWORD POLICY
# ============================================================

function Set-PasswordPolicy {
    Write-Host ""
    Write-Host "=== Setting Password Policy ===" -ForegroundColor Cyan

    $maxAge  = if ($PasswordPolicy.MaxAge -eq 0) { [TimeSpan]::Zero } else { [TimeSpan]::FromDays($PasswordPolicy.MaxAge) }
    $minAge  = [TimeSpan]::FromDays($PasswordPolicy.MinAge)
    $lockDur = [TimeSpan]::FromMinutes($PasswordPolicy.LockoutDuration)
    $lockWin = [TimeSpan]::FromMinutes($PasswordPolicy.LockoutWindow)

    Set-ADDefaultDomainPasswordPolicy -Identity $Domain `
        -MinPasswordLength          $PasswordPolicy.MinLength `
        -MaxPasswordAge             $maxAge `
        -MinPasswordAge             $minAge `
        -PasswordHistoryCount       $PasswordPolicy.HistoryCount `
        -ComplexityEnabled          $PasswordPolicy.ComplexityEnabled `
        -LockoutThreshold           $PasswordPolicy.LockoutThreshold `
        -LockoutDuration            $lockDur `
        -LockoutObservationWindow   $lockWin

    Write-Log "Password policy applied:" "SUCCESS"
    Write-Log "  Min length:   $($PasswordPolicy.MinLength) characters" "INFO"
    Write-Log "  Max age:      $(if ($PasswordPolicy.MaxAge -eq 0) { 'Never expires' } else { "$($PasswordPolicy.MaxAge) days" })" "INFO"
    Write-Log "  History:      last $($PasswordPolicy.HistoryCount) passwords remembered" "INFO"
    Write-Log "  Complexity:   $($PasswordPolicy.ComplexityEnabled)" "INFO"
    Write-Log "  Lockout:      after $($PasswordPolicy.LockoutThreshold) failed attempts ($($PasswordPolicy.LockoutDuration) min lockout)" "INFO"
}

# ============================================================
# STEP 2 - CREATE ORGANISATIONAL UNITS
# ============================================================

function New-OrgUnits {
    Write-Host ""
    Write-Host "=== Creating Organisational Units ===" -ForegroundColor Cyan

    $ous = @("IT", "HR", "Finance", "Management", "Service Accounts")

    foreach ($ou in $ous) {
        $ouDN = "OU=$ou,$DomainDN"
        if (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$ouDN'" -ErrorAction SilentlyContinue) {
            Write-Log "OU already exists: $ou" "INFO"
        } else {
            New-ADOrganizationalUnit -Name $ou -Path $DomainDN -ProtectedFromAccidentalDeletion $false
            Write-Log "OU created: $ou" "SUCCESS"
        }
    }
}

# ============================================================
# STEP 3 - CREATE USERS
# ============================================================

function New-DomainUsers {
    Write-Host ""
    Write-Host "=== Creating Domain Users ===" -ForegroundColor Cyan

    foreach ($u in $Users) {
        $displayName = "$($u.FirstName) $($u.LastName)"
        $upn         = "$($u.Username)@$Domain"
        $ouPath      = "OU=$($u.Department),$DomainDN"

        # Fall back to default Users container if OU doesn't exist
        if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$ouPath'" -ErrorAction SilentlyContinue)) {
            $ouPath = "CN=Users,$DomainDN"
        }

        $existing = Get-ADUser -Filter "SamAccountName -eq '$($u.Username)'" -ErrorAction SilentlyContinue
        if ($existing) {
            Write-Log "User already exists: $($u.Username)" "WARNING"
        } else {
            # Created disabled with no password - admin must set password to activate
            New-ADUser `
                -SamAccountName        $u.Username `
                -UserPrincipalName     $upn `
                -Name                  $displayName `
                -GivenName             $u.FirstName `
                -Surname               $u.LastName `
                -DisplayName           $displayName `
                -Department            $u.Department `
                -Title                 $u.JobTitle `
                -AccountPassword       $null `
                -PasswordNotRequired   $true `
                -ChangePasswordAtLogon $false `
                -Enabled               $false `
                -Path                  $ouPath

            Write-Log "User created (DISABLED - no password): $($u.Username) ($displayName)" "SUCCESS"
            Write-Log "  To activate: Set-ADAccountPassword $($u.Username) then Enable-ADAccount $($u.Username)" "INFO"
        }

        # Add to group (skip Domain Users - all users are members by default)
        if ($u.Group -and $u.Group -ne "" -and $u.Group -ne "Domain Users") {
            try {
                Add-ADGroupMember -Identity $u.Group -Members $u.Username
                Write-Log "  Added $($u.Username) to group: $($u.Group)" "SUCCESS"
            } catch {
                Write-Log "  Could not add to group '$($u.Group)': $_" "WARNING"
            }
        }
    }
}

# ============================================================
# STEP 4 - VERIFICATION
# ============================================================

function Invoke-Verification {
    Write-Host ""
    Write-Host "=== User Report ===" -ForegroundColor Cyan

    $allUsers = Get-ADUser -Filter * -Properties Department, Title, Enabled |
                Where-Object { $_.SamAccountName -ne "Administrator" -and $_.SamAccountName -ne "Guest" -and $_.SamAccountName -ne "krbtgt" }

    Write-Host ""
    Write-Host ("  {0,-15} {1,-25} {2,-15} {3,-10}" -f "Username", "Display Name", "Department", "Enabled") -ForegroundColor Yellow
    Write-Host ("  " + ("-" * 70)) -ForegroundColor DarkGray
    foreach ($u in $allUsers) {
        Write-Host ("  {0,-15} {1,-25} {2,-15} {3,-10}" -f $u.SamAccountName, $u.Name, $u.Department, $u.Enabled)
    }
    Write-Host ""

    # Show password policy
    Write-Host "  Current Password Policy:" -ForegroundColor Yellow
    Get-ADDefaultDomainPasswordPolicy -Identity $Domain |
        Select-Object MinPasswordLength, MaxPasswordAge, PasswordHistoryCount, ComplexityEnabled, LockoutThreshold |
        Format-List | Out-String | ForEach-Object { Write-Host "  $_" }
}

# ============================================================
# MAIN
# ============================================================

New-Item -ItemType File -Path $LogFile -Force -ErrorAction SilentlyContinue | Out-Null
Write-Log "DomainForge User Setup starting on $Domain" "INFO"

try {
    Set-PasswordPolicy
    New-OrgUnits
    New-DomainUsers
    Invoke-Verification
    Write-Log "User setup complete." "SUCCESS"
} catch {
    Write-Log "FATAL ERROR: $_ | $($_.ScriptStackTrace)" "ERROR"
    exit 1
}
