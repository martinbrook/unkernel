# kw_arm64: AOSP device for unkernel

The AOSP (Android 16) device for unkernel: Linux on arch/wasm, with user
space on kwemu's ARMv8.0 CPU.

## Status

On kernel bundle 0080, in a browser with virtio-gpu and guest GL (see Run):

- init, SELinux (permissive), servicemanager, logd and adbd come up (Phase 3).
- zygote and system_server start (Phase 4), and system_server stays up
  through systemReady, starting SystemUI and the home activity.
- SurfaceFlinger renders through Mesa's virgl driver to the page's WebGL2,
  and the boot animation shows on the page's canvas (Phase 5).
- Not yet: `sys.boot_completed`. After 25 minutes the boot animation is
  still up, with nothing crashing.

## Build (on a machine with about 400 GB free and 64 GB RAM)

    mkdir aosp && cd aosp
    repo init -u https://android.googlesource.com/platform/manifest -b android-latest-release
    repo sync -c -j8
    mkdir -p device/kw && cp -r <unkernel>/android/device/kw/kw_arm64 device/kw/
    git -C packages/modules/Connectivity apply \
        <unkernel>/android/patches/packages/modules/Connectivity/*.patch
    source build/envsetup.sh
    lunch kw_arm64-trunk_staging-userdebug
    m systemimage vendorimage userdataimage ramdisk vendorramdisk

`android/patches/` holds the changes outside the device tree, as patches
against the AOSP project they apply to. So far there's one: NetBpfLoad on a
kernel with no BPF JIT (a missing JIT is only a warning, and the plain
dscpPolicy and netd objects are used instead of the `@funcs` ones, whose
callbacks need a JIT).

Outputs in `out/target/product/kw_arm64/`: `system.img`, `vendor.img`,
`userdata.img`, `ramdisk.img` and `vendor_ramdisk.img`. Images built with
`BOARD_*_FILE_SYSTEM_TYPE := erofs` come out raw (not sparse); convert
`userdata.img` with `simg2img` if it is sparse.

## Run

### With the CLI (Node)

From an unkernel checkout, with the kernel built (`./setup.sh`) or a
prebuilt bundle in `KERNEL=`:

    test/android/aosp-boot.sh <aosp>/out/target/product/kw_arm64

It joins `ramdisk.img` and `vendor_ramdisk.img` into one initrd
(concatenated gzip cpio archives unpack in order), expands sparse images
with `simg2img`, boots with system, vendor and userdata on `wda`, `wdb`
and `wdc` (the order `fstab.kw` expects), and reports which milestones
reached the console: first-stage init, second-stage init, SELinux,
servicemanager, logd and adbd. adbd listens on vsock port 5555, and the
script bridges it to the host's 127.0.0.1:5555 (`--forward 5555:vsock:5555`,
ADB_PORT to change it), so `adb connect 127.0.0.1:5555` then `adb shell`.

The CLI has no guest GL, so Mesa's virgl driver finds no 3D device and
SurfaceFlinger (and zygote with it) restart in a loop. Use the browser for
anything past the native services.

### In a browser

`web/android.html` (on the `android-web` branch) boots the build with
createKernel's `gpu` and `gl` options: virtio-gpu with virgl 3D on the
page's WebGL2, and a canvas showing the scanout, below the console
(hvc0). The dev server serves the files from `KW_ANDROID_DIR` under
/android/ with Range support: `system.raw`, `vendor.raw` and `initrd.cpio`
(the directory `aosp-boot.sh` leaves, `/tmp/kw-aosp` by default) and the
kernel bundle as `kernel.wasm` (copied or linked in; `?kernel=NAME.wasm`
picks another):

    ln -s <unkernel-android.wasm> /tmp/kw-aosp/kernel.wasm
    cd web && KW_ANDROID_DIR=/tmp/kw-aosp pnpm dev
    # open http://localhost:8080/android.html?boot=1

system and vendor are read lazily over HTTP; userdata is a blank 4 GiB disk
in IndexedDB, which Android formats on the first boot. `?mem=` and
`?cpus=` default to 1024 and 2, `?display=WxH` to 720x1280, and `?gpu=0`
boots without virtio-gpu and guest GL.

## Choices

- `armv8-a` with a generic CPU: kwemu has no LSE atomics, PAC, BTI or SVE.
- No kernel, bootloader, recovery, AVB or modules: unkernel's CLI (or the
  page) is the bootloader and the kernel is the wasm build.
- erofs (uncompressed) for system, vendor and APEX payloads: unkernel can't
  read lz4 erofs (`vm_map_ram` on VMALLOC_FLAT). ext4 for userdata, flat
  partitions. dm-linear is in the kernel for dynamic partitions later.
- `PRODUCT_COMPRESSED_APEX := false`: plain .apex files, so apexd never
  decompresses into /data, and init keeps one mount namespace.
- Full dexpreopt with the `speed` filter and `ro.hw_timeout_multiplier=20`.
  ART's userfaultfd GC is off at build time and at run time
  (`PRODUCT_ENABLE_UFFD_GC := false` in `kw_arm64.mk`), so the boot image
  matches the runtime's collector.
- `sys.use_memfd=true`: there's no ashmem (upstream Linux dropped it).
- `/metadata` is a tmpfs mounted at early-init (`init.kw.rc`), for aconfig's
  flag storage. There's no metadata disk.
- binderfs is mounted in `init.kw.rc`, as Cuttlefish does.
- Graphics, as Cuttlefish's drm_virgl mode:
  - Mesa's virgl gallium driver: the sdv prebuilt (Mesa 20.3.4), because
    AOSP's external/mesa3d no longer builds GL. It isn't 16K-aligned, so
    `PRODUCT_CHECK_PREBUILT_MAX_PAGE_SIZE := false` (kw uses 4K pages).
  - minigbm's allocator and mapper.
  - The ranchu composer in DRM client mode.
  - `ro.opengles.version` is GLES 3.0, as virgl on WebGL2 offers.
- HALs (AOSP's example or default ones): health, power, nonsecure KeyMint,
  and the AIDL audio HAL APEX. The audio policy is Cuttlefish's, including
  the Bluetooth module: the audio HAL APEX declares `IModule/bluetooth`
  but only creates the modules the policy file lists, and audioserver
  waits for every declared one.
- ModuleMetadata, which ActivityManager needs at systemReady.

## Known gaps

- `sys.boot_completed` isn't reached yet (see Status).
- The platform bpfloader still fails on timeInState, dmabufIter,
  fuseMedia, bpfLockContention and memevents. Nothing crashes on them yet.
- netd: no `xt_quota2`.
- AlarmManager: no RTC, so the `*_ALARM` clocks fail.
- No suspend: the suspend HAL may need a stub.
- SELinux is permissive; the policy additions are file contexts only.
