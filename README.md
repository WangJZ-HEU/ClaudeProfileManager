# Claude Profile Manager

在一台 Windows 上**同屏并行**跑多个相互隔离的 Claude Desktop 账号。每个 Profile 使用独立的
`--user-data-dir`，登录 / 记忆 / 本地存储 / MCP 配置完全隔离；**登录只需一次**，关掉再开自动恢复。

适用于 Anthropic 明确允许的 personal + work 多账号隔离场景。

## 功能特性

- 多 Profile 一键启动，登录/记忆/存储互不干扰，可同屏并行。
- **首次登录硬锁**：杜绝 `claude://` 登录令牌发错窗口（两个窗口变成同一个号、双倍掉额度）。
- 本地进程状态：CPU / 内存 / 运行时长，判断「执行中 / 空闲」（仅读本地进程，不碰额度接口）。
- 每号颜色标签、系统托盘快速启动、开机自启，均**无黑窗启动**。
- 数据安全：配置原子写入 + 备份恢复，关闭实例优雅退出避免数据目录损坏。

## 下载安装

到 [Releases](../../releases) 下载最新的 `ClaudeProfileManager-Setup.exe`，双击安装即可
（per-user 安装，无需管理员；装完程序与下载目录无关）。

> 自制安装包未做代码签名，首次运行 SmartScreen 会提示「未知发布者」，点「更多信息 → 仍要运行」。

## 使用

1. 从开始菜单/桌面打开 **Claude Profile Manager**。
2. 首次预置 `Work` / `Personal` 两个号。选中 → 「启动」→ **一个一个登**（首登有硬锁保护）。
3. 之后两个号可一直并行；下次直接打开即可，**不用重新登录**。

> ⚠ 不要点 Claude **自带的桌面图标**启动——那是「默认环境」，不带 `--user-data-dir`，
> 不是这里管理的账号。始终从本管理器或它生成的「账号快捷方式」启动。

### 可配置项

- **忙闲阈值**：「忙闲阈值…」按钮，单位「核」（默认 `0.25`）。核多/任务轻可调小。
- **最小化进托盘**：「最小化进托盘」按钮开/关。

两项写入 `%APPDATA%\ClaudeProfileManager\config.json`，重启后保留。

## 从源码构建

需要 [Inno Setup 6](https://jrsoftware.org/isdl.php)（`winget install JRSoftware.InnoSetup`）。

```powershell
# 仓库根目录下
& "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe" "installer\ClaudeProfileManager.iss"
# 产物：dist\ClaudeProfileManager-Setup.exe
```

或用 GUI：双击 `installer\ClaudeProfileManager.iss` → Build → Compile（F9）。

**自动发布**：`.github/workflows/build.yml` 已配置——打 `v*` 标签即自动在 Windows runner 上
编译并把安装包发布到 Releases：

```bash
git tag v1.2.0 && git push --tags
```

修改图标：编辑 `tools/make-icon.ps1` 后运行它，会重新生成 `assets/cpm.ico`。

## 项目结构

```
.
├─ src/         主程序 ClaudeProfileManager.ps1 · launch.vbs（无窗启动器）· 启动管理器.bat
├─ installer/   ClaudeProfileManager.iss（Inno Setup 安装脚本）
├─ assets/      cpm.ico（应用图标）
├─ tools/       make-icon.ps1（图标生成器）
├─ .github/workflows/build.yml   打 tag 自动构建+发布
├─ dist/        编译产物（已 gitignore，不入库）
├─ README.md · CHANGELOG.md · LICENSE
```

## ⚠ 编码要求

`*.ps1` 与 `*.iss` **必须以「UTF-8 with BOM」保存**，否则 Windows PowerShell 5.1 / Inno Setup
读中文会乱码。仓库内文件已带 BOM；用编辑器改后另存请保留 BOM（或用 PowerShell 7+）。

## 合规边界

仅启动官方 `Claude.exe` + 独立数据目录；只读取本地进程信息。**不**复制 / 同步 / 注入任何
token，**不**调用任何账号接口，**不**抓取额度，**不**做反检测。额度请看每个实例自带的
Account & Usage 面板。

## License

[MIT](LICENSE)
