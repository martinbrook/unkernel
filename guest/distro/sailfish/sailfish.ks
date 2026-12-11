# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# The kickstart of the Sailfish OS image for mic (build.sh: mic create fs
# --arch=aarch64): the Sailfish UI and the default apps
# (patterns-sailfish-device-configuration-common) on Jolla's release
# repositories, with no droid-hal, libhybris or Android adaptation: Mesa's
# llvmpipe for EGL and GLES, Qt's eglfs (KMS) and wayland-egl, and
# kw-adaptation (kw-adaptation/: the board, the session, the network) for
# the device. build.sh puts the repo lines (pins.sh, and kw, the local
# repository of kw-adaptation) in place of @REPOS@.

lang en_US.UTF-8
keyboard us
timezone --utc UTC
rootpw --lock
part / --fstype=ext4 --size=8192 --label=sailfish

@REPOS@

%packages
patterns-sailfish-device-configuration-common
kw-adaptation
mesa-llvmpipe-libEGL
mesa-llvmpipe-libGLESv2
mesa-llvmpipe-libgbm
mesa-llvmpipe-dri-swrast-driver
qt5-plugin-platform-eglfs
qt5-qtwayland-wayland_egl
%end

# As the HADK kickstarts do: package scriptlets that look for /.bootstrap
# know they run in an image build, not on a device.
%pre
touch $INSTALL_ROOT/.bootstrap
%end

%post
rm -f /.bootstrap
# ssu: the release (the board comes from kw-adaptation's board mapping).
ssu re @VERSION@
# defaultuser (uid 100000, UID_MIN), whom start-user-session logs in, as
# /usr/lib/startup/start-autologin would make it on the first boot: in
# the image, so that the console and kwtty have it too.
groupadd -fg 100000 defaultuser
useradd -g defaultuser -u 100000 -m defaultuser
for s in /usr/share/user-managerd/create.d/*.sh; do [ ! -x "$s" ] || "$s" 100000 || :; done
# The build's own repository is not one the device has.
rm -f /etc/zypp/repos.d/kw*.repo
%end
