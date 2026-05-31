# ============================================================
# DomainForge - Lab-as-a-Service Master Configuration
# SETUP: Copy this file to lab-config.ps1 and fill in your values.
#        lab-config.ps1 is in .gitignore and will never be committed.
# ============================================================

$LabConfig = @{

    # ── Azure ────────────────────────────────────────────────
    ResourceGroup  = "DomainForge-RG"
    VMName         = "DomainForge-DC01"
    ComputerName   = "DForgeDC01"          # max 15 chars
    Location       = "canadacentral"
    AdminUser      = "DomainAdmin"
    AdminPassword  = "CHANGE_ME"           # 12+ chars, upper+lower+number+symbol

    # ── Domain ───────────────────────────────────────────────
    DomainName     = "DOMLABO.LOCAL"
    DomainNetBIOS  = "DOMLABO"
    SafeModePass   = "CHANGE_ME"           # AD recovery password

    # ── Network ──────────────────────────────────────────────
    ServerIP       = "192.168.1.10"
    SubnetID       = "192.168.1.0"
    SubnetCIDR     = "192.168.1.0/24"
    Gateway        = "192.168.1.1"

    # ── DHCP ─────────────────────────────────────────────────
    DHCPStart      = "192.168.1.100"
    DHCPEnd        = "192.168.1.254"
    DHCPScopeName  = "DOMLABO-LAN"

    # ── Users ─────────────────────────────────────────────────
    # Add or remove users - leave Group empty for standard user
    Users = @(
        @{ FirstName="Secretaire";  LastName="01"; Username="sec01";        Department="Accueil";    JobTitle="Secretaire Medicale";      Group="" },
        @{ FirstName="Secretaire";  LastName="02"; Username="sec02";        Department="Accueil";    JobTitle="Secretaire Medicale";      Group="" },
        @{ FirstName="Technicien";  LastName="01"; Username="tech01";       Department="Technicien"; JobTitle="Technicien de Laboratoire"; Group="" },
        @{ FirstName="Technicien";  LastName="02"; Username="tech02";       Department="Technicien"; JobTitle="Technicien de Laboratoire"; Group="" },
        @{ FirstName="Biologiste";  LastName="01"; Username="biologiste01"; Department="Biologiste"; JobTitle="Biologiste";               Group="" }
    )

    # ── SQL Server ───────────────────────────────────────────
    SqlSAPassword  = "CHANGE_ME"           # SQL Server SA password (12+ chars)
    SqlInstance    = "MSSQLSERVER"         # MSSQLSERVER = default instance (connect as localhost)

    # ── Backup ───────────────────────────────────────────────
    BackupRoots    = @("D:\Backups")       # add more: @("D:\Backups", "E:\Backup")
    BackupDatabases= @("Prolab", "Dblog")
    BackupDirs     = @("C:\FileShare")
    BackupTime     = "02:00"
    BackupKeepDays = 7
    SvcPassword    = "CHANGE_ME"           # svc_backup account password

    # ── DNS Extra Records ────────────────────────────────────
    DNSRecords = @(
        @{ Name = "fileserver"; IP = "192.168.1.10" },
        @{ Name = "sql";        IP = "192.168.1.10" },
        @{ Name = "backup";     IP = "192.168.1.10" },
        @{ Name = "lab";        IP = "192.168.1.10" }
    )

    # ── Deploy Settings ──────────────────────────────────────
    RebootWaitSec  = 120               # seconds to wait after AD reboot
    LogFile        = ".\deploy-lab\deploy.log"
}
