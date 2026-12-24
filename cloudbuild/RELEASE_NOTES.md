BE6500 云定制固件构建产物说明
================================

基线：上游 sx-ui2/immortalwrt-be6500-port v84（be6500-20261215-wan-docker-v84），
SHA256: 4ad0c05bf587dc80104ece302a748c0dd6099c98cbbd05ff96d2317858144b5e。

集成功能：
- CPU 性能优化调节（ondemand 1100000–1500000，阈值 50，周期 10）
- iStore 市场 0.2.1-r1（含 taskd / linkease-auth / linkease-app-entry）
- 服务 → 定时计划 taskplan（新刷默认不启用自动重启任务）
- 系统 → 系统切换 bootswitch v2（开机确认 + 自动回滚）
- 网络 → ECM 硬件加速设置（默认 SFE，最大连接 65535，延迟 0）
- Vantage 主题 1.4.1-r1（由 99-be6500-zz-cloud-defaults 在基线快照后最终应用）
- 奇游联机宝插件（启用；首次运行按需下载官方运行时；已内置 libacl）
- 奇游 TUN SFE 快速路径辅助（sfe_tun_fast_xmit_enable=1）

本轮修复（2026-12-23/24）：
- 内置 stock 双槽升级脚本 /lib/upgrade/platform.sh 与 /lib/upgrade/mmc.sh
- sysupgrade 镜像增加 sysupgrade-jdcloud_be6500/ 目录条目及 fwtool metadata trailer，
  修复 LuCI “Image metadata not present / Invalid sysupgrade archive / Image check failed”
- platform.sh 增加 U-Boot bootcmd 读取长度预检：读取块数不足时拒绝刷写，
  避免 FIT 截断红灯（路由器当前 U-Boot bootcmd 已为 0x26D9；镜像本身不会修改 U-Boot 环境）
- Vantage 主题最终启动脚本排序修正，避免被 99-be6500-current-config 快照覆盖
- 内置 libacl.so.1.1.2302 及 libacl.so / libacl.so.1 符号链接，修复奇游 GNU tar 解包
- 从 factory 分区读取并应用 WAN/LAN/radio0/radio1/radio2 MAC（通用、不硬编码单机 MAC）
- 按用户要求，首次刷入不关闭 IPv6：保留基线 IPv6 设置，不再写 `wan6.disabled` 或 LAN RA/DHCPv6
- 修复 99-be6500-zz-cloud-defaults 在 S10boot 阶段 logger 失败导致整套默认值未应用：
  logger 改为容错；ECM acceleration_engine 为空/auto 时强制设为 sfe，并补齐参数
- 修复 99-be6500-zz-cloud-defaults 在 `set -eu` 下 source `/lib/functions.sh` 时因
  `IPKG_INSTROOT` 未定义以 rc=2 退出的问题：改为 `set -e`，先初始化 `IPKG_INSTROOT`
  并 source `/lib/functions.sh`，确保 Vantage、ECM、Factory MAC 和服务启用真正执行
- 覆盖 `/usr/sbin/be6500-qos-apply`：未配置客户端/访客限速时不再把 ECM 重置为 `auto`，
  避免 WAN/LAN hotplug 或 qos-watch 把 SFE 引擎改回 auto 并重载 ECM
- 在镜像中预创建自定义服务的 /etc/rc.d S/K 符号链接，解决首次启动新启用服务需二次重启才运行
- qiyou-tun-sfe 改为一次性 S98 服务，移除 procd respawn，停止每 5 秒重启刷日志

TUN 加速说明：
- 稳定镜像：保留上游 v84 原始 ecm.ko，不包含实验性内核模块修改。
- 实验镜像（文件名含 tun-exp）：仅在 GitHub Actions 成功编译并通过 vermagic 校验时产出；
  ecm.ko 增加了 ecm_tun_sfe_offload 参数，仅在 SFE 引擎下对用户态 TUN/TAP 设备使用
  ifindex 作为 SFE 快速路径底层接口。原模块备份为 ecm.ko.stock。
- 实机验证结论：实验镜像可加载，Steam 流量经 tun + SFE 软件快速路径，并非 PPE 硬件级 TUN 卸载；
  公开 QSDK 14 PPE/ECM 没有用户态 TUN 硬件前端。请保留稳定镜像/当前配置备份。

刷写前请先核对 SHA256SUMS；仅适用于 jdcloud_be6500_usb_native（guarded native USB）。