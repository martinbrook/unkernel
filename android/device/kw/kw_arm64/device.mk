# SPDX-License-Identifier: Apache-2.0
# Copyright (C) 2026 martin brook
DEVICE_PATH := device/kw/kw_arm64

PRODUCT_SHIPPING_API_LEVEL := 36
PRODUCT_USE_DYNAMIC_PARTITIONS := false
PRODUCT_BUILD_VENDOR_BOOT_IMAGE := true
# The kernel is built outside AOSP, so OTA packages carry no kernel info
PRODUCT_OTA_ENFORCE_VINTF_KERNEL_REQUIREMENTS := false

# fstab goes in the vendor ramdisk for first-stage mount (both where init
# looks after switching to /first_stage_ramdisk and at its root), and in vendor
# for second stage
PRODUCT_COPY_FILES += \
    $(DEVICE_PATH)/fstab.kw:$(TARGET_COPY_OUT_VENDOR_RAMDISK)/first_stage_ramdisk/fstab.kw \
    $(DEVICE_PATH)/fstab.kw:$(TARGET_COPY_OUT_VENDOR_RAMDISK)/fstab.kw \
    $(DEVICE_PATH)/fstab.kw:$(TARGET_COPY_OUT_VENDOR)/etc/fstab.kw \
    $(DEVICE_PATH)/init.kw.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/hw/init.kw.rc \
    $(DEVICE_PATH)/ueventd.kw.rc:$(TARGET_COPY_OUT_VENDOR)/etc/ueventd.rc

# kwemu is a slow software CPU
PRODUCT_VENDOR_PROPERTIES += \
    ro.hw_timeout_multiplier=20 \
    dalvik.vm.enable_uffd_gc=false \
    ro.hardware.egl=swiftshader

# Compile all dex code at build time; nothing is left to JIT at boot
WITH_DEXPREOPT := true
DONT_DEXPREOPT_PREBUILTS := false
PRODUCT_DEX_PREOPT_DEFAULT_COMPILER_FILTER := speed
PRODUCT_SYSTEM_SERVER_COMPILER_FILTER := speed
