#!/bin/bash
# ===== 配置区 =====
SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/MenuMonitor.app"
AGENT="$HOME/Library/LaunchAgents/com.daming.menumonitor.plist"
SERVICE="gui/$(id -u)/com.daming.menumonitor"
# ==================
set -euo pipefail
trap 'echo "安装失败，请查看上方错误。"; if [ -t 0 ]; then read -r -p "按回车关闭…"; fi' ERR
cd "$SOURCE_DIR"
mkdir -p build
printf '正在编译并检查…\n'
xcrun swiftc -Onone main.swift Dashboard.swift -o build/MenuMonitor-test -framework AppKit -framework IOKit
build/MenuMonitor-test --self-test
xcrun swiftc -O main.swift Dashboard.swift -o build/MenuMonitor -framework AppKit -framework IOKit

# 先完成编译检查再替换，防止编译失败影响正在运行的版本。
launchctl bootout "$SERVICE" 2>/dev/null || true
/usr/bin/pkill -x MenuMonitor 2>/dev/null || true
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/MenuMonitor "$APP/Contents/MacOS/MenuMonitor"
cp Info.plist "$APP/Contents/Info.plist"
cp Assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/MenuMonitor" --enable-autostart
launchctl bootstrap "gui/$(id -u)" "$AGENT"
printf '\n已安装并启动：%s\n已启用登录自动启动。\n' "$APP"
printf '点击顶部 CPU / GPU / RAM 查看详情；按住 Command 可拖动位置。\n'
if [ -t 0 ]; then read -r -p '安装完成，按回车关闭…'; fi
