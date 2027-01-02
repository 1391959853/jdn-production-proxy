# JDN 节点 Windows 版（v3.1.0）

> 3.1.0 已使用 Go 1.20.14 重建 Windows amd64 与 386 制品：
> `dist/jdn-node-3.1.0-windows-amd64.zip`、`dist/jdn-node-3.1.0-windows-386.zip`。
> 历史 3.0.3 包仍保留原名，不作为 3.1.0；真实 Windows 上的交互与组件仍需真机验证。

## 支持的系统架构

- **Windows amd64**：`jdn.exe`（桌面托盘）+ `jdn-cli.exe`（命令行）。
- **Windows 386**：`jdn.exe`（桌面托盘）+ `jdn-cli.exe`（命令行）。
- 构建使用 Go 1.20.14（`go.windows.mod`），保留 Windows 7 兼容；Go 1.21 起不再支持 Windows 7。
- 不支持 Windows arm64；不支持 Linux 386。

## 文件说明

| 文件 | 用途 |
| --- | --- |
| `jdn.exe` | 桌面程序：Win32 原生窗口 + 托盘，关闭窗口只隐藏到托盘 |
| `jdn-cli.exe` | 命令行入口：`jdn-cli.exe serve|status|version` |

`jdn.exe --background` 可直接隐藏启动到托盘。

## 运行

1. 按系统架构解压对应 zip（`amd64` 或 `386`）。
2. 双击 `jdn.exe`，或把 `jdn.exe --background` 的快捷方式放进「启动」文件夹。
3. 数据目录为 `%LOCALAPPDATA%\jdn`，日志在 `%LOCALAPPDATA%\jdn\logs\jdn.log`。
4. `jdn.exe` 与 `jdn-cli.exe serve` 不能同时运行（都会占用 8088 端口）。

## 与 Linux 版的差异

- Windows 版不提供本地配置页（`/`、`/style.css` 返回 404），配置通过桌面窗口完成。
- Windows 版不声明自升级：`/agent/upgrade` 返回 501，心跳 `upgrade_supported=false`；升级需手动替换程序并保留 `%LOCALAPPDATA%\jdn`。
- 桌面程序为单实例运行；退出前会确认，退出后节点才下线。
- 浏览器自动探测 Edge/Chrome/Chromium，OpenVPN 自动探测常见安装目录；无 Xvfb/Chromium 依赖。

## 运行限制

- Windows 版不包含 Linux 的 `jdn-boot` 版本切换监督机制。
- 真实 Windows 7/10/11 的桌面交互、托盘、单实例唤起与 Chromium/OpenVPN 组件需在真机验证。
