# Changelog

## v2.0.0
- **单包合一架构 + 纯 C 静态零轮询守护 (`native/utb_chgd.c`)**：基于 `epoll` + `PF_NETLINK` (`KOBJECT_UEVENT`) + `inotify` + `timerfd` (`CLOCK_BOOTTIME`) + `signalfd` + 抽象 `AF_UNIX` (`SO_PEERCRED` 鉴权) 控制面：未插线零轮询待机、热遥测优先走内存 UDS 并保留低频变更镜像（稳态零写入、UDS 不可达可回退）、前台游戏直读 `cpuset/top-app` 零 `fork` 零 `popen`、限压严格只降不升、子进程重置信号掩码；缺失兼容二进制时 `service.sh` 无缝回退 Shell 守护。
- **整数 PI 恒温闭环与精准抢权侦测**：纯整数 PI + 温升斜率前馈 + 积分防饱和；逐节点校验 `.chg_paused_owned` 实现精准原厂抢权识别，连续 3 次被覆盖自动退避告警；冷启动拔线自动清理孤儿停充，双向同步外部停充所有权。
- **15 路多厂商节点 + 可调回差 + 截止电压 + 可视化节点向导**：新增 `mtk_bypass` (`/sys/devices/platform/charger/bypass_charger`)、`proc_bypass` (`/proc/bypass_charging`)、`dc/online` 与 `pc_port/online` 传感、`-2/-3/-5/-10%` 复充回差、`voltage_max` 物理限压，以及 WebUI 折叠式全机可写节点扫描与编辑向导（支持 `/sys/` 与 `/proc/`）。
- **物理电池与系统深度诊断**：3 秒控充实测新增直流内阻 R_int (mΩ) 估算、连续充电库仑积分估算真实容量（拔线/新会话自动清零防串期）、100 行零磨损状态跃迁事件日志 (`charge_events.log`)、PSI 卡顿归因、活跃 `cooling_device` 热降频透视、`/sys/class/wakeup/wakeup*` 息屏唤醒源差分、UFS/eMMC 闪存寿命只读体检，并支持动态识别 KernelSU / APatch / Magisk。
- **v1.0.12 P1/P2/P3 全量清零继承**：全部系统调优快照落盘校验、`.rem` 失败保护、延迟卸载纳入 `_sys_rc` 判定、守护全部恢复分支校验返回值。
- **内置自动化回归与 CI 工作流**：`tests/run_tests.sh`（含 ASan + UBSan 消毒器、`-Wformat-truncation=2 -Wshadow` 严格编译与 9 组回归）+ `.github/workflows/release.yml` 自动测试、ARM64 musl 静态编译并发布唯一整包。

## v1.0.12 — 2026-12-04

- 修复停充 ownership：节点已经处于停充状态时不再“认领”为模块所有，避免关闭上限/拔线时清掉厂商或第三方（保护电池、ACC 等）的停充状态。
- 旧版空 `.chg_paused_owned` 标记不再触发全量清厂商节点；安装时自动清理空标记。
- 停充/限流写入失败会回滚配置并返回错误；记录 ownership 失败会回滚刚写入的节点。
- `restore_all` 统计刷新率、动画、DNS、Doze、遥测、TCP、I/O、Wi-Fi 等各项还原结果；失败时保留对应配置与快照并提示，不再假成功。
- 卸载时 `restore_all` 失败会保留 `.chg_paused_owned` / `.orig_*` 与失败日志，不再直接删除恢复记录。
- 补全 atrace、GMS Doze 原值快照；TCP tune、TCP CC、I/O 调度、刷新率、动画、DNS、Wi-Fi 快照失败会中止对应操作。
- 低电降刷新记录保存原刷新率，daemon 重启后按原值恢复。
- 移除 `.daemon_state` / `native_c` 死代码；慢充不再缓存 `NONE`，晚加载节点可被发现。
- WebUI 默认热轮询改为 2 秒，与按钮文案一致。

## v1.0.11 及更早

- 逐步引入多厂商控充、慢充/温控、系统调优与快照还原；详细审查记录见发布说明。
