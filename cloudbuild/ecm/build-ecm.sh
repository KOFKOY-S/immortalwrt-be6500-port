#!/usr/bin/env bash
# Best-effort build of an experimental ecm.ko with generic TUN/TAP SFE support.
# Runs on ubuntu-24.04 with gcc-aarch64-linux-gnu 13.3.0 (matching OpenWrt GCC 13.3.0).
set -euo pipefail

REPO_ROOT="${1:?repo root}"
WORK="${2:-$RUNNER_TEMP/ecm-build}"
mkdir -p "$WORK"
cd "$WORK"

KERNEL_SHA="16f31b0750888769b5418c1f32f2cd385b09972d"
ECM_SHA="5997ffd40deef3ee6788a411bd3a06dbb5beb784"
SFE_SHA="4b1a99a929147e70d3256a7b20f814f23bc270b2"
PPE_SHA="01fa40d7b234e09f1722a938375e617851a5fc1a"

fetch() {
  local url="$1" out="$2" hash="$3"
  if [ ! -s "$out" ]; then
    echo "Downloading $(basename "$out") ..."
    curl -fL --retry 5 --retry-delay 3 --connect-timeout 30 -o "$out" "$url"
  fi
  echo "$hash  $out" | sha256sum -c -
}

fetch "https://codeload.github.com/CodeLinaro-mirror/qsdk_oss_lklm_qca-nss-ecm/tar.gz/$ECM_SHA" "$WORK/nss-ecm.tar.gz" "45eddbe4fde550502335a67317c41663298940d6dd4bf0e0c9cba171f32da5f9"
fetch "https://codeload.github.com/CodeLinaro-mirror/qsdk_oss_lklm_shortcut-fe/tar.gz/$SFE_SHA" "$WORK/nss-sfe.tar.gz" "255024edd7bca2aac18157a35460407c52b12555204eddf8d58851c08398829f"
fetch "https://codeload.github.com/CodeLinaro-mirror/qsdk_oss_lklm_nss-ppe/tar.gz/$PPE_SHA" "$WORK/nss-ppe.tar.gz" "3334734c281dd9a4092e4817db7f1e2a949cb4619a004ff6bdbfa86b3f7ba300"

# QSDK kernel source is large; fetch it once per job.
if [ ! -f "$WORK/linux/Makefile" ]; then
  echo "Downloading QSDK 14 kernel source ..."
  curl -fL --retry 5 --retry-delay 5 --connect-timeout 30 -o "$WORK/kernel.tar.gz" \
    "https://codeload.github.com/CodeLinaro-mirror/qsdk_oss_kernel_linux-ipq-6.6/tar.gz/$KERNEL_SHA"
  mkdir -p "$WORK/linux"
  tar -xzf "$WORK/kernel.tar.gz" -C "$WORK/linux" --strip-components=1
  rm -f "$WORK/kernel.tar.gz"
fi

rm -rf "$WORK/ecm-src" "$WORK/sfe-src" "$WORK/ppe-src" "$WORK/include"
mkdir -p "$WORK/ecm-src" "$WORK/sfe-src" "$WORK/ppe-src" "$WORK/include/qca-nss-ppe" "$WORK/include/qca-nss-sfe"
tar -xzf "$WORK/nss-ecm.tar.gz" -C "$WORK/ecm-src" --strip-components=1
tar -xzf "$WORK/nss-sfe.tar.gz" -C "$WORK/sfe-src" --strip-components=1
tar -xzf "$WORK/nss-ppe.tar.gz" -C "$WORK/ppe-src" --strip-components=1

# Apply the experimental TUN/SFE patch.
(
  cd "$WORK/ecm-src"
  patch -p1 < "$REPO_ROOT/cloudbuild/ecm/003-tun-sfe-offload.patch"
)

# Stage headers the way qca-nss-ppe/qca-nss-sfe OpenWrt packages install them.
cp -f "$WORK/ppe-src"/drv/exports/*.h "$WORK/include/qca-nss-ppe/" 2>/dev/null || true
cp -f "$WORK/ppe-src"/exports/*.h "$WORK/include/qca-nss-ppe/" 2>/dev/null || true
if [ -d "$WORK/ppe-src/nss_debug/exports" ]; then
  cp -f "$WORK/ppe-src"/nss_debug/exports/*.h "$WORK/include/qca-nss-ppe/" 2>/dev/null || true
fi
cp -f "$WORK/sfe-src"/exports/*.h "$WORK/include/qca-nss-sfe/" 2>/dev/null || true
# Some ECM headers use bare includes for sfe_api.h / ppe_*.h.
cp -f "$WORK/sfe-src"/exports/*.h "$WORK/include/qca-nss-ppe/" 2>/dev/null || true

# CodeLinaro's GitHub source mirror omits a few vendor subdirectories (e.g.
# drivers/bus/mhi/clients, drivers/power/qcom) whose Kconfig files are still
# sourced by their parent Kconfig. Create empty placeholders for every missing
# statically-named Kconfig source so olddefconfig can proceed.
python3 - "$WORK/linux" <<'PY'
import os, re, sys
root = sys.argv[1]
pat = re.compile(r'^\s*(source|rsource|osource)\s+"([^"]+)"', re.M)
skip_dirs = {'.git', 'Documentation', 'tools', 'samples'}
created = 0
for _ in range(8):
    changed = False
    for dirpath, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if d not in skip_dirs]
        for fn in files:
            if fn != 'Kconfig' and not fn.startswith('Kconfig.'):
                continue
            path = os.path.join(dirpath, fn)
            try:
                text = open(path, 'r', errors='ignore').read()
            except OSError:
                continue
            for m in pat.finditer(text):
                kind, ref = m.group(1), m.group(2).strip()
                if '$' in ref or ref.startswith('/'):
                    continue
                if kind == 'rsource':
                    target = os.path.normpath(os.path.join(dirpath, ref))
                else:
                    target = os.path.normpath(os.path.join(root, ref))
                if not os.path.exists(target):
                    os.makedirs(os.path.dirname(target), exist_ok=True)
                    open(target, 'w').close()
                    print('[kconfig] placeholder for missing source:', os.path.relpath(target, root))
                    created += 1
                    changed = True
    if not changed:
        break
print('[kconfig] placeholders created:', created)
PY

# CodeLinaro's GitHub source mirror is also missing this QSDK-added header even
# though include/net/netfilter/nf_conntrack.h includes it unconditionally.
# The definition matches the QSDK 6.6 OpenWrt feed file (struct nf_ct_esp is
# 8 bytes and is absorbed by the much larger nf_conntrack_proto union).
mkdir -p "$WORK/linux/include/net/netfilter"
if [ ! -f "$WORK/linux/include/net/netfilter/nf_conntrack_proto_esp.h" ]; then
cat > "$WORK/linux/include/net/netfilter/nf_conntrack_proto_esp.h" <<'HDR'
/* SPDX-License-Identifier: GPL-2.0 */
#ifndef _CONNTRACK_PROTO_ESP_H
#define _CONNTRACK_PROTO_ESP_H
#include <asm/byteorder.h>
#include <net/netfilter/nf_conntrack_tuple.h>

/* ESP PROTOCOL HEADER */

struct esphdr {
	__u32 spi;
};

struct nf_ct_esp {
	__u32 l_spi, r_spi;
};

void nf_ct_esp_pernet_flush(struct net *net);

void destroy_esp_conntrack_entry(struct nf_conn *ct);

bool esp_pkt_to_tuple(const struct sk_buff *skb, unsigned int dataoff,
		      struct net *net, struct nf_conntrack_tuple *tuple);

bool nf_ct_esp_manip_packet(struct sk_buff *skb, const struct nf_conntrack_tuple *tuple, int maniptype);
#endif /* _CONNTRACK_PROTO_ESP_H */
HDR
fi

# Another QSDK 6.6 OpenWrt feed header not present in the GitHub kernel mirror.
# Source: wireless-broadband-alliance/wlan-ap feeds/qca-wifi-7/ipq53xx/files-6.6.
# Router config has CONFIG_NF_CONNTRACK_DSCPREMARK_EXT disabled, so the helper
# always returns NULL; only the struct/constants are needed to compile ECM.
if [ ! -f "$WORK/linux/include/net/netfilter/nf_conntrack_dscpremark_ext.h" ]; then
cat > "$WORK/linux/include/net/netfilter/nf_conntrack_dscpremark_ext.h" <<'HDR'
/*
 **************************************************************************
 * Copyright (c) 2014-2015, The Linux Foundation. All rights reserved.
 * Copyright (c) 2023-2024, Qualcomm Innovation Center, Inc. All rights reserved.
 * Permission to use, copy, modify, and/or distribute this software for
 * any purpose with or without fee is hereby granted, provided that the
 * above copyright notice and this permission notice appear in all copies.
 *
 * THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
 * WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
 * MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
 * ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
 * WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
 * ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT
 * OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
 **************************************************************************
 */

/* DSCP remark conntrack extension APIs. */

#ifndef _NF_CONNTRACK_DSCPREMARK_H
#define _NF_CONNTRACK_DSCPREMARK_H
#include <net/netfilter/nf_conntrack.h>
#include <net/netfilter/nf_conntrack_extend.h>

/* Rule flags */
#define NF_CT_DSCPREMARK_EXT_DSCP_RULE_VALID 0x1

/* Rule validity */
#define NF_CT_DSCPREMARK_EXT_RULE_VALID 0x1
#define NF_CT_DSCPREMARK_EXT_RULE_NOT_VALID 0x0

/* Which QoS features are set flags */
#define NF_CT_DSCPREMARK_EXT_PRIO 0x1
#define NF_CT_DSCPREMARK_EXT_DSCP 0x2
#define NF_CT_DSCPREMARK_EXT_IGS_QOS 0x4
#define NF_CT_DSCPREMARK_EXT_MARK 0x8
#define NF_CT_DSCPREMARK_EXT_SAWF 0x10

/*
 * DSCP remark conntrack extension structure.
 */
struct nf_ct_dscpremark_ext {
	__u32 flow_priority;	/* Original direction packet priority */
	__u32 reply_priority;	/* Reply direction packet priority */
	__u32 flow_mark;	/* Original direction packet mark */
	__u32 reply_mark;	/* Reply direction packet mark */
	__u32 flow_sawf_meta;	/* Original direction SAWF meta info */
	__u32 return_sawf_meta;	/* Reply direction SAWF meta info */
	__u16 igs_flow_qos_tag;	/* Original direction ingress packet priority */
	__u16 igs_reply_qos_tag;	/* Reply direction ingress packet priority */
	__u8 flow_dscp;		/* IP DSCP value for original direction */
	__u8 reply_dscp;	/* IP DSCP value for reply direction */
	__u8 flow_int_pri;	/* Original direction packet int_pri */
	__u8 reply_int_pri;	/* Reply direction packet int_pri */
	__u16 rule_flags;	/* Rule Validity flags */
	__u16 flow_set_flags;	/* Original direction set flags */
	__u16 return_set_flags;	/* Reply direction set flags */
};

/*
 * nf_ct_dscpremark_ext_find()
 *	Finds the extension data of the conntrack entry if it exists.
 */
static inline struct nf_ct_dscpremark_ext *
nf_ct_dscpremark_ext_find(const struct nf_conn *ct)
{
#ifdef CONFIG_NF_CONNTRACK_DSCPREMARK_EXT
	return nf_ct_ext_find(ct, NF_CT_EXT_DSCPREMARK);
#else
	return NULL;
#endif
}

/*
 * nf_ct_dscpremark_ext_add()
 *	Adds the extension data to the conntrack entry.
 */
static inline
struct nf_ct_dscpremark_ext *nf_ct_dscpremark_ext_add(struct nf_conn *ct,
						      gfp_t gfp)
{
#ifdef CONFIG_NF_CONNTRACK_DSCPREMARK_EXT
	struct nf_ct_dscpremark_ext *ncde;

	ncde = nf_ct_ext_add(ct, NF_CT_EXT_DSCPREMARK, gfp);
	if (!ncde)
		return NULL;

	return ncde;
#else
	return NULL;
#endif
};

#ifdef CONFIG_NF_CONNTRACK_DSCPREMARK_EXT
extern int nf_conntrack_dscpremark_ext_set_dscp_rule_valid(struct nf_conn *ct);
extern int nf_conntrack_dscpremark_ext_get_dscp_rule_validity(struct nf_conn *ct);
#else
/* Router kernel has CONFIG_NF_CONNTRACK_DSCPREMARK_EXT disabled; provide
 * no-op stubs so ECM's (unreachable, dscpcte==NULL) call compiles and does
 * not create an unresolved symbol dependency. */
static inline int nf_conntrack_dscpremark_ext_set_dscp_rule_valid(struct nf_conn *ct)
{
	return 0;
}
static inline int nf_conntrack_dscpremark_ext_get_dscp_rule_validity(struct nf_conn *ct)
{
	return NF_CT_DSCPREMARK_EXT_RULE_NOT_VALID;
}
#endif /* CONFIG_NF_CONNTRACK_DSCPREMARK_EXT */

#endif /* _NF_CONNTRACK_DSCPREMARK_H */
HDR
fi

# QSDK 6.6 feed header for NPTv6 conntrack extension (same wlan-ap source).
# Router config has CONFIG_NF_CONNTRACK_NPTV6_EXT disabled.
if [ ! -f "$WORK/linux/include/net/netfilter/nf_conntrack_nptv6_ext.h" ]; then
cat > "$WORK/linux/include/net/netfilter/nf_conntrack_nptv6_ext.h" <<'HDR'
/*
 * Copyright (c) 2024 Qualcomm Innovation Center, Inc. All rights reserved.
 *
 * Permission to use, copy, modify, and/or distribute this software for any
 * purpose with or without fee is hereby granted, provided that the above
 * copyright notice and this permission notice appear in all copies.
 *
 * THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
 * WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
 * MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
 * ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
 * WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
 * ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
 * OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
 */

/* NPTv6 conntrack extension APIs. */

#ifndef _NF_CONNTRACK_NPTV6_EXT_H
#define _NF_CONNTRACK_NPTV6_EXT_H
#include <net/netfilter/nf_conntrack.h>
#include <net/netfilter/nf_conntrack_extend.h>
#include <net/netfilter/nf_nat.h>

#define NF_CT_NPTV6_EXT_SNPT	0x1
#define NF_CT_NPTV6_EXT_DNPT	0x2

/*
 * NPTv6 Conntrack Extension Structure
 */
struct nf_ct_nptv6_ext {
	__u32 src_pfx[4];	/* Source prefix of the translator */
	__u32 dst_pfx[4];	/* Destination prefix of the translator */
	__u16 nptv6_flags;	/* Flags used by the translator */
	__u8 src_pfx_len;	/* Source Prefix length */
	__u8 dst_pfx_len;	/* Destination Prefix length */
};

/*
 * nf_ct_nptv6_ext_find()
 *	Finds the extension data of the conntrack entry if it exists.
 */
static inline struct nf_ct_nptv6_ext *nf_ct_nptv6_ext_find(const struct nf_conn *ct)
{
#ifdef CONFIG_NF_CONNTRACK_NPTV6_EXT
	return nf_ct_ext_find(ct, NF_CT_EXT_NPTV6);
#else
	return NULL;
#endif
}

/*
 * nf_ct_nptv6_ext_add()
 *	Adds the extension data to the conntrack entry.
 */
static inline struct nf_ct_nptv6_ext *nf_ct_nptv6_ext_add(struct nf_conn *ct, gfp_t gfp)
{
#ifdef CONFIG_NF_CONNTRACK_NPTV6_EXT
	return nf_ct_ext_add(ct, NF_CT_EXT_NPTV6, gfp);
#else
	return NULL;
#endif
}

#ifdef CONFIG_NF_CONNTRACK_NPTV6_EXT
extern int nf_conntrack_nptv6_ext_set_snpt(struct nf_conn *ct, struct nf_npt_info *npt);
extern int nf_conntrack_nptv6_ext_set_dnpt(struct nf_conn *ct, struct nf_npt_info *npt);
#endif
#endif /* _NF_CONNTRACK_NPTV6_EXT_H */
HDR
fi

# Prepare the kernel build tree with the exact config dump from the running router.
cp "$REPO_ROOT/cloudbuild/ecm/kernel.config" "$WORK/linux/.config"
(
  cd "$WORK/linux"
  export ARCH=arm64
  export CROSS_COMPILE=aarch64-linux-gnu-
  export LOCALVERSION=+
  # Keep LOCALVERSION_AUTO off so the module vermagic stays exactly 6.6.116+.
  scripts/config --disable LOCALVERSION_AUTO || true
  make olddefconfig
  make -j"$(nproc)" modules_prepare
  rel="$(cat include/config/kernel.release)"
  echo "Prepared kernel release: $rel"
  if [ "$rel" != "6.6.116+" ]; then
    echo "ERROR: kernel release $rel != 6.6.116+" >&2
    exit 1
  fi
)

# Build only the ECM module tree (examples included by upstream Makefile).
(
  cd "$WORK/linux"
  make -j"$(nproc)" \
    ARCH=arm64 \
    CROSS_COMPILE=aarch64-linux-gnu- \
    LOCALVERSION=+ \
    M="$WORK/ecm-src" \
    EXTRA_CFLAGS="-I$WORK/include/qca-nss-ppe -I$WORK/include/qca-nss-sfe" \
    KBUILD_MODPOST_WARN=1 \
    SoC=ipq53xx \
    ECM_FRONT_END_PPE_ENABLE=y \
    ECM_FRONT_END_SFE_ENABLE=y \
    ECM_FRONT_END_PPE_QOS_ENABLE=y \
    ECM_IPV6_ENABLE=y \
    ECM_NON_PORTED_SUPPORT_ENABLE=y \
    ECM_INTERFACE_VLAN_ENABLE=y \
    ECM_CLASSIFIER_MARK_ENABLE=y \
    ECM_CLASSIFIER_DSCP_ENABLE=y \
    ECM_CLASSIFIER_PCC_ENABLE=y \
    ECM_CLASSIFIER_WIFI_ENABLE=y \
    ECM_MULTICAST_ENABLE=n \
    ECM_INTERFACE_PPPOE_ENABLE=y \
    ECM_INTERFACE_PPP_ENABLE=y \
    ECM_INTERFACE_DSA_ENABLE=n \
    ECM_INTERFACE_SKIP_ACCEL_ENABLE=y \
    ECM_INTERFACE_OVPN_ENABLE=y \
    modules
)

KO="$WORK/ecm-src/ecm.ko"
[ -s "$KO" ] || { echo "ecm.ko not produced" >&2; exit 1; }
mkdir -p "$WORK/out"
cp "$KO" "$WORK/out/ecm.ko"
modinfo "$WORK/out/ecm.ko" | tee "$WORK/out/ecm.modinfo"
vm="$(modinfo -F vermagic "$WORK/out/ecm.ko" | awk '{print $1" "$2" "$3" "$4" "$5}')"
echo "Vermagic: $vm"
case "$vm" in
  "6.6.116+ SMP preempt mod_unload aarch64") ;;
  *) echo "ERROR: unexpected vermagic: $vm" >&2; exit 1 ;;
esac
modinfo -F parm "$WORK/out/ecm.ko" | grep -q '^ecm_tun_sfe_offload' || {
  echo "ERROR: ecm_tun_sfe_offload parameter missing" >&2
  exit 1
}
echo "Experimental ECM module built successfully."