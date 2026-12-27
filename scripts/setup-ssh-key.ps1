param(
    [Parameter(Mandatory = $false)][string]$iPhoneHost = "192.168.1.64",
    [Parameter(Mandatory = $false)][string]$User = "mobile",
    [Parameter(Mandatory = $false)][string]$KeyPath = "$env:USERPROFILE\.ssh\id_ed25519_iphone8"
)

$ErrorActionPreference = "Stop"

$sshDir = Split-Path $KeyPath
if (-not (Test-Path $sshDir)) { New-Item -ItemType Directory -Path $sshDir -Force | Out-Null }

if (-not (Test-Path $KeyPath)) {
    ssh-keygen -t ed25519 -f $KeyPath -N '""' -C "iphone-to-tesla-dev"
}

$pub = (Get-Content "$KeyPath.pub" -Raw).Trim()
Write-Host "Installing public key for ${User}@${iPhoneHost} (you will be prompted for the SSH password once)..."
$cmd = "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && (grep -qF '$pub' ~/.ssh/authorized_keys || echo '$pub' >> ~/.ssh/authorized_keys) && echo KEY_OK"
ssh -o StrictHostKeyChecking=accept-new "${User}@${iPhoneHost}" $cmd
Write-Host "Done. Test with: ssh -i `"$KeyPath`" ${User}@${iPhoneHost} `"uname -a`""
