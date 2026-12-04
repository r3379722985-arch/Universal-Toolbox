# Universal Toolbox v2.0.0

全机型通用 ARM64 Root（KernelSU / APatch / Magisk + WebUI-X）控充引擎与零侵入系统工具箱。单包合一、零 `/system` 分区挂载、零伴侣 APK、全项原值快照可逆。

## 核心亮点

* **纯 C 静态零轮询事件驱动守护 (`utb_chgd`)**：单线程 `epoll` 融合 `PF_NETLINK` (`KOBJECT_UEVENT`) + `inotify` + `timerfd` (`CLOCK_BOOTTIME`) + `signalfd` + 抽象命名空间 `AF_UNIX` (`SO_PEERCRED` 鉴权)，未插线零轮询待机、热遥测优先走内存 UDS 并保留低频变更镜像（稳态零写入、UDS 不可达可无缝回退）、前台游戏直读 `cpuset/top-app`（零 `fork` / 零 `popen`）、无兼容二进制时 `service.sh` 无缝回退 Shell 守护。
* **整数 PI 恒温闭环控流 + 精准原厂抢权侦测**：纯整数 PI 叠加温升斜率前馈锁温，原厂温控更严时自动让行并冻结积分；逐节点核验本模块写入的停充记录，连续 3 次被外部覆写即自动告警退避，绝不死循环拔河。
* **15 路多厂商控充 + 严格单节点所有权**：覆盖高通 (`bypass_charging_enable` / `input_suspend` / `night_charging`)、联发科 (`bypass_charger` / `charging_enabled`)、自定义内核 (`/proc/bypass_charging`)、OPPO/一加 (`mmi_charging_enable`)、三星 (`batt_slate_mode` / `store_mode`)、Pixel (`charge_disable`) 及通用电池节点，外加 WebUI 可视化 `custom_nodes.conf` 向导；绝不认领或误清厂商/第三方停充状态，重启冷启动自动清理孤儿停充。
* **可调复充回差 & 物理截止电压限制**：支持 `-2% / -3% / -5% / -10%` 复充回差与 `voltage_max`（`4.05V–4.20V`）物理限压，附带 100 行零磨损状态跃迁事件日志 (`charge_events.log`)。
* **电池物理健康与内核级只读诊断**：3 秒控充实测顺带估算直流内阻 R_int (mΩ)、连续充电库仑积分估算真实容量、Linux PSI 卡顿归因、活跃 `cooling_device` 热降频透视、`/sys/class/wakeup/wakeup*` 息屏唤醒源差分、UFS/eMMC 闪存寿命只读体检。
* **全项系统调优原值快照与安全卸载**：震动、刷新率、动画倍率、Wi-Fi 休眠、私人 DNS、TCP 拥塞算法/缓冲、I/O 调度、Doze、GMS Doze、logd、workqueue 与遥测扫描全部先校验原值快照落盘再修改，失败自动回滚；卸载异常时保留恢复记录与诊断日志，绝不盲删。

## 使用与自动构建

* **直接刷入**：本包根目录即完整 Root 模块结构，可直接在 KernelSU / APatch / Magisk 中刷入（当前未带 ARM64 二进制时自动走 Shell 守护模式）。
* **CI 一键构建原生 C 完整版**：将本包解压提交到 GitHub 仓库并推送 `v2.0.0` tag，`.github/workflows/release.yml` 会自动执行 `tests/run_tests.sh` 回归测试、在 `alpine:3.20 (linux/arm64)` 中静态编译 `bin/utb_chgd` 并发布唯一整合刷机包 `Universal_Toolbox_v2.0.0_release.zip`。

> ⚠️ 安装前请先停用同机可能并存的其他控充模块（避免双守护同时写充电节点）。
