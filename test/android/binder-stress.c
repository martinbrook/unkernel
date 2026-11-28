// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// Binder stress test: transactions with fd passing between processes.
//
//   binder-stress [-d DEVICE] [-c CLIENTS] [-n ITERATIONS] [-t SERVER_THREADS]
//
// A server process becomes the context manager of DEVICE (default
// /dev/binderfs/vndbinder, so it does not clash with another context
// manager) and runs SERVER_THREADS looper threads. CLIENTS client
// processes each send ITERATIONS two-way transactions to handle 0. Each
// transaction carries a binder_fd_object (a memfd holding a per-transaction
// tag) and a payload of 0 to 4000 bytes. The server reads the tag through
// the fd it received, checksums the payload, closes the fd and replies with
// both. The client checks the reply. At the end the server checks that it
// leaked no fds. Exit 0 when every transaction checked out.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <dirent.h>
#include <linux/android/binder.h>

#define MAP_SIZE (1024 * 1024)
#define MAX_PAYLOAD 4000
#define CODE_STRESS 1
#define CODE_DONE 2

struct req {
	struct binder_fd_object fdo;
	uint64_t tag;
	uint32_t len;
	uint8_t payload[MAX_PAYLOAD];
};

struct rep {
	uint64_t tag_seen;
	uint32_t sum;
	int32_t err;
};

static const char *dev = "/dev/binderfs/vndbinder";
static int fd;

static uint32_t checksum(const uint8_t *p, uint32_t n)
{
	uint32_t h = 2166136261u;
	for (uint32_t i = 0; i < n; i++)
		h = (h ^ p[i]) * 16777619u;
	return h;
}

static int bwr(void *wbuf, size_t wlen, void *rbuf, size_t rlen, size_t *rgot)
{
	struct binder_write_read b = {
		.write_size = wlen, .write_buffer = (uintptr_t)wbuf,
		.read_size = rlen, .read_buffer = (uintptr_t)rbuf,
	};
	int r;
	do
		r = ioctl(fd, BINDER_WRITE_READ, &b);
	while (r < 0 && errno == EINTR);
	if (rgot)
		*rgot = b.read_consumed;
	return r;
}

static int count_fds(void)
{
	int n = 0;
	DIR *d = opendir("/proc/self/fd");
	if (!d)
		return -1;
	while (readdir(d))
		n++;
	closedir(d);
	return n - 3; /* ., .. and the DIR's own fd */
}

/* ---- server ---- */

static volatile int done_clients, nclients;
static volatile long served, server_errors;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void serve(const struct binder_transaction_data *t)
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
	struct rep r = { 0 };

	if (t->code == CODE_DONE) {
		pthread_mutex_lock(&lock);
		done_clients++;
		pthread_mutex_unlock(&lock);
	} else {
		const struct req *q = (const void *)(uintptr_t)t->data.ptr.buffer;
		size_t hdr = offsetof(struct req, payload);
		if (t->data_size < hdr || t->offsets_size != sizeof(binder_size_t) ||
		    q->fdo.hdr.type != BINDER_TYPE_FD || hdr + q->len > t->data_size) {
			r.err = 1;
		} else {
			int f = q->fdo.fd;
			if (pread(f, &r.tag_seen, sizeof(r.tag_seen), 0) != sizeof(r.tag_seen))
				r.err = 2;
			if (close(f) < 0)
				r.err = 3;
			r.sum = checksum(q->payload, q->len);
		}
		pthread_mutex_lock(&lock);
		served++;
		if (r.err)
			server_errors++;
		pthread_mutex_unlock(&lock);
	}
	out.tr.data_size = sizeof(r);
	out.tr.data.ptr.buffer = (uintptr_t)&r;
	if (bwr(&out, sizeof(out), NULL, 0, NULL) < 0)
		perror("server: reply");
}

static void *looper(void *arg)
{
	uint32_t cmd = arg ? BC_ENTER_LOOPER : BC_REGISTER_LOOPER;
	uint32_t buf[512];

	(void)arg;
	bwr(&cmd, sizeof(cmd), NULL, 0, NULL);
	for (;;) {
		size_t got;
		if (bwr(NULL, 0, buf, sizeof(buf), &got) < 0) {
			perror("server: read");
			exit(1);
		}
		uint8_t *p = (uint8_t *)buf, *end = p + got;
		while (p + 4 <= end) {
			uint32_t c;
			memcpy(&c, p, 4);
			p += 4;
			if (c == BR_TRANSACTION || c == BR_TRANSACTION_SEC_CTX) {
				struct binder_transaction_data t;
				memcpy(&t, p, sizeof(t));
				serve(&t);
			} else if (c == BR_INCREFS || c == BR_ACQUIRE) {
				struct { uint32_t c; struct binder_ptr_cookie pc; }
					__attribute__((packed)) a = {
					c == BR_INCREFS ? BC_INCREFS_DONE : BC_ACQUIRE_DONE };
				memcpy(&a.pc, p, sizeof(a.pc));
				bwr(&a, sizeof(a), NULL, 0, NULL);
			}
			p += _IOC_SIZE(c);
		}
	}
	return NULL;
}

static int run_server(int threads, int ready_fd)
{
	int base_fds;
	pthread_t th;

	/* As servicemanager does: a context manager node that accepts fds. */
	struct flat_binder_object obj = { .flags = FLAT_BINDER_FLAG_ACCEPTS_FDS };

	if (mmap(NULL, MAP_SIZE, PROT_READ, MAP_PRIVATE, fd, 0) == MAP_FAILED ||
	    ioctl(fd, BINDER_SET_CONTEXT_MGR_EXT, &obj) < 0) {
		perror("server: setup");
		return 1;
	}
	uint32_t max = threads;
	ioctl(fd, BINDER_SET_MAX_THREADS, &max);
	base_fds = count_fds();
	for (int i = 0; i < threads; i++)
		pthread_create(&th, NULL, looper, (void *)1);
	if (write(ready_fd, "r", 1) != 1)
		return 1;
	close(ready_fd);
	base_fds--; /* ready_fd */
	while (done_clients < nclients)
		usleep(20000);
	usleep(100000);
	int leaked = count_fds() - base_fds;
	printf("server: %ld transactions, %ld errors, %d fds leaked\n",
	       served, server_errors, leaked);
	return server_errors || leaked ? 1 : 0;
}

/* ---- client ---- */

static int run_client(int id, int iters)
{
	static struct req q;
	uint32_t buf[256];
	unsigned seed = 0x9e3779b9u * (id + 1);
	int bad = 0;

	if (mmap(NULL, MAP_SIZE, PROT_READ, MAP_PRIVATE, fd, 0) == MAP_FAILED) {
		perror("client: mmap");
		return 1;
	}
	for (int i = 0; i <= iters; i++) {
		int last = i == iters, mfd = -1;
		binder_size_t off = 0;
		struct {
			uint32_t cmd;
			struct binder_transaction_data tr;
		} __attribute__((packed)) tx = { .cmd = BC_TRANSACTION };

		tx.tr.target.handle = 0;
		tx.tr.code = last ? CODE_DONE : CODE_STRESS;
		tx.tr.flags = TF_ACCEPT_FDS;
		if (!last) {
			uint64_t tag = ((uint64_t)getpid() << 32) | i;
			mfd = memfd_create("binder-stress", MFD_CLOEXEC);
			if (mfd < 0 || pwrite(mfd, &tag, sizeof(tag), 0) != sizeof(tag)) {
				perror("client: memfd");
				return 1;
			}
			q.fdo.hdr.type = BINDER_TYPE_FD;
			q.fdo.fd = mfd;
			q.tag = tag;
			q.len = rand_r(&seed) % (MAX_PAYLOAD + 1);
			for (uint32_t k = 0; k < q.len; k++)
				q.payload[k] = rand_r(&seed);
			tx.tr.data_size = offsetof(struct req, payload) + q.len;
			tx.tr.offsets_size = sizeof(off);
			tx.tr.data.ptr.buffer = (uintptr_t)&q;
			tx.tr.data.ptr.offsets = (uintptr_t)&off;
		}
		size_t got;
		void *w = &tx;
		size_t wlen = sizeof(tx);
		int have_reply = 0;
		while (!have_reply) {
			if (bwr(w, wlen, buf, sizeof(buf), &got) < 0) {
				perror("client: transact");
				return 1;
			}
			w = NULL;
			wlen = 0;
			uint8_t *p = (uint8_t *)buf, *end = p + got;
			while (p + 4 <= end) {
				uint32_t c;
				memcpy(&c, p, 4);
				p += 4;
				if (c == BR_REPLY) {
					struct binder_transaction_data t;
					struct rep r;
					memcpy(&t, p, sizeof(t));
					memcpy(&r, (void *)(uintptr_t)t.data.ptr.buffer, sizeof(r));
					if (!last && (t.data_size != sizeof(r) || r.err || r.tag_seen != q.tag ||
						      r.sum != checksum(q.payload, q.len))) {
						fprintf(stderr, "client %d: bad reply at %d (err %d)\n", id, i, r.err);
						bad++;
					}
					struct { uint32_t c; binder_uintptr_t b; } __attribute__((packed))
						fr = { BC_FREE_BUFFER, t.data.ptr.buffer };
					bwr(&fr, sizeof(fr), NULL, 0, NULL);
					have_reply = 1;
				} else if (c == BR_DEAD_REPLY || c == BR_FAILED_REPLY) {
					fprintf(stderr, "client %d: %s at %d\n", id,
						c == BR_DEAD_REPLY ? "BR_DEAD_REPLY" : "BR_FAILED_REPLY", i);
					return 1;
				}
				p += _IOC_SIZE(c);
			}
		}
		if (mfd >= 0)
			close(mfd);
	}
	return bad ? 1 : 0;
}

int main(int argc, char **argv)
{
	int clients = 4, iters = 2000, threads = 4, opt, ready[2], status, fails = 0;
	struct timespec t0, t1;

	while ((opt = getopt(argc, argv, "d:c:n:t:")) != -1) {
		switch (opt) {
		case 'd': dev = optarg; break;
		case 'c': clients = atoi(optarg); break;
		case 'n': iters = atoi(optarg); break;
		case 't': threads = atoi(optarg); break;
		default:
			fprintf(stderr, "usage: %s [-d DEV] [-c CLIENTS] [-n ITERS] [-t THREADS]\n", argv[0]);
			return 2;
		}
	}
	nclients = clients;
	if (pipe(ready) < 0)
		return 1;
	pid_t server = fork();
	if (server == 0) {
		close(ready[0]);
		fd = open(dev, O_RDWR | O_CLOEXEC);
		if (fd < 0) {
			perror(dev);
			_exit(1);
		}
		_exit(run_server(threads, ready[1]));
	}
	close(ready[1]);
	char c;
	if (read(ready[0], &c, 1) != 1) {
		fprintf(stderr, "binder-stress: server did not start\n");
		return 1;
	}
	clock_gettime(CLOCK_MONOTONIC, &t0);
	for (int i = 0; i < clients; i++) {
		if (fork() == 0) {
			fd = open(dev, O_RDWR | O_CLOEXEC);
			if (fd < 0) {
				perror(dev);
				_exit(1);
			}
			_exit(run_client(i, iters));
		}
	}
	for (int i = 0; i < clients; i++) {
		if (wait(&status) < 0 || !WIFEXITED(status) || WEXITSTATUS(status))
			fails++;
	}
	clock_gettime(CLOCK_MONOTONIC, &t1);
	if (fails)
		kill(server, SIGKILL); /* it waits for every client's CODE_DONE */
	double s = (t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) / 1e9;
	if (waitpid(server, &status, 0) < 0 || !WIFEXITED(status) || WEXITSTATUS(status))
		fails++;
	long total = (long)clients * iters;
	printf("binder-stress: %d clients x %d transactions with fds, %d server threads, "
	       "%.2f s, %.0f tx/s, %.1f us/tx: %s\n",
	       clients, iters, threads, s, total / s, s * 1e6 / total,
	       fails ? "FAIL" : "PASS");
	return fails ? 1 : 0;
}
