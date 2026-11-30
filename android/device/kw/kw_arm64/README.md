# kw_arm64: AOSP device for unkernel

The AOSP (Android 16) device for unkernel: Linux on arch/wasm, with user
space on kwemu's ARMv8.0 CPU.

## Status

On kernel bundle 0080, in a browser with virtio-gpu and guest GL (see Run):

- init, SELinux (permissive), servicemanager, logd and adbd come up (Phase 3).
- zygote and system_server start and stay up (Phase 4).
- SurfaceFlinger renders through Mesa's virgl driver to the page's WebGL2
  (Phase 5).
- `sys.boot_completed=1` after about 7 to 8 minutes on 4 CPUs, and
  Launcher3's home screen shows on the page's canvas and stays there, with
  SystemUI's status bar. Seen in headless Chromium (software GL) and in
  Chrome on a laptop with 8 CPUs and a real GPU.
- Not yet: touch and keys from the page.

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
page's WebGL2, and a canvas showing the scanout. The dev server serves the
files from `KW_ANDROID_DIR` under /android/: `system.raw`, `vendor.raw` and
`initrd.cpio` (the directory `aosp-boot.sh` leaves, `/tmp/kw-aosp` by
default), plus the kernel bundle as `kernel.wasm`. system and vendor are
read lazily over HTTP; userdata is a blank 4 GiB disk in IndexedDB, which
Android formats on the first boot.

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
- The handheld apps (SystemUI, Launcher3QuickStep, Settings and the rest
  of `aosp_arm64`'s set): `kw_arm64.mk` inherits `handheld_system_ext.mk`,
  `telephony_system_ext.mk` and `aosp_product.mk` after
  `generic_system.mk`. Without them there's no home activity and the boot
  animation never exits.
- The phone heap config `phone-xhdpi-1024-dalvik-heap.mk` (heapsize 256m,
  growth limit 96m). With no `dalvik.vm.heap*` properties ART defaults to
  16 MB, and SystemUI and system_server run out of memory.
- `handheld_core_hardware.xml` in vendor permissions, for the phone feature
  set: the app widget service only starts with `android.software.app_widgets`,
  and Launcher3 crashes without it.
- `ro.lockscreen.disable.default=true`: no keyguard. With the lock screen up
  and no touch input yet, the keyguard turns the display off about 10 s
  after each wake.

## Known gaps

- No touch or key input from the page yet. The screen turns off after
  Android's screen-off timeout; `cmd input keyevent KEYCODE_WAKEUP` at the
  console wakes it, and `settings put system screen_off_timeout 2147483647`
  keeps it on.
- `input` and `svc` abort in the console shell (no BOOTCLASSPATH in its
  environment); use the `cmd` forms.
- com.android.bluetooth crash-loops: there's no Bluetooth HAL.
- The platform bpfloader still fails on timeInState, dmabufIter,
  fuseMedia, bpfLockContention and memevents. Nothing crashes on them yet.
- netd: no `xt_quota2`.
- AlarmManager: no RTC, so the `*_ALARM` clocks fail.
- No suspend: the suspend HAL may need a stub.
- SELinux is permissive; the policy additions are file contexts only.
