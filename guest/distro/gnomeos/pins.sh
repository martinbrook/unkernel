# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# Pinned inputs of the GNOME OS image (build.sh), sourced. GNOME OS
# (https://os.gnome.org/) publishes its /usr for systemd-sysupdate as one
# EROFS image per release and architecture (gnome-build-meta's
# files/sysupdate/81-gnomeos-usr.transfer): usr-arm64_<version>_<uuid>.raw.zst,
# listed with its SHA-256 in the feed's SHA256SUMS. GNOMEOS_BRANCH is the
# feed (gnome-51: the GNOME 51 stable series; nightly: master).
# GNOMEOS_TARBALL=file overrides the conversion (build.sh).
GNOMEOS_BRANCH=gnome-51
GNOMEOS_VERSION=@GNOMEOS_VERSION@
GNOMEOS_USR_NAME=@GNOMEOS_USR_NAME@
GNOMEOS_URL="https://1270333429.rsc.cdn77.org/$GNOMEOS_BRANCH/sysupdate/$GNOMEOS_USR_NAME"
GNOMEOS_SHA256=@GNOMEOS_SHA256@
