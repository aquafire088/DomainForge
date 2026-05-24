# DomainForge - Enterprise Windows Server Automation

Automated Windows Server 2022 domain controller setup — reduces manual configuration from **1-2 hours to 15-30 minutes**.

Supports both **Azure VM deployment** and **on-premises servers**.

**Built:** May 2026

---

## What It Automates

| Feature | Description |
|---------|-------------|
| Active Directory | Domain controller (DOMLABO.LOCAL), OUs, users, groups |
| DNS Server | Zones, records, forwarders, scavenging, security hardening |
| DHCP Server | Scope, options, AD authorization |
| WINS Server | NetBIOS name resolution |
| File Server | SMB share with NTFS permissions |
| .NET Framework 3.5 | Required by enterprise/medical apps |
| Domain Users | Bulk creation, interactive creation, deletion |
| Service Accounts | svc_backup with nightly SQL + directory backup |
| Nightly Backup | SQL Server databases + directories → ZIP, multi-destination, retention |

---

## Project Structure

```
DomainForge/
├── run.ps1                          # Task runner (Windows alternative to make)
├── README.md
├── .gitignore
└── scripts/
    ├── _init.ps1                    # Shared: adds Azure CLI to PATH
    │
    ├── --- AZURE (run locally) ---
    ├── verify.ps1                   # Check Azure CLI + login
    ├── deploy.ps1                   # Deploy Windows Server 2022 VM on Azure
    ├── status.ps1                   # Show VM power state and resources
    ├── test.ps1                     # Test RDP port 3389 connectivity
    ├── teardown.ps1                 # Delete all Azure resources
    │
    ├── --- SERVER (run ON the DC) ---
    ├── setup-server.ps1             # Install AD, DNS, DHCP, WINS, File Server, .NET 3.5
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

## Quick Start (Azure)

```powershell
# 1. Verify Azure CLI
.\run.ps1 verify

# 2. Deploy VM (3-5 minutes)
.\run.ps1 deploy

# 3. Install all server roles on the VM (runs twice - reboots after AD promotion)
.\run.ps1 setup
.\run.ps1 setup

# 4. Create domain users
.\run.ps1 users

# 5. Create medical lab users (Accueil / Technicien / Biologiste)
.\run.ps1 labusers

# 6. Configure DNS
.\run.ps1 dns

# 7. Setup nightly backup
.\run.ps1 svcbackup

# 8. Tear down when done (stops billing)
.\run.ps1 teardown
```

---

## All Commands

```powershell
.\run.ps1 <command>
```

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
| `setup` | Install AD, DNS, DHCP, WINS, File Server, .NET 3.5 |
| `users` | Create bulk domain users + set password policy |
| `labusers` | Create medical lab OUs and users |
| `dns` | Full DNS configuration and security hardening |
| `svcbackup` | Create svc_backup account + nightly backup scheduled task |
| `testbackup` | Trigger a backup immediately (for testing) |
| `adduser` | Interactive: prompt locally, create user on VM |
| `delusers` | Interactive: choose which users to delete |
| `genxml` | Export server config to DeploymentConfigTemplate.xml |

---

## Medical Lab Setup (setup-lab-users.ps1)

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

## Nightly Backup (setup-svc-backup.ps1)

Backs up SQL Server databases and directories every night at 02:00 as `svc_backup`.

**Configure before running:**
```powershell
$Databases   = @("Prolab", "Dblog")               # SQL databases to backup
$Directories = @("D:\reports")                     # folders to backup
$BackupRoots = @("D:\Backups", "E:\Backup")        # destinations (ZIP copied to each)
$KeepDays    = 7                                   # retention in days
```

**Output per run:**
```
D:\Backups\Backup_2026-05-24_0200.zip
    ├── DB_Prolab_2026-05-24_0200.bak
    ├── DB_Dblog_2026-05-24_0200.bak
    └── DIR_reports\
```

**Verify a backup:**
```powershell
.\scripts\check-backup.ps1
```

---

## DNS Configuration (setup-dns.ps1)

**Configure before running:**
```powershell
$ServerIP   = "192.168.1.10"
$SubnetID   = "192.168.1.0"
$SubnetCIDR = "192.168.1.0/24"
$ServerName = "DForgeDC01"
```

**What it configures:**
- Forward and reverse lookup zones
- DNS forwarders (8.8.8.8, 8.8.4.4, 1.1.1.1)
- A records: fileserver, sql, backup, lab
- Socket pool (anti-spoofing)
- Cache locking (anti-poisoning)
- DNS scavenging (auto-removes stale records every 7 days)
- Audit logging

---

## On-Premises Usage

All scripts in `scripts/` run directly on the server — no Azure required:

```powershell
# On the server, open PowerShell as Administrator:
Set-ExecutionPolicy Bypass -Scope Process -Force
.\setup-server.ps1      # install all roles
.\setup-lab-users.ps1   # create lab users
.\setup-dns.ps1         # configure DNS
.\setup-svc-backup.ps1  # setup backup
```

---

## Domain Users (Password Policy)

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

Auto-shutdown at 23:00 saves ~50% on compute. Run `.\run.ps1 teardown` when not needed.

---

*DomainForge | Built May 2026*
