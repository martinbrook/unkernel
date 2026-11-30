// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// BPF hash maps without preallocation (BPF_F_NO_PREALLOC), as netd's
// uid_permission_chunk_map (size -900 in bpf/progs/netd.c): each update
// allocates its element through the BPF memory allocator (bpf_mem_alloc).
// ConnectivityService's first write to that map failed with ENOMEM on
// unkernel. Creates the map, writes N keys from user space, reads them
// back, deletes them, and writes them again (the freed elements reused).
//
//   bpf-noprealloc-test [N]
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/syscall.h>
#include <linux/bpf.h>

static long bpf(int cmd, union bpf_attr *a)
{
	return syscall(__NR_bpf, cmd, a, sizeof(*a));
}

static int op(int cmd, int map, uint32_t *key, void *val, uint64_t flags)
{
	union bpf_attr a;
	memset(&a, 0, sizeof(a));
	a.map_fd = map;
	a.key = (uintptr_t)key;
	a.value = (uintptr_t)val;
	a.flags = flags;
	return bpf(cmd, &a) < 0 ? -errno : 0;
}

int main(int argc, char **argv)
{
	int n = argc > 1 ? atoi(argv[1]) : 900;
	union bpf_attr a;
	memset(&a, 0, sizeof(a));
	a.map_type = BPF_MAP_TYPE_HASH;
	a.key_size = 4;
	a.value_size = 8; /* netd's UidPermissionChunk */
	a.max_entries = n;
	a.map_flags = BPF_F_NO_PREALLOC;
	int map = bpf(BPF_MAP_CREATE, &a);
	if (map < 0) {
		printf("bpf-noprealloc-test: map create: %s: FAIL\n", strerror(errno));
		return 1;
	}
	int bad = 0;
	for (int round = 0; round < 2; round++) {
		for (uint32_t k = 0; k < (uint32_t)n; k++) {
			uint64_t v = k * 3ull + round;
			int r = op(BPF_MAP_UPDATE_ELEM, map, &k, &v, BPF_ANY);
			if (r) {
				printf("bpf-noprealloc-test: round %d update %u: %s: FAIL\n", round, k, strerror(-r));
				return 1;
			}
		}
		for (uint32_t k = 0; k < (uint32_t)n; k++) {
			uint64_t v = 0;
			bad += op(BPF_MAP_LOOKUP_ELEM, map, &k, &v, 0) || v != k * 3ull + round;
		}
		for (uint32_t k = 0; k < (uint32_t)n; k++)
			bad += op(BPF_MAP_DELETE_ELEM, map, &k, NULL, 0) != 0;
	}
	printf("bpf-noprealloc-test: %d keys, 2 rounds, %d bad: %s\n", n, bad, bad ? "FAIL" : "PASS");
	return !!bad;
}
