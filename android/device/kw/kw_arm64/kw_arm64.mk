# SPDX-License-Identifier: Apache-2.0
# Copyright (C) 2026 martin brook
# kw_arm64: AOSP on unkernel (Linux on arch/wasm, user space on kwemu's
# ARMv8.0 CPU). 64-bit only, no kernel modules, no bootloader.
$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit_only.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/generic_system.mk)
# The system_ext and product sides, as aosp_arm64.mk: SystemUI, Launcher3QuickStep,
# Settings (FallbackHome) and the other UI apps. No system_ext or product
# partitions, so they go in system.img under system/system_ext and system/product.
$(call inherit-product, $(SRC_TARGET_DIR)/product/handheld_system_ext.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/telephony_system_ext.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/aosp_product.mk)
# First-stage init and its tools go in the generic ramdisk
$(call inherit-product, $(SRC_TARGET_DIR)/product/generic_ramdisk.mk)
# The vendor side: vendor sepolicy (plat_sepolicy_vers.txt, the non-system
# policy), vndservicemanager and the vendor manifests
$(call inherit-product, $(SRC_TARGET_DIR)/product/base_vendor.mk)
$(call inherit-product, device/kw/kw_arm64/device.mk)

# kw's flag values over build/release's (release/: android.server's
# enable_theme_service off, see release/aconfig/trunk_staging)
PRODUCT_RELEASE_CONFIG_MAPS += $(wildcard device/kw/kw_arm64/release/release_config_map.textproto)

# ART without the userfaultfd GC (device.mk sets dalvik.vm.enable_uffd_gc=false):
# the boot image is then built for the CC collector, with read barriers, as the
# runtime runs it; else zygote rejects boot.art (read barrier state mismatch).
# Here, not in device.mk: an inherited product's value wins over a later one's,
# and default_art_config.mk (generic_system.mk) sets it to default.
PRODUCT_ENABLE_UFFD_GC := false

# 4K pages (BoardConfig.mk TARGET_BOOTS_16K := false): don't require prebuilts
# to be 16K-aligned, which the sdv Mesa (device.mk) is not
PRODUCT_CHECK_PREBUILT_MAX_PAGE_SIZE := false

PRODUCT_NAME := kw_arm64
PRODUCT_DEVICE := kw_arm64
PRODUCT_BRAND := unkernel
PRODUCT_MODEL := unkernel kw_arm64
PRODUCT_MANUFACTURER := unkernel
