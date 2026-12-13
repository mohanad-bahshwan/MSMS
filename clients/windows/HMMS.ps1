# MSMS (Model Server Memory Status) - always-on-top LED pill for the models on your MLX or llama.cpp server.
#   https://github.com/mohanad-bahshwan/MSMS
#   Click a model        -> menu: Load / Offload / Hide (the server holds one model at a time)
#   Loading              -> LED and pill flash blue, faster as the weights come in; green flash = locked and loaded
#   Power button / right-click -> Restart / Stop / Start the server, choose which models to show
#   Drag the pill to move it (position is remembered)
#   Chevron on the right  -> slide the pill away to the right edge; click the arrow tab to bring it back
#   Follows Hermes: the pill appears while Hermes (CLI or desktop app) runs and disappears when it stops
#   [ACTIVITY] live model reading the prompt (mint sweep + %) / writing the reply (green shimmer + tokens/s)

param([string]$Base = "", [double]$PollSeconds = 1, [int]$Slot = -1)
# any error that would end the widget is written to %LOCALAPPDATA%\HMMS\crash.log first (it runs hidden: no console)
$CRASHLOG = Join-Path $env:LOCALAPPDATA "HMMS\crash.log"
function Log-Crash($what, $err) {
    try {
        $line = "$([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'))  v$VERSION  $what`r`n$($err | Out-String)`r`n$($err.ScriptStackTrace)`r`n"
        Add-Content -Path $CRASHLOG -Value $line -Encoding UTF8
    } catch {}
}
trap { Log-Crash "startup" $_; continue }   # log it, then carry on as PowerShell normally would
$ACTIVITY = $true   # [ACTIVITY] set to $false to turn off the reading/writing indicator
$VERSION = "1.12.1"  # this widget's version; the "Update available" button compares it with VERSION on GitHub
$REPO_RAW = "https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main"
# raw.githubusercontent.com caches a branch's files ~5 min (a ?t= query doesn't help), so updates ask git which commit
# main is on (never cached, no rate limit) and fetch files by that commit (can't be stale)
$REPO_REFS = "https://github.com/mohanad-bahshwan/MSMS.git/info/refs?service=git-upload-pack"
$REPO_AT = "https://raw.githubusercontent.com/mohanad-bahshwan/MSMS"
$script:SELF = $PSCommandPath   # captured here: event handlers may not see $PSCommandPath

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Net.Http
try { Add-Type -AssemblyName System.Windows.Forms } catch {}     # only to ask which screen the pill is on

# ---------- config ----------
$cfgDir  = Join-Path $env:APPDATA "HMMS"
$cfgPath = Join-Path $cfgDir "config.json"
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null
$script:cfg = @{ hidden = @(); left = $null; top = $null; collapsed = $false; expanded = "main"; memory = $true
                 server = "http://localhost:8090"; follow_hermes = $false; hermes_gateway = $false }
if (Test-Path $cfgPath) {
    try {
        $j = Get-Content $cfgPath -Raw | ConvertFrom-Json
        if ($j.hidden) { $script:cfg.hidden = @($j.hidden) }
        $script:cfg.left = $j.left; $script:cfg.top = $j.top
        if ($j.collapsed) { $script:cfg.collapsed = $true }
        if ($j.side -eq "left") { $script:cfg.side = "left" }
        if ($j.server) { $script:cfg.server = $j.server }
        if ($j.follow_hermes) { $script:cfg.follow_hermes = $true }
        if ($j.hermes_gateway) { $script:cfg.hermes_gateway = $true }
        if ($j.PSObject.Properties.Name -contains "expanded") { $script:cfg.expanded = $j.expanded }
        if ($j.PSObject.Properties.Name -contains "memory") { $script:cfg.memory = [bool]$j.memory }
    } catch {}
}
# Several model servers: config "servers": [{url, name}, ...]. The first runs in this process, each other one
# in its own process (-Slot N) with its own pill, stacked below the first.
$script:servers = @()
if ($j -and $j.servers) {
    foreach ($e in @($j.servers)) {
        if ($e -is [string]) { $script:servers += [pscustomobject]@{ url = $e; name = "" } }
        elseif ($e.url) { $script:servers += [pscustomobject]@{ url = [string]$e.url; name = [string]$e.name } }
    }
    $script:cfg.servers = @($j.servers)
}
if ($script:servers.Count -eq 0) { $script:servers = @([pscustomobject]@{ url = $script:cfg.server; name = "" }) }
if ($Slot -lt 0) {
    $Slot = 0
    for ($i = 1; $i -lt $script:servers.Count; $i++) {
        Start-Process -WindowStyle Hidden -FilePath (Join-Path $PSHOME "powershell.exe") -ArgumentList @(
            "-NoProfile", "-STA", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"", "-Slot", "$i")
    }
}
$script:srvName = ""
if ($Slot -lt $script:servers.Count) {
    if (-not $Base) { $Base = $script:servers[$Slot].url }
    $script:srvName = $script:servers[$Slot].name
}
if (-not $Base) { $Base = $script:cfg.server }
$Base = $Base.TrimEnd("/")
$slotPath = $cfgPath
if ($Slot -gt 0) {      # this pill's own position, hidden models and arrow state
    $slotPath = Join-Path $cfgDir "config-slot$Slot.json"
    $script:cfg.hidden = @(); $script:cfg.left = $null; $script:cfg.top = $null; $script:cfg.collapsed = $false
    if (Test-Path $slotPath) {
        try {
            $sj = Get-Content $slotPath -Raw | ConvertFrom-Json
            if ($sj.hidden) { $script:cfg.hidden = @($sj.hidden) }
            $script:cfg.left = $sj.left; $script:cfg.top = $sj.top
            if ($sj.collapsed) { $script:cfg.collapsed = $true }
            if ($sj.side -eq "left") { $script:cfg.side = "left" }
            if ($sj.PSObject.Properties.Name -contains "expanded") { $script:cfg.expanded = $sj.expanded }
            if ($sj.PSObject.Properties.Name -contains "memory") { $script:cfg.memory = [bool]$sj.memory }
        } catch {}
    }
}
$script:yoff = 54 * $Slot
function Save-Config {
    if ($Slot -gt 0) {
        @{ hidden = $script:cfg.hidden; left = $script:cfg.left; top = $script:cfg.top; collapsed = $script:cfg.collapsed; side = $script:cfg.side; expanded = $script:cfg.expanded; memory = $script:cfg.memory } |
            ConvertTo-Json | Set-Content -Path $slotPath -Encoding UTF8
    } else { $script:cfg | ConvertTo-Json -Depth 4 | Set-Content -Path $cfgPath -Encoding UTF8 }
}
function Label-Text { if ($script:srvName) { return "$($script:engine) $([char]0x00B7) $($script:srvName)" } else { return $script:engine } }

# ---------- look ----------
$ICON = "Segoe Fluent Icons, Segoe MDL2 Assets"
$FONT = "Segoe UI Variable Text, Segoe UI"
$PALETTE = @{
    live    = @{ hi = "#D8FFE2"; mid = "#2EE36A"; lo = "#0A6A2B"; glow = "#33FF77"; label = "LIVE" }
    loading = @{ hi = "#D6ECFF"; mid = "#2F8CFF"; lo = "#0B3C8F"; glow = "#3FA0FF"; label = "LOADING" }
    dead    = @{ hi = "#D4D6DB"; mid = "#6C7078"; lo = "#2B2D32"; glow = "#000000"; label = "OFFLOADED" }   # off = grey
    unknown = @{ hi = "#E0E0E0"; mid = "#7E7E86"; lo = "#2E2E33"; glow = "#000000"; label = "NO SIGNAL" }
    idle    = @{ hi = "#FFF1C9"; mid = "#FFC23A"; lo = "#7A4D00"; glow = "#FFC94D"; label = "READY" }
}
function C($hex) { [System.Windows.Media.ColorConverter]::ConvertFromString($hex) }
function B($hex) { New-Object System.Windows.Media.SolidColorBrush (C $hex) }

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="MSMS" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" SizeToContent="WidthAndHeight" ResizeMode="NoResize"
        UseLayoutRounding="True" TextOptions.TextFormattingMode="Display">
  <Grid Margin="18,10,18,22">
    <Border x:Name="Pill" CornerRadius="22" Padding="6,3,5,3" BorderThickness="1">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#F2232429" Offset="0"/>
          <GradientStop Color="#F2121316" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      <Border.BorderBrush>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#40FFFFFF" Offset="0"/>
          <GradientStop Color="#10FFFFFF" Offset="1"/>
        </LinearGradientBrush>
      </Border.BorderBrush>
      <Border.Effect>
        <DropShadowEffect BlurRadius="22" ShadowDepth="4" Direction="270" Opacity="0.55" Color="#000000"/>
      </Border.Effect>
      <StackPanel x:Name="PillBody">
        <!-- top row: server label pinned left, power / hide pinned right, the models centred between them -->
        <Grid x:Name="TopRow">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Top">
          <Border x:Name="Brand" CornerRadius="16" Padding="10,0,8,0" Height="30" Margin="0,2,0,2" VerticalAlignment="Top" Background="Transparent" Cursor="SizeAll">
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <TextBlock x:Name="BrandText" Text="MLX" FontFamily="$FONT" FontSize="10.5" FontWeight="Bold" Foreground="#73FFFFFF" VerticalAlignment="Center"/>
              <TextBlock x:Name="BrandBadge" Text="" FontFamily="$FONT" FontSize="10" FontWeight="SemiBold" Margin="5,0,0,0" VerticalAlignment="Center" Visibility="Collapsed"/>
            </StackPanel>
          </Border>
          <Rectangle x:Name="BrandDiv" Width="1" Height="16" Margin="2,9,6,0" VerticalAlignment="Top" Fill="#1FFFFFFF"/>
          </StackPanel>
          <Grid x:Name="ChipsBox" Grid.Column="1"><WrapPanel x:Name="Chips" Orientation="Horizontal" HorizontalAlignment="Center"/></Grid>
          <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
          <Rectangle Width="1" Height="16" Margin="4,9,4,0" VerticalAlignment="Top" Fill="#1FFFFFFF"/>
          <Border x:Name="PowerBtn" Width="30" Height="30" CornerRadius="15" Margin="0,2,0,2" VerticalAlignment="Top" Background="Transparent" Cursor="Hand" ToolTip="Server controls">
            <Grid>
              <TextBlock x:Name="PowerGlyph" Text="&#xE7E8;" FontFamily="$ICON" FontSize="13" Foreground="#B3FFFFFF" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              <Ellipse x:Name="UpdDot" Width="7" Height="7" Fill="#7CFFA4" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,4,4,0" Visibility="Collapsed" IsHitTestVisible="False"/>
            </Grid>
          </Border>
          <Border x:Name="CollapseBtn" Width="24" Height="30" CornerRadius="12" Background="Transparent" Cursor="Hand" ToolTip="Hide to the right" Margin="1,2,0,2" VerticalAlignment="Top">
            <TextBlock Text="&#xE76C;" FontFamily="$ICON" FontSize="11" Foreground="#80FFFFFF" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          </StackPanel>
        </Grid>
        <Grid x:Name="DrawerHost" Visibility="Collapsed">
          <Border x:Name="DrawerClip" ClipToBounds="True" MaxHeight="0" Margin="0,5,0,2">
            <Border x:Name="Drawer" CornerRadius="14" BorderThickness="1" Padding="7,2,7,2">
              <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                  <GradientStop Color="#0CFFFFFF" Offset="0"/>
                  <GradientStop Color="#04FFFFFF" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
              <WrapPanel x:Name="DrawerChips" Orientation="Horizontal"/>
            </Border>
          </Border>
          <Canvas IsHitTestVisible="False" VerticalAlignment="Top" Height="0">
            <Path x:Name="Notch" Data="M0,6 L6,0 L12,6" Fill="#FF2A2B30" StrokeThickness="1" Canvas.Top="0" Opacity="0"/>
          </Canvas>
        </Grid>
        <StackPanel x:Name="MemRows" Margin="10,3,9,2" Visibility="Collapsed">
          <Rectangle Height="1" Margin="4,0,4,3" Fill="#0FFFFFFF"/>
        </StackPanel>
        <Border x:Name="Toast" Height="0" Opacity="0" ClipToBounds="True">
          <TextBlock x:Name="ToastText" FontFamily="$FONT" FontSize="11.5" Margin="12,2,12,3" TextTrimming="CharacterEllipsis"
                     HorizontalAlignment="Center" Foreground="#CCFFFFFF"
                     MaxWidth="{Binding ActualWidth, ElementName=TopRow}"/>
        </Border>
      </StackPanel>
    </Border>
    <Border x:Name="Tab" Visibility="Collapsed" Width="26" Height="46" CornerRadius="14,0,0,14" BorderThickness="1,1,0,1"
            HorizontalAlignment="Right" VerticalAlignment="Top" Cursor="Hand" ToolTip="Show MSMS">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#F2232429" Offset="0"/>
          <GradientStop Color="#F2121316" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      <Border.BorderBrush>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#40FFFFFF" Offset="0"/>
          <GradientStop Color="#10FFFFFF" Offset="1"/>
        </LinearGradientBrush>
      </Border.BorderBrush>
      <Border.Effect>
        <DropShadowEffect BlurRadius="16" ShadowDepth="3" Direction="200" Opacity="0.5"/>
      </Border.Effect>
      <TextBlock x:Name="TabGlyph" Text="&#xE76B;" FontFamily="$ICON" FontSize="12" Foreground="#CCFFFFFF"
                 HorizontalAlignment="Center" VerticalAlignment="Center" Margin="2,0,0,0"/>
    </Border>
    <Popup x:Name="Menu" PlacementTarget="{Binding ElementName=PowerBtn}" Placement="Bottom" HorizontalOffset="-190"
           VerticalOffset="6" StaysOpen="False" AllowsTransparency="True" PopupAnimation="Fade">
      <Border Margin="12,0,12,16" CornerRadius="14" Padding="6" BorderThickness="1" BorderBrush="#26FFFFFF" MinWidth="230">
        <Border.Background>
          <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
            <GradientStop Color="#FA26272C" Offset="0"/>
            <GradientStop Color="#FA16171A" Offset="1"/>
          </LinearGradientBrush>
        </Border.Background>
        <Border.Effect>
          <DropShadowEffect BlurRadius="20" ShadowDepth="5" Direction="270" Opacity="0.6"/>
        </Border.Effect>
        <StackPanel x:Name="MenuItems"/>
      </Border>
    </Popup>
    <Popup x:Name="ModelMenu" Placement="Bottom" HorizontalOffset="-12" VerticalOffset="4"
           StaysOpen="False" AllowsTransparency="True" PopupAnimation="Fade">
      <Border Margin="12,0,12,16" CornerRadius="14" Padding="6" BorderThickness="1" BorderBrush="#26FFFFFF" MinWidth="230">
        <Border.Background>
          <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
            <GradientStop Color="#FA26272C" Offset="0"/>
            <GradientStop Color="#FA16171A" Offset="1"/>
          </LinearGradientBrush>
        </Border.Background>
        <Border.Effect>
          <DropShadowEffect BlurRadius="20" ShadowDepth="5" Direction="270" Opacity="0.6"/>
        </Border.Effect>
        <ScrollViewer x:Name="ModelMenuScroll" MaxHeight="560" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel x:Name="ModelMenuItems"/>
        </ScrollViewer>
      </Border>
    </Popup>
  </Grid>
</Window>
"@
$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
foreach ($n in "Pill","TopRow","MemRows","DrawerHost","DrawerClip","Drawer","DrawerChips","Notch","Brand","BrandDiv","BrandText","BrandBadge","Chips","ChipsBox","PillBody","PowerBtn","PowerGlyph","UpdDot","Toast","ToastText","Menu","MenuItems","ModelMenu","ModelMenuItems","CollapseBtn","Tab","TabGlyph") {
    Set-Variable -Name $n -Value $win.FindName($n) -Scope Script
}

# ---------- small animation helpers ----------
function Dur($ms) { [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds($ms)) }
function Ease { $e = New-Object System.Windows.Media.Animation.CubicEase; $e.EasingMode = "EaseOut"; $e }
function Animate-Double($target, $prop, $to, $ms) {
    $a = [System.Windows.Media.Animation.DoubleAnimation]::new($to, (Dur $ms)); $a.EasingFunction = (Ease)
    $target.BeginAnimation($prop, $a)
}
function Animate-Color($target, $prop, $hex, $ms) {
    $a = [System.Windows.Media.Animation.ColorAnimation]::new((C $hex), (Dur $ms)); $a.EasingFunction = (Ease)
    $target.BeginAnimation($prop, $a)
}
function Set-Hover($el, $normal, $hover) {
    $el.Background = B $normal
    $el.Tag = @{ normal = $normal; hover = $hover; data = $el.Tag }
    $el.Add_MouseEnter({ param($s, $e) Animate-Color $s.Background ([System.Windows.Media.SolidColorBrush]::ColorProperty) $s.Tag.hover 120 })
    $el.Add_MouseLeave({ param($s, $e) Animate-Color $s.Background ([System.Windows.Media.SolidColorBrush]::ColorProperty) $s.Tag.normal 200 })
}

# ---------- toast ----------
$script:toastUntil = [DateTime]::MinValue
function Show-Toast($text, $kind = "info") {
    $col = @{ info = "#D9FFFFFF"; ok = "#7CFFA4"; warn = "#FFC94D"; err = "#FF7A7E" }[$kind]
    $ToastText.Text = $text
    $ToastText.Foreground = B $col
    Animate-Double $Toast ([System.Windows.FrameworkElement]::HeightProperty) 22 220
    Animate-Double $Toast ([System.Windows.UIElement]::OpacityProperty) 1 220
    $script:toastUntil = [DateTime]::Now.AddSeconds(4)
    $script:hoverInfo = $false
}
# hovering a chip slides out the info line with the model's full name (the chip keeps its short name)
$script:hoverInfo = $false; $script:hoverId = $null
$DOT = "  " + [char]0x00B7 + "  "
function Hover-Text($m) {
    if ($m.svc -ne $null) {      # A1111 / ComfyUI / SillyTavern chip
        $v = @($script:last.services)[$m.svc]
        $t = "$($v.name)$DOT$($m.name)"
        if ($m.mid) { $t += "$DOT$($PALETTE[$m.state].label)" }
        if ($v.info) { $t += "$DOT$($v.info)" }
        return $t
    }
    $t = "$($m.name)$DOT$($PALETTE[$m.state].label)$DOT$($m.size_gb) GB"
    if (-not $m.fits) { $t += "$DOT" + "too big" }
    return $t
}
function Show-HoverInfo($id) {
    $chip = $script:chipMap[$id]; if (-not $chip -or $id.StartsWith("<")) { return }
    if ($script:toastUntil -ne [DateTime]::MinValue) { return }   # a real message is showing: don't cover it
    $script:hoverId = $id; $script:hoverInfo = $true
    $ToastText.Text = Hover-Text $chip.model
    $ToastText.Foreground = B "#CCFFFFFF"
    Animate-Double $Toast ([System.Windows.FrameworkElement]::HeightProperty) 22 180
    Animate-Double $Toast ([System.Windows.UIElement]::OpacityProperty) 1 180
}
function Hide-HoverInfo($id) {
    if ($script:hoverInfo -and $script:hoverId -eq $id) { Hide-Toast; $script:hoverInfo = $false; $script:hoverId = $null }
}
function Hide-Toast {
    Animate-Double $Toast ([System.Windows.FrameworkElement]::HeightProperty) 0 260
    Animate-Double $Toast ([System.Windows.UIElement]::OpacityProperty) 0 200
    $script:toastUntil = [DateTime]::MinValue
}

# ---------- LED chips ----------
$script:chipMap = @{}        # id -> @{ root; stops; fx; core; name; lock; state }
$script:order = ""

function New-Chip($m) {
    $root = New-Object System.Windows.Controls.Border
    $root.CornerRadius = 16; $root.Padding = "9,1,12,1"; $root.Margin = "1,2,1,2"; $root.Cursor = "Hand"
    $root.BorderThickness = 1; $root.BorderBrush = B "#00FFC23A"
    $root.Tag = $m.id
    Set-Hover $root "#00FFFFFF" "#14FFFFFF"
    $root.Add_MouseEnter({ param($s, $e) Show-HoverInfo $s.Tag.data })
    $root.Add_MouseLeave({ param($s, $e) Hide-HoverInfo $s.Tag.data })
    $root.RenderTransform = New-Object System.Windows.Media.TranslateTransform

    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = "Horizontal"; $sp.Height = 26   # fixed: the pill never changes height

    # LED: soft halo + glass bulb with specular highlight
    $g = New-Object System.Windows.Controls.Grid; $g.Width = 14; $g.Height = 14; $g.VerticalAlignment = "Center"
    $glowLayer = New-Object System.Windows.Controls.Canvas; $glowLayer.IsHitTestVisible = $false; $glowLayer.ClipToBounds = $false
    $core = New-Object System.Windows.Shapes.Ellipse
    $rg = New-Object System.Windows.Media.RadialGradientBrush
    $rg.GradientOrigin = "0.38,0.32"; $rg.Center = "0.45,0.42"; $rg.RadiusX = 0.62; $rg.RadiusY = 0.62
    $p = $PALETTE.unknown
    $s0 = [System.Windows.Media.GradientStop]::new((C $p.hi), 0)
    $s1 = [System.Windows.Media.GradientStop]::new((C $p.mid), 0.5)
    $s2 = [System.Windows.Media.GradientStop]::new((C $p.lo), 1)
    $rg.GradientStops.Add($s0); $rg.GradientStops.Add($s1); $rg.GradientStops.Add($s2)
    $core.Fill = $rg; $core.Stroke = B "#66000000"; $core.StrokeThickness = 0.8
    # glow: a soft radial gradient behind the bulb. (A DropShadowEffect here left dark boxes behind the LED
    # on some graphics drivers; a plain gradient can't.) It is drawn at full size on a Canvas, which never
    # clips: a glow squeezed into the LED's 14 px box got cut into a hard-edged frame, most visible in green.
    $halo = New-Object System.Windows.Shapes.Ellipse
    $halo.IsHitTestVisible = $false; $halo.Opacity = 0
    # 28 px = the LED's 14 + 7 on each side: exactly the pill's own frame (padding 5 + margin 2), the same for
    # every pill, green or red, so no row or drawer edge can cut the glow off
    $halo.Width = 28; $halo.Height = 28
    [System.Windows.Controls.Canvas]::SetLeft($halo, -7); [System.Windows.Controls.Canvas]::SetTop($halo, -7)
    $hg = New-Object System.Windows.Media.RadialGradientBrush
    $h0 = [System.Windows.Media.GradientStop]::new((C $p.glow), 0.12)
    $h1 = [System.Windows.Media.GradientStop]::new((C ("#00" + $p.glow.TrimStart("#"))), 1)
    $hg.GradientStops.Add($h0); $hg.GradientStops.Add($h1)
    $halo.Fill = $hg
    $haloScale = New-Object System.Windows.Media.ScaleTransform 1, 1
    $halo.RenderTransformOrigin = "0.5,0.5"; $halo.RenderTransform = $haloScale
    $halo.Visibility = "Collapsed"   # TEST 1.11.2: no glow around the model lights
    $glowLayer.Children.Add($halo) | Out-Null
    $fx = $halo
    $shine = New-Object System.Windows.Shapes.Ellipse
    $shine.Width = 5; $shine.Height = 3; $shine.Margin = "0,2.5,3,0"; $shine.VerticalAlignment = "Top"; $shine.HorizontalAlignment = "Center"
    $shine.Fill = B "#A6FFFFFF"; $shine.IsHitTestVisible = $false
    # fill gauge: while loading / reading, the light is an empty circle that fills with blue from the bottom (0%)
    # to the top (100%); when it's done it goes back to the solid green light
    $fillWrap = New-Object System.Windows.Controls.Grid; $fillWrap.Visibility = "Collapsed"; $fillWrap.IsHitTestVisible = $false
    $fillEmpty = New-Object System.Windows.Shapes.Ellipse; $fillEmpty.Fill = B "#FF141C2A"; $fillEmpty.Stroke = B "#CC3FA0FF"; $fillEmpty.StrokeThickness = 1
    $fillBlue = New-Object System.Windows.Shapes.Ellipse
    $fb = New-Object System.Windows.Media.LinearGradientBrush; $fb.StartPoint = "0,0"; $fb.EndPoint = "0,1"
    $fb.GradientStops.Add([System.Windows.Media.GradientStop]::new((C "#FF8CCBFF"), 0)); $fb.GradientStops.Add([System.Windows.Media.GradientStop]::new((C "#FF1F6FE0"), 1))
    $fillBlue.Fill = $fb
    $fillClip = New-Object System.Windows.Media.RectangleGeometry; $fillClip.Rect = [System.Windows.Rect]::new(0, 14, 14, 0)
    $fillBlue.Clip = $fillClip
    $fillWrap.Children.Add($fillEmpty) | Out-Null; $fillWrap.Children.Add($fillBlue) | Out-Null
    $g.Children.Add($glowLayer) | Out-Null; $g.Children.Add($core) | Out-Null; $g.Children.Add($fillWrap) | Out-Null; $g.Children.Add($shine) | Out-Null

    $name = New-Object System.Windows.Controls.TextBlock
    $name.Text = $m.name; if ($m.short) { $name.Text = $m.short }; $name.FontFamily = $FONT; $name.FontSize = 12.5; $name.Margin = "8,0,0,0"; $name.VerticalAlignment = "Center"
    $name.Foreground = B "#99FFFFFF"

    $lock = New-Object System.Windows.Controls.TextBlock
    $lock.Text = [char]0xE72E; $lock.FontFamily = $ICON; $lock.FontSize = 10; $lock.Margin = "6,1,0,0"
    $lock.VerticalAlignment = "Center"; $lock.Foreground = B "#66FFFFFF"; $lock.Visibility = "Collapsed"

    # the name sits over an invisible bold copy of itself, so a pill is the same size live (bold) or not:
    # turning green never makes it grow
    $nameBox = New-Object System.Windows.Controls.Grid; $nameBox.VerticalAlignment = "Center"
    $ghost = New-Object System.Windows.Controls.TextBlock
    $ghost.Text = $name.Text; $ghost.FontFamily = $FONT; $ghost.FontSize = 12.5; $ghost.FontWeight = "SemiBold"; $ghost.Margin = $name.Margin
    $ghost.Visibility = "Hidden"; $ghost.IsHitTestVisible = $false
    $nameBox.Children.Add($ghost) | Out-Null; $nameBox.Children.Add($name) | Out-Null
    # name on top, status ("Reading 64%", "31 t/s") right below it when there is one; the name is centred when there isn't
    $nameCol = New-Object System.Windows.Controls.StackPanel; $nameCol.Orientation = "Vertical"; $nameCol.VerticalAlignment = "Center"
    $nameCol.Children.Add($nameBox) | Out-Null
    $sp.Children.Add($g) | Out-Null; $sp.Children.Add($nameCol) | Out-Null; $sp.Children.Add($lock) | Out-Null

    # [ACTIVITY] status line right below the name ("Reading 76%", "41 t/s") + a light sweep across the chip.
    # Never wider than the name (cut with "..." if longer) and inside the pill's fixed height: nothing grows.
    $act = New-Object System.Windows.Controls.TextBlock
    $act.FontFamily = $FONT; $act.FontSize = 9; $act.FontWeight = "SemiBold"; $act.IsHitTestVisible = $false
    $act.Foreground = B "#FF7FC4FF"; $act.Visibility = "Collapsed"; $act.TextWrapping = "NoWrap"; $act.TextTrimming = "CharacterEllipsis"
    $act.Margin = "8,-3,0,0"; $act.HorizontalAlignment = "Left"
    $bnd = New-Object System.Windows.Data.Binding "ActualWidth"; $bnd.Source = $ghost
    [void]$act.SetBinding([System.Windows.FrameworkElement]::MaxWidthProperty, $bnd)
    $nameCol.Children.Add($act) | Out-Null
    $sweepBrush = New-Object System.Windows.Media.LinearGradientBrush
    $sweepBrush.StartPoint = "0,0.5"; $sweepBrush.EndPoint = "1,0.5"
    $sweepBrush.GradientStops.Add([System.Windows.Media.GradientStop]::new((C "#003FA0FF"), 0.30))
    $sweepBrush.GradientStops.Add([System.Windows.Media.GradientStop]::new((C "#403FA0FF"), 0.50))
    $sweepBrush.GradientStops.Add([System.Windows.Media.GradientStop]::new((C "#003FA0FF"), 0.70))
    $sweepMove = New-Object System.Windows.Media.TranslateTransform -1, 0
    $sweepBrush.RelativeTransform = $sweepMove
    $sweep = New-Object System.Windows.Shapes.Rectangle
    $sweep.Fill = $sweepBrush; $sweep.RadiusX = 12; $sweep.RadiusY = 12; $sweep.Margin = "-9,-5,-12,-5"
    $sweep.Opacity = 0; $sweep.IsHitTestVisible = $false
    # [/ACTIVITY]

    # load progress: a thin blue bar that fills as the weights come into memory
    $bar = New-Object System.Windows.Shapes.Rectangle
    $bar.Height = 2; $bar.RadiusX = 1; $bar.RadiusY = 1; $bar.VerticalAlignment = "Bottom"; $bar.Margin = "22,0,0,-3"
    $bar.Fill = B "#FF3FA0FF"; $bar.Opacity = 0; $bar.IsHitTestVisible = $false
    $bar.RenderTransformOrigin = "0,0.5"
    $barScale = New-Object System.Windows.Media.ScaleTransform 0, 1
    $bar.RenderTransform = $barScale
    $barFx = New-Object System.Windows.Media.Effects.DropShadowEffect
    $barFx.ShadowDepth = 0; $barFx.BlurRadius = 6; $barFx.Color = C "#3FA0FF"; $barFx.Opacity = 0.9
    $bar.Effect = $barFx

    $cell = New-Object System.Windows.Controls.Grid
    $cell.Children.Add($sweep) | Out-Null   # [ACTIVITY]
    $cell.Children.Add($sp) | Out-Null; $cell.Children.Add($bar) | Out-Null
    $root.Child = $cell

    $root.Add_MouseLeftButtonUp({ param($s, $e) Chip-Click $s.Tag.data; $e.Handled = $true })
    $root.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })   # don't start a window drag from a chip

    $root.Opacity = 0
    Animate-Double $root ([System.Windows.UIElement]::OpacityProperty) 1 300
    return @{ root = $root; stops = @($s0, $s1, $s2); fx = $fx; haloStops = @($h0, $h1); haloScale = $haloScale; core = $core; fillWrap = $fillWrap; fillClip = $fillClip; name = $name; ghost = $ghost; lock = $lock;
              bar = $bar; barScale = $barScale; rev = -1; state = $null; model = $m;
              act = $act; sweep = $sweep; sweepMove = $sweepMove; actPhase = "idle" }
}

function Show-Fill($chip, $p) {
    # the light as a gauge: blue from the bottom up to $p (0..1)
    if (-not $chip.fillWrap) { return }
    $p = [Math]::Max(0.0, [Math]::Min(1.0, [double]$p)); $h = 14 * $p
    $chip.fillClip.Rect = [System.Windows.Rect]::new(0, 14 - $h, 14, $h)
    $chip.fillWrap.Visibility = "Visible"
}
function Hide-Fill($chip) { if ($chip.fillWrap) { $chip.fillWrap.Visibility = "Collapsed" } }
function Set-ChipState($chip, $m, $serverUp) {
    $chip.model = $m
    $state = $m.state
    if ($m.short -and $chip.name.Text -ne $m.short) { $chip.name.Text = $m.short; if ($chip.ghost) { $chip.ghost.Text = $m.short } }
    if ($script:hoverInfo -and $script:hoverId -eq $m.id) { $ToastText.Text = Hover-Text $m }
    if ($m.fits) { $chip.lock.Visibility = "Collapsed" } else { $chip.lock.Visibility = "Visible" }

    $prev = $chip.state
    if ($state -eq "loading") {
        Set-BarColor $chip "#3FA0FF"
        $prog = 0.0; if ($m.progress -ne $null) { $prog = [double]$m.progress }
        Animate-Double $chip.bar ([System.Windows.UIElement]::OpacityProperty) 1 200
        Animate-Double $chip.barScale ([System.Windows.Media.ScaleTransform]::ScaleXProperty) ([Math]::Max(0.04, $prog)) 350
        Show-Fill $chip $prog
        $bucket = [int][Math]::Min(4, [Math]::Floor($prog * 5))
        if ($bucket -ne $chip.rev -or $prev -ne "loading") {
            $chip.rev = $bucket
            Rev-Led $chip $bucket
        }
        $script:revBucket = [Math]::Max($script:revBucket, $bucket)
        $script:anyLoading = $true
    } elseif ($prev -eq "loading") {
        Hide-Fill $chip
        Animate-Double $chip.barScale ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1 250
        Animate-Double $chip.bar ([System.Windows.UIElement]::OpacityProperty) 0 600
        $chip.rev = -1
    }
    if ($prev -eq $state) { return }
    $chip.state = $state
    # (no green flash when a model finishes loading: the light just turns solid green)
    $p = $PALETTE[$state]
    $cp = [System.Windows.Media.GradientStop]::ColorProperty
    Animate-Color $chip.stops[0] $cp $p.hi 450
    Animate-Color $chip.stops[1] $cp $p.mid 450
    Animate-Color $chip.stops[2] $cp $p.lo 450
    Animate-Color $chip.haloStops[0] $cp $p.glow 450
    Animate-Color $chip.haloStops[1] $cp ("#00" + $p.glow.TrimStart("#")) 450
    $op = [System.Windows.UIElement]::OpacityProperty
    if ($state -eq "unknown") { Animate-Double $chip.fx $op 0 300 } elseif ($state -eq "dead") { Animate-Double $chip.fx $op 0.42 450 } else { Animate-Double $chip.fx $op $LIVE_GLOW 450 }

    if ($state -ne "loading") { $chip.core.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null) }
    $fg = [System.Windows.Media.SolidColorBrush]::ColorProperty
    if ($state -eq "live") { $chip.name.FontWeight = "SemiBold"; Animate-Color $chip.name.Foreground $fg "#FFFFFFFF" 300 }
    elseif ($state -eq "loading") { $chip.name.FontWeight = "Normal"; Animate-Color $chip.name.Foreground $fg "#FFBFE0FF" 300 }
    else { $chip.name.FontWeight = "Normal"; Animate-Color $chip.name.Foreground $fg "#8CFFFFFF" 300 }
}

# ---------- rev up (blue) and lock-in (green) ----------
# pulse period per fifth of the load: idle rev -> redline
$REV_MS = @(720, 520, 360, 240, 150)
$LIVE_GLOW = 0.45   # green glow strength: matches how the red one reads
function Pulse($ms, $from, $to) {
    $a = [System.Windows.Media.Animation.DoubleAnimation]::new($from, $to, (Dur $ms))
    $a.AutoReverse = $true; $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $a.EasingFunction = New-Object System.Windows.Media.Animation.SineEase
    return $a
}
function Rev-Led($chip, $bucket) {
    $chip.core.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (Pulse $REV_MS[$bucket] 1.0 0.3))
}

$script:pillFx = New-Object System.Windows.Media.Effects.DropShadowEffect
$script:pillFx.BlurRadius = 22; $script:pillFx.ShadowDepth = 4; $script:pillFx.Direction = 270
$script:pillFx.Opacity = 0.55; $script:pillFx.Color = C "#000000"
$Pill.Effect = $script:pillFx
$script:pillMode = "calm"; $script:lockUntil = [DateTime]::MinValue

function Pill-Rev($bucket) {
    $fx = $script:pillFx
    Animate-Color $fx ([System.Windows.Media.Effects.DropShadowEffect]::ColorProperty) "#3FA0FF" 250
    Animate-Double $fx ([System.Windows.Media.Effects.DropShadowEffect]::ShadowDepthProperty) 0 250
    Animate-Double $fx ([System.Windows.Media.Effects.DropShadowEffect]::BlurRadiusProperty) (20 + 4 * $bucket) 300
    $fx.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty, (Pulse $REV_MS[$bucket] 0.95 0.2))
    Animate-Color $Pill.BorderBrush.GradientStops[0] ([System.Windows.Media.GradientStop]::ColorProperty) "#AA6FB8FF" 300
}
function Pill-Calm {
    $fx = $script:pillFx
    $fx.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty, $null)
    Animate-Double $fx ([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty) 0.55 500
    Animate-Color $fx ([System.Windows.Media.Effects.DropShadowEffect]::ColorProperty) "#000000" 600
    Animate-Double $fx ([System.Windows.Media.Effects.DropShadowEffect]::ShadowDepthProperty) 4 500
    Animate-Double $fx ([System.Windows.Media.Effects.DropShadowEffect]::BlurRadiusProperty) 22 500
    Animate-Color $Pill.BorderBrush.GradientStops[0] ([System.Windows.Media.GradientStop]::ColorProperty) "#40FFFFFF" 500
}
function Key-Doubles($pairs) {
    # $pairs: @(@(ms, value), ...)
    $k = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    foreach ($p in $pairs) {
        $k.KeyFrames.Add([System.Windows.Media.Animation.LinearDoubleKeyFrame]::new($p[1], [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($p[0])))) | Out-Null
    }
    return $k
}
function Key-Colors($pairs) {
    $k = New-Object System.Windows.Media.Animation.ColorAnimationUsingKeyFrames
    foreach ($p in $pairs) {
        $k.KeyFrames.Add([System.Windows.Media.Animation.LinearColorKeyFrame]::new((C $p[1]), [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($p[0])))) | Out-Null
    }
    return $k
}
function Lock-In($chip) {
    # green double-flash on the pill + a glow burst on the LED: locked and loaded
    $fx = $script:pillFx
    $script:pillMode = "lock"; $script:lockUntil = [DateTime]::Now.AddMilliseconds(1700)
    $fx.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::ColorProperty,
        (Key-Colors @(@(0, "#33FF77"), @(1100, "#33FF77"), @(1700, "#000000"))))
    $fx.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty,
        (Key-Doubles @(@(0, 1.0), @(170, 0.25), @(340, 1.0), @(510, 0.25), @(680, 1.0), @(1700, 0.55))))
    $fx.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::BlurRadiusProperty,
        (Key-Doubles @(@(0, 30), @(1100, 30), @(1700, 22))))
    $fx.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::ShadowDepthProperty,
        (Key-Doubles @(@(0, 0), @(1100, 0), @(1700, 4))))
    $Pill.BorderBrush.GradientStops[0].BeginAnimation([System.Windows.Media.GradientStop]::ColorProperty,
        (Key-Colors @(@(0, "#CC7CFFA4"), @(1100, "#997CFFA4"), @(1700, "#40FFFFFF"))))
    foreach ($scaleProp in @([System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty)) {
        $chip.haloScale.BeginAnimation($scaleProp, (Key-Doubles @(@(0, 1.0), @(150, 1.0), @(700, 1.0))))
    }
    $chip.fx.BeginAnimation([System.Windows.UIElement]::OpacityProperty,
        (Key-Doubles @(@(0, 1.0), @(700, $LIVE_GLOW))))   # burst by brightness, not size: stays inside the frame
}

function Set-BarColor($chip, $hex) {
    Animate-Color $chip.bar.Fill ([System.Windows.Media.SolidColorBrush]::ColorProperty) ("#FF" + $hex.TrimStart("#")) 250
    Animate-Color $chip.bar.Effect ([System.Windows.Media.Effects.DropShadowEffect]::ColorProperty) $hex 250
}

# ---------- [ACTIVITY] reading / writing ----------
function Set-Activity($chip, $a) {
    $phase = "idle"
    if ($a -and $chip.state -eq "live") { $phase = $a.phase }
    $word = "Reading"
    if ($phase -eq "generating") { $phase = "reading"; $word = "Generating" }
    $op = [System.Windows.UIElement]::OpacityProperty
    $fxOp = [System.Windows.UIElement]::OpacityProperty
    if ($phase -eq "reading") {
        if ($a.progress -ne $null) {
            # "Reading 64%" when it fits under the name, else just "64%" (the number matters most)
            $pct = "$([int]([double]$a.progress * 100))%"; $full = "$word $pct"
            $m = New-Object System.Windows.Controls.TextBlock; $m.Text = $full; $m.FontFamily = $FONT; $m.FontSize = 9; $m.FontWeight = "SemiBold"
            $m.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
            if ($chip.ghost -and $m.DesiredSize.Width -gt $chip.ghost.ActualWidth) { $chip.act.Text = $pct } else { $chip.act.Text = $full }
        } else { $chip.act.Text = "$word..." }
        $chip.act.Foreground = B "#FF7FC4FF"; $chip.act.Visibility = "Visible"   # revving = blue
        if ($chip.actPhase -ne "reading") {
            # (no light sweeping across the pill while revving: the filling light and the % say it)
            Set-BarColor $chip "#3FA0FF"
            Animate-Double $chip.bar $op 1 200
            $chip.fx.BeginAnimation($fxOp, $null)
        }
        $p = 0.06; if ($a.progress -ne $null) { $p = [Math]::Max(0.06, [double]$a.progress) }
        Animate-Double $chip.barScale ([System.Windows.Media.ScaleTransform]::ScaleXProperty) $p 300
        Show-Fill $chip $p     # revving: the light fills with blue, bottom to top
        $script:anyReading = $true
    } elseif ($phase -eq "writing") {
        if ($chip.state -ne "loading") { Hide-Fill $chip }     # done reading: solid green
        $chip.act.Text = "$([Math]::Round([double]$a.tps)) t/s"
        $chip.act.Foreground = B "#FF9DFFB8"; $chip.act.Visibility = "Visible"
        if ($chip.actPhase -ne "writing") {
            Animate-Double $chip.sweep $op 0 300
            Animate-Double $chip.barScale ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1 200
            Animate-Double $chip.bar $op 0 500
            $chip.fx.BeginAnimation($fxOp, (Pulse 260 0.6 0.25))
        }
    } elseif ($chip.actPhase -ne "idle") {
        if ($chip.state -ne "loading") { Hide-Fill $chip }
        $chip.act.Visibility = "Collapsed"
        Animate-Double $chip.sweep $op 0 300
        $chip.sweepMove.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null)
        Animate-Double $chip.bar $op 0 400
        $chip.fx.BeginAnimation($fxOp, $null)
        if ($chip.state -eq "live") { Animate-Double $chip.fx $fxOp $LIVE_GLOW 300 }
    }
    $chip.actPhase = $phase
}
function Pill-Read {
    $fx = $script:pillFx
    Animate-Color $fx ([System.Windows.Media.Effects.DropShadowEffect]::ColorProperty) "#3FA0FF" 300   # revving = blue
    Animate-Double $fx ([System.Windows.Media.Effects.DropShadowEffect]::ShadowDepthProperty) 0 300
    Animate-Double $fx ([System.Windows.Media.Effects.DropShadowEffect]::BlurRadiusProperty) 22 300
    $fx.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty, (Pulse 900 0.75 0.2))
    Animate-Color $Pill.BorderBrush.GradientStops[0] ([System.Windows.Media.GradientStop]::ColorProperty) "#993FA0FF" 300
}
# ---------- [/ACTIVITY] ----------

function Shake($el) {
    $k = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $i = 0
    foreach ($x in 0, -6, 6, -4, 4, -2, 0) {
        $k.KeyFrames.Add([System.Windows.Media.Animation.LinearDoubleKeyFrame]::new($x, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(55 * $i)))) | Out-Null
        $i++
    }
    $el.RenderTransform.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $k)
}

# ---------- arming (click twice to confirm) ----------
$script:armed = $null; $script:armedUntil = [DateTime]::MinValue
function Arm($key, $el) {
    Disarm
    $script:armed = $key; $script:armedUntil = [DateTime]::Now.AddSeconds(3)
    if ($el) { Animate-Color $el.BorderBrush ([System.Windows.Media.SolidColorBrush]::ColorProperty) "#CCFFC23A" 150 }
    $script:armedEl = $el
}
function Disarm {
    if ($script:armedEl) { Animate-Color $script:armedEl.BorderBrush ([System.Windows.Media.SolidColorBrush]::ColorProperty) "#00FFC23A" 250 }
    $script:armed = $null; $script:armedEl = $null
}

# ---------- extra services ----------
function Svc-Label($v) {
    # what the service's chip says: the model in memory, the one loading, or the service state
    if ($v.kind -eq "sillytavern") { if ($v.up) { return "running" } else { return "offline" } }
    if (-not $v.up) { return "offline" }
    $id = $v.loading; if (-not $id) { $id = $v.current }
    if (-not $id) { if ($v.kind -eq "comfyui") { return "idle" } else { return "no model" } }
    $hit = @($v.models | Where-Object { $_.id -eq $id }) | Select-Object -First 1
    if ($hit) { return $hit.short }
    return ($id -split '[\\/]')[-1]
}
function Svc-ChipModel($v, $i) {
    $st = [string]$v.state; if (-not $PALETTE.ContainsKey($st)) { $st = "unknown" }
    $full = $v.current; if ($v.loading) { $full = $v.loading }
    if (-not $full) { $full = Svc-Label $v }
    return [pscustomobject]@{ id = "svc:$i"; name = [string]$full; short = (Svc-Label $v); state = $st; size_gb = 0; fits = $true; svc = $i }
}
function Send-SvcAction($i, $op, $model) {
    $url = "$Base/action/svc?i=$i&op=$op"
    if ($model) { $url += "&model=" + [Uri]::EscapeDataString($model) }
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, $url)
    $req.Headers.Add("X-ModelState", "1")
    $script:actTask = $http.SendAsync($req)
    $script:nextPoll = [DateTime]::Now
}
function Build-SvcMenu($i) {
    $box = $ModelMenuItems
    $box.Children.Clear()
    $v = @($script:last.services)[$i]
    $h = New-Object System.Windows.Controls.StackPanel; $h.Margin = "12,8,12,6"
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = $v.name; $t1.FontFamily = $FONT; $t1.FontSize = 13; $t1.FontWeight = "SemiBold"; $t1.Foreground = B "#F2FFFFFF"
    $h.Children.Add($t1) | Out-Null
    $line = "OFFLINE"; $col = "#99FFFFFF"
    if ($v.up) { $line = "RUNNING"; $col = "#7CFFA4" }
    if ($v.info) { $line += "   -   $($v.info)" }
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = $line; $t2.FontFamily = $FONT; $t2.FontSize = 10.5; $t2.FontWeight = "SemiBold"; $t2.Foreground = B $col; $t2.Margin = "0,2,0,0"
    $h.Children.Add($t2) | Out-Null
    if ($v.message) {
        $t3 = New-Object System.Windows.Controls.TextBlock
        $t3.Text = $v.message; $t3.FontFamily = $FONT; $t3.FontSize = 10.5; $t3.Foreground = B "#FFC94D"; $t3.Margin = "0,3,0,0"
        $t3.TextWrapping = "Wrap"; $t3.MaxWidth = 300
        $h.Children.Add($t3) | Out-Null
    }
    $box.Children.Add($h) | Out-Null
    if ($v.kind -eq "sillytavern") { return }
    New-MenuSep $box
    if ($v.can_unload -and ($v.current -or $v.kind -eq "comfyui")) {
        $txt = "Unload model"; if ($v.kind -eq "comfyui") { $txt = "Free VRAM (unload models)" }
        New-MenuRow ([char]0xE898) $txt "svc:${i}:unload" "#FF8A8E" $true $box | Out-Null
        New-MenuSep $box
    }
    if ($v.kind -eq "comfyui") {
        New-MenuRow ([char]0xE946) "ComfyUI loads a model when a workflow runs" "none" "#99FFFFFF" $false $box | Out-Null
    }
    $ms = @($v.models); $n = 0
    foreach ($m in $ms) {
        if ($n -ge 400) { New-MenuRow ([char]0xE712) "...and $($ms.Count - 400) more" "none" "#99FFFFFF" $false $box | Out-Null; break }
        $n++
        if ($m.state -eq "live") { New-MenuRow ([char]0xE73E) "$($m.short)   (in memory)" "none" "#7CFFA4" $false $box | Out-Null }
        elseif ($m.state -eq "loading") { New-MenuRow ([char]0xE895) "$($m.short)   loading..." "none" "#6FB8FF" $false $box | Out-Null }
        elseif ($v.can_load -and -not $v.loading) { New-MenuRow ([char]0xE768) "Load $($m.short)" "svc:${i}:load:$($m.id)" "#E6FFFFFF" $true $box | Out-Null }
        else { New-MenuRow ([char]0xE7C3) $m.short "none" "#99FFFFFF" $false $box | Out-Null }
    }
    if ($ms.Count -eq 0) { New-MenuRow ([char]0xE946) "No models found" "none" "#99FFFFFF" $false $box | Out-Null }
}

# ---------- several servers: one segment each, like an accordion ----------
function Build-SvcModelMenu($i, $mid) {
    $box = $ModelMenuItems
    $box.Children.Clear()
    $v = @($script:last.services)[$i]
    $m = @($v.models | Where-Object { $_.id -eq $mid }) | Select-Object -First 1
    if (-not $m) { Build-SvcMenu $i; return }
    $p = $PALETTE[[string]$m.state]; if (-not $p) { $p = $PALETTE.unknown }
    $h = New-Object System.Windows.Controls.StackPanel; $h.Margin = "12,8,12,6"
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = $m.name; $t1.FontFamily = $FONT; $t1.FontSize = 13; $t1.FontWeight = "SemiBold"; $t1.Foreground = B "#F2FFFFFF"
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = "$($v.name)   -   $($p.label)"; $t2.FontFamily = $FONT; $t2.FontSize = 10.5; $t2.FontWeight = "SemiBold"
    $t2.Foreground = B $p.mid; $t2.Margin = "0,2,0,0"
    $h.Children.Add($t1) | Out-Null; $h.Children.Add($t2) | Out-Null
    $box.Children.Add($h) | Out-Null
    New-MenuSep $box
    if (-not $v.up) {
        New-MenuRow ([char]0xE71A) "$($v.name) isn't running" "none" "#99FFFFFF" $false $box | Out-Null
    } elseif ($m.state -eq "live") {
        $txt = "Unload"; if ($v.kind -eq "comfyui") { $txt = "Free VRAM (unload models)" }
        if ($v.can_unload) { New-MenuRow ([char]0xE898) $txt "svc:${i}:unload" "#FF8A8E" $true $box | Out-Null }
    } elseif ($m.state -eq "loading") {
        New-MenuRow ([char]0xE895) "Loading..." "none" "#6FB8FF" $false $box | Out-Null
    } elseif ($v.kind -eq "comfyui") {
        New-MenuRow ([char]0xE946) "ComfyUI loads it when a workflow uses it" "none" "#99FFFFFF" $false $box | Out-Null
    } elseif ($v.can_load -and -not $v.loading) {
        New-MenuRow ([char]0xE768) "Load" "svc:${i}:load:$($m.id)" "#6FB8FF" $true $box | Out-Null
        $cur = @($v.models | Where-Object { $_.state -eq "live" }) | Select-Object -First 1
        if ($cur) {
            $n = New-Object System.Windows.Controls.TextBlock
            $n.Text = "Unloads $($cur.short)"; $n.FontFamily = $FONT; $n.FontSize = 10.5
            $n.Foreground = B "#73FFFFFF"; $n.Margin = "48,-3,12,4"
            $box.Children.Add($n) | Out-Null
        }
    } elseif ($v.message) {
        New-MenuRow ([char]0xE946) $v.message "none" "#FFC94D" $false $box | Out-Null
    }
    New-MenuSep $box
    New-MenuRow ([char]0xE8FD) "All models..." "svcall:$i" "#B3FFFFFF" $true $box | Out-Null
}

function New-Fake($id, $i, $name, $short, $state) {
    return [pscustomobject]@{ id = $id; mid = $null; svc = $i; name = $name; short = $short; state = $state; size_gb = 0; fits = $true }
}
function Build-Groups($s) {
    $svcs = @(); if ($s -and $s.services) { $svcs = @($s.services) }
    if (-not $s -or $svcs.Count -eq 0) { return $null }
    $list = New-Object System.Collections.ArrayList
    $mains = @($s.models | Where-Object { $script:cfg.hidden -notcontains $_.id })
    [void]$list.Add(@{ key = "main"; title = (Label-Text); kind = "main"; up = ($s.server -eq "up"); all = $mains; models = $mains; act = $s.activity; svc = $null })
    for ($i = 0; $i -lt $svcs.Count; $i++) {
        $v = $svcs[$i]
        if ($v.kind -eq "sillytavern") {
            $st = "dead"; $sh = "offline"; if ($v.up) { $st = "live"; $sh = "running" }
            $ms = @(New-Fake "svc:${i}:@" $i $v.name $sh $st)
        } else {
            $ms = @()
            foreach ($m in @($v.models)) {
                if (-not $m) { continue }
                $st = [string]$m.state; if (-not $PALETTE.ContainsKey($st)) { $st = "unknown" }
                $ms += [pscustomobject]@{ id = "svc:${i}:$($m.id)"; mid = [string]$m.id; svc = $i; name = [string]$m.name; short = [string]$m.short; state = $st; size_gb = 0; fits = $true }
            }
        }
        [void]$list.Add(@{ key = "svc:$i"; title = [string]$v.name; kind = [string]$v.kind; up = [bool]$v.up; all = $ms; models = $ms; act = $v.activity; svc = $i; info = $v.info })
    }
    foreach ($g in $list) {
        $states = @($g.all | ForEach-Object { $_.state })
        $g.live = @($states | Where-Object { $_ -eq "live" }).Count
        $g.total = $states.Count
        if (-not $g.up) { $g.led = "dead" }
        elseif ($states -contains "loading") { $g.led = "loading" }
        elseif ($g.live -gt 0) { $g.led = "live" }
        else { $g.led = "idle" }
        if ($g.kind -eq "sillytavern") { $g.count = ""; $g.countCol = "#00000000" }
        elseif (-not $g.up) { $g.count = "offline"; $g.countCol = "#FF7A7E" }
        elseif ($g.total -eq 0) { $g.count = "no models"; $g.countCol = "#FF7A7E" }
        else { $g.count = "$($g.live)/$($g.total)"; if ($g.live -gt 0) { $g.countCol = "#7CFFA4" } else { $g.countCol = "#FFC94D" } }
        $g.actText = ""
        $a = $g.act
        if ($a -and ($a.phase -eq "reading" -or $a.phase -eq "generating")) {
            if ($a.progress -ne $null) { $g.actText = "$([int]([double]$a.progress * 100))%" } else { $g.actText = "busy" }
        } elseif ($a -and $a.phase -eq "writing") { $g.actText = "$([Math]::Round([double]$a.tps)) t/s" }
        # chips in the drawer: what's in memory first; long lists end in "+N more"
        $vis = @($g.models)
        if ($g.svc -ne $null -and $g.kind -ne "sillytavern") {
            $rank = { if ($_.state -eq "live") { 0 } elseif ($_.state -eq "loading") { 1 } else { 2 } }
            $vis = @($vis | Sort-Object -Property @{ Expression = $rank }, @{ Expression = { [array]::IndexOf($g.models, $_) } })
            if ($vis.Count -eq 0) { $vis = @(New-Fake "svc:$($g.svc):+more" $g.svc "No models found" "No models" "unknown") }
        } elseif ($vis.Count -eq 0) {
            $vis = @([pscustomobject]@{ id = "<empty>"; name = "No models shown"; state = "unknown"; size_gb = 0; fits = $true })
        }
        $g.visible = $vis
    }
    return $list
}
function Expanded-Key {
    $k = $script:cfg.expanded
    if ($k -eq $null) { return $null }
    foreach ($g in $script:groups) { if ($g.key -eq $k) { return $k } }
    return "main"
}
function Set-Orb($u, $led) {
    $p = $PALETTE[$led]
    $cp = [System.Windows.Media.GradientStop]::ColorProperty
    Animate-Color $u.orbStops[0] $cp $p.hi 450
    Animate-Color $u.orbStops[1] $cp $p.mid 450
    Animate-Color $u.orbStops[2] $cp $p.lo 450
    Animate-Color $u.haloStops[0] $cp $p.glow 450
    Animate-Color $u.haloStops[1] $cp ("#00" + $p.glow.TrimStart("#")) 450
    $op = [System.Windows.UIElement]::OpacityProperty
    $glow = @{ live = 0.45; loading = 0.6; idle = 0.4; dead = 0.0 }[$led]
    if ($led -eq "loading") { $u.orb.BeginAnimation($op, (Pulse 520 1 0.45)) } else { $u.orb.BeginAnimation($op, $null); $u.orb.Opacity = 1 }
    Animate-Double $u.halo $op $glow 450
    $u.led = $led
}
function New-Segment($g, $first) {
    # a server's head in the top row: light, name, in memory / installed, a dot per model, what it's doing
    $u = @{ key = $g.key; open = $false; led = $null }
    $head = New-Object System.Windows.Controls.Border
    $head.CornerRadius = 15; $head.Height = 30; $head.Padding = "10,0,11,0"; $head.Cursor = "Hand"; $head.BorderThickness = 1
    $head.Margin = "0,2,5,2"; $head.VerticalAlignment = "Top"
    $bg = New-Object System.Windows.Media.LinearGradientBrush; $bg.StartPoint = "0,0"; $bg.EndPoint = "0,1"
    $b0 = [System.Windows.Media.GradientStop]::new((C "#0BFFFFFF"), 0)
    $b1 = [System.Windows.Media.GradientStop]::new((C "#05FFFFFF"), 1)
    $bg.GradientStops.Add($b0); $bg.GradientStops.Add($b1)
    $head.Background = $bg
    $head.BorderBrush = New-Object System.Windows.Media.SolidColorBrush (C "#00FFFFFF")
    $head.Tag = $g.key
    $head.Add_MouseEnter({ param($sn, $e) if (-not $script:segs[$sn.Tag].open) { Animate-Color $sn.Background.GradientStops[0] ([System.Windows.Media.GradientStop]::ColorProperty) "#1AFFFFFF" 120 } })
    $head.Add_MouseLeave({ param($sn, $e) if (-not $script:segs[$sn.Tag].open) { Animate-Color $sn.Background.GradientStops[0] ([System.Windows.Media.GradientStop]::ColorProperty) "#0BFFFFFF" 200 } })
    $head.Add_PreviewMouseLeftButtonDown({ param($sn, $e) $script:pressHead = $sn.Tag })
    $hp = New-Object System.Windows.Controls.StackPanel; $hp.Orientation = "Horizontal"; $hp.VerticalAlignment = "Center"
    $og = New-Object System.Windows.Controls.Grid; $og.Width = 9; $og.Height = 9; $og.VerticalAlignment = "Center"
    $halo = New-Object System.Windows.Shapes.Ellipse; $halo.IsHitTestVisible = $false; $halo.Opacity = 0
    $halo.Width = 24; $halo.Height = 24
    [System.Windows.Controls.Canvas]::SetLeft($halo, -7.5); [System.Windows.Controls.Canvas]::SetTop($halo, -7.5)
    $hg = New-Object System.Windows.Media.RadialGradientBrush
    $h0 = [System.Windows.Media.GradientStop]::new((C "#000000"), 0.1)
    $h1 = [System.Windows.Media.GradientStop]::new((C "#00000000"), 1)
    $hg.GradientStops.Add($h0); $hg.GradientStops.Add($h1); $halo.Fill = $hg
    $orbGlow = New-Object System.Windows.Controls.Canvas; $orbGlow.IsHitTestVisible = $false; $orbGlow.Children.Add($halo) | Out-Null
    $orb = New-Object System.Windows.Shapes.Ellipse
    $rg = New-Object System.Windows.Media.RadialGradientBrush
    $rg.GradientOrigin = "0.35,0.3"; $rg.Center = "0.45,0.42"; $rg.RadiusX = 0.62; $rg.RadiusY = 0.62
    $s0 = [System.Windows.Media.GradientStop]::new((C "#E0E0E0"), 0)
    $s1 = [System.Windows.Media.GradientStop]::new((C "#7E7E86"), 0.55)
    $s2 = [System.Windows.Media.GradientStop]::new((C "#2E2E33"), 1)
    $rg.GradientStops.Add($s0); $rg.GradientStops.Add($s1); $rg.GradientStops.Add($s2)
    $orb.Fill = $rg
    $og.Children.Add($orbGlow) | Out-Null; $og.Children.Add($orb) | Out-Null
    $name = New-Object System.Windows.Controls.TextBlock
    $name.Text = $g.title; $name.FontFamily = $FONT; $name.FontSize = 11; $name.FontWeight = "Bold"; $name.Margin = "7,0,0,0"
    $name.VerticalAlignment = "Center"; $name.Foreground = B "#EBFFFFFF"
    $count = New-Object System.Windows.Controls.TextBlock
    $count.FontFamily = $FONT; $count.FontSize = 10; $count.FontWeight = "SemiBold"; $count.Margin = "7,1,0,0"; $count.VerticalAlignment = "Center"
    $dots = New-Object System.Windows.Controls.StackPanel; $dots.Orientation = "Horizontal"; $dots.Margin = "8,0,0,0"; $dots.VerticalAlignment = "Center"
    # activity ("45%", "31 t/s"): right below the server's name, never wider than it, inside the head's fixed height
    $act = New-Object System.Windows.Controls.TextBlock
    $act.FontFamily = $FONT; $act.FontSize = 8.5; $act.FontWeight = "Bold"; $act.IsHitTestVisible = $false; $act.TextWrapping = "NoWrap"
    $act.TextTrimming = "CharacterEllipsis"; $act.Foreground = B "#F27FC4FF"; $act.Margin = "7,-3,0,0"; $act.HorizontalAlignment = "Left"
    $bnd = New-Object System.Windows.Data.Binding "ActualWidth"; $bnd.Source = $name
    [void]$act.SetBinding([System.Windows.FrameworkElement]::MaxWidthProperty, $bnd)
    $nameCol = New-Object System.Windows.Controls.StackPanel; $nameCol.Orientation = "Vertical"; $nameCol.VerticalAlignment = "Center"
    $nameCol.Children.Add($name) | Out-Null; $nameCol.Children.Add($act) | Out-Null
    foreach ($el in @($og, $nameCol, $count, $dots)) { $hp.Children.Add($el) | Out-Null }
    $head.Child = $hp
    $u.seg = $head; $u.head = $head; $u.orb = $orb; $u.halo = $halo; $u.orbStops = @($s0, $s1, $s2); $u.haloStops = @($h0, $h1)
    $u.name = $name; $u.count = $count; $u.dots = $dots; $u.act = $act; $u.bg = @($b0, $b1)
    return $u
}
function Set-HeadOpen($u, $open) {
    # the open server's head lifts and takes its colour; the drawer below is edged in the same colour
    $u.open = $open
    $p = $PALETTE[$u.led]; if (-not $p) { $p = $PALETTE.unknown }
    $hex = $p.mid.TrimStart("#")
    $cp = [System.Windows.Media.GradientStop]::ColorProperty
    $sc = [System.Windows.Media.SolidColorBrush]::ColorProperty
    if ($open) {
        Animate-Color $u.head.BorderBrush $sc "#99$hex" 300
        Animate-Color $u.bg[0] $cp "#1CFFFFFF" 300; Animate-Color $u.bg[1] $cp "#0DFFFFFF" 300
        $Drawer.BorderBrush = New-Object System.Windows.Media.SolidColorBrush (C "#70$hex")
        $Notch.Stroke = New-Object System.Windows.Media.SolidColorBrush (C "#99$hex")
    } else {
        Animate-Color $u.head.BorderBrush $sc "#00$hex" 300
        Animate-Color $u.bg[0] $cp "#0BFFFFFF" 300; Animate-Color $u.bg[1] $cp "#05FFFFFF" 300
    }
}
function Max-Content {
    # the widest the pill's content may get: the screen it's on, minus the window margins and some air
    $wa = Screen-Area
    return [Math]::Max(300, $wa.Width - 36 - 12 - 24)
}
function Screen-Area {
    try {
        $h = (New-Object System.Windows.Interop.WindowInteropHelper $win).Handle
        $sc = [System.Windows.Forms.Screen]::FromHandle($h).WorkingArea
        $k = 1.0
        $src = [System.Windows.PresentationSource]::FromVisual($win)
        if ($src) { $k = $src.CompositionTarget.TransformToDevice.M11 }
        return [System.Windows.Rect]::new($sc.Left / $k, $sc.Top / $k, $sc.Width / $k, $sc.Height / $k)
    } catch { return [System.Windows.SystemParameters]::WorkArea }
}
function Cap-Rows($panel, $maxW, $maxRows, $moreId, $moreName, $svcI) {
    # keep a wrapping panel to $maxRows rows: past that, the last place becomes a "+N more" chip
    $more = $script:chipMap[$moreId]
    if ($more) { $panel.Children.Remove($more.root) }
    $kids = @($panel.Children)
    foreach ($k in $kids) { $k.Visibility = "Visible"; $k.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity)) }
    $x = 0.0; $row = 1; $cut = -1; $rowStart = 0
    for ($i = 0; $i -lt $kids.Count; $i++) {
        $w = $kids[$i].DesiredSize.Width
        if ($x -gt 0 -and $x + $w -gt $maxW) { $row++; $x = 0.0; $rowStart = $i }
        if ($row -gt $maxRows) { $cut = $i; break }
        $x += $w
    }
    if ($cut -lt 0) { return }
    $left = $kids.Count - $cut
    if (-not $more) {
        $more = New-Chip ([pscustomobject]@{ id = $moreId; mid = $null; svc = $svcI; name = $moreName; short = "+$left more"; state = "unknown"; size_gb = 0; fits = $true })
        $script:chipMap[$moreId] = $more
    }
    # the last row is kids[$lastStart .. $cut-1]; drop chips from its end until "+N more" fits
    $lastStart = 0; $x = 0.0; $row = 1
    for ($i = 0; $i -lt $cut; $i++) { $w = $kids[$i].DesiredSize.Width; if ($x -gt 0 -and $x + $w -gt $maxW) { $row++; $x = 0.0; $lastStart = $i }; $x += $w }
    $end = $cut
    while ($true) {
        $more.name.Text = "+$($kids.Count - $end) more"; $more.model.short = "+$($kids.Count - $end) more"
        $more.root.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
        $used = 0.0; for ($i = $lastStart; $i -lt $end; $i++) { $used += $kids[$i].DesiredSize.Width }
        if ($used + $more.root.DesiredSize.Width -le $maxW -or $end -le $lastStart) { break }
        $end--
    }
    for ($i = $end; $i -lt $kids.Count; $i++) { $kids[$i].Visibility = "Collapsed" }
    $panel.Children.Insert($end, $more.root)
}
function Open-Drawer($animate) {
    # slide the drawer to the height its models need (or shut), then let it size itself
    $exp = Expanded-Key
    $mh = [System.Windows.FrameworkElement]::MaxHeightProperty
    $op = [System.Windows.UIElement]::OpacityProperty
    $from = $DrawerClip.ActualHeight
    if ($exp -eq $null -or $DrawerChips.Children.Count -eq 0) {
        $an = [System.Windows.Media.Animation.DoubleAnimation]::new($from, 0, (Dur 260)); $an.EasingFunction = Ease
        $an.Add_Completed({ if ((Expanded-Key) -eq $null) { $DrawerHost.Visibility = "Collapsed"; $DrawerChips.Children.Clear() } })
        $DrawerClip.BeginAnimation($mh, $an)
        Animate-Double $Notch $op 0 150
        return
    }
    $DrawerHost.Visibility = "Visible"
    $Drawer.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
    $to = $Drawer.DesiredSize.Height
    if (-not $animate) { $DrawerClip.BeginAnimation($mh, $null); $DrawerClip.MaxHeight = [double]::PositiveInfinity; $Notch.Opacity = 1; return }
    $an = [System.Windows.Media.Animation.DoubleAnimation]::new($from, $to, (Dur 340)); $an.EasingFunction = Ease
    $an.Add_Completed({
        if ((Expanded-Key) -ne $null) { $DrawerClip.BeginAnimation([System.Windows.FrameworkElement]::MaxHeightProperty, $null); $DrawerClip.MaxHeight = [double]::PositiveInfinity }
    })
    $DrawerClip.BeginAnimation($mh, $an)
    Animate-Double $Notch $op 1 250
}
function Place-Notch {
    $exp = Expanded-Key; $u = $null; if ($exp) { $u = $script:segs[$exp] }
    if (-not $u -or $u.head.ActualWidth -le 0) { return }
    try {
        $pt = $u.head.TranslatePoint([System.Windows.Point]::new($u.head.ActualWidth / 2, $u.head.ActualHeight), $DrawerHost)
        [System.Windows.Controls.Canvas]::SetLeft($Notch, $pt.X - 6)
        [System.Windows.Controls.Canvas]::SetTop($Notch, 0)
    } catch {}
}
function Toggle-Group($key) {
    if ((Expanded-Key) -eq $key) { $script:cfg.expanded = $null } else { $script:cfg.expanded = $key }
    Save-Config
    $script:drawerKey = "~"          # rebuild the drawer for the new server
    Render
}
$script:groups = $null; $script:segs = @{}; $script:pressHead = $null; $script:drawerKey = ""
function Render-Groups($s) {
    $groups = $script:groups
    $maxW = Max-Content
    $Brand.Visibility = "Collapsed"; $BrandDiv.Visibility = "Collapsed"
    # top row: one head per server
    $order = "G|" + (($groups | ForEach-Object { "$($_.key)=$($_.title)" }) -join "|")
    if ($order -ne $script:order) {
        $script:order = $order
        $Chips.Children.Clear(); $script:segs = @{}
        foreach ($g in $groups) {
            $u = New-Segment $g $false
            $script:segs[$g.key] = $u
            $Chips.Children.Add($u.head) | Out-Null
            Set-Orb $u $g.led
        }
        $script:drawerKey = "~"
    }
    $Chips.MaxWidth = [Math]::Max(200, $maxW - 72)
    # the drawer: the open server's models, wrapping under the heads, never wider than the screen
    $exp = Expanded-Key
    $eg = $null; foreach ($g in $groups) { if ($g.key -eq $exp) { $eg = $g } }
    $dkey = "none"; if ($eg) { $dkey = "$($eg.key):" + (($eg.visible | ForEach-Object { $_.id }) -join ",") }
    $DrawerChips.MaxWidth = [Math]::Max(200, $maxW - 18)
    if ($dkey -ne $script:drawerKey) {
        $animate = $true
        $script:drawerKey = $dkey
        $script:chipMap = @{}
        if ($eg) {
            $DrawerChips.Children.Clear()
            foreach ($m in $eg.visible) { $c = New-Chip $m; $script:chipMap[$m.id] = $c; $DrawerChips.Children.Add($c.root) | Out-Null }
        }
        foreach ($g in $groups) { $u = $script:segs[$g.key]; if ($u) { $want = ($g.key -eq $exp); if ($want -ne $u.open) { Set-HeadOpen $u $want } } }
        $moreId = "<more>"; $svcI = $null
        if ($eg -and $eg.svc -ne $null) { $moreId = "svc:$($eg.svc):+more"; $svcI = $eg.svc }
        if ($eg) { Cap-Rows $DrawerChips $DrawerChips.MaxWidth 5 $moreId "more models" $svcI }
        Open-Drawer $animate
    } elseif ($eg) {
        $moreId = "<more>"; $svcI = $null
        if ($eg.svc -ne $null) { $moreId = "svc:$($eg.svc):+more"; $svcI = $eg.svc }
        Cap-Rows $DrawerChips $DrawerChips.MaxWidth 5 $moreId "more models" $svcI
    }
    $win.Dispatcher.BeginInvoke([Action]{ Place-Notch }, [System.Windows.Threading.DispatcherPriority]::Loaded) | Out-Null
    $script:anyLoading = $false; $script:revBucket = 0; $script:anyReading = $false
    foreach ($g in $groups) {
        $u = $script:segs[$g.key]; if (-not $u) { continue }
        if ($u.led -ne $g.led) { Set-Orb $u $g.led; if ($u.open) { Set-HeadOpen $u $true } }
        if ($g.up) { $u.name.Foreground = B "#EBFFFFFF" } else { $u.name.Foreground = B "#80FFFFFF" }
        $u.count.Text = $g.count; $u.count.Foreground = B $g.countCol
        if ($g.count) { $u.count.Visibility = "Visible" } else { $u.count.Visibility = "Collapsed" }
        $u.act.Text = $g.actText
        if ($g.actText -match 't/s$') { $u.act.Foreground = B "#F29DFFB8" } else { $u.act.Foreground = B "#F27FC4FF" }   # revving % blue, writing green
        if ($g.actText) { $u.act.Visibility = "Visible" } else { $u.act.Visibility = "Collapsed" }
        $u.dots.Children.Clear()
        if ($g.kind -ne "sillytavern") {
            foreach ($m in @($g.all | Select-Object -First 8)) {
                $dot = New-Object System.Windows.Shapes.Ellipse; $dot.Width = 5; $dot.Height = 5; $dot.Margin = "0,0,2,0"
                $pc = $PALETTE[[string]$m.state]; if (-not $pc) { $pc = $PALETTE.unknown }
                $dot.Fill = B $pc.mid
                if ($m.state -eq "live" -or $m.state -eq "loading") { $dot.Opacity = 0.95 } else { $dot.Opacity = 0.55 }
                $u.dots.Children.Add($dot) | Out-Null
            }
        }
        if ($u.dots.Children.Count -eq 0) { $u.dots.Visibility = "Collapsed" } else { $u.dots.Visibility = "Visible" }
        $tip = $g.title
        if ($g.info) { $tip += "$DOT$($g.info)" }
        $u.head.ToolTip = $tip
        if ($g.key -eq $exp) {
            foreach ($m in $g.visible) {
                $c = $script:chipMap[$m.id]; if (-not $c) { continue }
                Set-ChipState $c $m $g.up
                if ($ACTIVITY) {
                    $on = $false
                    if ($g.svc -eq $null) { $on = ($m.id -eq $s.current) } else { $on = ($m.state -eq "live") }
                    $a = $null; if ($on) { $a = $g.act }
                    Set-Activity $c $a
                }
            }
        }
        if ($g.actText -and $g.key -ne $exp -and $g.act -and ($g.act.phase -eq "reading" -or $g.act.phase -eq "generating")) { $script:anyReading = $true }
    }
}
# ---------- memory gauge ----------
# One bar per memory pool (RAM / unified memory, and the GPU), split into what's using it: System (the OS, browser,
# everything that isn't AI), each model's weights and its context (striped), caches, A1111 / ComfyUI / SillyTavern.
# one colour and one word per kind of memory (the word sits inside its piece of the bar)
$MEM_COL = @{ system = "#8B93A1"; weights = "#FF9F0A"; context = "#0A84FF"; cache = "#BF5AF2"; runtime = "#2DD4BF"; a1111 = "#FFD60A"; comfyui = "#FF375F"; sillytavern = "#30D158" }
$MEM_WORD = @{ system = "SYSTEM"; weights = "MODEL"; context = "CONTEXT"; cache = "CACHE"; runtime = "ENGINE"; a1111 = "IMAGES"; comfyui = "COMFYUI"; sillytavern = "TAVERN"; free = "FREE" }
$GB = [double]1073741824
$script:memUi = @{}; $script:memOrder = ""
function Mem-Pools {
    if (-not $script:cfg.memory -or -not $script:last -or -not $script:last.memory) { return @() }
    return @(@($script:last.memory.pools) | Where-Object { $_ -and $_.total -gt 0 })
}
function Mem-Kind($b) {
    if ($b.kind -eq "service") {
        try { return [string]@($script:last.services)[[int]([string]$b.key).Substring(2)].kind } catch { return "a1111" }
    }
    return [string]$b.kind
}
function Mem-Color($b) {
    $c = $MEM_COL[(Mem-Kind $b)]; if ($c) { return $c }
    return "#8B93A1"
}
function Mem-Word($b) { return [string]$MEM_WORD[(Mem-Kind $b)] }
function New-MemWord($word, $fg) {
    # the word inside a piece of the bar, always at its full size; Fit-MemWord cuts it short ("CONTE...") to the
    # piece's width. The piece has a fixed size and clips, so text never resizes anything.
    $t = New-Object System.Windows.Controls.TextBlock; $t.Text = $word; $t.FontFamily = $FONT; $t.FontSize = 8.5; $t.FontWeight = "Bold"
    $t.Foreground = B $fg; $t.IsHitTestVisible = $false; $t.TextWrapping = "NoWrap"
    $t.HorizontalAlignment = "Center"; $t.VerticalAlignment = "Center"; $t.Tag = $word
    return $t
}
$script:wordW = @{}
function Word-Width($s) {
    if (-not $script:wordW.ContainsKey($s)) {
        $m = New-Object System.Windows.Controls.TextBlock; $m.Text = $s; $m.FontFamily = $FONT; $m.FontSize = 8.5; $m.FontWeight = "Bold"
        $m.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
        $script:wordW[$s] = $m.DesiredSize.Width
    }
    return $script:wordW[$s]
}
function Fit-MemWord($t, $w) {
    # the longest start of the word that fits the piece's width $w, with "..." when cut; nothing if not even 1 letter fits
    if ($t -eq $null) { return }
    $full = [string]$t.Tag; $room = $w - 6
    $s = ""
    if ((Word-Width $full) -le $room) { $s = $full }
    else {
        for ($n = $full.Length - 1; $n -ge 1; $n--) {
            $c = $full.Substring(0, $n) + [char]0x2026
            if ((Word-Width $c) -le $room) { $s = $c; break }
        }
    }
    if ($t.Text -ne $s) { $t.Text = $s }
}
function New-Logo {
    # MSMS: the letters are little memory gauges, pulled tight so they interlock. The first "MS" is full of the
    # ready green, the second "MS" half full of the revving blue. Each letter cuts a thin gap (the pill's colour)
    # into the one it overlaps, so the overlaps stay crisp. Drawn as outlines, so the fill line is exact.
    $size = 13.0; $track = -0.10 * $size; $knock = 0.06 * $size * 2
    $tf = [System.Windows.Media.Typeface]::new([System.Windows.Media.FontFamily]::new("Segoe UI"), [System.Windows.FontStyles]::Normal,
                                               [System.Windows.FontWeights]::Black, [System.Windows.FontStretches]::Normal)
    $spec = @(@("M", "#5BE584", "#1E9E4A", 1.0), @("S", "#5BE584", "#1E9E4A", 1.0), @("M", "#6CB8FF", "#0A6CDB", 0.55), @("S", "#6CB8FF", "#0A6CDB", 0.55))
    $x = 0.0; $parts = @()
    $minX = [double]::MaxValue; $minY = [double]::MaxValue; $maxX = [double]::MinValue; $maxY = [double]::MinValue
    foreach ($l in $spec) {
        $ft = $null
        try { $ft = [System.Windows.Media.FormattedText]::new($l[0], [Globalization.CultureInfo]::InvariantCulture, [System.Windows.FlowDirection]::LeftToRight, $tf, $size, [System.Windows.Media.Brushes]::White, 1.0) }
        catch { $ft = [System.Windows.Media.FormattedText]::new($l[0], [Globalization.CultureInfo]::InvariantCulture, [System.Windows.FlowDirection]::LeftToRight, $tf, $size, [System.Windows.Media.Brushes]::White) }
        $geo = $ft.BuildGeometry([System.Windows.Point]::new($x, 0))
        $bd = $geo.Bounds
        $minX = [Math]::Min($minX, $bd.Left); $minY = [Math]::Min($minY, $bd.Top); $maxX = [Math]::Max($maxX, $bd.Right); $maxY = [Math]::Max($maxY, $bd.Bottom)
        $parts += , @($geo, $l)
        $x += $ft.WidthIncludingTrailingWhitespace + $track
    }
    $pad = $knock / 2 + 0.5
    $cv = New-Object System.Windows.Controls.Canvas
    $cv.Width = ($maxX - $minX) + 2 * $pad; $cv.Height = ($maxY - $minY) + 2 * $pad
    $cv.HorizontalAlignment = "Left"; $cv.VerticalAlignment = "Center"; $cv.Background = B "#01000000"
    foreach ($pt in $parts) {
        $geo = $pt[0]; $l = $pt[1]
        $kp = New-Object System.Windows.Shapes.Path; $kp.Data = $geo; $kp.Stroke = B "#FF17181B"; $kp.StrokeThickness = $knock
        $kp.StrokeLineJoin = "Round"; $kp.IsHitTestVisible = $false
        $fp = New-Object System.Windows.Shapes.Path; $fp.Data = $geo; $fp.IsHitTestVisible = $false
        $g = New-Object System.Windows.Media.LinearGradientBrush; $g.StartPoint = "0,0"; $g.EndPoint = "0,1"   # over the letter's own box
        if ($l[3] -ge 1) {
            $g.GradientStops.Add([System.Windows.Media.GradientStop]::new((C $l[1]), 0))
            $g.GradientStops.Add([System.Windows.Media.GradientStop]::new((C $l[2]), 1))
        } else {
            $cut = 1 - $l[3]
            foreach ($st in @(@("#2EFFFFFF", 0), @("#2EFFFFFF", $cut), @("#D9FFFFFF", $cut), @("#D9FFFFFF", $cut + 0.07), @($l[1], $cut + 0.07), @($l[2], 1))) {
                $g.GradientStops.Add([System.Windows.Media.GradientStop]::new((C $st[0]), $st[1]))
            }
        }
        $fp.Fill = $g
        foreach ($el in @($kp, $fp)) {
            [System.Windows.Controls.Canvas]::SetLeft($el, $pad - $minX); [System.Windows.Controls.Canvas]::SetTop($el, $pad - $minY)
            $cv.Children.Add($el) | Out-Null
        }
    }
    $wrap = New-Object System.Windows.Controls.Grid; $wrap.MinWidth = 44; $wrap.Margin = "0,0,10,0"; $wrap.VerticalAlignment = "Center"
    $wrap.Children.Add($cv) | Out-Null
    $wrap.ToolTip = "MSMS - Model Server Memory Status"; $wrap.Background = B "#01000000"
    return $wrap
}
function Mem-Label($p) {
    $n = [string]$p.name
    if ($n -eq "Unified memory") { return "MEMORY" }
    if ($n.StartsWith("GPU")) { return $n.Replace("GPU $([char]0x00B7) ", "").ToUpper() }
    return $n.ToUpper()
}
function Mem-Text($p, $b) {
    $pct = [Math]::Round(100 * $b.bytes / $p.total)
    return "$($b.name)$DOT$('{0:N1}' -f ($b.bytes / $GB)) GB ($pct%)$DOT$($b.note)"
}
function Shade($hex, $f) {
    $c = C $hex
    return [System.Windows.Media.Color]::FromArgb(255, [byte][Math]::Min(255, $c.R * $f), [byte][Math]::Min(255, $c.G * $f), [byte][Math]::Min(255, $c.B * $f))
}
function Show-MemInfo($poolId, $key) {
    if ($script:toastUntil -ne [DateTime]::MinValue) { return }
    $p = @(Mem-Pools | Where-Object { $_.id -eq $poolId }) | Select-Object -First 1
    if (-not $p) { return }
    if ($key -eq "<free>") { $b = [pscustomobject]@{ name = "Free"; bytes = [Math]::Max(0, $p.total - $p.used); note = "room left for models and context" } }
    else { $b = @($p.buckets | Where-Object { $_.key -eq $key }) | Select-Object -First 1 }
    if (-not $b) { return }
    $script:hoverId = "mem"; $script:hoverInfo = $true
    $ToastText.Text = Mem-Text $p $b
    $ToastText.Foreground = B "#CCFFFFFF"
    Animate-Double $Toast ([System.Windows.FrameworkElement]::HeightProperty) 22 180
    Animate-Double $Toast ([System.Windows.UIElement]::OpacityProperty) 1 180
    $ui = $script:memUi[$poolId]
    if ($ui) { foreach ($k in $ui.segs.Keys) { $o = 0.45; if ($k -eq $key) { $o = 1 }; Animate-Double $ui.segs[$k].grid ([System.Windows.UIElement]::OpacityProperty) $o 150 } }
}
function Hide-MemInfo($poolId) {
    if ($script:hoverInfo -and $script:hoverId -eq "mem") { Hide-Toast; $script:hoverInfo = $false; $script:hoverId = $null }
    $ui = $script:memUi[$poolId]
    if ($ui) { foreach ($k in $ui.segs.Keys) { Animate-Double $ui.segs[$k].grid ([System.Windows.UIElement]::OpacityProperty) 1 200 } }
}
function New-MemSeg($poolId, $b) {
    $g = New-Object System.Windows.Controls.Grid; $g.Height = 14; $g.Width = 0; $g.Cursor = "Hand"; $g.ClipToBounds = $true
    $g.Tag = @{ pool = $poolId; key = [string]$b.key; word = $null }
    $r = New-Object System.Windows.Shapes.Rectangle
    $lg = New-Object System.Windows.Media.LinearGradientBrush; $lg.StartPoint = "0,0"; $lg.EndPoint = "0,1"
    $t0 = [System.Windows.Media.GradientStop]::new((Shade (Mem-Color $b) 1.18), 0)
    $t1 = [System.Windows.Media.GradientStop]::new((Shade (Mem-Color $b) 0.78), 1)
    $lg.GradientStops.Add($t0); $lg.GradientStops.Add($t1)
    $r.Fill = $lg; $r.Margin = "0,0,1,0"
    $g.Children.Add($r) | Out-Null
    if ($b.kind -eq "context" -or $b.kind -eq "cache") {
        # stripes: memory that grows and shrinks (the context ones drift slowly)
        $a = "48"; if ($b.kind -eq "cache") { $a = "2E" }
        $sb = New-Object System.Windows.Media.LinearGradientBrush
        $sb.MappingMode = "Absolute"; $sb.SpreadMethod = "Repeat"; $sb.StartPoint = "0,0"; $sb.EndPoint = "4,-4"
        foreach ($st in @(@("#00FFFFFF", 0), @("#00FFFFFF", 0.55), @("#${a}FFFFFF", 0.55), @("#${a}FFFFFF", 1))) {
            $sb.GradientStops.Add([System.Windows.Media.GradientStop]::new((C $st[0]), $st[1]))
        }
        if ($b.kind -eq "context") {
            $mv = New-Object System.Windows.Media.TranslateTransform
            $sb.Transform = $mv
            $an = [System.Windows.Media.Animation.DoubleAnimation]::new(0, 8, (Dur 1300))
            $an.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $mv.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $an)
        }
        $s2 = New-Object System.Windows.Shapes.Rectangle; $s2.Fill = $sb; $s2.Margin = "0,0,1,0"; $s2.IsHitTestVisible = $false
        $g.Children.Add($s2) | Out-Null
    }
    $wd = Mem-Word $b
    if ($wd) {
        $fg = "#FF000000"   # every word inside the bar is black
        $lw = New-MemWord $wd $fg
        $g.Children.Add($lw) | Out-Null; $g.Tag.word = $lw
    }
    $g.Add_MouseEnter({ param($sn, $e) Show-MemInfo $sn.Tag.pool $sn.Tag.key })
    $g.Add_MouseLeave({ param($sn, $e) Hide-MemInfo $sn.Tag.pool })
    return @{ grid = $g; stops = @($t0, $t1); kind = [string]$b.kind; word = $g.Tag.word }
}
function New-MemRow($p) {
    $row = New-Object System.Windows.Controls.Grid; $row.Height = 20; $row.Margin = "6,0,6,0"; $row.Background = B "#00FFFFFF"
    foreach ($w in @("Auto", "*", "Auto")) {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        $cd.Width = [System.Windows.GridLengthConverter]::new().ConvertFromString($w)
        $row.ColumnDefinitions.Add($cd)
    }
    $lab = New-Object System.Windows.Controls.TextBlock
    $lab.FontFamily = $FONT; $lab.FontSize = 9; $lab.FontWeight = "Bold"; $lab.Foreground = B "#6BFFFFFF"
    $lab.VerticalAlignment = "Center"; $lab.MinWidth = 44; $lab.Margin = "0,0,10,0"
    $track = New-Object System.Windows.Controls.Border
    $track.Height = 14; $track.CornerRadius = 7; $track.Background = B "#12FFFFFF"; $track.VerticalAlignment = "Center"
    $track.BorderThickness = 1; $track.BorderBrush = B "#14FFFFFF"; $track.Cursor = "Hand"
    $canvas = New-Object System.Windows.Controls.StackPanel; $canvas.Orientation = "Horizontal"; $canvas.Margin = "-1"
    $clip = New-Object System.Windows.Media.RectangleGeometry; $clip.RadiusX = 7; $clip.RadiusY = 7
    $canvas.Clip = $clip
    $track.Child = $canvas
    $txt = New-Object System.Windows.Controls.TextBlock
    $txt.FontFamily = $FONT; $txt.FontSize = 10; $txt.FontWeight = "SemiBold"; $txt.VerticalAlignment = "Center"
    $txt.Margin = "10,0,0,0"; $txt.Foreground = B "#C7FFFFFF"
    [System.Windows.Controls.Grid]::SetColumn($lab, 0); [System.Windows.Controls.Grid]::SetColumn($track, 1); [System.Windows.Controls.Grid]::SetColumn($txt, 2)
    foreach ($el in @($lab, $track, $txt)) { $row.Children.Add($el) | Out-Null }
    $row.Tag = $p.id
    $row.Add_MouseLeftButtonDown({ param($sn, $e) $e.Handled = $true })
    $row.Add_MouseLeftButtonUp({ param($sn, $e) $e.Handled = $true; Open-MemMenu $sn.Tag $sn })
    $track.Add_MouseLeave({ param($sn, $e) Hide-MemInfo $sn.Parent.Tag })
    return @{ row = $row; label = $lab; track = $track; bar = $canvas; clip = $clip; text = $txt; segs = @{}; free = $null }
}
function Render-Memory {
    $pools = @(Mem-Pools)
    if ($pools.Count -eq 0) {
        if ($MemRows.Visibility -ne "Collapsed") { $MemRows.Visibility = "Collapsed"; $PillBody.MinWidth = 0 }
        return
    }
    $order = ($pools | ForEach-Object { $_.id }) -join "|"
    if ($order -ne $script:memOrder) {
        $script:memOrder = $order
        while ($MemRows.Children.Count -gt 1) { $MemRows.Children.RemoveAt(1) }
        $script:memUi = @{}
        foreach ($p in $pools) { $ui = New-MemRow $p; $script:memUi[$p.id] = $ui; $MemRows.Children.Add($ui.row) | Out-Null }
    }
    if ($MemRows.Visibility -ne "Visible") {
        $MemRows.Visibility = "Visible"; $MemRows.Opacity = 0
        Animate-Double $MemRows ([System.Windows.UIElement]::OpacityProperty) 1 400
    }
    # wide enough for a readable bar; the label stays left, power right, the models centred between them
    $PillBody.MinWidth = 380
    foreach ($p in $pools) {
        $ui = $script:memUi[$p.id]; if (-not $ui) { continue }
        if ($p.id -eq $pools[0].id) {
            # first bar: the MSMS logo where its name was; the name (MEMORY / RAM) goes into the bar's free part
            if (-not $ui.logo) {
                $lg = New-Logo; [System.Windows.Controls.Grid]::SetColumn($lg, 0); $ui.row.Children.Add($lg) | Out-Null
                $ui.label.Visibility = "Collapsed"; $ui.logo = $lg
            }
        } else { $ui.label.Text = Mem-Label $p }
        $frac = $p.used / $p.total
        $ui.text.Text = "$('{0:N1}' -f ($p.used / $GB)) / $([Math]::Round($p.total / $GB)) GB"
        # one calm look at any fill: the figure in the same colour as the MEMORY label, no red/amber, no pulsing outline
        $ui.text.Foreground = B "#6BFFFFFF"; $ui.track.BorderBrush = B "#14FFFFFF"
        $bw = $ui.track.ActualWidth - 2
        if ($bw -le 0) { $bw = 220 }
        $ui.clip.Rect = [System.Windows.Rect]::new(0, 0, $bw, 14)
        $keys = @($p.buckets | ForEach-Object { [string]$_.key })
        foreach ($k in @($ui.segs.Keys)) {          # pieces that went away
            if ($keys -notcontains $k) { $ui.bar.Children.Remove($ui.segs[$k].grid); $ui.segs.Remove($k) }
        }
        $i = 0
        foreach ($b in $p.buckets) {
            $k = [string]$b.key
            $sg = $ui.segs[$k]
            if (-not $sg) { $sg = New-MemSeg $p.id $b; $ui.segs[$k] = $sg; $ui.bar.Children.Insert([Math]::Min($i, $ui.bar.Children.Count), $sg.grid) }
            elseif ($ui.bar.Children.IndexOf($sg.grid) -ne $i) { $ui.bar.Children.Remove($sg.grid); $ui.bar.Children.Insert([Math]::Min($i, $ui.bar.Children.Count), $sg.grid) }
            $cp = [System.Windows.Media.GradientStop]::ColorProperty
            $col = Mem-Color $b
            Animate-Color $sg.stops[0] $cp ((Shade $col 1.18).ToString()) 400
            Animate-Color $sg.stops[1] $cp ((Shade $col 0.78).ToString()) 400
            $w = [Math]::Max(0, $bw * $b.bytes / $p.total)
            Animate-Double $sg.grid ([System.Windows.FrameworkElement]::WidthProperty) $w 700
            Fit-MemWord $sg.word $w
            $i++
        }
        # the rest of the bar is free memory (hover it too)
        if (-not $ui.free) {
            $f = New-Object System.Windows.Controls.Grid; $f.Height = 14; $f.Background = B "#01FFFFFF"; $f.ClipToBounds = $true
            $fw = New-MemWord $MEM_WORD["free"] "#80FFFFFF"; $f.Children.Add($fw) | Out-Null   # on the empty track: dim white (black wouldn't show)
            $f.Tag = @{ pool = $p.id; word = $fw }
            $f.Add_MouseEnter({ param($sn, $e) Show-MemInfo $sn.Tag.pool "<free>" })
            $f.Add_MouseLeave({ param($sn, $e) Hide-MemInfo $sn.Tag.pool })
            $ui.free = $f
        }
        if ($ui.bar.Children.IndexOf($ui.free) -lt 0) { $ui.bar.Children.Add($ui.free) | Out-Null }
        elseif ($ui.bar.Children.IndexOf($ui.free) -ne $ui.bar.Children.Count - 1) { $ui.bar.Children.Remove($ui.free); $ui.bar.Children.Add($ui.free) | Out-Null }
        $ui.free.Width = [Math]::Max(0, $bw * (1 - $p.used / $p.total))
        if ($p.id -eq $pools[0].id) { $ui.free.Tag.word.Tag = Mem-Label $p }   # MEMORY / RAM, centred in the free part
        Fit-MemWord $ui.free.Tag.word $ui.free.Width
    }
}
function Open-MemMenu($poolId, $anchor) {
    $p = @(Mem-Pools | Where-Object { $_.id -eq $poolId }) | Select-Object -First 1
    if (-not $p) { return }
    $box = $ModelMenuItems
    $box.Children.Clear()
    $pct = [Math]::Round(100 * $p.used / $p.total)
    $pc = "#7CFFA4"; if ($pct -gt 90) { $pc = "#FF5A5F" } elseif ($pct -gt 80) { $pc = "#FFC94D" }
    $h = New-Object System.Windows.Controls.StackPanel; $h.Margin = "12,8,12,6"
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = $p.name; $t1.FontFamily = $FONT; $t1.FontSize = 13; $t1.FontWeight = "SemiBold"; $t1.Foreground = B "#F2FFFFFF"
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = "$('{0:N1}' -f ($p.used / $GB)) of $([Math]::Round($p.total / $GB)) GB used   -   $pct%"
    $t2.FontFamily = $FONT; $t2.FontSize = 10.5; $t2.FontWeight = "SemiBold"; $t2.Foreground = B $pc; $t2.Margin = "0,2,0,0"
    $h.Children.Add($t1) | Out-Null; $h.Children.Add($t2) | Out-Null
    $box.Children.Add($h) | Out-Null
    New-MenuSep $box
    $rows = @($p.buckets | Sort-Object { - [double]$_.bytes })
    $rows += [pscustomobject]@{ key = "<free>"; kind = "free"; name = "Free"; bytes = [Math]::Max(0, $p.total - $p.used); note = "room left for models and context" }
    foreach ($b in $rows) {
        $g = New-Object System.Windows.Controls.Grid; $g.Margin = "12,3,14,3"
        foreach ($w in @("16", "*", "Auto", "38")) {
            $cd = New-Object System.Windows.Controls.ColumnDefinition
            $cd.Width = [System.Windows.GridLengthConverter]::new().ConvertFromString($w); $g.ColumnDefinitions.Add($cd)
        }
        $sw = New-Object System.Windows.Shapes.Rectangle; $sw.Width = 9; $sw.Height = 9; $sw.RadiusX = 2; $sw.RadiusY = 2; $sw.VerticalAlignment = "Top"; $sw.Margin = "0,4,0,0"
        if ($b.kind -eq "free") { $sw.Fill = B "#26FFFFFF" } else { $sw.Fill = B (Mem-Color $b) }
        $nm = New-Object System.Windows.Controls.StackPanel; $nm.Margin = "4,0,14,0"
        $a = New-Object System.Windows.Controls.TextBlock; $a.Text = $b.name; $a.FontFamily = $FONT; $a.FontSize = 12; $a.FontWeight = "SemiBold"; $a.Foreground = B "#E6FFFFFF"
        $nm.Children.Add($a) | Out-Null
        if ($b.note) {
            $n2 = New-Object System.Windows.Controls.TextBlock; $n2.Text = $b.note; $n2.FontFamily = $FONT; $n2.FontSize = 10; $n2.Foreground = B "#80FFFFFF"
            $n2.TextWrapping = "NoWrap"; $n2.TextTrimming = "CharacterEllipsis"; $n2.MaxWidth = 260; $n2.ToolTip = $b.note   # one line: info text never resizes the widget
            $nm.Children.Add($n2) | Out-Null
        }
        $gb = New-Object System.Windows.Controls.TextBlock; $gb.Text = "$('{0:N1}' -f ($b.bytes / $GB)) GB"; $gb.FontFamily = $FONT; $gb.FontSize = 12; $gb.Foreground = B "#D9FFFFFF"; $gb.HorizontalAlignment = "Right"
        $pc2 = New-Object System.Windows.Controls.TextBlock; $pc2.Text = "$([Math]::Round(100 * $b.bytes / $p.total))%"; $pc2.FontFamily = $FONT; $pc2.FontSize = 11; $pc2.Foreground = B "#80FFFFFF"; $pc2.HorizontalAlignment = "Right"; $pc2.Margin = "0,1,0,0"
        [System.Windows.Controls.Grid]::SetColumn($nm, 1); [System.Windows.Controls.Grid]::SetColumn($gb, 2); [System.Windows.Controls.Grid]::SetColumn($pc2, 3)
        foreach ($el in @($sw, $nm, $gb, $pc2)) { $g.Children.Add($el) | Out-Null }
        $box.Children.Add($g) | Out-Null
    }
    $Menu.IsOpen = $false
    $ModelMenu.PlacementTarget = $anchor
    $ModelMenu.IsOpen = $true
}

function Chip-Click($id) {
    if ($id.StartsWith("<")) { Build-Menu; $Menu.IsOpen = $true; return }
    if ($id.StartsWith("svc:")) {
        $chip = $script:chipMap[$id]; if (-not $chip -or $script:last -eq $null) { return }
        $Menu.IsOpen = $false
        $parts = $id.Split(":", 3)
        if ($parts.Count -ge 3 -and $chip.model.mid) { Build-SvcModelMenu ([int]$parts[1]) $chip.model.mid }
        else { Build-SvcMenu ([int]$parts[1]) }
        $ModelMenu.PlacementTarget = $chip.root
        $ModelMenu.IsOpen = $true
        return
    }
    $chip = $script:chipMap[$id]; if (-not $chip) { return }
    if ($script:last -eq $null) { Show-Toast "Can't reach the $($script:engine) server" "err"; Shake $chip.root; return }
    $Menu.IsOpen = $false
    Build-ModelMenu $chip.model
    $ModelMenu.PlacementTarget = $chip.root
    $ModelMenu.IsOpen = $true
}

function Build-ModelMenu($m) {
    $box = $ModelMenuItems
    $box.Children.Clear()
    $s = $script:last
    $p = $PALETTE[$m.state]

    # header: name + state line
    $h = New-Object System.Windows.Controls.StackPanel; $h.Margin = "12,8,12,6"
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = $m.name; $t1.FontFamily = $FONT; $t1.FontSize = 13; $t1.FontWeight = "SemiBold"; $t1.Foreground = B "#F2FFFFFF"
    $t2 = New-Object System.Windows.Controls.TextBlock
    $st = $p.label
    if ($m.state -eq "loading" -and $m.progress -ne $null) { $st = "LOADING  $([int]([double]$m.progress * 100))%" }
    $t2.Text = "$st   -   $($m.size_gb) GB"; $t2.FontFamily = $FONT; $t2.FontSize = 10.5; $t2.FontWeight = "SemiBold"
    $t2.Foreground = B $p.mid; $t2.Margin = "0,2,0,0"
    $h.Children.Add($t1) | Out-Null; $h.Children.Add($t2) | Out-Null
    $box.Children.Add($h) | Out-Null
    New-MenuSep $box

    if ($s.server -eq "stopped") {
        New-MenuRow ([char]0xE71A) "$($script:engine) is stopped" "none" "#99FFFFFF" $false $box | Out-Null
        New-MenuRow ([char]0xE768) "Start $($script:engine)" "do:start" "#7CFFA4" $true $box | Out-Null
    } elseif ($s.server -eq "unhealthy") {
        New-MenuRow ([char]0xE7BA) "$($script:engine) crashed" "none" "#FF8A8E" $false $box | Out-Null
        New-MenuRow ([char]0xE72C) "Restart $($script:engine)" "do:restart" "#E6FFFFFF" $true $box | Out-Null
    } elseif (-not $m.fits) {
        New-MenuRow ([char]0xE72E) "Too big: $($m.size_gb) GB, only $($s.mem_gb) GB available" "none" "#FF8A8E" $false $box | Out-Null
    } elseif ($m.state -eq "live") {
        New-MenuRow ([char]0xE898) "Offload" "offload:$($m.id)" "#FF8A8E" $true $box | Out-Null
    } elseif ($m.state -eq "loading") {
        New-MenuRow ([char]0xE895) "Revving up..." "none" "#6FB8FF" $false $box | Out-Null
    } elseif ($s.server -ne "up") {
        New-MenuRow ([char]0xE895) "$($script:engine) is starting..." "none" "#FFC94D" $false $box | Out-Null
    } else {
        New-MenuRow ([char]0xE768) "Load" "load:$($m.id)" "#6FB8FF" $true $box | Out-Null
        $cur = @($s.models | Where-Object { $_.state -eq "live" -and $_.id -ne $m.id })
        if ($cur.Count -gt 0 -and $s.single -ne $false) {
            $n = New-Object System.Windows.Controls.TextBlock
            $n.Text = "Unloads $($cur[0].name)"; $n.FontFamily = $FONT; $n.FontSize = 10.5
            $n.Foreground = B "#73FFFFFF"; $n.Margin = "48,-3,12,4"
            $box.Children.Add($n) | Out-Null
        }
    }
    New-MenuSep $box
    New-MenuRow ([char]0xE739) "Hide from pill" "hide:$($m.id)" "#B3FFFFFF" $true $box | Out-Null
}

# ---------- menu ----------
function New-MenuRow($glyph, $text, $key, $color = "#E6FFFFFF", $enabled = $true, $box = $null) {
    if ($box -eq $null) { $box = $MenuItems }
    $row = New-Object System.Windows.Controls.Border
    $row.CornerRadius = 8; $row.Padding = "10,7,14,7"; $row.Tag = $key
    $row.BorderThickness = 1; $row.BorderBrush = B "#00FFC23A"
    $g = New-Object System.Windows.Controls.StackPanel; $g.Orientation = "Horizontal"
    $ic = New-Object System.Windows.Controls.TextBlock
    $ic.Text = $glyph; $ic.FontFamily = $ICON; $ic.FontSize = 13; $ic.Width = 26; $ic.VerticalAlignment = "Center"; $ic.Foreground = B $color
    $tx = New-Object System.Windows.Controls.TextBlock
    $tx.Text = $text; $tx.FontFamily = $FONT; $tx.FontSize = 12.5; $tx.VerticalAlignment = "Center"; $tx.Foreground = B $color
    $g.Children.Add($ic) | Out-Null; $g.Children.Add($tx) | Out-Null
    $row.Child = $g
    if ($enabled) {
        $row.Cursor = "Hand"
        Set-Hover $row "#00FFFFFF" "#1AFFFFFF"
        $row.Add_MouseLeftButtonUp({ param($s, $e) Menu-Click $s $s.Tag.data })
    } else { $row.Opacity = 0.55; $row.Tag = @{ data = $key } }
    $box.Children.Add($row) | Out-Null
    return $row
}
function New-MenuHeader($text) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text.ToUpper(); $t.FontFamily = $FONT; $t.FontSize = 10; $t.FontWeight = "SemiBold"
    $t.Foreground = B "#66FFFFFF"; $t.Margin = "12,8,12,4"
    $MenuItems.Children.Add($t) | Out-Null
}
function New-MenuSep($box = $null) {
    if ($box -eq $null) { $box = $MenuItems }
    $r = New-Object System.Windows.Shapes.Rectangle; $r.Height = 1; $r.Fill = B "#1AFFFFFF"; $r.Margin = "8,5,8,5"
    $box.Children.Add($r) | Out-Null
}

function Build-Menu {
    $MenuItems.Children.Clear()
    $s = $script:last
    $server = "unreachable"; if ($s) { $server = $s.server }
    $label = @{ up = "Running"; unhealthy = "Crashed - restart it"; stopped = "Stopped"; down = "Starting"; starting = "Starting"; unreachable = "$($script:engine) unreachable" }[$server]
    New-MenuHeader "$($script:engine) server  -  $label"
    $online = ($s -ne $null)
    New-MenuRow ([char]0xE72C) "Restart $($script:engine)" "restart" "#E6FFFFFF" $online | Out-Null
    if ($server -eq "stopped") { New-MenuRow ([char]0xE768) "Start $($script:engine)" "start" "#7CFFA4" $online | Out-Null }
    else { New-MenuRow ([char]0xE71A) "Stop $($script:engine)" "stop" "#FF8A8E" $online | Out-Null }
    New-MenuSep
    New-MenuHeader "Show in pill"
    $ids = @()
    if ($s) { $ids = @($s.models | ForEach-Object { $_.id }) }
    $ids += @($script:cfg.hidden | Where-Object { $ids -notcontains $_ })
    foreach ($id in $ids) {
        $shown = ($script:cfg.hidden -notcontains $id)
        $glyph = [char]0xE739; $col = "#80FFFFFF"
        if ($shown) { $glyph = [char]0xE73A; $col = "#E6FFFFFF" }
        New-MenuRow $glyph ($id.Split("/")[-1]) "toggle:$id" $col | Out-Null
    }
    New-MenuSep
    if ($script:last -and $script:last.memory -and @($script:last.memory.pools).Count -gt 0) {
        $mt = "Hide memory gauge"; if (-not $script:cfg.memory) { $mt = "Show memory gauge" }
        New-MenuRow ([char]0xE9D9) $mt "memtoggle" | Out-Null
    }
    New-MenuRow ([char]0xE81D) "Reset position" "reset" | Out-Null
    New-MenuRow ([char]0xE711) "Close widget" "exit" "#B3FFFFFF" | Out-Null
    New-MenuSep
    # opening the menu checks GitHub again (unless it just did); the row updates itself when the answer arrives
    if ($script:updTask -eq $null -and [DateTime]::Now -gt $script:updChecked.AddSeconds(30)) {
        $script:nextUpd = [DateTime]::MinValue; Update-Tick
    }
    if (Update-Newer) { New-MenuRow ([char]0xE896) "Update available (v$($script:latest))" "update" "#7CFFA4" | Out-Null }
    elseif ($script:updTask -ne $null) { New-MenuRow ([char]0xE895) "Checking for updates..." "none" "#B3FFFFFF" $false | Out-Null }
    else { New-MenuRow ([char]0xE930) "Up to date (v$VERSION)" "none" "#B3FFFFFF" $false | Out-Null }
}

function Menu-Click($row, $key) {
    switch -Wildcard ($key) {
        "toggle:*" {
            $id = $key.Substring(7)
            if ($script:cfg.hidden -contains $id) { $script:cfg.hidden = @($script:cfg.hidden | Where-Object { $_ -ne $id }) }
            else { $script:cfg.hidden = @($script:cfg.hidden) + $id }
            Save-Config; $script:order = ""; Render; Build-Menu
        }
        "load:*"    { $ModelMenu.IsOpen = $false; Send-Action "load" $key.Substring(5) }
        "offload:*" { $ModelMenu.IsOpen = $false; Send-Action "offload" $key.Substring(8) }
        "hide:*"    {
            $ModelMenu.IsOpen = $false
            $script:cfg.hidden = @($script:cfg.hidden) + $key.Substring(5); Save-Config; $script:order = ""; Render
        }
        "do:*"      { $ModelMenu.IsOpen = $false; Send-Action $key.Substring(3) $null }
        "svcall:*"  { }
        "svc:*"     {
            $ModelMenu.IsOpen = $false
            $parts = $key.Split(":", 4)      # svc:<i>:<op>[:<model id>]
            $mid = $null; if ($parts.Count -gt 3) { $mid = $parts[3] }
            Send-SvcAction ([int]$parts[1]) $parts[2] $mid
        }
        "svcall:*"  { Build-SvcMenu ([int]$key.Substring(7)) }
        "none"      { }
        "memtoggle" { $script:cfg.memory = -not $script:cfg.memory; Save-Config; $Menu.IsOpen = $false; Render-Memory }
        "reset" { $script:cfg.left = $null; $script:cfg.top = $null; Save-Config; Place-Window; $Menu.IsOpen = $false }
        "exit"  {
            # following Hermes: hide until Hermes next starts (the widget keeps watching); otherwise quit until next login
            if ($script:cfg.follow_hermes) { $script:dismissed = $true; Vanish } else { $win.Close() }
        }
        "update" { $Menu.IsOpen = $false; Do-Update }
        default {
            # restart / stop / start: click twice to confirm
            if ($script:armed -eq "act:$key" -and [DateTime]::Now -lt $script:armedUntil) {
                Disarm; $Menu.IsOpen = $false; Send-Action $key $null
            } else {
                Arm "act:$key" $row
                $word = @{ restart = "restart"; stop = "stop"; start = "start" }[$key]
                $row.Child.Children[1].Text = "Click again to $word"
            }
        }
    }
}

$PowerBtn.Tag = $null
Set-Hover $PowerBtn "#00FFFFFF" "#1FFFFFFF"
$PowerBtn.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
$PowerBtn.Add_MouseLeftButtonUp({ param($s, $e) Build-Menu; $Menu.IsOpen = -not $Menu.IsOpen; $e.Handled = $true })
$win.Add_MouseRightButtonUp({ param($s, $e) if (-not $script:cfg.collapsed) { Build-Menu; $Menu.IsOpen = $true } })
# clicks inside the popup bubble to the window: stop them from starting a window drag
$Menu.Child.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
$Menu.Child.Add_MouseRightButtonUp({ param($s, $e) $e.Handled = $true })
$ModelMenu.Child.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
$ModelMenu.Child.Add_MouseRightButtonUp({ param($s, $e) $e.Handled = $true })

# ---------- window placement + drag ----------
function Place-Window {
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($script:cfg.collapsed) {
        $Pill.Visibility = "Collapsed"; Set-TabSide; $Tab.Visibility = "Visible"; $win.UpdateLayout()
        $win.Top = $wa.Top - 6 + $script:yoff
        if ($script:cfg.top -ne $null) { $win.Top = $script:cfg.top }
        $win.Left = Dock-Left
        return
    }
    if ($script:cfg.left -ne $null -and $script:cfg.top -ne $null) { $win.Left = $script:cfg.left; $win.Top = $script:cfg.top }
    else { $win.Left = $wa.Left + ($wa.Width - $win.ActualWidth) / 2; $win.Top = $wa.Top - 6 + $script:yoff }
}
$win.Add_Loaded({ Place-Window })
# drag: our own loop (instead of DragMove) so it can show a drop line while the pill is shoved against a side
function Cursor-Dip {
    $p = [System.Windows.Forms.Cursor]::Position
    $k = 1.0; try { $k = [System.Windows.PresentationSource]::FromVisual($win).CompositionTarget.TransformToDevice.M11 } catch {}
    return [System.Windows.Point]::new($p.X / $k, $p.Y / $k)
}
function Edge-Zone {
    # "left" / "right" when the pill (or the pointer) is pushed against that edge of the screen, else $null
    $wa = [System.Windows.SystemParameters]::WorkArea
    $c = Cursor-Dip
    if ($win.Left + 18 -le $wa.Left + 6 -or $c.X -le $wa.Left + 3) { return "left" }
    if ($win.Left + $win.ActualWidth - 18 -ge $wa.Right - 6 -or $c.X -ge $wa.Right - 4) { return "right" }
    return $null
}
# the drop line: a thin glowing bar down the whole edge, in its own click-through window
$edgeWin = New-Object System.Windows.Window
$edgeWin.WindowStyle = "None"; $edgeWin.AllowsTransparency = $true; $edgeWin.Background = B "#00000000"
$edgeWin.Topmost = $true; $edgeWin.ShowInTaskbar = $false; $edgeWin.ShowActivated = $false; $edgeWin.ResizeMode = "NoResize"
$edgeWin.IsHitTestVisible = $false; $edgeWin.Focusable = $false; $edgeWin.Width = 14
$edgeBar = New-Object System.Windows.Controls.Border; $edgeBar.Width = 4; $edgeBar.CornerRadius = 2; $edgeBar.Background = B "#E63FA0FF"
$edgeBar.Margin = "0,8,0,8"
$edgeFx = New-Object System.Windows.Media.Effects.DropShadowEffect; $edgeFx.ShadowDepth = 0; $edgeFx.BlurRadius = 14; $edgeFx.Color = C "#3FA0FF"; $edgeFx.Opacity = 1
$edgeBar.Effect = $edgeFx
$edgeWin.Content = $edgeBar
$script:edgeShown = $null
function Show-EdgeLine($side) {
    if ($script:edgeShown -eq $side) { return }
    $script:edgeShown = $side
    if (-not $side) { $edgeWin.Hide(); return }
    $wa = [System.Windows.SystemParameters]::WorkArea
    $edgeWin.Height = $wa.Height; $edgeWin.Top = $wa.Top
    if ($side -eq "left") { $edgeWin.Left = $wa.Left; $edgeBar.HorizontalAlignment = "Left"; $edgeBar.Margin = "2,8,0,8" }
    else { $edgeWin.Left = $wa.Right - $edgeWin.Width; $edgeBar.HorizontalAlignment = "Right"; $edgeBar.Margin = "0,8,2,8" }
    $edgeWin.Opacity = 0; $edgeWin.Show()
    Animate-Double $edgeWin ([System.Windows.UIElement]::OpacityProperty) 1 140
}
$script:drag = $null
$win.Add_MouseLeftButtonDown({
    param($s, $e)
    if ($script:cfg.collapsed -or $script:sliding) { return }
    $c = Cursor-Dip
    $script:drag = @{ x = $c.X; y = $c.Y; l0 = $win.Left; t0 = $win.Top; moved = $false; ph = $script:pressHead }
    $script:pressHead = $null
    [void]$win.CaptureMouse()
})
$win.Add_MouseMove({
    param($s, $e)
    $d = $script:drag; if (-not $d) { return }
    $c = Cursor-Dip
    $dx = $c.X - $d.x; $dy = $c.Y - $d.y
    if (-not $d.moved -and [Math]::Abs($dx) + [Math]::Abs($dy) -le 3) { return }
    $d.moved = $true
    $win.Left = $d.l0 + $dx; $win.Top = $d.t0 + $dy
    Show-EdgeLine (Edge-Zone)
})
$win.Add_LostMouseCapture({ param($s, $e) if ($script:drag) { Show-EdgeLine $null } })
$win.Add_MouseLeftButtonUp({
    param($s, $e)
    $d = $script:drag; if (-not $d) { return }
    $script:drag = $null
    $side = $null; if ($d.moved) { $side = Edge-Zone }
    Show-EdgeLine $null
    $win.ReleaseMouseCapture()
    if ($d.moved) {
        if ($side) {
            # shoved against a side: tuck away into a tab there; the pill comes back where it was before the shove
            $wa = [System.Windows.SystemParameters]::WorkArea
            $script:cfg.left = [Math]::Max($wa.Left - 18 + 40, [Math]::Min($d.l0, $wa.Right - $win.ActualWidth + 18 - 40))
            $script:cfg.top = $win.Top; $script:cfg.side = $side
            Collapse-Widget
        } else { $script:cfg.left = $win.Left; $script:cfg.top = $win.Top; Save-Config }
    } elseif ($d.ph) { Toggle-Group $d.ph }     # a click (not a drag) on a server's name opens / folds it
})
# keep the pill centred while its width changes, unless the user moved it
$win.Add_SizeChanged({
    param($s, $e)
    if ($script:cfg.collapsed -or $script:sliding) { return }
    if ($script:cfg.left -eq $null -and $e.WidthChanged) { $win.Left = $win.Left - ($e.NewSize.Width - $e.PreviousSize.Width) / 2 }
    # never past the screen's edges (the window has an 18 px see-through margin on each side)
    $wa = Screen-Area
    if ($win.Left + $win.ActualWidth - 18 -gt $wa.Right) { $win.Left = $wa.Right - $win.ActualWidth + 18 }
    if ($win.Left + 18 -lt $wa.Left) { $win.Left = $wa.Left - 18 }
    Tell-Height
})
# several pills stack below each other: each one says how tall it is, the ones below make room
function Tell-Height {
    $h = [int]($win.ActualHeight - 32)
    if ($h -le 0 -or [Math]::Abs($h - $script:toldH) -lt 2) { return }
    $script:toldH = $h
    try { Set-Content -Path (Join-Path $cfgDir "height-$Slot") -Value $h -Encoding ASCII } catch {}
}
function Stack-Offset {
    $off = 0
    for ($i = 0; $i -lt $Slot; $i++) {
        $h = 40
        try { $h = [int](Get-Content -Path (Join-Path $cfgDir "height-$i") -Raw -ErrorAction Stop).Trim() } catch {}
        $off += $h + 14
    }
    return $off
}
$script:toldH = -99; $script:stackT = [DateTime]::MinValue

# ---------- hide to the right edge / bring back ----------
$script:sliding = $false; $script:slideGen = 0
function Slide-Left($to, $ms, $after) {
    $script:sliding = $true; $script:slideGen++
    $a = [System.Windows.Media.Animation.DoubleAnimation]::new($win.Left, $to, (Dur $ms))
    $e = New-Object System.Windows.Media.Animation.CubicEase; $e.EasingMode = "EaseInOut"; $a.EasingFunction = $e
    $script:slideAfter = $after; $script:slideTo = $to
    $a.Add_Completed({
        $win.BeginAnimation([System.Windows.Window]::LeftProperty, $null)
        $win.Left = $script:slideTo
        $gen = $script:slideGen; $cb = $script:slideAfter; $script:slideAfter = $null
        if ($cb) { & $cb }
        if ($script:slideGen -eq $gen) { $script:sliding = $false }   # no follow-up slide started
    })
    $win.BeginAnimation([System.Windows.Window]::LeftProperty, $a)
}
function Side { if ($script:cfg.side -eq "left") { return "left" } return "right" }
function Dock-Left {
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ((Side) -eq "left") { return $wa.Left - 18 }
    return $wa.Right - $win.ActualWidth + 18
}
function Off-Left {
    # just past the edge on the widget's side
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ((Side) -eq "left") { return $wa.Left - $win.ActualWidth - 10 }
    return $wa.Right + 10
}
function Set-TabSide {
    # the tab hugs the edge it's on, its arrow pointing into the screen
    if ((Side) -eq "left") {
        $Tab.HorizontalAlignment = "Left"; $Tab.CornerRadius = [System.Windows.CornerRadius]::new(0, 14, 14, 0)
        $Tab.BorderThickness = [System.Windows.Thickness]::new(0, 1, 1, 1)
        $TabGlyph.Text = [string][char]0xE76C; $TabGlyph.Margin = [System.Windows.Thickness]::new(0, 0, 2, 0)
        try { $Tab.Effect.Direction = 340 } catch {}
    } else {
        $Tab.HorizontalAlignment = "Right"; $Tab.CornerRadius = [System.Windows.CornerRadius]::new(14, 0, 0, 14)
        $Tab.BorderThickness = [System.Windows.Thickness]::new(1, 1, 0, 1)
        $TabGlyph.Text = [string][char]0xE76B; $TabGlyph.Margin = [System.Windows.Thickness]::new(2, 0, 0, 0)
        try { $Tab.Effect.Direction = 200 } catch {}
    }
}
function Home-Left {
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($script:cfg.left -ne $null) { return $script:cfg.left }
    return $wa.Left + ($wa.Width - $win.ActualWidth) / 2
}
function Collapse-Widget {
    if ($script:sliding) { return }
    $Menu.IsOpen = $false; $ModelMenu.IsOpen = $false
    $script:cfg.collapsed = $true; Save-Config
    Animate-Double $Pill ([System.Windows.UIElement]::OpacityProperty) 0 260
    Slide-Left (Off-Left) 320 {
        $Pill.Visibility = "Collapsed"; Set-TabSide; $Tab.Visibility = "Visible"; $Tab.Opacity = 1
        $win.UpdateLayout()
        $win.Left = Off-Left
        Slide-Left (Dock-Left) 260 $null
    }
}
function Expand-Widget {
    if ($script:sliding) { return }
    $script:cfg.collapsed = $false; Save-Config
    Slide-Left (Off-Left) 200 {
        $Tab.Visibility = "Collapsed"; $Pill.Visibility = "Visible"
        $Pill.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null); $Pill.Opacity = 0
        $win.UpdateLayout()
        $win.Left = Off-Left
        Animate-Double $Pill ([System.Windows.UIElement]::OpacityProperty) 1 380
        Slide-Left (Home-Left) 380 $null
    }
}
Set-Hover $CollapseBtn "#00FFFFFF" "#1FFFFFFF"
$CollapseBtn.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
$CollapseBtn.Add_MouseLeftButtonUp({
    param($s, $e)
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($win.Left + $win.ActualWidth / 2 -lt $wa.Left + $wa.Width / 2) { $script:cfg.side = "left" } else { $script:cfg.side = "right" }
    Collapse-Widget; $e.Handled = $true
})
$Tab.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
$Tab.Add_MouseLeftButtonUp({ param($s, $e) Expand-Widget; $e.Handled = $true })
$TabGlyph.Foreground = B "#CCFFFFFF"
$TabGlyph.RenderTransform = New-Object System.Windows.Media.TranslateTransform
$Tab.Add_MouseEnter({ Animate-Color $TabGlyph.Foreground ([System.Windows.Media.SolidColorBrush]::ColorProperty) "#FFFFFFFF" 120
                      $nx = -3; if ((Side) -eq "left") { $nx = 3 }
                      Animate-Double $TabGlyph.RenderTransform ([System.Windows.Media.TranslateTransform]::XProperty) $nx 160 })
$Tab.Add_MouseLeave({ Animate-Color $TabGlyph.Foreground ([System.Windows.Media.SolidColorBrush]::ColorProperty) "#CCFFFFFF" 200
                      Animate-Double $TabGlyph.RenderTransform ([System.Windows.Media.TranslateTransform]::XProperty) 0 200 })

# ---------- render ----------
$script:last = $null
$script:engine = "MLX"
$BrandText.Text = (Label-Text)
$script:lastError = $null
function Render {
    $s = $script:last
    $script:groups = Build-Groups $s
    if ($script:groups -ne $null) {
        Render-Groups $s
        Render-Memory
        Pill-Mood
        Announce-Action $s
        return
    }
    if ($Brand.Visibility -ne "Visible") { $Brand.Visibility = "Visible"; $BrandDiv.Visibility = "Visible"; $script:segs = @{} }
    if ($DrawerHost.Visibility -ne "Collapsed") { $DrawerHost.Visibility = "Collapsed"; $DrawerChips.Children.Clear(); $script:drawerKey = "" }
    $Chips.MaxWidth = [Math]::Max(200, (Max-Content) - 72 - $Brand.ActualWidth - 9)
    $models = @()
    if ($s) { $models = @($s.models | Where-Object { $script:cfg.hidden -notcontains $_.id }) }
    $order = ($models | ForEach-Object { $_.id }) -join "|"
    if ($s -eq $null) { $order = "<offline>" }
    if ($models.Count -eq 0 -and $s) { $order = "<empty>" }
    $svcs = @()

    if ($order -ne $script:order) {
        $script:order = $order
        $Chips.Children.Clear(); $script:chipMap = @{}
        if ($s -eq $null) {
            $c = New-Chip @{ id = "<offline>"; name = "$(Label-Text) unreachable"; state = "unknown"; size_gb = 0; fits = $true }
            $script:chipMap["<offline>"] = $c; $Chips.Children.Add($c.root) | Out-Null
        } elseif ($models.Count -eq 0) {
            $c = New-Chip @{ id = "<empty>"; name = "No models shown"; state = "unknown"; size_gb = 0; fits = $true }
            $script:chipMap["<empty>"] = $c; $Chips.Children.Add($c.root) | Out-Null
        } else {
            foreach ($m in $models) { $c = New-Chip $m; $script:chipMap[$m.id] = $c; $Chips.Children.Add($c.root) | Out-Null }
        }
        # extra services (A1111 / ComfyUI / SillyTavern): a divider, their name, one chip for the model in memory
        for ($i = 0; $i -lt $svcs.Count; $i++) {
            $div = New-Object System.Windows.Shapes.Rectangle; $div.Width = 1; $div.Margin = "6,7,6,7"; $div.Fill = B "#1FFFFFFF"
            $Chips.Children.Add($div) | Out-Null
            $lab = New-Object System.Windows.Controls.TextBlock
            $lab.Text = $svcs[$i].name; $lab.FontFamily = $FONT; $lab.FontSize = 10.5; $lab.FontWeight = "Bold"
            $lab.Foreground = B "#73FFFFFF"; $lab.VerticalAlignment = "Center"; $lab.Margin = "2,0,4,0"
            $Chips.Children.Add($lab) | Out-Null
            $c = New-Chip (Svc-ChipModel $svcs[$i] $i); $script:chipMap["svc:$i"] = $c; $Chips.Children.Add($c.root) | Out-Null
        }
    }
    if ($s -eq $null) {
        Set-ChipState $script:chipMap["<offline>"] ([pscustomobject]@{ id = "Can't reach $Base"; name = ""; state = "unknown"; size_gb = 0; fits = $true }) $false
        $BrandText.Foreground = B "#59FFFFFF"; $BrandBadge.Visibility = "Collapsed"
        if ($script:pillMode -ne "calm") { $script:pillMode = "calm"; Pill-Calm }
        Render-Memory
        return
    }
    $script:anyLoading = $false; $script:revBucket = 0
    if ($models.Count -eq 0) {
        Set-ChipState $script:chipMap["<empty>"] ([pscustomobject]@{ id = "Open the power menu to choose models"; name = ""; state = "unknown"; size_gb = 0; fits = $true }) $true
    } else {
        foreach ($m in $models) { Set-ChipState $script:chipMap[$m.id] $m ($s.server -eq "up") }
    }
    for ($i = 0; $i -lt $svcs.Count; $i++) {
        $c = $script:chipMap["svc:$i"]
        if ($c) {
            $sm = Svc-ChipModel $svcs[$i] $i
            Set-ChipState $c $sm $true
            if ($ACTIVITY) { Set-Activity $c $svcs[$i].activity }
        }
    }
    if ($models.Count -gt 0) { Cap-Rows $Chips $Chips.MaxWidth 4 "<more>" "more models" $null }
    # [ACTIVITY]
    $script:anyReading = $false
    if ($ACTIVITY) {
        foreach ($m in $models) {
            $a = $null; if ($m.id -eq $s.current) { $a = $s.activity }
            Set-Activity $script:chipMap[$m.id] $a
        }
    }
    # [/ACTIVITY]
    Render-Memory
    Pill-Mood
    switch ($s.server) {
        "up"        { $BrandText.Foreground = B "#73FFFFFF"; $BrandBadge.Visibility = "Collapsed"; $Brand.ToolTip = "$($script:engine) server running" }
        "stopped"   { $BrandText.Foreground = B "#FF7A7E"; $BrandBadge.Text = "OFF"; $BrandBadge.Foreground = B "#FF7A7E"; $BrandBadge.Visibility = "Visible"; $Brand.ToolTip = "$($script:engine) server stopped" }
        "unhealthy" { $BrandText.Foreground = B "#FF7A7E"; $BrandBadge.Text = "CRASHED"; $BrandBadge.Foreground = B "#FF7A7E"; $BrandBadge.Visibility = "Visible"; $Brand.ToolTip = "$($script:engine) crashed: $($s.error)`nRestart it from the power menu" }
        default     { $BrandText.Foreground = B "#FFC94D"; $BrandBadge.Text = "..."; $BrandBadge.Foreground = B "#FFC94D"; $BrandBadge.Visibility = "Visible"; $Brand.ToolTip = "$($script:engine) server starting" }
    }
    Announce-Action $s
}
function Pill-Mood {
    if ($script:anyLoading) {
        if ($script:pillMode -ne "rev:$($script:revBucket)") { $script:pillMode = "rev:$($script:revBucket)"; Pill-Rev $script:revBucket }
    } elseif ($script:pillMode -eq "lock" -and [DateTime]::Now -lt $script:lockUntil) {
    } elseif ($script:anyReading) {
        if ($script:pillMode -ne "read") { $script:pillMode = "read"; Pill-Read }   # [ACTIVITY]
    } elseif ($script:pillMode -ne "calm") { $script:pillMode = "calm"; Pill-Calm }
}
function Announce-Action($s) {
    # announce the end of an action the helper finished (load done, restart done, ...)
    $a = $s.action
    if ($a -and $a.ts -and $a.ts -ne $script:seenActionTs -and -not $a.busy -and $a.message) {
        if ($script:seenActionTs -ne $null) { if ($a.ok) { Show-Toast $a.message "ok" } else { Show-Toast $a.message "err" } }
        $script:seenActionTs = $a.ts
    } elseif ($script:seenActionTs -eq $null -and $a) { $script:seenActionTs = $a.ts }
}
$script:seenActionTs = $null

# ---------- networking (all async: the UI never blocks) ----------
$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromSeconds(3)
$script:pollTask = $null; $script:actTask = $null
$script:nextPoll = [DateTime]::MinValue; $script:fails = 0

function Send-Action($kind, $model) {
    $url = "$Base/action/$kind"
    if ($model) { $url += "?model=" + [Uri]::EscapeDataString($model) }
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, $url)
    $req.Headers.Add("X-ModelState", "1")
    $script:actTask = $http.SendAsync($req)
    $verb = @{ load = "Loading"; offload = "Offloading"; restart = "Restarting $($script:engine)"; stop = "Stopping $($script:engine)"; start = "Starting $($script:engine)" }[$kind]
    if ($model) { Show-Toast "$verb $($model.Split('/')[-1])..." "warn" } else { Show-Toast "$verb..." "warn" }
    $script:nextPoll = [DateTime]::Now
}

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(200)

# ---------- update from GitHub (only when the user clicks "Update available") ----------
$script:latest = $null; $script:updTask = $null
$script:nextUpd = [DateTime]::Now.AddSeconds(5); $script:updChecked = [DateTime]::MinValue
$httpU = New-Object System.Net.Http.HttpClient
$httpU.Timeout = [TimeSpan]::FromSeconds(15)
function Server-Behind {
    # the helper on the model machine is older than GitHub (helpers before 1.11.0 don't report a version and can't self-update)
    if (-not $script:latest -or -not $script:last -or -not $script:last.helper_version) { return $false }
    try { return ([version]$script:latest -gt [version]([string]$script:last.helper_version)) } catch { return $false }
}
function Update-Newer {
    if (-not $script:latest) { return $false }
    if (Server-Behind) { return $true }
    try { return ([version]$script:latest -gt [version]$VERSION) } catch { return $false }
}
$script:mainSha = $null; $script:updStage = "refs"
function Update-Tick {
    if ($script:updTask -ne $null -and $script:updTask.IsCompleted) {
        $done = $true
        if ($script:updTask.Status -eq "RanToCompletion") {
            if ($script:updStage -eq "refs") {
                # step 1: which commit is main on? only fetch VERSION again when it moved
                $mt = [regex]::Match("$($script:updTask.Result)", '([0-9a-f]{40}) refs/heads/main')
                if ($mt.Success -and $mt.Groups[1].Value -ne $script:mainSha) {
                    $script:pendingSha = $mt.Groups[1].Value; $script:updStage = "version"; $done = $false
                    $script:updTask = $httpU.GetStringAsync("$REPO_AT/$($script:pendingSha)/VERSION")
                } else { $script:updChecked = [DateTime]::Now }
            } else {
                # step 2: VERSION at that commit
                $v = "$($script:updTask.Result)".Trim()
                if ($v -match '^\d+(\.\d+){1,3}$') { $script:latest = $v; $script:mainSha = $script:pendingSha }
                $script:updStage = "refs"; $script:updChecked = [DateTime]::Now
            }
        } else { $script:updStage = "refs" }
        if (-not $done) { return }
        $script:updTask = $null
        if (Update-Newer) { $UpdDot.Visibility = "Visible"; $PowerBtn.ToolTip = "Server controls  -  update available (v$($script:latest))" }
        else { $UpdDot.Visibility = "Collapsed"; $PowerBtn.ToolTip = "Server controls" }
        if ($Menu.IsOpen) { Build-Menu }     # the answer came in while the menu is open: show it now
    }
    if ($script:updTask -eq $null -and [DateTime]::Now -ge $script:nextUpd) {
        $script:nextUpd = [DateTime]::Now.AddSeconds(10)   # DEVELOPMENT: every 10 s (set back to AddHours(1) when done)
        $script:updStage = "refs"
        $script:updTask = $httpU.GetStringAsync($REPO_REFS)
    }
}
function Do-Update {
    Show-Toast "Updating to v$($script:latest)..." "warn"
    # one click updates both: first the helper on the model machine, then this widget
    if (Server-Behind) {
        try {
            $r = Invoke-WebRequest -UseBasicParsing -Method Post -TimeoutSec 60 -Headers @{ "X-ModelState" = "1" } "$Base/action/update"
            $j = $r.Content | ConvertFrom-Json
            if (-not $j.ok) { throw $j.message }
        } catch {
            $msg = $_.Exception.Message
            try { $msg = ($_.ErrorDetails.Message | ConvertFrom-Json).message } catch {}
            Show-Toast "Server update failed: $msg" "err"
            return
        }
    }
    $widgetBehind = $false; try { $widgetBehind = ([version]$script:latest -gt [version]$VERSION) } catch {}
    if (-not $widgetBehind) {
        Show-Toast "Server updated to v$($script:latest)" "ok"; $UpdDot.Visibility = "Collapsed"
        $script:nextPoll = [DateTime]::Now.AddSeconds(3)
        return
    }
    $tmp = Join-Path $env:TEMP "HMMS-update.ps1"
    try {
        $src = "$REPO_RAW/clients/windows/HMMS.ps1"; if ($script:mainSha) { $src = "$REPO_AT/$($script:mainSha)/clients/windows/HMMS.ps1" }
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 $src -OutFile $tmp
        # only swap in a file that is complete and parses as PowerShell
        $errs = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($tmp, [ref]$null, [ref]$errs)
        $text = [IO.File]::ReadAllText($tmp)
        if ($errs -or $text -notmatch '\$VERSION = "') { throw "the downloaded file looks incomplete" }
        Copy-Item $tmp $script:SELF -Force
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    } catch {
        Show-Toast "Update failed: $($_.Exception.Message)" "err"
        return
    }
    # restart every pill (all servers) on the new version: stop the others, start a fresh first one, then quit
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'HMMS\.ps1' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Process -WindowStyle Hidden -FilePath (Join-Path $PSHOME "powershell.exe") -ArgumentList @(
        "-NoProfile", "-STA", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", "`"$script:SELF`"")
    $win.Close()
}

$timer.Add_Tick({
    Update-Tick
    if ($Slot -gt 0 -and $script:cfg.top -eq $null -and -not $script:cfg.collapsed -and -not $script:sliding -and [DateTime]::Now -gt $script:stackT) {
        $script:stackT = [DateTime]::Now.AddSeconds(2)
        $script:yoff = Stack-Offset
        $wa = [System.Windows.SystemParameters]::WorkArea
        $t = $wa.Top - 6 + $script:yoff
        if ([Math]::Abs($win.Top - $t) -gt 1) { $win.Top = $t }
    }
    if ($script:pollTask -ne $null -and $script:pollTask.IsCompleted) {
        $ok = $false
        if ($script:pollTask.Status -eq "RanToCompletion") {
            try { $script:last = $script:pollTask.Result | ConvertFrom-Json; $script:fails = 0; $ok = $true } catch {}
            if ($ok -and $script:last.engine -and [string]$script:last.engine -ne $script:engine) {
                $script:engine = [string]$script:last.engine; $BrandText.Text = (Label-Text)
            }
        }
        if (-not $ok) { $script:fails++; if ($script:fails -ge 3) { $script:last = $null } }
        $script:pollTask = $null
        Render
    }
    if ($script:pollTask -eq $null -and $script:visible -and [DateTime]::Now -ge $script:nextPoll) {
        $script:nextPoll = [DateTime]::Now.AddSeconds($PollSeconds)
        $script:pollTask = $http.GetStringAsync("$Base/status")
    }
    if ($script:actTask -ne $null -and $script:actTask.IsCompleted) {
        if ($script:actTask.Status -eq "RanToCompletion") {
            $resp = $script:actTask.Result
            $body = $null
            try { $body = $resp.Content.ReadAsStringAsync().Result | ConvertFrom-Json } catch {}
            if ($body -and -not $body.ok) { Show-Toast $body.message "err" }
            elseif ($body) { Show-Toast "$($body.message)..." "warn" }
        } else { Show-Toast "Couldn't reach the $($script:engine) server" "err" }
        $script:actTask = $null
    }
    if ($script:armed -and [DateTime]::Now -ge $script:armedUntil) { Disarm; if (-not $Menu.IsOpen) { Hide-Toast } else { Build-Menu } }
    if ($script:toastUntil -ne [DateTime]::MinValue -and [DateTime]::Now -ge $script:toastUntil) { Hide-Toast }
})
$timer.Start()

# ---------- follow Hermes: show the pill only while Hermes runs ----------
# A background runspace lists processes every 1.5 s (WMI is too slow for the UI thread).
# Counts: python/hermes processes running Hermes (hermes_cli, the hermes launcher, the desktop app).
# The always-on "gateway run" counts only if hermes_gateway is true in the config.
$script:hermes = [hashtable]::Synchronized(@{ running = $false; ready = $false; stop = $false })
$script:visible = $true
$script:dismissed = $false   # closed while Hermes runs: stay hidden until Hermes stops and starts again
if ($script:cfg.follow_hermes) {
    $script:visible = $false
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $rs.SessionStateProxy.SetVariable("H", $script:hermes)
    $rs.SessionStateProxy.SetVariable("IncludeGateway", [bool]$script:cfg.hermes_gateway)
    $script:watcher = [powershell]::Create(); $script:watcher.Runspace = $rs
    $script:watcher.AddScript({
        while (-not $H.stop) {
            try {
                $n = 0
                $procs = @(Get-CimInstance Win32_Process -ErrorAction Stop -Filter "Name LIKE 'python%' OR Name LIKE '%hermes%' OR ExecutablePath LIKE '%NousResearch%'")
                # the always-on gateway and everything it starts don't count (unless asked)
                $skip = @{}
                if (-not $IncludeGateway) {
                    foreach ($p in $procs) { if ("$($p.CommandLine)" -match 'gateway\s+run') { $skip[[int]$p.ProcessId] = $true } }
                    do {
                        $added = $false
                        foreach ($p in $procs) {
                            if (-not $skip.ContainsKey([int]$p.ProcessId) -and $skip.ContainsKey([int]$p.ParentProcessId)) { $skip[[int]$p.ProcessId] = $true; $added = $true }
                        }
                    } while ($added)
                }
                foreach ($p in $procs) {
                    if ($skip.ContainsKey([int]$p.ProcessId)) { continue }
                    $cl = "$($p.ExecutablePath) $($p.CommandLine)"
                    $isHermes = ($cl -match 'hermes_cli') -or ($p.Name -match '^hermes') -or ($p.ExecutablePath -match 'NousResearch\.Hermes')
                    if (-not $isHermes) { continue }
                    if ($p.Name -match '^python' -and $cl -notmatch 'hermes') { continue }
                    $n++
                }
                $H.running = ($n -gt 0)
                $H.ready = $true
            } catch { }
            Start-Sleep -Milliseconds 1500
        }
    }) | Out-Null
    $script:watcher.BeginInvoke() | Out-Null
}

$root = $win.Content
$root.RenderTransform = New-Object System.Windows.Media.TranslateTransform
function Reveal {
    $script:visible = $true
    $root.Opacity = 0; $root.RenderTransform.Y = -14
    $win.Show(); Place-Window
    Animate-Double $root ([System.Windows.UIElement]::OpacityProperty) 1 350
    Animate-Double $root.RenderTransform ([System.Windows.Media.TranslateTransform]::YProperty) 0 420
    $script:nextPoll = [DateTime]::Now
}
function Vanish {
    $script:visible = $false
    $Menu.IsOpen = $false; $ModelMenu.IsOpen = $false
    $a = [System.Windows.Media.Animation.DoubleAnimation]::new(0, (Dur 300))
    $a.Add_Completed({ if (-not $script:visible) { $win.Hide() } })
    $root.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
    Animate-Double $root.RenderTransform ([System.Windows.Media.TranslateTransform]::YProperty) -14 300
}
$hermesTimer = New-Object System.Windows.Threading.DispatcherTimer
$hermesTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$hermesTimer.Add_Tick({
    if (-not $script:hermes.ready) { return }
    if (-not $script:hermes.running) { $script:dismissed = $false }
    if ($script:hermes.running -and -not $script:visible -and -not $script:dismissed) { Reveal }
    elseif (-not $script:hermes.running -and $script:visible) { Vanish }
})
if ($script:cfg.follow_hermes) { $hermesTimer.Start() }

# ---------- run ----------
$app = New-Object System.Windows.Application
# an error in a timer or click handler is logged and the widget keeps running instead of vanishing
$app.Add_DispatcherUnhandledException({ param($s, $e) Log-Crash "ui" $e.Exception; $e.Handled = $true })
$app.ShutdownMode = "OnExplicitShutdown"
$win.Add_Closed({ $script:hermes.stop = $true; $app.Shutdown() })
Render
if ($script:visible) { $win.Show() }
$app.Run() | Out-Null
$timer.Stop(); $hermesTimer.Stop(); $http.Dispose(); $httpU.Dispose()
