#requires -version 5.1
<#
    Claude Profile Manager (Windows) — 优化版
    -----------------------------------------
    在一台 Windows 上启动并管理多个相互隔离的 Claude Desktop 实例。
    每个 profile 用独立的 --user-data-dir：登录 / 记忆 / 存储 / MCP 配置全部隔离，可同屏并行。

    ⚠ 本文件必须以「UTF-8 with BOM」保存，否则 Windows PowerShell 5.1 会把中文界面读成乱码。

    本次优化（相对初版）：
      A1 关闭实例：先优雅退出(CloseMainWindow)，超时再强杀，避免 Electron 数据目录损坏。
      A2 config.json 原子写入(tmp→move) + .bak 备份 + 损坏自动备份恢复，杜绝配置被写坏丢失。
      A3 首登硬锁加「落地校验」：确认登录后检查数据目录是否真正初始化，防误点导致锁失效。
      A4 见上：必须 UTF-8 with BOM。
      B1 「执行中/空闲」改为按单核口径判定，修复多核机器上一直显示空闲的问题。
      B2 检测「未受管理的 Claude 实例」（默认环境/手动启动）并告警。
      C1 启动已运行的号 → 切到前台，不再重复起实例。
      C2 启动失败弹出具体错误，不再静默。
      C3 首登需独占时改为优雅关闭其它实例。
      D1 现代主题(EnableVisualStyles) + DPI 感知。
      D2 每号颜色标签 / 系统托盘快速启动 / 开机自启。
      D3 管理器单实例互斥锁，防止开两个管理器并发写坏配置。

    合规边界：仅启动官方 Claude.exe + 独立数据目录；只读取本地进程信息。
    不复制/同步/注入任何 token，不调用任何账号接口，不抓取额度，不做反检测。
    （额度看每个实例自带的 Account & Usage 面板。）

    用法：双击「启动管理器.bat」；或 powershell -File 本脚本 -LaunchProfile "Work" 直接起某个号。
#>
param([string]$LaunchProfile = '')

$script:ScriptPath = $PSCommandPath
if (-not $script:ScriptPath) { $script:ScriptPath = $MyInvocation.MyCommand.Path }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
Add-Type -Namespace Native -Name Win32 -MemberDefinition @'
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(System.IntPtr hWnd);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern bool ShowWindow(System.IntPtr hWnd, int nCmdShow);
'@

# D1: 现代主题 + 高分屏，必须在创建任何控件之前调用
[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

# ============ 配置存储 ============
$AppDir             = Join-Path $env:APPDATA 'ClaudeProfileManager'
$ConfigPath         = Join-Path $AppDir 'config.json'
$BakPath            = Join-Path $AppDir 'config.json.bak'
$DefaultProfileRoot = Join-Path $env:LOCALAPPDATA 'ClaudeProfiles'
$PwshExe            = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$WScriptExe         = Join-Path $env:WINDIR 'System32\wscript.exe'
$script:LauncherVbs = if ($script:ScriptPath) { Join-Path (Split-Path $script:ScriptPath) 'launch.vbs' } else { '' }
$RunKey            = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$RunName           = 'ClaudeProfileManager'

if (-not (Test-Path $AppDir)) { New-Item -ItemType Directory -Path $AppDir -Force | Out-Null }

$script:Palette = @('#1E66F5','#E64980','#2E9E4F','#E8590C','#7048E8','#0CA5B0','#C2255C','#5C7CFA')
function Get-PaletteColor([int]$i) { return $script:Palette[$i % $script:Palette.Count] }

# ============ 工具函数 ============
function Show-Msg($text, $title = '提示') { [System.Windows.Forms.MessageBox]::Show($text, $title) | Out-Null }

function Normalize-Path($p) {
    if (-not $p) { return '' }
    return ($p.Trim('"').TrimEnd('\')).ToLowerInvariant()
}

# 目录不存在或为空 => 还没登录过的新 profile（迁移旧配置的默认判断）
function Test-ProfileFresh($dataDir) {
    if (-not (Test-Path $dataDir)) { return $true }
    $items = Get-ChildItem -Path $dataDir -Force -ErrorAction SilentlyContinue
    return (-not $items -or @($items).Count -eq 0)
}

# A3: 落地校验 —— 仅判断数据目录是否被官方客户端真正初始化（看文件夹是否存在，不读任何 token）
function Test-ProfileInitialized($dataDir) {
    if (-not (Test-Path $dataDir)) { return $false }
    foreach ($name in @('Local Storage','Network','Session Storage','IndexedDB','Cookies','Preferences')) {
        if (Test-Path (Join-Path $dataDir $name)) { return $true }
    }
    $items = @(Get-ChildItem -Path $dataDir -Force -ErrorAction SilentlyContinue)
    return ($items.Count -ge 5)
}

function Format-Uptime($ts) {
    if ($ts.TotalSeconds -lt 60)  { return ('{0}s'     -f [int]$ts.TotalSeconds) }
    if ($ts.TotalMinutes -lt 60)  { return ('{0}m'     -f [int]$ts.TotalMinutes) }
    if ($ts.TotalHours -lt 24)    { return ('{0}h{1}m' -f [int]$ts.Hours, [int]$ts.Minutes) }
    return ('{0}d{1}h' -f [int]$ts.Days, [int]$ts.Hours)
}

function New-Shortcut($lnkPath, $target, $arguments, $iconPath, $workDir, $desc) {
    $ws  = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($lnkPath)
    $lnk.TargetPath = $target
    if ($arguments) { $lnk.Arguments        = $arguments }
    if ($workDir)   { $lnk.WorkingDirectory = $workDir }
    if ($iconPath)  { $lnk.IconLocation     = $iconPath }
    if ($desc)      { $lnk.Description       = $desc }
    $lnk.Save()
}

# 取图标：优先用随安装包的 cpm.ico；否则用本机 Claude 图标
function Get-IconSpec {
    if ($script:ScriptPath) {
        $ico = Join-Path (Split-Path $script:ScriptPath) 'cpm.ico'
        if (Test-Path $ico) { return $ico }
    }
    $exe = Resolve-ClaudeExe $cfg.ClaudeExe
    if ($exe -and (Test-Path $exe)) { return "$exe,0" }
    return ''
}

# 建启动快捷方式：装好后用 wscript + launch.vbs（不闪黑窗）；便携模式回退到 powershell
function New-LaunchShortcut($lnkPath, $profileName) {
    $icon = Get-IconSpec
    if ($script:LauncherVbs -and (Test-Path $script:LauncherVbs)) {
        $shArgs = '"{0}"' -f $script:LauncherVbs
        if ($profileName) { $shArgs += ' "{0}"' -f $profileName }
        New-Shortcut $lnkPath $WScriptExe $shArgs $icon (Split-Path $script:LauncherVbs) ("Claude — $profileName")
    } else {
        $shArgs = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{0}"' -f $script:ScriptPath
        if ($profileName) { $shArgs += ' -LaunchProfile "{0}"' -f $profileName }
        New-Shortcut $lnkPath $PwshExe $shArgs $icon (Split-Path $script:ScriptPath) ("Claude — $profileName")
    }
}

function Show-Window($hwnd) {
    if ($hwnd -ne [System.IntPtr]::Zero) {
        [void][Native.Win32]::ShowWindow($hwnd, 9)   # SW_RESTORE
        [void][Native.Win32]::SetForegroundWindow($hwnd)
    }
}

# ============ 配置读写（A2：原子写 + 备份 + 损坏恢复）============
function Load-Config {
    foreach ($path in @($ConfigPath, $BakPath)) {
        if (-not (Test-Path $path)) { continue }
        try {
            $raw = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
            $profiles = @()
            if ($raw.Profiles) {
                $i = 0
                foreach ($p in $raw.Profiles) {
                    $dir   = [string]$p.DataDir
                    $needs = $true
                    if ($p.PSObject.Properties.Name -contains 'NeedsLogin') { $needs = [bool]$p.NeedsLogin }
                    else { $needs = (Test-ProfileFresh $dir) }
                    $color = if (($p.PSObject.Properties.Name -contains 'Color') -and $p.Color) { [string]$p.Color } else { Get-PaletteColor $i }
                    $profiles += [pscustomobject]@{ Name = [string]$p.Name; DataDir = $dir; NeedsLogin = $needs; Color = $color }
                    $i++
                }
            }
            $busy = 0.25
            if ($raw.PSObject.Properties.Name -contains 'BusyCoreThreshold') {
                $bt = 0.0
                if ([double]::TryParse([string]$raw.BusyCoreThreshold, [ref]$bt) -and $bt -gt 0) { $busy = $bt }
            }
            $mtt = $true
            if ($raw.PSObject.Properties.Name -contains 'MinimizeToTray') { $mtt = [bool]$raw.MinimizeToTray }
            return [pscustomobject]@{
                ClaudeExe              = [string]$raw.ClaudeExe
                ManagerShortcutOffered = [bool]$raw.ManagerShortcutOffered
                BusyCoreThreshold      = $busy
                MinimizeToTray         = $mtt
                Profiles               = $profiles
            }
        } catch { continue }
    }
    return $null
}

function Save-Config($cfg) {
    $obj = [pscustomobject]@{
        ClaudeExe              = $cfg.ClaudeExe
        ManagerShortcutOffered = [bool]$cfg.ManagerShortcutOffered
        BusyCoreThreshold      = [double]$cfg.BusyCoreThreshold
        MinimizeToTray         = [bool]$cfg.MinimizeToTray
        Profiles               = @($cfg.Profiles | ForEach-Object {
            [pscustomobject]@{ Name = $_.Name; DataDir = $_.DataDir; NeedsLogin = [bool]$_.NeedsLogin; Color = [string]$_.Color }
        })
    }
    $json = ($obj | ConvertTo-Json -Depth 6)
    $tmp  = "$ConfigPath.tmp"
    try {
        Set-Content -Path $tmp -Value $json -Encoding UTF8 -ErrorAction Stop
        if (Test-Path $ConfigPath) { Copy-Item $ConfigPath $BakPath -Force -ErrorAction SilentlyContinue }
        Move-Item -Path $tmp -Destination $ConfigPath -Force -ErrorAction Stop
    } catch {
        if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
        Show-Msg ('保存配置失败（原配置已保留）：' + $_.Exception.Message)
    }
}

# ============ 定位 Claude.exe（一个 exe，两 profile 共用）============
function Find-ClaudeExe {
    $sqRoot = Join-Path $env:LOCALAPPDATA 'AnthropicClaude'
    if (Test-Path $sqRoot) {
        $newest = Get-ChildItem -Path $sqRoot -Directory -Filter 'app-*' -ErrorAction SilentlyContinue |
                  Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($newest) {
            $exe = Join-Path $newest.FullName 'Claude.exe'
            if (Test-Path $exe) { return $exe }
        }
        $direct = Join-Path $sqRoot 'Claude.exe'
        if (Test-Path $direct) { return $direct }
    }
    foreach ($c in @((Join-Path $env:LOCALAPPDATA 'Programs\Claude\Claude.exe'),
                     (Join-Path ${env:ProgramFiles} 'Claude\Claude.exe'))) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    $proc = Get-CimInstance Win32_Process -Filter "Name = 'Claude.exe'" -ErrorAction SilentlyContinue |
            Select-Object -First 1
    if ($proc -and $proc.ExecutablePath) { return $proc.ExecutablePath }
    try {
        $hit = Get-ChildItem -Path $env:LOCALAPPDATA -Filter 'Claude.exe' -Recurse -Depth 3 -ErrorAction SilentlyContinue |
               Select-Object -First 1
        if ($hit) { return $hit.FullName }
    } catch { }
    return ''
}

# 启动前解析实际 exe：经典版更新后 app-<版本> 会变，这里始终指向最新
function Resolve-ClaudeExe($storedPath) {
    if ($storedPath -match '(?i)(.*\\AnthropicClaude)\\app-[^\\]+\\Claude\.exe$') {
        $root = $Matches[1]
        if (Test-Path $root) {
            $newest = Get-ChildItem -Path $root -Directory -Filter 'app-*' -ErrorAction SilentlyContinue |
                      Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($newest) {
                $exe = Join-Path $newest.FullName 'Claude.exe'
                if (Test-Path $exe) { return $exe }
            }
        }
    }
    if ($storedPath -and (Test-Path $storedPath)) { return $storedPath }
    return (Find-ClaudeExe)
}

function Prompt-ForClaudeExe {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title  = '请选择 Claude.exe（经典版在 …\AnthropicClaude\app-<版本>\ 下）'
    $dlg.Filter = 'Claude (Claude.exe)|Claude.exe|可执行文件 (*.exe)|*.exe'
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $dlg.FileName }
    return ''
}

# ============ 进程检测（仅本地）============
# 返回所有 Claude.exe 进程，含 user-data-dir(规整化) 与是否子进程(--type)
function Get-ClaudeProcs {
    $result = @()
    foreach ($pr in (Get-CimInstance Win32_Process -Filter "Name = 'Claude.exe'" -ErrorAction SilentlyContinue)) {
        $cmd = [string]$pr.CommandLine
        $dir = $null
        if ($cmd -match '--user-data-dir=("([^"]+)"|([^\s]+))') {
            $val = if ($Matches[2]) { $Matches[2] } else { $Matches[3] }
            $dir = Normalize-Path $val
        }
        $result += [pscustomobject]@{
            Pid     = [int]$pr.ProcessId
            Parent  = [int]$pr.ParentProcessId
            Cmd     = $cmd
            WS      = [long]$pr.WorkingSetSize
            Cpu     = (([double]$pr.KernelModeTime + [double]$pr.UserModeTime) / 1e7)
            Start   = $pr.CreationDate
            DataDir = $dir
            HasType = ($cmd -match '--type=')
        }
    }
    return ,$result
}

function Get-DescendantPids($rootPid, $allProcs) {
    $result   = @($rootPid)
    $frontier = @($rootPid)
    while ($frontier.Count -gt 0) {
        $next = @()
        foreach ($proc in $allProcs) {
            if (($frontier -contains $proc.Parent) -and (-not ($result -contains $proc.Pid))) {
                $result += $proc.Pid; $next += $proc.Pid
            }
        }
        $frontier = $next
    }
    return $result
}

# 找某 profile 的主进程（无 --type 的那个）
function Get-ProfileMainProc($dataDirNorm, $procs) {
    $match = @($procs | Where-Object { $_.DataDir -eq $dataDirNorm })
    if ($match.Count -eq 0) { return $null }
    $main = $match | Where-Object { -not $_.HasType } | Select-Object -First 1
    if (-not $main) { $main = $match | Select-Object -First 1 }
    return $main
}

# B2：统计未受管理的实例（默认环境 / 手动起的其它目录）
function Get-UnmanagedInfo($procs, $managedSet) {
    $hasDefault = $false
    $unmanaged  = @{}
    foreach ($p in $procs) {
        if ($p.HasType) { continue }            # 只看顶层主进程
        if (-not $p.DataDir) { $hasDefault = $true }
        elseif (-not $managedSet.ContainsKey($p.DataDir)) { $unmanaged[$p.DataDir] = $true }
    }
    return [pscustomobject]@{ HasDefault = $hasDefault; UnmanagedCount = $unmanaged.Count }
}

function Focus-Profile($mainProc) {
    try {
        $mp = Get-Process -Id $mainProc.Pid -ErrorAction SilentlyContinue
        if ($mp -and $mp.MainWindowHandle -ne 0) { Show-Window $mp.MainWindowHandle }
    } catch { }
}

# A1：优雅关闭某进程树（CloseMainWindow → 超时强杀）
function Stop-ProcessTreeGraceful($mainPid, $procs, [int]$timeoutMs = 4000) {
    $treePids = Get-DescendantPids $mainPid $procs
    try {
        $mp = Get-Process -Id $mainPid -ErrorAction SilentlyContinue
        if ($mp -and $mp.MainWindowHandle -ne 0) { [void]$mp.CloseMainWindow() }
    } catch { }
    $deadline = (Get-Date).AddMilliseconds($timeoutMs)
    while ((Get-Date) -lt $deadline) {
        $alive = @(Get-Process -Id $treePids -ErrorAction SilentlyContinue)
        if ($alive.Count -eq 0) { return }
        Start-Sleep -Milliseconds 250
    }
    foreach ($tp in $treePids) { Stop-Process -Id $tp -Force -ErrorAction SilentlyContinue }
}

# C3：优雅关闭全部 Claude 实例（首登独占用）
function Stop-AllClaudeGraceful($procs, [int]$timeoutMs = 5000) {
    foreach ($m in @($procs | Where-Object { -not $_.HasType })) {
        try {
            $mp = Get-Process -Id $m.Pid -ErrorAction SilentlyContinue
            if ($mp -and $mp.MainWindowHandle -ne 0) { [void]$mp.CloseMainWindow() }
        } catch { }
    }
    $deadline = (Get-Date).AddMilliseconds($timeoutMs)
    while ((Get-Date) -lt $deadline) {
        if (@(Get-Process -Name 'Claude' -ErrorAction SilentlyContinue).Count -eq 0) { return }
        Start-Sleep -Milliseconds 250
    }
    Get-Process -Name 'Claude' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

# 直接启动某 profile（供桌面「账号快捷方式」用，不弹界面）
function Start-ProfileDirect($cfg, $profile) {
    $exe = Resolve-ClaudeExe $cfg.ClaudeExe
    if (-not $exe -or -not (Test-Path $exe)) { return $false }
    if ($exe -ne $cfg.ClaudeExe) { $cfg.ClaudeExe = $exe; Save-Config $cfg }
    if (-not (Test-Path $profile.DataDir)) { New-Item -ItemType Directory -Path $profile.DataDir -Force | Out-Null }
    $procs = Get-ClaudeProcs
    $main  = Get-ProfileMainProc (Normalize-Path $profile.DataDir) $procs
    if ($main) { Focus-Profile $main; return $true }    # C1
    try {
        Start-Process -FilePath $exe -ArgumentList ('--user-data-dir="{0}"' -f $profile.DataDir) -ErrorAction Stop | Out-Null
        return $true
    } catch { return $false }
}

# ============ 首次登录模态窗（硬锁核心）============
function Show-FirstLoginDialog($profileName) {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = '首次登录进行中 — 请勿打开其它实例'
    $dlg.Size            = New-Object System.Drawing.Size(460, 250)
    $dlg.StartPosition   = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.ControlBox      = $false
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Location = New-Object System.Drawing.Point(16, 16)
    $lbl.Size     = New-Object System.Drawing.Size(424, 140)
    $lbl.Text     = "正在为「$profileName」做首次登录。`n`n" +
                    "请在刚打开的 Claude 窗口里完成登录（会跳转浏览器认证）。`n`n" +
                    "⚠ 登录完成前请勿打开其它 Claude 实例 —— 否则登录令牌可能被发到错的窗口，" +
                    "导致两个窗口其实是同一个账号。`n`n" +
                    "登录成功后，回到这里点「✓ 我已完成登录」。"
    $dlg.Controls.Add($lbl)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text         = '✓ 我已完成登录'
    $btnOk.Location     = New-Object System.Drawing.Point(20, 166)
    $btnOk.Size         = New-Object System.Drawing.Size(190, 36)
    $btnOk.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.Controls.Add($btnOk)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text         = '✗ 登录失败 / 取消'
    $btnCancel.Location     = New-Object System.Drawing.Point(232, 166)
    $btnCancel.Size         = New-Object System.Drawing.Size(190, 36)
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($btnCancel)

    $dlg.AcceptButton = $btnOk
    return ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK)
}

# ============ 启动 / 关闭（界面用）============
function Launch-Profile($cfg, $profile) {
    $exe = Resolve-ClaudeExe $cfg.ClaudeExe
    if (-not $exe -or -not (Test-Path $exe)) {
        Show-Msg '找不到 Claude.exe，请点「设置 Claude 路径」。'
        return
    }
    if ($exe -ne $cfg.ClaudeExe) { $cfg.ClaudeExe = $exe; Save-Config $cfg }
    if (-not (Test-Path $profile.DataDir)) { New-Item -ItemType Directory -Path $profile.DataDir -Force | Out-Null }

    $procs = Get-ClaudeProcs
    $main  = Get-ProfileMainProc (Normalize-Path $profile.DataDir) $procs
    if ($main) { Focus-Profile $main; return }          # C1：已运行就切前台

    $arg = '--user-data-dir="{0}"' -f $profile.DataDir

    if ($profile.NeedsLogin) {
        $others = @($procs | Where-Object { -not $_.HasType })
        if ($others.Count -gt 0) {
            $msg = "「$($profile.Name)」还没做过首次登录。`n`n" +
                   "首次登录必须独占运行，否则登录令牌可能被发到错的窗口。`n`n" +
                   "现在有其它 Claude 实例在运行。要先（优雅）关闭它们再继续登录吗？"
            $r = [System.Windows.Forms.MessageBox]::Show($msg, '首次登录需独占',
                  [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                  [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($r -ne [System.Windows.Forms.DialogResult]::OK) { return }
            Stop-AllClaudeGraceful $procs          # C3
            Start-Sleep -Milliseconds 800
        }

        try { Start-Process -FilePath $exe -ArgumentList $arg -ErrorAction Stop | Out-Null }
        catch { Show-Msg ('启动失败：' + $_.Exception.Message); return }   # C2

        if (Show-FirstLoginDialog $profile.Name) {
            if (-not (Test-ProfileInitialized $profile.DataDir)) {        # A3
                $r2 = [System.Windows.Forms.MessageBox]::Show(
                        "这个数据目录看起来还没被正常初始化（可能登录没真正完成）。`n`n仍然标记为「已登录」吗？",
                        '登录落地校验', [System.Windows.Forms.MessageBoxButtons]::YesNo,
                        [System.Windows.Forms.MessageBoxIcon]::Warning)
                if ($r2 -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            }
            $profile.NeedsLogin = $false
            Save-Config $cfg
        }
        return
    }

    try { Start-Process -FilePath $exe -ArgumentList $arg -ErrorAction Stop | Out-Null }
    catch { Show-Msg ('启动失败：' + $_.Exception.Message) }                # C2
}

function Stop-Profile($profile) {
    $msg = "关闭「$($profile.Name)」？`n`n会先尝试正常退出，若超时未关闭再强制结束。"
    $r = [System.Windows.Forms.MessageBox]::Show($msg, '确认',
          [System.Windows.Forms.MessageBoxButtons]::YesNo,
          [System.Windows.Forms.MessageBoxIcon]::Warning)
    if ($r -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    $procs = Get-ClaudeProcs
    $main  = Get-ProfileMainProc (Normalize-Path $profile.DataDir) $procs
    if (-not $main) { return }
    Stop-ProcessTreeGraceful $main.Pid $procs          # A1
}

# ============ 开机自启（D2）============
function Test-AutoStart {
    try { return [bool]((Get-ItemProperty -Path $RunKey -Name $RunName -ErrorAction SilentlyContinue).$RunName) }
    catch { return $false }
}
function Set-AutoStart($enable) {
    if ($enable) {
        if ($script:LauncherVbs -and (Test-Path $script:LauncherVbs)) {
            $cmd = '"{0}" "{1}"' -f $WScriptExe, $script:LauncherVbs   # 无黑窗
        } else {
            $cmd = '"{0}" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{1}"' -f $PwshExe, $script:ScriptPath
        }
        Set-ItemProperty -Path $RunKey -Name $RunName -Value $cmd
    } else {
        Remove-ItemProperty -Path $RunKey -Name $RunName -ErrorAction SilentlyContinue
    }
}

# ============ 初始化配置（A2 恢复）============
$cfg = Load-Config
if ($null -eq $cfg) {
    if (Test-Path $ConfigPath) {
        $bad = "$ConfigPath.corrupt-$(Get-Date -Format 'yyyyMMdd-HHmmss').json"
        try { Move-Item $ConfigPath $bad -Force -ErrorAction Stop } catch { }
        Show-Msg ("配置文件无法读取，已备份为：`n$bad`n`n将以默认配置启动。") '配置已重置'
    }
    $cfg = [pscustomobject]@{ ClaudeExe = ''; ManagerShortcutOffered = $false; BusyCoreThreshold = 0.25; MinimizeToTray = $true; Profiles = @() }
}
if (-not $cfg.ClaudeExe -or -not (Test-Path $cfg.ClaudeExe)) {
    $auto = Find-ClaudeExe
    if ($auto) { $cfg.ClaudeExe = $auto }
}
if (-not $cfg.Profiles -or @($cfg.Profiles).Count -eq 0) {
    $cfg.Profiles = @(
        [pscustomobject]@{ Name = 'Work';     DataDir = (Join-Path $DefaultProfileRoot 'Work');     NeedsLogin = $true; Color = (Get-PaletteColor 0) },
        [pscustomobject]@{ Name = 'Personal'; DataDir = (Join-Path $DefaultProfileRoot 'Personal'); NeedsLogin = $true; Color = (Get-PaletteColor 1) }
    )
}
Save-Config $cfg

# ============ -LaunchProfile：桌面「账号快捷方式」直接起号、不开界面（不受单实例锁限制）============
if ($LaunchProfile) {
    $tp = $cfg.Profiles | Where-Object { $_.Name -eq $LaunchProfile } | Select-Object -First 1
    if ($tp -and -not $tp.NeedsLogin) {
        if (Start-ProfileDirect $cfg $tp) { exit }
    }
    # 没找到 / 还没首登 / 找不到 exe → 落到下面打开完整界面
}

# ============ D3：管理器单实例互斥锁 ============
$script:UiMutex = $null
$createdNew = $false
$script:UiMutex = New-Object System.Threading.Mutex($true, 'ClaudeProfileManager_UI_SingleInstance', [ref]$createdNew)
if (-not $createdNew) {
    Show-Msg '管理器已经在运行了（看任务栏或系统托盘）。' 'Claude Profile Manager'
    exit
}

$script:CpuSamples = @{}
$script:RealExit   = $false

# ============ 界面 ============
$form = New-Object System.Windows.Forms.Form
$form.Text          = 'Claude Profile Manager'
$form.Size          = New-Object System.Drawing.Size(800, 620)
$form.StartPosition = 'CenterScreen'
$form.MinimumSize   = New-Object System.Drawing.Size(720, 560)
$form.AutoScaleMode = 'Dpi'

$list = New-Object System.Windows.Forms.ListView
$list.View          = 'Details'
$list.FullRowSelect = $true
$list.GridLines     = $true
$list.HideSelection = $false
$list.Location      = New-Object System.Drawing.Point(12, 12)
$list.Size          = New-Object System.Drawing.Size(576, 484)
$list.Anchor        = 'Top,Bottom,Left,Right'
[void]$list.Columns.Add('Profile', 116)
[void]$list.Columns.Add('状态', 96)
[void]$list.Columns.Add('CPU', 70)
[void]$list.Columns.Add('内存', 84)
[void]$list.Columns.Add('运行时长', 150)
$form.Controls.Add($list)

function New-Button($text, $y) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text     = $text
    $b.Location = New-Object System.Drawing.Point(600, $y)
    $b.Size     = New-Object System.Drawing.Size(176, 30)
    $b.Anchor   = 'Top,Right'
    $form.Controls.Add($b)
    return $b
}
$btnLaunch    = New-Button '启动 / 切到前台'   12
$btnStop      = New-Button '关闭'             48
$btnAdd       = New-Button '新增 Profile'     92
$btnRemove    = New-Button '从列表移除'       128
$btnColor     = New-Button '设置颜色'         164
$btnFolder    = New-Button '打开数据目录'     200
$btnShortcut  = New-Button '创建账号快捷方式' 236
$btnAutoStart = New-Button '开机自启'         280
$btnTray      = New-Button '最小化进托盘'     316
$btnThreshold = New-Button '忙闲阈值…'        352
$btnRefresh   = New-Button '刷新'             388

$lblWarn = New-Object System.Windows.Forms.Label
$lblWarn.Location  = New-Object System.Drawing.Point(12, 504)
$lblWarn.Size      = New-Object System.Drawing.Size(764, 20)
$lblWarn.Anchor    = 'Bottom,Left,Right'
$lblWarn.ForeColor = [System.Drawing.Color]::Firebrick
$lblWarn.AutoEllipsis = $true
$lblWarn.Visible   = $false
$form.Controls.Add($lblWarn)

$lblSel = New-Object System.Windows.Forms.Label
$lblSel.Location     = New-Object System.Drawing.Point(12, 528)
$lblSel.Size         = New-Object System.Drawing.Size(764, 20)
$lblSel.Anchor       = 'Bottom,Left,Right'
$lblSel.ForeColor    = [System.Drawing.Color]::DimGray
$lblSel.AutoEllipsis = $true
$form.Controls.Add($lblSel)

$lblPath = New-Object System.Windows.Forms.Label
$lblPath.Location     = New-Object System.Drawing.Point(12, 552)
$lblPath.Size         = New-Object System.Drawing.Size(430, 40)
$lblPath.Anchor       = 'Bottom,Left'
$lblPath.AutoEllipsis = $true
$form.Controls.Add($lblPath)

$btnSetPath = New-Object System.Windows.Forms.Button
$btnSetPath.Text     = '设置 Claude 路径'
$btnSetPath.Location = New-Object System.Drawing.Point(452, 552)
$btnSetPath.Size     = New-Object System.Drawing.Size(324, 28)
$btnSetPath.Anchor   = 'Bottom,Right'
$form.Controls.Add($btnSetPath)

# ============ 刷新 + 任务状态分析 ============
function Get-SelectedProfile {
    if ($list.SelectedItems.Count -gt 0) { return $list.SelectedItems[0].Tag }
    return $null
}

function Refresh-List {
    $procs   = Get-ClaudeProcs
    $now     = Get-Date
    $managed = @{}
    foreach ($p in $cfg.Profiles) { $managed[(Normalize-Path $p.DataDir)] = $true }

    $list.BeginUpdate()
    $list.Items.Clear()
    foreach ($p in $cfg.Profiles) {
        $main = Get-ProfileMainProc (Normalize-Path $p.DataDir) $procs
        $item = New-Object System.Windows.Forms.ListViewItem($p.Name)
        $item.UseItemStyleForSubItems = $false
        try { $item.ForeColor = [System.Drawing.ColorTranslator]::FromHtml($p.Color) } catch { }

        if ($main) {
            $treePids = Get-DescendantPids $main.Pid $procs
            $ws = [long]0; $cpuNow = 0.0
            foreach ($po in $procs) { if ($treePids -contains $po.Pid) { $ws += $po.WS; $cpuNow += $po.Cpu } }

            $coresUsed = 0.0; $cpuPct = 0
            $prev = $script:CpuSamples[$p.Name]
            if ($prev) {
                $dT   = ($now - $prev.Time).TotalSeconds
                $dCpu = $cpuNow - $prev.Cpu
                if ($dT -gt 0 -and $dCpu -ge 0) {
                    $coresUsed = $dCpu / $dT
                    $cpuPct = [math]::Round(($coresUsed / [Environment]::ProcessorCount) * 100, 0)
                    if ($cpuPct -gt 100) { $cpuPct = 100 }
                }
            }
            $script:CpuSamples[$p.Name] = @{ Cpu = $cpuNow; Time = $now }

            $memMB  = [math]::Round($ws / 1MB, 0)
            $uptime = Format-Uptime ($now - $main.Start)
            $busy   = $coresUsed -ge $cfg.BusyCoreThreshold   # B1：按单核口径判定（阈值可配置）
            $statusText = if ($busy) { '● 执行中' } else { '○ 空闲' }

            $st = $item.SubItems.Add($statusText)
            $st.ForeColor = if ($busy) { [System.Drawing.Color]::SeaGreen } else { [System.Drawing.Color]::ForestGreen }
            [void]$item.SubItems.Add("$cpuPct%")
            [void]$item.SubItems.Add("$memMB MB")
            [void]$item.SubItems.Add($uptime)
        }
        else {
            if ($script:CpuSamples.ContainsKey($p.Name)) { $script:CpuSamples.Remove($p.Name) }
            $statusText = if ($p.NeedsLogin) { '○ 待首次登录' } else { '○ 已停止' }
            $st = $item.SubItems.Add($statusText)
            $st.ForeColor = if ($p.NeedsLogin) { [System.Drawing.Color]::DarkOrange } else { [System.Drawing.Color]::Gray }
            [void]$item.SubItems.Add('—')
            [void]$item.SubItems.Add('—')
            [void]$item.SubItems.Add('—')
        }
        $item.Tag = $p
        [void]$list.Items.Add($item)
    }
    $list.EndUpdate()

    # B2：未受管理实例告警
    $u = Get-UnmanagedInfo $procs $managed
    if ($u.HasDefault -or $u.UnmanagedCount -gt 0) {
        $parts = @()
        if ($u.HasDefault)            { $parts += '默认环境（自带图标启动）' }
        if ($u.UnmanagedCount -gt 0)  { $parts += "$($u.UnmanagedCount) 个其它数据目录" }
        $lblWarn.Text    = '⚠ 检测到未受管理的 Claude 实例：' + ($parts -join '、') + ' —— 可能干扰首登独占，建议先关闭'
        $lblWarn.Visible = $true
    } else {
        $lblWarn.Visible = $false
    }

    $lblPath.Text = if ($cfg.ClaudeExe -and (Test-Path $cfg.ClaudeExe)) {
        'Claude.exe（两个号共用）: ' + $cfg.ClaudeExe
    } else {
        '⚠ 未找到 Claude.exe，请点右下角「设置 Claude 路径」'
    }
}

# ============ 系统托盘（D2）============
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Text = 'Claude Profile Manager'
try {
    $tray.Icon = if ($cfg.ClaudeExe -and (Test-Path $cfg.ClaudeExe)) {
        [System.Drawing.Icon]::ExtractAssociatedIcon($cfg.ClaudeExe)
    } else { [System.Drawing.SystemIcons]::Application }
} catch { $tray.Icon = [System.Drawing.SystemIcons]::Application }
$tray.Visible = $true

$ctx = New-Object System.Windows.Forms.ContextMenuStrip
function Rebuild-TrayMenu {
    $ctx.Items.Clear()
    foreach ($p in $cfg.Profiles) {
        $mi = $ctx.Items.Add("启动 / 切换：$($p.Name)")
        $mi.Tag = $p
        $mi.Add_Click({ Launch-Profile $cfg $this.Tag; Start-Sleep -Milliseconds 600; Refresh-List })
    }
    [void]$ctx.Items.Add('-')
    $miShow = $ctx.Items.Add('显示管理器')
    $miShow.Add_Click({ $form.Show(); $form.WindowState = 'Normal'; $form.Activate() })
    $miExit = $ctx.Items.Add('退出')
    $miExit.Add_Click({ $script:RealExit = $true; $form.Close() })
}
Rebuild-TrayMenu
$tray.ContextMenuStrip = $ctx
$tray.Add_DoubleClick({ $form.Show(); $form.WindowState = 'Normal'; $form.Activate() })

# ============ 事件 ============
$list.Add_SelectedIndexChanged({
    $p = Get-SelectedProfile
    if ($p) { $lblSel.Text = "已选：$($p.Name)   数据目录: $($p.DataDir)" } else { $lblSel.Text = '' }
})

$btnLaunch.Add_Click({
    $p = Get-SelectedProfile
    if (-not $p) { Show-Msg '先选一个 Profile。'; return }
    Launch-Profile $cfg $p
    Start-Sleep -Milliseconds 900
    Refresh-List
})

$btnStop.Add_Click({
    $p = Get-SelectedProfile
    if (-not $p) { return }
    Stop-Profile $p
    Start-Sleep -Milliseconds 500
    Refresh-List
})

$btnAdd.Add_Click({
    $name = [Microsoft.VisualBasic.Interaction]::InputBox('给这个 Profile 起个名字（如 Work / Personal）:', '新增 Profile', '')
    if (-not $name) { return }
    $name = $name.Trim()
    if (-not $name) { return }
    if ($cfg.Profiles | Where-Object { $_.Name -eq $name }) { Show-Msg '已存在同名 Profile。'; return }
    $safe    = ($name -replace '[^\w\-]', '_')
    $dataDir = Join-Path $DefaultProfileRoot $safe
    $color   = Get-PaletteColor (@($cfg.Profiles).Count)
    $cfg.Profiles = @($cfg.Profiles) + [pscustomobject]@{ Name = $name; DataDir = $dataDir; NeedsLogin = $true; Color = $color }
    Save-Config $cfg
    Rebuild-TrayMenu
    Refresh-List
})

$btnRemove.Add_Click({
    $p = Get-SelectedProfile
    if (-not $p) { return }
    $msg = "从管理器移除 Profile「$($p.Name)」？`n`n（只从列表移除，磁盘上的数据目录不会被删除：`n$($p.DataDir)）"
    $r = [System.Windows.Forms.MessageBox]::Show($msg, '确认', [System.Windows.Forms.MessageBoxButtons]::YesNo)
    if ($r -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $cfg.Profiles = @($cfg.Profiles | Where-Object { $_.Name -ne $p.Name })
    Save-Config $cfg
    Rebuild-TrayMenu
    Refresh-List
})

$btnColor.Add_Click({
    $p = Get-SelectedProfile
    if (-not $p) { Show-Msg '先选一个 Profile。'; return }
    $dlg = New-Object System.Windows.Forms.ColorDialog
    try { $dlg.Color = [System.Drawing.ColorTranslator]::FromHtml($p.Color) } catch { }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $c = $dlg.Color
        $p.Color = ('#{0:X2}{1:X2}{2:X2}' -f $c.R, $c.G, $c.B)
        Save-Config $cfg
        Refresh-List
    }
})

$btnFolder.Add_Click({
    $p = Get-SelectedProfile
    if (-not $p) { return }
    if (-not (Test-Path $p.DataDir)) { New-Item -ItemType Directory -Path $p.DataDir -Force | Out-Null }
    Start-Process explorer.exe $p.DataDir
})

$btnShortcut.Add_Click({
    $p = Get-SelectedProfile
    if (-not $p) { Show-Msg '先选一个 Profile。'; return }
    if ($p.NeedsLogin) {
        Show-Msg "「$($p.Name)」还没完成首次登录。`n请先在管理器里「启动」并登录一次，再创建账号快捷方式。"
        return
    }
    if (-not $script:ScriptPath) { Show-Msg '无法确定脚本路径，无法创建快捷方式。'; return }
    $exe = Resolve-ClaudeExe $cfg.ClaudeExe
    if (-not $exe -or -not (Test-Path $exe)) { Show-Msg '找不到 Claude.exe，请先点「设置 Claude 路径」。'; return }
    $desktop   = [Environment]::GetFolderPath('Desktop')
    $safe      = ($p.Name -replace '[\\/:*?"<>|]', '_')
    $lnkPath   = Join-Path $desktop ("Claude — $safe.lnk")
    New-LaunchShortcut $lnkPath $p.Name
    Show-Msg "已在桌面创建「Claude — $($p.Name)」，双击即可直接启动这个账号。" '完成'
})

$btnAutoStart.Add_Click({
    $cur = Test-AutoStart
    Set-AutoStart (-not $cur)
    $btnAutoStart.Text = if (-not $cur) { '✓ 开机自启' } else { '开机自启' }
})

$btnTray.Add_Click({
    $cfg.MinimizeToTray = -not $cfg.MinimizeToTray
    Save-Config $cfg
    $btnTray.Text = if ($cfg.MinimizeToTray) { '✓ 最小化进托盘' } else { '最小化进托盘: 关' }
    if ((-not $cfg.MinimizeToTray) -and (-not $form.Visible)) { $form.Show(); $form.WindowState = 'Normal' }
})

$btnThreshold.Add_Click({
    $in = [Microsoft.VisualBasic.Interaction]::InputBox(
        "「执行中」判定阈值（单位：核）。`n例：0.25 = 占用约 1/4 个核即视为执行中。`n建议 0.1 ~ 1.0。",
        '忙闲阈值', [string]$cfg.BusyCoreThreshold)
    if (-not $in) { return }
    $v = 0.0
    if ([double]::TryParse($in.Trim(), [ref]$v) -and $v -gt 0) {
        $cfg.BusyCoreThreshold = $v
        Save-Config $cfg
        Refresh-List
    } else {
        Show-Msg '请输入大于 0 的数字（如 0.25）。'
    }
})

$btnRefresh.Add_Click({ Refresh-List })

$btnSetPath.Add_Click({
    $f = Prompt-ForClaudeExe
    if ($f) { $cfg.ClaudeExe = $f; Save-Config $cfg; Refresh-List }
})

$list.Add_DoubleClick({ $btnLaunch.PerformClick() })

# 最小化到托盘
$form.Add_Resize({ if (($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) -and $cfg.MinimizeToTray) { $form.Hide() } })

# 退出时清理托盘 + 释放互斥锁
$form.Add_FormClosing({
    $tray.Visible = $false
    $tray.Dispose()
})

# 首次打开：询问是否在桌面创建管理器快捷方式 + 初始化按钮状态
$form.Add_Shown({
    $btnAutoStart.Text = if (Test-AutoStart) { '✓ 开机自启' } else { '开机自启' }
    $btnTray.Text = if ($cfg.MinimizeToTray) { '✓ 最小化进托盘' } else { '最小化进托盘: 关' }
    # 已通过安装包安装（存在 launch.vbs）时，安装程序已建好快捷方式，跳过此提示
    if ((-not $cfg.ManagerShortcutOffered) -and $script:ScriptPath -and -not ($script:LauncherVbs -and (Test-Path $script:LauncherVbs))) {
        $cfg.ManagerShortcutOffered = $true
        Save-Config $cfg
        $r = [System.Windows.Forms.MessageBox]::Show(
              "要在桌面创建「Claude Profile Manager」快捷方式吗？`n`n以后直接从桌面打开管理器，不用再找那个 .bat。",
              '创建快捷方式', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($r -eq [System.Windows.Forms.DialogResult]::Yes) {
            $desktop = [Environment]::GetFolderPath('Desktop')
            try {
                New-LaunchShortcut (Join-Path $desktop 'Claude Profile Manager.lnk') $null
                Show-Msg '已在桌面创建「Claude Profile Manager」。' '完成'
            } catch {
                Show-Msg ('创建快捷方式失败：' + $_.Exception.Message)
            }
        }
    }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 3000
$timer.Add_Tick({ if ($form.Visible) { Refresh-List } })   # 进托盘隐藏时停刷，省开销
$timer.Start()

Refresh-List
# 若通过账号快捷方式但该号还没首登而落到界面，预选中它
if ($LaunchProfile) {
    foreach ($it in $list.Items) { if ($it.Tag.Name -eq $LaunchProfile) { $it.Selected = $true; $it.EnsureVisible(); break } }
}

[System.Windows.Forms.Application]::Run($form)

$timer.Stop()
if ($script:UiMutex) {
    try { $script:UiMutex.ReleaseMutex() } catch { }
    $script:UiMutex.Dispose()
}
