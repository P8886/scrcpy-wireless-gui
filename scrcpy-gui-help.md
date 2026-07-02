# scrcpy GUI 常见问题

## 画面能显示，但鼠标点击/键盘输入无效

现象：

```text
Injecting input events requires INJECT_EVENTS permission
Make sure you have enabled "USB debugging (Security Settings)"
```

原因：

小米 / Redmi / HyperOS / MIUI 设备会额外限制触摸事件注入。普通 `USB 调试` 只允许 ADB 连接，不一定允许 scrcpy 控制手机。

做法：

```text
开发者选项
-> USB 调试（安全设置）
-> 重启手机
-> 重新连接 scrcpy
```

如果已经打开仍然报错，在 GUI 勾选：

```text
兼容控制
```

它会使用：

```bat
--mouse=uhid --keyboard=uhid
```

说明：

```text
UHID 会把电脑键鼠模拟成手机上的物理键鼠，绕开 INJECT_EVENTS 权限。
鼠标被捕获后，按左 Alt / 左 Win / 右 Win 可释放鼠标。
```

如果仍不能控制，同时确认：

```text
USB 调试：开启
USB 调试（安全设置）：开启
通过 USB 安装：开启
```

## 多设备

scrcpy 支持多设备，但必须指定设备。

GUI 中先选中设备列表里的目标设备，再点击启动。命令行方式：

```bat
adb devices -l
scrcpy -s 设备序列号
```

无线设备序列号通常类似：

```text
192.168.20.97:5555
```
