# Prove the shipped app updates itself from the real public feed.
#
# Downloads the older installer (0.10.4) from this repo's own Actions artifact,
# installs it, launches it on real Windows, waits for the app itself to notice
# 0.10.5 on https://github.com/adel2027/a-whisper-updates, screenshots that
# notice, clicks it, and checks the installed version actually changed. The
# screenshots are then published as assets on the feed release so they can be
# picked up afterwards.
$ErrorActionPreference = 'Stop'

$repo = $env:GITHUB_REPOSITORY
$feed = 'adel2027/a-whisper-updates'
$oldVersion = if ($env:OLD_VERSION) { $env:OLD_VERSION } else { '0.10.4' }
$newVersion = if ($env:NEW_VERSION) { $env:NEW_VERSION } else { '0.10.5' }
$out = Join-Path $env:RUNNER_TEMP 'smoke'
New-Item -ItemType Directory -Force -Path $out | Out-Null

function Step($t) { Write-Host "`n=== $t ===" -ForegroundColor Cyan }
$gh = @{ Authorization = "Bearer $env:GITHUB_TOKEN"; 'X-GitHub-Api-Version' = '2022-11-28'; Accept = 'application/vnd.github+json' }

Step "Fetch the v$oldVersion installer from the artifact"
$arts = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/actions/artifacts?name=a-whisper-v2&per_page=30" -Headers $gh
$art = $arts.artifacts | Where-Object { -not $_.expired } | Sort-Object created_at -Descending | Select-Object -First 1
if (-not $art) { throw 'no a-whisper-v2 artifact available' }
Write-Host "  $($art.name) from run $($art.workflow_run.id), created $($art.created_at)"
$zip = Join-Path $env:RUNNER_TEMP 'v1.zip'
Invoke-WebRequest -Uri $art.archive_download_url -Headers $gh -OutFile $zip
$dir = Join-Path $env:RUNNER_TEMP 'v1'
Expand-Archive -Path $zip -DestinationPath $dir -Force
$oldExe = Get-ChildItem $dir -Recurse -Filter '*setup*.exe' | Select-Object -First 1
if (-not $oldExe) { throw 'no installer inside the artifact' }
Write-Host "  $($oldExe.Name) ($([math]::Round($oldExe.Length/1MB,1)) MB)"

Step "Install v$oldVersion"
$p = Start-Process -FilePath $oldExe.FullName -ArgumentList '/S' -PassThru -Wait
if ($p.ExitCode -ne 0) { throw "installer exited with $($p.ExitCode)" }
$appExe = Join-Path (Join-Path $env:LOCALAPPDATA 'A Whisper') 'a-whisper.exe'
if (-not (Test-Path $appExe)) { throw "not installed at $appExe" }
Write-Host "  installed: $((Get-Item $appExe).VersionInfo.FileVersion) / $((Get-Item $appExe).VersionInfo.ProductName)"

Step 'Launch it'
$app = Start-Process -FilePath $appExe -PassThru

Add-Type @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public class WindowScan {
  delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hWnd, StringBuilder s, int max);
  public static List<string> All() {
    var list = new List<string>();
    EnumWindows((h, p) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      var sb = new StringBuilder(512); GetWindowText(h, sb, 512);
      var title = sb.ToString();
      if (title.Length > 0) list.Add(pid + "|" + (IsWindowVisible(h) ? "shown" : "hidden") + "|" + h.ToInt64() + "|" + title);
      return true;
    }, IntPtr.Zero);
    return list;
  }
}
"@
$handle = 0; $title = ''; $seen = @()
for ($i = 0; $i -lt 60; $i++) {
  Start-Sleep -Seconds 2
  $app.Refresh()
  if ($app.HasExited) { throw "the app exited during startup with $($app.ExitCode)" }
  $seen = [WindowScan]::All() | Where-Object { $_ -like "$($app.Id)|*" }
  $hit = $seen | Where-Object { $_ -like '*|shown|*' -and $_ -like '*A Whisper*' } | Select-Object -First 1
  if ($hit) { $parts = $hit -split '\|', 4; $handle = [int64]$parts[2]; $title = $parts[3]; break }
}
$seen | ForEach-Object { Write-Host "  window: $_" }
if ($handle -eq 0) { throw 'the app never opened a visible window named A Whisper' }
Write-Host "  window title: $title"

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class W {
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
"@
function Shot([string]$name) {
  [void][W]::ShowWindow([IntPtr][int64]$handle, 5)
  [void][W]::SetForegroundWindow([IntPtr][int64]$handle)
  Start-Sleep -Milliseconds 800
  $r = New-Object W+RECT
  [void][W]::GetWindowRect([IntPtr][int64]$handle, [ref]$r)
  $w = $r.Right - $r.Left; $hh = $r.Bottom - $r.Top
  if ($w -le 0 -or $hh -le 0) { Write-Host "  (no rect for $name)"; return }
  $bmp = New-Object System.Drawing.Bitmap $w, $hh
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
  $g.Dispose(); $bmp.Save((Join-Path $out $name), [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  Write-Host "  captured $name"
}
Shot 'windows-v1-running.png'

Step "Asking the app to check for updates"
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$rootEl = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr][int64]$handle)

# This older build does not check on its own, so press its own update button
# first. Anything whose name mentions checking for updates counts.
function Find-ByNameLike([string]$pattern) {
  $all = $rootEl.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($e in $all) {
    $n = $e.Current.Name
    if ($n -and $n -match $pattern) { return $e }
  }
  return $null
}
function Invoke-Check {
  $btn = Find-ByNameLike 'Check for updates'
  if (-not $btn) { Write-Host '  no update button visible'; return $false }
  try {
    $btn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Write-Host "  pressed: $($btn.Current.Name)"
    return $true
  } catch {
    # some footers expose it as clickable text rather than a button
    try { $btn.SetFocus(); [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]0) | Out-Null } catch {}
    Write-Host "  could not invoke '$($btn.Current.Name)'"
    return $false
  }
}
[void](Invoke-Check)

Step "Waiting for the app to offer v$newVersion from the public feed"
$cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Update available')
$chip = $null
$end = (Get-Date).AddSeconds(240)
$nextNudge = (Get-Date).AddSeconds(30)
while ((Get-Date) -lt $end -and -not $chip) {
  $chip = $rootEl.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
  if (-not $chip) {
    if ((Get-Date) -ge $nextNudge) { [void](Invoke-Check); $nextNudge = (Get-Date).AddSeconds(60) }
    Start-Sleep -Seconds 3
  }
}
if (-not $chip) {
  Shot 'windows-v1-no-notice.png'
  $all = $rootEl.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($e in $all) { $n = $e.Current.Name; if ($n -match 'pdate|ersion|v0\.') { Write-Host "  showing: $n" } }
  throw 'the app never offered the update from the public feed'
}
Write-Host "  the app is offering: $($chip.Current.Name)"
Shot 'windows-v1-update-available.png'

Step 'Clicking it'
$chip.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
Start-Sleep -Seconds 8
Shot 'windows-v1-downloading.png'

Step "Waiting for the installed version to become v$newVersion"
$changed = $false
for ($i = 0; $i -lt 90; $i++) {
  Start-Sleep -Seconds 4
  $v = (Get-Item $appExe -ErrorAction SilentlyContinue).VersionInfo.FileVersion
  if ($v -like "$newVersion*") { $changed = $true; break }
}
$final = (Get-Item $appExe).VersionInfo.FileVersion
Write-Host "  installed version now: $final"
Start-Sleep -Seconds 12
$again = Get-Process -Name 'a-whisper' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($again) {
  $seen = [WindowScan]::All() | Where-Object { $_ -like "$($again.Id)|*" -and $_ -like '*|shown|*' -and $_ -like '*A Whisper*' } | Select-Object -First 1
  if ($seen) { $handle = [int64](($seen -split '\|', 4)[2]) }
  Shot 'windows-v2-after-update.png'
  Write-Host "  running again: pid $($again.Id)"
}
Get-Process -Name 'a-whisper' -ErrorAction SilentlyContinue | Stop-Process -Force
if (-not $changed) { throw "the app did not update itself: still $final" }
Write-Host "UPDATE PROVEN ON THE PUBLIC FEED: v$oldVersion updated itself to $final"

Step 'Publish the screenshots on the feed release'
$fh = @{ Authorization = "Bearer $env:UPDATES_TOKEN"; 'X-GitHub-Api-Version' = '2022-11-28'; Accept = 'application/vnd.github+json' }
$release = Invoke-RestMethod -Uri "https://api.github.com/repos/$feed/releases/tags/v$newVersion" -Headers $fh
$uploadUrl = ($release.upload_url -replace '\{.*$', '')
foreach ($png in Get-ChildItem $out -Filter '*.png') {
  $bytes = [System.IO.File]::ReadAllBytes($png.FullName)
  $u = $uploadUrl + "?name=$([uri]::EscapeDataString($png.Name))"
  try {
    $r = Invoke-RestMethod -Method POST -Uri $u -Headers $fh -ContentType 'image/png' -Body $bytes
    Write-Host "  uploaded $($png.Name): $($r.browser_download_url)"
  } catch { Write-Host "  could not upload $($png.Name): $($_.Exception.Message)" }
}
Write-Host "release: $($release.html_url)"
