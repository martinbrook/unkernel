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
    m systemimage vendorimage userdataimage ramdisk vendor_ramdisk

Outputs in `out/target/product/kw_arm64/`: `system.img`, `vendor.img`,
`userdata.img`, `ramdisk.img` and `vendor_ramdisk.img`. Images built with
`BOARD_*_FILE_SYSTEM_TYPE := erofs` come out raw (not sparse); convert
`userdata.img` with `simg2img` if it is sparse.

## Run

The kernel takes both ramdisks as one initrd: concatenated gzip cpio
archives unpack in order.

    cat ramdisk.img vendor_ramdisk.img > android-initrd.cpio.gz
    node js/cli.ts --initrd android-initrd.cpio.gz \
        --disk system.img:ro --disk vendor.img:ro --disk userdata.img \
        --append "console=hvc0 rdinit=/init androidboot.hardware=kw androidboot.selinux=permissive androidboot.console=hvc0" \
        --mem 4096 --cpus 2

The disk order is fixed by `fstab.kw` (wda system, wdb vendor, wdc
userdata). adbd listens on vsock port 5555.

## Choices

- `armv8-a` with a generic CPU: kwemu has no LSE atomics, PAC, BTI or SVE.
- No kernel, bootloader, recovery, AVB or modules: unkernel's CLI is the
  bootloader and the kernel is the wasm build.
- erofs (zstd) for system and vendor, ext4 for userdata, flat partitions.
  dm-linear is in the kernel for dynamic partitions later.
- Full dexpreopt with the `speed` filter, `ro.hw_timeout_multiplier=20`,
  and ART's userfaultfd GC off.
- binderfs is mounted in `init.kw.rc`, as Cuttlefish does.

## Known gaps to expect (from `.agents/kernel/android-base-gaps.md`)

- netd: no `xt_quota2`.
- AlarmManager: no RTC, so the `*_ALARM` clocks fail.
- No suspend: the suspend HAL may need a stub.
