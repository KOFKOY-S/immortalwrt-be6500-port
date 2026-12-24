#!/usr/bin/env bash
# Build the BE6500 cloud-custom firmware image(s) on a Linux runner.
#
# Strategy: start from the pinned upstream v84 sysupgrade image (same kernel,
# QSDK modules, Wi-Fi firmware, bootloader layout as the working router), merge
# the curated rootfs overlay (UI/custom feature set + iStore + Qiyou + Vantage),
# and repack the squashfs + sysupgrade tar. If an experimental ecm.ko was built
# by build-ecm.sh and its vermagic matches, additionally emit an experimental
# image with that module + a stock backup.
set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(pwd)}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
WORK="${WORK:-$RUNNER_TEMP/cloud-fw-work}"
EXP_KO="${EXP_KO:-}"

BASE_TAG="be6500-20261215-wan-docker-v84"
BASE_URL="https://github.com/sx-ui2/immortalwrt-be6500-port/releases/download/${BASE_TAG}/immortalwrt-qualcommax-ipq53xx-jdcloud_be6500_usb_native-squashfs-sysupgrade.bin"
BASE_SHA256="4ad0c05bf587dc80104ece302a748c0dd6099c98cbbd05ff96d2317858144b5e"
BASE_NAME="immortalwrt-qualcommax-ipq53xx-jdcloud_be6500_usb_native-squashfs-sysupgrade.bin"
OUT_STABLE="immortalwrt-qualcommax-ipq53xx-jdcloud_be6500_usb_native-squashfs-sysupgrade-cloud-custom.bin"
OUT_EXP="immortalwrt-qualcommax-ipq53xx-jdcloud_be6500_usb_native-squashfs-sysupgrade-cloud-custom-tun-exp.bin"

rm -rf "$WORK" "$OUT_DIR"
mkdir -p "$WORK" "$OUT_DIR"

echo "==> Downloading pinned upstream base image"
curl -fL --retry 5 --retry-delay 5 --connect-timeout 30 -o "$WORK/base.bin" "$BASE_URL"
echo "$BASE_SHA256  $WORK/base.bin" | sha256sum -c -

echo "==> Extracting base sysupgrade tar"
mkdir -p "$WORK/base"
tar -xf "$WORK/base.bin" -C "$WORK/base"
SYSDIR="$(find "$WORK/base" -maxdepth 1 -mindepth 1 -type d -name 'sysupgrade-*' | head -n1)"
[ -n "$SYSDIR" ] || { echo "sysupgrade dir not found" >&2; exit 1; }
echo "sysupgrade dir: $(basename "$SYSDIR")"
cat "$SYSDIR/CONTROL"
grep -q '^BOARD=jdcloud_be6500$' "$SYSDIR/CONTROL"

echo "==> Inspecting base squashfs"
unsquashfs -s "$SYSDIR/root" | sed -n '1,20p' > "$WORK/base-squashfs-info.txt"
COMP="$(unsquashfs -s "$SYSDIR/root" | sed -n 's/^Compression //p' | awk '{print $1; exit}')"
BLOCK="$(unsquashfs -s "$SYSDIR/root" | sed -n 's/^Block size \([0-9][0-9]*\).*/\1/p' | head -n1)"
COMP="${COMP:-xz}"
BLOCK="${BLOCK:-131072}"
echo "base squashfs compression=$COMP block=$BLOCK"

SUDO=""
if [ "$(id -u)" != "0" ] && command -v sudo >/dev/null 2>&1; then
  SUDO="sudo"
fi

echo "==> Unsquashing base rootfs"
# The rootfs contains /dev/console (char device); unprivileged unsquashfs exits 2.
$SUDO unsquashfs -no-xattrs -d "$WORK/rootfs-stable" "$SYSDIR/root" >/dev/null
if [ -n "$SUDO" ]; then
  $SUDO chown -R "$(id -u):$(id -g)" "$WORK/rootfs-stable"
fi

echo "==> Merging curated cloudbuild overlay"
cp -a "$REPO_ROOT/cloudbuild/rootfs-overlay/." "$WORK/rootfs-stable/"
# Normalize config permissions (some extracted router files carry 0755).
find "$WORK/rootfs-stable/etc/config" -type f -exec chmod 0644 {} +
# Make sure key executables are executable even if archive extraction was odd.
for f in \
  "$WORK/rootfs-stable/lib/upgrade/platform.sh" \
  "$WORK/rootfs-stable/lib/upgrade/mmc.sh" \
  "$WORK/rootfs-stable/etc/uci-defaults/99-be6500-cloud-defaults" \
  "$WORK/rootfs-stable/etc/uci-defaults/99-be6500-zz-cloud-defaults" \
  "$WORK/rootfs-stable/usr/sbin/be6500-qos-apply" \
  "$WORK/rootfs-stable/etc/init.d/qca-nss-ecm" \
  "$WORK/rootfs-stable/etc/init.d/taskplan" \
  "$WORK/rootfs-stable/etc/init.d/bootswitch" \
  "$WORK/rootfs-stable/etc/init.d/qiyougamebooster" \
  "$WORK/rootfs-stable/etc/init.d/qiyou-tun-sfe" \
  "$WORK/rootfs-stable/usr/sbin/qiyou-tun-sfe-helper" \
  "$WORK/rootfs-stable/usr/bin/taskplanhandler" \
  "$WORK/rootfs-stable/usr/bin/qiyougamebooster.sh" \
  "$WORK/rootfs-stable/usr/bin/boot-switch.sh" \
  "$WORK/rootfs-stable/usr/libexec/rpcd/bootswitch" \
  "$WORK/rootfs-stable/usr/sbin/linkease-app-entry" \
  "$WORK/rootfs-stable/bin/is-opkg"; do
  if [ -e "$f" ]; then chmod 0755 "$f"; fi
done
# Symlinks required by OpenWrt packages and the Qiyou runtime (tar-gnu needs
# libacl.so.1; the stock v84 image does not ship libacl).
mkdir -p "$WORK/rootfs-stable/bin" "$WORK/rootfs-stable/usr/lib"
ln -sfn /usr/libexec/tar-gnu "$WORK/rootfs-stable/bin/tar"
ln -sfn /usr/libexec/stty-coreutils "$WORK/rootfs-stable/bin/stty"

# Pre-create the service start/stop links at image build time.  The base
# boot() runs uci-defaults at S10boot before the initial rcS list is walked,
# so services merely enabled by a first-boot script otherwise do not start
# until the second boot.  Keeping these links in the image makes first boot
# behave like an already-enabled system.
echo "==> Pre-creating rc.d symlinks for custom services"
mkdir -p "$WORK/rootfs-stable/etc/rc.d"
make_rc_link() {
  ln -sfn "../init.d/$2" "$WORK/rootfs-stable/etc/rc.d/$1"
}
make_rc_link S13bootswitch bootswitch
make_rc_link S26qca-nss-ecm qca-nss-ecm
make_rc_link S45istore istore
make_rc_link S49tasks tasks
make_rc_link S50cpufreq cpufreq
make_rc_link S98qiyou-tun-sfe qiyou-tun-sfe
make_rc_link S99linkease-app-entry linkease-app-entry
make_rc_link S99qiyougamebooster qiyougamebooster
make_rc_link S99taskplan taskplan
make_rc_link K10qiyou-tun-sfe qiyou-tun-sfe
make_rc_link K10taskplan taskplan
make_rc_link K11linkease-app-entry linkease-app-entry
make_rc_link K89qca-nss-ecm qca-nss-ecm
make_rc_link K99qiyougamebooster qiyougamebooster
for l in S13bootswitch S26qca-nss-ecm S45istore S49tasks S50cpufreq \
  S98qiyou-tun-sfe S99linkease-app-entry S99qiyougamebooster S99taskplan; do
  [ -L "$WORK/rootfs-stable/etc/rc.d/$l" ] || { echo "missing rc.d symlink: $l" >&2; exit 1; }
done
if [ -f "$WORK/rootfs-stable/usr/lib/libacl.so.1.1.2302" ]; then
  ln -sfn libacl.so.1.1.2302 "$WORK/rootfs-stable/usr/lib/libacl.so.1"
  ln -sfn libacl.so.1.1.2302 "$WORK/rootfs-stable/usr/lib/libacl.so"
else
  echo "missing overlay libacl.so.1.1.2302" >&2
  exit 1
fi

mkdir -p "$WORK/rootfs-stable/etc/be6500-cloud-build"
echo "==> Writing firmware feature metadata"
cat > "$WORK/rootfs-stable/etc/be6500-cloud-build/features.txt" <<'EOF'
CPU 性能优化调节 (cpufreq)
iStore 市场 (luci-app-store + taskd + linkease)
服务 -> 定时计划 (taskplan)
系统 -> 系统切换 (bootswitch)
网络 -> ECM 硬件加速设置 (sfe engine)
Vantage 主题 1.4.1 (finalized after base current-config snapshot)
奇游联机宝加速器插件 (qiyougamebooster, 运行时按需下载; libacl 已内置)
Qiyou TUN SFE fast-xmit helper (one-shot at S98, no respawn loop; experimental ECM module is a separate image)
First-boot rc.d symlinks pre-created for custom services (no second-boot dependency)
Cloud finalizer: guarded logger, IPKG_INSTROOT-safe source of /lib/functions.sh, forces ECM engine sfe when empty/auto, preserves explicit choices
BE6500 QoS patch: does not reset ECM engine to auto when no per-client/guest limits are configured
Stock dual-slot upgrade layout (lib/upgrade/platform.sh + mmc.sh)
Factory MAC application from /dev/mmcblk0p25 (wan/lan/radio0/radio1/radio2)
IPv6 settings left at base defaults (no first-boot IPv6 disable)
Sysupgrade archive: directory entry + fwtool metadata trailer (REQUIRE_IMAGE_METADATA=1)
U-Boot bootcmd read-length preflight check (prevents truncated FIT read brick)
EOF
{
  echo "build_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "base_release=${BASE_TAG}"
  echo "base_sha256=${BASE_SHA256}"
  echo "source_repo=${GITHUB_REPOSITORY:-KOFKOY-S/immortalwrt-be6500-port}"
  echo "source_sha=${GITHUB_SHA:-unknown}"
  echo "squashfs_comp=${COMP}"
  echo "squashfs_block=${BLOCK}"
} > "$WORK/rootfs-stable/etc/be6500-cloud-build/build-info.txt"

# Sanity checks inside the merged rootfs.
for p in \
  etc/config/cpufreq etc/config/ecm etc/config/qiyougamebooster etc/config/taskplan \
  etc/init.d/cpufreq etc/init.d/qca-nss-ecm etc/init.d/taskplan etc/init.d/bootswitch \
  etc/init.d/qiyougamebooster etc/init.d/istore etc/uci-defaults/99-be6500-cloud-defaults \
  etc/uci-defaults/99-be6500-zz-cloud-defaults \
  lib/upgrade/platform.sh lib/upgrade/mmc.sh \
  usr/lib/libacl.so.1.1.2302 usr/lib/libacl.so.1 usr/lib/libacl.so \
  usr/lib/lua/luci/controller/cpufreq.lua usr/lib/lua/luci/controller/ecm.lua \
  usr/lib/lua/luci/controller/store.lua usr/lib/lua/luci/controller/qiyougamebooster.lua \
  www/luci-static/vantage/vantage.css www/luci-static/resources/view/bootswitch/overview.js \
  www/luci-static/resources/view/taskplan/scheduled.js usr/bin/boot-switch.sh; do
  [ -e "$WORK/rootfs-stable/$p" ] || { echo "missing overlay file: $p" >&2; exit 1; }
done
if grep -q 'set_engine auto' "$WORK/rootfs-stable/usr/sbin/be6500-qos-apply"; then
  echo "ERROR: be6500-qos-apply still resets ECM to auto" >&2
  exit 1
fi
if grep -qE 'network\.wan6\.disabled|dhcp\.lan\.(ra|dhcpv6)' "$WORK/rootfs-stable/etc/uci-defaults/99-be6500-zz-cloud-defaults"; then
  echo "ERROR: cloud finalizer still touches IPv6 settings" >&2
  exit 1
fi
[ -L "$WORK/rootfs-stable/bin/tar" ] || { echo "/bin/tar is not a symlink" >&2; exit 1; }
[ -L "$WORK/rootfs-stable/usr/lib/libacl.so.1" ] || { echo "libacl.so.1 is not a symlink" >&2; exit 1; }
[ -f "$REPO_ROOT/cloudbuild/repack_sysupgrade.py" ] || { echo "missing repack_sysupgrade.py" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required for sysupgrade repacking" >&2; exit 1; }

make_squashfs() {
  local src="$1" dst="$2"
  echo "==> mksquashfs $(basename "$src") -> $(basename "$dst")"
  rm -f "$dst"
  $SUDO mksquashfs "$src" "$dst" -noappend -comp "$COMP" -b "$BLOCK" -all-root -no-xattrs -no-progress >/dev/null
  if [ -n "$SUDO" ]; then
    $SUDO chown "$(id -u):$(id -g)" "$dst"
  fi
}

pack_image() {
  local root_sq="$1" out_file="$2"
  local pack="$WORK/pack-$(basename "$out_file" .bin)"
  rm -rf "$pack"
  mkdir -p "$pack"
  cp -a "$SYSDIR" "$pack/"
  local d="$pack/$(basename "$SYSDIR")"
  cp "$root_sq" "$d/root"
  local tmp="$out_file.tmp"
  (cd "$pack" && tar --format=ustar -cf "$tmp" "$(basename "$SYSDIR")/CONTROL" "$(basename "$SYSDIR")/kernel" "$(basename "$SYSDIR")/root")
  # OpenWrt's validate_firmware_image/platform_check_image requires a tar
  # directory entry (sysupgrade-jdcloud_be6500/) and an appended fwtool
  # metadata trailer (REQUIRE_IMAGE_METADATA=1). Without these LuCI rejects
  # the image with "Image metadata not present / Invalid sysupgrade archive".
  python3 "$REPO_ROOT/cloudbuild/repack_sysupgrade.py" "$tmp" "$out_file" \
    > "$WORK/$(basename "$out_file").repack.json"
  rm -f "$tmp"
  cat "$WORK/$(basename "$out_file").repack.json"
  tar -tf "$out_file" > "$WORK/$(basename "$out_file").tar-list.txt"
  grep -qx "$(basename "$SYSDIR")/" "$WORK/$(basename "$out_file").tar-list.txt"
  grep -qx "$(basename "$SYSDIR")/root" "$WORK/$(basename "$out_file").tar-list.txt"
  python3 - "$out_file" <<'PY'
import json
import struct
import sys

raw = open(sys.argv[1], "rb").read()
trailer = raw[-16:]
if trailer[:4] != b"FWx0":
    raise SystemExit("missing FWx0 fwtool metadata trailer")
trailer_size = struct.unpack(">I", trailer[12:16])[0]
meta_len = trailer_size - 24
if meta_len <= 0 or meta_len > len(raw) - 16:
    raise SystemExit("invalid fwtool metadata size")
meta = json.loads(raw[len(raw) - 16 - meta_len:len(raw) - 16].decode("utf-8"))
if meta.get("supported_devices") != ["jdcloud,be6500"]:
    raise SystemExit(f"unexpected supported_devices: {meta.get('supported_devices')}")
if meta.get("version", {}).get("board") != "jdcloud_be6500":
    raise SystemExit("unexpected metadata board")
print("fwtool metadata verified:", json.dumps(meta.get("version", {}), ensure_ascii=False))
PY
}

echo "==> Repacking stable squashfs + sysupgrade tar"
make_squashfs "$WORK/rootfs-stable" "$WORK/rootfs-stable.sq"
pack_image "$WORK/rootfs-stable.sq" "$OUT_DIR/$OUT_STABLE"

EXP_WRITTEN=0
if [ -n "$EXP_KO" ] && [ -s "$EXP_KO" ]; then
  echo "==> Checking experimental ecm.ko"
  VM="$(modinfo -F vermagic "$EXP_KO" | awk '{print $1" "$2" "$3" "$4" "$5}')"
  echo "experimental ecm vermagic: $VM"
  if [ "$VM" = "6.6.116+ SMP preempt mod_unload aarch64" ] && modinfo -F parm "$EXP_KO" | grep -q '^ecm_tun_sfe_offload'; then
    echo "==> Building experimental TUN/SFE ecm image"
    rm -rf "$WORK/rootfs-exp"
    # rootfs-stable contains /dev/console; preserve device nodes via sudo copy.
    $SUDO cp -a "$WORK/rootfs-stable" "$WORK/rootfs-exp"
    if [ -n "$SUDO" ]; then
      $SUDO chown -R "$(id -u):$(id -g)" "$WORK/rootfs-exp"
    fi
    MODDIR="$WORK/rootfs-exp/lib/modules/6.6.116+"
    mkdir -p "$MODDIR"
    if [ -f "$MODDIR/ecm.ko" ]; then
      cp -a "$MODDIR/ecm.ko" "$MODDIR/ecm.ko.stock"
    else
      echo "WARNING: stock ecm.ko not found at $MODDIR/ecm.ko; cannot store backup" >&2
    fi
    cp "$EXP_KO" "$MODDIR/ecm.ko"
    touch "$WORK/rootfs-exp/etc/be6500-ecm-tun-experiment"
    echo "experimental ecm.ko with generic TUN/TAP SFE fallback (ecm_tun_sfe_offload=1); original saved as ecm.ko.stock" \
      >> "$WORK/rootfs-exp/etc/be6500-cloud-build/features.txt"
    make_squashfs "$WORK/rootfs-exp" "$WORK/rootfs-exp.sq"
    pack_image "$WORK/rootfs-exp.sq" "$OUT_DIR/$OUT_EXP"
    EXP_WRITTEN=1
  else
    echo "WARNING: experimental ecm.ko failed compatibility checks; not included" >&2
  fi
else
  echo "==> No experimental ecm.ko supplied; building stable image only"
fi

echo "==> Writing checksums and build summary"
(
  cd "$OUT_DIR"
  sha256sum "$OUT_STABLE" > SHA256SUMS
  [ "$EXP_WRITTEN" = 1 ] && sha256sum "$OUT_EXP" >> SHA256SUMS
  cat > BUILD-SUMMARY.txt <<EOF
BE6500 cloud custom firmware build
==================================
Base image: ${BASE_TAG}
Base SHA256: ${BASE_SHA256}
Stable image: ${OUT_STABLE}
Experimental TUN/SFE image: $([ "$EXP_WRITTEN" = 1 ] && echo "$OUT_EXP" || echo "not built (ecm module unavailable)")
Source commit: ${GITHUB_SHA:-unknown}
Built UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)
Fix set included:
- stock dual-slot upgrade scripts (lib/upgrade/platform.sh + mmc.sh)
- sysupgrade directory entry + fwtool metadata trailer (Image metadata not present fix)
- U-Boot bootcmd read-length preflight guard (truncated FIT read fix)
- Vantage theme finalizer after base current-config snapshot
- cloud finalizer logger guard + IPKG_INSTROOT-safe source (set -e, no nounset; fixes S10boot rc=2)
- ECM acceleration_engine forced to sfe when empty/auto (fresh install fix)
- be6500-qos-apply patched: no ECM auto reset when no QoS limits configured
- pre-created rc.d symlinks so first-boot services start without a second reboot
- qiyou-tun-sfe converted to one-shot S98 helper (stops 5-second respawn loop)
- libacl.so.1 bundled for Qiyou GNU tar runtime
- factory partition MAC application (wan/lan/radio0/radio1/radio2)
- IPv6 left at base defaults (no first-boot IPv6 disable)
WARNING: Pre-release custom image built on top of upstream v84 kernels/modules.
Back up your current config/firmware before flashing. Verify SHA256 before flashing.
Experimental image replaces ecm.ko with a patched module; keep stock image available.
EOF
)
ls -lh "$OUT_DIR"
(cd "$OUT_DIR" && sha256sum -c SHA256SUMS)