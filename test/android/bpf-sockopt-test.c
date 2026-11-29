// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// cgroup getsockopt hook, as netd's self-test (getsockoptTest) uses it: a
// BPF_CGROUP_INET_SOCK_CREATE program creates socket storage (an
// SK_STORAGE map) for each new socket and stores 42 in it, and a
// BPF_CGROUP_GETSOCKOPT program on the same cgroup v2 directory answers an
// option the kernel doesn't know with that value (0xbad without storage),
// as netd's SO_ANDROID_DROP_REASON does. A task in that cgroup reads it
// with getsockopt() on a UDP socket.
//
//   bpf-sockopt-test CGROUP_DIR
#include <errno.h>
#include <stddef.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <netinet/in.h>
#include <linux/bpf.h>

static long bpf(int cmd, union bpf_attr *a)
{
	return syscall(__NR_bpf, cmd, a, sizeof(*a));
}

#define INSN(c, d, s, o, i) ((struct bpf_insn){ .code = (c), .dst_reg = (d), .src_reg = (s), .off = (o), .imm = (i) })
#define OPT 0x10001	/* no such SOL_SOCKET option */

static char log[65536];

static int load(int type, int attach, struct bpf_insn *insns, int n, const char *what)
{
	union bpf_attr a;

	memset(&a, 0, sizeof(a));
	a.prog_type = type;
	a.expected_attach_type = attach;
	a.insns = (uintptr_t)insns;
	a.insn_cnt = n;
	a.license = (uintptr_t)"GPL";
	a.log_buf = (uintptr_t)log;
	a.log_size = sizeof(log);
	a.log_level = 1;
	int fd = bpf(BPF_PROG_LOAD, &a);
	if (fd < 0)
		printf("%s\nbpf-sockopt-test: %s load: %s: FAIL\n", log, what, strerror(errno));
	return fd;
}

static int attach(int cg, int prog, int type, const char *what)
{
	union bpf_attr a;

	memset(&a, 0, sizeof(a));
	a.target_fd = cg;
	a.attach_bpf_fd = prog;
	a.attach_type = type;
	if (bpf(BPF_PROG_ATTACH, &a) == 0)
		return 0;
	printf("bpf-sockopt-test: attach %s: %s: FAIL\n", what, strerror(errno));
	return -1;
}

int main(int argc, char **argv)
{
	if (argc < 2) {
		fprintf(stderr, "usage: bpf-sockopt-test CGROUP_DIR\n");
		return 2;
	}

	/* BTF for the map: [1] int (4 bytes, signed), key and value */
	struct {
		struct { uint16_t magic; uint8_t version, flags; uint32_t hdr_len, type_off, type_len, str_off, str_len; } h;
		uint32_t t[4];
		char str[5];
	} __attribute__((packed)) btf = {
		{ 0xeb9f, 1, 0, 24, 0, 16, 16, 5 },
		{ 1, 1u << 24 /* BTF_KIND_INT */, 4, (1u << 24) | 32 /* signed, 32 bits */ },
		"\0int",
	};
	union bpf_attr a;
	memset(&a, 0, sizeof(a));
	a.btf = (uintptr_t)&btf;
	a.btf_size = sizeof(btf);
	a.btf_log_buf = (uintptr_t)log;
	a.btf_log_size = sizeof(log);
	a.btf_log_level = 1;
	int btf_fd = bpf(BPF_BTF_LOAD, &a);
	if (btf_fd < 0) {
		printf("%s\nbpf-sockopt-test: BTF load: %s: FAIL\n", log, strerror(errno));
		return 1;
	}
	memset(&a, 0, sizeof(a));
	a.map_type = BPF_MAP_TYPE_SK_STORAGE;
	a.key_size = 4;
	a.value_size = 4;
	a.map_flags = BPF_F_NO_PREALLOC;
	a.btf_fd = btf_fd;
	a.btf_key_type_id = 1;
	a.btf_value_type_id = 1;
	int map = bpf(BPF_MAP_CREATE, &a);
	if (map < 0) {
		printf("bpf-sockopt-test: sk_storage map: %s: FAIL\n", strerror(errno));
		return 1;
	}

	/* inet_create: v = sk_storage_get(map, sk, 0, F_CREATE); if (v) *v = 42 */
	struct bpf_insn create[] = {
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_2, BPF_REG_1, 0, 0),
		INSN(BPF_LD | BPF_DW | BPF_IMM, BPF_REG_1, BPF_PSEUDO_MAP_FD, 0, map),
		INSN(0, 0, 0, 0, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_3, 0, 0, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_4, 0, 0, BPF_SK_STORAGE_GET_F_CREATE),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_sk_storage_get),
		INSN(BPF_JMP | BPF_JEQ | BPF_K, BPF_REG_0, 0, 1, 0),
		INSN(BPF_ST | BPF_MEM | BPF_W, BPF_REG_0, 0, 0, 42),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_0, 0, 0, 1),
		INSN(BPF_JMP | BPF_EXIT, 0, 0, 0, 0),
	};
	/* getsockopt(OPT): answer sk_storage_get(map, ctx->sk, 0, 0)'s value, 0xbad if none */
	struct bpf_insn prog[] = {
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_6, BPF_REG_1, 0, 0),
		INSN(BPF_LDX | BPF_MEM | BPF_W, BPF_REG_4, BPF_REG_6, offsetof(struct bpf_sockopt, optname), 0),
		INSN(BPF_JMP | BPF_JNE | BPF_K, BPF_REG_4, 0, 17, OPT),
		INSN(BPF_LDX | BPF_MEM | BPF_DW, BPF_REG_2, BPF_REG_6, offsetof(struct bpf_sockopt, sk), 0),
		INSN(BPF_LD | BPF_DW | BPF_IMM, BPF_REG_1, BPF_PSEUDO_MAP_FD, 0, map),
		INSN(0, 0, 0, 0, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_3, 0, 0, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_4, 0, 0, 0),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_sk_storage_get),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_7, 0, 0, 0xbad),
		INSN(BPF_JMP | BPF_JEQ | BPF_K, BPF_REG_0, 0, 1, 0),
		INSN(BPF_LDX | BPF_MEM | BPF_W, BPF_REG_7, BPF_REG_0, 0, 0),
		INSN(BPF_LDX | BPF_MEM | BPF_DW, BPF_REG_2, BPF_REG_6, offsetof(struct bpf_sockopt, optval), 0),
		INSN(BPF_LDX | BPF_MEM | BPF_DW, BPF_REG_3, BPF_REG_6, offsetof(struct bpf_sockopt, optval_end), 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_5, BPF_REG_2, 0, 0),
		INSN(BPF_ALU64 | BPF_ADD | BPF_K, BPF_REG_5, 0, 0, 8),
		INSN(BPF_JMP | BPF_JGT | BPF_X, BPF_REG_5, BPF_REG_3, 3, 0),
		INSN(BPF_STX | BPF_MEM | BPF_DW, BPF_REG_2, BPF_REG_7, 0, 0),
		INSN(BPF_ST | BPF_MEM | BPF_W, BPF_REG_6, 0, offsetof(struct bpf_sockopt, optlen), 8),
		INSN(BPF_ST | BPF_MEM | BPF_W, BPF_REG_6, 0, offsetof(struct bpf_sockopt, retval), 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_0, 0, 0, 1),
		INSN(BPF_JMP | BPF_EXIT, 0, 0, 0, 0),
	};
	int cfd = load(BPF_PROG_TYPE_CGROUP_SOCK, BPF_CGROUP_INET_SOCK_CREATE, create,
		       sizeof(create) / sizeof(create[0]), "inet_create");
	int pfd = load(BPF_PROG_TYPE_CGROUP_SOCKOPT, BPF_CGROUP_GETSOCKOPT, prog,
		       sizeof(prog) / sizeof(prog[0]), "getsockopt");
	if (cfd < 0 || pfd < 0)
		return 1;

	char dir[256], procs[300];
	snprintf(dir, sizeof(dir), "%s/kw-sockopt", argv[1]);
	mkdir(dir, 0755);
	int cg = open(dir, O_RDONLY | O_DIRECTORY);
	if (cg < 0) {
		printf("bpf-sockopt-test: open %s: %s: FAIL\n", dir, strerror(errno));
		return 1;
	}
	if (attach(cg, cfd, BPF_CGROUP_INET_SOCK_CREATE, "inet_create") ||
	    attach(cg, pfd, BPF_CGROUP_GETSOCKOPT, "getsockopt"))
		return 1;
	snprintf(procs, sizeof(procs), "%s/cgroup.procs", dir);
	int pf = open(procs, O_WRONLY);
	if (pf < 0 || write(pf, "0", 1) != 1) {
		printf("bpf-sockopt-test: join %s: %s: FAIL\n", dir, strerror(errno));
		return 1;
	}
	close(pf);

	int s = socket(AF_INET6, SOCK_DGRAM | SOCK_CLOEXEC, 0);
	uint64_t v = 0xdeadc0dedeadbeefULL;
	socklen_t len = sizeof(v);
	int r = getsockopt(s, SOL_SOCKET, OPT, &v, &len);
	int e = errno;
	int ok = r == 0 && len == 8 && v == 42;
	printf("bpf-sockopt-test: getsockopt = %d (%s), len %u, value %#llx: %s\n",
	       r, r ? strerror(e) : "ok", (unsigned)len, (unsigned long long)v, ok ? "PASS" : "FAIL");
	return !ok;
}
