# BE6500 京东云云编译镜像（v84 基线 + 定制集成）

这个目录把当前京东云 BE6500（ImmortalWrt 24.10-SNAPSHOT，QSDK 14 / Linux 6.6.116+）上已验证的定制功能，做成可在 GitHub Actions 上重复构建的镜像流水线。

## 构建方式说明（重要）

上游 `sx-ui2/immortalwrt-be6500-port` 仓库提供的是板级 overlay、驱动内核补丁和固定源码清单，**不包含完整 ImmortalWrt buildroot 与外部 QSDK 内核构建脚本**；它发布的 v84 镜像依赖构建机上的外部内核树 `/home/nara0318.guest/src/qsdk14-r9/linux-ipq-6.6`。所以本流水线采用：

1. 固定下载并校验证上游 v84 sysupgrade 镜像（`4ad0c05b...`），保留其内核、QSDK NSS/PPE/SFE 模块、Wi-Fi 固件、分区和 U-Boot 布局；
2. 在 Linux runner 上解开 squashfs，合并 `cloudbuild/rootfs-overlay`（从当前正常工作的路由器提取并固化）；
3. 用与原始 squashfs 相同的压缩算法/块大小重新打包 squashfs，再重建 `CONTROL + kernel + root` 的 sysupgrade tar；
4. 单独任务尝试基于 QSDK 14 内核源码（pinned `16f31b...`，内核配置取自当前路由器 `/proc/config.gz`）和 GCC 13.3.0 交叉编译带实验性 TUN/SFE 补丁的 `ecm.ko`。只有 vermagic 严格等于 `6.6.116+ SMP preempt mod_unload aarch64` 且导出 `ecm_tun_sfe_offload` 参数时，才额外产出实验镜像（原 `ecm.ko` 备份为 `ecm.ko.stock`）；否则只产出稳定镜像，不让整个构建失败。

> 这不是从零编译完整 ImmortalWrt/QSDK 固件；它是可复现的 “v84 基线 + rootfs 定制 + 尝试重编 ECM 模块” 云构建。稳定镜像沿用上游 v84 的内核和模块，风险最低。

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
- 该补丁属于**实验性**改动，未在真实 BE6500 上验证；因此实验镜像单独输出并附 `ecm.ko.stock` 备份。若实验镜像出现异常，可刷回稳定镜像或在路由器上恢复 `ecm.ko.stock` 后重启（建议先在路由器 `/tmp` 留好备份，或直接使用稳定镜像）。

## 刷机前

- 备份当前配置（尤其双系统切换状态、网络/PPI、奇游绑定信息）。
- 校验 `SHA256SUMS` 后再刷写；只刷 `jdcloud_be6500_usb_native` 对应的 sysupgrade 镜像。
- 保留设置升级时，当前路由器已有 `/etc/config/*` 会保留；首次全新刷写时由 `/etc/uci-defaults/99-be6500-cloud-defaults` 设置主题、ECM、CPUFreq 默认值和启用服务。

## 触发方式

- 推送到 `main` 且修改 `cloudbuild/**`、`.github/workflows/build-be6500-cloud.yml` 或 `package/kernel/qca-nss-ecm/**` 自动触发；
- 或在 GitHub 仓库 Actions 页面手动运行 `Build BE6500 Cloud Custom Firmware`。