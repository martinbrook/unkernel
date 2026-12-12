#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# The Sailfish OS image: vendor/build/distro/sailfish.erofs, the read-only
# root that the base initramfs mounts under the root overlay, and
# sailfish.packages next to it (mic's list: NAME.ARCH VERSION-RELEASE of
# every package in it). Sailfish OS for a native port: Jolla's aarch64 packages
# of the release in pins.sh, with no droid-hal and no libhybris (the build
# fails if any package's name says otherwise), installed by mic from
# sailfish.ks:
#
#   mic                       the Platform SDK chroot of the same release
#                             (pins.sh), extracted as root (sudo -n) into
#                             vendor/sailfish/sdk once, with its own mic and
#                             qemu-usermode; aarch64 scriptlets run through
#                             the host's binfmt_misc entry for qemu-aarch64
#                             (Debian: qemu-user-static, with the F flag, so
#                             that it works in a chroot)
#   kw-adaptation             built in the SDK (rpmbuild, noarch) from
#                             kw-adaptation/kw-adaptation.spec into a local
#                             repository that the kickstart installs from
#   the root                  mic create fs, tarred with its owners and
#                             modes (as root) into
#                             $dl/sailfish-<version>-aarch64-<hash>.tar.gz,
#                             where <hash> is that of the kickstart, the spec
#                             and pins.sh, so that a change to any of them
#                             makes a new one; /dev, /proc, /sys, /run and
#                             /tmp are left empty; SAILFISH_TARBALL=file
#                             skips all of this; mic's package cache is kept
#                             in vendor/sailfish/mic-cache
#
# The image around it, as for GNOME OS:
#   /sbin/init                Sailfish OS's (-> systemd)
#   /etc/systemd/system       kw-rc (the kw layer's rc), kw-console (kwtty
#                             login on hvc0, in place of serial-getty),
#                             kwtty-serve; no kw-net: connman has eth0
#                             (kw-adaptation); masked: serial-getty@hvc0,
#                             and what this kernel cannot run: quota_nld
#                             (no quota netlink: QUOTA_NETLINK_INTERFACE)
#   /usr/lib/modules, /usr/lib/firmware, /boot  empty (unkernel's kernel is
#                             in the bundle)
#   /usr/lib/kw-distro        "sailfish"
#
# File capabilities (security.capability xattrs) are not carried
# (mktree.py has no xattrs). Only the erofs format, zstd at level 9 as for
# GNOME OS.
set -euo pipefail

export KW_EROFS_COMPRESS="${KW_EROFS_COMPRESS:-zstd,level=9}"

. "$(dirname "$0")/../../lib/env.sh"   # root, vendor, build, guest, dl, base_out, fetch_verified
. "$guest/lib/stage.sh"                # distro_unpack, install_tree, install_common
. "$guest/lib/image.sh"                # distro_images, distro_out
. "$guest/distro/sailfish/pins.sh"     # SAILFISH_*
umask 022
here="$guest/distro/sailfish"
export KW_DISTRO_FORMATS=erofs

# Package names that would mean a libhybris adaptation.
hybris_re='^(droid-hal|droid-config|droid-system|libhybris|hybris-|.*-hybris|.*-droid$|qt5-qpa-hwcomposer|gstreamer1.0-droid|droidmedia)'

# --- the Platform SDK as a chroot ---------------------------------------------------
sdk="$vendor/sailfish/sdk"
# sdk_setup: the SDK extracted (as root, once), and in it a user with the
# build user's uid and gid (mb2 and sb2 do not run as root).
sdk_setup() {
	sudo -n true 2>/dev/null ||
		{ echo "sailfish: the SDK needs root (sudo -n), or SAILFISH_TARBALL=file" >&2; exit 1; }
	[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] ||
		{ echo "sailfish: no binfmt_misc entry qemu-aarch64 (Debian: apt install qemu-user-static)" >&2; exit 1; }
	if [ ! -x "$sdk/usr/bin/mic" ]; then
		fetch_verified "$SAILFISH_SDK_URL" "$dl/$SAILFISH_SDK_NAME" "$SAILFISH_SDK_SHA256"
		sudo rm -rf "$sdk"
		sudo mkdir -p "$sdk"
		sudo tar --numeric-owner -p -xjf "$dl/$SAILFISH_SDK_NAME" -C "$sdk"
	fi
	if ! sudo grep -q '^kwbuild:' "$sdk/etc/passwd"; then
		sudo chroot "$sdk" /usr/sbin/groupadd -g "$(id -g)" kwbuild
		sudo chroot "$sdk" /usr/sbin/useradd -K UID_MIN=100 -u "$(id -u)" -g "$(id -g)" -m -s /bin/bash kwbuild
		echo 'kwbuild ALL=(ALL) NOPASSWD: ALL' | sudo tee "$sdk/etc/sudoers.d/kwbuild" >/dev/null
		sudo chmod 440 "$sdk/etc/sudoers.d/kwbuild"
	fi
	sudo cp -L /etc/resolv.conf "$sdk/etc/resolv.conf"
}
# sdk_mount SRC DIR MOUNT-OPTIONS...: SRC at DIR in the SDK, unmounted by
# sdk_umount (and on exit, by the trap the caller sets).
mounts=()
sdk_mount() { sudo mkdir -p "$sdk$2"; sudo mount "${@:3}" "$1" "$sdk$2"; mounts=("$sdk$2" "${mounts[@]}"); }
sdk_umount() { local m; for m in "${mounts[@]}"; do sudo umount -R "$m" || sudo umount -lR "$m" || true; done; mounts=(); }
sdk_mount_kernel_fs() {
	sdk_mount proc /proc -t proc
	sdk_mount sysfs /sys -t sysfs
	sdk_mount /dev /dev --rbind
	# A slave copy: the host's /dev is a shared mount, so without this the
	# umount -R of sdk_umount (and mic's own unmounts in the chroot) would
	# unmount the host's /dev/pts and /dev/shm as well.
	sudo mount --make-rslave "$sdk/dev"
}
# sdk_run_user SCRIPT: bash -euc SCRIPT in the SDK as kwbuild.
sdk_run_user() {
	sudo chroot "$sdk" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LANG=C \
		/usr/bin/sudo -u kwbuild -H /usr/bin/env PATH=/usr/sbin:/usr/bin:/sbin:/bin LANG=C /bin/bash -euc "$1"
}

# --- kw Mesa: Sailfish OS's Mesa with virgl -------------------------------------------
# The RPMs of mesa/ (pins.sh), built by mb2 for the release's aarch64 SDK
# target, in vendor/sailfish/mesa-<hash of pins.sh and the patch>; the
# runtime ones (not -devel, not the Vulkan drivers) go into the kickstart's
# local repository, where their release (2.kw1) wins over Jolla's.
mesa_key=$(cat "$here/pins.sh" "$here/mesa/mesa-llvmpipe-virgl.patch" | sha256sum | cut -c1-12)
mesa_rpms="$vendor/sailfish/mesa-$mesa_key"
kw_mesa() {
	[ ! -s "$mesa_rpms/done" ] || return 0
	fetch_verified "$SAILFISH_SDK_TARGETS/$SAILFISH_SDK_TARGET_NAME" "$dl/$SAILFISH_SDK_TARGET_NAME" "$SAILFISH_SDK_TARGET_SHA256"
	fetch_verified "$SAILFISH_SDK_TARGETS/$SAILFISH_SDK_TOOLING_NAME" "$dl/$SAILFISH_SDK_TOOLING_NAME" "$SAILFISH_SDK_TOOLING_SHA256"
	local src="$vendor/sailfish/src/mesa-$mesa_key" target="SailfishOS-$SAILFISH_VERSION-aarch64" tooling="SailfishOS-$SAILFISH_VERSION"
	rm -rf "$src"
	git init -q "$src"
	git -C "$src" fetch -q --depth 1 "$SAILFISH_MESA_REPO" "$SAILFISH_MESA_COMMIT"
	git -C "$src" -c advice.detachedHead=false checkout -q FETCH_HEAD
	git -C "$src" submodule -q update --init --depth 1
	[ "$(git -C "$src/mesa" rev-parse HEAD)" = "$SAILFISH_MESA_UPSTREAM_COMMIT" ] ||
		{ echo "sailfish: $SAILFISH_MESA_REPO's mesa submodule is not $SAILFISH_MESA_UPSTREAM_COMMIT" >&2; exit 1; }
	git -C "$src" apply "$here/mesa/mesa-llvmpipe-virgl.patch"
	sdk_mount_kernel_fs
	sdk_mount "$vendor" /home/kwbuild/kwv --bind
	echo "sailfish: kw Mesa (mb2, log: $src.log)"
	sdk_run_user '
		sdk-assistant list 2>/dev/null | grep -qx "'"$tooling"'" ||
			sdk-assistant -y tooling create "'"$tooling"'" "file:///home/kwbuild/kwv/downloads/'"$SAILFISH_SDK_TOOLING_NAME"'"
		sdk-assistant list 2>/dev/null | grep -q -- "-'"$target"'\$" ||
			sdk-assistant -y target create "'"$target"'" "file:///home/kwbuild/kwv/downloads/'"$SAILFISH_SDK_TARGET_NAME"'" --tooling "'"$tooling"'"
		cd ~/kwv/sailfish/src/mesa-'"$mesa_key"'
		mb2 -X -t "'"$target"'" build -j'"$(nproc)"'
	' > "$src.log" 2>&1 || { sdk_umount; echo "sailfish: mb2 failed (log: $src.log)" >&2; exit 1; }
	sdk_umount
	rm -rf "$mesa_rpms"
	mkdir -p "$mesa_rpms"
	find "$src/RPMS" -name 'mesa-llvmpipe-*.rpm' ! -name '*-devel-*' ! -name '*-vulkan-drivers-*' -exec cp {} "$mesa_rpms/" \;
	ls "$mesa_rpms"/mesa-llvmpipe-dri-swrast-driver-*.rpm >/dev/null 2>&1 ||
		{ echo "sailfish: mb2 made no Mesa RPMs ($src/RPMS)" >&2; exit 1; }
	ls "$mesa_rpms" > "$mesa_rpms/done"
}

# --- the root, made by mic --------------------------------------------------------
if [ -z "${SAILFISH_TARBALL:-}" ]; then
	key=$(cat "$here/sailfish.ks" "$here/kw-adaptation/kw-adaptation.spec" "$here/pins.sh" "$here/mesa/mesa-llvmpipe-virgl.patch" | sha256sum | cut -c1-12)
	SAILFISH_TARBALL="$dl/sailfish-$SAILFISH_VERSION-$SAILFISH_ARCH-$key.tar.gz"
	if [ ! -s "$SAILFISH_TARBALL" ]; then
		sdk_setup
		trap sdk_umount EXIT
		kw_mesa
		work="$distro_out/sailfish-mic"
		sudo rm -rf "$work"
		mkdir -p "$work/repo"
		cp "$here/kw-adaptation/kw-adaptation.spec" "$work/"
		cp "$mesa_rpms"/*.rpm "$work/repo/"
		repos=$(for r in "${SAILFISH_REPOS[@]}"; do
			echo "repo --name=${r%% *}-$SAILFISH_VERSION --baseurl=${r#* }"
		done; echo "repo --name=kw --baseurl=file:///kw/repo")
		awk -v repos="$repos" -v ver="$SAILFISH_VERSION" \
			'{ gsub(/@VERSION@/, ver) } /^@REPOS@$/ { print repos; next } { print }' \
			"$here/sailfish.ks" > "$work/sailfish.ks"
		# The work directory at /kw; mic's package cache, kept across builds
		# (the work directory is not), at /kw/cache.
		sdk_mount_kernel_fs
		sdk_mount "$work" /kw --bind
		mkdir -p "$vendor/sailfish/mic-cache"
		sdk_mount "$vendor/sailfish/mic-cache" /kw/cache --bind
		echo "sailfish: mic in $sdk (log: $work/mic.log)"
		sudo chroot "$sdk" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LANG=C /bin/bash -euc '
			cd /kw
			rpmbuild --quiet --define "_topdir /kw/rpmbuild" -bb kw-adaptation.spec
			cp rpmbuild/RPMS/noarch/*.rpm repo/
			createrepo_c --quiet repo
			mic create fs --arch='"$SAILFISH_ARCH"' --record-pkgs=name --pkgmgr=zypp \
				--cachedir=/kw/cache --outdir=/kw/out --logfile=/kw/mic.log sailfish.ks
		' || { echo "sailfish: mic failed (log: $work/mic.log)" >&2; exit 1; }
		sdk_umount
		trap - EXIT
		rootfs="$work/out/sailfish"
		[ -x "$rootfs/usr/lib/systemd/systemd" ] || { echo "sailfish: mic made no root in $rootfs" >&2; exit 1; }
		# mic's list: NAME.ARCH VERSION-RELEASE per package.
		sudo cat "$work/out/sailfish.packages" | sort > "$work/sailfish.packages"
		if bad=$(awk '{ sub(/\.[^.]*$/, "", $1); print $1 }' "$work/sailfish.packages" | grep -E "$hybris_re"); then
			echo "sailfish: the image has packages of a libhybris adaptation:" $bad >&2
			exit 1
		fi
		grep -q '^mesa-llvmpipe-libEGL\.[^ ]* [^ ]*\.kw' "$work/sailfish.packages" ||
			{ echo "sailfish: the image does not have kw Mesa ($mesa_rpms)" >&2; exit 1; }
		gz=gzip
		command -v pigz >/dev/null && gz=pigz
		sudo tar --numeric-owner --sort=name -C "$rootfs" -I "$gz" \
			--exclude=./dev/* --exclude=./proc/* --exclude=./sys/* --exclude=./run/* --exclude=./tmp/* \
			-cf "$SAILFISH_TARBALL.part" .
		sudo chown "$(id -u):$(id -g)" "$SAILFISH_TARBALL.part"
		cp "$work/sailfish.packages" "${SAILFISH_TARBALL%.tar.gz}.packages"
		sudo rm -rf "$work/out" "$work/rpmbuild"
		mv "$SAILFISH_TARBALL.part" "$SAILFISH_TARBALL"
	fi
fi
export SAILFISH_TARBALL

distro_unpack sailfish SAILFISH   # $stage

# --- the root around the packages -------------------------------------------------
rm -rf "$stage/usr/lib/modules" "$stage/usr/lib/firmware" "$stage/lib/modules" "$stage/lib/firmware"
find "$stage/boot" -mindepth 1 -delete
for d in dev proc sys run tmp; do mkdir -p "$stage/$d"; done
chmod 1777 "$stage/tmp"
: > "$stage/etc/machine-id"
rm -rf "$stage/home/.zypp-cache"   # mic's
[ -e "$stage/sbin/init" ] || [ -L "$stage/sbin/init" ] || { echo "sailfish: no /sbin/init in the image" >&2; exit 1; }

install_tree "$here/rootfs" "$stage"
install_common "$stage"
w="$stage/etc/systemd/system"
for u in serial-getty@hvc0.service quota_nld.service; do
	ln -sfn /dev/null "$w/$u"
done
mkdir -p "$w/multi-user.target.wants"
for u in kw-rc.service kw-console.service kwtty-serve.service; do
	ln -sfn "../$u" "$w/multi-user.target.wants/$u"
done

# Where the kw layer (the base's /kw/layer, above this image in the root
# overlay) has a directory that is a symlink here, the layer's directory
# would hide the link and all behind it: each such link becomes a
# directory of links to its entries, which the overlay merges with the
# layer's (as for GNOME OS).
layer="$base_out/base-root/kw/layer"
[ -d "$layer" ] || { echo "sailfish: no $layer (kernel/build.sh base)" >&2; exit 1; }
while IFS= read -r d; do
	p="$stage/$d"
	[ -L "$p" ] || continue
	t=$(readlink "$p")
	case $t in /*) src="$stage$t" rel="$t" ;; *) src="${p%/*}/$t" rel="../$t" ;; esac
	[ -d "$src" ] || { echo "sailfish: /$d links to $t, not a directory" >&2; exit 1; }
	rm "$p"
	mkdir "$p"
	for e in "$src"/* "$src"/.[!.]*; do
		[ -e "$e" ] || [ -L "$e" ] || continue
		ln -s "$rel/${e##*/}" "$p/${e##*/}"
	done
done < <(cd "$layer" && find . -mindepth 1 -type d -printf '%P\n' | sort)
left=$(cd "$layer" && find . -mindepth 1 -type d -printf '%P\n' | while IFS= read -r d; do [ ! -L "$stage/$d" ] || echo "/$d"; done)
[ -z "$left" ] || { echo "sailfish: links the kw layer's directories would hide: $left" >&2; exit 1; }

distro_images sailfish "$stage" "$SAILFISH_TARBALL" "sailfish-$SAILFISH_VERSION"
rm -f "$distro_out/sailfish.packages"
if [ -f "${SAILFISH_TARBALL%.tar.gz}.packages" ]; then
	cp "${SAILFISH_TARBALL%.tar.gz}.packages" "$distro_out/sailfish.packages"
	echo "sailfish: $(wc -l < "$distro_out/sailfish.packages") packages ($distro_out/sailfish.packages)"
fi
