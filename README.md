# Universal Toolbox

全机型通用极客控充与系统工具箱，适用于 Magisk / KernelSU / APatch。

## 功能

- 多厂商声明式控充：`input_suspend`、`batt_slate_mode`、`store_mode`、`charge_disable`、`bypass_charging_enable`、`mmi_charging_enable` 等节点自动探测。
- 定时睡眠慢充、三档阶梯温控、恒温目标、前台游戏停充、手动旁路。
- 电池健康、充电电流/功率、CPU/GPU 与内存信息透视。
- 刷新率、动画、DNS、Doze、日志、workqueue、Wi-Fi 休眠、TCP/I-O 等可逆调优，带原值快照。
- 默认零侵入；停充/限流写入失败会回滚配置并报错。
- 卸载时保留恢复记录；还原失败不会静默删除快照。

## 安装

1. 在 Magisk / KernelSU / APatch 中刷入发布页的 zip。
2. 重启手机（模块守护和 WebUI 在开机阶段挂载）。
3. 在 Root 管理器中打开模块 WebUI。

## 注意

- 不要与其它会写充电节点的模块（例如 K50U-Toolbox）同时启用，避免争抢 `input_suspend`。
- 厂商/第三方已经开启的“保护电池/充电上限”不会被模块认领或清除；需要时请自行关闭。
- 控充与系统调优涉及内核节点，刷机前请确认机型可回退。

## 更新

模块通过 `update.json` 检查更新：

- `update.json`：https://raw.githubusercontent.com/r3379722985-arch/Universal-Toolbox/main/update.json
- 更新日志：https://raw.githubusercontent.com/r3379722985-arch/Universal-Toolbox/main/CHANGELOG.md

## 发布

- v1.0.12：https://github.com/r3379722985-arch/Universal-Toolbox/releases/tag/v1.0.12
