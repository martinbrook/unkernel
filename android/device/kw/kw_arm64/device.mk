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

# APEX payloads uncompressed too (apexer defaults to lz4hc): unkernel can't
# read lz4 erofs (BoardConfig.mk)
PRODUCT_DEFAULT_APEX_PAYLOAD_EROFS_COMPRESSOR := none
# Plain .apex, not .capex. With apexd.config.compressed_apex=false (and no
# /metadata) init keeps one mount namespace: its unshare(CLONE_NEWNS) for a
# second one leaves init's other threads with no root on unkernel, so the
# property service can't open /sys/fs/selinux/access and every property set
# fails its SELinux check. It also spares apexd decompressing into /data.
PRODUCT_COMPRESSED_APEX := false

# Stub HALs system_server needs to boot: health (BatteryService), power
# (HintManagerService)
PRODUCT_PACKAGES += \
    android.hardware.health-service.example \
    android.hardware.power-service.example

# Module metadata (com.android.modulemetadata, config_defaultModuleMetadataProvider):
# without it ModuleInfoProvider never loads and ActivityManagerService's
# systemReady dies in getInstalledModules
PRODUCT_PACKAGES += ModuleMetadata

# Audio: AOSP's default AIDL audio HAL (core and effects, as Cuttlefish's
# com.android.hardware.audio), else audioserver crashes at start and
# system_server's soundtrigger middleware aborts waiting for it
PRODUCT_PACKAGES += \
    com.android.hardware.audio \
    audio_effects_config.xml
$(call soong_config_set_bool,hardware_interfaces_audio,use_default_audio_effects_config,true)
# Audio policy: Cuttlefish's configuration and AOSP's included files
# (r_submix, Bluetooth, volumes, ...); without it audioserver's
# AudioPolicyService never comes up. The Bluetooth module must be in it: the
# audio HAL APEX declares IModule/bluetooth in VINTF but registers only the
# modules this file lists, and audioserver waits for every declared one
PRODUCT_COPY_FILES += \
    $(DEVICE_PATH)/audio/audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_configuration.xml \
    $(DEVICE_PATH)/audio/primary_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/primary_audio_policy_configuration.xml \
    $(DEVICE_PATH)/audio/bluetooth_with_le_audio_policy_configuration_7_0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/bluetooth_with_le_audio_policy_configuration_7_0.xml
$(call inherit-product, frameworks/av/services/audiopolicy/audio_policy_config_vendor_1.mk)

# Software KeyMint (no TEE): keystore2 aborts without a KeyMint HAL
PRODUCT_PACKAGES += \
    android.hardware.security.keymint-service.nonsecure \
    android.hardware.hardware_keystore.xml

# Phone features (android.software.app_widgets and the rest, as Cuttlefish
# and goldfish): without app_widgets there's no AppWidgetManager and
# Launcher3 crashes on it
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/handheld_core_hardware.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/handheld_core_hardware.xml
# Ethernet: the page's kwnet device (eth0, with ?wisp=) is only taken by
# EthernetService when the device declares it; the NetworkStack runs DHCP
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.ethernet.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.ethernet.xml

# less what kw has no hardware or HAL for: Bluetooth, camera, sensors
# (kw_unavailable_features.xml)
PRODUCT_COPY_FILES += \
    $(DEVICE_PATH)/kw_unavailable_features.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/kw_unavailable_features.xml

# Dalvik heap sizes for a 2 GiB guest (android.html's default memory); without
# them ART's default caps every heap at 16 MiB and SystemUI and system_server
# die of OutOfMemoryError
$(call inherit-product, frameworks/native/build/phone-xhdpi-2048-dalvik-heap.mk)

# No lock screen: with the keyguard up and no touch, SystemUI keeps the
# display on only ~10 s after a wake, then it sleeps
PRODUCT_VENDOR_PROPERTIES += ro.lockscreen.disable.default=true

# The screen never times out (SettingsProvider's def_screen_off_timeout,
# overlay/KwSettingsProviderOverlay): the page has no power button, and a
# sleeping screen is a black canvas
PRODUCT_PACKAGES += KwSettingsProviderOverlay

# A navigation bar with back, home and recents (overlay/KwFrameworkOverlay):
# AOSP shows none unless the device turns it on, and the page has no keys
PRODUCT_PACKAGES += KwFrameworkOverlay

# No shader cache priming at SurfaceFlinger's start: compiling RenderEngine's
# shaders up front through virgl takes the slow CPUs from zygote early in the
# boot, and the shaders are compiled when first used anyway
PRODUCT_VENDOR_PROPERTIES += service.sf.prime_shader_cache=0

# kwemu is a slow software CPU
PRODUCT_VENDOR_PROPERTIES += \
    ro.hw_timeout_multiplier=20 \
    dalvik.vm.enable_uffd_gc=false

# Graphics: Mesa's virgl gallium driver on unkernel's virtio-gpu (3D with
# createKernel's gl and gpu options in a browser), minigbm and the ranchu
# composer in DRM client mode, as Cuttlefish's drm_virgl. Mesa is the sdv
# prebuilt (20.3.4; AOSP's external/mesa3d no longer builds GL), in a Soong
# namespace of its own; libdrm's vendor variant comes with it.
PRODUCT_SOONG_NAMESPACES += device/google/sdv/prebuilts
# the ranchu composer (device/generic/goldfish/hals/hwc3)
PRODUCT_SOONG_NAMESPACES += device/generic/goldfish
PRODUCT_PACKAGES += \
    libGLES_mesa \
    android.hardware.graphics.allocator-service.minigbm \
    mapper.minigbm \
    com.android.hardware.graphics.composer.ranchu
PRODUCT_VENDOR_PROPERTIES += \
    ro.hardware.egl=mesa \
    ro.hardware.gralloc=minigbm \
    ro.hardware.hwcomposer=ranchu \
    ro.vendor.hwcomposer.mode=client \
    ro.vendor.hwcomposer.display_finder_mode=drm \
    ro.opengles.version=196608 \
    ro.sf.lcd_density=240

# unkernel has no /dev/ashmem (upstream Linux dropped ashmem in 5.18): shared
# memory regions (libcutils ashmem_create_region) use memfd instead
PRODUCT_SYSTEM_PROPERTIES += \
    sys.use_memfd=true

# Compile all dex code at build time; nothing is left to JIT at boot
WITH_DEXPREOPT := true
DONT_DEXPREOPT_PREBUILTS := false
PRODUCT_DEX_PREOPT_DEFAULT_COMPILER_FILTER := speed
PRODUCT_SYSTEM_SERVER_COMPILER_FILTER := speed
