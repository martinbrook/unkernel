#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# cgroup v2 checks: controllers, memory.max OOM, cgroup.freeze, cpuset
C=/sys/fs/cgroup
mountpoint -q $C || mount -t cgroup2 none $C
echo "controllers: $(cat $C/cgroup.controllers)"
for c in memory cpu cpuset; do echo +$c > $C/cgroup.subtree_control 2>/dev/null || echo "no $c"; done
mkdir -p $C/kwt
echo 32M > $C/kwt/memory.max && echo "memory.max=$(cat $C/kwt/memory.max)"
sh -c "echo \$\$ > $C/kwt/cgroup.procs; exec tail /dev/zero"; echo "hog exit=$?"
echo "oom_kill=$(grep oom_kill $C/kwt/memory.events | head -1)"
sleep 1000 & P=$!; echo $P > $C/kwt/cgroup.procs
echo 1 > $C/kwt/cgroup.freeze; sleep 1; echo "frozen=$(cat $C/kwt/cgroup.events | grep frozen) state=$(awk '{print $3}' /proc/$P/stat)"
echo 0 > $C/kwt/cgroup.freeze; sleep 1; echo "thawed=$(grep frozen $C/kwt/cgroup.events)"
kill $P
if [ -e $C/kwt/cpuset.cpus ]; then echo 0 > $C/kwt/cpuset.cpus && echo "cpuset.cpus.effective=$(cat $C/kwt/cpuset.cpus.effective)"; fi
echo "cpu.weight=$(cat $C/kwt/cpu.weight 2>/dev/null)"
