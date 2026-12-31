# kw_arm64: AOSP device for unkernel

The AOSP (Android 17, `android-17.0.0_r2`) device for unkernel: Linux on arch/wasm, with user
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
- Touch and keys from the page (kernel 0082 or later): a click or tap on the
  canvas is a touch, and keys go to Android while the canvas has focus.
  Both confirmed in Chrome on a laptop (2026-12-02).

Android 17 (`android-17.0.0_r2`, release config `cp4a`), on Linux 7.3.8,
2026-12-29: `sys.boot_completed` after 307 s on a first boot in headless
Chromium (software GL, 8 CPUs, 2 GB), next to 332 s for the build from
`android-latest-release` before it. In a desktop browser over a network, the
home screen came after about 320 s on the first boot, with an empty image
cache, and 140 s on the second. These are single runs. No crashes. Touch
works. Sound and networking are not tested yet on this version.

The build below uses Soong. The same phone can also be built with BuildStream,
without Soong: see
[buildstream-aosp-poc](https://github.com/martinbrook/buildstream-aosp-poc#the-arm64-phone-for-unkernel).
Its images start to the home screen in the same time, and touch works.

## Build (on a machine with about 400 GB free and 64 GB RAM)

    mkdir aosp && cd aosp
    repo init -u https://android.googlesource.com/platform/manifest -b android-17.0.0_r2
    repo sync -c -j8
    mkdir -p device/kw && cp -r <unkernel>/android/device/kw/kw_arm64 device/kw/
    git -C packages/modules/Connectivity apply \
        <unkernel>/android/patches/packages/modules/Connectivity/*.patch
    source build/envsetup.sh
    lunch kw_arm64-cp4a-userdebug
    m systemimage vendorimage userdataimage ramdisk vendorramdisk

The patches fit this tag, not other versions of AOSP. `cp4a` is the release
config that this release was made for. Leave `OUT_DIR` unset or relative:
Soong stops at an absolute one.

The kernel is unkernel's with the Android options: `kw_android.config`
(and on SMP `kw_android_smp.config`) merged over `kw_defconfig`
(.agents/kernel/config.md, The Android kernel). From the unkernel checkout,
into a build directory of its own so the default kernel's stays:

    KW_ANDROID=1 KW_BUILD=$PWD/vendor/build-android KW_BASE_OUT=$PWD/vendor/build-android/bundle \
        sh -c 'kernel/build.sh kernel && kernel/build.sh smp && kernel/build.sh datadisk; KW_SMP=1 kernel/build.sh base'
    # the bundle: vendor/build-android/bundle/unkernel.wasm (serve it as kernel.wasm, below)

### Changes to stock AOSP

Everything outside this device tree is stock AOSP, with one exception.
`android/patches/` holds it, as two patches against the AOSP project they
apply to: `packages/modules/Connectivity`, `bpf/loader/NetBpfLoad.cpp`.

- `0001` is for a kernel with no BPF JIT. A missing JIT is only a warning,
  and on `ro.boot.hardware=kw` the plain objects are used instead of the
  `@funcs` ones, whose callbacks need a JIT.
- `0002` chooses maps and programs as if the kernel were 6.6, on
  `ro.boot.hardware=kw`. For 7.3 and later, the programs for incoming
  traffic and for socket options are only for Android 27Q2 and later, and the
  one for outgoing traffic is only in the `@funcs` object. So netd did not
  find them, stopped, and Android restarted about 30 s into the boot. A
  kernel that reports 6.6 would do as well, but every program would see that
  version.

No framework, ART, bionic, init or SystemUI source changes. The rest is
configuration in this tree (product makefiles, BoardConfig, init and
ueventd rc files, fstab, sepolicy file contexts, the VINTF manifest, the
audio policy XMLs), picking stock or prebuilt components unchanged: the sdv
prebuilt Mesa (virgl), minigbm, goldfish's ranchu composer, AOSP's example
health and power HALs, nonsecure KeyMint and the default AIDL audio HAL.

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

`web/android.html` boots the build with createKernel's `gpu` and `gl`
options: virtio-gpu with virgl 3D on the page's WebGL2, and a canvas showing
the scanout, below the console (hvc0). The dev server serves the files from
`KW_ANDROID_DIR` under /android/ with Range support: `system.raw`,
`vendor.raw`, `initrd.cpio` and the kernel bundle as `kernel.wasm`
(`?kernel=NAME.wasm` picks another).

Make that directory straight from the build output. Links mean a rebuild
(`m vendorimage`, say) is served with no copying:

    out=<aosp>/out/target/product/kw_arm64
    mkdir -p ~/android-serve && cd ~/android-serve
    ln -sf $out/system.img system.raw
    ln -sf $out/vendor.img vendor.raw
    cat $out/ramdisk.img $out/vendor_ramdisk.img > initrd.cpio
    ln -sf <unkernel-android.wasm> kernel.wasm

(`aosp-boot.sh` leaves the same files in `/tmp/kw-aosp`. The images must be
raw, not sparse; see Build. Make `initrd.cpio` again after a ramdisk change.)

Then start the dev server from the unkernel checkout. It listens on port
8080 on every interface:

    pnpm install                  # once
    cd web && KW_ANDROID_DIR=~/android-serve pnpm dev
    # or, to keep it running after the terminal closes:
    cd web && KW_ANDROID_DIR=~/android-serve nohup pnpm dev > ~/android-serve.log 2>&1 &

Open http://localhost:8080/android.html, click Reset userdata, then Boot
(`?boot=1` boots on load). system and vendor are read lazily over HTTP;
userdata is a blank 4 GiB disk in IndexedDB, which Android formats on the
first boot. Click Reset userdata again after changing the images: userdata
from an older image can stop the new one booting. `?mem=` and `?cpus=`
default to 2048 and 2, `?display=WxH` to 720x1280, and `?gpu=0` boots
without virtio-gpu and guest GL. With `?cpus=4`, `sys.boot_completed` and
the launcher come after about 7 to 8 minutes on a first boot.

From another machine (the browser on a laptop, the dev server on the build
machine): the page needs cross-origin isolation for more than one CPU and
for kwemu's JIT, and Chrome only gives that to localhost and https. Without
it the page shows a yellow "Not cross-origin isolated" line and runs on one
CPU with no JIT. Either tunnel the port, so the page is on localhost:

    ssh -N -L 8080:localhost:8080 <user>@<build-machine>
    # open http://localhost:8080/android.html

or, in Chrome on the laptop, open
`chrome://flags/#unsafely-treat-insecure-origin-as-secure`, enter
`http://<build-machine>:8080`, set it to Enabled, relaunch, and open
http://<build-machine>:8080/android.html. Either way, check the yellow line
is gone (`crossOriginIsolated` is true in the DevTools console).

#### adb and the console log on the dev server's machine

When it boots, the page opens a WebSocket back to the dev server
(`/android/link`, web/server/adb.ts), wherever the browser runs. Over it:

- The console (hvc0) goes to `console.log` in `KW_ANDROID_DIR`, rewritten
  on each boot (appended to if the dev server restarts mid-boot), so the
  boot log can be read on the dev server's machine:
  `tail -f ~/android-serve/console.log`.
- The page's stats replace `stats.txt` there each second, including, per
  HTTP disk, how many reads waited for the network, their summed wait and
  the time any read was waiting ("stalled"): what serving the disks over
  the network costs the boot.
- adb: the dev server listens on its own `127.0.0.1:5555` (`KW_ADB_PORT`
  for another port, 0 for none; never on the network), and passes each
  connection to the page, which connects it to adbd on the guest's vsock
  port 5555. On the dev server's machine, once adbd runs:

      adb connect 127.0.0.1:5555
      adb shell getprop ro.build.fingerprint
      adb logcat

Only the newest page holds the link: opening android.html in a second tab
or browser takes it over, and the older page stops sending. adb works while
the page runs; a reload or a closed tab ends it, and `adb connect` again
after the next boot. `?link=0` boots without the link.

#### The image cache

The chunks the page fetches of system and vendor (256 KiB each) are kept in
the browser's origin private file system (js/web/chunk-cache.ts), so later
boots read them locally instead of over the network: one sparse file per
image and a bitmap of the chunks it holds, read and written through
synchronous access handles in the kernel worker. The cache is keyed on the
image's URL, size and ETag: a rebuilt image (`m systemimage`) starts an
empty one, which the next boot fills. Writes happen in the background and
are dropped when too many are waiting, so a cache can take more than one
boot to fill. If OPFS is missing or fails, or another tab holds the cache,
the page reads over the network as before. The page asks for persistent storage so the browser does not
evict the cache. The stats lines (and `stats.txt`) show `cache hit` and
`miss` bytes per disk. `?cache=0` turns the cache off. To empty it, clear
the site's data in the browser.

### Checking it from the console

At the `console:/ $` prompt (hvc0), one at a time. The kernel:

    cat /proc/version          # Linux version 7.3.x (unkernel@unkernel) ...
    uname -a
    dmesg | grep -iE "wasm|kwemu|virtio_gpu" | head
    cat /proc/cpuinfo | head -20
    zcat /proc/config.gz | grep -iE "CONFIG_WASM|VMALLOC_FLAT" | head

`dmesg` shows the kernel's own boot lines: the `wasm_clock` clocksource,
kwemu's CPU features and `virtio_gpu` set up on the page's GPU
(`kwvirtio.0`). It can come back empty after a long boot, once the log has
wrapped. `/proc/cpuinfo` lists as many CPUs as `?cpus=` asked for.

The Android build:

    getprop | grep -E "ro.build|ro.product|ro.boot.hardware"
    getprop ro.product.model; getprop ro.product.brand; getprop ro.boot.hardware
    cat /vendor/build.prop | grep -E "ro.vendor.build|ro.product|lockscreen|dalvik.vm.heapsize"

The second line gives `unkernel kw_arm64`, `unkernel` and `kw`.

Whether it booted:

    getprop sys.boot_completed
    getprop sys.system_server.start_count
    pidof system_server com.android.systemui com.android.launcher3
    dumpsys window | grep -E "mCurrentFocus|isKeyguardShowing|mAwake"

The screen, if an older userdata has a timeout and it has gone to sleep:

    cmd input keyevent KEYCODE_WAKEUP
    settings put system screen_off_timeout 2147483647

## Choices

- `armv8-a` with a generic CPU: kwemu has no LSE atomics, PAC, BTI or SVE.
- No kernel, bootloader, recovery, AVB or modules: unkernel's CLI (or the
  page) is the bootloader and the kernel is the wasm build.
- erofs (uncompressed) for system and vendor: unkernel can't read lz4 erofs
  (`vm_map_ram` on VMALLOC_FLAT). APEX payloads are ext4 with `cp4a`. ext4
  for userdata, flat partitions. dm-linear is in the kernel for dynamic partitions later.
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
- The phone heap config `phone-xhdpi-2048-dalvik-heap.mk` (heapsize 512m,
  growth limit 192m), for the page's default 2 GiB. With no `dalvik.vm.heap*` properties ART defaults to
  16 MB, and SystemUI and system_server run out of memory.
- `handheld_core_hardware.xml` in vendor permissions, for the phone feature
  set: the app widget service only starts with `android.software.app_widgets`,
  and Launcher3 crashes without it.
- `ro.lockscreen.disable.default=true`: no keyguard. With the lock screen up
  and no touch input yet, the keyguard turns the display off about 10 s
  after each wake.
- `android.server.enable_theme_service` off (`release/`, a release config map
  that kw_arm64.mk adds to `PRODUCT_RELEASE_CONFIG_MAPS`, so its flag values
  override build/release's for cp4a and trunk_staging). ThemeManagerService holds
  the screen until the wallpaper's colours arrive, and on kw they never do;
  its fallback is BOOT_COMPLETED, which waits for the screen, so every boot
  sat on the animation until the 600 s BOOT TIMEOUT.
- `KwFrameworkOverlay` (`overlay/`, a static RRO in vendor on the framework):
  `config_showNavigationBar`, with three-button navigation. AOSP shows no
  navigation bar unless the device turns it on, and the page has no back or
  home key.
- `KwSettingsProviderOverlay` (`overlay/`, a static RRO in vendor):
  SettingsProvider's `def_screen_off_timeout` is 2147483647, so the screen
  never times out. A default only applies to a new settings database: a
  first boot, or after Reset userdata.

## Known gaps

- One touch at a time (kwinput's touchscreen is single-touch): no pinch.
- `input` and `svc` abort in the console shell (no BOOTCLASSPATH in its
  environment); use the `cmd` forms.
- No Bluetooth, camera or sensors: there are no HALs for them, and
  `kw_unavailable_features.xml` takes their features out of
  `handheld_core_hardware.xml`'s set, so the framework doesn't expect them.
- The platform bpfloader still fails on timeInState, dmabufIter,
  fuseMedia, wakeupsourcesIter and memevents. Nothing crashes on them yet.
- netd: no `xt_quota2`.
- AlarmManager: no RTC, so the `*_ALARM` clocks fail.
- No suspend: the suspend HAL may need a stub.
- SELinux is permissive; the policy additions are file contexts only.
