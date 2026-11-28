// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// IPv6 check: a TCP connection and a UDP datagram over ::1.
#include <arpa/inet.h>
#include <netinet/in.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

int main(void)
{
	struct sockaddr_in6 a = { .sin6_family = AF_INET6, .sin6_addr = IN6ADDR_LOOPBACK_INIT };
	socklen_t len = sizeof(a);
	char buf[16] = "";
	int l = socket(AF_INET6, SOCK_STREAM, 0), c = socket(AF_INET6, SOCK_STREAM, 0), s;

	if (bind(l, (void *)&a, sizeof(a)) || listen(l, 1) || getsockname(l, (void *)&a, &len) ||
	    connect(c, (void *)&a, sizeof(a)) || (s = accept(l, NULL, NULL)) < 0 ||
	    write(c, "tcp6", 4) != 4 || read(s, buf, sizeof(buf)) != 4 || memcmp(buf, "tcp6", 4)) {
		perror("ipv6-test: tcp");
		return 1;
	}
	int u = socket(AF_INET6, SOCK_DGRAM, 0), v = socket(AF_INET6, SOCK_DGRAM, 0);
	a.sin6_port = 0;
	len = sizeof(a);
	if (bind(u, (void *)&a, sizeof(a)) || getsockname(u, (void *)&a, &len) ||
	    sendto(v, "udp6", 4, 0, (void *)&a, sizeof(a)) != 4 || recv(u, buf, sizeof(buf), 0) != 4 ||
	    memcmp(buf, "udp6", 4)) {
		perror("ipv6-test: udp");
		return 1;
	}
	printf("ipv6-test: tcp and udp over ::1: PASS\n");
	return 0;
}
