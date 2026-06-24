; ============================================================
;  Claude Profile Manager —— Inno Setup 安装包脚本
;  生成 setup.exe：装到固定位置、建开始菜单/桌面快捷方式、
;  在「添加/删除程序」登记卸载项；卸载时清理开机自启残留。
;  per-user 安装（无需管理员）。账号数据(登录/记忆)在 LOCALAPPDATA，
;  安装/卸载都不会动它们。
;
;  启动方式：快捷方式走 wscript.exe + launch.vbs（无控制台 → 不闪黑窗）。
;  图标：使用随包的 cpm.ico（由 make-icon.ps1 生成）。
;
;  编译：在仓库根目录右键本文件「Compile」，或命令行
;        "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" installer\ClaudeProfileManager.iss
;  产物：dist\ClaudeProfileManager-Setup.exe（仓库根目录下）
; ============================================================

#define AppName "Claude Profile Manager"
#define AppVer  "1.1.0"

[Setup]
AppId={{8F3A1C2D-5B4E-4A6F-9C0D-1E2F3A4B5C6D}
AppName={#AppName}
AppVersion={#AppVer}
AppPublisher=Local User
DefaultDirName={localappdata}\Programs\ClaudeProfileManager
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=ClaudeProfileManager-Setup
Compression=lzma
SolidCompression=yes
WizardStyle=modern
SetupIconFile=..\assets\cpm.ico
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\cpm.ico

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
; 如需中文向导且你的 Inno 带有该语言文件，可改用下面这行：
; Name: "chs"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式 / Create a desktop shortcut"; GroupDescription: "Shortcuts:"

[Files]
Source: "..\src\ClaudeProfileManager.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\src\launch.vbs";               DestDir: "{app}"; Flags: ignoreversion
Source: "..\assets\cpm.ico";               DestDir: "{app}"; Flags: ignoreversion
Source: "..\README.md";                    DestDir: "{app}"; Flags: ignoreversion
Source: "..\src\启动管理器.bat";           DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\{#AppName}"; \
    Filename: "{sys}\wscript.exe"; Parameters: """{app}\launch.vbs"""; \
    WorkingDir: "{app}"; IconFilename: "{app}\cpm.ico"; \
    Comment: "在一台电脑上隔离运行多个 Claude 账号"
Name: "{group}\卸载 {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; \
    Filename: "{sys}\wscript.exe"; Parameters: """{app}\launch.vbs"""; \
    WorkingDir: "{app}"; IconFilename: "{app}\cpm.ico"; Tasks: desktopicon

[Run]
Filename: "{sys}\wscript.exe"; Parameters: """{app}\launch.vbs"""; \
    Description: "立即启动 {#AppName}"; Flags: nowait postinstall skipifsilent

[Code]
{ 卸载时清理「开机自启」残留（指向已删除脚本的 Run 值），不触碰账号数据。 }
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ClaudeProfileManager');
end;
