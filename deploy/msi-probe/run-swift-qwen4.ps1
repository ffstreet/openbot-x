# run-swift-qwen4.ps1 - measure the Swift Qwen4-35B-A3B GSQ-RCO GGUF on this Windows GPU box.
# Run in an elevated PowerShell:
#   powershell -NoProfile -ExecutionPolicy Bypass -File run-swift-qwen4.ps1 -Tier Q2_K_XL
# Options: -Tier Q2_K_XL|IQ3_XXS|IQ3_S|IQ2_S  -Ctx "2048,4096,8192,16384"  -Probe  -SkipDownload
param(
  [ValidateSet('Q2_K_XL','IQ3_XXS','IQ3_S','IQ2_S')] [string]$Tier = 'Q2_K_XL',
  [string]$Ctx = '2048,4096,8192,16384,32768',
  [switch]$Probe,
  [switch]$SkipDownload
)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

function Say([string]$m) { Write-Host ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m) }

Say '===== 1. system ====='
$gpu = & nvidia-smi --query-gpu=name,memory.total,memory.used,driver_version --format=csv,noheader 2>&1
Say ('GPU: ' + ($gpu -join ' | '))
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
Say ('RAM: {0} GB' -f $ram)
$vol = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Name -match '^[A-Z]:$' }
$vol | ForEach-Object { Say ('disk {0}: {1:N1} GB free of {2:N1} GB' -f $_.Name, ($_.Free / 1GB), (($_.Used + $_.Free) / 1GB)) }
$best = $vol | Sort-Object { $_.Free } -Descending | Select-Object -First 1
if (-not $best) { Say 'FATAL: no usable volume'; exit 2 }
$freeGB = [math]::Round($best.Free / 1GB, 1)
$Root = ($best.Name + ':\llm')
Say ('using {0} ({1:N1} GB free)' -f $Root, $freeGB)
$ModelDir = Join-Path $Root 'model'
$LogDir   = Join-Path $Root 'logs'
New-Item -ItemType Directory -Force -Path $ModelDir, $LogDir | Out-Null
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Get-File([string]$url, [string]$out, [long]$expect) {
  for ($i = 1; $i -le 8; $i++) {
    $have = 0
    if (Test-Path $out) { $have = (Get-Item $out).Length }
    if ($expect -gt 0 -and $have -eq $expect) { Say ("already complete: {0} ({1:N2} GB)" -f (Split-Path $out -Leaf), ($have / 1GB)); return $true }
    Say ("attempt {0}: have {1:N2} GB of {2:N2} GB" -f $i, ($have / 1GB), ($expect / 1GB))
    & curl.exe -L --fail --retry 4 --retry-delay 5 --connect-timeout 30 -C - -o $out $url
    if ($LASTEXITCODE -eq 0 -and $expect -gt 0) {
      $now = (Get-Item $out).Length
      if ($now -eq $expect) { Say ("done: {0} ({1:N2} GB)" -f (Split-Path $out -Leaf), ($now / 1GB)); return $true }
    }
    Start-Sleep -Seconds 10
  }
  Say ('FAILED: ' + $url)
  return $false
}

function Get-HfHost([string]$repo, [string]$path) {
  foreach ($h in @('https://hf-mirror.com', 'https://huggingface.co')) {
    try {
      $r = Invoke-WebRequest -UseBasicParsing -Method Head -Uri ("$h/$repo/resolve/main/$path") -TimeoutSec 25
      if ($r.StatusCode -lt 400) { return $h }
    } catch { }
  }
  return 'https://hf-mirror.com'
}

Say '===== 2. llama.cpp (windows build) ====='
$llamaDir = Join-Path $Root 'llama'
$cli = (Get-ChildItem -Path $llamaDir -Recurse -Filter 'llama-cli.exe' -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
if (-not $cli) {
  $tag = 'b13171'
  try {
    $rel = Invoke-RestMethod -UseBasicParsing -Headers @{ 'User-Agent' = 'ps' } -Uri 'https://api.github.com/repos/ggml-org/llama.cpp/releases/latest' -TimeoutSec 30
    if ($rel.tag_name) { $tag = $rel.tag_name }
  } catch { Say ('github api failed, using pinned ' + $tag) }
  $assets = @(
    'cudart-llama-bin-win-cuda-12.4-x64.zip',
    'llama-bin-win-vulkan-x64.zip',
    'llama-bin-win-cpu-x64.zip'
  )
  foreach ($a in $assets) {
    $zip = Join-Path $Root $a
    $ok = $false
    foreach ($base in @("https://github.com/ggml-org/llama.cpp/releases/download/$tag/$a", "https://ghfast.top/https://github.com/ggml-org/llama.cpp/releases/download/$tag/$a")) {
      if (Get-File $base $zip 0) { $ok = $true; break }
    }
    if (-not $ok) { continue }
    Say ('extracting ' + $a)
    Expand-Archive -Force -Path $zip -DestinationPath $llamaDir
    $cli = (Get-ChildItem -Path $llamaDir -Recurse -Filter 'llama-cli.exe' | Select-Object -First 1).FullName
    if ($cli) { Say ('using ' + $a); break }
  }
}
if (-not $cli) { Say 'FATAL: llama-cli.exe not found'; exit 2 }
Say ('llama-cli: ' + $cli)

Say '===== 3. model files ====='
$wRepo = 'huihui-ai/Huihui-Qwen4-35B-A3B-abliterated-GGUF'
$wPath = "ukisai-Swift/Swift-Qwen4-35B-A3B-GSQ-RCO-$Tier-00001-of-00002.gguf"
$wSize = @{ 'Q2_K_XL' = 14462927072; 'IQ3_XXS' = 15537914080; 'IQ3_S' = 16613949664; 'IQ2_S' = 13386391776 }[$Tier]
$nQ8Repo = 'ukisai/Swift-Qwen4-35B-A3B-GSQ-RCO-GGUF'
$nQ8Path = 'ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf_file'
$nQ8Size = 21760487616
$nBFRepo = $wRepo
$nBFPath = "ukisai-Swift/Swift-Qwen4-35B-A3B-GSQ-RCO-$Tier-00002-of-00002.gguf"
$nBFSize = 40960917696
$shard1 = Join-Path $ModelDir "Swift-Qwen4-35B-A3B-GSQ-RCO-$Tier-00001-of-00002.gguf"
$shard2 = Join-Path $ModelDir "Swift-Qwen4-35B-A3B-GSQ-RCO-$Tier-00002-of-00002.gguf"

$needQ8 = ($wSize + $nQ8Size) / 1GB
$needBF = ($wSize + $nBFSize) / 1GB
$useQ8 = $false
if (($freeGB - 2) -ge $needQ8) { $useQ8 = $true }
elseif (($freeGB - 2) -ge $needBF) { $useQ8 = $false }
else {
  Say ('FATAL: not enough disk. tier ' + $Tier + ' needs ' + ('{0:N1}' -f $needQ8) + ' GB (Q8_0 n-gram) or ' + ('{0:N1}' -f $needBF) + ' GB (BF16 n-gram), free is ' + ('{0:N1}' -f $freeGB) + ' GB')
  exit 3
}
if ($useQ8) {
  $nRepo = $nQ8Repo; $nPath = $nQ8Path; $nSize = $nQ8Size
  Say 'n-gram table: Q8_0 copy (21.76 GB) from the ukisai repo'
} else {
  $nRepo = $nBFRepo; $nPath = $nBFPath; $nSize = $nBFSize
  Say 'n-gram table: bundled BF16 copy (40.96 GB) - the Q8_0 one does not fit'
}
Say ('need about {0:N1} GB for weights + n-gram table, {1:N1} GB free' -f (($wSize + $nSize) / 1GB), $freeGB)
if ($Probe) { Say 'probe only - stopping before download'; exit 0 }
if (-not $SkipDownload) {
  $h1 = Get-HfHost $wRepo $wPath
  Say ('shard 1 host: ' + $h1)
  Get-File "$h1/$wRepo/resolve/main/$wPath" $shard1 $wSize | Out-Null
  $h2 = Get-HfHost $nRepo $nPath
  Say ('n-gram host: ' + $h2)
  Get-File "$h2/$nRepo/resolve/main/$nPath" $shard2 $nSize | Out-Null
}
Get-ChildItem $ModelDir | ForEach-Object { Say ("model file {0}: {1:N2} GB" -f $_.Name, ($_.Length / 1GB)) }

Say '===== 4. run sweep (-ngl 99) ====='
$results = @()
foreach ($ctx in ($Ctx -split ',')) {
  $ctx = [int]$ctx.Trim()
  $log = Join-Path $LogDir "ctx$ctx-$Stamp.log"
  Say ("--- context {0}" -f $ctx)
  $sampler = Start-Job -ScriptBlock { while ($true) { & nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits; Start-Sleep -Milliseconds 800 } }
  $cliArgs = @('-m', $shard1, '-c', "$ctx", '-ngl', '99', '-fa', 'on', '--jinja', '-p', 'Reply with the single word: ready', '-n', '48', '-t', '8')
  $sw = [Diagnostics.Stopwatch]::StartNew()
  & $cli @cliArgs *>&1 | Tee-Object -FilePath $log | Out-Null
  $rc = $LASTEXITCODE
  $sw.Stop()
  Stop-Job $sampler -ErrorAction SilentlyContinue
  $vram = (Receive-Job $sampler -ErrorAction SilentlyContinue | Measure-Object -Maximum).Maximum
  Remove-Job $sampler -Force -ErrorAction SilentlyContinue
  $text = Get-Content $log -Raw -ErrorAction SilentlyContinue
  $model = ([regex]::Match($text, 'model buffer size:\s*([0-9.]+) MiB')).Groups[1].Value
  $kv    = ([regex]::Match($text, 'KV buffer size:\s*([0-9.]+) MiB')).Groups[1].Value
  $tps   = ([regex]::Match($text, '([0-9.]+) tokens per second')).Groups[1].Value
  $ok    = ($text -match 'eval time' -or $text -match 'model size')
  $oom   = ($text -match 'failed to allocate' -or $text -match 'CUDA error' -or $text -match 'out of memory' -or $text -match 'ggml_backend_cuda_buffer_type_alloc_buffer: allocating')
  Say ("ctx={0} rc={1} ok={2} oom={3} modelBuf={4} MiB kvBuf={5} MiB peakVRAM={6} MiB tok/s={7} time={8:N1}s" -f $ctx, $rc, $ok, $oom, $model, $kv, $vram, $tps, $sw.Elapsed.TotalSeconds)
  $results += [pscustomobject]@{ ctx = $ctx; rc = $rc; ok = $ok; oom = $oom; modelMiB = $model; kvMiB = $kv; peakVRAMMiB = $vram; tokPerSec = $tps; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1); log = $log }
  if ($ctx -eq 2048 -and -not $ok) {
    Say 'the model did not load at all'
    if ($useQ8) {
      Say 'retrying with the bundled BF16 n-gram table'
      $h2 = Get-HfHost $nBFRepo $nBFPath
      Get-File "$h2/$nBFRepo/resolve/main/$nBFPath" $shard2 $nBFSize | Out-Null
      $useQ8 = $false
      continue
    }
    break
  }
  if ($oom) { Say 'stopping the sweep: out of memory'; break }
}

Say '===== 5. summary ====='
$results | Format-Table -AutoSize | Out-String | Write-Host
$best = $results | Where-Object { $_.ok -and -not $_.oom } | Sort-Object ctx -Descending | Select-Object -First 1
if ($best) {
  Say ("RESULT tier={0} bestContext={1} peakVRAMMiB={2} modelMiB={3} kvMiB={4} tokPerSec={5}" -f $Tier, $best.ctx, $best.peakVRAMMiB, $best.modelMiB, $best.kvMiB, $best.tokPerSec)
} else {
  Say ("RESULT tier={0} no context fitted" -f $Tier)
}
Say ('logs: ' + $LogDir)