#Requires -RunAsAdministrator
<#
    DomainForge - Generate DeploymentConfigTemplate.xml
    Run ON the server to capture its current configuration.
    Output: C:\DomainForge-Config.xml (and a copy saved locally)
#>

$OutputFile = "C:\DomainForge-Config.xml"

function Get-FeatureStatus { param([string]$Name)
    $f = Get-WindowsFeature -Name $Name -ErrorAction SilentlyContinue
    return if ($f.InstallState -eq "Installed") { "true" } else { "false" }
}

# ── Gather server info ────────────────────────────────────────────────
$os        = Get-CimInstance Win32_OperatingSystem
$cs        = Get-CimInstance Win32_ComputerSystem
$nic       = Get-NetAdapter | Where-Object { $_.Status -eq "Up" -and $_.InterfaceDescription -notmatch "Loopback|Virtual|Hyper-V" } | Select-Object -First 1
$ipConfig  = Get-NetIPAddress -InterfaceIndex $nic.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
$gateway   = (Get-NetRoute -InterfaceIndex $nic.InterfaceIndex -AddressFamily IPv4 -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue).NextHop
$dns       = (Get-DnsClientServerAddress -InterfaceIndex $nic.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses

# Domain info
$isDC      = (Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4
$domainName = if ($isDC) { (Get-ADDomain -ErrorAction SilentlyContinue).DNSRoot } else { "" }
$netbios   = if ($isDC) { (Get-ADDomain -ErrorAction SilentlyContinue).NetBIOSName } else { "" }

# DHCP scope
$dhcpScope = Get-DhcpServerv4Scope -ErrorAction SilentlyContinue | Select-Object -First 1

# SMB shares (exclude admin/system shares)
$shares    = Get-SmbShare -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\w\$$|^IPC\$|^ADMIN\$$|^NETLOGON$|^SYSVOL$' }

# ── Build XML ─────────────────────────────────────────────────────────
$xml = [System.Xml.XmlDocument]::new()
$decl = $xml.CreateXmlDeclaration("1.0", "UTF-8", $null)
$xml.AppendChild($decl) | Out-Null

$root = $xml.CreateElement("DeploymentConfig")
$root.SetAttribute("generated", (Get-Date -Format "yyyy-MM-dd HH:mm:ss"))
$root.SetAttribute("server",    $cs.Name)
$xml.AppendChild($root) | Out-Null

# <Server>
$srv = $xml.CreateElement("Server")
@{
    ComputerName = $cs.Name
    Domain       = $domainName
    NetBIOS      = $netbios
    OS           = $os.Caption
    IsDC         = $isDC.ToString().ToLower()
    GeneratedBy  = "DomainForge Generate-DeploymentConfig.ps1"
}.GetEnumerator() | Sort-Object Name | ForEach-Object {
    $el = $xml.CreateElement($_.Key); $el.InnerText = $_.Value; $srv.AppendChild($el) | Out-Null
}
$root.AppendChild($srv) | Out-Null

# <Network>
$net    = $xml.CreateElement("Network")
$nicEl  = $xml.CreateElement("NIC")
$nicEl.SetAttribute("index", "1")
$nicEl.SetAttribute("name",  $nic.Name)
@{
    IPAddress      = $ipConfig.IPAddress
    PrefixLength   = $ipConfig.PrefixLength.ToString()
    SubnetMask     = ([System.Net.IPAddress]([uint32]::MaxValue -shl (32 - $ipConfig.PrefixLength) -band [uint32]::MaxValue)).ToString()
    DefaultGateway = $gateway
    DNSServers     = ($dns -join ", ")
}.GetEnumerator() | Sort-Object Name | ForEach-Object {
    $el = $xml.CreateElement($_.Key); $el.InnerText = $_.Value; $nicEl.AppendChild($el) | Out-Null
}
$net.AppendChild($nicEl) | Out-Null
$root.AppendChild($net) | Out-Null

# <Roles>
$roles = $xml.CreateElement("Roles")
$roleList = @(
    @{ Feature = "AD-Domain-Services"; Label = "Active Directory Domain Services" },
    @{ Feature = "DNS";                Label = "DNS Server" },
    @{ Feature = "DHCP";               Label = "DHCP Server" },
    @{ Feature = "WINS";               Label = "WINS Server" },
    @{ Feature = "FS-FileServer";      Label = "File Server" },
    @{ Feature = "NET-Framework-Core"; Label = ".NET Framework 3.5" }
)
foreach ($r in $roleList) {
    $el = $xml.CreateElement("Role")
    $el.SetAttribute("name",      $r.Feature)
    $el.SetAttribute("label",     $r.Label)
    $el.SetAttribute("installed", (Get-FeatureStatus $r.Feature))
    $roles.AppendChild($el) | Out-Null
}
$root.AppendChild($roles) | Out-Null

# <DHCP>
if ($dhcpScope) {
    $dhcp     = $xml.CreateElement("DHCP")
    $scope    = $xml.CreateElement("Scope")
    @{
        Name       = $dhcpScope.Name
        ScopeId    = $dhcpScope.ScopeId.ToString()
        StartRange = $dhcpScope.StartRange.ToString()
        EndRange   = $dhcpScope.EndRange.ToString()
        SubnetMask = $dhcpScope.SubnetMask.ToString()
        State      = $dhcpScope.State.ToString()
    }.GetEnumerator() | Sort-Object Name | ForEach-Object {
        $el = $xml.CreateElement($_.Key); $el.InnerText = $_.Value; $scope.AppendChild($el) | Out-Null
    }
    $dhcp.AppendChild($scope) | Out-Null
    $root.AppendChild($dhcp) | Out-Null
}

# <FileShares>
if ($shares) {
    $fsEl = $xml.CreateElement("FileShares")
    foreach ($s in $shares) {
        $sh = $xml.CreateElement("Share")
        $sh.SetAttribute("name", $s.Name)
        $sh.SetAttribute("path", $s.Path)
        $sh.SetAttribute("description", $s.Description)
        $fsEl.AppendChild($sh) | Out-Null
    }
    $root.AppendChild($fsEl) | Out-Null
}

# ── Save XML ─────────────────────────────────────────────────────────
$settings                  = [System.Xml.XmlWriterSettings]::new()
$settings.Indent           = $true
$settings.IndentChars      = "    "
$settings.Encoding         = [System.Text.Encoding]::UTF8

$writer = [System.Xml.XmlWriter]::Create($OutputFile, $settings)
$xml.Save($writer)
$writer.Close()

Write-Host ""
Write-Host "=============================================" -ForegroundColor Green
Write-Host "  DeploymentConfigTemplate.xml generated!" -ForegroundColor Green
Write-Host "  Saved to: $OutputFile" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Contents:" -ForegroundColor Yellow
Get-Content $OutputFile
