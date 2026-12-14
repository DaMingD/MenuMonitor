# 实时监控 (MenuMonitor)

一款专为 macOS（Apple Silicon / macOS 26 Liquid Glass）打造的极简原生菜单栏系统监控工具，零第三方依赖，纯 Swift + SwiftUI + AppKit 编写。

<p align="center">
  <img src="./Assets/preview.jpg" alt="MenuMonitor Liquid Glass 预览" width="420" />
</p>

## 核心特性

- **macOS 26 原生 Liquid Glass 界面**：基于 SwiftUI 原生 `GlassEffectContainer` 与 `.glassEffect(.regular)`，自适应系统浅色/深色模式，搭配高光折射边、滚轮数字动效与平滑 `catmullRom` 实时曲线。
- **4 档顶栏紧凑密度一键切换**：在面板底部的液态透镜分段条即可零延迟切换：
  - **紧凑（默认 · 78pt）**：2×2 紧排同时显示 CPU / GPU / 可用内存 / 温度，比传统四列省 50% 顶栏空间；
  - **极简（46pt）**：仅显示 CPU 占用 + 温度；
  - **图标（24pt）**：仅显示极简波形图标；
  - **四列（158pt）**：完整中文标签经典四列。
- **完整实时指标**：
  - CPU 占用（用户 / 系统 / 闲置）与 AppleSMC 核心传感器均温；
  - GPU 占用（渲染 / Tiler）与最近 2 分钟曲线；
  - RAM 可用估算（`free + inactive + speculative`）与完全空闲内存；
  - 程序内存 TOP 10（按 `.app` 合并统计，内置 30+ 常见 macOS 系统进程悬停中文说明）。
- **极致低耗**：面板收起时停止进程扫描与曲线重绘，支持登录后自动启动（LaunchAgent）。

## 快速安装与运行

确保已安装 Xcode Command Line Tools，在项目根目录双击或运行：

```bash
bash 安装并启动.command
```

脚本会自动完成编译、运行内置核心逻辑自检（`--self-test`）、签名打包至 `~/Applications/MenuMonitor.app` 并配置开机自启。

更多指标口径说明可参阅 [使用说明.md](./使用说明.md)。
