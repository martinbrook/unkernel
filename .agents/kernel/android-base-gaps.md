# kw_defconfig against android-base.config

Compared 2026-11-28: the fork's SMP `.config` (`android` branch, patches
through 0069) against `android-base.config` from AOSP `kernel/configs`
(Android 17, `c/android-6.12`, main at bd79f38685cf). The UP kernel differs
only in the SMP-only options (CPUSETS).

Before Phase 2 the diff had 184 differences. Now 203 of the 260 lines match
and 57 differ. Every one of the 57 is listed here with its reason. Sizes and
RAM for what Phase 2 turned on are in [config.md](config.md).

## Wanted off, kept on for Debian

The same kernel boots Debian, so these stay on. Android only needs them
off for CTS.

| Option | Reason |
| --- | --- |
| FHANDLE | systemd needs `name_to_handle_at` |
| SYSVIPC | Debian programs use it; bionic doesn't, so Android is unaffected |
| DEVMEM | kept as in upstream unkernel; nothing in Android opens /dev/mem |

## Not possible on arch/wasm

| Option | Reason |
| --- | --- |
| BPF_JIT_ALWAYS_ON | no BPF JIT for wasm; the interpreter runs every program. BPF_JIT itself is on since patch 0072, for its sysctls only (config.md) |
| PREEMPT | arch/wasm selects ARCH_NO_PREEMPT (tasks are JSPI stacks) |
| STRICT_KERNEL_RWX, STRICT_MODULE_RWX | kernel code is wasm, not in linear memory, so there is nothing to protect |
| STACKPROTECTOR, STACKPROTECTOR_STRONG | arch/wasm doesn't select HAVE_STACKPROTECTOR |
| MODULES, MODULE_UNLOAD, MODVERSIONS | unkernel has no loadable modules; the plan builds AOSP with none |
| IKCONFIG, IKCONFIG_PROC | clang crashes on `kernel/configs.o` (config.md) |
| NO_HZ | legacy alias; NO_HZ_IDLE is on, which is what it selects |

## Only in Android's kernels

Not in upstream Linux 7.3, so there's nothing to turn on.

| Option | Reason |
| --- | --- |
| ASHMEM | removed upstream; libcutils uses memfd instead (MEMFD_CREATE is on) |
| NETFILTER_XT_MATCH_QUOTA2, _LOG | Android-only; netd's bandwidth controller needs a patch or a port (Phase 3) |
| NF_CT_PROTO_DCCP, NF_CT_PROTO_UDPLITE | both gone upstream |
| DM_DEFAULT_KEY | Android-only; only for metadata encryption, which is off |
| CPU_FREQ_TIMES, UID_SYS_STATS | Android-only per-uid accounting (not checked yet whether BatteryStats minds) |
| SCHED_DEBUG | removed upstream; the debugfs files are always built now |

## No such hardware

| Option | Reason |
| --- | --- |
| USB_SUPPORT, USB, USB_GADGET, USB_CONFIGFS, _F_FS, _F_MIDI | no USB; adbd runs over TCP |
| HID_GENERIC, HIDRAW, UHID, HID_PLAYSTATION, PLAYSTATION_FF, HID_SONY, SONY_FF, INPUT_JOYSTICK, JOYSTICK_XPAD | no USB or Bluetooth input; input comes from the browser (Phase 4) |
| CPU_FREQ, CPU_FREQ_STAT | kwemu runs at host speed; there's no frequency to scale |
| RTC_CLASS | no RTC device; time comes from the host clock. Watch for: the `*_ALARM` clocks need an RTC, so AlarmManager may need a fallback (Phase 3) |
| SUSPEND, PM_WAKELOCKS | no suspend; parking and snapshots take its place. The suspend HAL will need a stub (Phase 3) |

## Deferred

Possible, but not needed for the Phase 3 boot (userdebug, AVB off, no
file-based encryption).

| Option | Reason |
| --- | --- |
| DM_VERITY | AVB is off |
| DM_SNAPSHOT | no virtual A/B or OTA |
| FS_ENCRYPTION, FS_ENCRYPTION_INLINE_CRYPT, BLK_INLINE_ENCRYPTION | file-based encryption is off; would also need KEYS |
| FS_VERITY | only for APK verity and updatable fonts, both optional |
| STATIC_USERMODEHELPER | would send Debian's usermode helpers to one fixed path |
| HARDENED_USERCOPY, BUG_ON_DATA_CORRUPTION | hardening, with no effect on whether Android boots; check against kwemu's user mappings before turning on |
| PROFILING | nothing in the stack uses it |
| RD_LZ4 | the Phase 3 ramdisk can be gzip (RD_GZIP is on) |
| STAGING | only held ashmem, which is gone |
| TRACE_GPU_MEM | GPU memory tracepoint; with graphics (Phase 4) |

## Optional Phase 2 items

- BOOT_CONFIG: on (patch 0069), for `androidboot.*` properties.
- KEYS with FS_ENCRYPTION: left off, as above.
- f2fs: left off. ext4 and erofs are on, and the Phase 3 images can use
  them.
