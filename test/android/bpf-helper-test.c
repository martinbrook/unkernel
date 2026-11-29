// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// BPF helper calls as netd's programs make them, with bpf_jit_enable=1 as
// bpfloader sets it: a hash map lookup and update, bpf_get_current_uid_gid()
// and bpf_ktime_get_ns() from a socket filter, run with BPF_PROG_TEST_RUN.
// The verifier rewrites some of these calls when a JIT is requested (map ops
// called directly), which on a kernel without a JIT must not happen.
//
//   bpf-helper-test
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/syscall.h>
#include <linux/bpf.h>

static long bpf(int cmd, union bpf_attr *a)
{
	return syscall(__NR_bpf, cmd, a, sizeof(*a));
}

#define INSN(c, d, s, o, i) ((struct bpf_insn){ .code = (c), .dst_reg = (d), .src_reg = (s), .off = (o), .imm = (i) })

int main(void)
{
	int fd = open("/proc/sys/net/core/bpf_jit_enable", O_WRONLY);
	if (fd >= 0) {
		if (write(fd, "1", 1) != 1)
			perror("bpf_jit_enable");
		close(fd);
	}

	union bpf_attr a;
	memset(&a, 0, sizeof(a));
	a.map_type = BPF_MAP_TYPE_HASH;
	a.key_size = 4;
	a.value_size = 8;
	a.max_entries = 16;
	int map = bpf(BPF_MAP_CREATE, &a);
	if (map < 0) {
		printf("bpf-helper-test: map create: %s: FAIL\n", strerror(errno));
		return 1;
	}

	/*
	 * key = 7; v = lookup(map, &key); if (!v) { val = 1; update(map, &key, &val, 0) }
	 * else *v += 1; then uid_gid() and ktime_get_ns(); return 0
	 */
	struct bpf_insn prog[] = {
		INSN(BPF_ST | BPF_MEM | BPF_W, BPF_REG_10, 0, -4, 7),
		INSN(BPF_LD | BPF_DW | BPF_IMM, BPF_REG_1, BPF_PSEUDO_MAP_FD, 0, map),
		INSN(0, 0, 0, 0, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_2, BPF_REG_10, 0, 0),
		INSN(BPF_ALU64 | BPF_ADD | BPF_K, BPF_REG_2, 0, 0, -4),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_map_lookup_elem),
		INSN(BPF_JMP | BPF_JEQ | BPF_K, BPF_REG_0, 0, 3, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_1, 0, 0, 1),
		INSN(BPF_STX | BPF_ATOMIC | BPF_DW, BPF_REG_0, BPF_REG_1, 0, BPF_ADD),
		INSN(BPF_JMP | BPF_JA, 0, 0, 9, 0),
		INSN(BPF_ST | BPF_MEM | BPF_DW, BPF_REG_10, 0, -16, 1),
		INSN(BPF_LD | BPF_DW | BPF_IMM, BPF_REG_1, BPF_PSEUDO_MAP_FD, 0, map),
		INSN(0, 0, 0, 0, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_2, BPF_REG_10, 0, 0),
		INSN(BPF_ALU64 | BPF_ADD | BPF_K, BPF_REG_2, 0, 0, -4),
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_3, BPF_REG_10, 0, 0),
		INSN(BPF_ALU64 | BPF_ADD | BPF_K, BPF_REG_3, 0, 0, -16),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_4, 0, 0, 0),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_map_update_elem),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_get_current_uid_gid),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_ktime_get_ns),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_0, 0, 0, 0),
		INSN(BPF_JMP | BPF_EXIT, 0, 0, 0, 0),
	};
	static char log[65536];
	memset(&a, 0, sizeof(a));
	a.prog_type = BPF_PROG_TYPE_SOCKET_FILTER;
	a.insns = (uintptr_t)prog;
	a.insn_cnt = sizeof(prog) / sizeof(prog[0]);
	a.license = (uintptr_t)"GPL";
	a.log_buf = (uintptr_t)log;
	a.log_size = sizeof(log);
	a.log_level = 1;
	int pfd = bpf(BPF_PROG_LOAD, &a);
	if (pfd < 0) {
		printf("%s\nbpf-helper-test: prog load: %s: FAIL\n", log, strerror(errno));
		return 1;
	}

	char pkt[64] = { 0 };
	int runs = 10;
	for (int i = 0; i < runs; i++) {
		memset(&a, 0, sizeof(a));
		a.test.prog_fd = pfd;
		a.test.data_in = (uintptr_t)pkt;
		a.test.data_size_in = sizeof(pkt);
		if (bpf(BPF_PROG_TEST_RUN, &a) < 0) {
			printf("bpf-helper-test: test run: %s: FAIL\n", strerror(errno));
			return 1;
		}
	}
	uint32_t key = 7;
	uint64_t val = 0;
	memset(&a, 0, sizeof(a));
	a.map_fd = map;
	a.key = (uintptr_t)&key;
	a.value = (uintptr_t)&val;
	long r = bpf(BPF_MAP_LOOKUP_ELEM, &a);
	int ok = r == 0 && val == (uint64_t)runs;
	printf("bpf-helper-test: counter %llu after %d runs: %s\n", (unsigned long long)val, runs, ok ? "PASS" : "FAIL");
	return !ok;
}
