# Test that the VM is reachable on RDP port 3389
. "$PSScriptRoot\_init.ps1"

$ipFile = Join-Path $PSScriptRoot "..\.vm-ip"

if (Test-Path $ipFile) {
    $IP = Get-Content $ipFile -Raw
    $IP = $IP.Trim()
} else {
    Write-Host "ERROR: .vm-ip file not found. Run 'make deploy' first." -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "=== DomainForge - Connectivity Test ===" -ForegroundColor Cyan
Write-Host "  Testing VM: $IP"
Write-Host ""

# Test RDP port (3389)
Write-Host "[1] Testing RDP port 3389..." -ForegroundColor Yellow
$rdp = Test-NetConnection -ComputerName $IP -Port 3389 -WarningAction SilentlyContinue
if ($rdp.TcpTestSucceeded) {
    Write-Host "  RDP port 3389: OPEN" -ForegroundColor Green
    Write-Host "  Connect with:  mstsc /v:$IP" -ForegroundColor Cyan
} else {
    Write-Host "  RDP port 3389: CLOSED or unreachable" -ForegroundColor Red
    Write-Host "  Check NSG rules or wait 2-3 min after VM start." -ForegroundColor Yellow
}

# Ping test
Write-Host ""
Write-Host "[2] Ping test..." -ForegroundColor Yellow
$ping = Test-Connection -ComputerName $IP -Count 2 -ErrorAction SilentlyContinue
if ($ping) {
    Write-Host "  Ping: RESPONDING (avg $([math]::Round(($ping | Measure-Object -Property ResponseTime -Average).Average))ms)" -ForegroundColor Green
} else {
    Write-Host "  Ping: No response (Azure may block ICMP - this is normal)" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "=== Test complete ===" -ForegroundColor Cyan
Write-Host ""
