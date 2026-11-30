// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// BPF programs on tracepoints, as Android's bpfloader loads them (gpuMem on
// gpu_mem/gpu_mem_total, timeInState on sched_switch): loads a
// BPF_PROG_TYPE_TRACEPOINT program that reads its context and counts calls
// in an array map, attaches it to sched/sched_switch as libbpf_android does
// (perf_event_open(PERF_TYPE_TRACEPOINT) on CPU 0 and PERF_EVENT_IOC_SET_BPF:
// the program then runs on every CPU), checks that it counts on each CPU,
// then attaches it to gpu_mem/gpu_mem_total.
// Mounts tracefs on /sys/kernel/tracing when it isn't there.
//
//   bpf-tracepoint-test
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <linux/bpf.h>
#include <linux/perf_event.h>

#define TRACEFS "/sys/kernel/tracing"

static long bpf(int cmd, union bpf_attr *a)
{
	return syscall(__NR_bpf, cmd, a, sizeof(*a));
}

#define INSN(c, d, s, o, i) ((struct bpf_insn){ .code = (c), .dst_reg = (d), .src_reg = (s), .off = (o), .imm = (i) })

static int event_id(const char *ev)
{
	char path[256], buf[32] = "";
	snprintf(path, sizeof(path), TRACEFS "/events/%s/id", ev);
	int fd = open(path, O_RDONLY);
	if (fd < 0) {
		printf("FAIL open %s: %s\n", path, strerror(errno));
		return -1;
	}
	read(fd, buf, sizeof(buf) - 1);
	close(fd);
	return atoi(buf);
}

static int attach(int prog, const char *ev)
{
	int id = event_id(ev);
	if (id <= 0)
		return -1;
	struct perf_event_attr pa = {
		.type = PERF_TYPE_TRACEPOINT, .size = sizeof(pa),
		.config = id, .sample_period = 1, .wakeup_events = 1,
	};
	int fd = syscall(__NR_perf_event_open, &pa, -1, 0, -1, PERF_FLAG_FD_CLOEXEC);
	if (fd < 0) {
		printf("FAIL perf_event_open %s: %s\n", ev, strerror(errno));
		return -1;
	}
	if (ioctl(fd, PERF_EVENT_IOC_SET_BPF, prog) ||
	    ioctl(fd, PERF_EVENT_IOC_ENABLE, 0)) {
		printf("FAIL attach %s: %s\n", ev, strerror(errno));
		return -1;
	}
	return fd;
}

int main(void)
{
	if (access(TRACEFS "/events", F_OK) &&
	    mount("tracefs", TRACEFS, "tracefs", 0, NULL)) {
		printf("FAIL mount tracefs: %s\n", strerror(errno));
		return 1;
	}
	int ncpu = sysconf(_SC_NPROCESSORS_ONLN);

	union bpf_attr a = { 0 };
	a.map_type = BPF_MAP_TYPE_ARRAY;
	a.key_size = 4;
	a.value_size = 8;
	a.max_entries = 64;
	int map = bpf(BPF_MAP_CREATE, &a);
	if (map < 0) {
		printf("FAIL map: %s\n", strerror(errno));
		return 1;
	}

	struct bpf_insn prog[] = {
		INSN(BPF_LDX | BPF_MEM | BPF_DW, BPF_REG_7, BPF_REG_1, 8, 0),	// r7 = ctx field at 8
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_get_smp_processor_id),
		INSN(BPF_STX | BPF_MEM | BPF_W, BPF_REG_10, BPF_REG_0, -4, 0),	// key = cpu
		INSN(BPF_ALU64 | BPF_MOV | BPF_X, BPF_REG_2, BPF_REG_10, 0, 0),
		INSN(BPF_ALU64 | BPF_ADD | BPF_K, BPF_REG_2, 0, 0, -4),
		INSN(BPF_LD | BPF_IMM | BPF_DW, BPF_REG_1, BPF_PSEUDO_MAP_FD, 0, map),
		INSN(0, 0, 0, 0, 0),
		INSN(BPF_JMP | BPF_CALL, 0, 0, 0, BPF_FUNC_map_lookup_elem),
		INSN(BPF_JMP | BPF_JEQ | BPF_K, BPF_REG_0, 0, 2, 0),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_1, 0, 0, 1),
		INSN(BPF_STX | BPF_ATOMIC | BPF_DW, BPF_REG_0, BPF_REG_1, 0, BPF_ADD),
		INSN(BPF_ALU64 | BPF_MOV | BPF_K, BPF_REG_0, 0, 0, 0),
		INSN(BPF_JMP | BPF_EXIT, 0, 0, 0, 0),
	};
	static char log[8192];
	memset(&a, 0, sizeof(a));
	a.prog_type = BPF_PROG_TYPE_TRACEPOINT;
	a.insns = (uintptr_t)prog;
	a.insn_cnt = sizeof(prog) / sizeof(prog[0]);
	a.license = (uintptr_t)"GPL";
	a.log_buf = (uintptr_t)log;
	a.log_size = sizeof(log);
	a.log_level = 1;
	int pfd = bpf(BPF_PROG_LOAD, &a);
	if (pfd < 0) {
		printf("FAIL prog load: %s\n%s\n", strerror(errno), log);
		return 1;
	}

	if (ncpu > 64)
		ncpu = 64;
	int fd = attach(pfd, "sched/sched_switch");
	if (fd < 0)
		return 1;
	// sleep on every CPU so each one switches
	for (int c = 1; c < ncpu; c++)
		if (fork() == 0) {
			for (int i = 0; i < 50; i++)
				usleep(2000);
			_exit(0);
		}
	for (int i = 0; i < 50; i++)
		usleep(2000);
	while (wait(NULL) > 0)
		;
	int bad = 0;
	for (uint32_t key = 0; key < (uint32_t)ncpu; key++) {
		uint64_t n = 0;
		memset(&a, 0, sizeof(a));
		a.map_fd = map;
		a.key = (uintptr_t)&key;
		a.value = (uintptr_t)&n;
		if (bpf(BPF_MAP_LOOKUP_ELEM, &a)) {
			printf("FAIL lookup: %s\n", strerror(errno));
			return 1;
		}
		printf("sched_switch: cpu %u ran the program %llu times\n", key,
		       (unsigned long long)n);
		bad += n == 0;
	}
	close(fd);
	if (bad) {
		printf("FAIL %d CPUs never ran the program\n", bad);
		return 1;
	}

	fd = attach(pfd, "gpu_mem/gpu_mem_total");
	if (fd < 0)
		return 1;
	printf("gpu_mem_total: attached\n");
	printf("PASS\n");
	return 0;
}
