#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# Scripted boot-and-test loop for the Android-on-unkernel work (Phase 0).
# Boots each case through the CLI with --timeout and --input, then checks
# the exit code and greps the console for the case's pass marker.
#
#   test/android/boot-test.sh            all cases
#   test/android/boot-test.sh up smp     only the named cases
#
# Cases: up, smp (kwtest on the UP and the SMP kernel), debian-up,
# debian-smp (Debian 13 boots and runs a command). Logs go to
# ${KW_TEST_LOG:-/tmp/kw-boot-test}/<case>.log. Exit 0 when every case passes.
# Environment: CPUS (SMP cases, default 2), EXTRA (more CLI options).
set -uo pipefail

cd "$(dirname "$0")/../.."
log_dir="${KW_TEST_LOG:-/tmp/kw-boot-test}"
mkdir -p "$log_dir"
cpus="${CPUS:-2}"
extra=(${EXTRA:-})
cli=(node js/cli.ts)

# run NAME EXPECTED_EXIT PASS_REGEX CLI_ARGS...
run() {
	local name="$1" want="$2" pass="$3" log="$log_dir/$1.log" start end rc
	shift 3
	start=$(date +%s.%N)
	"${cli[@]}" "$@" "${extra[@]}" >"$log" 2>&1 </dev/null
	rc=$?
	end=$(date +%s.%N)
	local t
	t=$(printf '%.1f' "$(echo "$end - $start" | bc)")
	if [ "$rc" -eq "$want" ] && grep -qE "$pass" "$log"; then
		printf 'PASS  %-11s %5ss  exit %d\n' "$name" "$t" "$rc"
		return 0
	fi
	printf 'FAIL  %-11s %5ss  exit %d (want %d), marker %s\n' "$name" "$t" "$rc" "$want" \
		"$(grep -qE "$pass" "$log" && echo found || echo missing)"
	grep -E "FAIL|failure|panic|Oops|BUG|trap" "$log" | head -5 | sed 's/^/      /'
	return 1
}

kwtest="console=hvc0 rdinit=/usr/bin/kwtest"
deb_in='{10}echo KW_DEB_OK $(getconf GNU_LIBC_VERSION) $(nproc)cpu\n{3}poweroff\n'

case_up()         { run up 0 'kwtest: 0 failure\(s\)' --distro none --timeout 60 --append "$kwtest"; }
case_smp()        { run smp 0 'kwtest: 0 failure\(s\)' --distro none --cpus "$cpus" --timeout 60 --append "$kwtest"; }
case_debian-up()  { run debian-up 0 'KW_DEB_OK glibc' --distro debian --timeout 90 --input "$deb_in"; }
case_debian-smp() { run debian-smp 0 "KW_DEB_OK glibc .* ${cpus}cpu" --distro debian --cpus "$cpus" --timeout 90 --input "$deb_in"; }

cases=("$@")
[ ${#cases[@]} -eq 0 ] && cases=(up smp debian-up debian-smp)

fails=0
t0=$(date +%s)
for c in "${cases[@]}"; do
	if ! declare -F "case_$c" >/dev/null; then echo "unknown case: $c" >&2; exit 2; fi
	"case_$c" || fails=$((fails + 1))
done
echo "== ${#cases[@]} case(s), $fails failed, $(( $(date +%s) - t0 ))s total; logs in $log_dir"
[ "$fails" -eq 0 ]
