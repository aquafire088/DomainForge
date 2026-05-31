# Windows alternative to 'make' - usage: .\run.ps1 <command>
param([string]$Command = "help")

$RESOURCE_GROUP = "DomainForge-RG"
$VM_NAME        = "DomainForge-DC01"

$scripts = @{
    verify   = "scripts\verify.ps1"
    deploy   = "scripts\deploy.ps1"
    status   = "scripts\status.ps1"
    test     = "scripts\test.ps1"
    teardown = "scripts\teardown.ps1"
}

switch ($Command) {

    "setup" {
        Write-Host ""
        Write-Host ">>> Sending setup-server.ps1 to VM and running it..." -ForegroundColor Cyan
        Write-Host "    (no RDP needed - Azure CLI handles this)" -ForegroundColor DarkGray
        Write-Host ""
        az vm run-command invoke `
            --resource-group $RESOURCE_GROUP `
            --name           $VM_NAME `
            --command-id     RunPowerShellScript `
            --scripts        "@scripts\setup-server.ps1" `
            --query          "value[0].message" `
            --output         tsv
    }

    "users" {
        Write-Host ""
        Write-Host ">>> Sending setup-users.ps1 to VM and running it..." -ForegroundColor Cyan
        Write-Host ""
        az vm run-command invoke `
            --resource-group $RESOURCE_GROUP `
            --name           $VM_NAME `
            --command-id     RunPowerShellScript `
            --scripts        "@scripts\setup-users.ps1" `
            --query          "value[0].message" `
            --output         tsv
    }

    "delusers" {
        Write-Host ""
        Write-Host ">>> Interactive user deletion - choose who to remove..." -ForegroundColor Cyan
        Write-Host ""
        powershell -ExecutionPolicy Bypass -File "scripts\Select-DomainUsers.ps1"
    }

    "adduser" {
        Write-Host ""
        Write-Host ">>> Interactive user creation - answer prompts, users are created on the VM..." -ForegroundColor Cyan
        Write-Host ""
        powershell -ExecutionPolicy Bypass -File "scripts\Add-DomainUser.ps1"
    }

    "deploy-lab" {
        Write-Host ""
        Write-Host ">>> Lab-as-a-Service: Full automated deployment..." -ForegroundColor Cyan
        Write-Host "    Edit deploy-lab\lab-config.ps1 before running." -ForegroundColor DarkGray
        Write-Host ""
        powershell -ExecutionPolicy Bypass -File "$PSScriptRoot\deploy-lab\deploy-lab.ps1"
    }

    "dns" {
        Write-Host ""
        Write-Host ">>> Configuring DNS on VM..." -ForegroundColor Cyan
        Write-Host ""
        az vm run-command invoke `
            --resource-group $RESOURCE_GROUP `
            --name           $VM_NAME `
            --command-id     RunPowerShellScript `
            --scripts        "@scripts\setup-dns.ps1" `
            --query          "value[0].message" `
            --output         tsv
    }

    "sql" {
        Write-Host ""
        Write-Host ">>> Installing SQL Server 2019 Express on VM (10-15 minutes)..." -ForegroundColor Cyan
        Write-Host "    Edit scripts\setup-sql.ps1 and set SAPassword before running." -ForegroundColor DarkGray
        Write-Host ""
        az vm run-command invoke `
            --resource-group $RESOURCE_GROUP `
            --name           $VM_NAME `
            --command-id     RunPowerShellScript `
            --scripts        "@scripts\setup-sql.ps1" `
            --query          "value[0].message" `
            --output         tsv
    }

    "svcbackup" {
        Write-Host ""
        Write-Host ">>> Setting up svc_backup account + nightly backup task on VM..." -ForegroundColor Cyan
        Write-Host ""
        az vm run-command invoke `
            --resource-group $RESOURCE_GROUP `
            --name           $VM_NAME `
            --command-id     RunPowerShellScript `
            --scripts        "@scripts\setup-svc-backup.ps1" `
            --query          "value[0].message" `
            --output         tsv
    }

    "testbackup" {
        Write-Host ""
        Write-Host ">>> Running backup NOW on VM (manual test)..." -ForegroundColor Cyan
        Write-Host ""
        az vm run-command invoke `
            --resource-group $RESOURCE_GROUP `
            --name           $VM_NAME `
            --command-id     RunPowerShellScript `
            --scripts        "powershell -File C:\Scripts\DomainForge-Backup.ps1" `
            --query          "value[0].message" `
            --output         tsv
    }

    "labusers" {
        Write-Host ""
        Write-Host ">>> Creating medical lab OUs and users on VM..." -ForegroundColor Cyan
        Write-Host ""
        az vm run-command invoke `
            --resource-group $RESOURCE_GROUP `
            --name           $VM_NAME `
            --command-id     RunPowerShellScript `
            --scripts        "@scripts\setup-lab-users.ps1" `
            --query          "value[0].message" `
            --output         tsv
    }

    "genxml" {
        Write-Host ""
        Write-Host ">>> Sending Generate-DeploymentConfig.ps1 to VM and running it..." -ForegroundColor Cyan
        Write-Host ""
        az vm run-command invoke `
            --resource-group $RESOURCE_GROUP `
            --name           $VM_NAME `
            --command-id     RunPowerShellScript `
            --scripts        "@scripts\Generate-DeploymentConfig.ps1" `
            --query          "value[0].message" `
            --output         tsv
    }

    "rdp" {
        $IP = Get-Content .vm-ip -ErrorAction SilentlyContinue
        if (-not $IP) {
            $IP = az vm show --resource-group $RESOURCE_GROUP --name $VM_NAME --show-details --query publicIps --output tsv
        }
        Write-Host ">>> Opening RDP to $IP..." -ForegroundColor Cyan
        mstsc /v:$IP
    }

    "help" {
        Write-Host ""
        Write-Host "Usage: .\run.ps1 <command>" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  LOCAL commands (run on your machine):" -ForegroundColor Yellow
        Write-Host "    verify    Check Azure CLI and login"
        Write-Host "    deploy    Create the Azure Windows Server VM"
        Write-Host "    status    Show VM power state and resources"
        Write-Host "    test      Test RDP connectivity to the VM"
        Write-Host "    rdp       Open RDP connection to the VM"
        Write-Host "    teardown  Delete all Azure resources"
        Write-Host ""
        Write-Host "  LAB-AS-A-SERVICE (full automated deployment):" -ForegroundColor Yellow
    Write-Host "    deploy-lab  Edit deploy-lab\lab-config.ps1 then run this - deploys everything"
    Write-Host ""
    Write-Host "  REMOTE commands (run ON the VM - no RDP needed):" -ForegroundColor Yellow
        Write-Host "    setup     Run setup-server.ps1 on the VM (AD/DNS/DHCP/WINS)"
    Write-Host "    sql       Install SQL Server 2019 Express on the VM"
        Write-Host "    users     Create AD users and set password policy (bulk, from script list)"
    Write-Host "    adduser   Interactive: prompts for user details, creates on VM"
    Write-Host "    svcbackup  Setup svc_backup account + nightly backup scheduled task"
    Write-Host "    testbackup Run a backup immediately on the VM (for testing)"
    Write-Host "    labusers   Create medical lab OUs and users (Accueil/Technicien/Biologiste)"
    Write-Host "    delusers  Interactive: choose which users to delete"
        Write-Host "    genxml    Run Generate-DeploymentConfig.ps1 on the VM"
        Write-Host ""
        exit 0
    }

    default {
        if ($scripts.ContainsKey($Command)) {
            powershell -ExecutionPolicy Bypass -File $scripts[$Command]
        } else {
            Write-Host "Unknown command: $Command. Run .\run.ps1 help" -ForegroundColor Red
            exit 1
        }
    }
}
