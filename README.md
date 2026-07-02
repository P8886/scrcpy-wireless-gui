# scrcpy Wireless GUI

一个 Windows 上的 scrcpy 可视化控制台，用来简化 USB / 无线 ADB 启动、多设备选择和常见控制问题处理。

## 使用方式

1. 下载并解压 Windows 版 scrcpy。
2. 把本仓库里的这些文件放到 scrcpy 目录：

```text
scrcpy-gui.ps1
scrcpy-gui.bat
scrcpy-wireless.bat
scrcpy-gui-help.md
```

3. 双击 `scrcpy-gui.bat`。

## 功能

- 自动读取 ADB 设备列表。
- 支持 USB 启动和无线 ADB 启动。
- 支持多设备选择。
- 支持一键开启无线 ADB 后启动 scrcpy。
- 支持常用画面参数：分辨率、码率、帧率、关闭音频、置顶、显示触摸、保持亮屏。
- 支持小米 / HyperOS / MIUI 控制失败提示。
- 支持 UHID 兼容控制模式。
- 支持丝滑模式。
- 同一台设备重复启动时，会先关闭旧 scrcpy 窗口。

## 注意

本仓库不包含 scrcpy 官方二进制文件。请从 scrcpy 官方发布页下载：

https://github.com/Genymobile/scrcpy/releases

## 常见问题

如果画面能显示，但鼠标点击或键盘输入无效，优先查看：

```text
scrcpy-gui-help.md
```
