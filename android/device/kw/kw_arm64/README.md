# kw_arm64: AOSP device for unkernel

Phase 3 of the Android on unkernel plan. **Not built or booted yet**: this
is the first draft of the device tree, written before a build host was
chosen.

## Build (on a machine with about 400 GB free and 64 GB RAM)

    mkdir aosp && cd aosp
    repo init -u https://android.googlesource.com/platform/manifest -b android-latest-release
    repo sync -c -j8
    mkdir -p device/kw && cp -r <unkernel>/android/device/kw/kw_arm64 device/kw/
    source build/envsetup.sh
    lunch kw_arm64-trunk_staging-userdebug
    m systemimage vendorimage userdataimage ramdisk vendorramdisk

Outputs in `out/target/product/kw_arm64/`: `system.img`, `vendor.img`,
`userdata.img`, `ramdisk.img` and `vendor_ramdisk.img`. Images built with
`BOARD_*_FILE_SYSTEM_TYPE := erofs` come out raw (not sparse); convert
`userdata.img` with `simg2img` if it is sparse.

## Run

From an unkernel checkout with the kernel built (`./setup.sh`):

    test/android/aosp-boot.sh <aosp>/out/target/product/kw_arm64

It joins `ramdisk.img` and `vendor_ramdisk.img` into one initrd
(concatenated gzip cpio archives unpack in order), expands sparse images
with `simg2img`, boots with system, vendor and userdata on `wda`, `wdb`
and `wdc` (the order `fstab.kw` expects), and reports which milestones
reached the console: first-stage init, second-stage init, SELinux,
servicemanager, logd and adbd. adbd listens on vsock port 5555, and the
script bridges it to the host's 127.0.0.1:5555 (`--forward 5555:vsock:5555`,
ADB_PORT to change it), so `adb connect 127.0.0.1:5555` then `adb shell`.

## Choices

- `armv8-a` with a generic CPU: kwemu has no LSE atomics, PAC, BTI or SVE.
- No kernel, bootloader, recovery, AVB or modules: unkernel's CLI is the
  bootloader and the kernel is the wasm build.
- erofs (uncompressed) for system and vendor, ext4 for userdata, flat partitions.
  dm-linear is in the kernel for dynamic partitions later.
- Full dexpreopt with the `speed` filter, `ro.hw_timeout_multiplier=20`,
  and ART's userfaultfd GC off.
- binderfs is mounted in `init.kw.rc`, as Cuttlefish does.

## Known gaps to expect (from `.agents/kernel/android-base-gaps.md`)

- netd: no `xt_quota2`.
- AlarmManager: no RTC, so the `*_ALARM` clocks fail.
- No suspend: the suspend HAL may need a stub.
