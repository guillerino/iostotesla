$bytes = New-Object byte[] 32
[System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$token = -join ($bytes | ForEach-Object { $_.ToString("x2") })
Write-Host "Generated TESLACAST_AUTH_TOKEN (save securely, never commit to git):"
Write-Output $token
