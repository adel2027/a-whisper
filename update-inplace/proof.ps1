# Proves the in-app updater end to end, the way the user lives it.
#
# Installs the previous release from the public release page, launches it, lets
# it find the newer version on the public feed, install it in place and come
# back up, and checks that the installed binary is now the new version. Every
# stage is photographed; a version that does not change fails the job.
param(
  [string]$OldVersion = '0.13.13',
  [string]$NewVersion = '0.13.14',
  [string]$Out = 'update-proof',
  [int]$UpdateTimeoutSeconds = 300
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$out = (Resolve-Path $Out).Path

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class U {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int max);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public static IntPtr Find(int pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == (uint)pid && IsWindowVisible(h)) {
        var sb = new StringBuilder(512); GetWindowText(h, sb, 512);
        if (sb.ToString().Contains("A Whisper")) { found = h; return false; }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }
  public static void Click(int x, int y) {
    SetCursorPos(x, y - 6); System.Threading.Thread.Sleep(150);
    SetCursorPos(x, y); System.Threading.Thread.Sleep(500);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); System.Threading.Thread.Sleep(60);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
  }
}
"@

function Shot([string]$Name) {
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size); $g.Dispose()
  $path = Join-Path $out "$Name.png"
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  Write-Host "  shot: $Name.png"
}

function Wait-Window([System.Diagnostics.Process]$proc, [int]$Seconds = 60) {
  for ($i = 0; $i -lt ($Seconds * 2); $i++) {
    Start-Sleep -Milliseconds 500
    if ($proc.HasExited) { continue }
    $h = [U]::Find($proc.Id)
    if ($h -ne [IntPtr]::Zero) { return $h }
  }
  return [IntPtr]::Zero
}

function ProductVersion([string]$Path) {
  try { return (Get-Item $Path).VersionInfo.ProductVersion.Trim() } catch { return '' }
}

$exe = Join-Path $env:LOCALAPPDATA 'A Whisper\a-whisper.exe'

# ---- 1. install the release the user has ----------------------------------
$oldUrl = "https://github.com/adel2027/a-whisper-updates/releases/download/v$OldVersion/A-Whisper_${OldVersion}_x64-setup.exe"
$oldSetup = Join-Path $env:RUNNER_TEMP "old-setup.exe"
Write-Host "downloading $oldUrl"
Invoke-WebRequest -Uri $oldUrl -OutFile $oldSetup -UseBasicParsing
$p = Start-Process -FilePath $oldSetup -ArgumentList '/S' -PassThru -Wait
if ($p.ExitCode -ne 0) { throw "old installer exited with $($p.ExitCode)" }
$before = ProductVersion $exe
Write-Host "installed: $exe (ProductVersion $before)"
if ($before -notlike "$OldVersion*") { throw "expected $OldVersion installed, got '$before'" }
Shot 'update-01-installed-old'

# ---- 2. let it check, then install ----------------------------------------
$app = Start-Process -FilePath $exe -PassThru
$h = Wait-Window $app
if ($h -eq [IntPtr]::Zero) { throw 'no app window after installing the old version' }
[void][U]::ShowWindow($h, 5); [void][U]::SetForegroundWindow($h)
Start-Sleep -Seconds 3
$r = New-Object U+RECT
[void][U]::GetWindowRect($h, [ref]$r)
Write-Host "window: $($r.Left),$($r.Top) - $($r.Right),$($r.Bottom)"
Shot 'update-02-running-old'

# The footer control: Check for updates, then the same control installs.
[void][U]::SetForegroundWindow($h)
Start-Sleep -Milliseconds 500
[U]::Click($r.Right - 96, $r.Bottom - 33)
Start-Sleep -Seconds 6
Shot 'update-03-update-found'

[U]::Click($r.Right - 96, $r.Bottom - 33)
Write-Host 'install pressed; waiting for the app to replace itself and come back'
$deadline = (Get-Date).AddSeconds($UpdateTimeoutSeconds)
$newPid = 0
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 3
  if ($app.HasExited) {
    $again = Get-Process -Name 'a-whisper' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($again) { $newPid = $again.Id; break }
  }
}
Start-Sleep -Seconds 5
Shot 'update-04-after-install'

$after = ProductVersion $exe
Write-Host "installed binary now reports $after"
$running = Get-Process -Name 'a-whisper' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($running) {
  $nh = [U]::Find($running.Id)
  if ($nh -ne [IntPtr]::Zero) { [void][U]::ShowWindow($nh, 5); [void][U]::SetForegroundWindow($nh); Start-Sleep -Seconds 2; Shot 'update-05-running-new' }
}

if ($after -notlike "$NewVersion*") { throw "in-place update did not happen: binary still reports '$after'" }
Write-Host "PASS: $before -> $after, installed by the app itself"
