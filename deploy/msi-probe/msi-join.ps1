# msi-join.ps1 - let the CI job drive this machine over SSH.
# Run it in an ELEVATED PowerShell on the machine itself:
#   iwr https://raw.githubusercontent.com/ffstreet/openbot-x/deploy/msi-probe-x/deploy/msi-probe/msi-join.ps1 -OutFile $env:TEMP\msi-join.ps1; & $env:TEMP\msi-join.ps1
param(
  [string]$PubKey = '',
  [string]$KeyUrl = 'https://raw.githubusercontent.com/ffstreet/openbot-x/deploy/msi-probe-x/deploy/msi-probe/ci-pubkey.txt'
)

$ErrorActionPreference = 'Continue'

$ts = @(
  'C:\Program Files\Tailscale\tailscale.exe',
  'C:\Program Files (x86)\Tailscale\tailscale.exe'
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $ts) { Write-Error 'tailscale.exe not found'; exit 1 }

$peers = @()
try {
  $st = (& $ts status --json | ConvertFrom-Json)
  $peers = @($st.Peer.PSObject.Properties.Value | Where-Object { $_.HostName -like 'gh-ci-msi-swift*' })
} catch { Write-Host ('tailscale status failed: ' + $_.Exception.Message) }

if (-not $PubKey) {
  Write-Host '[1/4] getting the CI public key ...'
  try {
    $k = (Invoke-WebRequest -UseBasicParsing -Uri $KeyUrl -TimeoutSec 20).Content.Trim()
    if ($k -match '^ssh-') { $PubKey = $k; Write-Host ('  from ' + $KeyUrl) }
  } catch { Write-Host ('  repo fetch failed: ' + $_.Exception.Message) }
}
if (-not $PubKey) {
  foreach ($p in $peers) {
    foreach ($ip in @($p.TailscaleIPs)) {
      Write-Host ("  trying {0} ({1}) at {2}" -f $p.HostName, $p.Online, $ip)
      try {
        $r = Invoke-WebRequest -UseBasicParsing -Uri ("http://{0}:8765/pubkey" -f $ip) -TimeoutSec 6
        if ($r.Content -match '^ssh-') { $PubKey = $r.Content.Trim(); break }
      } catch { }
    }
    if ($PubKey) { break }
  }
}
if (-not $PubKey) { Write-Error 'no public key available'; exit 1 }
Write-Host "[2/4] public key: $PubKey"

Write-Host '[3/4] installing it ...'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$sshDir = 'C:\ProgramData\ssh'
$admKey = Join-Path $sshDir 'administrators_authorized_keys'
if ($admin -and (Test-Path $sshDir)) {
  if (-not (Test-Path $admKey)) { New-Item -ItemType File -Path $admKey | Out-Null }
  if (-not (Select-String -Path $admKey -SimpleMatch $PubKey -Quiet)) { Add-Content -Path $admKey -Value $PubKey }
  & icacls $admKey /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
  Write-Host ('  installed for administrators: ' + $admKey)
}
$userKey = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
New-Item -ItemType Directory -Force -Path (Split-Path $userKey) | Out-Null
if (-not (Test-Path $userKey)) { New-Item -ItemType File -Path $userKey | Out-Null }
if (-not (Select-String -Path $userKey -SimpleMatch $PubKey -Quiet)) { Add-Content -Path $userKey -Value $PubKey }
& icacls $userKey /inheritance:r /grant "*$env:USERNAME`:F" /grant '*S-1-5-18:F' | Out-Null
Write-Host ('  installed for this user: ' + $userKey)
try { Set-Service sshd -StartupType Automatic -ErrorAction Stop; Start-Service sshd -ErrorAction Stop; Write-Host '  sshd running' } catch { Write-Host ('  sshd: ' + $_.Exception.Message) }

Write-Host '[4/4] reporting back to the CI job (optional) ...'
$payload = @{ user = $env:USERNAME; host = $env:COMPUTERNAME; admin = $admin } | ConvertTo-Json -Compress
foreach ($p in $peers) {
  foreach ($ip in @($p.TailscaleIPs)) {
    try {
      Invoke-RestMethod -Method Post -Uri ("http://{0}:8765/joined" -f $ip) -Body $payload -ContentType 'application/json' -TimeoutSec 8 | Out-Null
      Write-Host ('  joined via ' + $ip)
      break
    } catch { }
  }
}
Write-Host 'done'