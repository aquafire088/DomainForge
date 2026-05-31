# DomainForge - Enterprise Windows Server Automation

Automated Windows Server 2022 domain controller setup — deploys and configures a complete lab environment with **one command**.

Reduces manual configuration from **3-4 hours to ~45 minutes**, fully unattended.

Supports both **Azure VM deployment** and **on-premises servers**.

**Built:** May 2026

---

## What It Automates

| Feature | Description |
|---------|-------------|
| Active Directory | Domain controller, OUs, users, groups |
| DNS Server | Zones, records, forwarders, scavenging, security hardening |
| DHCP Server | Scope, options, AD authorization |
| WINS Server | NetBIOS name resolution |
| File Server | SMB share with NTFS permissions |
| .NET Framework 3.5 | Required by enterprise/medical apps |
| SQL Server 2019 Express | Default instance, mixed auth, lab databases created |
| Domain Users | Bulk creation, interactive creation, deletion |
| Service Accounts | svc_backup with nightly SQL + directory backup |
| Nightly Backup | SQL databases + directories → ZIP, multi-destination, retention |

---

## Lab-as-a-Service — One Command Deploys Everything

Edit one config file, run one command:

```powershell
# 1. Edit your settings (passwords, domain, users, backup config)
notepad deploy-lab\lab-config.ps1

# 2. Deploy the entire lab
.\run.ps1 deploy-lab
```

**What it does automatically (9 steps, ~45 minutes):**

| Step | Action | Time |
|------|--------|------|
| 1 | Deploy Azure VM (Windows Server 2022) | ~5 min |
| 2 | Install AD, DNS, DHCP, WINS, File Server, .NET 3.5 | ~10 min |
| 3 | Wait for AD reboot | ~3 min |
| 4 | Complete server setup (DHCP, DNS, WINS, File Server) | ~3 min |
| 5 | Install SQL Server 2019 Express + create databases | ~15 min |
| 6 | Create lab users and OUs in Active Directory | ~2 min |
| 7 | Configure DNS zones, records, security hardening | ~1 min |
| 8 | Create svc_backup account + nightly backup task | ~1 min |
| 9 | Health check — verify all components | ~1 min |

**All settings in one file:** [deploy-lab/lab-config.ps1](deploy-lab/lab-config.ps1)

```powershell
$LabConfig = @{
    ResourceGroup  = "DomainForge-RG"
    VMName         = "DomainForge-DC01"
    Location       = "canadacentral"
    AdminPassword  = "YourPassword@2026!"   # Azure VM admin

    DomainName     = "DOMLABO.LOCAL"
    SafeModePass   = "YourPassword@2026!"   # AD recovery

    SqlSAPassword  = "YourPassword@2026!"   # SQL Server SA
    SqlInstance    = "MSSQLSERVER"

    Users          = @(...)                 # lab accounts
    BackupDatabases= @("Prolab", "Dblog")
    SvcPassword    = "YourPassword@2026!"   # svc_backup account
    ...
}
```

---

## Project Structure

```
DomainForge/
├── run.ps1                          # Task runner (Windows alternative to make)
├── README.md
├── .gitignore
│
├── deploy-lab/
│   ├── lab-config.ps1               # Master config — edit this file only
│   └── deploy-lab.ps1               # 9-step orchestrator (called by run.ps1)
│
└── scripts/
    ├── --- AZURE (run locally) ---
    ├── verify.ps1                   # Check Azure CLI + login
    ├── deploy.ps1                   # Deploy Windows Server 2022 VM on Azure
    ├── status.ps1                   # Show VM power state and resources
    ├── test.ps1                     # Test RDP port 3389 connectivity
    ├── teardown.ps1                 # Delete all Azure resources
    │
    ├── --- SERVER (run ON the DC) ---
    ├── setup-server.ps1             # Install AD, DNS, DHCP, WINS, File Server, .NET 3.5
    ├── setup-sql.ps1                # Install SQL Server 2019 Express + create databases
    ├── setup-users.ps1              # Create bulk domain users + password policy
    ├── setup-lab-users.ps1          # Create medical lab OUs and users
    ├── setup-dns.ps1                # Full DNS configuration + security hardening
    ├── setup-svc-backup.ps1         # Create svc_backup account + nightly backup task
    │
    ├── --- USER MANAGEMENT (run locally, executes on VM via az CLI) ---
    ├── Add-DomainUser.ps1           # Interactive: prompts locally, creates user on VM
    ├── Select-DomainUsers.ps1       # Interactive: choose which users to delete
    ├── Remove-DomainUsers.ps1       # Delete all custom domain users
    │
    └── --- DIAGNOSTICS ---
        ├── check-backup.ps1         # Verify backup integrity and report DB sizes
        └── Generate-DeploymentConfig.ps1  # Export server config to XML
```

---

## All Commands

```powershell
.\run.ps1 <command>
```

### Lab-as-a-Service
| Command | Description |
|---------|-------------|
| `deploy-lab` | Full automated deployment — edit lab-config.ps1 first |

### Local (run on your machine)
| Command | Description |
|---------|-------------|
| `verify` | Check Azure CLI and login |
| `deploy` | Create the Azure Windows Server VM |
| `status` | Show VM power state and resources |
| `test` | Test RDP connectivity to the VM |
| `rdp` | Open RDP connection to the VM |
| `teardown` | Delete all Azure resources |

### Remote (run ON the VM — no RDP or copy-paste needed)
| Command | Description |
|---------|-------------|
| `setup` | Install AD, DNS, DHCP, WINS, File Server, .NET 3.5 (run twice) |
| `sql` | Install SQL Server 2019 Express + create lab databases |
| `users` | Create bulk domain users + set password policy |
| `labusers` | Create medical lab OUs and users |
| `dns` | Full DNS configuration and security hardening |
| `svcbackup` | Create svc_backup account + nightly backup scheduled task |
| `testbackup` | Trigger a backup immediately (for testing) |
| `adduser` | Interactive: prompt locally, create user on VM |
| `delusers` | Interactive: choose which users to delete |
| `genxml` | Export server config to DeploymentConfigTemplate.xml |

---

## Medical Lab Setup

Creates OUs and users for a medical laboratory environment:

| Username | Display Name | OU | Job Title |
|----------|--------------|----|-----------|
| sec01 | Secretaire 01 | Accueil | Secretaire Medicale |
| sec02 | Secretaire 02 | Accueil | Secretaire Medicale |
| tech01 | Technicien 01 | Technicien | Technicien de Laboratoire |
| tech02 | Technicien 02 | Technicien | Technicien de Laboratoire |
| biologiste01 | Biologiste 01 | Biologiste | Biologiste |

All accounts created **disabled with no password** — admin must activate each one:
```powershell
Set-ADAccountPassword sec01
Enable-ADAccount sec01
```

---

## SQL Server 2019 Express

Installed silently as a default instance (`MSSQLSERVER`) on port 1433.

**What is configured:**
- Mixed mode authentication (Windows + SQL)
- SA login with configured password
- TCP/IP enabled on port 1433
- SQL Server Browser service (for named instance discovery)
- Windows Firewall rules for TCP 1433 and UDP 1434
- Lab databases created: `Prolab`, `Dblog`

**Connect with SQL Server Management Studio (SSMS):**

| Field | Value |
|-------|-------|
| Server name | `localhost` |
| Authentication | SQL Server Authentication |
| Login | `sa` |
| Password | *(your SqlSAPassword from lab-config.ps1)* |

Download SSMS: https://aka.ms/ssmsfullsetup

**Verify from command line (on the VM):**
```powershell
sqlcmd -S localhost -Q "SELECT name, state_desc FROM sys.databases"
```

**Re-install or update databases:**
```powershell
.\run.ps1 sql
```

---

## Nightly Backup

Backs up SQL Server databases and directories every night at 02:00 as `svc_backup`.

**Configured in lab-config.ps1:**
```powershell
BackupDatabases = @("Prolab", "Dblog")
BackupDirs      = @("C:\FileShare")
BackupRoots     = @("D:\Backups")     # add more destinations as needed
BackupTime      = "02:00"
BackupKeepDays  = 7
```

**Output per run:**
```
D:\Backups\Backup_2026-05-24_0200.zip
    ├── DB_Prolab_2026-05-24_0200.bak
    ├── DB_Dblog_2026-05-24_0200.bak
    └── DIR_FileShare\
```

**Test a backup immediately:**
```powershell
.\run.ps1 testbackup
```

**Verify backup integrity:**
```powershell
.\run.ps1 genxml
# or on the VM directly:
.\scripts\check-backup.ps1
```

---

## DNS Configuration

**What is configured:**
- Forward lookup zone (DOMLABO.LOCAL)
- Reverse lookup zone (192.168.1.0/24)
- DNS forwarders: 8.8.8.8, 8.8.4.4, 1.1.1.1
- A records: fileserver, sql, backup, lab → server IP
- Socket pool size 10,000 (anti-spoofing)
- Cache locking 100% (anti-poisoning)
- DNS scavenging every 7 days (removes stale records)
- Audit logging enabled

---

## On-Premises Usage

All scripts in `scripts/` run directly on the server — no Azure required:

```powershell
# On the server, open PowerShell as Administrator:
Set-ExecutionPolicy Bypass -Scope Process -Force

.\setup-server.ps1      # install all roles (run twice — reboots after AD promotion)
.\setup-server.ps1      # second run: DHCP, DNS, WINS, File Server
.\setup-sql.ps1         # install SQL Server 2019 Express
.\setup-lab-users.ps1   # create lab users
.\setup-dns.ps1         # configure DNS
.\setup-svc-backup.ps1  # setup backup
```

---

## Domain Users — Password Policy

| Setting | Value |
|---------|-------|
| Min length | 8 characters |
| Max age | 90 days |
| History | Last 5 passwords |
| Complexity | Enabled |
| Lockout | 5 failed attempts / 30 min |

---

## Azure Cost Estimate (canadacentral)

| Usage | Estimated Cost |
|-------|---------------|
| ~3 hrs/day | ~$33/month |
| ~8 hrs/day | ~$48/month |
| 24/7 | ~$96/month |

Auto-shutdown at 23:00 saves ~50% on compute. Run `.\run.ps1 teardown` when done.

---

*DomainForge | Built May 2026*
