#!/bin/sh
PART_NAME=firmware
REQUIRE_IMAGE_METADATA=1

RAMFS_COPY_BIN='fw_printenv fw_setenv blkid head wc losetup mount umount mkfs.ext4'
RAMFS_COPY_DATA='/etc/fw_env.config /var/lock/fw_printenv.lock'

. /lib/upgrade/mmc.sh

be6500_sysupgrade_dir() {
	local image="$1"
	local board_dir

	board_dir="$(tar tf "$image" | sed -n 's#^\(sysupgrade-[^/]*/\)$#\1#p' | head -n 1)"
	printf '%s' "${board_dir%/}"
}

be6500_payload_size() {
	local image="$1"
	local member="$2"

	tar xf "$image" "$member" -O 2>/dev/null | wc -c
}

be6500_payload_magic() {
	local image="$1"
	local member="$2"

	tar xf "$image" "$member" -O 2>/dev/null | head -c 4 | hexdump -v -e '4/1 "%02x"'
}

be6500_check_bootcmd_read_length() {
	local image="$1" member="$2" kernel_size="$3"
	local bootcmd read_blocks need_blocks

	command -v fw_printenv >/dev/null 2>&1 || return 0
	bootcmd="$(fw_printenv bootcmd 2>/dev/null | sed -n 's/^bootcmd=//p' | head -n 1)"
	[ -n "$bootcmd" ] || return 0
	read_blocks="$(printf '%s\n' "$bootcmd" | sed -n 's/.*mmc read [^ ]* [^ ]* \(0x[0-9A-Fa-f]*\).*/\1/p' | head -n 1)"
	[ -n "$read_blocks" ] || return 0
	need_blocks=$(( (kernel_size + 511) / 512 ))
	if [ $((read_blocks)) -lt "$need_blocks" ]; then
		echo "U-Boot bootcmd reads $((read_blocks)) blocks but kernel needs $need_blocks; update bootcmd with fw_setenv before flashing"
		return 1
	fi
	return 0
}

be6500_mmc_capacity() {
	local device="$1"
	local sectors

	sectors="$(cat "/sys/class/block/${device##*/}/size" 2>/dev/null)" || return 1
	[ -n "$sectors" ] || return 1
	printf '%s\n' "$((sectors * 512))"
}

be6500_active_slot() {
	local rootarg selected="" rootfsname part uuid kernelname

	for rootarg in $(cat /proc/cmdline); do
		case "$rootarg" in
			root=*) selected="${rootarg#root=}" ;;
		esac
	done
	[ -n "$selected" ] || return 1

	for rootfsname in rootfs rootfs_1; do
		part="$(find_mmc_part "$rootfsname")"
		[ -b "$part" ] || continue
		uuid="$(blkid -s PARTUUID -o value "$part" 2>/dev/null)"
		if [ "$selected" = "$part" ] || { [ -n "$uuid" ] && [ "$selected" = "PARTUUID=$uuid" ]; }; then
			case "$rootfsname" in
				rootfs) kernelname="0:HLOS" ;;
				rootfs_1) kernelname="0:HLOS_1" ;;
				*) return 1 ;;
			esac
			printf '%s %s %s\n' "$kernelname" "$rootfsname" "$part"
			return 0
		fi
	done

	return 1
}

platform_check_image() {
	[ "$(board_name)" = "jdcloud,be6500" ] || {
		echo "Unsupported board: $(board_name)"
		return 1
	}

	local image="$1"
	local board_dir active kernelname rootfsname kernel_dev root_dev
	local kernel_size root_size kernel_capacity root_capacity

	board_dir="$(be6500_sysupgrade_dir "$image")"
	[ "$board_dir" = "sysupgrade-jdcloud_be6500" ] || {
		echo "Invalid sysupgrade archive"
		return 1
	}

	[ "$(be6500_payload_magic "$image" "$board_dir/kernel")" = "d00dfeed" ] || {
		echo "BE6500 kernel payload is not a FIT image"
		return 1
	}
	[ "$(be6500_payload_magic "$image" "$board_dir/root")" = "68737173" ] || {
		echo "BE6500 root payload is not a squashfs image"
		return 1
	}

	active="$(be6500_active_slot)" || {
		echo "Cannot identify active BE6500 eMMC slot"
		return 1
	}
	set -- $active
	kernelname="$1"
	rootfsname="$2"
	root_dev="$3"
	kernel_dev="$(find_mmc_part "$kernelname")"
	[ -b "$kernel_dev" ] && [ -b "$root_dev" ] || {
		echo "Active BE6500 eMMC partitions not found"
		return 1
	}

	kernel_size="$(be6500_payload_size "$image" "$board_dir/kernel")"
	root_size="$(be6500_payload_size "$image" "$board_dir/root")"
	kernel_capacity="$(be6500_mmc_capacity "$kernel_dev")"
	root_capacity="$(be6500_mmc_capacity "$root_dev")"
	[ "$kernel_size" -gt 0 ] && [ "$root_size" -gt 0 ] &&
	[ "$kernel_size" -le "$kernel_capacity" ] &&
	[ $((root_size + 65536)) -le "$root_capacity" ] || {
		echo "Firmware payload does not fit the BE6500 eMMC layout"
		return 1
	}

	be6500_check_bootcmd_read_length "$image" "$board_dir/kernel" "$kernel_size" || return 1

	return 0
}

platform_do_upgrade() {
	local image="$1"
	local active rootfsname root_dev

	case "$(board_name)" in
	jdcloud,be6500)
		active="$(be6500_active_slot)" || {
			echo "Cannot identify active BE6500 eMMC slot; refusing to flash"
			return 1
		}
		set -- $active
		kernelname="$1"
		rootfsname="$2"
		root_dev="$3"
		mmc_do_upgrade "$image"
		;;
	*)
		default_do_upgrade "$image"
		;;
	esac
}