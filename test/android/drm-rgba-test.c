// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// virtio-gpu KMS takes the framebuffer formats Android's composers scan
// out: SurfaceFlinger's client target is RGBA_8888 (DRM ABGR8888) or
// RGBX_8888 (XBGR8888), which the ranchu composer hands to drmModeAddFB2
// as it is. For each format: ADDFB2 on a dumb buffer, then SETCRTC with it
// on the first connected connector (the primary plane's format list).
// XRGB8888 must keep working, ARGB8888 is a framebuffer but (as upstream)
// not a primary plane format (the cursor's), and RGB565 stays refused.
// Needs a display with virtio-gpu (the CLI's --gpu).
//
//   drm-rgba-test [/dev/dri/card0]
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <drm/drm.h>
#include <drm/drm_mode.h>
#include <drm/drm_fourcc.h>

static int fd;

static int io(unsigned long req, void *arg)
{
	int r;
	do r = ioctl(fd, req, arg); while (r < 0 && (errno == EINTR || errno == EAGAIN));
	return r < 0 ? -errno : 0;
}

int main(int argc, char **argv)
{
	const char *dev = argc > 1 ? argv[1] : "/dev/dri/card0";
	fd = open(dev, O_RDWR | O_CLOEXEC);
	if (fd < 0) {
		printf("drm-rgba-test: %s: %s: FAIL\n", dev, strerror(errno));
		return 1;
	}
	struct drm_set_client_cap cap = { DRM_CLIENT_CAP_UNIVERSAL_PLANES, 1 };
	io(DRM_IOCTL_SET_CLIENT_CAP, &cap);

	uint32_t crtcs[8], conns[8], encs[8];
	struct drm_mode_card_res res = { 0 };
	res.crtc_id_ptr = (uintptr_t)crtcs; res.count_crtcs = 8;
	res.connector_id_ptr = (uintptr_t)conns; res.count_connectors = 8;
	res.encoder_id_ptr = (uintptr_t)encs; res.count_encoders = 8;
	if (io(DRM_IOCTL_MODE_GETRESOURCES, &res) || !res.count_crtcs || !res.count_connectors) {
		printf("drm-rgba-test: no CRTC or connector: FAIL\n");
		return 1;
	}
	struct drm_mode_modeinfo modes[16];
	struct drm_mode_get_connector conn = { 0 };
	uint32_t conn_id = 0;
	for (unsigned i = 0; i < res.count_connectors && !conn_id; i++) {
		/* the first call, with count_modes 0, probes the modes */
		memset(&conn, 0, sizeof(conn));
		conn.connector_id = conns[i];
		if (io(DRM_IOCTL_MODE_GETCONNECTOR, &conn) || conn.connection != 1 || !conn.count_modes)
			continue;
		memset(&conn, 0, sizeof(conn));
		conn.connector_id = conns[i];
		conn.modes_ptr = (uintptr_t)modes;
		conn.count_modes = 16;
		if (!io(DRM_IOCTL_MODE_GETCONNECTOR, &conn) && conn.connection == 1 && conn.count_modes)
			conn_id = conns[i];
	}
	if (!conn_id) {
		printf("drm-rgba-test: no connected connector: FAIL\n");
		return 1;
	}
	struct drm_mode_modeinfo *m = &modes[0];

	struct drm_mode_create_dumb dumb = { .width = m->hdisplay, .height = m->vdisplay, .bpp = 32 };
	if (io(DRM_IOCTL_MODE_CREATE_DUMB, &dumb)) {
		printf("drm-rgba-test: create dumb: FAIL\n");
		return 1;
	}
	/* ok: 2 = scanout works, 1 = a framebuffer only, 0 = refused */
	static const struct { uint32_t fourcc; const char *name; int ok; } fmts[] = {
		{ DRM_FORMAT_XRGB8888, "XRGB8888", 2 },
		{ DRM_FORMAT_ARGB8888, "ARGB8888", 1 },
		{ DRM_FORMAT_ABGR8888, "ABGR8888", 2 },
		{ DRM_FORMAT_XBGR8888, "XBGR8888", 2 },
		{ DRM_FORMAT_RGB565, "RGB565", 0 },
	};
	int fails = 0;
	for (unsigned i = 0; i < sizeof(fmts) / sizeof(fmts[0]); i++) {
		struct drm_mode_fb_cmd2 fb = { .width = m->hdisplay, .height = m->vdisplay, .pixel_format = fmts[i].fourcc };
		fb.handles[0] = dumb.handle;
		fb.pitches[0] = dumb.pitch;
		int r = io(DRM_IOCTL_MODE_ADDFB2, &fb), s = 1;
		if (!r) {
			struct drm_mode_crtc crtc = { .crtc_id = crtcs[0], .fb_id = fb.fb_id, .set_connectors_ptr = (uintptr_t)&conn_id, .count_connectors = 1, .mode = *m, .mode_valid = 1 };
			s = io(DRM_IOCTL_MODE_SETCRTC, &crtc);
		}
		int ok = fmts[i].ok == 2 ? !r && !s : fmts[i].ok == 1 ? !r && s : r != 0;
		printf("  %-9s addfb2 %s, setcrtc %s: %s\n", fmts[i].name, r ? strerror(-r) : "ok",
		       r ? "-" : s ? strerror(-s) : "ok", ok ? "ok" : "FAIL");
		fails += !ok;
		if (!r) {
			struct drm_mode_crtc off = { .crtc_id = crtcs[0] };
			io(DRM_IOCTL_MODE_SETCRTC, &off);
			io(DRM_IOCTL_MODE_RMFB, &fb.fb_id);
		}
	}
	printf("drm-rgba-test: %d failure(s): %s\n", fails, fails ? "FAIL" : "PASS");
	return !!fails;
}
