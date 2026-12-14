# MSMS (Model Server Memory Status): the server part for Windows, for llama.cpp (llama-server).
# Run it in PowerShell on the Windows PC that runs llama.cpp:
#   irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.ps1 | iex
# Uninstall:
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.ps1))) -Uninstall
#
# Installs into %LOCALAPPDATA%\HMMS-Server:
#   status_server.py  the MSMS helper (port 8090) the widgets talk to. It runs llama-server for you
#                     (restarting it if it stops), or only watches one you start yourself.
#   start.ps1         starts the helper; a Startup shortcut runs it at login.
# The helper needs Python 3.8+ (standard library only). The installer offers to install Python and llama.cpp with winget.
param([switch]$Uninstall)
& {   # own scope: nothing leaks into your PowerShell session when run through iex
$ErrorActionPreference = "Stop"
$RAW   = "https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main"
$dir   = Join-Path $env:LOCALAPPDATA "HMMS-Server"
$lnk   = Join-Path ([Environment]::GetFolderPath("Startup")) "HMMS Server.lnk"
$ps    = Join-Path $env:WINDIR "System32\WindowsPowerShell\v1.0\powershell.exe"
$rule  = "HMMS (llama.cpp + helper)"
$utf8  = New-Object System.Text.UTF8Encoding $false
$utf8b = New-Object System.Text.UTF8Encoding $true

function Ask($q, $def) {
    if ($def) { $a = Read-Host "$q [$def]" } else { $a = Read-Host $q }
    if ([string]::IsNullOrWhiteSpace($a)) { return $def } else { return $a.Trim().Trim('"') }
}
function YesNo($q, $def) {
    $hint = "y/N"; if ($def) { $hint = "Y/n" }
    $a = Read-Host "$q ($hint)"
    if ([string]::IsNullOrWhiteSpace($a)) { return $def }
    return $a.Trim() -match '^(y|yes)$'
}
function Port-Url($in, $baseUrl) {
    # "7860" -> same host as $baseUrl on that port; a full address is kept as typed
    $in = "$in".Trim().TrimEnd("/")
    if ($in -match '^\d+$') { return ($baseUrl -replace ':\d+$', '') + ":$in" }
    if ($in -notmatch '^https?://') { $in = "http://$in" }
    return $in
}
function Url-Port($u) { if ($u -match ':(\d+)$') { return $Matches[1] } else { return "" } }
function Say($t, $c) { if ($c) { Write-Host $t -ForegroundColor $c } else { Write-Host $t } }
function Q($s) { return "'" + ($s -replace "'", "''") + "'" }      # single-quoted PowerShell string
function Split-Cmd($s) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($s, '"([^"]*)"|(\S+)')) {
        if ($m.Groups[1].Success) { $out.Add($m.Groups[1].Value) } else { $out.Add($m.Groups[2].Value) }
    }
    return ,$out
}
function Stop-Helper {
    Get-CimInstance Win32_Process -Filter "Name='pythonw.exe' OR Name='python.exe'" |
        Where-Object { $_.CommandLine -like "*HMMS-Server*status_server.py*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $pidFile = Join-Path $dir "server.pid"
    if (Test-Path $pidFile) {
        $id = (Get-Content $pidFile -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($id -match '^\d+$' -and (Get-Process -Id $id -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like "llama*" })) {
            & taskkill.exe /PID $id /T /F 2>$null | Out-Null
        }
    }
}
function Set-Firewall($add, $ports, $progs) {
    $body = "Remove-NetFirewallRule -DisplayName '$rule' -ErrorAction SilentlyContinue"
    if ($add) {
        $body += "; New-NetFirewallRule -DisplayName '$rule' -Direction Inbound -Protocol TCP -LocalPort $($ports -join ',') " +
                 "-RemoteAddress LocalSubnet,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10 -Action Allow -Profile Any | Out-Null"
        # Windows' "allow access?" pop-up, when it is cancelled or only one network type is ticked, leaves inbound BLOCK
        # rules for that program, and a block rule beats every allow rule: drop those for MSMS's own programs only
        foreach ($p in @($progs | Where-Object { $_ })) {
            $q = $p -replace "'", "''"
            # an allow rule for the program itself also stops that pop-up from appearing (and leaving a block rule)
            $body += "; New-NetFirewallRule -DisplayName '$rule' -Direction Inbound -Protocol TCP -Program '$q' -LocalPort $($ports -join ',') " +
                     "-RemoteAddress LocalSubnet,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10 -Action Allow -Profile Any | Out-Null"
            $body += "; Get-NetFirewallApplicationFilter -Program '$q' -ErrorAction SilentlyContinue | " +
                     "Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object { `$_.Direction -eq 'Inbound' -and `$_.Action -eq 'Block' } | " +
                     "Remove-NetFirewallRule -ErrorAction SilentlyContinue"
        }
    }
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($body))
    try { Start-Process $ps -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList "-NoProfile", "-EncodedCommand", $enc; return $true }
    catch { return $false }
}
function Blocked-Programs($progs) {
    # inbound block rules (enabled) on the programs MSMS runs: they make the helper unreachable from other machines
    $hit = @()
    foreach ($p in @($progs | Where-Object { $_ })) {
        $r = @(); try {
            $r = @(Get-NetFirewallApplicationFilter -Program $p -ErrorAction SilentlyContinue | Get-NetFirewallRule -ErrorAction SilentlyContinue |
                   Where-Object { $_.Direction -eq "Inbound" -and $_.Action -eq "Block" -and $_.Enabled -eq "True" })
        } catch {}
        if ($r.Count -gt 0) { $hit += $p }
    }
    return $hit
}
function Rule-Ports {
    try { return @(Get-NetFirewallRule -DisplayName $rule -ErrorAction Stop | Get-NetFirewallPortFilter | ForEach-Object { $_.LocalPort }) | ForEach-Object { "$_" } }
    catch { return @() }
}
function Find-Python {
    $cands = New-Object System.Collections.Generic.List[string]
    if (Get-Command py -ErrorAction SilentlyContinue) {
        try { $p = & py -3 -c "import sys; print(sys.executable)" 2>$null; if ($p) { $cands.Add(([string]$p).Trim()) } } catch {}
    }
    foreach ($n in "python", "python3") {
        $c = Get-Command $n -ErrorAction SilentlyContinue
        if ($c -and $c.Source -notmatch 'WindowsApps') { $cands.Add($c.Source) }   # skip the Microsoft Store stub
    }
    Get-ChildItem "$env:LOCALAPPDATA\Programs\Python\Python3*\python.exe", "$env:ProgramFiles\Python3*\python.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | ForEach-Object { $cands.Add($_.FullName) }
    foreach ($c in $cands) {
        try { if ((& $c -c "import sys; print(sys.version_info >= (3, 8))" 2>$null) -match 'True') { return $c } } catch {}
    }
    return $null
}
function Find-Llama {
    $c = Get-Command llama-server -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $g = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\ggml.llamacpp*\llama-server.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($g) { return $g.FullName }
    return $null
}
function Refresh-Path {
    $env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")
}

# ======================= uninstall =======================
if ($Uninstall) {
    Stop-Helper
    Remove-Item $lnk -Force -ErrorAction SilentlyContinue
    if (Get-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue) {
        Say "  Removing the firewall rule (Windows will ask for permission)..."
        Set-Firewall $false @() @() | Out-Null
    }
    Start-Sleep -Milliseconds 500
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    Say "MSMS server part removed. Start llama-server yourself again the way you did before."
    return
}

Say ""
Say "  MSMS  -  Model Server Memory Status  (server part, llama.cpp on Windows)" Cyan
Say "  Runs your llama-server through MSMS and starts the helper the widgets talk to."
Say ""

# ======================= what we had before =======================
$prev = $null
$prevPath = Join-Path $dir "settings.json"
if (Test-Path $prevPath) { try { $prev = Get-Content $prevPath -Raw | ConvertFrom-Json } catch {} }

$running = @(Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue)
$runPids = $running | ForEach-Object { $_.ProcessId }
$top = $running | Where-Object { $runPids -notcontains $_.ParentProcessId } | Select-Object -First 1   # not a router's child

$exe = $null; $model = $null; $modelsDir = $null; $listen = $null; $port = $null; $extra = @(); $runMax = $null; $runHost = $null
if ($prev) {
    $exe = $prev.llama; $model = $prev.model; $modelsDir = $prev.models_dir; $listen = $prev.listen; $port = $prev.port
    if ($prev.extra) { $extra = @($prev.extra) }
} elseif ($top) {
    Say "  Found a running llama-server (PID $($top.ProcessId)). Reusing its settings."
    $exe = $top.ExecutablePath
    $tok = Split-Cmd $top.CommandLine
    $i = 1
    while ($i -lt $tok.Count) {
        $a = $tok[$i]; $v = $null; if ($i + 1 -lt $tok.Count) { $v = $tok[$i + 1] }
        switch -Regex ($a) {
            '^(-m|--model)$'      { $model = $v; $i += 2; continue }
            '^--models-dir$'      { $modelsDir = $v; $i += 2; continue }
            '^--host$'            { $listen = $v; $runHost = $v; $i += 2; continue }
            '^--port$'            { $port = $v; $i += 2; continue }
            '^--models-max$'      { $runMax = $v; $i += 2; continue }
            default               { $extra += $a; $i += 1 }
        }
    }
}

# ======================= llama-server =======================
if (-not $exe -or -not (Test-Path $exe)) { $exe = Find-Llama }
if (-not $exe) {
    Say "  llama.cpp (llama-server.exe) wasn't found."
    if ((Get-Command winget -ErrorAction SilentlyContinue) -and (YesNo "  Install llama.cpp now with winget?" $true)) {
        & winget install --id ggml.llamacpp -e --accept-source-agreements --accept-package-agreements | Out-Host
        Refresh-Path
        $exe = Find-Llama
    }
    while (-not $exe) {
        $t = Ask "  Full path of llama-server.exe (from https://github.com/ggml-org/llama.cpp/releases)" ""
        if ($t -and (Test-Path $t)) { $exe = (Resolve-Path $t).Path } else { Say "  Not found: $t" Red }
    }
}
Say "  llama-server: $exe"

# ======================= Python for the helper =======================
$python = Find-Python
if (-not $python) {
    Say "  The MSMS helper needs Python 3 (nothing else)."
    if ((Get-Command winget -ErrorAction SilentlyContinue) -and (YesNo "  Install Python 3.12 now with winget?" $true)) {
        & winget install --id Python.Python.3.12 -e --scope user --accept-source-agreements --accept-package-agreements | Out-Host
        Refresh-Path
        $python = Find-Python
    }
    if (-not $python) { throw "Install Python 3 from https://www.python.org/downloads/ (tick 'Add to PATH'), then run this again." }
}
$pythonw = Join-Path (Split-Path $python) "pythonw.exe"
if (-not (Test-Path $pythonw)) { $pythonw = $python }
Say "  Python: $python"

# ======================= how to run it =======================
Say ""
$keep = $false
$maxNow = "1"; if ($prev -and $prev.models_max) { $maxNow = [string]$prev.models_max } elseif ($runMax) { $maxNow = [string]$runMax }
if ($modelsDir -and (Test-Path $modelsDir) -and -not ($prev -and $prev.mode -eq "single")) {
    Say "  Your setup now: router mode, models in $modelsDir (up to $maxNow loaded at once)."
    if (YesNo "  Keep it that way?" $true) { $keep = $true; $mode = "router"; $modelsMax = $maxNow }
} elseif ($model -and (Test-Path $model)) {
    Say "  Your setup now: one model, $model"
    if (YesNo "  Keep it that way?" $true) { $keep = $true; $mode = "single"; $modelsDir = Split-Path $model; $modelsMax = "1" }
}
if (-not $keep) {
Say "  How should llama-server run?"
Say "    1) Router mode (recommended): every .gguf in a folder shows in the pill; load and offload any of them."
Say "    2) One model file, like 'llama-server -m model.gguf'. The pill shows it live or dead."
$modeDef = "1"; if (($prev -and $prev.mode -eq "single") -or ($model -and -not $modelsDir)) { $modeDef = "2" }
$mode = "router"; if ((Ask "  Choose 1 or 2" $modeDef) -eq "2") { $mode = "single" }

if ($mode -eq "router") {
    if (-not $modelsDir -and $model) { $modelsDir = Split-Path $model }
    if (-not $modelsDir) { $modelsDir = Join-Path $env:USERPROFILE "models" }
    while ($true) {
        $modelsDir = Ask "  Folder with your .gguf models" $modelsDir
        $ggufs = @(Get-ChildItem $modelsDir -Recurse -Depth 1 -Filter *.gguf -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch 'mmproj' })
        if ($ggufs.Count -gt 0) {
            Say "  Found $($ggufs.Count) model(s): $((($ggufs | Select-Object -First 6).BaseName) -join ', ')$(if ($ggufs.Count -gt 6) { ', ...' })"
            break
        }
        Say "  No .gguf files in $modelsDir" Red
        if (-not (YesNo "  Pick another folder?" $true)) { break }
    }
    $modelsMax = Ask "  How many models may be loaded at once? (1 = loading one unloads the other)" $maxNow
} else {
    while ($true) {
        $model = Ask "  Model file (.gguf)" $model
        if ($model -and (Test-Path $model)) { $model = (Resolve-Path $model).Path; break }
        Say "  Not found: $model" Red
    }
    $modelsDir = Split-Path $model
    $modelsMax = "1"
}
}

$managed = $true
if ($top -or $prev) {
    $mDef = $true; if ($prev) { $mDef = [bool]$prev.managed }
    Say ""
    Say "  Who starts and stops llama-server?"
    Say "    Yes = MSMS runs it: load, offload, restart and stop from the pill; it starts at login."
    if ($top -and -not ($prev -and $prev.managed)) { Say "          (closes the llama-server running now, PID $($top.ProcessId), and starts it the same way)" }
    Say "    No  = you or your own scripts / agents keep starting it. MSMS only watches and never"
    Say "          starts, stops or restarts it. Pick this if something else already manages llama-server."
    $managed = YesNo "  Let MSMS run llama-server?" $mDef
}

# ======================= address =======================
function Ip-Label($ip) {
    if ($ip -match '^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.') { return "Tailscale" }
    if ($ip -match '^(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[01])\.)') { return "home / office network (LAN)" }
    if ($ip -like '169.254.*') { return "link-local (usually not useful)" }
    return "other network (make sure it's not public)"
}
$ipList = New-Object System.Collections.ArrayList; $lblList = New-Object System.Collections.ArrayList
if ($listen) { [void]$ipList.Add([string]$listen); [void]$lblList.Add("your current setting") }
$found = @()
$ts = "$env:ProgramFiles\Tailscale\tailscale.exe"
if (Test-Path $ts) { try { $found += @(& $ts ip -4 2>$null) } catch {} }
# real network cards only: WSL, Hyper-V, Docker, VirtualBox and VMware make private-looking addresses that no
# other machine can reach. The card with a gateway (your router) goes first.
$lanIps = @()
try {
    $gw = @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.IPv4DefaultGateway } | ForEach-Object { $_.InterfaceIndex })
    $virt = 'vEthernet|WSL|Hyper-V|VirtualBox|VMware|Docker|Loopback|Bluetooth|Npcap|TAP-|Tailscale|ZeroTier|Default Switch'
    $lanIps = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.InterfaceAlias -notmatch $virt } |
        Sort-Object @{ Expression = { if ($gw -contains $_.InterfaceIndex) { 0 } else { 1 } } } |
        ForEach-Object { $_.IPAddress })
    $found += $lanIps
} catch {}
foreach ($ip in $found) {
    $ip = "$ip".Trim()
    if ($ip -match '^\d+\.\d+\.\d+\.\d+$' -and -not $ipList.Contains($ip)) { [void]$ipList.Add($ip); [void]$lblList.Add((Ip-Label $ip)) }
}
if (-not $ipList.Contains("0.0.0.0")) { [void]$ipList.Add("0.0.0.0"); [void]$lblList.Add("all networks of this PC: LAN and Tailscale (recommended)") }
if (-not $ipList.Contains("127.0.0.1")) { [void]$ipList.Add("127.0.0.1"); [void]$lblList.Add("this PC only (Hermes must run here too)") }
$defIp = 1
if (-not $listen) { $defIp = $ipList.IndexOf("0.0.0.0") + 1 }
elseif ($listen -notin @("0.0.0.0", "127.0.0.1", "::", "[::]") -and ($found | ForEach-Object { "$_".Trim() }) -notcontains [string]$listen) {
    # the saved address isn't on a real network card any more (or never was, e.g. a WSL / Hyper-V one)
    $lblList[0] = "your current setting: NOT reachable from other machines"; $defIp = $ipList.IndexOf("0.0.0.0") + 1
}
Say ""
Say "  The address must be reachable from the machines running Hermes (a Tailscale or LAN address)."
Say "  Anyone who can reach it can see and switch your models, so don't use a public address."
$nIp = $ipList.Count + 1
while ($true) {
    if ($managed) { Say "  Which address should llama-server and the MSMS helper listen on?" }
    else { Say "  Which address should the MSMS helper listen on? Pick the one your Hermes computer can reach." }
    for ($i = 0; $i -lt $ipList.Count; $i++) {
        Write-Host ("    {0}) " -f ($i + 1)) -NoNewline; Write-Host $ipList[$i] -ForegroundColor White -NoNewline; Write-Host "  -  $($lblList[$i])"
    }
    Say "    $nIp) Enter an address manually"
    $choice = Ask "  Choose 1-$nIp" "$defIp"
    $num = 0
    if (-not [int]::TryParse($choice, [ref]$num) -or $num -lt 1 -or $num -gt $nIp) { Say "  Type a number from 1 to $nIp." Yellow; continue }
    if ($num -lt $nIp) { $listen = $ipList[$num - 1]; break }
    $t = Ask "  Address to listen on" ""
    if ($t) { $listen = $t; break }
}
# 0.0.0.0 means "every address": connect locally through 127.0.0.1, tell others the LAN / Tailscale address
$local = $listen; $reach = $listen
if ($listen -in @("0.0.0.0", "::", "[::]")) {
    $local = "127.0.0.1"; $reach = $env:COMPUTERNAME
    if ($lanIps.Count -gt 0) { $reach = [string]$lanIps[0] }       # Linux can't look up a Windows PC name
    $ts = "$env:ProgramFiles\Tailscale\tailscale.exe"
    if (Test-Path $ts) { try { $t = (& $ts ip -4 2>$null | Select-Object -First 1); if ($t) { $reach = "$t".Trim() } } catch {} }
}
if (-not $port) { $port = "8080" }
$serverUrl = $null
if ($managed) {
    $port  = Ask "  llama-server port" $port
} else {
    # watch only: llama-server is started by you (or your scripts); just find where it answers
    $tries = @()
    if ($prev -and $prev.server_url) { $tries += [string]$prev.server_url }
    if ($runHost -and $runHost -notin @("0.0.0.0", "::", "[::]", "localhost")) { $tries += "http://${runHost}:$port" }
    $tries += "http://127.0.0.1:$port"
    if ($listen -notin @("0.0.0.0", "127.0.0.1")) { $tries += "http://${listen}:$port" }
    $serverUrl = $tries[0]
    foreach ($u in $tries) {
        try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 "$u/health" | Out-Null; $serverUrl = $u; break }
        catch { if ($_.Exception.Response) { $serverUrl = $u; break } }
    }
    while ($true) {
        $pin = Ask "  llama-server port (or a full address)" (Url-Port $serverUrl)
        $serverUrl = Port-Url $pin $serverUrl
        try { Invoke-RestMethod -TimeoutSec 4 "$serverUrl/health" | Out-Null; Say "  llama-server answers at $serverUrl" Green; break }
        catch {
            if ($_.Exception.Response) { Say "  llama-server answers at $serverUrl (still loading)" Green; break }
            Say "  Nothing answers at $serverUrl right now." Yellow
            if (YesNo "  Use it anyway? (fine if llama-server isn't running right now)" $true) { break }
        }
    }
    if ($serverUrl -match ':(\d+)$') { $port = $Matches[1] }
}
$hDef = "8090"; if ($prev -and $prev.hport) { $hDef = [string]$prev.hport }
$hport = Ask "  MSMS helper port" $hDef
if ($managed) {
    $extraStr = Ask "  Extra llama-server options (e.g. -ngl 99 -c 8192), Enter for none" (($extra | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join " ")
    $extra = @(); if ($extraStr) { $extra = @(Split-Cmd $extraStr) }
}
if (-not $serverUrl) { $serverUrl = "http://${local}:$port" }

# ======================= extra services: A1111 / Forge, ComfyUI, SillyTavern =======================
function Url-Answers($u, $path) {
    try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 "$u$path"; return [int]$r.StatusCode }
    catch { if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode } else { return 0 } }
}
function Find-AppRoot($leaves, $marker) {
    # folder of a running app, found from its python command line, e.g. "...\venv\Scripts\python.exe launch.py"
    foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe'" -ErrorAction SilentlyContinue)) {
        if (-not $p.CommandLine) { continue }
        $bases = @()
        if ($p.ExecutablePath) {
            $d = Split-Path $p.ExecutablePath
            for ($j = 0; $j -lt 4 -and $d; $j++) { $bases += $d; $d = Split-Path $d }
        }
        foreach ($t in @(Split-Cmd $p.CommandLine)) {
            if ($leaves -notcontains (Split-Path $t -Leaf)) { continue }
            $cands = @(); if ([IO.Path]::IsPathRooted($t)) { $cands += $t } else { foreach ($b0 in $bases) { $cands += (Join-Path $b0 $t) } }
            foreach ($c in $cands) {
                $root = Split-Path $c
                if ((Test-Path $c) -and (Test-Path (Join-Path $root $marker))) { return $root }
            }
        }
    }
    return $null
}
$svcPath = Join-Path $dir "services.json"
$oldSvc = @()
if (Test-Path $svcPath) { try { $oldSvc = @(Get-Content $svcPath -Raw | ConvertFrom-Json) } catch {} }
$kinds = @(
    @{ kind = "a1111"; title = "Stable Diffusion: A1111 / Forge"; name = "A1111"; url = "http://127.0.0.1:7860"; probe = "/sdapi/v1/sd-models"
       leaves = @("launch.py", "webui.py"); marker = "webui.py"; sub = "models\Stable-diffusion"; dirq = "Folder with your Stable Diffusion models" },
    @{ kind = "comfyui"; title = "ComfyUI"; name = "ComfyUI"; url = "http://127.0.0.1:8188"; probe = "/system_stats"
       leaves = @("main.py"); marker = "custom_nodes"; sub = "models\checkpoints"; dirq = "Folder with your ComfyUI checkpoints" },
    @{ kind = "sillytavern"; title = "SillyTavern"; name = "SillyTavern"; url = "http://127.0.0.1:8000"; probe = "/" }
)
$seen = @{}
foreach ($k in $kinds) { $seen[$k.kind] = ((Url-Answers $k.url $k.probe) -gt 0) }
$anyNow = ($seen.Values -contains $true) -or ($oldSvc.Count -gt 0)
Say ""
Say "  MSMS can also show Stable Diffusion (A1111 / Forge), ComfyUI and SillyTavern on the pill."
$services = New-Object System.Collections.ArrayList
if (YesNo "  Do you also run any of these on this computer: A1111 / Forge, ComfyUI or SillyTavern?" $anyNow) {
    foreach ($k in $kinds) {
        $prevK = @($oldSvc | Where-Object { $_.kind -eq $k.kind }) | Select-Object -First 1
        $def = [bool]$prevK -or $seen[$k.kind]
        $hint = ""; if ($seen[$k.kind]) { $hint = " (it's running now)" }
        Say ""
        if (-not (YesNo "  Add $($k.title)$hint?" $def)) { continue }
        $u = $k.url; if ($prevK -and $prevK.url) { $u = [string]$prevK.url }
        while ($true) {
            $pin = Ask "    $($k.name) port (or a full address)" (Url-Port $u)
            $u = Port-Url $pin $u
            $code = Url-Answers $u $k.probe
            if ($code -eq 200) { Say "    $($k.name) answers at $u" Green; break }
            if ($k.kind -eq "a1111" -and $code -gt 0) {
                Say "    A1111 answers, but its API is off. Add --api to COMMANDLINE_ARGS in webui-user.bat," Yellow
                Say "    or MSMS can only list the models, not see or switch the loaded one." Yellow
                break
            }
            if ($code -gt 0) { break }
            Say "    Nothing answers at $u right now." Yellow
            if (YesNo "    Use it anyway? (fine if $($k.name) isn't running right now)" $true) { break }
        }
        $md = ""
        if ($k.sub) {
            if ($prevK -and $prevK.models_dir) { $md = [string]$prevK.models_dir }
            else {
                $r = Find-AppRoot $k.leaves $k.marker
                if ($r) { $md = Join-Path $r $k.sub }
                else {
                    foreach ($c in @((Join-Path $HOME "stable-diffusion-webui\$($k.sub)"), (Join-Path $HOME "ComfyUI\$($k.sub)"), "C:\stable-diffusion-webui\$($k.sub)", "C:\ComfyUI\$($k.sub)")) {
                        if ((Test-Path $c) -and $c -like "*$($k.sub)") { $md = $c; break }
                    }
                }
            }
            while ($true) {
                $md = Ask "    $($k.dirq) (Enter to skip)" $md
                if (-not $md) { break }
                $n = @(Get-ChildItem $md -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in ".safetensors", ".ckpt", ".gguf", ".sft" }).Count
                if ($n -gt 0) { Say "    Found $n model file(s)." Green; break }
                Say "    No model files in $md" Yellow
                if (-not (YesNo "    Pick another folder?" $true)) { break }
                $md = ""
            }
        }
        [void]$services.Add([ordered]@{ kind = $k.kind; name = $k.name; url = $u; models_dir = $md })
    }
}

# ======================= files =======================
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Stop-Helper
Invoke-WebRequest -UseBasicParsing "$RAW/server/status_server.py" -OutFile (Join-Path $dir "status_server.py")

$cmd = New-Object System.Collections.Generic.List[string]
$cmd.Add($exe)
if ($mode -eq "router") { $cmd.Add("--models-dir"); $cmd.Add($modelsDir); $cmd.Add("--models-max"); $cmd.Add($modelsMax) }
else { $cmd.Add("-m"); $cmd.Add($model) }
$cmd.Add("--host"); $cmd.Add($listen); $cmd.Add("--port"); $cmd.Add($port)
foreach ($e in $extra) { $cmd.Add($e) }
[IO.File]::WriteAllText($svcPath, (ConvertTo-Json -InputObject @($services.ToArray()) -Depth 3), $utf8)
[IO.File]::WriteAllText((Join-Path $dir "server-cmd.json"), (ConvertTo-Json -InputObject ([string[]]$cmd.ToArray()) -Compress), $utf8)

$settings = [ordered]@{ engine = "llamacpp"; llama = $exe; mode = $mode; model = $model; models_dir = $modelsDir; models_max = $modelsMax
                        listen = $listen; port = $port; hport = $hport; extra = $extra; managed = $managed; server_url = $serverUrl }
[IO.File]::WriteAllText($prevPath, ($settings | ConvertTo-Json), $utf8)

$manager = "none"; if ($managed) { $manager = "supervisor" }
$mmax = ""; if ($mode -eq "router") { $mmax = $modelsMax }
$start = @"
# Starts the MSMS helper (written by the MSMS server installer; run it again to change settings).
`$env:HMMS_BACKEND = 'llamacpp'
`$env:HMMS_MANAGER = $(Q $manager)
`$env:HMMS_HOST = $(Q $listen)
`$env:HMMS_PORT = $(Q $hport)
`$env:HMMS_SERVER_URL = $(Q $serverUrl)
`$env:HMMS_MODELS_DIR = $(Q $modelsDir)
`$env:HMMS_MODELS_MAX = $(Q $mmax)
`$env:HMMS_SERVER_CMD_FILE = $(Q (Join-Path $dir 'server-cmd.json'))
Get-CimInstance Win32_Process -Filter "Name='pythonw.exe' OR Name='python.exe'" |
    Where-Object { `$_.CommandLine -like '*HMMS-Server*status_server.py*' } |
    ForEach-Object { Stop-Process -Id `$_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 500
Start-Process -FilePath $(Q $pythonw) -ArgumentList $(Q ('"' + (Join-Path $dir 'status_server.py') + '"')) -WorkingDirectory $(Q $dir) -WindowStyle Hidden
"@
$startPath = Join-Path $dir "start.ps1"
[IO.File]::WriteAllText($startPath, $start, $utf8b)

$sh = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$sh.TargetPath = $ps
$sh.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$startPath`""
$sh.WorkingDirectory = $dir
$sh.WindowStyle = 7
$sh.Description = "MSMS server part (llama.cpp)"
$sh.Save()

# ======================= firewall =======================
$fwPorts = @([string]$hport); if ($managed) { $fwPorts = @([string]$port, [string]$hport) }
$progs = @($python, $pythonw); if ($managed) { $progs += $exe }
$progs = @($progs | Where-Object { $_ } | Sort-Object -Unique)
if ($listen -ne "127.0.0.1") {
    $have = @(Rule-Ports); $miss = @($fwPorts | Where-Object { $have -notcontains $_ })
    $blocked = @(Blocked-Programs $progs)
    if ($miss.Count -gt 0 -or $blocked.Count -gt 0) {
        Say ""
        if ($miss.Count -gt 0) { Say "  Windows Firewall blocks other machines from reaching port(s) $($fwPorts -join ' and ')." }
        foreach ($b in $blocked) { Say "  Windows Firewall has a rule that blocks $b (left by a cancelled 'allow access?' pop-up)." }
        if (YesNo "  Fix it: allow those ports from your LAN and Tailscale only? (Windows will ask for permission)" $true) {
            $ok = Set-Firewall $true $fwPorts $progs
            $have = @(Rule-Ports); $miss = @($fwPorts | Where-Object { $have -notcontains $_ })
            if (-not $ok -or $miss.Count -gt 0) { Say "  The firewall wasn't changed. If the widget can't connect, allow TCP port(s) $($fwPorts -join ' and ') in Windows Firewall." Yellow }
            elseif (@(Blocked-Programs $progs).Count -gt 0) { Say "  A block rule on Python / llama-server is still there: remove it in 'Windows Defender Firewall with Advanced Security' > Inbound Rules." Yellow }
            else { Say "  Firewall: other machines on your LAN and Tailscale can reach port(s) $($fwPorts -join ' and ')." Green }
        }
    }
}

# ======================= start =======================
if ($managed -and $top) {
    Say "  Closing the llama-server you started (PID $($top.ProcessId))..."
    & taskkill.exe /PID $top.ProcessId /T /F 2>$null | Out-Null
    Start-Sleep -Seconds 1
}
& $ps -NoProfile -ExecutionPolicy Bypass -File $startPath

Say ""
if ($managed) { Write-Host -NoNewline "  Starting llama-server " } else { Write-Host -NoNewline "  Starting the MSMS helper " }
$st = $null
for ($i = 0; $i -lt 90; $i++) {
    try {
        $st = Invoke-RestMethod -TimeoutSec 3 "http://${local}:$hport/status"
        if (-not $managed -and $st) { break }
        if ($st.server -eq "up" -and ($mode -eq "router" -or @($st.models | Where-Object { $_.state -eq "live" }).Count -gt 0)) { break }
    } catch {}
    Write-Host -NoNewline "."
    Start-Sleep -Seconds 2
}
Say ""
if ($st -and $st.server -eq "up") {
    Say "  MSMS server part is running." Green
    $ids = @($st.models | ForEach-Object { $_.id })
    if ($mode -eq "router" -and $ids.Count -gt 0) {
        Say ""
        Say "  In router mode, Hermes picks the model by name. Set Hermes's model to one of these:"
        $ids | ForEach-Object { Say "    $_" }
    }
} elseif (-not $managed -and $st) {
    Say "  MSMS helper is running. It shows llama-server as '$($st.server)' until your llama-server answers at $serverUrl." Green
} else {
    Say "  Installed, but llama-server isn't answering yet. Logs: $dir\llama-server.log and $dir\helper.log" Yellow
}
Say ""
if ($managed) { Say "  Point Hermes at:      http://${reach}:$port/v1" }
Say "  MSMS helper address:  http://${reach}:$hport"
Say ""
Say "  Now, on each machine where you use Hermes, run ONE line:"
Say "    Linux:                 curl -fsSL $RAW/clients/linux/install.sh | bash"
Say "    Windows (PowerShell):  irm $RAW/clients/windows/install.ps1 | iex"
Say ""
if (-not $managed) {
    Say "  Watch only: MSMS never starts, stops or restarts llama-server; you and your scripts stay in charge." Yellow
    if ($prev -and $prev.managed) { Say "  MSMS stopped the llama-server it used to run. Start llama-server your usual way (or let your scripts do it)." Yellow }
    if ($mode -eq "router") { Say "  In router mode you can still load / offload models from the pill (through llama-server's own API)." Yellow }
}
}
