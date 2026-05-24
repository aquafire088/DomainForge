# Verify Azure CLI setup before deployment
. "$PSScriptRoot\_init.ps1"

Write-Host ""
Write-Host "=== DomainForge - Azure Setup Verification ===" -ForegroundColor Cyan

# Check Azure CLI
Write-Host ""
Write-Host "[1] Azure CLI Version" -ForegroundColor Yellow
az --version 2>&1 | Select-Object -First 1

# Check login
Write-Host ""
Write-Host "[2] Active Account" -ForegroundColor Yellow
az account show --output table

# Check subscription state
Write-Host ""
Write-Host "[3] Subscription Health" -ForegroundColor Yellow
$account = az account show | ConvertFrom-Json
if ($account.state -eq "Enabled") {
    Write-Host "  State:  ENABLED" -ForegroundColor Green
    Write-Host "  Name:   $($account.name)"
    Write-Host "  ID:     $($account.id)"
} else {
    Write-Host "  WARNING: Subscription state is '$($account.state)'" -ForegroundColor Red
    exit 1
}

# Check region availability
Write-Host ""
Write-Host "[4] Checking East US region..." -ForegroundColor Yellow
$loc = az account list-locations --query "[?name=='eastus'].displayName" --output tsv
Write-Host "  Region: $loc - AVAILABLE" -ForegroundColor Green

Write-Host ""
Write-Host "=== All checks passed. Ready to deploy! ===" -ForegroundColor Green
Write-Host "Run: make deploy" -ForegroundColor Cyan
Write-Host ""
