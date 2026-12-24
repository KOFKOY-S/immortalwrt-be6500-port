# BE6500 京东云云编译镜像（v84 基线 + 定制集成）

这个目录把当前京东云 BE6500（ImmortalWrt 24.10-SNAPSHOT，QSDK 14 / Linux 6.6.116+）上已验证的定制功能，做成可在 GitHub Actions 上重复构建的镜像流水线。

## 构建方式说明（重要）

上游 `sx-ui2/immortalwrt-be6500-port` 仓库提供的是板级 overlay、驱动内核补丁和固定源码清单，**不包含完整 ImmortalWrt buildroot 与外部 QSDK 内核构建脚本**；它发布的 v84 镜像依赖构建机上的外部内核树 `/home/nara0318.guest/src/qsdk14-r9/linux-ipq-6.6`。所以本流水线采用：

1. 固定下载并校验证上游 v84 sysupgrade 镜像（`4ad0c05b...`），保留其内核、QSDK NSS/PPE/SFE 模块、Wi-Fi 固件、分区和 U-Boot 布局；
2. 在 Linux runner 上解开 squashfs，合并 `cloudbuild/rootfs-overlay`（从当前正常工作的路由器提取并固化）；
3. 用与原始 squashfs 相同的压缩算法/块大小重新打包 squashfs，再经 `cloudbuild/repack_sysupgrade.py` 重新封装 `sysupgrade-jdcloud_be6500/` 目录条目、`CONTROL + kernel + root` 和 OpenWrt fwtool metadata trailer；
4. 单独任务尝试基于 QSDK 14 内核源码（pinned `16f31b...`，内核配置取自当前路由器 `/proc/config.gz`）和 GCC 13.3.0 交叉编译带实验性 TUN/SFE 补丁的 `ecm.ko`。只有 vermagic 严格等于 `6.6.116+ SMP preempt mod_unload aarch64` 且导出 `ecm_tun_sfe_offload` 参数时，才额外产出实验镜像（原 `ecm.ko` 备份为 `ecm.ko.stock`）；否则只产出稳定镜像，不让整个构建失败。

> 这不是从零编译完整 ImmortalWrt/QSDK 固件；它是可复现的 “v84 基线 + rootfs 定制 + 尝试重编 ECM 模块” 云构建。稳定镜像沿用上游 v84 的内核和模块，风险最低。

## 已踩坑与修复（2026-12-23/24 实机验证）

| 问题 | 根因 | 已进入云构建的修复 |
|---|---|---|
| 刷入后红灯，U-Boot 无法启动 | U-Boot `bootcmd` 的 `mmc read` 长度只有 `0x26C3`，小于 FIT 的 `0x26D9` 块数 | `lib/upgrade/platform.sh` 在刷写前校验当前 U-Boot `bootcmd` 读取块数，不足时拒绝刷写并提示；当前路由器 U-Boot 环境已修正为 `0x26D9` |
| LuCI 报 `Image metadata not present / Invalid sysupgrade archive` | 旧打包缺少 tar 目录条目和 fwtool metadata trailer | `build-firmware.sh` 调用 `repack_sysupgrade.py` 增加 `sysupgrade-jdcloud_be6500/` 目录条目及 metadata trailer，并在构建中校验 |
| 刷写脚本与 stock 双槽布局不匹配 | 旧 overlay 没有 stock `platform.sh` / `mmc.sh` | overlay 内置 stock 双槽升级脚本，按 `/proc/cmdline` 识别当前槽位，校验 FIT/squashfs magic，并在 rootfs 后 64K 对齐创建 ext4 `rootfs_data` |
| 全新启动 Vantage 主题被改回 Bootstrap | `99-be6500-current-config` 在 `99-be6500-cloud-defaults` 之后恢复快照并覆盖 `/etc/config/luci` | 新增 `99-be6500-zz-cloud-defaults`，排序在 `current-config` 之后，重新应用 Vantage 和所有云定制默认值 |
| 奇游解包失败 / 运行时不能启动 | 镜像缺少 `libacl.so.1`，`/usr/libexec/tar-gnu` 依赖它 | overlay 内置 `libacl.so.1.1.2302` 及 `.so`/`.so.1` 符号链接、opkg 元数据 |
| 全新安装 MAC 不正确 | 快照 `network`/`wireless` 覆盖了 board.d 生成的 MAC | `99-be6500-zz-cloud-defaults` 从 `factory` 分区读取 WAN/LAN/radio1/radio0，并生成 radio2 MAC（radio0+1），写入配置 |
| 新刷 IPv6 默认值 | 基线快照默认启用 wan6 和 LAN RA/DHCPv6 | 按 2026-12-24 指示，首次刷入不再关闭 IPv6，保持基线默认，不写 `network.wan6` / `dhcp.lan` 的 IPv6 项 |
| 最终启动脚本每次启动失败，Vantage / MAC / ECM 均未应用 | S10boot 时 `/dev/log` 尚未创建，`logger` 在 `set -eu` 下退出；v10 修复 logger 后，`set -u` 又在 source `/lib/functions.sh` 第 536 行因 `IPKG_INSTROOT` 未定义以 rc=2 退出 | `99-be6500-zz-cloud-defaults` logger 容错；v11 改为 `set -e`（不启用 `-u`），先初始化 `IPKG_INSTROOT` 并 source `/lib/functions.sh`；ECM 在引擎为空或 `auto` 时强制写 `sfe` 并补齐参数（显式 ppe/ppe-sfe 保留） |
| ECM 启动后被改回 `auto` 并重载 | 基础 `/usr/sbin/be6500-qos-apply` 在无客户端/访客限速时执行 `set_engine auto`，QoS watcher/hotplug 在 WAN/LAN 事件后触发 | overlay 覆盖 `be6500-qos-apply`：无限速配置时只清理 qdiscs，不修改 ECM 引擎；仅实际配置限速时才切 SFE |
| 新刷首次启动时新启用服务不运行（需二次重启） | uci-defaults 在 S10boot 才创建 `/etc/rc.d` 链接，而 rcS 已生成本轮启动列表 | `build-firmware.sh` 在镜像内预创建全部自定义服务 S/K rc.d 符号链接 |
| `qiyou-tun-sfe` 每 5 秒退出并重启刷日志 | helper 是一次性脚本，但 procd 配置了 respawn | `qiyou-tun-sfe` 改为无 procd 的一次性 S98 服务，不再进入 respawn 循环 |
| 奇游 TUN 实验镜像 | `ecm.ko` 以 SFE 软件快速路径处理 TUN；并非 PPE 硬件卸载 | 实验镜像保留 `ecm_tun_sfe_offload` 与 `ecm.ko.stock`；实机验证 Steam 流量经 `tun` + SFE，非硬件卸载 |

注：U-Boot 环境本身不在 rootfs 镜像内，镜像只能做**刷写前检查**防止误刷；新固件仍要求设备的 U-Boot `bootcmd` 已修正或由用户先 `fw_setenv` 修复。

## 集成内容

| 功能 | 位置/包 | 说明 |
|---|---|---|
| CPU 性能优化调节 | `系统 → CPU 性能优化调节`，`cpufreq` | 沿用当前配置：`ondemand`，1100000–1500000 kHz，阈值 50，周期 10 |
| iStore 市场 | `luci-app-store 0.2.1-r1` + `taskd`/`taskd` libs/linkease | iStore 包来自官方源并校验 SHA256；运行期依赖 `tar`/`stty` 等已补齐 |
| 服务 → 定时计划 | `taskplan`（sirpdboy 手动版） | 功能内置并启用；新刷固件默认不预置自动重启任务（保留设置升级时旧计划继续生效） |
| 系统 → 系统切换 | `bootswitch` v2 | 统一脚本 + 开机确认 + 超时自动回滚，与当前系统切双槽方案一致 |
| NSS ECM 加速引擎设置 | `网络 → ECM硬件加速设置`，`qca-nss-ecm` init | 默认 `acceleration_engine='sfe'`、`accel_delay_pkts='0'`、`max_con='65535'`、`bridge_acc='1'`；同时关闭 nft flowtables 避免双卸载冲突 |
| Vantage 主题 | `luci-theme-vantage 1.4.1-r1` + app + zh-cn | 1.4.1 是 2026-12-20 发布的最新正式版；默认主题指向 Vantage |
| 奇游联机宝插件 | `qiyougamebooster 1.2.0-r1` + LuCI 页面 + meta | 启用状态 `enable=1`；首次启动/启用加速时按官方脚本从 `static.qiyou.cn` 拉取运行时 |
| 奇游 TUN SFE 辅助 | `/etc/init.d/qiyou-tun-sfe` | 仅在 SFE 模式下确保 `sfe_tun_fast_xmit_enable=1` / `sfe_fast_xmit_enable=1`；这是软件 SFE 快速路径，不是 PPE 硬件级 TUN 卸载 |

## TUN 卸载的尝试与边界

- 现有公开 QSDK 14 `ecm`/`qca-nss-ppe` 没有用户态 `/dev/net/tun` 的硬件前端；PPE 硬件不能直接把包注入 TUN 用户态 socket。
- 本仓库新增补丁 `cloudbuild/ecm/003-tun-sfe-offload.patch`（同步到 `package/kernel/qca-nss-ecm/patches/003-tun-sfe-offload.patch`）：在启用 `ECM_INTERFACE_OVPN_ENABLE` 后，允许 TUN/TAP 设备在没有 OVPN 卸载回调时回退使用 TUN ifindex 作为 SFE 快速路径的底层接口；参数 `ecm_tun_sfe_offload=1` 只会在 `acceleration_engine='sfe'` 时由启动脚本传入，避免 PPE 模式拿到无效隧道接口号。
- 该补丁属于**实验性**改动；已在真实 BE6500 上验证：`ecm.ko` 可加载，`sfe_tun_fast_xmit_enable=1`，Steam 流量经 `tun` + SFE 软件快速路径，但并非 PPE 硬件级卸载。实验镜像单独输出并附 `ecm.ko.stock` 备份。若实验镜像出现异常，可刷回稳定镜像或在路由器上恢复 `ecm.ko.stock` 后重启。

## 刷机前

- 备份当前配置（尤其双系统切换状态、网络/PPI、奇游绑定信息）。
- 校验 `SHA256SUMS` 后再刷写；只刷 `jdcloud_be6500_usb_native` 对应的 sysupgrade 镜像。
- 保留设置升级时，当前路由器已有 `/etc/config/*` 会保留；新刷时由 `/etc/uci-defaults/99-be6500-zz-cloud-defaults` 在基线快照之后设置 Vantage、ECM 默认 SFE、Factory MAC 并启用服务；IPv6 保持基线默认。
- 新镜像已内置 stock 双槽升级脚本和 fwtool metadata；刷写前仍会检查 U-Boot `bootcmd` 读取长度，不足会拒绝刷写，避免红灯。

## 触发方式

- 推送到 `main` 且修改 `cloudbuild/**`、`.github/workflows/build-be6500-cloud.yml` 或 `package/kernel/qca-nss-ecm/**` 自动触发；
- 或在 GitHub 仓库 Actions 页面手动运行 `Build BE6500 Cloud Custom Firmware`。