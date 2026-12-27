param(
    [Parameter(Mandatory = $false)][string]$iPhoneHost = "192.168.1.64",
    [Parameter(Mandatory = $false)][string]$User = "mobile",
    [Parameter(Mandatory = $false)][string]$KeyPath = "$env:USERPROFILE\.ssh\id_ed25519_iphone8",
    [Parameter(Mandatory = $true)][string]$ArtifactsDir
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $ArtifactsDir)) {
    throw "ArtifactsDir not found: $ArtifactsDir"
}

Write-Host "[1/4] Creating staging directory on ${User}@${iPhoneHost}..."
ssh -i $KeyPath -o BatchMode=yes "${User}@${iPhoneHost}" "mkdir -p ~/teslacast-staging/web"

Write-Host "[2/4] Uploading web UI and scripts..."
scp -i $KeyPath -r "$PSScriptRoot\..\web\*" "${User}@${iPhoneHost}:~/teslacast-staging/web/"
scp -i $KeyPath "$PSScriptRoot\healthcheck.sh" "$PSScriptRoot\stop-and-revoke.sh" "$PSScriptRoot\uninstall.sh" "${User}@${iPhoneHost}:~/teslacast-staging/"
scp -i $KeyPath "$PSScriptRoot\..\feasibility-tests\05-daemon-persistence\com.teslacast.daemon.plist.template" "${User}@${iPhoneHost}:~/teslacast-staging/"

Write-Host "[3/4] Uploading compiled artifacts from $ArtifactsDir..."
scp -i $KeyPath -r "$ArtifactsDir\*" "${User}@${iPhoneHost}:~/teslacast-staging/"

Write-Host "[4/4] Files staged in ~/teslacast-staging on the iPhone."
Write-Host "Connect via SSH and finish privileged installation with sudo (see docs/03-installation-and-build.md)."
