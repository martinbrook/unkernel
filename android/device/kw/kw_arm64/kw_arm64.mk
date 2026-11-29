# SPDX-License-Identifier: Apache-2.0
# Copyright (C) 2026 martin brook
# kw_arm64: AOSP on unkernel (Linux on arch/wasm, user space on kwemu's
# ARMv8.0 CPU). 64-bit only, no kernel modules, no bootloader.
$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit_only.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/generic_system.mk)
# First-stage init and its tools go in the generic ramdisk
$(call inherit-product, $(SRC_TARGET_DIR)/product/generic_ramdisk.mk)
# The vendor side: vendor sepolicy (plat_sepolicy_vers.txt, the non-system
# policy), vndservicemanager and the vendor manifests
$(call inherit-product, $(SRC_TARGET_DIR)/product/base_vendor.mk)
$(call inherit-product, device/kw/kw_arm64/device.mk)

PRODUCT_NAME := kw_arm64
PRODUCT_DEVICE := kw_arm64
PRODUCT_BRAND := unkernel
PRODUCT_MODEL := unkernel kw_arm64
PRODUCT_MANUFACTURER := unkernel
