' Claude Profile Manager 无窗口启动器
' wscript.exe 是 GUI 子系统程序，本身不弹控制台；再用窗口样式 0 隐藏 powershell，
' 从而彻底消除启动时一闪而过的黑色窗口。
' 用法：wscript.exe launch.vbs              -> 打开管理器
'       wscript.exe launch.vbs "Work"       -> 直接启动名为 Work 的账号
Option Explicit
Dim sh, fso, dir, ps, cmd, extra
Set sh  = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
ps  = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
extra = ""
If WScript.Arguments.Count > 0 Then
  extra = " -LaunchProfile """ & WScript.Arguments(0) & """"
End If
cmd = """" & ps & """ -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File """ & dir & "\ClaudeProfileManager.ps1""" & extra
sh.Run cmd, 0, False
