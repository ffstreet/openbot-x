# msi-join.ps1 - grant the CI job key-based SSH access to this Windows machine.
# Run it in an elevated PowerShell on the machine itself.
$ErrorActionPreference = 'Continue'
$runner = 'gh-ci-msi-swift.bombay-char.ts.net'
$port = 8765
$base = "http://${runner}:${port}"

Write-Host "[1/4] waiting for the CI runner at $base ..."
$pub = $null
for ($i = 0; $i -lt 90; $i++) {
  try {
    $pub = (Invoke-WebRequest -UseBasicParsing "$base/pubkey" -TimeoutSec 5).Content.Trim()
    if ($pub) { break }
  } catch { }
  Start-Sleep -Seconds 5
}
if (-not $pub) { Write-Error "no public key from $base - is the CI job running?"; exit 1 }
Write-Host "[2/4] public key: $pub"

$sshDir = Join-Path $env:USERPROFILE '.ssh'
New-Item -ItemType Directory -Force -Path $sshDir | Out-Null
$ak = Join-Path $sshDir 'authorized_keys'
if (-not (Test-Path $ak)) { New-Item -ItemType File -Path $ak | Out-Null }
if (-not (Select-String -Path $ak -SimpleMatch $pub -Quiet)) { Add-Content -Path $ak -Value $pub }
Write-Host "      installed for this user: $ak"

$adm = 'C:\ProgramData\ssh\administrators_authorized_keys'
if (Test-Path 'C:\ProgramData\ssh') {
  if (-not (Test-Path $adm)) { New-Item -ItemType File -Path $adm | Out-Null }
  if (-not (Select-String -Path $adm -SimpleMatch $pub -Quiet)) { Add-Content -Path $adm -Value $pub }
  & icacls $adm /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
  Write-Host "      installed for administrators: $adm"
} else {
  Write-Host "      C:\ProgramData\ssh not found - user key only"
}

Write-Host "[3/4] user: $env:USERNAME  host: $env:COMPUTERNAME"
try { Set-Service sshd -StartupType Automatic -ErrorAction Stop; Start-Service sshd -ErrorAction Stop } catch { Write-Host "      sshd: $($_.Exception.Message)" }

$payload = @{ user = $env:USERNAME; host = $env:COMPUTERNAME; os = $env:OS; pubkey = $pub } | ConvertTo-Json -Compress
try {
  Invoke-RestMethod -Method Post -Uri "$base/joined" -Body $payload -ContentType 'application/json' -TimeoutSec 10 | Out-Null
  Write-Host "[4/4] joined - the CI job can now drive this machine"
} catch {
  Write-Host "[4/4] join post failed: $($_.Exception.Message)"
}