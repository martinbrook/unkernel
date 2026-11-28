// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// eBPF check in the style netd uses it: an array map, a cgroup_skb egress
// program that counts packets into it, attached to a cgroup v2 directory.
// Sends UDP datagrams over loopback from a task in that cgroup and checks
// the count. Also pins the map in bpffs, as bpfloader does.
//
//   bpf-cgroup-test CGROUP_DIR [BPFFS_DIR]
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <linux/bpf.h>

static long bpf(int cmd, union bpf_attr *a)
{
	return syscall(__NR_bpf, cmd, a, sizeof(*a));
}

#define INSN(c, d, s, o, i) ((struct bpf_insn){ .code = (c), .dst_reg = (d), .src_reg = (s), .off = (o), .imm = (i) })

int main(int argc, char **argv)
{
	union bpf_attr a;
	char log[4096] = "";
	const int packets = 50;

	if (argc < 2) {
		fprintf(stderr, "usage: %s CGROUP_DIR [BPFFS_DIR]\n", argv[0]);
		return 2;
	}
	memset(&a, 0, sizeof(a));
	a.map_type = BPF_MAP_TYPE_ARRAY;
	a.key_size = 4;
	a.value_size = 8;
	a.max_entries = 1;
	int map = bpf(BPF_MAP_CREATE, &a);
	if (map < 0) {
		perror("BPF_MAP_CREATE");
		return 1;
	}

	/* key = 0; v = lookup(map, &key); if (v) __sync_fetch_and_add(v, 1); return 1; */
	struct bpf_insn prog[] = {
		INSN(BPF_ST | BPF_MEM | BPF_W, BPF_REG_10, 0, -4, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_2, BPF_REG_10, 0, 0),
		INSN(BPF_ALU64 | BPF_ADD | BPF_K, BPF_REG_2, 0, 0, -4),
		INSN(BPF_LD | BPF_DW | BPF_IMM, BPF_REG_1, BPF_PSEUDO_MAP_FD, 0, map),
		INSN(0, 0, 0, 0, 0),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_map_lookup_elem),
		INSN(BPF_JMP | BPF_JEQ | BPF_K, BPF_REG_0, 0, 2, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_1, 0, 0, 1),
		INSN(BPF_STX | BPF_ATOMIC | BPF_DW, BPF_REG_0, BPF_REG_1, 0, BPF_ADD),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_0, 0, 0, 1),
		INSN(BPF_JMP | BPF_EXIT, 0, 0, 0, 0),
	};
	memset(&a, 0, sizeof(a));
	a.prog_type = BPF_PROG_TYPE_CGROUP_SKB;
	a.expected_attach_type = BPF_CGROUP_INET_EGRESS;
	a.insns = (uintptr_t)prog;
	a.insn_cnt = sizeof(prog) / sizeof(prog[0]);
	a.license = (uintptr_t)"GPL";
	a.log_buf = (uintptr_t)log;
	a.log_size = sizeof(log);
	a.log_level = 1;
	int pfd = bpf(BPF_PROG_LOAD, &a);
	if (pfd < 0) {
		perror("BPF_PROG_LOAD");
		fprintf(stderr, "%s\n", log);
		return 1;
	}

	int cg = open(argv[1], O_RDONLY | O_DIRECTORY);
	if (cg < 0) {
		perror(argv[1]);
		return 1;
	}
	memset(&a, 0, sizeof(a));
	a.target_fd = cg;
	a.attach_bpf_fd = pfd;
	a.attach_type = BPF_CGROUP_INET_EGRESS;
	if (bpf(BPF_PROG_ATTACH, &a) < 0) {
		perror("BPF_PROG_ATTACH");
		return 1;
	}

	/* move into the cgroup, then send */
	char path[512];
	snprintf(path, sizeof(path), "%s/cgroup.procs", argv[1]);
	FILE *f = fopen(path, "w");
	if (!f || fprintf(f, "%d\n", getpid()) < 0 || fclose(f) != 0) {
		perror(path);
		return 1;
	}
	int s = socket(AF_INET, SOCK_DGRAM, 0);
	struct sockaddr_in to = { .sin_family = AF_INET, .sin_port = htons(9) };
	to.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	for (int i = 0; i < packets; i++)
		sendto(s, "x", 1, 0, (struct sockaddr *)&to, sizeof(to));

	uint32_t key = 0;
	uint64_t count = 0;
	memset(&a, 0, sizeof(a));
	a.map_fd = map;
	a.key = (uintptr_t)&key;
	a.value = (uintptr_t)&count;
	if (bpf(BPF_MAP_LOOKUP_ELEM, &a) < 0) {
		perror("BPF_MAP_LOOKUP_ELEM");
		return 1;
	}

	int pinned = -1;
	if (argc > 2) {
		snprintf(path, sizeof(path), "%s/kw_test_map", argv[2]);
		unlink(path);
		memset(&a, 0, sizeof(a));
		a.pathname = (uintptr_t)path;
		a.bpf_fd = map;
		pinned = bpf(BPF_OBJ_PIN, &a) == 0;
		if (pinned) {
			memset(&a, 0, sizeof(a));
			a.pathname = (uintptr_t)path;
			int again = bpf(BPF_OBJ_GET, &a);
			pinned = again >= 0;
			unlink(path);
		}
	}

	memset(&a, 0, sizeof(a));
	a.target_fd = cg;
	a.attach_bpf_fd = pfd;
	a.attach_type = BPF_CGROUP_INET_EGRESS;
	bpf(BPF_PROG_DETACH, &a);

	int ok = count >= (uint64_t)packets && pinned != 0;
	printf("bpf-cgroup-test: %llu of %d packets counted, pin %s: %s\n",
	       (unsigned long long)count, packets,
	       pinned < 0 ? "skipped" : pinned ? "ok" : "FAILED", ok ? "PASS" : "FAIL");
	return ok ? 0 : 1;
}
