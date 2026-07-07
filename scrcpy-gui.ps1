Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = "SilentlyContinue"

$BaseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$AdbPath = Join-Path $BaseDir "adb.exe"
$ScrcpyPath = Join-Path $BaseDir "scrcpy.exe"

if (-not ("ScrcpyGui.NativeMethods" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace ScrcpyGui {
    public struct POINT {
        public int X;
        public int Y;
    }

    public static class NativeMethods {
        [DllImport("user32.dll")]
        public static extern bool GetCursorPos(out POINT point);

        [DllImport("user32.dll")]
        public static extern IntPtr WindowFromPoint(POINT point);

        [DllImport("user32.dll")]
        public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);

        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);

        [DllImport("user32.dll")]
        public static extern IntPtr GetKeyboardLayout(uint threadId);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr LoadKeyboardLayout(string layoutId, uint flags);

        [DllImport("user32.dll")]
        public static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    }
}
"@
}

$script:EnglishKeyboardLayout = [ScrcpyGui.NativeMethods]::LoadKeyboardLayout("00000409", 1)
$script:MouseWasInScrcpy = $false
$script:InputRestoreLayout = [IntPtr]::Zero
$script:InputRestoreWindow = [IntPtr]::Zero
$script:LastComputerWindow = [IntPtr]::Zero
$script:LastComputerLayout = [IntPtr]::Zero

function Join-ProcessArguments {
    param([string[]]$Arguments)

    $escaped = @()
    foreach ($arg in $Arguments) {
        if ($arg -match '[\s"]') {
            $escaped += '"' + ($arg -replace '"', '\"') + '"'
        } else {
            $escaped += $arg
        }
    }

    return ($escaped -join " ")
}

function Invoke-Adb {
    param([string[]]$Arguments)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $AdbPath
    $psi.WorkingDirectory = $BaseDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.Arguments = Join-ProcessArguments $Arguments

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    [void]$process.Start()
    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()

    return (($stdout + "`r`n" + $stderr).Trim())
}

function Start-Scrcpy {
    param([string[]]$Arguments)

    $serial = ""
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        if ($Arguments[$i] -eq "-s" -and ($i + 1) -lt $Arguments.Count) {
            $serial = $Arguments[$i + 1]
            break
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($serial)) {
        Close-ScrcpyBySerial $serial
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ScrcpyPath
    $psi.WorkingDirectory = $BaseDir
    $psi.UseShellExecute = $true
    $psi.Arguments = Join-ProcessArguments $Arguments

    [void][System.Diagnostics.Process]::Start($psi)
}

function Close-ScrcpyBySerial {
    param([string]$Serial)

    $closed = 0
    $escapedSerial = [regex]::Escape($Serial)
    foreach ($process in (Get-CimInstance Win32_Process -Filter "name='scrcpy.exe'")) {
        if ($process.CommandLine -match "(^|\s)-s\s+`"?$escapedSerial`"?(\s|$)") {
            try {
                Stop-Process -Id $process.ProcessId -Force
                $closed++
            } catch {}
        }
    }

    if ($closed -gt 0) {
        Add-Log "已关闭同设备旧窗口：$Serial，共 $closed 个。"
        Start-Sleep -Milliseconds 400
    }
}

function Get-AdbDevices {
    $output = Invoke-Adb @("devices", "-l")
    $devices = @()

    foreach ($line in ($output -split "`r?`n")) {
        if ($line -match "^(\S+)\s+(device|offline|unauthorized)\s*(.*)$") {
            $serial = $matches[1]
            $devices += [PSCustomObject]@{
                Serial = $serial
                State = $matches[2]
                Detail = $matches[3]
                IsWireless = $serial.Contains(":")
            }
        }
    }

    return $devices
}

function Clear-OfflineWirelessDevices {
    param($Devices)

    foreach ($device in $Devices) {
        if ($device.IsWireless -and $device.State -eq "offline") {
            [void](Invoke-Adb @("disconnect", $device.Serial))
        }
    }
}

function Get-VisibleDevices {
    param($Devices)

    return @($Devices | Where-Object {
        $_.State -eq "device" -or (-not $_.IsWireless -and $_.State -eq "unauthorized")
    })
}

function Get-UsbDevice {
    param($Devices)
    return @($Devices | Where-Object { $_.State -eq "device" -and -not $_.IsWireless } | Select-Object -First 1)[0]
}

function Get-WirelessDevice {
    param($Devices)
    return @($Devices | Where-Object { $_.State -eq "device" -and $_.IsWireless } | Select-Object -First 1)[0]
}

function Get-SelectedDevice {
    if ($lstDevices.SelectedIndex -lt 0 -or $lstDevices.SelectedIndex -ge $script:Devices.Count) {
        return $null
    }

    return $script:Devices[$lstDevices.SelectedIndex]
}

function Get-SelectedUsbDevice {
    $selected = Get-SelectedDevice
    if ($selected -and $selected.State -eq "device" -and -not $selected.IsWireless) {
        return $selected
    }

    return Get-UsbDevice $script:Devices
}

function Get-SelectedWirelessDevice {
    $selected = Get-SelectedDevice
    if ($selected -and $selected.State -eq "device" -and $selected.IsWireless) {
        return $selected
    }

    return Get-WirelessDevice $script:Devices
}

function Add-DeviceSummaryLog {
    param($Devices)

    if (-not $Devices -or $Devices.Count -eq 0) {
        Add-Log "adb devices 未发现任何设备。"
        return
    }

    foreach ($device in $Devices) {
        $kind = if ($device.IsWireless) { "无线" } else { "USB" }
        Add-Log "$kind | $($device.State) | $($device.Serial)"
    }
}

function Get-PhoneWifiIp {
    param([string]$Serial)

    if ([string]::IsNullOrWhiteSpace($Serial)) {
        $route = Invoke-Adb @("shell", "ip", "route")
    } else {
        $route = Invoke-Adb @("-s", $Serial, "shell", "ip", "route")
    }

    foreach ($line in ($route -split "`r?`n")) {
        if ($line -match "dev\s+wlan0\s+.*\bsrc\s+(\d{1,3}(\.\d{1,3}){3})") {
            return $matches[1]
        }
    }

    if ([string]::IsNullOrWhiteSpace($Serial)) {
        $addr = Invoke-Adb @("shell", "ip", "-4", "addr", "show", "wlan0")
    } else {
        $addr = Invoke-Adb @("-s", $Serial, "shell", "ip", "-4", "addr", "show", "wlan0")
    }

    if ($addr -match "inet\s+(\d{1,3}(\.\d{1,3}){3})/") {
        return $matches[1]
    }

    return ""
}

function Add-Log {
    param([string]$Message)
    $time = Get-Date -Format "HH:mm:ss"
    $txtLog.AppendText("[$time] $Message`r`n")
    $txtLog.SelectionStart = $txtLog.TextLength
    $txtLog.ScrollToCaret()
}

function Show-ControlHelp {
    $message = @"
如果画面能显示，但鼠标点击/键盘输入无效：

1. 小米 / Redmi / HyperOS / MIUI 设备需要打开：
   开发者选项 -> USB 调试（安全设置）

2. 打开后重启手机，再重新连接 scrcpy。

3. 普通 USB 调试只允许 ADB 连接，不一定允许 scrcpy 注入触摸事件。

常见报错：
Injecting input events requires INJECT_EVENTS permission
"@

    [System.Windows.Forms.MessageBox]::Show(
        $message,
        "控制失败说明",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information
    ) | Out-Null
}

function Open-HardKeyboardSettings {
    Refresh-Status
    $device = Get-SelectedDevice
    if (-not $device -or $device.State -ne "device") {
        Add-Log "请先连接并选中一台在线设备。"
        return
    }

    $output = Invoke-Adb @("-s", $device.Serial, "shell", "am", "start", "-a", "android.settings.HARD_KEYBOARD_SETTINGS")
    if ($output) { Add-Log $output }
    Add-Log "已请求打开手机物理键盘设置：$($device.Serial)"
}

function ConvertTo-AdbInputText {
    param([string]$Text)

    $builder = New-Object System.Text.StringBuilder
    foreach ($char in $Text.ToCharArray()) {
        $value = [int][char]$char
        if ($char -eq " ") {
            [void]$builder.Append("%s")
        } elseif (($value -ge 48 -and $value -le 57) -or ($value -ge 65 -and $value -le 90) -or ($value -ge 97 -and $value -le 122) -or $char -eq "." -or $char -eq "_" -or $char -eq "-") {
            [void]$builder.Append($char)
        } else {
            [void]$builder.Append("\")
            [void]$builder.Append($char)
        }
    }

    return $builder.ToString()
}

function Send-LockPassword {
    $password = $txtPin.Text
    if ([string]::IsNullOrEmpty($password)) {
        Add-Log "请先输入锁屏密码。"
        return
    }

    $adbText = ConvertTo-AdbInputText $password

    Refresh-Status
    $device = Get-SelectedDevice
    if (-not $device -or $device.State -ne "device") {
        Add-Log "请先连接并选中一台在线设备。"
        return
    }

    Add-Log "向设备输入锁屏密码：$($device.Serial)"
    $output = Invoke-Adb @("-s", $device.Serial, "shell", "input", "text", $adbText)
    if ($output) { Add-Log $output }

    $output = Invoke-Adb @("-s", $device.Serial, "shell", "input", "keyevent", "66")
    if ($output) { Add-Log $output }

    $txtPin.Clear()
    Add-Log "已发送锁屏密码并按 Enter。"
}

function Get-WindowUnderCursor {
    $point = New-Object ScrcpyGui.POINT
    if (-not [ScrcpyGui.NativeMethods]::GetCursorPos([ref]$point)) {
        return [IntPtr]::Zero
    }

    $childWindow = [ScrcpyGui.NativeMethods]::WindowFromPoint($point)
    if ($childWindow -eq [IntPtr]::Zero) {
        return [IntPtr]::Zero
    }

    return [ScrcpyGui.NativeMethods]::GetAncestor($childWindow, 2)
}

function Test-ScrcpyWindow {
    param([IntPtr]$Window)

    if ($Window -eq [IntPtr]::Zero) { return $false }

    [uint32]$processId = 0
    [void][ScrcpyGui.NativeMethods]::GetWindowThreadProcessId($Window, [ref]$processId)
    if ($processId -le 0) { return $false }

    try {
        $process = Get-Process -Id $processId -ErrorAction Stop
        return ($process.ProcessName -eq "scrcpy")
    } catch {
        return $false
    }
}

function Get-WindowKeyboardLayout {
    param([IntPtr]$Window)

    if ($Window -eq [IntPtr]::Zero) { return [IntPtr]::Zero }

    [uint32]$processId = 0
    $threadId = [ScrcpyGui.NativeMethods]::GetWindowThreadProcessId($Window, [ref]$processId)
    if ($threadId -eq 0) { return [IntPtr]::Zero }

    return [ScrcpyGui.NativeMethods]::GetKeyboardLayout($threadId)
}

function Request-WindowKeyboardLayout {
    param(
        [IntPtr]$Window,
        [IntPtr]$Layout
    )

    if ($Window -eq [IntPtr]::Zero -or $Layout -eq [IntPtr]::Zero) { return }
    [void][ScrcpyGui.NativeMethods]::PostMessage($Window, 0x0050, [IntPtr]::Zero, $Layout)
}

function Update-MouseInputLanguage {
    if (-not $chkMouseEnglishInput.Checked) { return }
    if ($script:EnglishKeyboardLayout -eq [IntPtr]::Zero) { return }

    $window = Get-WindowUnderCursor
    $isInScrcpy = Test-ScrcpyWindow $window

    if ($isInScrcpy -and -not $script:MouseWasInScrcpy) {
        $script:InputRestoreWindow = $window
        if ($script:LastComputerLayout -ne [IntPtr]::Zero) {
            $script:InputRestoreLayout = $script:LastComputerLayout
        } else {
            $script:InputRestoreLayout = Get-WindowKeyboardLayout $window
        }
        Request-WindowKeyboardLayout $window $script:EnglishKeyboardLayout
        $script:MouseWasInScrcpy = $true
        return
    }

    if (-not $isInScrcpy -and $script:MouseWasInScrcpy) {
        Request-WindowKeyboardLayout $script:InputRestoreWindow $script:InputRestoreLayout
        Request-WindowKeyboardLayout $window $script:InputRestoreLayout
        $script:MouseWasInScrcpy = $false
        $script:InputRestoreWindow = [IntPtr]::Zero
        $script:InputRestoreLayout = [IntPtr]::Zero
        return
    }

    if (-not $isInScrcpy -and $window -ne [IntPtr]::Zero) {
        $layout = Get-WindowKeyboardLayout $window
        if ($layout -ne [IntPtr]::Zero) {
            $script:LastComputerWindow = $window
            $script:LastComputerLayout = $layout
        }
    }
}

function Get-ScrcpyArgs {
    param([string]$Serial)

    $args = @()
    if (-not [string]::IsNullOrWhiteSpace($Serial)) {
        $args += @("-s", $Serial)
    }

    if ($chkSmoothMode.Checked) {
        $args += "--display-id=0"
    }

    $maxSize = [string]$cmbSize.SelectedItem
    if ($maxSize -and $maxSize -ne "原始") {
        $args += "--max-size=$maxSize"
    }

    $bitrate = [string]$cmbBitrate.SelectedItem
    if ($bitrate) {
        $args += "--video-bit-rate=$bitrate"
    }

    $fps = [string]$cmbFps.SelectedItem
    if ($fps -and $fps -ne "不限") {
        $args += "--max-fps=$fps"
    }

    if ($chkNoAudio.Checked) { $args += "--no-audio" }
    if ($chkTurnOff.Checked) { $args += "--turn-screen-off" }
    if ($chkUhidControl.Checked) { $args += "--keyboard=uhid" }
    if ($chkAlwaysTop.Checked) { $args += "--always-on-top" }
    if ($chkShowTouches.Checked) { $args += "--show-touches" }
    if ($chkStayAwake.Checked) { $args += "--stay-awake" }

    return $args
}

function Refresh-Status {
    $oldSerial = $null
    if ($script:Devices -and $lstDevices.SelectedIndex -ge 0 -and $lstDevices.SelectedIndex -lt $script:Devices.Count) {
        $oldSerial = $script:Devices[$lstDevices.SelectedIndex].Serial
    }

    $rawDevices = @(Get-AdbDevices)
    Clear-OfflineWirelessDevices $rawDevices
    $script:Devices = @(Get-VisibleDevices @(Get-AdbDevices))
    $usb = Get-UsbDevice $script:Devices
    $wireless = Get-WirelessDevice $script:Devices

    $lstDevices.Items.Clear()
    $selectedIndex = -1
    foreach ($device in $script:Devices) {
        $kind = if ($device.IsWireless) { "无线" } else { "USB" }
        [void]$lstDevices.Items.Add("$kind | $($device.State) | $($device.Serial)")
        if ($oldSerial -and $device.Serial -eq $oldSerial) {
            $selectedIndex = $lstDevices.Items.Count - 1
        }
    }

    if ($lstDevices.Items.Count -gt 0) {
        if ($selectedIndex -lt 0) { $selectedIndex = 0 }
        $lstDevices.SelectedIndex = $selectedIndex
    }

    if ($wireless -and $usb) {
        $lblMode.Text = "当前模式：USB + 无线"
        $lblMode.ForeColor = [System.Drawing.Color]::DarkOrange
        $txtIp.Text = ($wireless.Serial -split ":")[0]
    } elseif ($wireless) {
        $lblMode.Text = "当前模式：无线 ADB"
        $lblMode.ForeColor = [System.Drawing.Color]::ForestGreen
        $txtIp.Text = ($wireless.Serial -split ":")[0]
    } elseif ($usb) {
        $lblMode.Text = "当前模式：USB ADB"
        $lblMode.ForeColor = [System.Drawing.Color]::RoyalBlue
    } else {
        $lblMode.Text = "当前模式：未连接"
        $lblMode.ForeColor = [System.Drawing.Color]::Firebrick
    }

    $lblDeviceCount.Text = "设备数：$($script:Devices.Count)"
}

function Enable-Wireless {
    $devices = @(Get-AdbDevices)
    $script:Devices = $devices
    $usb = Get-SelectedUsbDevice

    if (-not $usb) {
        Add-Log "没有发现 USB 设备，无法自动开启无线 ADB。"
        Add-DeviceSummaryLog $devices
        return $false
    }

    $ip = Get-PhoneWifiIp $usb.Serial
    if ([string]::IsNullOrWhiteSpace($ip)) {
        Add-Log "没有获取到手机 wlan0 IP。"
        return $false
    }

    $txtIp.Text = $ip
    $port = $txtPort.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($port)) { $port = "5555" }

    Add-Log "手机 IP：$ip"
    Add-Log "开启 TCP/IP ADB：$port"
    Add-Log (Invoke-Adb @("-s", $usb.Serial, "tcpip", $port))
    Start-Sleep -Seconds 2

    Add-Log "连接：${ip}:$port"
    Add-Log (Invoke-Adb @("connect", "${ip}:$port"))
    Refresh-Status
    return $true
}

[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = "scrcpy 可视化控制台"
$form.StartPosition = "CenterScreen"
$form.Size = New-Object System.Drawing.Size(760, 700)
$form.MinimumSize = New-Object System.Drawing.Size(720, 650)
$form.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9)

$lblMode = New-Object System.Windows.Forms.Label
$lblMode.Location = New-Object System.Drawing.Point(18, 16)
$lblMode.Size = New-Object System.Drawing.Size(310, 28)
$lblMode.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 12, [System.Drawing.FontStyle]::Bold)
$lblMode.Text = "当前模式：读取中"
$form.Controls.Add($lblMode)

$lblDeviceCount = New-Object System.Windows.Forms.Label
$lblDeviceCount.Location = New-Object System.Drawing.Point(340, 20)
$lblDeviceCount.Size = New-Object System.Drawing.Size(130, 22)
$lblDeviceCount.Text = "设备数：0"
$form.Controls.Add($lblDeviceCount)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Location = New-Object System.Drawing.Point(615, 14)
$btnRefresh.Size = New-Object System.Drawing.Size(110, 30)
$btnRefresh.Text = "刷新"
$form.Controls.Add($btnRefresh)

$btnControlHelp = New-Object System.Windows.Forms.Button
$btnControlHelp.Location = New-Object System.Drawing.Point(500, 14)
$btnControlHelp.Size = New-Object System.Drawing.Size(105, 30)
$btnControlHelp.Text = "控制失败？"
$form.Controls.Add($btnControlHelp)

$lstDevices = New-Object System.Windows.Forms.ListBox
$lstDevices.Location = New-Object System.Drawing.Point(18, 52)
$lstDevices.Size = New-Object System.Drawing.Size(707, 74)
$form.Controls.Add($lstDevices)

$grpConn = New-Object System.Windows.Forms.GroupBox
$grpConn.Location = New-Object System.Drawing.Point(18, 138)
$grpConn.Size = New-Object System.Drawing.Size(707, 130)
$grpConn.Text = "连接"
$form.Controls.Add($grpConn)

$lblIp = New-Object System.Windows.Forms.Label
$lblIp.Location = New-Object System.Drawing.Point(16, 30)
$lblIp.Size = New-Object System.Drawing.Size(70, 24)
$lblIp.Text = "手机 IP"
$grpConn.Controls.Add($lblIp)

$txtIp = New-Object System.Windows.Forms.TextBox
$txtIp.Location = New-Object System.Drawing.Point(88, 27)
$txtIp.Size = New-Object System.Drawing.Size(150, 25)
$txtIp.Text = "192.168.124.23"
$grpConn.Controls.Add($txtIp)

$lblPort = New-Object System.Windows.Forms.Label
$lblPort.Location = New-Object System.Drawing.Point(255, 30)
$lblPort.Size = New-Object System.Drawing.Size(45, 24)
$lblPort.Text = "端口"
$grpConn.Controls.Add($lblPort)

$txtPort = New-Object System.Windows.Forms.TextBox
$txtPort.Location = New-Object System.Drawing.Point(300, 27)
$txtPort.Size = New-Object System.Drawing.Size(70, 25)
$txtPort.Text = "5555"
$grpConn.Controls.Add($txtPort)

$btnGetIp = New-Object System.Windows.Forms.Button
$btnGetIp.Location = New-Object System.Drawing.Point(390, 24)
$btnGetIp.Size = New-Object System.Drawing.Size(105, 30)
$btnGetIp.Text = "获取手机 IP"
$grpConn.Controls.Add($btnGetIp)

$btnEnableWireless = New-Object System.Windows.Forms.Button
$btnEnableWireless.Location = New-Object System.Drawing.Point(510, 24)
$btnEnableWireless.Size = New-Object System.Drawing.Size(170, 30)
$btnEnableWireless.Text = "开启无线 ADB"
$grpConn.Controls.Add($btnEnableWireless)

$btnConnect = New-Object System.Windows.Forms.Button
$btnConnect.Location = New-Object System.Drawing.Point(16, 75)
$btnConnect.Size = New-Object System.Drawing.Size(130, 34)
$btnConnect.Text = "连接无线 ADB"
$grpConn.Controls.Add($btnConnect)

$btnStartWireless = New-Object System.Windows.Forms.Button
$btnStartWireless.Location = New-Object System.Drawing.Point(160, 75)
$btnStartWireless.Size = New-Object System.Drawing.Size(160, 34)
$btnStartWireless.Text = "启动无线 scrcpy"
$grpConn.Controls.Add($btnStartWireless)

$btnOneClick = New-Object System.Windows.Forms.Button
$btnOneClick.Location = New-Object System.Drawing.Point(334, 75)
$btnOneClick.Size = New-Object System.Drawing.Size(160, 34)
$btnOneClick.Text = "一键无线启动"
$grpConn.Controls.Add($btnOneClick)

$btnStartUsb = New-Object System.Windows.Forms.Button
$btnStartUsb.Location = New-Object System.Drawing.Point(508, 75)
$btnStartUsb.Size = New-Object System.Drawing.Size(82, 34)
$btnStartUsb.Text = "USB 启动"
$grpConn.Controls.Add($btnStartUsb)

$btnStop = New-Object System.Windows.Forms.Button
$btnStop.Location = New-Object System.Drawing.Point(604, 75)
$btnStop.Size = New-Object System.Drawing.Size(76, 34)
$btnStop.Text = "关闭"
$grpConn.Controls.Add($btnStop)

$grpOptions = New-Object System.Windows.Forms.GroupBox
$grpOptions.Location = New-Object System.Drawing.Point(18, 282)
$grpOptions.Size = New-Object System.Drawing.Size(707, 112)
$grpOptions.Text = "画面参数"
$form.Controls.Add($grpOptions)

$lblSize = New-Object System.Windows.Forms.Label
$lblSize.Location = New-Object System.Drawing.Point(16, 32)
$lblSize.Size = New-Object System.Drawing.Size(70, 24)
$lblSize.Text = "分辨率"
$grpOptions.Controls.Add($lblSize)

$cmbSize = New-Object System.Windows.Forms.ComboBox
$cmbSize.Location = New-Object System.Drawing.Point(88, 29)
$cmbSize.Size = New-Object System.Drawing.Size(110, 25)
$cmbSize.DropDownStyle = "DropDownList"
[void]$cmbSize.Items.AddRange(@("原始", "1920", "1600", "1280", "1024", "800"))
$cmbSize.SelectedItem = "1280"
$grpOptions.Controls.Add($cmbSize)

$lblBitrate = New-Object System.Windows.Forms.Label
$lblBitrate.Location = New-Object System.Drawing.Point(220, 32)
$lblBitrate.Size = New-Object System.Drawing.Size(60, 24)
$lblBitrate.Text = "码率"
$grpOptions.Controls.Add($lblBitrate)

$cmbBitrate = New-Object System.Windows.Forms.ComboBox
$cmbBitrate.Location = New-Object System.Drawing.Point(280, 29)
$cmbBitrate.Size = New-Object System.Drawing.Size(100, 25)
$cmbBitrate.DropDownStyle = "DropDownList"
[void]$cmbBitrate.Items.AddRange(@("2M", "4M", "8M", "12M", "16M", "24M"))
$cmbBitrate.SelectedItem = "8M"
$grpOptions.Controls.Add($cmbBitrate)

$lblFps = New-Object System.Windows.Forms.Label
$lblFps.Location = New-Object System.Drawing.Point(405, 32)
$lblFps.Size = New-Object System.Drawing.Size(45, 24)
$lblFps.Text = "帧率"
$grpOptions.Controls.Add($lblFps)

$cmbFps = New-Object System.Windows.Forms.ComboBox
$cmbFps.Location = New-Object System.Drawing.Point(450, 29)
$cmbFps.Size = New-Object System.Drawing.Size(90, 25)
$cmbFps.DropDownStyle = "DropDownList"
[void]$cmbFps.Items.AddRange(@("不限", "30", "45", "60", "90", "120"))
$cmbFps.SelectedItem = "不限"
$grpOptions.Controls.Add($cmbFps)

$chkNoAudio = New-Object System.Windows.Forms.CheckBox
$chkNoAudio.Location = New-Object System.Drawing.Point(16, 76)
$chkNoAudio.Size = New-Object System.Drawing.Size(90, 24)
$chkNoAudio.Text = "关闭音频"
$chkNoAudio.Checked = $true
$grpOptions.Controls.Add($chkNoAudio)

$chkTurnOff = New-Object System.Windows.Forms.CheckBox
$chkTurnOff.Location = New-Object System.Drawing.Point(125, 76)
$chkTurnOff.Size = New-Object System.Drawing.Size(105, 24)
$chkTurnOff.Text = "息屏投屏"
$grpOptions.Controls.Add($chkTurnOff)

$chkAlwaysTop = New-Object System.Windows.Forms.CheckBox
$chkAlwaysTop.Location = New-Object System.Drawing.Point(245, 76)
$chkAlwaysTop.Size = New-Object System.Drawing.Size(90, 24)
$chkAlwaysTop.Text = "窗口置顶"
$grpOptions.Controls.Add($chkAlwaysTop)

$chkShowTouches = New-Object System.Windows.Forms.CheckBox
$chkShowTouches.Location = New-Object System.Drawing.Point(350, 76)
$chkShowTouches.Size = New-Object System.Drawing.Size(95, 24)
$chkShowTouches.Text = "显示触摸"
$grpOptions.Controls.Add($chkShowTouches)

$chkStayAwake = New-Object System.Windows.Forms.CheckBox
$chkStayAwake.Location = New-Object System.Drawing.Point(460, 76)
$chkStayAwake.Size = New-Object System.Drawing.Size(105, 24)
$chkStayAwake.Text = "保持亮屏"
$grpOptions.Controls.Add($chkStayAwake)

$chkSmoothMode = New-Object System.Windows.Forms.CheckBox
$chkSmoothMode.Location = New-Object System.Drawing.Point(570, 76)
$chkSmoothMode.Size = New-Object System.Drawing.Size(115, 24)
$chkSmoothMode.Text = "丝滑模式"
$grpOptions.Controls.Add($chkSmoothMode)

$grpOther = New-Object System.Windows.Forms.GroupBox
$grpOther.Location = New-Object System.Drawing.Point(18, 408)
$grpOther.Size = New-Object System.Drawing.Size(707, 92)
$grpOther.Text = "其他设置"
$form.Controls.Add($grpOther)

$chkUhidControl = New-Object System.Windows.Forms.CheckBox
$chkUhidControl.Location = New-Object System.Drawing.Point(16, 24)
$chkUhidControl.Size = New-Object System.Drawing.Size(115, 24)
$chkUhidControl.Text = "键盘兼容"
$grpOther.Controls.Add($chkUhidControl)

$chkMouseEnglishInput = New-Object System.Windows.Forms.CheckBox
$chkMouseEnglishInput.Location = New-Object System.Drawing.Point(150, 24)
$chkMouseEnglishInput.Size = New-Object System.Drawing.Size(180, 24)
$chkMouseEnglishInput.Text = "鼠标进手机切英文"
$chkMouseEnglishInput.Checked = $false
$grpOther.Controls.Add($chkMouseEnglishInput)

$btnHardKeyboardSettings = New-Object System.Windows.Forms.Button
$btnHardKeyboardSettings.Location = New-Object System.Drawing.Point(520, 20)
$btnHardKeyboardSettings.Size = New-Object System.Drawing.Size(160, 26)
$btnHardKeyboardSettings.Text = "物理键盘设置"
$grpOther.Controls.Add($btnHardKeyboardSettings)

$lblPin = New-Object System.Windows.Forms.Label
$lblPin.Location = New-Object System.Drawing.Point(16, 58)
$lblPin.Size = New-Object System.Drawing.Size(70, 24)
$lblPin.Text = "锁屏密码"
$grpOther.Controls.Add($lblPin)

$txtPin = New-Object System.Windows.Forms.TextBox
$txtPin.Location = New-Object System.Drawing.Point(88, 55)
$txtPin.Size = New-Object System.Drawing.Size(130, 25)
$txtPin.UseSystemPasswordChar = $true
$grpOther.Controls.Add($txtPin)

$btnSendPin = New-Object System.Windows.Forms.Button
$btnSendPin.Location = New-Object System.Drawing.Point(235, 53)
$btnSendPin.Size = New-Object System.Drawing.Size(105, 28)
$btnSendPin.Text = "确定"
$grpOther.Controls.Add($btnSendPin)

$grpLog = New-Object System.Windows.Forms.GroupBox
$grpLog.Location = New-Object System.Drawing.Point(18, 514)
$grpLog.Size = New-Object System.Drawing.Size(707, 135)
$grpLog.Text = "日志"
$form.Controls.Add($grpLog)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Location = New-Object System.Drawing.Point(12, 24)
$txtLog.Size = New-Object System.Drawing.Size(683, 96)
$txtLog.Multiline = $true
$txtLog.ScrollBars = "Vertical"
$txtLog.ReadOnly = $true
$txtLog.Font = New-Object System.Drawing.Font("Consolas", 9)
$grpLog.Controls.Add($txtLog)

$btnRefresh.Add_Click({
    Refresh-Status
    Add-Log "已刷新设备。"
})

$btnControlHelp.Add_Click({
    Show-ControlHelp
})

$chkSmoothMode.Add_CheckedChanged({
    if ($chkSmoothMode.Checked) {
        $cmbSize.SelectedItem = "1280"
        $cmbBitrate.SelectedItem = "12M"
        $cmbFps.SelectedItem = "60"
        $chkNoAudio.Checked = $true
        $chkTurnOff.Checked = $false
        $chkStayAwake.Checked = $true
        Add-Log "已应用丝滑模式：亮屏、1280、12M、60fps、保持亮屏。"
    }
})

$btnHardKeyboardSettings.Add_Click({
    Open-HardKeyboardSettings
})

$btnSendPin.Add_Click({
    Send-LockPassword
})

$txtPin.Add_KeyDown({
    if ($_.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
        Send-LockPassword
        $_.SuppressKeyPress = $true
    }
})

$chkMouseEnglishInput.Add_CheckedChanged({
    if ($chkMouseEnglishInput.Checked) {
        Add-Log "已开启：鼠标进入 scrcpy 窗口时切英文，离开后尝试恢复。"
    } else {
        if ($script:MouseWasInScrcpy) {
            Request-WindowKeyboardLayout $script:InputRestoreWindow $script:InputRestoreLayout
            $script:MouseWasInScrcpy = $false
            $script:InputRestoreWindow = [IntPtr]::Zero
            $script:InputRestoreLayout = [IntPtr]::Zero
        }
        Add-Log "已关闭：鼠标进手机切英文。"
    }
})

$btnGetIp.Add_Click({
    $devices = @(Get-AdbDevices)
    $script:Devices = $devices
    $selected = Get-SelectedDevice
    if ($selected -and $selected.State -eq "device" -and $selected.IsWireless) {
        $ip = ($selected.Serial -split ":")[0]
        $txtIp.Text = $ip
        Add-Log "选中无线设备 IP：$ip"
        return
    }

    $usb = Get-SelectedUsbDevice
    if (-not $usb) {
        Add-Log "请先插 USB，再获取 IP。"
        Add-DeviceSummaryLog $devices
        return
    }

    $ip = Get-PhoneWifiIp $usb.Serial
    if ($ip) {
        $txtIp.Text = $ip
        Add-Log "手机 IP：$ip"
    } else {
        Add-Log "没有获取到手机 IP。"
    }
})

$btnEnableWireless.Add_Click({
    [void](Enable-Wireless)
})

$btnConnect.Add_Click({
    $ip = $txtIp.Text.Trim()
    $port = $txtPort.Text.Trim()
    if (-not $ip) {
        Add-Log "请先填写手机 IP。"
        return
    }
    if (-not $port) { $port = "5555" }
    Add-Log (Invoke-Adb @("connect", "${ip}:$port"))
    Refresh-Status
})

$btnStartWireless.Add_Click({
    $ip = $txtIp.Text.Trim()
    $port = $txtPort.Text.Trim()
    $wireless = Get-SelectedWirelessDevice
    if ($wireless) {
        $parts = $wireless.Serial -split ":"
        $ip = $parts[0]
        if ($parts.Count -gt 1) { $port = $parts[1] }
        $txtIp.Text = $ip
        $txtPort.Text = $port
    }

    if (-not $ip) {
        Add-Log "请先填写手机 IP。"
        return
    }
    if (-not $port) { $port = "5555" }
    $serial = "${ip}:$port"
    Add-Log "启动无线 scrcpy：$serial"
    Start-Scrcpy (Get-ScrcpyArgs $serial)
})

$btnOneClick.Add_Click({
    $devices = @(Get-AdbDevices)
    $script:Devices = $devices
    $selected = Get-SelectedDevice

    if ($selected -and $selected.State -eq "device" -and $selected.IsWireless) {
        $parts = $selected.Serial -split ":"
        $txtIp.Text = $parts[0]
        if ($parts.Count -gt 1) { $txtPort.Text = $parts[1] }

        Add-Log "选中无线设备，直接启动：$($selected.Serial)"
        Start-Scrcpy (Get-ScrcpyArgs $selected.Serial)
        return
    }

    $enabled = Enable-Wireless
    if (-not $enabled) {
        Add-Log "一键无线启动需要选中无线设备，或插 USB 后选中 USB 设备。"
        return
    }

    $ip = $txtIp.Text.Trim()
    $port = $txtPort.Text.Trim()
    if (-not $port) { $port = "5555" }
    $serial = "${ip}:$port"
    Add-Log "启动无线 scrcpy：$serial"
    Start-Scrcpy (Get-ScrcpyArgs $serial)
})

$btnStartUsb.Add_Click({
    $devices = @(Get-AdbDevices)
    $script:Devices = $devices
    $usb = Get-SelectedUsbDevice
    if (-not $usb) {
        Add-Log "没有发现 USB 设备。"
        Add-DeviceSummaryLog $devices
        return
    }
    Add-Log "启动 USB scrcpy：$($usb.Serial)"
    Start-Scrcpy (Get-ScrcpyArgs $usb.Serial)
})

$btnStop.Add_Click({
    $closed = 0
    foreach ($p in (Get-Process scrcpy -ErrorAction SilentlyContinue)) {
        try {
            $p.CloseMainWindow() | Out-Null
            Start-Sleep -Milliseconds 300
            if (-not $p.HasExited) { $p.Kill() }
            $closed++
        } catch {}
    }
    Add-Log "已关闭 scrcpy 进程：$closed"
    Refresh-Status
})

$lstDevices.Add_SelectedIndexChanged({
    $device = Get-SelectedDevice
    if ($device -and $device.IsWireless) {
        $parts = $device.Serial -split ":"
        $txtIp.Text = $parts[0]
        if ($parts.Count -gt 1) { $txtPort.Text = $parts[1] }
    }
})

$form.Add_Shown({
    Refresh-Status
    Add-Log "就绪。"
    Add-Log "画面能显示但不能控制时，点右上角 '控制失败？' 按钮。"
})

$mouseImeTimer = New-Object System.Windows.Forms.Timer
$mouseImeTimer.Interval = 250
$mouseImeTimer.Add_Tick({
    Update-MouseInputLanguage
})
$mouseImeTimer.Start()

[void][System.Windows.Forms.Application]::Run($form)
