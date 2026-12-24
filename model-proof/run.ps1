# Proves a model on real Windows before it is allowed into the catalogue.
#
# For each id: download it through the app's own download path, then transcribe
# a fixed Arabic clip and a fixed English clip three times each, and check that
# the text came out in the right script and faster than real time. A model that
# fails any of it fails the job, so it cannot be listed as "verified".
#
#   pwsh -File scripts/model-proof.ps1 -Models "cohere-transcribe-2.0,whisper-large-v3-turbo"
param(
  [string]$Exe = (Join-Path $env:LOCALAPPDATA 'A Whisper\a-whisper.exe'),
  [string]$Models = 'cohere-transcribe-2.0,cohere-transcribe-2.0-nano,Qwen3-ASR-1.7B,whisper-large-v3-turbo',
  [string]$Out = 'model-proof',
  [int]$TimeoutSeconds = 900
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $Exe)) { throw "exe not found: $Exe" }
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$arWav = Join-Path $here 'model-proof/ar-sample.wav'
$enWav = Join-Path $here 'model-proof/en-sample.wav'
foreach ($f in @($arWav, $enWav)) { if (-not (Test-Path $f)) { throw "fixture missing: $f" } }
New-Item -ItemType Directory -Force -Path $Out | Out-Null

function Invoke-Cli {
  param([string[]]$CliArgs, [string]$Tag)
  $o = Join-Path $Out "$Tag.out.txt"
  $e = Join-Path $Out "$Tag.err.txt"
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $p = Start-Process -FilePath $Exe -ArgumentList $CliArgs -PassThru -NoNewWindow `
       -RedirectStandardOutput $o -RedirectStandardError $e
  if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
    try { $p.Kill($true) } catch {}
    return [pscustomobject]@{ exit = -1; out = ''; err = "timeout after $TimeoutSeconds s"; seconds = $TimeoutSeconds; peakMB = 0 }
  }
  $sw.Stop()
  $p.Refresh()
  $peak = 0
  try { $peak = [math]::Round($p.PeakWorkingSet64 / 1MB, 1) } catch {}
  $outText = if (Test-Path $o) { Get-Content $o -Raw } else { '' }
  $errText = if (Test-Path $e) { Get-Content $e -Raw } else { '' }
  return [pscustomobject]@{ exit = $p.ExitCode; out = $outText; err = $errText; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1); peakMB = $peak }
}

# The app logs around its JSON; take the last line that parses as an object.
function Last-Json {
  param([string]$Text)
  $lines = ($Text -split "`r?`n") | Where-Object { $_.Trim().StartsWith('{') }
  for ($i = $lines.Count - 1; $i -ge 0; $i--) {
    try { return $lines[$i] | ConvertFrom-Json } catch {}
  }
  return $null
}

function Script-Share {
  param([string]$Text, [string]$Pattern)
  $chars = ($Text -replace '\s', '').ToCharArray()
  if ($chars.Count -eq 0) { return 0 }
  $hit = ($chars | Where-Object { $_ -match $Pattern }).Count
  return [math]::Round($hit / $chars.Count, 3)
}

$results = @()
$failed = @()

foreach ($id in ($Models -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
  Write-Host "`n=== $id ==="
  $row = [ordered]@{ model = $id; download_ok = $false; download_s = $null; download_mb = $null }

  $dl = Invoke-Cli -CliArgs @('--download-model', $id, '--json') -Tag "dl-$id"
  $row.download_s = $dl.seconds
  $row.peakMB = $dl.peakMB
  if ($dl.exit -ne 0) {
    Write-Host "  download FAILED (exit $($dl.exit)): $($dl.err.Trim())"
    $row.error = "download failed: $($dl.err.Trim())"
    $results += [pscustomobject]$row
    $failed += $id
    continue
  }
  $row.download_ok = $true
  Write-Host "  downloaded in $($dl.seconds)s (peak $($dl.peakMB) MB)"

  foreach ($case in @(@{ lang = 'ar'; wav = $arWav; script = '[\u0600-\u06FF]' }, @{ lang = 'en'; wav = $enWav; script = '[A-Za-z]' })) {
    $tag = "tx-$id-$($case.lang)"
    $run = Invoke-Cli -CliArgs @('--transcribe-file', $case.wav, '--model', $id, '--repeat', '3', '--json') -Tag $tag
    $json = Last-Json -Text $run.out
    if ($run.exit -ne 0 -or -not $json) {
      Write-Host "  $($case.lang) transcribe FAILED (exit $($run.exit)): $($run.err.Trim())"
      $row["$($case.lang)_error"] = "transcribe failed: $($run.err.Trim())"
      $failed += $id
      continue
    }
    $share = Script-Share -Text $json.text -Pattern $case.script
    $row["$($case.lang)_text"] = $json.text
    $row["$($case.lang)_best_ms"] = $json.best_ms
    $row["$($case.lang)_rtf"] = [math]::Round([double]$json.rtf, 2)
    $row["$($case.lang)_load_ms"] = $json.load_ms
    $row["$($case.lang)_script_share"] = $share
    Write-Host ("  {0}: {1}ms  {2}x realtime  script {3}  {4}" -f $case.lang, $json.best_ms, [math]::Round([double]$json.rtf, 2), $share, $json.text)
    if ($share -lt 0.6) { Write-Host "  $($case.lang) FAILED: text is not in the expected script"; $failed += $id }
    if ([double]$json.rtf -lt 1.0) { Write-Host "  $($case.lang) FAILED: slower than real time"; $failed += $id }
    if ([string]::IsNullOrWhiteSpace($json.text)) { Write-Host "  $($case.lang) FAILED: empty text"; $failed += $id }
  }
  $results += [pscustomobject]$row
}

$results | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $Out 'results.json') -Encoding UTF8
Write-Host "`n==== summary ===="
$results | ForEach-Object {
  $ok = if ($failed -contains $_.model) { 'FAIL' } else { 'ok  ' }
  Write-Host ("{0} {1,-32} dl {2,5}s  ar {3,6}ms  en {4,6}ms" -f $ok, $_.model, $_.download_s, $_.ar_best_ms, $_.en_best_ms)
}
Write-Host "results: $(Join-Path (Resolve-Path $Out) 'results.json')"

if ($failed.Count -gt 0) {
  throw "model proof failed for: $(($failed | Select-Object -Unique) -join ', ')"
}
Write-Host 'model proof passed: every model downloaded, loaded, and transcribed both languages faster than real time'
