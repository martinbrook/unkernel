#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# dm-linear check in the shape of an Android super partition: two linear
# segments over a loop device, mapped out of order, written through the
# mapping and read back from both sides.
#
#   dm-linear-test.sh [DMSETUP]
#
# DMSETUP defaults to dmsetup on PATH. With no udev in the guest it runs
# with --noudevsync --verifyudev so dmsetup makes the /dev/mapper node.
DM="${1:-dmsetup} --noudevsync --verifyudev"
img=/tmp/kw-dm.img
truncate -s 8M $img
L=$(losetup -f --show $img) || exit 1
fail=0
printf "0 4096 linear $L 8192\n4096 4096 linear $L 0\n" | $DM create kwsuper || fail=1
head -c 2097152 /dev/urandom >/tmp/kw-dm.a
dd if=/tmp/kw-dm.a of=/dev/mapper/kwsuper bs=64k conv=fsync 2>/dev/null || fail=1
dd if=$L bs=512 skip=8192 count=4096 2>/dev/null | cmp -s - /tmp/kw-dm.a || fail=1
dd if=/dev/mapper/kwsuper bs=512 count=4096 2>/dev/null | cmp -s - /tmp/kw-dm.a || fail=1
$DM remove kwsuper || fail=1
losetup -d $L; rm -f $img /tmp/kw-dm.a
[ $fail -eq 0 ] && echo "dm-linear-test: PASS" || echo "dm-linear-test: FAIL"
exit $fail
