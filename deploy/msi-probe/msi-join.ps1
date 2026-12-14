# msi-join.ps1 - let the CI job drive this machine over SSH.
# Run it in an ELEVATED PowerShell on the machine itself:
#   irm https://raw.githubusercontent.com/ffstreet/openbot-x/deploy/msi-probe-x/deploy/msi-probe/msi-join.ps1 | iex
$ErrorActionPreference = 'Continue'

$ts = @(
  'C:\Program Files\Tailscale\tailscale.exe',
  'C:\Program Files (x86)\Tailscale\tailscale.exe'
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $ts) { Write-Error 'tailscale.exe not found'; exit 1 }

Write-Host '[1/4] looking for the CI runner in the tailnet ...'
$peers = @()
try {
  $st = (& $ts status --json | ConvertFrom-Json)
  $peers = $st.Peer.PSObject.Properties.Value | Where-Object { $_.HostName -like 'gh-ci-msi*' }
} catch { Write-Host ("tailscale status failed: " + $_.Exception.Message) }
if (-not $peers) { Write-Error 'no CI runner visible in the tailnet (is the msi-run job running?)'; exit 1 }

$pub = $null
foreach ($p in $peers) {
  $ips = @($p.TailscaleIPs)
  foreach ($ip in $ips) {
    Write-Host ("  trying {0} ({1}) at {2}" -f $p.HostName, $p.Online, $ip)
    try {
      $r = Invoke-WebRequest -UseBasicParsing -Uri ("http://{0}:8765/pubkey" -f $ip) -TimeoutSec 6
      if ($r.Content -match '^ssh-') { $pub = $r.Content.Trim(); Write-Host ("  got the key from {0}" -f $ip); break }
    } catch { }
  }
  if ($pub) { break }
}
if (-not $pub) { Write-Error 'could not fetch the CI public key'; exit 1 }
Write-Host "[2/4] public key: $pub"

Write-Host '[3/4] installing it ...'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$sshDir = 'C:\ProgramData\ssh'
$admKey = Join-Path $sshDir 'administrators_authorized_keys'
if ($admin -and (Test-Path $sshDir)) {
  if (-not (Test-Path $admKey)) { New-Item -ItemType File -Path $admKey | Out-Null }
  if (-not (Select-String -Path $admKey -SimpleMatch $pub -Quiet)) { Add-Content -Path $admKey -Value $pub }
  & icacls $admKey /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
  Write-Host ("  installed for administrators: {0}" -f $admKey)
}
$userKey = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
New-Item -ItemType Directory -Force -Path (Split-Path $userKey) | Out-Null
if (-not (Test-Path $userKey)) { New-Item -ItemType File -Path $userKey | Out-Null }
if (-not (Select-String -Path $userKey -SimpleMatch $pub -Quiet)) { Add-Content -Path $userKey -Value $pub }
& icacls $userKey /inheritance:r /grant "*$env:USERNAME`:F" /grant '*S-1-5-18:F' | Out-Null
Write-Host ("  installed for this user: {0}" -f $userKey)
try { Set-Service sshd -StartupType Automatic -ErrorAction Stop; Start-Service sshd -ErrorAction Stop; Write-Host '  sshd running' } catch { Write-Host ("  sshd: " + $_.Exception.Message) }

Write-Host '[4/4] reporting back to the CI job ...'
$payload = @{ user = $env:USERNAME; host = $env:COMPUTERNAME; admin = $admin } | ConvertTo-Json -Compress
$ok = $false
foreach ($p in $peers) {
  foreach ($ip in @($p.TailscaleIPs)) {
    try {
      Invoke-RestMethod -Method Post -Uri ("http://{0}:8765/joined" -f $ip) -Body $payload -ContentType 'application/json' -TimeoutSec 8 | Out-Null
      Write-Host ("  joined via {0}" -f $ip)
      $ok = $true
      break
    } catch { }
  }
  if ($ok) { break }
}
if (-not $ok) { Write-Host '  could not reach the CI runner to report back - the job will retry the key' }
Write-Host 'done'