#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# The GNOME OS image: vendor/build/distro/gnomeos.erofs, the read-only root
# that the base initramfs mounts under the root overlay. GNOME OS boots from
# a UKI whose initrd verifies /usr (dm-verity), makes the root with
# systemd-repart (btrfs, LUKS on a TPM2) and /etc from a confext; none of
# that exists here. So the build flattens GNOME OS's /usr into a whole root
# instead, and the base's init execs systemd from it:
#
#   /usr                      the pinned sysupdate /usr image (pins.sh) as it
#                             is, but /usr/lib/modules and /usr/lib/firmware
#                             (unkernel's kernel is in the bundle)
#   /bin /sbin /lib /lib64    links into /usr, where /usr has them
#   /usr/sbin and the like    directories of links where the image has a
#                             link and the kw layer a directory (below)
#   /etc                      the base config confext's etc
#                             (/usr/lib/confexts/gnomeos-base-config/etc),
#                             copied, then rootfs/etc (the kw units, below)
#   /var /home /root /srv ... empty directories; systemd-tmpfiles fills them
#                             at boot
#   /sbin/init                GNOME OS's (-> systemd); default.target is
#                             multi-user.target (no GDM yet)
#   /etc/systemd/system       kw-rc (the kw layer's rc), kw-net (DHCP, the
#                             kw layer's net), kw-console (kwtty login on
#                             hvc0, in place of serial-getty), kwtty-serve;
#                             masked: what needs a UKI, a TPM or a GPT disk
#                             (repart, sysupdate, the encryption services,
#                             pcrlock, confext/sysext merges), NetworkManager
#                             (kw-net has the link), and what this kernel
#                             cannot run: auditd (no audit), firewalld (no
#                             nf_tables), qrtr-ns and tqftpserv (no
#                             AF_QIPCRTR; tqftpserv-populate-readwrite waits
#                             for a "persist" partition), plymouth (no DRM)
#   /etc/environment.d        90-kw-cursor.conf: mutter draws a software
#                             cursor (the page's virtio-gpu ignores the
#                             cursor queue)
#   /usr/lib/kw-distro        "gnomeos"
#
# The conversion of the upstream EROFS image (LZ4 with big physical
# clusters, which this kernel cannot read: lib/image.sh) into a tarball with
# its owners and modes extracts it with the pinned fsck.erofs as root
# (sudo -n), once per version, into $dl/gnomeos-<version>-arm64.tar.gz;
# GNOMEOS_TARBALL=file skips it. The image is then repacked with zstd like
# the other distros. File capabilities (security.capability xattrs) are not
# carried (mktree.py has no xattrs). Only the erofs format: an ext4 image of
# several GiB is no use to the page.
set -euo pipefail

# zstd level 9, not image.sh's 15 (set before image.sh is sourced, which
# fills in its default): mkfs.erofs compresses the packed inode of
# -Efragments (the tails and small files of all of /usr) on one thread, which
# at level 15 takes about 27 of its 30 minutes here; level 9 takes 4.7
# minutes in all, for a 2.9% bigger image (1388.6 MiB, not 1349.8).
export KW_EROFS_COMPRESS="${KW_EROFS_COMPRESS:-zstd,level=9}"

. "$(dirname "$0")/../../lib/env.sh"   # root, build, guest, dl, base_bundle, fetch_verified
. "$guest/lib/stage.sh"                # distro_unpack, install_tree, install_common
. "$guest/lib/image.sh"                # distro_images, distro_out
. "$guest/distro/gnomeos/pins.sh"      # GNOMEOS_*
umask 022
here="$guest/distro/gnomeos"
export KW_DISTRO_FORMATS=erofs

case $GNOMEOS_SHA256 in @*) echo "gnomeos: pins.sh is not filled in" >&2; exit 1 ;; esac

# --- the upstream /usr as a tarball ------------------------------------------------
if [ -z "${GNOMEOS_TARBALL:-}" ]; then
	GNOMEOS_TARBALL="$dl/gnomeos-$GNOMEOS_VERSION-arm64.tar.gz"
	if [ ! -s "$GNOMEOS_TARBALL" ]; then
		sudo -n true 2>/dev/null ||
			{ echo "gnomeos: converting the upstream image needs root (sudo -n), or GNOMEOS_TARBALL=file" >&2; exit 1; }
		zst="$dl/$GNOMEOS_USR_NAME"
		fetch_verified "$GNOMEOS_URL" "$zst" "$GNOMEOS_SHA256"
		bin=$("$guest/tools/erofs-utils.sh")
		tmp="$distro_out/gnomeos-usr.tmp"
		sudo rm -rf "$tmp"
		mkdir -p "$tmp/root"   # fsck.erofs --extract makes only the last directory
		zstd -d -q -f -T0 -o "$tmp/usr.raw" "$zst"
		sudo "$bin/fsck.erofs" --extract="$tmp/root/usr" --preserve "$tmp/usr.raw"
		rm -f "$tmp/usr.raw"
		gz=gzip
		command -v pigz >/dev/null && gz=pigz
		sudo tar --numeric-owner --sort=name -C "$tmp/root" -I "$gz" -cf "$GNOMEOS_TARBALL.part" usr
		sudo chown "$(id -u):$(id -g)" "$GNOMEOS_TARBALL.part"
		sudo rm -rf "$tmp"
		mv "$GNOMEOS_TARBALL.part" "$GNOMEOS_TARBALL"
	fi
fi
export GNOMEOS_TARBALL

distro_unpack gnomeos GNOMEOS   # $stage

# --- the root around /usr ---------------------------------------------------------
rm -rf "$stage/usr/lib/modules" "$stage/usr/lib/firmware"
for d in bin sbin lib lib64; do
	if [ -L "$stage/usr/$d" ]; then
		t=$(readlink "$stage/usr/$d")   # e.g. usr/sbin -> bin: /sbin -> usr/bin
		case $t in /*) ln -sfn "${t#/}" "$stage/$d" ;; *) ln -sfn "usr/$t" "$stage/$d" ;; esac
	elif [ -d "$stage/usr/$d" ]; then
		ln -sfn "usr/$d" "$stage/$d"
	fi
done
for d in dev proc sys run tmp var home root srv mnt opt media efi boot; do mkdir -p "$stage/$d"; done
chmod 1777 "$stage/tmp"
chmod 700 "$stage/root"
etc="$stage/usr/lib/confexts/gnomeos-base-config/etc"
[ -d "$etc" ] || { echo "gnomeos: no $etc (has GNOME OS moved its /etc?)" >&2; exit 1; }
cp -a "$etc" "$stage/etc"
rm -rf "$stage/etc/extension-release.d"
: > "$stage/etc/machine-id"
# A file of its own: kw-net's udhcpc writes it (it may be a link to
# systemd-resolved's stub).
rm -f "$stage/etc/resolv.conf"
: > "$stage/etc/resolv.conf"
[ -e "$stage/sbin/init" ] || { echo "gnomeos: no /sbin/init in the image" >&2; exit 1; }

install_tree "$here/rootfs" "$stage"
install_common "$stage"
w="$stage/etc/systemd/system"
ln -sfn /usr/lib/systemd/system/multi-user.target "$w/default.target"
for u in systemd-repart.service enable-encryption.service disable-encryption.service \
	systemd-sysupdate.service systemd-sysupdate.timer systemd-sysupdate-reboot.service \
	systemd-sysupdate-reboot.timer systemd-sysupdated.service \
	systemd-pcrlock-make-policy.service systemd-pcrextend.socket systemd-pcrphase.service \
	systemd-pcrphase-sysinit.service systemd-pcrmachine.service systemd-pcrfs-root.service \
	systemd-tpm2-setup.service systemd-tpm2-setup-early.service \
	systemd-confext.service systemd-sysext.service systemd-firstboot.service \
	gnomeos-installer.service serial-getty@hvc0.service \
	NetworkManager.service NetworkManager-wait-online.service \
	auditd.service firewalld.service qrtr-ns.service tqftpserv.service \
	tqftpserv-populate-readwrite.service plymouth-start.service plymouth-quit.service \
	plymouth-quit-wait.service plymouth-read-write.service plymouth-switch-root.service; do
	ln -sfn /dev/null "$w/$u"
done
mkdir -p "$w/multi-user.target.wants"
for u in kw-rc.service kw-net.service kw-console.service kwtty-serve.service; do
	ln -sfn "../$u" "$w/multi-user.target.wants/$u"
done

# Where the kw layer (the base's /kw/layer, above this image in the root
# overlay) has a directory that is a symlink here, the layer's directory
# hides the link and all behind it: /usr/sbin -> bin left only kw-overlay
# in /usr/sbin (accountsservice's /usr/sbin/useradd: "No such file or
# directory"), usr/share/vulkan/icd.d only the kw layer's ICD. Each such
# link becomes a directory of links to its entries, which the overlay
# merges with the layer's.
layer="$base_out/base-root/kw/layer"
[ -d "$layer" ] || { echo "gnomeos: no $layer (kernel/build.sh base)" >&2; exit 1; }
while IFS= read -r d; do
	p="$stage/$d"
	[ -L "$p" ] || continue
	t=$(readlink "$p")
	case $t in /*) src="$stage$t" rel="$t" ;; *) src="${p%/*}/$t" rel="../$t" ;; esac
	[ -d "$src" ] || { echo "gnomeos: /$d links to $t, not a directory" >&2; exit 1; }
	rm "$p"
	mkdir "$p"
	for e in "$src"/* "$src"/.[!.]*; do
		[ -e "$e" ] || [ -L "$e" ] || continue
		ln -s "$rel/${e##*/}" "$p/${e##*/}"
	done
done < <(cd "$layer" && find . -mindepth 1 -type d -printf '%P\n' | sort)
left=$(cd "$layer" && find . -mindepth 1 -type d -printf '%P\n' | while IFS= read -r d; do [ ! -L "$stage/$d" ] || echo "/$d"; done)
[ -z "$left" ] || { echo "gnomeos: links the kw layer's directories would hide: $left" >&2; exit 1; }

distro_images gnomeos "$stage" "$GNOMEOS_TARBALL" "gnomeos-$GNOMEOS_VERSION"
