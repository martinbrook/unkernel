#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# Phase 1 binder tests on the Debian guest: the kernel's binderfs selftest,
# AOSP's binderDriverInterfaceTest (against a minimal context manager) and
# binder-stress (transactions with fd passing), on 1, 2 and 4 CPUs.
#
#   test/android/binder-tests.sh [CPUS...]      default: 1 2 4
#
# Builds the guest programs with zig into $KW_BINDER_OUT (default
# /tmp/kw-binder-tests). Fetches binderDriverInterfaceTest.cpp from
# android.googlesource.com and googletest from GitHub on first use.
# Needs the kernel tree (vendor/src/linux-wasm-kernel) for the uapi headers
# and the selftest. Exit 0 when every program passes on every CPU count.
set -uo pipefail

cd "$(dirname "$0")/../.."
root=$PWD
out="${KW_BINDER_OUT:-/tmp/kw-binder-tests}"
src="$out/src"
bin="$out/bin"
ksrc="${KSRC:-$root/vendor/src/linux-wasm-kernel}"
zig="${ZIG:-zig}"
cpus=("$@")
[ ${#cpus[@]} -eq 0 ] && cpus=(1 2 4)
mkdir -p "$src/uapi/linux/android" "$src/shim/binder" "$bin"

# uapi headers from the tree the kernel is built from
cp "$ksrc"/include/uapi/linux/android/*.h "$src/uapi/linux/android/"
glibc=(-target aarch64-linux-gnu.2.36 -mcpu=generic -O2 -pthread -isystem "$src/uapi")

aosp=https://android.googlesource.com/platform/frameworks/native/+/refs/heads/main/libs/binder
if [ ! -s "$src/binderDriverInterfaceTest.cpp" ]; then
	curl -sfL "$aosp/tests/binderDriverInterfaceTest.cpp?format=TEXT" | base64 -d >"$src/binderDriverInterfaceTest.cpp" || exit 1
	curl -sfL "$aosp/binder_module.h?format=TEXT" | base64 -d >"$src/binder_module.h" || exit 1
fi
[ -d "$src/googletest" ] || git clone -q --depth 1 https://github.com/google/googletest "$src/googletest" || exit 1
cp "$root"/test/android/shim/binder/*.h "$src/shim/binder/"

set -e
"$zig" cc "${glibc[@]}" -I"$ksrc/tools/testing/selftests" -o "$bin/binderfs_test" \
	"$ksrc/tools/testing/selftests/filesystems/binderfs/binderfs_test.c"
g="$src/googletest/googletest"
"$zig" c++ "${glibc[@]}" -std=gnu++17 -I"$g/include" -I"$g" -I"$src/shim" -o "$bin/binderDriverInterfaceTest" \
	"$src/binderDriverInterfaceTest.cpp" "$g/src/gtest-all.cc"
"$zig" cc "${glibc[@]}" -Wall -o "$bin/binder-ctxmgr" "$root/test/android/binder-ctxmgr.c"
"$zig" cc "${glibc[@]}" -Wall -o "$bin/binder-stress" "$root/test/android/binder-stress.c"
set +e

guest='{4}mkdir -p /dev/binderfs; mount -t binder binder /dev/binderfs; ln -sf /dev/binderfs/binder /dev/binder
/mnt/t/binderfs_test >/tmp/bfs.log 2>&1; echo "KWB binderfs_test rc=$? $(grep -c "^ok " /tmp/bfs.log) ok"
/mnt/t/binder-ctxmgr & sleep 1
/mnt/t/binderDriverInterfaceTest >/tmp/bdit.log 2>&1; echo "KWB binderDriverInterfaceTest rc=$? $(grep -o "PASSED  \] [0-9]* tests" /tmp/bdit.log)"
kill %1
/mnt/t/binder-stress -c 4 -n 5000 -t 4 >/tmp/st.log 2>&1; echo "KWB binder-stress rc=$? $(tail -1 /tmp/st.log | sed "s/.*threads, //")"
poweroff
'
fails=0
for c in "${cpus[@]}"; do
	log="$out/debian-${c}cpu.log"
	node js/cli.ts --distro debian --user root --cpus "$c" --append "kunit.enable=1 kunit.filter=speed>slow" \
		--mount "$bin:/mnt/t:ro" --timeout 600 --input "$guest" >"$log" 2>&1 </dev/null
	rc=$?
	results=$(grep -ao 'KWB [a-zA-Z_-]* rc=[0-9].*' "$log" | sed 's/^KWB //')
	echo "== $c CPU(s), exit $rc"
	echo "$results" | sed 's/^/   /'
	if [ "$rc" -ne 0 ] || [ "$(echo "$results" | grep -c 'rc=0 ')" -ne 3 ]; then
		fails=$((fails + 1))
	fi
done
echo "== ${#cpus[@]} run(s), $fails failed; logs in $out"
[ "$fails" -eq 0 ]
