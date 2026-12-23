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
# Symlinks required by OpenWrt packages that use alternatives.
mkdir -p "$WORK/rootfs-stable/bin"
ln -sfn /usr/libexec/tar-gnu "$WORK/rootfs-stable/bin/tar"
ln -sfn /usr/libexec/stty-coreutils "$WORK/rootfs-stable/bin/stty"

mkdir -p "$WORK/rootfs-stable/etc/be6500-cloud-build"
cat > "$WORK/rootfs-stable/etc/be6500-cloud-build/features.txt" <<'EOF'
CPU 性能优化调节 (cpufreq)
iStore 市场 (luci-app-store + taskd + linkease)
服务 -> 定时计划 (taskplan)
系统 -> 系统切换 (bootswitch)
网络 -> ECM 硬件加速设置 (sfe engine)
Vantage 主题 1.4.1
奇游联机宝加速器插件 (qiyougamebooster, 运行时按需下载)
Qiyou TUN SFE fast-xmit helper (software SFE path, experimental ECM module is a separate optional image)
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
  usr/lib/lua/luci/controller/cpufreq.lua usr/lib/lua/luci/controller/ecm.lua \
  usr/lib/lua/luci/controller/store.lua usr/lib/lua/luci/controller/qiyougamebooster.lua \
  www/luci-static/vantage/vantage.css www/luci-static/resources/view/bootswitch/overview.js \
  www/luci-static/resources/view/taskplan/scheduled.js usr/bin/boot-switch.sh; do
  [ -e "$WORK/rootfs-stable/$p" ] || { echo "missing overlay file: $p" >&2; exit 1; }
done
[ -L "$WORK/rootfs-stable/bin/tar" ] || { echo "/bin/tar is not a symlink" >&2; exit 1; }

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
  (cd "$pack" && tar --format=ustar -cf "$out_file.tmp" "$(basename "$SYSDIR")/CONTROL" "$(basename "$SYSDIR")/kernel" "$(basename "$SYSDIR")/root")
  mv "$out_file.tmp" "$out_file"
  tar -tf "$out_file" > "$WORK/$(basename "$out_file").tar-list.txt"
  grep -qx "$(basename "$SYSDIR")/root" "$WORK/$(basename "$out_file").tar-list.txt"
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
WARNING: Pre-release custom image built on top of upstream v84 kernels/modules.
Back up your current config/firmware before flashing. Verify SHA256 before flashing.
Experimental image replaces ecm.ko with an unverified patch; keep stock image available.
EOF
)
ls -lh "$OUT_DIR"
(cd "$OUT_DIR" && sha256sum -c SHA256SUMS)