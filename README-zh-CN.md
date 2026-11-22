# LensLock

[English](README.md) | [日本語](README-ja.md)

为运行 custom firmware 的多摄 iPhone 系统相机（`com.apple.camera`）锁定物理镜头，无设置页、开箱即用。

使用 [Apelin](https://github.com/owngoal-dev/Apelin) 构建，同时提供 **rootless**（`arm64`、`arm64e`）与 **roothide**（`arm64e`）安装包。

## 功能

- **镜头锁定（默认开启）**：每次冷启动、退后台或从锁屏进入相机均自动恢复锁定。锁定时严格按倍率选择物理镜头（`0.5x` 超广角、`1x–2.99x` 主摄、`≥3x` 光学长焦），不受暗光或近距影响，录像期间同样生效；从解锁切回锁定时若 `3x` 处于主摄裁切会立即切回真长焦。
- **永久关闭自动微距**：即便解锁恢复系统自动切换，超广角自动微距依然保持关闭，微距小花按钮彻底移除。
- **倍率条上推切换**：在倍率条向上推动即可切换「镜头已锁定」与「自动切换镜头」（带阻尼位移、锁图标过渡、轻触觉反馈与顶部胶囊提示）；倍率转盘仅由左右横滑与原地长按触发，互不冲突。
- **最近对焦失焦提示**：当当前镜头停在最近对焦极限时，复用系统顶部黄色胶囊提示「过近，可能失焦」；手动 AE/AF 锁定时优先显示系统锁定徽章，录像期间自动抑制。

## 要求

| | |
| --- | --- |
| iOS | 16.0+（SF Symbol 图标过渡需 iOS 17+） |
| 设备 | 支持虚拟多摄切换的 iPhone 机型 |
| custom firmware | rootless 或 roothide，需 `mobilesubstrate`（ElleKit） |
| 已验证 | iPhone16,1（iPhone 15 Pro）/ iOS 17.3.1 / roothide |

## 安装

按引导类型从 [Releases](https://github.com/owngoal-dev/LensLock/releases) 或 OwnGoal 软件源 `https://apt.owngoal.dev/` 安装对应 `.deb`（rootless 为 `iphoneos-arm64`，roothide 为 `iphoneos-arm64e`）。无需 respring，重开相机即生效。

## 许可

MIT 许可，见 [LICENSE](LICENSE)。
