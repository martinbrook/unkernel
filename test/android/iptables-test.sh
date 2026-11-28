#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 martin brook
# netd-style iptables rules on the guest. Mount Debian's iptables 1.8.11 arm64
# packages (iptables, libip4tc2, libip6tc2, libxtables12, libnftnl11,
# libnetfilter-conntrack3, libnfnetlink0, libmnl0), unpacked with dpkg-deb -x,
# with this script at their root, as /mnt/ipt.
R=/mnt/ipt
export LD_LIBRARY_PATH=$R/usr/lib/aarch64-linux-gnu XTABLES_LIBDIR=$R/usr/lib/aarch64-linux-gnu/xtables
I4=$R/usr/sbin/xtables-legacy-multi
ipt() { $I4 iptables "$@"; }
ip6t() { $I4 ip6tables "$@"; }
t() { if "$@" 2>/tmp/e; then echo "IPT ok   $*"; else echo "IPT FAIL $*: $(cat /tmp/e)"; fi; }
for m in "-m owner --uid-owner 0" "-m quota --quota 1000000" "-m conntrack --ctstate ESTABLISHED" "-m state --state NEW" "-m mark --mark 1" "-m string --algo bm --string x" "-m u32 --u32 0>>22&0x3C@0>>16=1" "-m connmark --mark 1" \
	"-m statistic --mode nth --every 2 --packet 0" "-m length --length 0:100" "-m limit --limit 1/s" \
	"-m hashlimit --hashlimit-upto 1/s --hashlimit-name h" "-m pkttype --pkt-type unicast" \
	"-m iprange --src-range 10.0.0.1-10.0.0.9" "-m time --timestart 00:00" "-m comment --comment c" \
	"-m policy --dir out --pol none" "-m connlimit --connlimit-above 9" "-m helper --helper ftp"; do
	t ipt -A OUTPUT $(echo "$m" | tr _ ' ') -j ACCEPT
done
t ipt -A OUTPUT -j IDLETIMER --timeout 10 --label kw
t ipt -A OUTPUT -j NFLOG
t ipt -t mangle -A OUTPUT -j MARK --set-mark 2
t ipt -t mangle -A OUTPUT -j CONNMARK --save-mark
t ipt -t mangle -A POSTROUTING -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
t ipt -t raw -A OUTPUT -j CT --notrack
t ipt -t nat -A POSTROUTING -j MASQUERADE
t ipt -t security -A OUTPUT -j ACCEPT
t ip6t -A OUTPUT -m owner --uid-owner 0 -j ACCEPT
t ipt -A OUTPUT -m bpf --bytecode "1,6 0 0 65535" -j ACCEPT
t ipt -t mangle -A PREROUTING -m socket -j ACCEPT
t ipt -t raw -A PREROUTING -m rpfilter -j ACCEPT
t ip6t -t raw -A PREROUTING -m rpfilter -j ACCEPT
t ip6t -A OUTPUT -p icmpv6 -j REJECT
ipt -I OUTPUT 1 -o lo -m owner --uid-owner 0 -j ACCEPT
for i in 1 2 3; do bash -c "echo x > /dev/udp/127.0.0.1/9"; done
echo "IPT counters: $(ipt -L OUTPUT 1 -v -n -x | awk '{print $1" pkts on the owner rule"}')"
echo IPT_DONE
