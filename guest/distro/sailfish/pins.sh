# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# Pinned inputs of the Sailfish OS image (build.sh), sourced. Jolla
# publishes no root file system for a native (non-libhybris) port, so the
# build makes one with mic, the image creator of the Sailfish OS Platform
# SDK, from Jolla's public release repositories (the ones ssu's
# repos.d/10-jolla.ini names for a release: jolla, hotfixes,
# adaptation-common, apps). The SDK is the i486 Platform SDK chroot of the
# same release (it has mic 1.0.15 and qemu-usermode). The repositories are
# not snapshots: a release's packages do not change, but hotfixes may get
# new ones. SAILFISH_TARBALL=file overrides the mic run (build.sh).
SAILFISH_VERSION=5.1.0.11
SAILFISH_ARCH=aarch64
SAILFISH_RELEASES=https://releases.jolla.com
SAILFISH_REPOS=(
	"jolla $SAILFISH_RELEASES/releases/$SAILFISH_VERSION/jolla/$SAILFISH_ARCH/"
	"hotfixes $SAILFISH_RELEASES/releases/$SAILFISH_VERSION/hotfixes/$SAILFISH_ARCH/"
	"adaptation-common $SAILFISH_RELEASES/releases/$SAILFISH_VERSION/jolla-hw/adaptation-common/$SAILFISH_ARCH/"
	"apps $SAILFISH_RELEASES/jolla-apps/$SAILFISH_VERSION/$SAILFISH_ARCH/"
)
SAILFISH_SDK_NAME=Sailfish_OS-$SAILFISH_VERSION-Platform_SDK_Chroot-i486.tar.bz2
SAILFISH_SDK_URL=https://releases.sailfishos.org/sdk/installers/3.13.5/$SAILFISH_SDK_NAME
SAILFISH_SDK_SHA256=7b2c351b888f6a3d1a9ff8ced5a341805d87b14f056f00e391c15e194b786e4f
