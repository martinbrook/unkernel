#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# Phase 3: boot a kw_arm64 AOSP build on unkernel and report how far it got.
#
#   test/android/aosp-boot.sh PRODUCT_OUT [SECONDS]
#
# PRODUCT_OUT is out/target/product/kw_arm64 (or a copy of system.img,
# vendor.img, userdata.img, ramdisk.img and vendor_ramdisk.img). The
# console goes to ${KW_AOSP_LOG:-/tmp/kw-aosp}/console.log. SECONDS is the
# CLI timeout (default 900). Environment: CPUS (default 2), MEM in MiB
# (default 3072; RAM must stay below 4 GiB), EXTRA (more CLI options),
# KERNEL (a prebuilt unkernel.wasm bundle, for a checkout that has not
# built the kernel), ADB_PORT (default 5555: the host's 127.0.0.1 port
# bridged to adbd on the guest's vsock 5555, for `adb connect
# 127.0.0.1:5555`; 0 for none) and KW_CLI (default: node js/cli.ts, which
# runs without node_modules on Node 23.6 or later; else npx -y unkernel).
# Exit 0 when every milestone was seen.
set -uo pipefail

cd "$(dirname "$0")/../.."
p="${1:?usage: $0 PRODUCT_OUT [SECONDS]}"
timeout="${2:-900}"
out="${KW_AOSP_LOG:-/tmp/kw-aosp}"
mkdir -p "$out"
out=$(realpath "$out")

for f in system.img vendor.img userdata.img ramdisk.img vendor_ramdisk.img; do
	[ -s "$p/$f" ] || { echo "missing $p/$f" >&2; exit 2; }
done
# Sparse images (magic 0xed26ff3a) have to be expanded for kwblk
sparse() { [ "$(od -An -tx4 -N4 "$1" | tr -d ' ')" = ed26ff3a ]; }
data="$out/userdata.raw"
if sparse "$p/userdata.img"; then
	simg2img "$p/userdata.img" "$data" || exit 1
else
	cp --sparse=always "$p/userdata.img" "$data"
fi
for f in system vendor; do
	if sparse "$p/$f.img"; then
		simg2img "$p/$f.img" "$out/$f.raw" || exit 1
	else
		ln -sf "$(realpath "$p/$f.img")" "$out/$f.raw"
	fi
done
# Both ramdisks as one initrd, the generic one first. AOSP may compress them
# with lz4 (legacy format, which the kernel doesn't read: RD_LZ4 is off), so
# unpack each to plain cpio and join those.
: >"$out/initrd.cpio"
for f in ramdisk vendor_ramdisk; do
	case "$(od -An -tx1 -N4 "$p/$f.img" | tr -d ' ')" in
	1f8b*) gzip -dc "$p/$f.img" ;;
	02214c18|04224d18) lz4 -dc "$p/$f.img" ;;
	303730*) cat "$p/$f.img" ;;
	*) echo "$f.img: unknown format $(od -An -tx1 -N4 "$p/$f.img")" >&2; exit 2 ;;
	esac >>"$out/initrd.cpio" || { echo "$f.img: unpack failed" >&2; exit 1; }
done
if command -v cpio >/dev/null && ! cpio -it <"$out/initrd.cpio" 2>/dev/null | grep -qx init; then
	echo "warning: no /init in the generic ramdisk" >&2
fi

cmdline="console=hvc0 rdinit=/init androidboot.hardware=kw androidboot.selinux=permissive androidboot.console=hvc0 printk.devkmsg=on"
node_strips_types() { node -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 23 || (a === 23 && b >= 6) ? 0 : 1)' 2>/dev/null; }
if [ -n "${KW_CLI:-}" ]; then cli=($KW_CLI)
elif [ -d node_modules ] || node_strips_types; then cli=(node js/cli.ts)
else cli=(npx -y unkernel@latest); fi
fwd=(); [ "${ADB_PORT:-5555}" != 0 ] && fwd=(--forward "${ADB_PORT:-5555}:vsock:5555")
# npx inside this checkout would pick the local package (no bin), so run the
# CLI from the log directory; every path below is absolute
clidir=$PWD; [ "${cli[0]}" = npx ] && clidir=$out
kernel=(); [ -n "${KERNEL:-}" ] && kernel=(--kernel "$(realpath "$KERNEL")")
(cd "$clidir" && exec "${cli[@]}" "${kernel[@]}" --initrd "$out/initrd.cpio" \
	--disk "$out/system.raw:ro" --disk "$out/vendor.raw:ro" --disk "$data" \
	--append "$cmdline" --mem "${MEM:-3072}" --cpus "${CPUS:-2}" \
	--timeout "$timeout" "${fwd[@]}" ${EXTRA:-}) >"$out/console.log" 2>&1 </dev/null
rc=$?

fails=0
check() {
	if grep -aqE "$2" "$out/console.log"; then echo "ok    $1"; else echo "MISS  $1"; fails=$((fails + 1)); fi
}
check "first-stage init"   'init: init first stage started'
check "first-stage mount"  'init: Switching root to|init: \[libfs_mgr\].*mounted /system|init: init second stage started'
check "second-stage init"  'init: init second stage started'
check "SELinux policy"     'init: Loading SELinux policy|SELinux: policy loaded|avc:  denied'
check "servicemanager"     'init: starting service .servicemanager.'
check "logd"               'init: starting service .logd.'
check "adbd"               'init: starting service .adbd.'
echo "== CLI exit $rc, $fails milestone(s) missing; console in $out/console.log"
grep -aE 'init: .*(crash|Service .* exited|Unable|fail)' "$out/console.log" | head -15
[ "$fails" -eq 0 ]
