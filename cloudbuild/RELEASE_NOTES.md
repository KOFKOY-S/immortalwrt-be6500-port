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
- Vantage 主题 1.4.1-r1（当前最新正式版）
- 奇游联机宝插件（启用；首次运行按需下载官方运行时）
- 奇游 TUN SFE 快速路径辅助（sfe_tun_fast_xmit_enable=1）

TUN 加速说明：
- 稳定镜像：保留上游 v84 原始 ecm.ko，不包含实验性内核模块修改。
- 实验镜像（文件名含 tun-exp）：仅在 GitHub Actions 成功编译并通过 vermagic 校验时产出；
  ecm.ko 增加了 ecm_tun_sfe_offload 参数，仅在 SFE 引擎下对用户态 TUN/TAP 设备使用
  ifindex 作为 SFE 快速路径底层接口。原模块备份为 ecm.ko.stock。
- 该方向不是 PPE 硬件级 TUN 卸载；公开 QSDK 14 PPE/ECM 没有用户态 TUN 硬件前端。
  实验镜像未在实机验证，请自担风险并保留稳定镜像/当前配置备份。

刷写前请先核对 SHA256SUMS；仅适用于 jdcloud_be6500_usb_native（guarded native USB）。