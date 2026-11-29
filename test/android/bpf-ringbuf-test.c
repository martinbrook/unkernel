// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// BPF ring buffer check, as netd's packet_trace_ringbuf uses it: a program
// writes records with bpf_ringbuf_output() and user space reads them through
// the mmap()ed ring, the way libbpf's ring_buffer__consume() does (skipping
// discarded records). The 40-byte records (48 with the header) don't divide
// the one-page ring, so they wrap around its end many times.
//
//   bpf-ringbuf-test [ROUNDS]
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <linux/bpf.h>

static long bpf(int cmd, union bpf_attr *a)
{
	return syscall(__NR_bpf, cmd, a, sizeof(*a));
}

#define INSN(c, d, s, o, i) ((struct bpf_insn){ .code = (c), .dst_reg = (d), .src_reg = (s), .off = (o), .imm = (i) })
#define REC 40

int main(int argc, char **argv)
{
	int rounds = argc > 1 ? atoi(argv[1]) : 400;
	long page = sysconf(_SC_PAGESIZE);
	union bpf_attr a;

	memset(&a, 0, sizeof(a));
	a.map_type = BPF_MAP_TYPE_RINGBUF;
	a.max_entries = page;
	int map = bpf(BPF_MAP_CREATE, &a);
	if (map < 0) {
		printf("bpf-ringbuf-test: map create: %s: FAIL\n", strerror(errno));
		return 1;
	}

	/* fill 40 bytes of stack with 0x5a, bpf_ringbuf_output(map, fp-40, 40, 0) */
	struct bpf_insn prog[] = {
		INSN(BPF_LD | BPF_DW | BPF_IMM, BPF_REG_6, 0, 0, 0x5a5a5a5a),
		INSN(0, 0, 0, 0, 0x5a5a5a5a),
		INSN(BPF_STX | BPF_MEM | BPF_DW, BPF_REG_10, BPF_REG_6, -40, 0),
		INSN(BPF_STX | BPF_MEM | BPF_DW, BPF_REG_10, BPF_REG_6, -32, 0),
		INSN(BPF_STX | BPF_MEM | BPF_DW, BPF_REG_10, BPF_REG_6, -24, 0),
		INSN(BPF_STX | BPF_MEM | BPF_DW, BPF_REG_10, BPF_REG_6, -16, 0),
		INSN(BPF_STX | BPF_MEM | BPF_DW, BPF_REG_10, BPF_REG_6, -8, 0),
		INSN(BPF_LD | BPF_DW | BPF_IMM, BPF_REG_1, BPF_PSEUDO_MAP_FD, 0, map),
		INSN(0, 0, 0, 0, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_2, BPF_REG_10, 0, 0),
		INSN(BPF_ALU64 | BPF_ADD | BPF_K, BPF_REG_2, 0, 0, -40),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_3, 0, 0, REC),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_4, 0, 0, 0),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_ringbuf_output),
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
		printf("%s\nbpf-ringbuf-test: prog load: %s: FAIL\n", log, strerror(errno));
		return 1;
	}

	/* as libbpf: consumer page rw, producer page and the data twice ro */
	unsigned long *cons = mmap(NULL, page, PROT_READ | PROT_WRITE, MAP_SHARED, map, 0);
	unsigned long *prod = mmap(NULL, page + 2 * page, PROT_READ, MAP_SHARED, map, page);
	if (cons == MAP_FAILED || prod == MAP_FAILED) {
		printf("bpf-ringbuf-test: mmap: %s: FAIL\n", strerror(errno));
		return 1;
	}
	unsigned char *data = (unsigned char *)prod + page;

	char pkt[64] = { 0 };
	int got = 0, bad = 0, skipped = 0, written = 0;
	for (int r = 0; r < rounds; r++) {
		for (int i = 0; i < 7; i++) {
			memset(&a, 0, sizeof(a));
			a.test.prog_fd = pfd;
			a.test.data_in = (uintptr_t)pkt;
			a.test.data_size_in = sizeof(pkt);
			if (bpf(BPF_PROG_TEST_RUN, &a) < 0) {
				printf("bpf-ringbuf-test: test run: %s: FAIL\n", strerror(errno));
				return 1;
			}
			written++;
		}
		unsigned long c = __atomic_load_n(cons, __ATOMIC_ACQUIRE);
		unsigned long p = __atomic_load_n(prod, __ATOMIC_ACQUIRE);
		while (c < p) {
			uint32_t len = __atomic_load_n((uint32_t *)(data + (c & (page - 1))), __ATOMIC_ACQUIRE);
			if (len & BPF_RINGBUF_BUSY_BIT)
				break;
			uint32_t n = len & ~BPF_RINGBUF_DISCARD_BIT;
			if (len & BPF_RINGBUF_DISCARD_BIT) {
				skipped++;
			} else {
				unsigned char *s = data + (c & (page - 1)) + BPF_RINGBUF_HDR_SZ;
				int ok = n == REC;
				for (int k = 0; ok && k < REC; k++)
					ok = s[k] == 0x5a;
				got++;
				bad += !ok;
			}
			c += (n + BPF_RINGBUF_HDR_SZ + 7) & ~7u;
		}
		__atomic_store_n(cons, c, __ATOMIC_RELEASE);
	}
	int ok = got == written && !bad;
	printf("bpf-ringbuf-test: %d of %d records read, %d bad, %d padding skipped: %s\n",
	       got, written, bad, skipped, ok ? "PASS" : "FAIL");
	return !ok;
}
