. /lib/functions.sh

mmc_do_upgrade() {
	local tar_file="$1"
	local kernel rootfs

	kernel="$(find_mmc_part "$kernelname")"
	rootfs="$(find_mmc_part "$rootfsname")"

	[ -n "$kernel" ] && [ -b "$kernel" ] || {
		echo "Upgrade failed: kernel partition not found"
		return 1
	}
	[ -n "$rootfs" ] && [ -b "$rootfs" ] || {
		echo "Upgrade failed: rootfs partition not found"
		return 1
	}

	mmc_do_flash "$tar_file" "$kernel" "$rootfs"
}

mmc_do_flash() {
	local tar_file="$1"
	local kernel="$2"
	local rootfs="$3"
	local board_dir offset offset_aligned loopdev

	losetup --detach-all || {
		echo "Failed to detach loop devices"
		return 1
	}

	board_dir="$(tar tf "$tar_file" | grep -m 1 '^sysupgrade-.*/$')"
	board_dir="${board_dir%/}"
	[ -n "$board_dir" ] || {
		echo "Invalid sysupgrade archive"
		return 1
	}

	echo "Flashing kernel to $kernel"
	tar xf "$tar_file" "${board_dir}/kernel" -O > "$kernel" || {
		echo "Failed to write kernel"
		return 1
	}

	echo "Flashing rootfs to $rootfs"
	tar xf "$tar_file" "${board_dir}/root" -O > "$rootfs" || {
		echo "Failed to write rootfs"
		return 1
	}

	offset="$(tar xf "$tar_file" "${board_dir}/root" -O | wc -c)"
	[ "$offset" -ge 65536 ] || {
		echo "Invalid rootfs size: $offset"
		return 1
	}
	offset_aligned=$(( (offset + 65535) / 65536 * 65536 ))
	sync

	loopdev="$(losetup -f 2>/dev/null)"
	[ -n "$loopdev" ] || {
		echo "No free loop device for rootfs_data"
		return 1
	}
	losetup -o "$offset_aligned" "$loopdev" "$rootfs" || {
		echo "Failed to attach rootfs_data loop device"
		return 1
	}

	echo "Creating rootfs_data at offset $offset_aligned"
	mkfs.ext4 -F -L rootfs_data "$loopdev" >/dev/null || {
		losetup -d "$loopdev" 2>/dev/null
		echo "Failed to create rootfs_data filesystem"
		return 1
	}

	mkdir -p /tmp/new_root
	mount -t ext4 "$loopdev" /tmp/new_root || {
		losetup -d "$loopdev" 2>/dev/null
		echo "Failed to mount rootfs_data"
		return 1
	}
	mkdir -p /tmp/new_root/upper /tmp/new_root/work

	if [ -n "$UPGRADE_BACKUP" ] && [ -f "$UPGRADE_BACKUP" ]; then
		# Preinit restores /sysupgrade.tgz from the merged overlayfs root,
		# which maps to /overlay/upper on this image. Copy it there and
		# also to the ext4 root for compatibility with older mount_root.
		cp "$UPGRADE_BACKUP" "/tmp/new_root/$BACKUP_FILE" &&
		cp "$UPGRADE_BACKUP" "/tmp/new_root/upper/$BACKUP_FILE" || {
			umount /tmp/new_root
			losetup -d "$loopdev" 2>/dev/null
			echo "Failed to store configuration backup"
			return 1
		}
	fi

	sync
	umount /tmp/new_root
	losetup -d "$loopdev" >/dev/null 2>&1
	sync
	return 0
}