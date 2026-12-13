# MSMS (Model Server Memory Status) installer for Windows. Run it on the PC where you use Hermes:
#   irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/windows/install.ps1 | iex
# Uninstall:
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/windows/install.ps1))) -Uninstall
param([switch]$Uninstall)
& {   # own scope: nothing leaks into your PowerShell session when run through iex
$ErrorActionPreference = "Stop"
$RAW = "https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main"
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
    Write-Host "MSMS removed."
    return
}

Write-Host ""
Write-Host "  MSMS  -  Model Server Memory Status" -ForegroundColor Cyan
Write-Host "  Live / loading / offloaded LEDs for the models on your MLX or llama.cpp server"
Write-Host ""

# ---- find Hermes and every model server it uses ----
$hermesHome = @($env:HERMES_HOME, (Join-Path $env:LOCALAPPDATA "hermes"), (Join-Path $env:APPDATA "hermes"), (Join-Path $HOME ".hermes")) |
    Where-Object { $_ -and (Test-Path (Join-Path $_ "config.yaml")) } | Select-Object -First 1
$hermesFound = [bool]$hermesHome -or [bool](Get-Command hermes -ErrorAction SilentlyContinue)
$hfiles = @()
if ($hermesHome) {
    Write-Host "  Found Hermes settings in $hermesHome"
    $hfiles += (Join-Path $hermesHome "config.yaml")
    if (Test-Path (Join-Path $hermesHome ".env")) { $hfiles += (Join-Path $hermesHome ".env") }
}
$lastServer = @()
if (Test-Path $cfgPath) {
    try {
        $old = Get-Content $cfgPath -Raw | ConvertFrom-Json
        if ($old.servers) { foreach ($e in @($old.servers)) { if ($e -is [string]) { $lastServer += $e } elseif ($e.url) { $lastServer += [string]$e.url } } }
        if ($lastServer.Count -eq 0 -and $old.server) { $lastServer = @([string]$old.server) }
    } catch {}
}

# Every model server address in Hermes's settings (plus the last install), each checked for the MSMS helper.
function Get-Servers($files, $last) {
    $skip = @("openrouter.ai","openai.com","anthropic.com","nousresearch.com","googleapis.com","google.com","groq.com","together.xyz",
        "together.ai","deepseek.com","mistral.ai","x.ai","fireworks.ai","huggingface.co","github.com","githubusercontent.com",
        "perplexity.ai","cohere.ai","cohere.com","azure.com","amazonaws.com","nvidia.com","z.ai","moonshot.ai","moonshot.cn",
        "minimax.io","minimaxi.com","kimi.com","bigmodel.cn","dashscope.aliyuncs.com","ngrok.io","elevenlabs.io","exa.ai",
        "tavily.com","firecrawl.dev","browserbase.com","fal.ai","brave.com","serper.dev","duckduckgo.com","wikipedia.org",
        "telegram.org","discord.com","slack.com","whatsapp.net","honcho.dev","modal.com","daytona.io","e2b.dev")
    $urlRe = 'https?://(\[[0-9a-fA-F:]+\]|[A-Za-z0-9._-]+)(?::\d+)?'
    $found = [ordered]@{}
    $add = {
        param($h, $label)
        $k = $h.ToLower()
        foreach ($d in $skip) { if ($k -eq $d -or $k.EndsWith("." + $d)) { return } }
        if (-not $found.Contains($k)) { $found[$k] = [pscustomobject]@{ host = $h; labels = (New-Object System.Collections.ArrayList) } }
        if ($label -and -not $found[$k].labels.Contains($label)) { [void]$found[$k].labels.Add($label) }
    }
    foreach ($f in $files) {
        $text = @(Get-Content -LiteralPath $f -Encoding UTF8 -ErrorAction SilentlyContinue)
        if ($f -notmatch '\.ya?ml$') {
            foreach ($ln in $text) {
                if ($ln -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$' -and $ln.TrimStart() -notlike '#*') {
                    $k = $Matches[1]
                    foreach ($u in [regex]::Matches($Matches[2], $urlRe)) { & $add $u.Groups[1].Value $k }
                }
            }
            continue
        }
        $rows = @()
        foreach ($ln in $text) {
            if (-not $ln.Trim() -or $ln.TrimStart().StartsWith("#")) { $rows += ,$null; continue }
            $ind = $ln.Length - $ln.TrimStart(' ').Length; $s = $ln.Trim(); $item = $false
            if ($s.StartsWith("- ")) { $item = $true; $s = $s.Substring(2).TrimStart(); $ind += 2 }
            $key = $null; $val = $s
            if ($s -notmatch '^https?:' -and $s -match '^([^:\s][^:]*?):(?:\s+(.*))?$') { $key = $Matches[1].Trim().Trim('"', "'"); $val = "$($Matches[2])".Trim() }
            $rows += ,@($ind, $key, $val, $item)
        }
        for ($i = 0; $i -lt $rows.Count; $i++) {
            $r = $rows[$i]
            if (-not $r -or -not $r[2]) { continue }
            foreach ($u in [regex]::Matches($r[2], $urlRe)) {
                $ind = $r[0]; $name = $null; $model = $null
                for ($j = $i; $j -ge 0; $j--) {
                    $q = $rows[$j]; if (-not $q) { continue }
                    if ($q[0] -lt $ind) { break }
                    if ($q[0] -eq $ind) {
                        if (@("name","label","id","title") -contains $q[1] -and $q[2] -and -not $name) { $name = $q[2].Trim('"', "'") }
                        if (@("model","default") -contains $q[1] -and $q[2] -and -not $model) { $model = $q[2].Trim('"', "'") }
                        if ($q[3]) { break }
                    }
                }
                for ($j = $i + 1; $j -lt $rows.Count; $j++) {
                    $q = $rows[$j]; if (-not $q) { continue }
                    if ($q[0] -lt $ind -or ($q[0] -eq $ind -and $q[3])) { break }
                    if ($q[0] -eq $ind) {
                        if (@("name","label","id","title") -contains $q[1] -and $q[2] -and -not $name) { $name = $q[2].Trim('"', "'") }
                        if (@("model","default") -contains $q[1] -and $q[2] -and -not $model) { $model = $q[2].Trim('"', "'") }
                    }
                }
                $path = @(); $lvl = $ind
                for ($j = $i - 1; $j -ge 0; $j--) {
                    $q = $rows[$j]
                    if ($q -and $q[0] -lt $lvl -and $q[1]) { $path = @($q[1]) + $path; $lvl = $q[0]; if ($lvl -eq 0) { break } }
                }
                $label = $name
                if (-not $label) { if ($path.Count) { $label = $path -join "." } else { $label = "$($r[1])" } }
                if ($label -eq "model") { $label = "main model" }
                if ($model -and -not $label.Contains($model)) { $label += " (" + ($model -split '/')[-1] + ")" }
                & $add $u.Groups[1].Value $label
            }
        }
    }
    $cands = New-Object System.Collections.ArrayList
    foreach ($one in @($last)) {
        if (-not $one) { continue }
        $lu = $one; if ($lu -notmatch '://') { $lu = "http://$lu" }
        $m = [regex]::Match($lu, $urlRe)
        if ($m.Success) {
            $k = $m.Groups[1].Value.ToLower(); $labels = @()
            if ($found.Contains($k)) { $labels += $found[$k].labels; $found.Remove($k) }
            $labels += "your last install"
            [void]$cands.Add([pscustomobject]@{ addr = $one; labels = ($labels -join ", "); ok = $false; note = "" })
        }
    }
    foreach ($e in $found.Values) { [void]$cands.Add([pscustomobject]@{ addr = "http://$($e.host):8090"; labels = (($e.labels) -join ", "); ok = $false; note = "" }) }
    if ($cands.Count -eq 0) { return @() }
    Add-Type -AssemblyName System.Net.Http
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(3)
    $tasks = @(); foreach ($c in $cands) { $tasks += $client.GetStringAsync($c.addr.TrimEnd('/') + "/status") }
    for ($i = 0; $i -lt $cands.Count; $i++) {
        $c = $cands[$i]; $c.note = "no MSMS helper answering yet"
        try {
            if ($tasks[$i].Wait(4000) -and $tasks[$i].Status -eq "RanToCompletion") {
                $d = $tasks[$i].Result | ConvertFrom-Json
                $names = @($d.models | ForEach-Object { if ($_.short) { $_.short } else { $_.name } })
                $eng = "MLX"; if ($d.engine) { $eng = $d.engine }
                $c.ok = $true
                $c.note = "MSMS ready: $eng, $($names.Count) model$(if ($names.Count -ne 1) { 's' })"
                if ($names.Count) { $c.note += " (" + (($names | Select-Object -First 3) -join ", ") + $(if ($names.Count -gt 3) { ", ..." }) + ")" }
            }
        } catch {}
    }
    $client.Dispose()
    return $cands.ToArray()
}

# ---- pick the server(s), then check they answer ----
function Host-Of($u) { return (($u -replace '^[a-z]+://', '') -split '[:/]')[0] }
function Name-Of($label, $addr) {
    $n = ($label -split ',')[0]; $n = ($n -split ' \(')[0].Trim()
    if (-not $n -or $n -eq "-" -or $n -eq "your last install") { $n = Host-Of $addr }
    return $n
}
Write-Host ""
Write-Host "  MSMS talks to a small helper on the machine running your models (MLX or llama.cpp), on port 8090."
while ($true) {
    Write-Host "  Checking the model servers in your Hermes settings..."
    $cands = @(Get-Servers $hfiles $lastServer)
    $picks = @()
    $n = $cands.Count + 1
    if ($cands.Count) {
        $def = ""; $lastPicks = @()
        for ($i = 0; $i -lt $cands.Count; $i++) {
            if ($cands[$i].labels -like "*your last install*") { $lastPicks += ($i + 1) }
            if (-not $def -and $cands[$i].ok) { $def = "$($i + 1)" }
        }
        if ($lastPicks.Count) { $def = $lastPicks -join "," }
        if (-not $def) { $def = "1" }
        Write-Host ""
        Write-Host "  Which model server(s) should the widget show?"
        for ($i = 0; $i -lt $cands.Count; $i++) {
            $c = $cands[$i]
            Write-Host ("    {0}) " -f ($i + 1)) -NoNewline
            Write-Host $c.labels -ForegroundColor White -NoNewline
            Write-Host "  -  $($c.addr)  -  " -NoNewline
            Write-Host $c.note -ForegroundColor $(if ($c.ok) { "Green" } else { "Yellow" })
        }
        Write-Host "    $n) Enter a port or address manually"
        Write-Host ""
        Write-Host "  Type ONE number for one server, or SEVERAL numbers separated by commas for several:"
        Write-Host "    1,3      = servers 1 and 3"
        Write-Host "    1,2,3,4  = servers 1, 2, 3 and 4"
        Write-Host "  Each server gets its own pill, stacked one under the other."
        $choice = Ask "  Your choice" $def
        $bad = $false
        foreach ($p in (($choice -replace '[\s]', '') -replace ';', ',') -split ',') {
            if (-not $p) { continue }
            $num = 0
            if (-not [int]::TryParse($p, [ref]$num) -or $num -lt 1 -or $num -gt $n) { $bad = $true; break }
            if ($picks -notcontains $num) { $picks += $num }
        }
        if ($bad -or $picks.Count -eq 0) { Write-Host "  Type numbers from 1 to $n, separated by commas (for example 1,3)." -ForegroundColor Yellow; continue }
    } else {
        Write-Host "  No model server addresses were found in Hermes's settings."
        $picks = @($n)
    }
    $sel = New-Object System.Collections.ArrayList
    foreach ($p in $picks) {
        if ($p -eq $n) {
            # a bare port uses the host Hermes already knows (a Tailscale address if there is one)
            $kh = $null
            foreach ($c in $cands) { $h = Host-Of $c.addr; if ($h -like "100.*") { $kh = $h; break }; if (-not $kh) { $kh = $h } }
            if ($kh) { $typed = Read-Host "  Type the helper port (it uses $kh), or a full address. Several: separate with commas (e.g. 8090, 8091)" }
            else { $typed = Read-Host "  Type the helper address, or several separated by commas (for example: 192.168.1.20, my-pc.local:8090)" }
            foreach ($t in ("$typed" -split ',')) {
                $t = $t.Trim(); if (-not $t) { continue }
                if ($t -match '^\d+$' -and $kh) { $t = "${kh}:$t" }
                $u = Normalize $t; [void]$sel.Add([pscustomobject]@{ url = $u; name = (Host-Of $u) })
            }
        } else {
            $c = $cands[$p - 1]
            [void]$sel.Add([pscustomobject]@{ url = (Normalize $c.addr); name = (Name-Of $c.labels $c.addr) })
        }
    }
    if ($sel.Count -eq 0) { continue }
    $okList = New-Object System.Collections.ArrayList; $missList = New-Object System.Collections.ArrayList
    foreach ($e in $sel) {
        try {
            $st = Invoke-RestMethod "$($e.url)/status" -TimeoutSec 6
            $names = ($st.models | ForEach-Object { if ($_.short) { $_.short } else { $_.name } }) -join ", "
            Write-Host "  Connected to $($e.name) ($($e.url)): $(if ($st.engine) { $st.engine } else { "MLX" }) is $($st.server); models: $names" -ForegroundColor Green
            [void]$okList.Add($e)
        } catch {
            Write-Host "  Can't reach $($e.name) ($($e.url)/status)" -ForegroundColor Yellow
            [void]$missList.Add($e)
        }
    }
    if ($missList.Count) {
        Write-Host "  Install the MSMS server part on that machine first: https://github.com/mohanad-bahshwan/MSMS#1-on-the-machine-running-your-models"
        if (YesNo "  Keep the one(s) that didn't answer anyway? (their pill shows 'unreachable' until the helper is installed)" $false) {
            foreach ($e in $missList) { [void]$okList.Add($e) }
        }
    }
    if ($okList.Count -eq 0) {
        if (YesNo "  Pick again?" $true) { continue }
        $okList = $sel
    }
    break
}
$chosen = @($okList)
$server = $chosen[0].url
if ($chosen.Count -eq 1) { $chosen[0].name = "" }   # one server: the pill shows just the engine, as before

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
$cfg.servers = @($chosen | ForEach-Object { [ordered]@{ url = $_.url; name = $_.name } })
$cfg | ConvertTo-Json -Depth 4 | Set-Content -Path $cfgPath -Encoding UTF8
# drop pill positions of servers no longer listed
Get-ChildItem $cfgDir -Filter "config-slot*.json" -ErrorAction SilentlyContinue | ForEach-Object {
    $k = 0; if ([int]::TryParse(($_.BaseName -replace '^config-slot', ''), [ref]$k) -and $k -ge $chosen.Count) { Remove-Item $_.FullName -Force }
}

$arg = "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dir\HMMS.ps1`""
$sh  = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$sh.TargetPath = $ps; $sh.Arguments = $arg; $sh.WorkingDirectory = $dir; $sh.WindowStyle = 7; $sh.Save()
Start-Process $ps -ArgumentList $arg -WindowStyle Hidden

Write-Host ""
if ($follow) { Write-Host "  Installed. MSMS starts at login and shows itself whenever Hermes runs." -ForegroundColor Green }
else { Write-Host "  Installed. MSMS starts at login and is showing now." -ForegroundColor Green }
Write-Host "  Run the same line again to change these answers or to update."
Write-Host ""
}
