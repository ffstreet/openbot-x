# run-swift-qwen4.ps1 - measure the Swift Qwen4-35B-A3B GSQ-RCO GGUF on this Windows GPU box.
# Run in an elevated PowerShell:  powershell -NoProfile -ExecutionPolicy Bypass -File run-swift-qwen4.ps1
# Optional: -Tier Q2_K_XL | IQ3_XXS | IQ3_S | IQ2_S   -SkipDownload
$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

param(
  [ValidateSet('Q2_K_XL','IQ3_XXS','IQ3_S','IQ2_S')] [string]$Tier = 'Q2_K_XL',
  [switch]$SkipDownload
)

$Root    = 'C:\llm'
$ModelDir = Join-Path $Root 'model'
$LogDir  = Join-Path $Root 'logs'
New-Item -ItemType Directory -Force -Path $ModelDir, $LogDir | Out-Null
$Stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'

function Say($msg) { Write-Host ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg) }

function Get-Mirror($path) {
  # China networks often cannot reach huggingface.co directly; try the mirror first.
  $hosts = @('https://hf-mirror.com', 'https://huggingface.co')
  foreach ($h in $hosts) {
    try {
      $code = (Invoke-WebRequest -UseBasicParsing -Method Head -Uri ($h + $path) -TimeoutSec 20).StatusCode
      if ($code -lt 400) { return $h }
    } catch { }
  }
  return $hosts[0]
}

function Get-File($url, $out) {
  if (Test-Path $out) {
    $have = (Get-Item $out).Length
    Say ("have {0} ({1:N1} GB) - resume" -f (Split-Path $out -Leaf), ($have / 1GB))
  }
  for ($i = 1; $i -le 6; $i++) {
    Say ("download attempt {0}: {1}" -f $i, $url)
    & curl.exe -L --fail --retry 3 --retry-delay 5 -C - -o $out $url
    if ($LASTEXITCODE -eq 0) { Say ("done {0} ({1:N2} GB)" -f (Split-Path $out -Leaf), ((Get-Item $out).Length / 1GB)); return $true }
    Start-Sleep -Seconds 10
  }
  Say ("FAILED: " + $url)
  return $false
}

Say '===== 1. system ====='
$gpu = & nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader 2>&1
Say ("GPU: " + ($gpu -join ' | '))
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
Say ("RAM: {0} GB" -f $ram)
Get-PSDrive -PSProvider FileSystem | ForEach-Object {
  Say ("disk {0}: {1:N1} GB free of {2:N1} GB" -f $_.Name, ($_.Free / 1GB), (($_.Used + $_.Free) / 1GB))
}

Say '===== 2. llama.cpp (windows cuda) ====='
$llamaDir = Join-Path $Root 'llama'
if (-not (Test-Path (Join-Path $llamaDir 'llama-cli.exe'))) {
  $tag = 'b13171'
  try {
    $rel = Invoke-RestMethod -UseBasicParsing -Headers @{ 'User-Agent' = 'ps' } -Uri 'https://api.github.com/repos/ggml-org/llama.cpp/releases/latest' -TimeoutSec 30
    if ($rel.tag_name) { $tag = $rel.tag_name }
  } catch { Say ("using pinned tag $tag") }
  $asset = "llama-$tag-bin-win-cuda-12.4-x64.zip"
  $cudart = "cudart-llama-$tag-bin-win-cuda-12.4-x64.zip"
  $url = "https://github.com/ggml-org/llama.cpp/releases/download/$tag/$cudart"
  $zip = Join-Path $Root $cudart
  Get-File $url $zip | Out-Null
  Say 'extracting'
  Expand-Archive -Force -Path $zip -DestinationPath $llamaDir
  $bin = Get-ChildItem -Path $llamaDir -Recurse -Filter 'llama-cli.exe' | Select-Object -First 1
  if ($bin) { Say ("llama-cli: " + $bin.FullName) }
}
$cli = (Get-ChildItem -Path $llamaDir -Recurse -Filter 'llama-cli.exe' | Select-Object -First 1).FullName
if (-not $cli) { Say 'FATAL: llama-cli.exe not found'; exit 2 }
Say ("using " + $cli)

Say '===== 3. model files ====='
$shard1Repo = 'huihui-ai/Huihui-Qwen4-35B-A3B-abliterated-GGUF'
$shard1Path = "ukisai-Swift/Swift-Qwen4-35B-A3B-GSQ-RCO-$Tier-00001-of-00002.gguf"
$ngramRepo  = 'ukisai/Swift-Qwen4-35B-A3B-GSQ-RCO-GGUF'
$ngramPath  = 'ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf_file'
$shard1 = Join-Path $ModelDir "Swift-Qwen4-35B-A3B-GSQ-RCO-$Tier-00001-of-00002.gguf"
# the Q8_0 n-gram table carries split headers, so it can stand in for shard 2
$shard2 = Join-Path $ModelDir "Swift-Qwen4-35B-A3B-GSQ-RCO-$Tier-00002-of-00002.gguf"
if (-not $SkipDownload) {
  $h1 = Get-Mirror "/$shard1Repo/resolve/main/$shard1Path"
  Get-File "$h1/$shard1Repo/resolve/main/$shard1Path" $shard1 | Out-Null
  $h2 = Get-Mirror "/$ngramRepo/resolve/main/$ngramPath"
  Get-File "$h2/$ngramRepo/resolve/main/$ngramPath" $shard2 | Out-Null
}
Get-ChildItem $ModelDir | ForEach-Object { Say ("model file {0}: {1:N2} GB" -f $_.Name, ($_.Length / 1GB)) }

Say '===== 4. run matrix (-ngl 99) ====='
$results = @()
$contexts = @(2048, 4096, 8192, 16384, 32768)
foreach ($ctx in $contexts) {
  $log = Join-Path $LogDir "ctx$ctx-$Stamp.log"
  Say ("--- context $ctx")
  $job = Start-Job -ScriptBlock { while ($true) { & nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits; Start-Sleep -Milliseconds 700 } }
  $args = @('-m', $shard1, '-c', "$ctx", '-ngl', '99', '-fa', 'on', '--jinja', '-p', 'Reply with the single word: ready', '-n', '48', '-t', '8')
  $sw = [Diagnostics.Stopwatch]::StartNew()
  & $cli @args *>&1 | Tee-Object -FilePath $log | Out-Null
  $rc = $LASTEXITCODE
  $sw.Stop()
  Stop-Job $job -ErrorAction SilentlyContinue
  $vram = (Receive-Job $job -ErrorAction SilentlyContinue | Measure-Object -Maximum).Maximum
  Remove-Job $job -Force -ErrorAction SilentlyContinue
  $text = Get-Content $log -Raw -ErrorAction SilentlyContinue
  $model = ([regex]::Match($text, 'CUDA0 model buffer size:\s*([0-9.]+) MiB')).Groups[1].Value
  $kv = ([regex]::Match($text, 'CUDA0 KV buffer size:\s*([0-9.]+) MiB')).Groups[1].Value
  $ok = ($text -match 'model size' -or $text -match 'eval time')
  $oom = ($text -match 'failed to allocate|CUDA error|out of memory|ggml_backend_cuda_buffer_type_alloc_buffer: allocating.*failed')
  Say ("ctx={0} rc={1} ok={2} oom={3} modelBuf={4} MiB kvBuf={5} MiB peakVRAM={6} MiB time={7:N1}s" -f $ctx, $rc, $ok, $oom, $model, $kv, $vram, $sw.Elapsed.TotalSeconds)
  $results += [pscustomobject]@{ ctx = $ctx; rc = $rc; ok = $ok; oom = $oom; modelMiB = $model; kvMiB = $kv; peakVRAMMiB = $vram; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1); log = $log }
  if ($oom) { Say 'stopping context sweep: out of memory'; break }
}

Say '===== 5. summary ====='
$results | Format-Table -AutoSize | Out-String | Write-Host
$best = $results | Where-Object { $_.ok -and -not $_.oom } | Sort-Object ctx -Descending | Select-Object -First 1
if ($best) {
  Say ("BEST: context {0} works, peak VRAM {1} MiB, model {2} MiB, KV {3} MiB" -f $best.ctx, $best.peakVRAMMiB, $best.modelMiB, $best.kvMiB)
} else {
  Say 'no context fitted'
}
Say ("logs: " + $LogDir)