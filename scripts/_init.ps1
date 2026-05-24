# Shared init: ensures Azure CLI is on PATH
$azCliPath = "C:\Program Files\Microsoft SDKs\Azure\CLI2\wbin"
if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    $env:PATH += ";$azCliPath"
}
