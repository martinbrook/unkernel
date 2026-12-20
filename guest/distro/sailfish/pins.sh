# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# Pinned inputs of the Sailfish OS image (build.sh), sourced. Jolla
# publishes no root file system for a native (non-libhybris) port, so the
# build makes one with mic, the image creator of the Sailfish OS Platform
# SDK, from Jolla's public release repositories (the ones ssu's
# repos.d/10-jolla.ini names for a release: jolla, hotfixes,
# adaptation-common, apps) and SailfishOS:Chum, the community repository
# (for its store, sailfishos-chum-gui). The SDK is the i486 Platform SDK
# chroot of the same release (it has mic 1.0.15 and qemu-usermode). The
# repositories are not snapshots: a release's packages do not change, but
# hotfixes may get new ones, and Chum new versions. SAILFISH_TARBALL=file
# overrides the mic run (build.sh).
SAILFISH_VERSION=5.1.0.11
SAILFISH_ARCH=aarch64
SAILFISH_RELEASES=https://releases.jolla.com
SAILFISH_REPOS=(
	"jolla $SAILFISH_RELEASES/releases/$SAILFISH_VERSION/jolla/$SAILFISH_ARCH/"
	"hotfixes $SAILFISH_RELEASES/releases/$SAILFISH_VERSION/hotfixes/$SAILFISH_ARCH/"
	"adaptation-common $SAILFISH_RELEASES/releases/$SAILFISH_VERSION/jolla-hw/adaptation-common/$SAILFISH_ARCH/"
	"apps $SAILFISH_RELEASES/jolla-apps/$SAILFISH_VERSION/$SAILFISH_ARCH/"
	"chum https://repo.sailfishos.org/obs/sailfishos:/chum/${SAILFISH_VERSION%.*.*}_$SAILFISH_ARCH/"
)
SAILFISH_SDK_NAME=Sailfish_OS-$SAILFISH_VERSION-Platform_SDK_Chroot-i486.tar.bz2
SAILFISH_SDK_URL=https://releases.sailfishos.org/sdk/installers/3.13.5/$SAILFISH_SDK_NAME
SAILFISH_SDK_SHA256=7b2c351b888f6a3d1a9ff8ced5a341805d87b14f056f00e391c15e194b786e4f
# Mesa with virgl (kw Mesa, build.sh: mesa/): Sailfish OS's own Mesa
# packaging at the version the release ships (24.1.3+git1: the same Mesa
# and LLVM 15 as the image's llvmpipe, and wl_drm, which Mesa 24.1 always
# builds with Wayland), built by mb2 in the Platform SDK for the release's
# aarch64 SDK target (sb2), with the matching SDK tooling.
SAILFISH_MESA_REPO=https://github.com/sailfishos/mesa
SAILFISH_MESA_TAG=24.1.3+git1
SAILFISH_MESA_COMMIT=15cfd1bd93a288f838345509f6f5a6df0ab5566b
SAILFISH_MESA_UPSTREAM_COMMIT=0c49f54c76c13ff2f716e1da6a4ccfb6708028a6   # the mesa submodule: Mesa 24.1.3
SAILFISH_SDK_TARGETS=https://releases.sailfishos.org/sdk/targets
SAILFISH_SDK_TARGET_NAME=Sailfish_OS-$SAILFISH_VERSION-Sailfish_SDK_Target-aarch64.tar.7z
SAILFISH_SDK_TARGET_SHA256=b0425395468254ebaaead29b477d29e446f8dbe7c1ec1c3ac7d80b82757deadc
SAILFISH_SDK_TOOLING_NAME=Sailfish_OS-$SAILFISH_VERSION-Sailfish_SDK_Tooling-i486.tar.7z
SAILFISH_SDK_TOOLING_SHA256=477e31e028b79fada3511f0b4bfa56a329537ced6d7e1653a4f9b543184811b8
