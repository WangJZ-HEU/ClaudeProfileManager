# Changelog

本项目遵循[语义化版本（SemVer）](https://semver.org/lang/zh-CN/)。
发布安装包见 [Releases](../../releases)。

## [Unreleased]

## [1.1.0] - 2026-06-24
### Added
- 「忙闲阈值」与「最小化进托盘」可配置，写入 `config.json`。
- 自绘应用图标 `cpm.ico`（叠放窗口卡片），由 `tools/make-icon.ps1` 生成。
- Inno Setup 安装包：per-user 安装、开始菜单/桌面快捷方式、卸载项；卸载时清理开机自启残留。
- 无黑窗启动：快捷方式与开机自启经 `wscript.exe` + `launch.vbs`。
- GitHub Actions：打 `v*` tag 自动编译并发布安装包到 Release。

### Changed
- 启动已在运行的号改为切到前台，不再重复起实例。

### Fixed
- 启动时一闪而过的黑色控制台窗口。

## [1.0.0] - 2026-06-24
### Added
- 多 Profile 隔离启动（`--user-data-dir`），登录/记忆/存储/MCP 完全隔离，可同屏并行。
- 首次登录硬锁，杜绝 `claude://` 登录令牌发错窗口。
- 本地进程状态监控（CPU/内存/运行时长，执行中/空闲）。
- 配置原子写入 + 备份恢复；关闭实例优雅退出，避免数据目录损坏。
