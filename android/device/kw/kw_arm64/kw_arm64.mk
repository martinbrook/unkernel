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

# ART without the userfaultfd GC (dalvik.vm.enable_uffd_gc=false, device.mk):
# the boot image is then built for the CC collector, with read barriers, as
# the runtime runs; else zygote rejects boot.art (read barrier state
# mismatch) and recompiles it at every start. Set here, after the inherits:
# generic_system.mk's ART config sets it first, and for a single-value
# product variable the first inherited value wins over device.mk's.
PRODUCT_ENABLE_UFFD_GC := false

PRODUCT_NAME := kw_arm64
PRODUCT_DEVICE := kw_arm64
PRODUCT_BRAND := unkernel
PRODUCT_MODEL := unkernel kw_arm64
PRODUCT_MANUFACTURER := unkernel
