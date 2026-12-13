# HMMS (Hermes MLX Model Status) installer for Windows. Run it on the PC where you use Hermes:
#   irm https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/windows/install.ps1 | iex
# Uninstall:
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/windows/install.ps1))) -Uninstall
param([switch]$Uninstall)
& {   # own scope: nothing leaks into your PowerShell session when run through iex
$ErrorActionPreference = "Stop"
$RAW = "https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main"
$dir     = Join-Path $env:LOCALAPPDATA "HMMS"
$cfgDir  = Join-Path $env:APPDATA "HMMS"
$cfgPath = Join-Path $cfgDir "config.json"
$lnk     = Join-Path ([Environment]::GetFolderPath("Startup")) "HMMS.lnk"
$ps      = Join-Path $env:WINDIR "System32\WindowsPowerShell\v1.0\powershell.exe"

function Ask($q, $def) {
    if ($def) { $a = Read-Host "$q [$def]" } else { $a = Read-Host $q }
    if ([string]::IsNullOrWhiteSpace($a)) { return $def } else { return $a.Trim() }
}
function YesNo($q, $def) {
    $hint = "y/N"; if ($def) { $hint = "Y/n" }
    $a = Read-Host "$q ($hint)"
    if ([string]::IsNullOrWhiteSpace($a)) { return $def }
    return $a.Trim() -match '^(y|yes)$'
}
function Normalize($s) {
    $s = $s.Trim().TrimEnd("/")
    if ($s -notmatch '^https?://') { $s = "http://$s" }
    if ($s -notmatch '://[^/]+:\d+$') { $s = "${s}:8090" }
    return $s
}
function Stop-Widget {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match 'HMMS\.ps1|ModelState\.ps1' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
function Remove-Legacy {
    # earlier builds were called MODEL STATE
    $old = Join-Path ([Environment]::GetFolderPath("Startup")) "MODEL STATE.lnk"
    if (Test-Path $old) { Remove-Item $old -Force }
    $oldDir = Join-Path $env:LOCALAPPDATA "ModelState"
    if (Test-Path $oldDir) { Remove-Item $oldDir -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($Uninstall) {
    Stop-Widget
    Remove-Item $lnk -Force -ErrorAction SilentlyContinue
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $cfgDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Legacy
    Write-Host "HMMS removed."
    return
}

Write-Host ""
Write-Host "  HMMS  -  Hermes MLX Model Status" -ForegroundColor Cyan
Write-Host "  Live / loading / offloaded LEDs for the models on your MLX or llama.cpp server"
Write-Host ""

# ---- find Hermes and the model server it talks to ----
$hermesHome = @($env:HERMES_HOME, (Join-Path $env:LOCALAPPDATA "hermes"), (Join-Path $env:APPDATA "hermes"), (Join-Path $HOME ".hermes")) |
    Where-Object { $_ -and (Test-Path (Join-Path $_ "config.yaml")) } | Select-Object -First 1
$hermesFound = [bool]$hermesHome -or [bool](Get-Command hermes -ErrorAction SilentlyContinue)
$guess = $null; $source = ""
if ($hermesHome) {
    Write-Host "  Found Hermes settings in $hermesHome"
    $m = Select-String -Path (Join-Path $hermesHome "config.yaml") -Pattern 'base_url:\s*["'']?(https?://[^/\s"'':]+)' | Select-Object -First 1
    if ($m) { $guess = $m.Matches[0].Groups[1].Value + ":8090"; $source = "from your Hermes settings"; Write-Host "  Hermes uses the model server at $($m.Matches[0].Groups[1].Value)" }
}
if (Test-Path $cfgPath) { try { $old = Get-Content $cfgPath -Raw | ConvertFrom-Json; if ($old.server) { $guess = $old.server; $source = "from your last install" } } catch {} }

# ---- the HMMS helper on the model server machine: ask, then check it answers ----
Write-Host ""
Write-Host "  HMMS talks to a small helper on the machine running your models (MLX or llama.cpp), on port 8090."
while ($true) {
    $in = $null
    if ($guess) {
        Write-Host "  Suggested helper address ($source):"
        Write-Host "    $guess" -ForegroundColor White
        if (YesNo "  Use this address?" $true) { $in = $guess }
    }
    if (-not $in) {
        $in = Read-Host "  Type the helper address (for example: http://my-mac.local:8090)"
        if ([string]::IsNullOrWhiteSpace($in)) { continue }
    }
    $server = Normalize $in
    try {
        $st = Invoke-RestMethod "$server/status" -TimeoutSec 6
        $names = ($st.models | ForEach-Object { if ($_.short) { $_.short } else { $_.name } }) -join ", "
        Write-Host "  Connected: $(if ($st.engine) { $st.engine } else { "MLX" }) is $($st.server); models: $names" -ForegroundColor Green
        break
    } catch {
        Write-Host "  Can't reach $server/status ($($_.Exception.Message))" -ForegroundColor Yellow
        Write-Host "  Is the HMMS server part installed on the machine running your models? See https://github.com/mohanad-bahshwan/HMMS#1-on-the-machine-running-your-models"
        if (-not (YesNo "  Type a different address?" $true)) { break }
        $guess = $null
    }
}

# ---- follow Hermes? ----
$follow = $false; $gateway = $false
Write-Host ""
if ($hermesFound) {
    $follow = YesNo "  Show the widget only while Hermes is running (appears with Hermes, disappears when it stops)?" $true
    if ($follow) {
        Write-Host "  Hermes can also run a background gateway, which often runs all the time."
        $gateway = YesNo "  Count the gateway as 'Hermes running' too? (No = only the Hermes CLI or app you open)" $false
    }
} else {
    Write-Host "  Hermes wasn't found on this PC, so the widget will always be shown."
}

# ---- install ----
Stop-Widget
Remove-Legacy
New-Item -ItemType Directory -Force -Path $dir, $cfgDir | Out-Null
Invoke-WebRequest -UseBasicParsing "$RAW/clients/windows/HMMS.ps1" -OutFile (Join-Path $dir "HMMS.ps1")
$cfg = @{}
if (Test-Path $cfgPath) { try { (Get-Content $cfgPath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cfg[$_.Name] = $_.Value } } catch {} }
$cfg.server = $server; $cfg.follow_hermes = $follow; $cfg.hermes_gateway = $gateway
$cfg | ConvertTo-Json | Set-Content -Path $cfgPath -Encoding UTF8

$arg = "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dir\HMMS.ps1`""
$sh  = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$sh.TargetPath = $ps; $sh.Arguments = $arg; $sh.WorkingDirectory = $dir; $sh.WindowStyle = 7; $sh.Save()
Start-Process $ps -ArgumentList $arg -WindowStyle Hidden

Write-Host ""
if ($follow) { Write-Host "  Installed. HMMS starts at login and shows itself whenever Hermes runs." -ForegroundColor Green }
else { Write-Host "  Installed. HMMS starts at login and is showing now." -ForegroundColor Green }
Write-Host "  Run the same line again to change these answers or to update."
Write-Host ""
}
