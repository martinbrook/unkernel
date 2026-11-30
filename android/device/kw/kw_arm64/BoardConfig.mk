# SPDX-License-Identifier: Apache-2.0
# Copyright (C) 2026 martin brook
# kwemu implements ARMv8.0 only: no LSE atomics, no PAC/BTI, no SVE
TARGET_ARCH := arm64
TARGET_ARCH_VARIANT := armv8-a
TARGET_CPU_VARIANT := generic
TARGET_CPU_ABI := arm64-v8a
TARGET_SUPPORTS_64_BIT_APPS := true

# The kernel is unkernel's wasm build, outside AOSP. No modules, 4K pages.
TARGET_NO_KERNEL := true
TARGET_NO_BOOTLOADER := true
TARGET_NO_RECOVERY := true
BOARD_KERNEL_PAGE_SIZE := 4096
TARGET_BOOTS_16K := false

# boot.img and vendor_boot.img only carry the ramdisks, which unkernel's
# CLI loads as one initrd (generic ramdisk, then vendor ramdisk)
BOARD_BOOT_HEADER_VERSION := 4
BOARD_MKBOOTIMG_ARGS += --header_version $(BOARD_BOOT_HEADER_VERSION)
BOARD_RAMDISK_USE_LZ4 := false
BOARD_BOOTIMAGE_PARTITION_SIZE := 0x04000000
BOARD_VENDOR_BOOTIMAGE_PARTITION_SIZE := 0x04000000

# Flat partitions first; dynamic partitions (dm-linear) later. Raw images,
# not sparse ones: kwblk serves the files as they are
TARGET_USERIMAGES_SPARSE_EXT_DISABLED := true
TARGET_USERIMAGES_SPARSE_EROFS_DISABLED := true
BOARD_SYSTEMIMAGE_FILE_SYSTEM_TYPE := erofs
# Uncompressed erofs for now. AOSP's mkfs.erofs has no zstd, and unkernel
# can't read lz4: erofs maps scattered output pages with vm_map_ram, which
# VMALLOC_FLAT can't do (.agents/kernel/config.md). Unset, the build
# defaults to lz4hc; "none" makes build_image pass no -z to mkfs.erofs.
BOARD_EROFS_COMPRESSOR := none
BOARD_VENDORIMAGE_FILE_SYSTEM_TYPE := erofs
TARGET_COPY_OUT_VENDOR := vendor
BOARD_USES_PRODUCTIMAGE := false
TARGET_COPY_OUT_PRODUCT := system/product
TARGET_COPY_OUT_SYSTEM_EXT := system/system_ext
BOARD_SYSTEMIMAGE_PARTITION_RESERVED_SIZE := 0
BOARD_VENDORIMAGE_PARTITION_SIZE := 268435456
BOARD_USERDATAIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_USERDATAIMAGE_PARTITION_SIZE := 4294967296

# AVB off for now (no bootloader to verify anything)
BOARD_AVB_ENABLE := false

# A /metadata mount point in the root (create_root_structure.mk): init.kw.rc
# mounts a tmpfs there, for aconfigd's flag storage (/metadata/aconfig)
BOARD_USES_METADATA_PARTITION := true

BOARD_SEPOLICY_DIRS += device/kw/kw_arm64/sepolicy
# minigbm's (dontaudits for its debug property)
BOARD_VENDOR_SEPOLICY_DIRS += external/minigbm/cros_gralloc/sepolicy

# The device VINTF manifest; without it servicemanager reads no vendor HAL
# fragments (KeyMint)
DEVICE_MANIFEST_FILE := device/kw/kw_arm64/manifest.xml
