// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// Minimal stand-in for libbinder's ProcessState::isDriverFeatureEnabled,
// which reads binderfs' features directory the same way.
#pragma once
#include <fcntl.h>
#include <unistd.h>
namespace android {
class ProcessState {
public:
	enum class DriverFeature { ONEWAY_SPAM_DETECTION, EXTENDED_ERROR, FREEZE_NOTIFICATION };
	static bool isDriverFeatureEnabled(DriverFeature f) {
		const char *n = f == DriverFeature::ONEWAY_SPAM_DETECTION ? "oneway_spam_detection"
			: f == DriverFeature::EXTENDED_ERROR ? "extended_error" : "freeze_notification";
		char p[128], c = 0;
		snprintf(p, sizeof p, "/dev/binderfs/features/%s", n);
		int fd = open(p, O_RDONLY | O_CLOEXEC);
		if (fd < 0) return false;
		bool on = read(fd, &c, 1) == 1 && c == '1';
		close(fd);
		return on;
	}
};
} // namespace android
