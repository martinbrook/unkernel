// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// A minimal binder context manager for driver tests on a non-Android guest.
// It takes handle 0 on a binder device (default /dev/binder), as
// servicemanager does on Android, answers every two-way transaction with an
// empty reply, frees each buffer, and acknowledges reference requests.
// binderDriverInterfaceTest expects such a context manager to be running.
//
//   binder-ctxmgr [DEVICE] &
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>
#include <linux/android/binder.h>

#define MAP_SIZE (128 * 1024)

static int fd;

static int write_cmds(const void *buf, size_t len)
{
	struct binder_write_read bwr = {
		.write_size = len,
		.write_buffer = (uintptr_t)buf,
	};
	return ioctl(fd, BINDER_WRITE_READ, &bwr);
}

static void reply_empty(const struct binder_transaction_data *t)
{
	struct {
		uint32_t free_cmd;
		binder_uintptr_t buffer;
		uint32_t reply_cmd;
		struct binder_transaction_data tr;
	} __attribute__((packed)) out = {
		.free_cmd = BC_FREE_BUFFER,
		.buffer = t->data.ptr.buffer,
		.reply_cmd = BC_REPLY,
	};
	if (t->flags & TF_ONE_WAY) {
		write_cmds(&out, sizeof(uint32_t) + sizeof(binder_uintptr_t));
		return;
	}
	write_cmds(&out, sizeof(out));
}

static void ack_ref(uint32_t cmd, const struct binder_ptr_cookie *pc)
{
	struct {
		uint32_t cmd;
		struct binder_ptr_cookie pc;
	} __attribute__((packed)) out = { cmd, *pc };
	write_cmds(&out, sizeof(out));
}

int main(int argc, char **argv)
{
	const char *dev = argc > 1 ? argv[1] : "/dev/binder";
	uint32_t buf[1024];
	uint32_t looper = BC_ENTER_LOOPER;

	fd = open(dev, O_RDWR | O_CLOEXEC);
	if (fd < 0) {
		fprintf(stderr, "binder-ctxmgr: %s: %s\n", dev, strerror(errno));
		return 1;
	}
	if (mmap(NULL, MAP_SIZE, PROT_READ, MAP_PRIVATE, fd, 0) == MAP_FAILED ||
	    ioctl(fd, BINDER_SET_CONTEXT_MGR, 0) < 0) {
		fprintf(stderr, "binder-ctxmgr: %s\n", strerror(errno));
		return 1;
	}
	write_cmds(&looper, sizeof(looper));
	fprintf(stderr, "binder-ctxmgr: context manager on %s\n", dev);

	for (;;) {
		struct binder_write_read bwr = {
			.read_size = sizeof(buf),
			.read_buffer = (uintptr_t)buf,
		};
		if (ioctl(fd, BINDER_WRITE_READ, &bwr) < 0) {
			if (errno == EINTR)
				continue;
			perror("binder-ctxmgr: BINDER_WRITE_READ");
			return 1;
		}
		uint8_t *p = (uint8_t *)buf, *end = p + bwr.read_consumed;
		while (p + sizeof(uint32_t) <= end) {
			uint32_t cmd;
			memcpy(&cmd, p, sizeof(cmd));
			p += sizeof(cmd);
			switch (cmd) {
			case BR_TRANSACTION_SEC_CTX: {
				struct binder_transaction_data_secctx t;
				memcpy(&t, p, sizeof(t));
				reply_empty(&t.transaction_data);
				break;
			}
			case BR_TRANSACTION: {
				struct binder_transaction_data t;
				memcpy(&t, p, sizeof(t));
				reply_empty(&t);
				break;
			}
			case BR_INCREFS:
				ack_ref(BC_INCREFS_DONE, (void *)p);
				break;
			case BR_ACQUIRE:
				ack_ref(BC_ACQUIRE_DONE, (void *)p);
				break;
			default:
				break;
			}
			p += _IOC_SIZE(cmd);
		}
	}
}
