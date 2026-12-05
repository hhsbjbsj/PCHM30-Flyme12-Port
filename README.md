# OPPO A11x (PCHM30 / OP4A54) — Meizu Flyme 12.7.0.0A (Android 16 / SDK 36) Port

Single-partition **EROFS** port of **Meizu Flyme 12.7.0.0A (Flyme AIOS 2 / Android 16 / SDK 36 / 2026-10-01 security patch)** from **Meizu 21 Note CN (`Meizu_21Note_CN`)** to **OPPO A11x (`PCHM30` / Snapdragon 665 `SM6125` / Linux `4.14.357` / frozen Android 11 `/vendor` & `/odm` / stock `5.10 GiB` `/dev/block/sda7`)** — **SELinux Enforcing**, no GPT repartitioning, no `/vendor` or `/odm` modifications, and no KernelSU modules required.

## Highlights & Engineering Fixes

- **SELinux Enforcing on Frozen Android 11 Vendor (`30.0`)**:
  - Sanitizes `30.0.cil` & `30.0.compat.cil` across `system`, `system_ext`, and `product`, deduplicates `genfscon` collisions against PCHM30 `/vendor`, validates the entire merged policy with `secilc`, and adds clean Enforcing rules for PCHM30 fingerprint bridge, `logpersistd_logging_prop` (Developer Options), `hostapd` cleanup, `netd.o` bind-mount, and unmapped Meizu system services (`realitytap`, `meizu_charging`, etc.).
- **Linux 4.14 BPF Verifier Compatibility for Meizu `netd.o`**:
  - Dynamically extracts `/etc/bpf/netd_shared/netd.o` from Flyme 12's signed `com.android.tethering.apex`, surgically neutralizes Meizu's custom `skb->data` (`+76`) / `skb->data_end` (`+80`) direct-packet block across all 5 `cgroupskb/egress/stats*` ELF sections while preserving compiler-placed cold blocks and verifying 100% Linux 4.14 CFG reachability, and bind-mounts it before `load_bpf_programs` — keeping the original signed `com.android.tethering.apex` untouched.
- **Physical LCD HWC 2.4 & Waterdrop Display Overlay (`surfaceflinger` + `PCHM30DeviceOverlay.apk`)**:
  - Patches `/system/bin/surfaceflinger` (`0x1cba4c -> ret`) to no-op Meizu's proprietary HWC custom command `0x8000000` (length 1), which OPPO's Android 11 `android.hardware.graphics.composer@2.4-service` rejects with `BAD_PARAMETER (4)` -> `NOT_VALIDATED (7)`, restoring smooth 60 FPS physical LCD rendering.
  - Installs a v3-signed, 4-byte aligned static RRO overlay (`PCHM30DeviceOverlay.apk` + fixed `FrameworksResTarget.apk` with `vendor_overlay_file mounton`) disabling software cutout black fill (`config_fillMainBuiltInDisplayCutout=false`), removing software black rounded corners (`rounded_corner_radius=0dp`), setting PCHM30's exact `56×52px` waterdrop cutout & `32dp` status bar, calibrating IPS LCD brightness (`0.03..1.0` / `8..255`, preventing minimum brightness `0.0` black screen), and declaring rear capacitive fingerprint (`config_biometric_sensors=["0:2:15"]`, empty `config_udfps_sensor_props=[]`).
- **Meizu Vendor HIDL Null-Safety & Rear Capacitive Fingerprint (`services.jar`)**:
  - Stubs missing Meizu vendor HIDL `getService()` methods (`ISensorAux`, `IAwLight`, `IMeizuCharging`) in `services.jar` to cleanly return `null` instead of throwing uncaught `NoSuchElementException`.
  - Patches `FingerprintService.getDeclaredInstances()` to skip Meizu's hardcoded AIDL `"default"` fallback, patches `AuthService`'s `BuildExt.IS_MARS` HIDL gate for `TYPE_REAR` rear capacitive fingerprint (`pchm30-fingerprint-bridge`), restores AOSP `LocalDisplayDevice.brightnessToBacklight()` for safe minimum LCD backlight, and no-ops `QtiRilInterface.qcRilSet5GMode()` in `qti-telephony-common.jar` (eliminates 5G OEM RIL ANR deadlocks on 4G SM6125 modem).
- **Wi-Fi 2.4G/5G & Personal Hotspot (`hostapd` + `dnsmasq` + `service-wifi.jar`)**:
  - Patches `/system/bin/netd` (`0x140 -> 0x40` `posix_spawnattr_setflags`) for Linux 4.14 `dnsmasq` startup, strips `vendor.qti.hardware.wifi.hostapd` from framework VINTF matrices, and bind-mounts a patched `service-wifi.jar` (`HostapdHalHidlImp.useVendorHostapdHal() -> false`) so SoftAP cleanly uses standard AOSP `android.hardware.wifi.hostapd@1.2::IHostapd`.
- **Hardware & Smoothness / Power Tuning (Native, No KSU Needed)**:
  - Registers `android.hardware.fingerprint` feature XML + `pchm30-fingerprint-bridge` for rear capacitive fingerprint.
  - Preserves native Flyme 12 squircle icon masking, 280 DPI 60Hz LCD layout, waterdrop cutout overlay, GrapheneOS Camera, Sogou Meizu IME (`SogouInputMz`), Aicy, Flyme Music, Themes, Weather, Gallery, Browser, and GMS.
  - Preserves native Flyme 12 real-time glass blur on Status Bar / Notification Shade / Control Center while keeping Launcher/Recents interrupt-animation blur off, disabling Meizu software 30Hz drop (`persist.sys.sf.use_software_30hz=false`) and fake wide-color/HDR overhead, and forcing `debug.sf.latch_unsignaled=1` + `ro.hwui.render_ahead=1` for silky 60Hz animations.
  - Removes polling/crashing/telemetry bloat (`QCC`, `atfwd`, `LogReport`, `NQNfcNci`, `telemon.rc`, `logreportd.rc`, `commtracer.rc`, `traced_perf.rc`), disables Snapdragon 8 Gen 2 `vendor.perfservice`, releases all 8 cores in `msm_performance` to `300 MHz`, and tunes `schedutil` + USAP.

## Repository Layout

- `scripts/extract_flyme_payload.py` — Official Meizu Flyme HTTPS Range payload streamer (no full 6.7 GB download required).
- `scripts/build_flyme12_erofs.sh` — End-to-end single-partition EROFS builder with `secilc`, BPF CFG, `fsck.erofs`, and xattr gates.
- `scripts/patch_boot_flyme12.sh` — PCHM30 Linux 4.14.357 boot image patcher (`sk_clone_lock` + EROFS fstab).
- `scripts/package_orangefox_zip.py` — Stream-verified OrangeFox/TWRP flashable ZIP packager (`e2e1f5e0` magic verification).
- `pchm30_assets/` — Verified PCHM30 bridges, init scripts, VINTF matrices, display/audio overlays, and GrapheneOS Camera.
- `.github/workflows/build-flyme12.yml` — GitHub Actions automated build workflow.

## Flashing (OrangeFox / TWRP)

1. Boot into **OrangeFox Recovery**.
2. Flash `PCHM30-Flyme12-Final-Flashable.zip` (flashes `boot-flyme12.img` + streams `system-flyme12-erofs.img` into `sda7` and verifies on-device EROFS magic `e2e1f5e0`).
3. If coming from another ROM, **Format Data** (type `yes`); if upgrading from the same Flyme 12 port, reboot directly.
4. Reboot straight into **Flyme 12.7.0.0A**!
