// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 martin brook
// Minimal stand-in for libbinder's IBinder.h: only what
// binderDriverInterfaceTest uses, so the test builds without libbinder.
#pragma once
#include <stdint.h>
#include <linux/android/binder.h>
namespace android {
class IBinder {
public:
	enum { PING_TRANSACTION = B_PACK_CHARS('_', 'P', 'N', 'G') };
};
} // namespace android
