#!/bin/sh
# boot-switch.sh — JDCloud BE6500 双系统统一切换 / 校验 / 开机确认 / 自动回滚
#
#   Slot A = QWRT        : 内核 /dev/mmcblk0p21 + 根文件系统 /dev/mmcblk0p23 (PARTUUID 5a5a2772-...)
#   Slot B = ImmortalWrt : 内核 /dev/mmcblk0p22 + 根文件系统 /dev/mmcblk0p24 (PARTUUID 2b740b68-...)
#
# 用法:
#   boot-switch.sh current                        打印当前槽位: qwrt | immortal | (空)
#   boot-switch.sh <qwrt|immortal> check          只读校验目标槽位
#   boot-switch.sh <qwrt|immortal> switch         备份 U-Boot 环境 → 写入目标启动项 → 设「待确认」→ 重启
#   boot-switch.sh <qwrt|immortal> rollback       自动回滚：写入目标启动项、清除「待确认」→ 重启
#   boot-switch.sh boot-hook                      开机时由 /etc/init.d/bootswitch 调用
#   boot-switch.sh confirm                        开机确认（boot-hook 延时启动）：就绪则确认，超时则回滚
#   boot-switch.sh prune                          清理旧的环境备份
#
# 开机确认 / 自动回滚机制:
#   switch 时在 U-Boot 环境中写入:
#     bootswitch_try=<待确认槽位>  bootswitch_prev=<原槽位>  bootswitch_tries=2
#   目标系统开机时 boot-hook:
#     - bootswitch_try == 当前槽位: tries-1 写回环境; tries<0 → 直接回滚; 否则后台延时启动 confirm
#     - bootswitch_try != 当前槽位: 清除待确认标记（说明已不在待确认系统）
#   confirm: 运行时长>=30s 且已有非 loopback 的 IPv4 地址（或默认路由）→ 确认成功,
#            写 flag_last_success 并清除待确认标记;
#            运行时长>=180s 仍无网络 → 自动回滚到 bootswitch_prev
#
# 调试环境变量（正常使用无需设置）:
#   BS_FWCONFIG=<file>      给 fw_printenv/fw_setenv 传 -c（沙箱测试用）
#   BS_DATADIR=<dir>        覆盖数据目录（不自动挂载 /mnt/data）
#   BS_CONFIRM_SLEEP=<n>    confirm 启动延时秒数（默认 90）
#   BS_READY_TIMEOUT=<n>    网络未就绪超时秒数（默认 180）
#   BS_FORCE_NET_READY=0|1  强制网络就绪检查结果（测试用）

SELF=$0
DATA_DEV=/dev/mmcblk0p26
DATA_MNT=/mnt/data
IMM_ROOT_PARTUUID=2b740b68-d88a-4802-9793-2f58726131b6
LOAD_ADDR=0x50000000
TRIES_DEFAULT=2
KEEP_BACKUPS=3
CONFIRM_SLEEP=${BS_CONFIRM_SLEEP:-90}
READY_TIMEOUT=${BS_READY_TIMEOUT:-180}
READY_MIN_UPTIME=30
FW_OPTS=
[ -n "${BS_FWCONFIG:-}" ] && FW_OPTS="-c $BS_FWCONFIG"

usage() {
	echo "用法: $SELF current | <qwrt|immortal> [check|switch|rollback] | boot-hook | confirm | prune"
}

env_get() { fw_printenv $FW_OPTS -n "$1" 2>/dev/null; }

# fw_put NAME [VALUE]   VALUE 为空则删除该变量
fw_put() {
	if [ -n "${2:-}" ]; then
		fw_setenv $FW_OPTS "$1" "$2" >/dev/null 2>&1
	else
		fw_setenv $FW_OPTS "$1" >/dev/null 2>&1
	fi
}

resolve_datadir() {
	if [ -n "${BS_DATADIR:-}" ]; then
		DATA_DIR=$BS_DATADIR
	else
		DATA_DIR=""
		if grep -q "^${DATA_DEV} ${DATA_MNT} " /proc/mounts 2>/dev/null; then
			DATA_DIR=$DATA_MNT
		elif [ -b "$DATA_DEV" ]; then
			mkdir -p "$DATA_MNT" 2>/dev/null
			mount -t ext4 -o rw,noatime "$DATA_DEV" "$DATA_MNT" 2>/dev/null
			grep -q "^${DATA_DEV} ${DATA_MNT} " /proc/mounts 2>/dev/null && DATA_DIR=$DATA_MNT
		fi
		[ -n "$DATA_DIR" ] && [ -w "$DATA_DIR" ] || DATA_DIR=/tmp
	fi
	mkdir -p "$DATA_DIR" 2>/dev/null
	LOG="$DATA_DIR/boot-switch.log"
}

log() { echo "[$(date '+%F %T')] $*" >> "$LOG" 2>/dev/null; }
die() { log "ERROR: $*"; echo "$*" >&2; exit 1; }

current_slot() {
	case "$(cat /proc/cmdline 2>/dev/null)" in
		*2b740b68*) echo immortal ;;
		*5a5a2772*) echo qwrt ;;
		*) echo "" ;;
	esac
}
slot_label() {
	case "$1" in
		qwrt) echo "QWRT" ;;
		immortal) echo "ImmortalWrt" ;;
		*) echo "${1:-未知}" ;;
	esac
}
slot_index() { [ "$1" = "qwrt" ] && echo 0 || echo 1; }

prune_backups() {
	ls -1t "$DATA_DIR"/uboot-env-2*.txt 2>/dev/null | tail -n +$((KEEP_BACKUPS + 1)) | while IFS= read -r f; do
		rm -f "$f"
	done
}

backup_env() {
	ENV_BACKUP="$DATA_DIR/uboot-env-$(date '+%Y%m%d-%H%M%S').txt"
	fw_printenv $FW_OPTS > "$ENV_BACKUP" 2>/dev/null || { rm -f "$ENV_BACKUP"; die "backup U-Boot env failed"; }
	chmod 600 "$ENV_BACKUP" 2>/dev/null
	prune_backups
}

# 校验目标槽位；成功时打印 "OK <槽位> kernel=... ..." 并设置 FIT 相关全局变量
validate_target() {
	local target=$1 hdr magic fit_size sectors p22_start p22_sectors count
	if [ "$target" = "qwrt" ]; then
		[ -b /dev/mmcblk0p21 ] || { echo "p21 kernel partition missing"; return 1; }
		[ -b /dev/mmcblk0p23 ] || { echo "p23 rootfs partition missing"; return 1; }
		hdr=$(dd if=/dev/mmcblk0p21 bs=1 count=8 2>/dev/null | hexdump -v -e '8/1 "%02x"')
		case "$hdr" in
			d00dfeed*) ;;
			*) echo "p21 is not a FIT image (got $hdr)"; return 1 ;;
		esac
		fit_size=$((0x${hdr#d00dfeed}))
		[ "$fit_size" -gt 0 ] || { echo "invalid FIT size on p21"; return 1; }
		sectors=$(cat /sys/class/block/mmcblk0p21/size 2>/dev/null)
		if [ -n "$sectors" ]; then
			[ "$fit_size" -le $((sectors * 512)) ] || { echo "FIT size $fit_size exceeds p21 partition"; return 1; }
		fi
		magic=$(dd if=/dev/mmcblk0p23 bs=1 count=4 2>/dev/null | hexdump -v -e '4/1 "%02x"')
		[ "$magic" = "68737173" ] || { echo "p23 is not a squashfs rootfs (got $magic)"; return 1; }
		echo "OK QWRT kernel=$fit_size bytes"
		return 0
	else
		[ -b /dev/mmcblk0p22 ] || { echo "p22 kernel partition missing"; return 1; }
		[ -b /dev/mmcblk0p24 ] || { echo "p24 rootfs partition missing"; return 1; }
		hdr=$(dd if=/dev/mmcblk0p22 bs=1 count=8 2>/dev/null | hexdump -v -e '8/1 "%02x"')
		case "$hdr" in
			d00dfeed*) ;;
			*) echo "p22 is not a FIT image (got $hdr)"; return 1 ;;
		esac
		fit_size=$((0x${hdr#d00dfeed}))
		[ "$fit_size" -gt 0 ] || { echo "invalid FIT size on p22"; return 1; }
		p22_start=$(cat /sys/class/block/mmcblk0p22/start 2>/dev/null)
		p22_sectors=$(cat /sys/class/block/mmcblk0p22/size 2>/dev/null)
		[ -n "$p22_start" ] || p22_start=97314
		[ -n "$p22_sectors" ] || p22_sectors=24576
		count=$(( (fit_size + 511) / 512 ))
		[ "$count" -le "$p22_sectors" ] || { echo "FIT size $fit_size exceeds p22 partition"; return 1; }
		P22_START_HEX=$(printf '0x%X' "$p22_start")
		COUNT_HEX=$(printf '0x%X' "$count")
		FIT_SIZE=$fit_size
		magic=$(dd if=/dev/mmcblk0p24 bs=1 count=4 2>/dev/null | hexdump -v -e '4/1 "%02x"')
		[ "$magic" = "68737173" ] || { echo "p24 is not a squashfs rootfs (got $magic)"; return 1; }
		echo "OK ImmortalWrt kernel=$fit_size bytes count=$count read=$LOAD_ADDR $P22_START_HEX $COUNT_HEX"
		return 0
	fi
}

save_old_env() {
	OLD_BOOTARGS=$(env_get bootargs)
	OLD_BOOTCMD=$(env_get bootcmd)
	OLD_FLAG=$(env_get flag_boot_rootfs)
	OLD_LAST=$(env_get flag_last_success)
	OLD_TRY=$(env_get bootswitch_try)
	OLD_PREV=$(env_get bootswitch_prev)
	OLD_TRIES=$(env_get bootswitch_tries)
}

restore_env() {
	fw_put bootargs "$OLD_BOOTARGS"
	fw_put bootcmd "$OLD_BOOTCMD"
	fw_put flag_boot_rootfs "$OLD_FLAG"
	fw_put flag_last_success "$OLD_LAST"
	fw_put bootswitch_try "$OLD_TRY"
	fw_put bootswitch_prev "$OLD_PREV"
	fw_put bootswitch_tries "$OLD_TRIES"
}

set_env() {
	if ! fw_put "$1" "$2"; then
		log "set $1 failed, restoring old env"
		restore_env
		die "set $1 failed; old env restored"
	fi
}

clear_pending() {
	fw_put bootswitch_try ""
	fw_put bootswitch_prev ""
	fw_put bootswitch_tries ""
}

write_target_env() {
	local target=$1
	if [ "$target" = "qwrt" ]; then
		set_env bootargs 'console=ttyMSM0,115200n8 cnss2.bdf_pci1=0x2'
		set_env bootcmd 'bootipq'
		set_env flag_boot_rootfs 0
		set_env flag_last_success 0
	else
		# 注意：P22_START_HEX / COUNT_HEX 由 validate_target 在同一 shell 中设置，必须非空
		[ -n "$P22_START_HEX" ] && [ -n "$COUNT_HEX" ] || die "missing p22 geometry (validate_target must run in current shell)"
		set_env bootargs "console=ttyMSM0,115200n8 root=PARTUUID=${IMM_ROOT_PARTUUID} rootfstype=squashfs rootwait cnss2.bdf_pci1=0x2"
		set_env bootcmd "mmc dev 0; mmc read ${LOAD_ADDR} ${P22_START_HEX} ${COUNT_HEX}; bootm ${LOAD_ADDR}"
		set_env flag_boot_rootfs 1
		set_env flag_last_success 1
	fi
}

net_ready() {
	case "${BS_FORCE_NET_READY:-}" in
		0) return 1 ;;
		1) return 0 ;;
	esac
	if command -v ip >/dev/null 2>&1; then
		ip -4 addr show scope global 2>/dev/null | grep -q "inet " && return 0
	fi
	awk 'NR > 1 && $2 == "00000000" { found = 1 } END { exit(found ? 0 : 1) }' /proc/net/route 2>/dev/null
}

do_check() {
	local target=$1 cur
	cur=$(current_slot)
	if [ -n "$cur" ] && [ "$cur" = "$target" ]; then
		echo "already running $(slot_label "$target")"
		log "already $(slot_label "$target"), no action"
		exit 0
	fi
	# 不能用 out=$(validate_target ...)：子 shell 中的赋值不会带回 P22_START_HEX / COUNT_HEX
	if ! validate_target "$target"; then
		log "check failed: $(slot_label "$target") validation failed"
		exit 1
	fi
	exit 0
}

do_switch() {
	local target=$1 cur
	cur=$(current_slot)
	[ -n "$cur" ] || die "cannot detect current slot from /proc/cmdline"
	if [ "$cur" = "$target" ]; then
		echo "already running $(slot_label "$target")"
		log "already $(slot_label "$target"), no action"
		exit 0
	fi
	validate_target "$target" || die "target validation failed"
	if [ -e /tmp/bootswitch.dryrun ]; then
		log "DRY-RUN: switch to $(slot_label "$target")"
		echo "DRY-RUN: would switch to $(slot_label "$target")"
		exit 0
	fi
	backup_env
	save_old_env
	write_target_env "$target"
	set_env bootswitch_prev "$cur"
	set_env bootswitch_try "$target"
	set_env bootswitch_tries "$TRIES_DEFAULT"
	sync
	log "switch to $(slot_label "$target"), prev=$(slot_label "$cur"), tries=$TRIES_DEFAULT, env=$ENV_BACKUP"
	reboot
}

do_rollback() {
	local target=$1 cur
	cur=$(current_slot)
	validate_target "$target" || die "rollback target validation failed"
	if [ -e /tmp/bootswitch.dryrun ]; then
		log "DRY-RUN: rollback to $(slot_label "$target")"
		echo "DRY-RUN: would rollback to $(slot_label "$target")"
		exit 0
	fi
	backup_env
	save_old_env
	write_target_env "$target"
	clear_pending
	[ -z "$(env_get bootswitch_try)" ] || log "WARN: pending marker still set after rollback"
	sync
	log "AUTO-ROLLBACK to $(slot_label "$target") (running=${cur:-unknown}), env=$ENV_BACKUP"
	echo "rolling back to $(slot_label "$target") and rebooting"
	reboot
}

do_confirm() {
	local cur try prev up
	cur=$(current_slot)
	[ -n "$cur" ] || { log "confirm: unknown current slot"; exit 1; }
	try=$(env_get bootswitch_try)
	[ -n "$try" ] || exit 0
	if [ "$try" != "$cur" ]; then
		clear_pending
		log "pending trial for $(slot_label "$try") cleared (running $(slot_label "$cur"))"
		exit 0
	fi
	while :; do
		up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
		[ -n "$up" ] || up=0
		if [ "$up" -ge "$READY_MIN_UPTIME" ] && net_ready; then
			fw_put flag_last_success "$(slot_index "$cur")"
			clear_pending
			sync
			log "boot confirmed: $(slot_label "$cur") ready at uptime=${up}s, pending cleared"
			exit 0
		fi
		if [ "$up" -ge "$READY_TIMEOUT" ]; then
			prev=$(env_get bootswitch_prev)
			if [ -n "$prev" ] && [ "$prev" != "$cur" ]; then
				log "boot NOT ready at uptime=${up}s on $(slot_label "$cur"), auto-rolling back to $(slot_label "$prev")"
				exec "$SELF" "$prev" rollback
			fi
			clear_pending
			sync
			log "boot NOT ready at uptime=${up}s on $(slot_label "$cur"), no prev slot, pending cleared"
			exit 1
		fi
		sleep 5
	done
}

do_boot_hook() {
	local cur try tries prev
	cur=$(current_slot)
	try=$(env_get bootswitch_try)
	[ -n "$try" ] || return 0
	if [ -z "$cur" ] || [ "$try" != "$cur" ]; then
		clear_pending
		log "pending trial for '${try}' cleared on boot (running '${cur:-unknown}')"
		return 0
	fi
	tries=$(env_get bootswitch_tries)
	[ -n "$tries" ] || tries=0
	tries=$((tries - 1))
	if [ "$tries" -lt 0 ]; then
		prev=$(env_get bootswitch_prev)
		log "trial attempts exhausted on $(slot_label "$cur") (try=$try)"
		if [ -n "$prev" ] && [ "$prev" != "$cur" ]; then
			exec "$SELF" "$prev" rollback
		fi
		clear_pending
		log "no valid prev slot, pending cleared"
		return 1
	fi
	fw_put bootswitch_tries "$tries" || log "WARN: failed to persist bootswitch_tries=$tries"
	log "trial boot on $(slot_label "$cur"): retries left=$tries, confirm scheduled in ${CONFIRM_SLEEP}s"
	( sleep "$CONFIRM_SLEEP"; "$SELF" confirm ) >/dev/null 2>&1 &
	return 0
}

main() {
	resolve_datadir
	case "${1:-}" in
		current)
			current_slot
			exit 0
			;;
		prune)
			prune_backups
			exit 0
			;;
		boot-hook)
			do_boot_hook
			exit $?
			;;
		confirm)
			do_confirm
			exit $?
			;;
		qwrt|immortal)
			case "${2:-switch}" in
				check) do_check "$1" ;;
				switch) do_switch "$1" ;;
				rollback) do_rollback "$1" ;;
				*) echo "unknown action: ${2}" >&2; usage; exit 2 ;;
			esac
			;;
		*)
			usage
			exit 2
			;;
	esac
}

main "$@"