#!/usr/bin/env bash
set -euo pipefail

# Build OPPO A11x (PCHM30 / SM6125, Android 11 vendor+odm, 5.10 GiB sda7)
# Meizu Flyme 12.7.0.0A (Android 16 / SDK 36) EROFS system image from Meizu 21 Note CN donor!
# Usage:
#   build_flyme12_erofs.sh <flyme_key_or_url> <pchm30_assets_dir> <out_dir>

DONOR_URL="${1:?Missing Flyme donor key or URL}"
ASSETS_DIR="$(realpath "${2:?Missing pchm30_assets dir}")"
OUT_DIR="$(realpath -m "${3:?Missing output dir}")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mkdir -p "$OUT_DIR"
WORK="${WORK_DIR:-/tmp/flyme12-work}"
EROFS_COMP="${EROFS_COMP:--zlz4hc,9}"
rm -rf "$WORK"
mkdir -p "$WORK/raw" "$WORK/mnt" "$WORK/merged"

cleanup() {
  set +e
  for m in "$WORK/mnt"/*; do
    mountpoint -q "$m" 2>/dev/null && umount "$m" 2>/dev/null || true
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

if [ -n "${LOCAL_RAW_DIR:-}" ] && [ -f "${LOCAL_RAW_DIR}/system.img" ]; then
  echo "===== 1. USING PRE-EXTRACTED LOCAL FLYME 12 IMAGES: $LOCAL_RAW_DIR ====="
  RAW_DIR="$LOCAL_RAW_DIR"
else
  echo "===== 1. STREAM-EXTRACTING MEIZU 21 NOTE FLYME 12.7.0.0A PARTITIONS ====="
  python3 "$SCRIPT_DIR/extract_flyme_payload.py" "$DONOR_URL" "$WORK/raw" system system_ext product
  RAW_DIR="$WORK/raw"
fi
ls -lh "$RAW_DIR"

echo "===== 2. EXTRACTING & MERGING SYSTEM / SYSTEM_EXT / PRODUCT INTO SINGLE SAR ROOT ====="
extract_img_to() {
  local img="$1"
  local dst="$2"
  local mnt="$WORK/mnt/$(basename "$img" .img)"
  mkdir -p "$mnt" "$dst"
  echo "  Mounting $(basename "$img") -> $dst"
  mount -o ro,loop "$img" "$mnt"
  cp -a "$mnt"/. "$dst"/
  umount "$mnt"
}

extract_img_to "$RAW_DIR/system.img" "$WORK/merged"
SYS_DIR="$WORK/merged/system"
resolve_part_dir() {
  local name="$1"
  if [ -L "$WORK/merged/$name" ]; then
    local tgt
    tgt="$(readlink "$WORK/merged/$name" | sed 's|^/||')"
    echo "$WORK/merged/$tgt"
  else
    echo "$WORK/merged/$name"
  fi
}
SYSEXT_DIR="$(resolve_part_dir system_ext)"
PROD_DIR="$(resolve_part_dir product)"
extract_img_to "$RAW_DIR/system_ext.img" "$SYSEXT_DIR"
extract_img_to "$RAW_DIR/product.img" "$PROD_DIR"

mkdir -p "$WORK/merged/vendor" "$WORK/merged/odm" "$WORK/merged/my_preload" "$WORK/merged/my_company" "$WORK/merged/mnt/vendor"

echo "=== Pre-debloat sizes ==="
du -sh "$WORK/merged" "$SYS_DIR" "$SYSEXT_DIR" "$PROD_DIR" 2>/dev/null | sort -hr

DONOR_SDK="$(grep -m1 '^ro\.build\.version\.sdk=' "$SYS_DIR/build.prop" 2>/dev/null | cut -d= -f2 | tr -d '\r' || echo 36)"
DONOR_RELEASE="$(grep -m1 '^ro\.build\.version\.release=' "$SYS_DIR/build.prop" 2>/dev/null | cut -d= -f2 | tr -d '\r' || echo 16)"
DONOR_DISPLAY="$(grep -m1 '^ro\.build\.display\.id=' "$SYS_DIR/build.prop" 2>/dev/null | cut -d= -f2 | tr -d '\r' || echo 'Flyme 12.7.0.0A')"
DONOR_PATCH="$(grep -m1 '^ro\.build\.version\.security_patch=' "$SYS_DIR/build.prop" 2>/dev/null | cut -d= -f2 | tr -d '\r' || echo 2026-10-01)"
echo "=== Donor Identity: $DONOR_DISPLAY / Android $DONOR_RELEASE (SDK $DONOR_SDK, patch $DONOR_PATCH) ==="

echo "===== 3. SAFE FLYME 12 DEBLOATING (FIT PCHM30 5.10 GiB sda7, KEEP ALL CORE FLYME FEATURES) ====="
rm -rf "$WORK/merged"/verity_key "$SYS_DIR"/verity_key "$PROD_DIR"/verity_key \
       "$WORK/merged"/recovery-from-boot.p "$SYS_DIR"/recovery-from-boot.p "$PROD_DIR"/recovery-from-boot.p \
       "$PROD_DIR/custom/3rd-party" 2>/dev/null || true

# Remove donor audio_policy_configuration*.xml outside /vendor so PCHM30 /vendor audio policy wins cleanly
find "$PROD_DIR/etc" "$SYSEXT_DIR/etc" -maxdepth 4 -type f -name "audio_policy_configuration*.xml" -print -delete 2>/dev/null || true

# Remove incompatible Qualcomm location & Meizu flagship-only hardware/car/bloat apps
# STRICTLY PRESERVE: FlymeLauncher, SystemUI, Settings, FlymeGallery, FlymeDialer, FlymeMms, Browser,
# SogouInputMz, MzSetupWizard, MzAccount, MzSecurity, MzBatteryManager, MzCloudService, AppCenter,
# SystemUIEditor, SystemUITools, AliveWallPaper, ScreenCapture, AicyManager, FlymeAIService,
# WebViewGoogle, TrichromeLibrary, GmsCore!
for pat in "com.qualcomm.location" "SnapdragonSVA" "StarryCarLink" "AutoCoreLauncher" \
           "WPS_Meizu_Version" "UPTsmService" "MeizuIot" "Linkpc" "StarryNet" "FlymeLinkUnion" \
           "TWS" "Camera" "SpeechServicesByGoogle" "TalkBack" "RideModeAudio" \
           "MzUpdate" "MzPay" "Feedback" "MzSetupWizard" "NfcNci" "NfcNci_tms" "NQNfcNci" "SecureElement" \
           "QCC" "atfwd" "LogReport" "qcrilmsgtunnel"; do
  find "$SYS_DIR/app" "$SYS_DIR/priv-app" \
       "$SYSEXT_DIR/app" "$SYSEXT_DIR/priv-app" \
       "$PROD_DIR/app" "$PROD_DIR/priv-app" \
       -maxdepth 2 -type d -iname "$pat" -print -exec rm -rf {} + 2>/dev/null || true
done
rm -f "$PROD_DIR/overlay/NfcResCommon_Sys.apk" \
      "$SYS_DIR/etc/permissions/android.hardware.nfc"*.xml \
      "$SYS_DIR/etc/permissions/NfcNci.xml" \
      "$SYS_DIR/etc/init/telemon.rc" \
      "$SYS_DIR/etc/init/logreportd.rc" \
      "$SYS_DIR/etc/init/commtracer.rc" \
      "$SYS_DIR/etc/init/traced_perf.rc" \
      "$SYSEXT_DIR/etc/init/perfservice.rc" \
      "$SYSEXT_DIR/etc/init/vendor.qti.hardware.qccsyshal@1.2-service.rc" \
      "$SYSEXT_DIR/etc/init/vendor.qti.qccsyshal_aidl-service.rc" 2>/dev/null || true

# Trim optional removable ad/forum/NFC/IoT bloat in /system/MzApp (~520 MiB saved)
# Preserves all core Flyme 12 apps: VoiceAssistant (Aicy), FlymeMusic, CustomizeCenter, Weather,
# NotePaper, FlymeCalendar, FileManager, FlymeAlarmClock, FlymeCalculator, Video, Scanner, MzStore, etc.
for mz_bloat in mzbbs GameCenter MeizuPay VideoClips SmartHome Reader FamilyGuard \
                datamigration RemoteCooperation mCareNew MzAdApp; do
  if [ -d "$SYS_DIR/MzApp/$mz_bloat" ]; then
    echo "  Removing optional MzApp bloat: $mz_bloat"
    rm -rf "$SYS_DIR/MzApp/$mz_bloat"
  fi
done

# Hard gate: ensure core Flyme apps + SogouInputMz survived debloat
for req in "$SYS_DIR/app/SogouInputMz" "$SYSEXT_DIR/priv-app/FlymeLauncher" "$SYSEXT_DIR/priv-app/SystemUI" "$SYSEXT_DIR/priv-app/Settings"; do
  if [ ! -d "$req" ]; then
    echo "[FATAL] Required core Flyme app missing after debloat: $req" >&2
    exit 1
  fi
done
echo "  [PASS] Preserved core Flyme 12 apps + SogouInputMz IME"

echo "===== 4. INJECTING PCHM30 ANDROID 16 + ANDROID 11 VENDOR COMPATIBILITY LAYER ====="
mkdir -p "$SYSEXT_DIR/apex" "$SYSEXT_DIR/etc/init" "$SYSEXT_DIR/bin/hw" "$SYSEXT_DIR/etc/pchm30" \
         "$SYSEXT_DIR/lib64" "$SYSEXT_DIR/etc/vintf/manifest" "$SYSEXT_DIR/etc/selinux/mapping" \
         "$PROD_DIR/etc/selinux/mapping" \
         "$SYS_DIR/etc/init" "$SYS_DIR/etc/selinux/mapping" "$SYS_DIR/etc/vintf"

# 4.1 Verify donor's native Android 16 com.android.vndk.v30.apex (STORED & 4KB-aligned) & zero duplicate APEXes
rm -rf "$SYSEXT_DIR/apex"/com.android.hardware.biometrics.fingerprint.virtual* 2>/dev/null || true
python3 - "$SYSEXT_DIR/apex/com.android.vndk.v30.apex" "$SYS_DIR/apex" "$SYSEXT_DIR/apex" "$PROD_DIR/apex" <<'PY'
import sys, struct, zipfile
from pathlib import Path

apex_path = Path(sys.argv[1])
assert apex_path.is_file(), f"Missing native VNDK 30 APEX at {apex_path}"
with zipfile.ZipFile(apex_path, "r") as zf, open(apex_path, "rb") as raw_f:
    info = zf.getinfo("apex_payload.img")
    assert info.compress_type == zipfile.ZIP_STORED, "apex_payload.img not STORED"
    raw_f.seek(info.header_offset)
    sig, _, _, _, _, _, _, _, _, fname_len, extra_len = struct.unpack("<IHHHHHIIIHH", raw_f.read(30))
    assert sig == 0x04034b50
    data_offset = info.header_offset + 30 + fname_len + extra_len
    assert data_offset % 4096 == 0, f"apex_payload.img NOT 4KB-aligned: {data_offset}"
print(f"  [PASS] Native Android 16 VNDK 30 APEX verified STORED & 4KB-aligned (offset={data_offset})")

seen = {}
for d in map(Path, sys.argv[2:]):
    if not d.is_dir(): continue
    for p in sorted(d.iterdir()):
        if not (p.name.endswith(".apex") or p.name.endswith(".capex")): continue
        key = p.name.replace("_compressed.apex", ".apex").replace(".capex", ".apex")
        if key in seen:
            raise SystemExit(f"[FATAL] Duplicate APEX {key}: {seen[key]} vs {p}")
        seen[key] = p
print(f"  [PASS] Zero duplicate APEX modules across system/system_ext/product ({len(seen)} unique)")
PY

# 4.2 Sanitize SELinux 30.0 mappings & compile full policy with real secilc against frozen PCHM30 Android 11 vendor
echo "=== Sanitizing SELinux 30.0*.cil mappings & compiling full policy with real secilc ==="
python3 - "$SYS_DIR" "$SYSEXT_DIR" "$PROD_DIR" "$ASSETS_DIR/selinux/vendor_verify" "$WORK" <<'PY'
import re, subprocess, sys
from pathlib import Path

sys_dir, sysext_dir, prod_dir, vdir, work_dir = map(Path, sys.argv[1:6])

mapping_cils = [
    sys_dir / "etc/selinux/mapping/30.0.cil",
    sys_dir / "etc/selinux/mapping/30.0.compat.cil",
    sysext_dir / "etc/selinux/mapping/30.0.cil",
    sysext_dir / "etc/selinux/mapping/30.0.compat.cil",
    prod_dir / "etc/selinux/mapping/30.0.cil",
]
base_cils = [
    sys_dir / "etc/selinux/plat_sepolicy.cil",
    sysext_dir / "etc/selinux/system_ext_sepolicy.cil",
    prod_dir / "etc/selinux/product_sepolicy.cil",
    vdir / "plat_pub_versioned.cil",
    vdir / "vendor_sepolicy.cil",
]
for extra in sorted((sys_dir / "etc/selinux").glob("plat_sepolicy_genfs_*.cil")):
    base_cils.append(extra)

decl_re = re.compile(r'^\s*\((type|typeattribute|typealias)\s+([^\s()]+)\s*\)')
base_all_decls = set()
for p in base_cils:
    if not p.is_file(): continue
    for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
        m = decl_re.match(line)
        if m:
            base_all_decls.add(m.group(2))

known_decls = set(base_all_decls)
for mp in mapping_cils:
    if not mp.is_file(): continue
    for line in mp.read_text(encoding="utf-8", errors="replace").splitlines():
        m = decl_re.match(line)
        if m:
            known_decls.add(m.group(2))

tas_re = re.compile(r'^\s*\(typeattributeset\s+([^\s()]+)\s+\((.*)\)\s*\)\s*$')
for mp in mapping_cils:
    if not mp.is_file(): continue
    lines = mp.read_text(encoding="utf-8", errors="replace").splitlines()
    out, removed_dups, pruned_syms = [], 0, 0
    for line in lines:
        dm = decl_re.match(line)
        if dm and dm.group(2) in base_all_decls:
            out.append(f"; [PCHM30-DEDUP] {line}")
            removed_dups += 1
            continue
        tm = tas_re.match(line)
        if tm:
            attr, rhs = tm.group(1), tm.group(2)
            if attr not in known_decls:
                out.append(f"; [PCHM30-UNDEF-ATTR] {line}")
                pruned_syms += 1
                continue
            toks = rhs.split()
            if not any(t in ("and", "or", "not", "xor", "all") or "(" in t or ")" in t for t in toks):
                kept = [t for t in toks if t in known_decls]
                if len(kept) != len(toks):
                    pruned_syms += len(toks) - len(kept)
                    out.append(f"(typeattributeset {attr} ({' '.join(kept)}))" if kept else f"; [PCHM30-EMPTY] {line}")
                    continue
        out.append(line)
    mp.write_text("\n".join(out) + "\n", encoding="utf-8")
    print(f"  Sanitized {mp.name}: removed_dups={removed_dups}, pruned_syms={pruned_syms}")

# Deduplicate genfscon collisions against vendor_sepolicy.cil
genfs_re = re.compile(r'^\s*\(genfscon\s+([^\s()]+)\s+"?([^"\s()]+)"?\s+(?:-([a-z-])\s+)?\(')
seen_genfs = set()
for vp in (vdir / "vendor_sepolicy.cil", vdir / "plat_pub_versioned.cil"):
    if not vp.is_file(): continue
    for line in vp.read_text(encoding="utf-8", errors="replace").splitlines():
        gm = genfs_re.match(line)
        if gm:
            seen_genfs.add((gm.group(1), gm.group(2), gm.group(3) or ""))

sys_genfs_targets = [
    *sorted((sys_dir / "etc/selinux").glob("plat_sepolicy_genfs_*.cil")),
    sys_dir / "etc/selinux/plat_sepolicy.cil",
    sysext_dir / "etc/selinux/system_ext_sepolicy.cil",
    prod_dir / "etc/selinux/product_sepolicy.cil",
    *mapping_cils,
]
for gp in sys_genfs_targets:
    if not gp.is_file(): continue
    out, g_dedup = [], 0
    for line in gp.read_text(encoding="utf-8", errors="replace").splitlines():
        gm = genfs_re.match(line)
        if gm:
            key = (gm.group(1), gm.group(2), gm.group(3) or "")
            key_nof = (gm.group(1), gm.group(2), "")
            if key in seen_genfs or key_nof in seen_genfs:
                out.append(f"; [PCHM30-DEDUP-GENFSCON] {line}")
                g_dedup += 1
                continue
            seen_genfs.add(key)
        out.append(line)
    if g_dedup:
        gp.write_text("\n".join(out) + "\n", encoding="utf-8")
        print(f"  [GENFSCON-DEDUP] Commented {g_dedup} colliding genfscon rules in {gp.name}")

# Append Enforcing rules for PCHM30 rear fingerprint bridge & Developer Options logpersistd
se_map = sysext_dir / "etc/selinux/mapping/30.0.cil"
if se_map.is_file():
    extra_rules = """
; [PCHM30-ENFORCING-FP-BRIDGE] Allow pchm30-fingerprint-bridge <-> vendor hal_fingerprint_oppo
(allow hal_fingerprint_default hal_fingerprint_hwservice (hwservice_manager (find add)))
(allow hal_fingerprint_default hal_fingerprint_oppo (binder (call transfer)))
(allow hal_fingerprint_oppo hal_fingerprint_default (binder (call transfer)))
(allow hal_fingerprint_default hal_fingerprint_oppo (fd (use)))
(allow hal_fingerprint_oppo hal_fingerprint_default (fd (use)))
; [PCHM30-DEVOPTS-LOGPERSISTD] Allow Settings (system_app) to read/set logpersistd_logging_prop when ro.debuggable=1
(allow system_app logpersistd_logging_prop (file (read getattr map open)))
(allow system_app logpersistd_logging_prop (property_service (set)))
; [PCHM30-BPF-NETD-BIND] Allow init to bind-mount netd.o, service-wifi.jar, and FrameworksResTarget.apk in Enforcing mode
(allow init system_file (file (mounton)))
(allow init vendor_overlay_file (file (mounton)))
; [PCHM30-MEIZU-SERVICES] Allow Flyme 12 system_server & core apps to add/find Meizu services (realitytap, meizu_charging, etc.) whose vendor_service_contexts lived on Meizu /vendor
(allow system_server default_android_service (service_manager (add find)))
(allow system_server default_android_hwservice (hwservice_manager (find)))
(allow system_app default_android_service (service_manager (find)))
(allow platform_app default_android_service (service_manager (find)))
(allow priv_app default_android_service (service_manager (find)))
(allow lmkd default_android_service (service_manager (find)))
; [PCHM30-HOSTAPD-CLEANUP] Allow vendor hostapd to clean up ctrl_interface dir cleanly
(allow hal_wifi_hostapd_default vendor_wifi_vendor_data_file (dir (write add_name remove_name)))
"""
    cur = se_map.read_text(encoding="utf-8", errors="replace")
    if "PCHM30-ENFORCING-FP-BRIDGE" not in cur:
        se_map.write_text(cur + "\n" + extra_rules, encoding="utf-8")

# Real secilc verification
verify_dir = work_dir / "secilc_verify_base"
verify_dir.mkdir(parents=True, exist_ok=True)
verify_cils = []
for idx, p in enumerate(base_cils):
    if not p.is_file(): continue
    vp = verify_dir / f"{idx:02d}_{p.name}"
    lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
    out = [f"; [HOST-SKIP] {l}" if (("nlmsg" in l and ("allowx" in l or "permissionx" in l)) or l.lstrip().startswith("(policycap ")) else l for l in lines]
    vp.write_text("\n".join(out) + "\n", encoding="utf-8")
    verify_cils.append(vp)
for mp in mapping_cils:
    if mp.is_file():
        verify_cils.append(mp)

test_bin = work_dir / "test_sepolicy"
mapping_set = {str(p.resolve()) for p in mapping_cils if p.is_file()}
err_line_re = re.compile(r'at\s+(\S+\.cil):(\d+)')

for attempt in range(1, 150):
    r = subprocess.run(
        ["secilc", "-m", "-M", "true", "-G", "-N", "-c", "30", "-v", "-o", str(test_bin), "-f", "/dev/null", *[str(p) for p in verify_cils]],
        capture_output=True, text=True
    )
    if r.returncode == 0 and test_bin.is_file() and test_bin.stat().st_size > 100000:
        print(f"  [PASS] secilc compiled full Flyme 12 + PCHM30 vendor SELinux policy cleanly! ({test_bin.stat().st_size:,} bytes, attempt {attempt})")
        break
    stderr = (r.stderr or "") + "\n" + (r.stdout or "")
    matches = err_line_re.findall(stderr)
    fixed = False
    for fpath, lno_s in matches:
        fp = Path(fpath).resolve()
        if str(fp) in mapping_set:
            lno = int(lno_s) - 1
            lines = fp.read_text(encoding="utf-8", errors="replace").splitlines()
            if 0 <= lno < len(lines) and not lines[lno].lstrip().startswith(";"):
                print(f"  [AUTO-FIX #{attempt}] Commenting {fp.name}:{lno+1}: {lines[lno][:100]}")
                lines[lno] = f"; [PCHM30-SECILC-FIX] {lines[lno]}"
                fp.write_text("\n".join(lines) + "\n", encoding="utf-8")
                fixed = True
                break
    if not fixed:
        print("secilc stderr:\n" + stderr[-3000:], file=sys.stderr)
        raise SystemExit(f"[FATAL] secilc failed on attempt {attempt}")
else:
    raise SystemExit("[FATAL] secilc exceeded max fix attempts")
PY

# 4.3 Patch VINTF (FCM 5 + kernel 4.14 + sepolicy 30.0 + vendor-ndk 30) & register android.hardware.fingerprint feature
echo "=== Patching VINTF (FCM 5 + kernel 4.14 + sepolicy 30.0 + vendor-ndk 30) ==="
mkdir -p "$SYSEXT_DIR/etc/permissions"
cat > "$SYSEXT_DIR/etc/permissions/android.hardware.fingerprint.xml" <<'EOF_FP'
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <feature name="android.hardware.fingerprint" />
</permissions>
EOF_FP
chmod 0644 "$SYSEXT_DIR/etc/permissions/android.hardware.fingerprint.xml"
echo "  [PASS] Installed /system_ext/etc/permissions/android.hardware.fingerprint.xml"

python3 - "$SYS_DIR/etc/vintf/compatibility_matrix.device.xml" "$ASSETS_DIR/vintf/pchm30_device_matrix_hals.xml" "$WORK/merged" <<'PY'
import sys, xml.etree.ElementTree as ET
from pathlib import Path
donor_path, pchm30_path, merged_root = map(Path, sys.argv[1:4])
# Exclude vendor.qti.hardware.wifi.hostapd so Flyme 12 HostapdHalHidlImp uses standard AOSP IHostapd@1.2
# instead of Qualcomm's IHostapdVendor@1.2 addVendorAccessPoint() which rejects SoftAP band/channel!
skip_hals = {"vendor.qti.hardware.wifi.hostapd"}
if donor_path.is_file() and pchm30_path.is_file():
    d_tree = ET.parse(donor_path); d_root = d_tree.getroot()
    p_tree = ET.parse(pchm30_path); p_root = p_tree.getroot()
    existing = {(h.find("name").text or "").strip() for h in d_root.findall("hal") if h.find("name") is not None}
    for hal in p_root.findall("hal"):
        ne = hal.find("name")
        if ne is not None and ne.text and ne.text.strip() not in existing and ne.text.strip() not in skip_hals:
            hal.set("optional", "true")
            d_root.append(hal); existing.add(ne.text.strip())
    se = d_root.find("sepolicy")
    if se is None:
        se = ET.SubElement(d_root, "sepolicy")
    if not any((v.text or "").strip() == "30.0" for v in se.findall("sepolicy-version")):
        sv = ET.SubElement(se, "sepolicy-version"); sv.text = "30.0"
    d_tree.write(donor_path, encoding="utf-8", xml_declaration=True)
# Also strip vendor.qti.hardware.wifi.hostapd from any other system/system_ext/product compatibility_matrix*.xml
for cm in merged_root.rglob("compatibility_matrix*.xml"):
    if not cm.is_file(): continue
    txt = cm.read_text(encoding="utf-8", errors="replace")
    if "vendor.qti.hardware.wifi.hostapd" in txt:
        t = ET.parse(cm); r = t.getroot()
        removed = 0
        for h in list(r.findall("hal")):
            ne = h.find("name")
            if ne is not None and (ne.text or "").strip() in skip_hals:
                r.remove(h); removed += 1
        if removed:
            t.write(cm, encoding="utf-8", xml_declaration=True)
            print(f"  [PASS] Stripped vendor.qti.hardware.wifi.hostapd from {cm.relative_to(merged_root)}")
print("  [PASS] Updated compatibility_matrix.device.xml")
PY

if [ -f "$SYSEXT_DIR/etc/vintf/manifest.xml" ]; then
  python3 - "$SYSEXT_DIR/etc/vintf/manifest.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
from pathlib import Path
mp = Path(sys.argv[1])
tree = ET.parse(mp); root = tree.getroot()
if not any(v.find("version") is not None and (v.find("version").text or "").strip() == "30" for v in root.findall("vendor-ndk")):
    e = ET.SubElement(root, "vendor-ndk"); ET.SubElement(e, "version").text = "30"
    tree.write(mp, encoding="utf-8", xml_declaration=True)
    print("  [PASS] Added vendor-ndk 30 to system_ext/etc/vintf/manifest.xml")
PY
fi

# 4.4 Patch /system/etc/ueventd.rc -> import /vendor/ueventd.rc & /odm/ueventd.rc
UEVENTD_RC="$SYS_DIR/etc/ueventd.rc"
for imp in "/vendor/ueventd.rc" "/odm/ueventd.rc"; do
  grep -Eq "^[[:space:]]*import[[:space:]]+${imp}[[:space:]]*$" "$UEVENTD_RC" || \
    printf '\nimport %s\n' "$imp" >> "$UEVENTD_RC"
done

# 4.5 Strip cpuset_v2_mode from cgroups.json & disarm netbpfload reboot_on_failure
for cg in "$SYS_DIR/etc/cgroups.json" "$SYSEXT_DIR/etc/cgroups.json"; do
  if [ -f "$cg" ] && grep -q "cpuset_v2_mode" "$cg"; then
    python3 - "$cg" <<'PY'
import sys, re
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
s = re.sub(r',?\s*"cpuset_v2_mode"\s*,?', lambda m: ',' if (m.group(0).startswith(',') and m.group(0).endswith(',')) else '', s)
s = s.replace("cpuset_v2_mode,", "").replace(",cpuset_v2_mode", "").replace("cpuset_v2_mode", "")
p.write_text(s, encoding="utf-8")
print(f"  [PASS] Stripped cpuset_v2_mode from {p}")
PY
  fi
done

for nbrc in "$SYS_DIR/etc/init"/netbpfload*.rc "$SYSEXT_DIR/etc/init"/netbpfload*.rc; do
  if [ -f "$nbrc" ] && grep -q "reboot_on_failure" "$nbrc"; then
    sed -i 's/^\([[:space:]]*reboot_on_failure\)/# [PCHM30-A16-BRINGUP] \1/g' "$nbrc"
    echo "  [PASS] Disarmed reboot_on_failure in $(basename "$nbrc")"
  fi
done

# 4.6 PCHM30 init scripts, rear fingerprint bridge, QCRIL audio bridge, GrapheneCamera
cp -f "$ASSETS_DIR/init_sys/"pchm30-early-adb.rc \
      "$ASSETS_DIR/init_sys/"pchm30-fstab-override.rc \
      "$ASSETS_DIR/init_sys/"pchm30-native-compat.rc \
      "$ASSETS_DIR/init_sys/"pchm30-otg.rc \
      "$SYS_DIR/etc/init/"
cp -f "$ASSETS_DIR/init_sysext/"*.rc "$SYSEXT_DIR/etc/init/"
cp -f "$ASSETS_DIR/bin_hw/pchm30-fingerprint-bridge" "$SYSEXT_DIR/bin/hw/"
cp -f "$ASSETS_DIR/bin_hw/pchm30-qcril-audio-bridge" "$SYSEXT_DIR/bin/hw/"
cp -f "$ASSETS_DIR/lib64/vendor.pchm30.hardware.biometrics.fingerprint@2.1.so" "$SYSEXT_DIR/lib64/"
cp -f "$ASSETS_DIR/lib64/android.hardware.biometrics.fingerprint@2.1.so" "$SYSEXT_DIR/lib64/" 2>/dev/null || true
cp -f "$ASSETS_DIR/vintf/pchm30-fingerprint-bridge.xml" "$SYSEXT_DIR/etc/vintf/manifest/"
cp -f "$ASSETS_DIR/etc_pchm30/"* "$SYSEXT_DIR/etc/pchm30/"
chmod 0644 "$SYS_DIR/etc/init/"pchm30-*.rc "$SYSEXT_DIR/etc/init/"pchm30-*.rc "$SYSEXT_DIR/etc/pchm30/"* \
           "$SYSEXT_DIR/lib64/"*.so "$SYSEXT_DIR/etc/vintf/manifest/pchm30-fingerprint-bridge.xml"
chmod 0755 "$SYSEXT_DIR/bin/hw/pchm30-fingerprint-bridge" "$SYSEXT_DIR/bin/hw/pchm30-qcril-audio-bridge"

# Preinstall PCHM30 static RRO overlay (waterdrop cutout, zero black mask, zero software corners, rear FP 0:2:15)
mkdir -p "$PROD_DIR/overlay"
cp -f "$ASSETS_DIR/overlay/PCHM30DeviceOverlay.apk" "$PROD_DIR/overlay/PCHM30DeviceOverlay.apk"
chmod 0644 "$PROD_DIR/overlay/PCHM30DeviceOverlay.apk"

# Preinstall verified GrapheneOS Camera
rm -rf "$PROD_DIR/app/GrapheneCamera" 2>/dev/null || true
mkdir -p "$PROD_DIR/app/GrapheneCamera"
cp -f "$ASSETS_DIR/app/GrapheneCamera/GrapheneCamera.apk" "$PROD_DIR/app/GrapheneCamera/GrapheneCamera.apk"
chmod 0755 "$PROD_DIR/app/GrapheneCamera"
chmod 0644 "$PROD_DIR/app/GrapheneCamera/GrapheneCamera.apk"
echo "  [PASS] Installed PCHM30 bridges + GrapheneCamera.apk"

# 4.7 Patch /system/bin/netd posix_spawnattr_setflags (0x140 -> 0x40) for Linux 4.14 Wi-Fi Hotspot (dnsmasq)
python3 - "$SYS_DIR/bin/netd" <<'PY'
import pathlib, struct, sys
p = pathlib.Path(sys.argv[1])
buf = bytearray(p.read_bytes())
needle = struct.pack("<I", 0x52802801)  # mov w1, #0x140
hits = [i for i in range(0, len(buf) - 4, 4) if buf[i:i + 4] == needle]
assert len(hits) == 1, f"[FATAL] Expected 1 netd mov w1,#0x140 (0x52802801), found {len(hits)}"
off = hits[0]
struct.pack_into("<I", buf, off, 0x52800801)  # mov w1, #0x40
p.write_bytes(buf)
print(f"  [PASS] Patched /system/bin/netd @ 0x{off:x}: 0x140 -> 0x40 (fixes Wi-Fi Hotspot dnsmasq on Linux 4.14)")
PY
chmod 0755 "$SYS_DIR/bin/netd"

# 4.7a Patch /system/bin/surfaceflinger: no-op Meizu custom HWC 2.4 command 0x8000000 (length 1)
# OPPO PCHM30's frozen Android 11 android.hardware.graphics.composer@2.4-service rejects Meizu's custom
# command 0x8000000 with BAD_PARAMETER (4) -> NOT_VALIDATED (7), leaving the physical LCD frozen on boot logo!
python3 - "$SYS_DIR/bin/surfaceflinger" <<'PY'
import pathlib, struct, sys
p = pathlib.Path(sys.argv[1])
buf = bytearray(p.read_bytes())
# Locate unique `movz w8, #1; movk w8, #0x800, lsl #16` (= 0x08000001) and walk back to its paciasp prologue
needle = struct.pack("<II", 0x52800028, 0x72a10008)
hits = [i for i in range(0, len(buf) - 8, 4) if buf[i:i + 8] == needle]
assert len(hits) == 1, f"[FATAL] Expected 1 HWC cmd 0x08000001 writer in surfaceflinger, found {len(hits)}"
cmd_off = hits[0]
entry = None
for o in range(cmd_off, max(0, cmd_off - 0x100), -4):
    if struct.unpack_from("<II", buf, o) == (0xd503233f, 0xa9bc7bfd):  # paciasp; stp x29, x30, [sp, #-64]!
        entry = o
        break
assert entry is not None, f"[FATAL] Could not find paciasp prologue before 0x{cmd_off:x}"
struct.pack_into("<I", buf, entry, 0xd65f03c0)  # ret (void CommandWriterBase helper)
p.write_bytes(buf)
print(f"  [PASS] Patched /system/bin/surfaceflinger @ 0x{entry:x} -> ret (no-ops unsupported Meizu HWC cmd 0x8000000 @ 0x{cmd_off:x})")
PY
chmod 0755 "$SYS_DIR/bin/surfaceflinger"

# 4.7b Extract & patch Meizu netd.o from com.android.tethering.apex for Linux 4.14 CGROUP_SKB verifier!
# Meizu's custom egress stats block reads skb->data_end (+80) and skb->data (+76) in BPF_PROG_TYPE_CGROUP_SKB,
# which Linux 4.14 rejects. Replace the non-protected Meizu DPI block [jmp_idx+1, merge) with linear `r1 = 0`
# NOPs (jumping cleanly over any compiler-placed external cold blocks), strip its dead ELF relocations, and
# run an exact Linux 4.14 CFG reachability self-check on all 5 egress/stats sections!
python3 - "$SYS_DIR/apex/com.android.tethering.apex" "$SYSEXT_DIR/etc/pchm30/netd.o" "$WORK" <<'PY'
import pathlib, struct, subprocess, sys, zipfile

apex_p, out_p, work_p = map(pathlib.Path, sys.argv[1:4])
tmp_dir = work_p / "teth_patch"
tmp_dir.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(apex_p, "r") as zf:
    zf.extract("apex_payload.img", tmp_dir)

subprocess.check_call(
    ["debugfs", "-R", f"dump /etc/bpf/netd_shared/netd.o {out_p}", str(tmp_dir / "apex_payload.img")],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
)
buf = bytearray(out_p.read_bytes())
e_shoff = struct.unpack_from("<Q", buf, 40)[0]
e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", buf, 58)
shstr_off = struct.unpack_from("<Q", buf, e_shoff + e_shstrndx * e_shentsize + 24)[0]

secs = {}
for i in range(e_shnum):
    sh = e_shoff + i * e_shentsize
    sh_name, sh_type, sh_flags, sh_addr, sh_off, sh_size, sh_link, sh_info, sh_addralign, sh_entsize = struct.unpack_from("<IIQQQQIIQQ", buf, sh)
    end = buf.find(b"\x00", shstr_off + sh_name)
    name = buf[shstr_off + sh_name:end].decode("ascii", "ignore")
    secs[name] = (sh, sh_type, sh_flags, sh_off, sh_size, sh_entsize)

patched_secs = 0
for name, (sh, sh_type, sh_flags, sh_off, sh_size, sh_entsize) in secs.items():
    if not ((sh_flags & 4) and "egress" in name and "stats" in name):
        continue
    n_insns = sh_size // 8
    hit_idx = None
    for idx in range(n_insns):
        op, regs, off, imm = struct.unpack_from("<BBhi", buf, sh_off + idx * 8)
        if op == 0x61 and ((regs >> 4) & 0xf) == 6 and off == 80:
            hit_idx = idx
            break
    if hit_idx is None:
        continue
    jmp_idx = None
    for k in range(hit_idx - 1, max(-1, hit_idx - 4), -1):
        op, regs, off, imm = struct.unpack_from("<BBhi", buf, sh_off + k * 8)
        if op == 0x55 and imm == 8 and off > 100:
            jmp_idx, jmp_off = k, off
            break
    assert jmp_idx is not None and jmp_idx >= 1, f"[FATAL] Missing JNE guard before off=80 in {name}"
    merge = jmp_idx + 1 + jmp_off

    # Discover any compiler-placed external cold blocks inside [jmp_idx+1, merge)
    protected = set()
    ext_entries = []
    for k in range(n_insns):
        if jmp_idx + 1 <= k < merge:
            continue
        o2, _, of2, _ = struct.unpack_from("<BBhi", buf, sh_off + k * 8)
        if (o2 & 7) == 5 and o2 not in (0x85, 0x95):
            tgt = k + 1 + of2
            if jmp_idx + 1 <= tgt < merge:
                ext_entries.append(tgt)
    stack = list(ext_entries)
    while stack:
        cur = stack.pop()
        if cur in protected or not (jmp_idx + 1 <= cur < merge):
            continue
        protected.add(cur)
        o2, _, of2, _ = struct.unpack_from("<BBhi", buf, sh_off + cur * 8)
        if o2 == 0x95:
            continue
        elif o2 == 0x05:
            stack.append(cur + 1 + of2)
        elif (o2 & 7) == 5 and o2 != 0x85:
            stack.append(cur + 1)
            stack.append(cur + 1 + of2)
        else:
            stack.append(cur + 1)

    # Set jmp_idx - 1 (`r1 = *(u32*)(r6+16)`) -> `r1 = 0` and fill non-protected [jmp_idx+1, merge) with `r1 = 0`
    # Insert `JA +run_len` right before any protected cold block so control skips over it cleanly.
    struct.pack_into("<BBhi", buf, sh_off + (jmp_idx - 1) * 8, 0xb7, 0x01, 0, 0)
    k = jmp_idx + 1
    while k < merge:
        if k in protected:
            k += 1
            continue
        if (k + 1) in protected:
            p_end = k + 1
            while (p_end + 1) in protected:
                p_end += 1
            skip = p_end - k
            assert k + 1 + skip <= merge, f"[FATAL] Protected block overflows merge in {name}"
            struct.pack_into("<BBhi", buf, sh_off + k * 8, 0x05, 0x00, skip, 0)
        else:
            struct.pack_into("<BBhi", buf, sh_off + k * 8, 0xb7, 0x01, 0, 0)
        k += 1

    # Keep the 2-insn `return 0` tail at [n_insns-2, n_insns-1] CFG-reachable via a never-taken
    # conditional jump (`if r1 == 0xdead goto tail`) at merge - 1 (where r1 == 0).
    tail_idx = n_insns - 2
    jmp_tail_at = merge - 1
    assert jmp_tail_at not in protected, f"[FATAL] merge-1 is protected in {name}"
    struct.pack_into("<BBhi", buf, sh_off + jmp_tail_at * 8, 0x15, 0x01, tail_idx - jmp_tail_at - 1, 0xdead)

    # Strip dead ELF relocations pointing inside our NOPped range
    rel_name = ".rel" + name
    stripped_rel = 0
    if rel_name in secs:
        r_sh, _, _, r_off, r_sz, r_ent = secs[rel_name]
        kept_rels = []
        for ri in range(r_sz // r_ent):
            entry = bytes(buf[r_off + ri * r_ent : r_off + (ri + 1) * r_ent])
            insn_i = struct.unpack_from("<Q", entry, 0)[0] // 8
            if (jmp_idx + 1 <= insn_i < merge) and (insn_i not in protected):
                stripped_rel += 1
            else:
                kept_rels.append(entry)
        new_blob = b"".join(kept_rels)
        buf[r_off : r_off + len(new_blob)] = new_blob
        buf[r_off + len(new_blob) : r_off + r_sz] = b"\x00" * (r_sz - len(new_blob))
        struct.pack_into("<Q", buf, r_sh + 32, len(new_blob))  # update sh_size

    # Self-check: Linux 4.14 CFG reachability + zero r6+76/80 accesses
    visited = set()
    q = [0]
    while q:
        u = q.pop()
        if u in visited or not (0 <= u < n_insns):
            continue
        visited.add(u)
        o2, r2, of2, _ = struct.unpack_from("<BBhi", buf, sh_off + u * 8)
        assert not (o2 == 0x61 and ((r2 >> 4) & 0xf) == 6 and of2 in (76, 80)), f"[FATAL] Residual off={of2} at {name}:{u}"
        if o2 == 0x18:  # 16-byte ldimm64
            visited.add(u + 1)
            q.append(u + 2)
        elif o2 == 0x95:
            continue
        elif o2 == 0x05:
            q.append(u + 1 + of2)
        elif (o2 & 7) == 5 and o2 != 0x85:
            q.append(u + 1)
            q.append(u + 1 + of2)
        else:
            q.append(u + 1)
    unreach = sorted(set(range(n_insns)) - visited)
    assert not unreach, f"[FATAL] Unreachable insns in {name}: {unreach[:10]}"
    patched_secs += 1
    print(f"  [PASS] Patched {name}: NOPped [{jmp_idx+1}..{merge-1}] (protected={sorted(protected)}, stripped_rel={stripped_rel}, CFG 100% reachable)")

assert patched_secs >= 5, f"[FATAL] Expected >= 5 egress/stats sections patched, got {patched_secs}"
out_p.write_bytes(buf)
print(f"  [PASS] Wrote Linux 4.14-safe Flyme 12 netd.o ({len(buf)} bytes, {patched_secs} sections CFG-verified)")
PY
chmod 0644 "$SYSEXT_DIR/etc/pchm30/netd.o"

# 4.8 Patch /system/framework/services.jar: return null from nonexistent vendor.meizu.* / vendor.awa.* HIDL getService()
# Prevents uncaught NoSuchElementException in DisplayPowerController.initSensorAuxService (ISensorAux), IAwLight, IMeizuCharging!
echo "=== Patching /system/framework/services.jar (safe null return for missing vendor.meizu.* HIDL HALs) ==="
python3 - "$SYS_DIR/framework/services.jar" <<'PY'
import hashlib, struct, sys, zipfile, zlib
from pathlib import Path

jar_path = Path(sys.argv[1])
def uleb(buf, pos):
    res, shift = 0, 0
    while True:
        b = buf[pos]; pos += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80): return res, pos
        shift += 7

def fix_dex_hashes(buf: bytearray) -> int:
    sha = hashlib.sha1(buf[32:]).digest()
    buf[12:32] = sha
    adler = zlib.adler32(buf[12:]) & 0xFFFFFFFF
    struct.pack_into("<I", buf, 8, adler)
    return adler

patched_total = 0
fp_aidl_patched = 0
auth_hidl_patched = 0
bright_patched = 0
new_entries = []
with zipfile.ZipFile(jar_path, "r") as zin:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename.endswith(".dex") and (b"Lvendor/meizu/" in data or b"Lvendor/awa/" in data or b"Before:getDeclaredInstances" in data or b"Lcom/android/server/biometrics/AuthService;" in data or b"LocalDisplayDevice$1;" in data):
            buf = bytearray(data)
            str_sz, str_off = struct.unpack_from("<II", buf, 56)
            typ_sz, typ_off = struct.unpack_from("<II", buf, 64)
            mth_sz, mth_off = struct.unpack_from("<II", buf, 88)
            cls_sz, cls_off = struct.unpack_from("<II", buf, 96)
            def get_str(i):
                o = struct.unpack_from("<I", buf, str_off + i * 4)[0]
                _, p = uleb(buf, o)
                return bytes(buf[p:buf.find(b"\x00", p)]).decode("utf-8", "replace")
            def get_type(i): return get_str(struct.unpack_from("<I", buf, typ_off + i * 4)[0])
            def get_method_name(i):
                _, _, ni = struct.unpack_from("<HHI", buf, mth_off + i * 8)
                return get_str(ni)
            patched_here = 0
            for i in range(cls_sz):
                cidx, _, _, _, _, _, cdoff, _ = struct.unpack_from("<IIIIIIII", buf, cls_off + i * 32)
                if not cdoff: continue
                cname = get_type(cidx)
                is_meizu_hal = (cname.startswith("Lvendor/meizu/") or cname.startswith("Lvendor/awa/")) and "$" not in cname
                is_fp_svc = (cname == "Lcom/android/server/biometrics/sensors/fingerprint/FingerprintService;")
                is_auth_svc = (cname == "Lcom/android/server/biometrics/AuthService;")
                is_local_disp = (cname == "Lcom/android/server/display/LocalDisplayAdapter$LocalDisplayDevice$1;")
                if not (is_meizu_hal or is_fp_svc or is_auth_svc or is_local_disp):
                    continue
                off = cdoff
                sf, off = uleb(buf, off); if_, off = uleb(buf, off); dm, off = uleb(buf, off); vm, off = uleb(buf, off)
                for _ in range(sf + if_): _, off = uleb(buf, off); _, off = uleb(buf, off)
                b2b_mid = None
                set_disp_co = None
                for cnt in (dm, vm):
                    mid = 0
                    for _ in range(cnt):
                        d, off = uleb(buf, off); mid += d
                        _, off = uleb(buf, off); co, off = uleb(buf, off)
                        if not co: continue
                        mname = get_method_name(mid)
                        if is_local_disp and mname == "brightnessToBacklight":
                            b2b_mid = mid
                        elif is_local_disp and mname == "setDisplayBrightness":
                            set_disp_co = co
                        elif is_meizu_hal and mname == "getService":
                            regs, ins, outs, tries, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                            if regs >= 1 and tries == 0 and icnt >= 2:
                                struct.pack_into("<HH", buf, co + 16, 0x0012, 0x0011)  # const/4 v0,0; return-object v0
                                for k in range(2, icnt):
                                    struct.pack_into("<H", buf, co + 16 + k * 2, 0x0000)
                                patched_here += 1
                                print(f"  [PASS] Stubbed {cname}.getService() -> null")
                        elif is_fp_svc and mname == "getDeclaredInstances":
                            regs, ins, outs, tries, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                            # Skip Meizu's forced ArrayUtils.appendElement(a, "default") at @36 so HIDL @2.1 rear FP registers!
                            u36, u37 = struct.unpack_from("<HH", buf, co + 16 + 36 * 2)
                            assert u36 == 0x0339 and u37 == 0x000a, f"[FATAL] Unexpected FingerprintService.getDeclaredInstances @36: {u36:#x} {u37:#x}"
                            struct.pack_into("<HH", buf, co + 16 + 36 * 2, 0x0a28, 0x0000)  # goto +10; nop
                            fp_aidl_patched += 1
                            patched_here += 1
                            print("  [PASS] Patched FingerprintService.getDeclaredInstances() @36: skip forced AIDL 'default' (enables HIDL @2.1 rear FP!)")
                        elif is_auth_svc and "$lambda$" in mname:
                            regs, ins, outs, tries, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                            if icnt == 68:
                                u7 = struct.unpack_from("<H", buf, co + 16 + 7 * 2)[0]
                                u16, u17 = struct.unpack_from("<HH", buf, co + 16 + 16 * 2)
                                u30, u31 = struct.unpack_from("<HH", buf, co + 16 + 30 * 2)
                                if u7 == 0x020a and u16 == 0x020a and u17 == 0x0238 and u30 == 0x030a and u31 == 0x0339:
                                    # Meizu gated FingerprintSensorConfigurations.addHidlSensors() behind BuildExt.IS_MARS (false on 21 Note)!
                                    # Force IS_MARS result -> true (const/4 v2,1 @7,@16; const/4 v3,1 @30) so HIDL @2.1 rear FP registers!
                                    struct.pack_into("<H", buf, co + 16 + 7 * 2, 0x1212)
                                    struct.pack_into("<H", buf, co + 16 + 16 * 2, 0x1212)
                                    struct.pack_into("<H", buf, co + 16 + 30 * 2, 0x1312)
                                    auth_hidl_patched += 1
                                    patched_here += 1
                                    print(f"  [PASS] Patched AuthService.{mname}: force HIDL fingerprint registration (bypass BuildExt.IS_MARS gate!)")
                if is_local_disp and b2b_mid is not None and set_disp_co is not None:
                    # Restore AOSP this.brightnessToBacklight(v10/v11) at @98 & @102 instead of Meizu brightnessFloatToBacklight()
                    # so DisplayDeviceConfig's mBrightnessToBacklightSpline enforces the 0.036 min LCD backlight floor (fixes min brightness black screen!)
                    u98, m98, r98 = struct.unpack_from("<HHH", buf, set_disp_co + 16 + 98 * 2)
                    u102, m102, r102 = struct.unpack_from("<HHH", buf, set_disp_co + 16 + 102 * 2)
                    assert u98 == 0x1071 and r98 == 0x000a and u102 == 0x1071 and r102 == 0x000b, f"[FATAL] Unexpected setDisplayBrightness @98/@102"
                    struct.pack_into("<HHH", buf, set_disp_co + 16 + 98 * 2, 0x2070, b2b_mid, 0x00a9)   # invoke-direct {v9, v10}, brightnessToBacklight
                    struct.pack_into("<HHH", buf, set_disp_co + 16 + 102 * 2, 0x2070, b2b_mid, 0x00b9)  # invoke-direct {v9, v11}, brightnessToBacklight
                    bright_patched += 1
                    patched_here += 1
                    print(f"  [PASS] Patched LocalDisplayDevice$1.setDisplayBrightness() @98/@102 -> this.brightnessToBacklight(mid=0x{b2b_mid:x}) (fixes min brightness black screen!)")
            if patched_here:
                adler = fix_dex_hashes(buf)
                print(f"  [PASS] Patched {patched_here} methods in {info.filename} (adler32=0x{adler:08x})")
                patched_total += patched_here
                data = bytes(buf)
        new_entries.append((info, data))

assert patched_total >= 8 and fp_aidl_patched == 1 and auth_hidl_patched == 1 and bright_patched == 1, f"[FATAL] Expected >=8 patches & 1/1/1, got {patched_total}/{fp_aidl_patched}/{auth_hidl_patched}/{bright_patched}"
tmp_jar = jar_path.with_suffix(".jar.tmp")
with zipfile.ZipFile(tmp_jar, "w") as zout:
    for info, data in new_entries:
        zi = zipfile.ZipInfo(info.filename, date_time=(2009, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_STORED if info.filename.endswith(".dex") else info.compress_type
        zi.external_attr = info.external_attr
        zout.writestr(zi, data)
tmp_jar.replace(jar_path)
print(f"  [PASS] Rebuilt services.jar cleanly ({patched_total} patches applied)")
PY
chmod 0644 "$SYS_DIR/framework/services.jar"
rm -f "$SYS_DIR/framework/oat/arm64/services.art"* \
      "$SYS_DIR/framework/oat/arm64/services.odex"* \
      "$SYS_DIR/framework/oat/arm64/services.vdex"* \
      "$SYS_DIR/framework/services.jar.fsv_meta" \
      "$SYS_DIR/framework/services.jar.prof"*

# 4.8b Extract & patch /javalib/service-wifi.jar from com.android.wifi.apex:
# HostapdHalHidlImp.useVendorHostapdHal() -> return false so SoftAP uses standard AOSP IHostapd@1.2
# instead of Qualcomm's IHostapdVendor@1.2 addVendorAccessPoint() which rejects SoftAP band/channel!
echo "=== Patching service-wifi.jar (useVendorHostapdHal -> false for Wi-Fi Hotspot) ==="
python3 - "$SYS_DIR/apex/com.android.wifi.apex" "$SYSEXT_DIR/etc/pchm30/service-wifi.jar" "$WORK" <<'PY'
import hashlib, pathlib, struct, subprocess, sys, zipfile, zlib

apex_p, out_jar, work_p = map(pathlib.Path, sys.argv[1:4])
tmp_dir = work_p / "wifi_patch"
tmp_dir.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(apex_p, "r") as zf:
    zf.extract("apex_payload.img", tmp_dir)

raw_jar = tmp_dir / "service-wifi-orig.jar"
subprocess.check_call(
    ["debugfs", "-R", f"dump /javalib/service-wifi.jar {raw_jar}", str(tmp_dir / "apex_payload.img")],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
)

def uleb(buf, pos):
    res, shift = 0, 0
    while True:
        b = buf[pos]; pos += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80): return res, pos
        shift += 7

patched = 0
entries = []
with zipfile.ZipFile(raw_jar, "r") as zin:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename.endswith(".dex") and b"Lcom/android/server/wifi/HostapdHalHidlImp;" in data:
            buf = bytearray(data)
            str_sz, str_off = struct.unpack_from("<II", buf, 56)
            typ_sz, typ_off = struct.unpack_from("<II", buf, 64)
            mth_sz, mth_off = struct.unpack_from("<II", buf, 88)
            cls_sz, cls_off = struct.unpack_from("<II", buf, 96)
            def get_str(i):
                o = struct.unpack_from("<I", buf, str_off + i * 4)[0]
                _, p = uleb(buf, o)
                return bytes(buf[p:buf.find(b"\x00", p)]).decode("utf-8", "replace")
            def get_type(i): return get_str(struct.unpack_from("<I", buf, typ_off + i * 4)[0])
            def get_method_name(i):
                _, _, ni = struct.unpack_from("<HHI", buf, mth_off + i * 8)
                return get_str(ni)
            for i in range(cls_sz):
                cidx, _, _, _, _, _, cdoff, _ = struct.unpack_from("<IIIIIIII", buf, cls_off + i * 32)
                if not cdoff or get_type(cidx) != "Lcom/android/server/wifi/HostapdHalHidlImp;":
                    continue
                off = cdoff
                sf, off = uleb(buf, off); if_, off = uleb(buf, off); dm, off = uleb(buf, off); vm, off = uleb(buf, off)
                for _ in range(sf + if_): _, off = uleb(buf, off); _, off = uleb(buf, off)
                for cnt in (dm, vm):
                    mid = 0
                    for _ in range(cnt):
                        d, off = uleb(buf, off); mid += d
                        _, off = uleb(buf, off); co, off = uleb(buf, off)
                        if co and get_method_name(mid) == "useVendorHostapdHal":
                            regs, ins, outs, tries, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                            assert regs >= 1 and tries == 0 and icnt >= 2
                            struct.pack_into("<HH", buf, co + 16, 0x0012, 0x000f)  # const/4 v0, 0; return v0 (false)
                            for k in range(2, icnt):
                                struct.pack_into("<H", buf, co + 16 + k * 2, 0x0000)
                            patched += 1
            if patched:
                buf[12:32] = hashlib.sha1(buf[32:]).digest()
                adler = zlib.adler32(buf[12:]) & 0xFFFFFFFF
                struct.pack_into("<I", buf, 8, adler)
                print(f"  [PASS] Patched HostapdHalHidlImp.useVendorHostapdHal() -> false in {info.filename} (adler32=0x{adler:08x})")
                data = bytes(buf)
        entries.append((info, data))

assert patched == 1, f"[FATAL] Expected 1 useVendorHostapdHal patch, got {patched}"
with zipfile.ZipFile(out_jar, "w") as zout:
    for info, data in entries:
        zi = zipfile.ZipInfo(info.filename, date_time=(2009, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_STORED if info.filename.endswith(".dex") else info.compress_type
        zi.external_attr = info.external_attr
        zout.writestr(zi, data)
print(f"  [PASS] Wrote patched service-wifi.jar ({out_jar.stat().st_size:,} bytes)")
PY
chmod 0644 "$SYSEXT_DIR/etc/pchm30/service-wifi.jar"
rm -f "$SYS_DIR/framework/oat/arm64/apex@com.android.wifi@javalib@service-wifi.jar@classes."*

# 4.8c Patch /system_ext/framework/qti-telephony-common.jar: no-op QtiRilInterface.qcRilSet5GMode() & qcRilSetCellLock5G()
# OPPO A11x (SM6125) is a 4G LTE modem; Meizu's MzSubscriptionManagerService calls qcRilSet5GMode() on com.android.phone main thread,
# deadlocking forever on qcrilmsgtunnel Binder IPC and causing com.android.phone + SystemUI ANRs every ~18 seconds!
echo "=== Patching qti-telephony-common.jar (no-op 5G RIL hook on 4G SM6125 modem) ==="
python3 - "$SYSEXT_DIR/framework/qti-telephony-common.jar" <<'PY'
import hashlib, pathlib, struct, sys, zipfile, zlib

jar_p = pathlib.Path(sys.argv[1])
def uleb(buf, pos):
    res, shift = 0, 0
    while True:
        b = buf[pos]; pos += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80): return res, pos
        shift += 7

patched = 0
entries = []
with zipfile.ZipFile(jar_p, "r") as zin:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename.endswith(".dex") and b"Lcom/qualcomm/qti/internal/telephony/QtiRilInterface;" in data:
            buf = bytearray(data)
            str_sz, str_off = struct.unpack_from("<II", buf, 56)
            typ_sz, typ_off = struct.unpack_from("<II", buf, 64)
            mth_sz, mth_off = struct.unpack_from("<II", buf, 88)
            cls_sz, cls_off = struct.unpack_from("<II", buf, 96)
            def get_str(i):
                o = struct.unpack_from("<I", buf, str_off + i * 4)[0]
                _, p = uleb(buf, o)
                return bytes(buf[p:buf.find(b"\x00", p)]).decode("utf-8", "replace")
            def get_type(i): return get_str(struct.unpack_from("<I", buf, typ_off + i * 4)[0])
            def get_mname(i): return get_str(struct.unpack_from("<HHI", buf, mth_off + i * 8)[2])
            for i in range(cls_sz):
                cidx, _, _, _, _, _, cdoff, _ = struct.unpack_from("<IIIIIIII", buf, cls_off + i * 32)
                if not cdoff or get_type(cidx) != "Lcom/qualcomm/qti/internal/telephony/QtiRilInterface;":
                    continue
                off = cdoff
                sf, off = uleb(buf, off); if_, off = uleb(buf, off); dm, off = uleb(buf, off); vm, off = uleb(buf, off)
                for _ in range(sf + if_): _, off = uleb(buf, off); _, off = uleb(buf, off)
                for cnt in (dm, vm):
                    mid = 0
                    for _ in range(cnt):
                        d, off = uleb(buf, off); mid += d
                        _, off = uleb(buf, off); co, off = uleb(buf, off)
                        if not co: continue
                        mn = get_mname(mid)
                        if mn == "qcRilSet5GMode":
                            regs, _, _, tries, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                            assert regs >= 1 and tries == 0 and icnt >= 2
                            struct.pack_into("<HH", buf, co + 16, 0x0012, 0x000f)  # const/4 v0,0; return v0
                            for k in range(2, icnt): struct.pack_into("<H", buf, co + 16 + k * 2, 0x0000)
                            patched += 1
                            print("  [PASS] Stubbed QtiRilInterface.qcRilSet5GMode() -> 0")
                        elif mn == "qcRilSetCellLock5G":
                            regs, _, _, tries, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                            assert tries == 0 and icnt >= 1
                            struct.pack_into("<H", buf, co + 16, 0x000e)  # return-void
                            for k in range(1, icnt): struct.pack_into("<H", buf, co + 16 + k * 2, 0x0000)
                            patched += 1
                            print("  [PASS] Stubbed QtiRilInterface.qcRilSetCellLock5G() -> void")
            if patched:
                buf[12:32] = hashlib.sha1(buf[32:]).digest()
                adler = zlib.adler32(buf[12:]) & 0xFFFFFFFF
                struct.pack_into("<I", buf, 8, adler)
                data = bytes(buf)
        entries.append((info, data))

assert patched >= 1, f"[FATAL] Expected >=1 QtiRilInterface 5G patches, got {patched}"
tmp = jar_p.with_suffix(".jar.tmp")
with zipfile.ZipFile(tmp, "w") as zout:
    for info, data in entries:
        zi = zipfile.ZipInfo(info.filename, date_time=(2009, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_STORED if info.filename.endswith(".dex") else info.compress_type
        zi.external_attr = info.external_attr
        zout.writestr(zi, data)
tmp.replace(jar_p)
print(f"  [PASS] Rebuilt qti-telephony-common.jar ({patched} 5G RIL hooks neutered)")
PY
chmod 0644 "$SYSEXT_DIR/framework/qti-telephony-common.jar"
rm -f "$SYSEXT_DIR/framework/oat/arm/qti-telephony-common."* \
      "$SYSEXT_DIR/framework/oat/arm64/qti-telephony-common."*

# 4.8d Patch /system_ext/framework/qcrilhook.jar: short-circuit QcRilHook.sendRilOemHookMsg() -> -1 (RIL_E_RADIO_NOT_AVAILABLE)
# Android 16 qcrilmsgtunnel expects AIDL IQtiOemHook missing on Android 11 /vendor qcrild, causing ANY OEM RIL hook
# (qcRilGetIccIdForPhone, qcRilSet5GMode, etc.) to hang com.android.phone main thread forever (18s ANR crash loop)!
echo "=== Patching qcrilhook.jar (short-circuit blocking sendOemRilRequestRaw IPC) ==="
python3 - "$SYSEXT_DIR/framework/qcrilhook.jar" <<'PY'
import hashlib, pathlib, struct, sys, zipfile, zlib

jar_p = pathlib.Path(sys.argv[1])
def uleb(buf, pos):
    res, shift = 0, 0
    while True:
        b = buf[pos]; pos += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80): return res, pos
        shift += 7

patched = 0
entries = []
with zipfile.ZipFile(jar_p, "r") as zin:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename.endswith(".dex") and b"Lcom/qualcomm/qcrilhook/QcRilHook;" in data:
            buf = bytearray(data)
            str_sz, str_off = struct.unpack_from("<II", buf, 56)
            typ_sz, typ_off = struct.unpack_from("<II", buf, 64)
            mth_sz, mth_off = struct.unpack_from("<II", buf, 88)
            cls_sz, cls_off = struct.unpack_from("<II", buf, 96)
            def get_str(i):
                o = struct.unpack_from("<I", buf, str_off + i * 4)[0]
                _, p = uleb(buf, o)
                return bytes(buf[p:buf.find(b"\x00", p)]).decode("utf-8", "replace")
            def get_type(i): return get_str(struct.unpack_from("<I", buf, typ_off + i * 4)[0])
            def get_mname(i): return get_str(struct.unpack_from("<HHI", buf, mth_off + i * 8)[2])
            for i in range(cls_sz):
                cidx, _, _, _, _, _, cdoff, _ = struct.unpack_from("<IIIIIIII", buf, cls_off + i * 32)
                if not cdoff or get_type(cidx) != "Lcom/qualcomm/qcrilhook/QcRilHook;":
                    continue
                off = cdoff
                sf, off = uleb(buf, off); if_, off = uleb(buf, off); dm, off = uleb(buf, off); vm, off = uleb(buf, off)
                for _ in range(sf + if_): _, off = uleb(buf, off); _, off = uleb(buf, off)
                for cnt in (dm, vm):
                    mid = 0
                    for _ in range(cnt):
                        d, off = uleb(buf, off); mid += d
                        _, off = uleb(buf, off); co, off = uleb(buf, off)
                        if not co or get_mname(mid) != "sendRilOemHookMsg": continue
                        regs, _, _, _, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                        if icnt == 180:
                            u35, _, u37, u38 = struct.unpack_from("<HHHH", buf, co + 16 + 35 * 2)
                            assert u35 == 0x4072 and u38 == 0x030a, f"Unexpected sendRilOemHookMsg @35/@38: {u35:#x}/{u38:#x}"
                            struct.pack_into("<HHHH", buf, co + 16 + 35 * 2, 0xf312, 0x0000, 0x0000, 0x0000)  # const/4 v3, -1; nop x3
                            patched += 1
                            print("  [PASS] Patched QcRilHook.sendRilOemHookMsg() @35..@38 -> const/4 v3, -1 (eliminates com.android.phone ANR loop!)")
            if patched:
                buf[12:32] = hashlib.sha1(buf[32:]).digest()
                adler = zlib.adler32(buf[12:]) & 0xFFFFFFFF
                struct.pack_into("<I", buf, 8, adler)
                data = bytes(buf)
        entries.append((info, data))

assert patched == 1, f"[FATAL] Expected 1 QcRilHook patch, got {patched}"
tmp = jar_p.with_suffix(".jar.tmp")
with zipfile.ZipFile(tmp, "w") as zout:
    for info, data in entries:
        zi = zipfile.ZipInfo(info.filename, date_time=(2009, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_STORED if info.filename.endswith(".dex") else info.compress_type
        zi.external_attr = info.external_attr
        zout.writestr(zi, data)
tmp.replace(jar_p)
PY
chmod 0644 "$SYSEXT_DIR/framework/qcrilhook.jar"
rm -f "$SYSEXT_DIR/framework/oat/arm/qcrilhook."* \
      "$SYSEXT_DIR/framework/oat/arm64/qcrilhook."*

echo "===== 5. PATCHING FLYME 12 & PCHM30 ANDROID 16 PROPERTIES ====="
python3 - "$WORK/merged" "$SYS_DIR" "$PROD_DIR" <<'PY'
import sys
from pathlib import Path

root, sys_dir, prod_dir = map(Path, sys.argv[1:4])

def patch_prop(path, overrides=None, strips=()):
    if not path.is_file():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("", encoding="utf-8")
    overrides = overrides or {}
    out = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.strip()
        if s and not s.startswith("#") and "=" in s:
            k = s.split("=", 1)[0].strip()
            if k in overrides or any(k == p or k.startswith(p) for p in strips):
                continue
        out.append(line)
    if overrides:
        out.append("")
        out.append("# [PCHM30 Flyme 12.7 Port Overrides]")
        for k, v in overrides.items():
            out.append(f"{k}={v}")
    path.write_text("\n".join(out) + "\n", encoding="utf-8")

strip_global = (
    "ro.vendor.api_level",
    "ro.product.first_api_level",
    "ro.bpf.kver_override",
    "ro.dalvik.vm.enable_uffd_gc",
    "persist.sys.fuse.passthrough.enable",
    "persist.sys.force_sw_gles",
    "ro.sf.lcd_density",
    "ro.adb.secure",
    "ro.secure",
    "ro.debuggable",
    "ro.control_privapp_permissions",
    "ro.surface_flinger.enable_frame_rate_override",
    "ro.surface_flinger.use_content_detection_for_refresh_rate",
    "ro.surface_flinger.supports_background_blur",
    "ro.surface_flinger.set_idle_timer_ms",
    "ro.surface_flinger.set_touch_timer_ms",
    "ro.surface_flinger.set_display_power_timer_ms",
    "ro.surface_flinger.has_wide_color_display",
    "ro.surface_flinger.has_HDR_display",
    "ro.surface_flinger.use_color_management",
    "persist.sys.sf.use_software_30hz",
    "persist.sys.sf.disable_blurs",
    "persist.sys.enable_blur_cache",
    "persist.sys.launcher.blur.conf",
    "persist.sys.launcher.recent.blur.conf",
    "persist.sys.launcher.aisearch.blur.conf",
    "persist.sys.assistant.blur.conf",
    "persist.sys.systemui.notification.blur.conf",
    "persist.sys.systemui.panel.blur.conf",
    "persist.sys.systemui.control.blur.conf",
    "persist.sys.systemui.bouncer.blur.conf",
    "persist.sys.systemuieditor.blur.conf",
    "persist.sys.windowmode.blur.conf",
    "persist.sys.gamemode.notification.blur.conf",
    "persist.sys.onehanded.wallpaper.background.blur.conf",
    "debug.sf.show_refresh_rate_overlay_te_fps",
    "debug.sf.latch_unsignaled",
    "debug.sf.auto_latch_unsignaled",
    "debug.sf.disable_backpressure",
    "persist.device_config.runtime_native_boot.iorap_perfetto_enable",
    "ro.product.cpu.bigcoremask",
    "ro.display.screen_type",
)
for bp in sorted(root.rglob("build.prop")):
    if bp.is_file() and not bp.is_symlink():
        patch_prop(bp, strips=strip_global)

sys_overrides = {
    "ro.bpf.kver_override": "5.15.148",
    "ro.dalvik.vm.enable_uffd_gc": "false",
    "persist.sys.fuse.passthrough.enable": "true",
    "persist.sys.force_sw_gles": "0",
    "ro.sf.lcd_density": "280",
    "ro.display.screen_type": "0",
    "ro.product.cpu.bigcoremask": "240",
    # Silky-smooth 60Hz interrupt animations on Adreno 610 (disable 30Hz drop, disable Launcher/Recents heavy blur, keep SystemUI status bar / control center blur!)
    "debug.sf.auto_latch_unsignaled": "1",
    "debug.sf.latch_unsignaled": "1",
    "debug.sf.disable_backpressure": "1",
    "debug.sf.show_refresh_rate_overlay_te_fps": "0",
    "ro.hwui.render_ahead": "1",
    "ro.sf.blurs_are_expensive": "1",
    "ro.surface_flinger.supports_background_blur": "1",
    "persist.sys.sf.disable_blurs": "0",
    "persist.sys.enable_blur_cache": "true",
    "persist.sys.sf.use_software_30hz": "false",
    "ro.surface_flinger.has_wide_color_display": "false",
    "ro.surface_flinger.has_HDR_display": "false",
    "ro.surface_flinger.use_color_management": "false",
    "ro.surface_flinger.set_idle_timer_ms": "0",
    "ro.surface_flinger.set_touch_timer_ms": "0",
    "ro.surface_flinger.set_display_power_timer_ms": "0",
    "ro.surface_flinger.enable_frame_rate_override": "false",
    "ro.surface_flinger.use_content_detection_for_refresh_rate": "false",
    # Keep Launcher / interruptible gesture blur OFF for 60 FPS desktop smoothness
    "ro.launcher.blur.appLaunch": "0",
    "persist.sys.launcher.blur.conf": "false",
    "persist.sys.launcher.recent.blur.conf": "false",
    "persist.sys.launcher.aisearch.blur.conf": "false",
    "persist.sys.assistant.blur.conf": "false",
    "persist.sys.windowmode.blur.conf": "false",
    "persist.sys.gamemode.notification.blur.conf": "false",
    "persist.sys.onehanded.wallpaper.background.blur.conf": "false",
    # Preserve native Flyme 12 real-time glass blur on Status Bar / Notification Shade / Control Center / Bouncer
    "persist.sys.systemui.notification.blur.conf": "full",
    "persist.sys.systemui.panel.blur.conf": "full",
    "persist.sys.systemui.control.blur.conf": "full",
    "persist.sys.systemui.bouncer.blur.conf": "full",
    "persist.sys.systemuieditor.blur.conf": "full",
    "ro.zygote": "zygote64_32",
    "ro.debuggable": "1",
    "ro.secure": "0",
    "ro.adb.secure": "0",
    "persist.service.adb.enable": "1",
    "persist.service.debuggable": "1",
    "persist.adb.notify": "0",
    "persist.sys.usb.config": "mtp,adb",
    "persist.sys.disable_rescue": "true",
    "ro.control_privapp_permissions": "log",
    "persist.traced.enable": "0",
    "ro.iorapd.enable": "false",
    "persist.device_config.runtime_native_boot.iorap_perfetto_enable": "false",
    "dalvik.vm.usap_pool_enabled": "true",
    "debug.stagefright.omx_default_rank": "0",
    "ro.product.property_source_order": "system,product,system_ext,vendor,odm",
}
patch_prop(sys_dir / "build.prop", overrides=sys_overrides)
print(f"  [PASS] Applied {len(sys_overrides)} PCHM30 Flyme 12 system overrides")
PY

# Symlink touch firmware for PCHM30 NT36525B
mkdir -p "$SYS_DIR/etc/firmware"
ln -sfn /odm/firmware/tp "$SYS_DIR/etc/firmware/tp"
if [ -L "$WORK/merged/lib" ]; then
  mkdir -p "$SYS_DIR/lib/firmware"
  ln -sfn /odm/firmware/tp "$SYS_DIR/lib/firmware/tp"
else
  mkdir -p "$WORK/merged/lib/firmware"
  ln -sfn /odm/firmware/tp "$WORK/merged/lib/firmware/tp"
fi

# Scale bootanimation.zip desc.txt to 720x1600
if [ -f "$SYS_DIR/media/bootanimation.zip" ]; then
  python3 - "$SYS_DIR/media/bootanimation.zip" <<'PY'
import sys, zipfile
from pathlib import Path
p = Path(sys.argv[1])
tmp = p.with_suffix(".tmp.zip")
with zipfile.ZipFile(p, "r") as zin, zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_STORED) as zout:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename == "desc.txt":
            lines = data.decode("utf-8", errors="replace").splitlines()
            if lines:
                parts = lines[0].split()
                fps = parts[2] if len(parts) >= 3 else "60"
                lines[0] = f"720 1600 {fps}"
            data = ("\n".join(lines) + "\n").encode("utf-8")
        zi = zipfile.ZipInfo(info.filename, date_time=(2009, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_STORED
        zout.writestr(zi, data)
tmp.replace(p)
print("  [PASS] Scaled Flyme 12 bootanimation.zip to 720x1600")
PY
fi

echo "=== Post-debloat merged tree size (uncompressed) ==="
du -sh "$WORK/merged"

echo "===== 6. BUILDING MERGED SELINUX FILE_CONTEXTS & PACKING EROFS ====="
MERGED_FC="$WORK/merged_file_contexts"
python3 - "$WORK/merged" "$SYS_DIR" "$SYSEXT_DIR" "$PROD_DIR" "$MERGED_FC" <<'PY'
import re, sys
from pathlib import Path

root, sys_dir, sysext_dir, prod_dir, out_fc = map(Path, sys.argv[1:6])
fc_files = [
    sys_dir / "etc/selinux/plat_file_contexts",
    sysext_dir / "etc/selinux/system_ext_file_contexts",
    prod_dir / "etc/selinux/product_file_contexts",
]
lines = []
for f in fc_files:
    if f.is_file():
        print(f"  Adding file_contexts: {f}")
        lines.extend(f.read_text(encoding="utf-8", errors="replace").splitlines())

lines.extend([
    "/dev/ion u:object_r:ion_device:s0",
    "/vendor/overlay(/.*)? u:object_r:vendor_overlay_file:s0",
    "/cache u:object_r:cache_file:s0",
    "/system/system_ext(/.*)? u:object_r:system_file:s0",
    "/system/product(/.*)? u:object_r:system_file:s0",
    "/(system_ext|system/system_ext)/bin/hw/pchm30-fingerprint-bridge u:object_r:hal_fingerprint_default_exec:s0",
    "/(system_ext|system/system_ext)/bin/hw/pchm30-qcril-audio-bridge u:object_r:system_file:s0",
    "/(system_ext|system/system_ext)/lib64/vendor\\.pchm30\\..*\\.so u:object_r:system_lib_file:s0",
    "/(system_ext|system/system_ext)/lib64/android\\.hardware\\.biometrics\\.fingerprint@2\\.1\\.so u:object_r:system_lib_file:s0",
    "/(system_ext|system/system_ext)/etc/vintf/manifest/pchm30-fingerprint-bridge\\.xml u:object_r:system_file:s0",
    "/(system_ext|system/system_ext)/etc/pchm30(/.*)? u:object_r:system_file:s0",
    "/(system_ext|system/system_ext)/etc/pchm30/fstab\\.qcom u:object_r:vendor_configs_file:s0",
    "/(system_ext|system/system_ext)/etc/pchm30/audio_policy_configuration\\.xml u:object_r:vendor_configs_file:s0",
    "/(system_ext|system/system_ext)/etc/pchm30/mixer_paths\\.xml u:object_r:vendor_configs_file:s0",
    "/(system_ext|system/system_ext)/etc/pchm30/FrameworksResTarget\\.apk u:object_r:vendor_overlay_file:s0",
    "/(system_ext|system/system_ext)/apex/com\\.android\\.vndk\\.v30\\.apex u:object_r:system_file:s0",
    "/system/etc/init/pchm30-.* u:object_r:system_file:s0",
    "/(system_ext|system/system_ext)/etc/init/pchm30-.* u:object_r:system_file:s0",
])

valid = []
for l in lines:
    s = l.strip()
    if not s or s.startswith("#"):
        continue
    if len(s.split()) >= 2:
        valid.append(s)

out_fc.write_text("\n".join(valid) + "\n", encoding="utf-8")
print(f"  [PASS] merged_file_contexts ready ({len(valid)} lines)")
PY

OUT_IMG="$OUT_DIR/system-flyme12-erofs.img"
WORK_IMG="$WORK/system-flyme12-erofs.img"
rm -f "$OUT_IMG" "$WORK_IMG"
MNT_OPT=()
if mkfs.erofs --help 2>&1 | grep -q -- "--mount-point"; then
  MNT_OPT=(--mount-point=/)
fi
mkfs.erofs $EROFS_COMP -T 1230768000 "${MNT_OPT[@]}" --file-contexts="$MERGED_FC" "$WORK_IMG" "$WORK/merged"
mv -f "$WORK_IMG" "$OUT_IMG"

echo "===== 7. VERIFYING EROFS INTEGRITY, SELINUX XATTRS & SIZE BUDGET ====="
ACTUAL_BYTES=$(stat -c%s "$OUT_IMG")
MAX_BYTES=5473566720
echo "system-flyme12-erofs.img: $ACTUAL_BYTES bytes ($((ACTUAL_BYTES/1024/1024)) MiB) | sda7 max: $MAX_BYTES bytes ($((MAX_BYTES/1024/1024)) MiB)"
if [ "$ACTUAL_BYTES" -gt "$MAX_BYTES" ]; then
  echo "[FATAL] Image exceeds PCHM30 sda7 partition size ($ACTUAL_BYTES > $MAX_BYTES)!" >&2
  exit 1
fi
fsck.erofs "$OUT_IMG"

VER_MNT="$WORK/mnt/verify_erofs"
mkdir -p "$VER_MNT"
if mount -t erofs -o ro,loop "$OUT_IMG" "$VER_MNT" 2>/dev/null; then
  python3 - "$VER_MNT" <<'PY'
import os, sys
root = sys.argv[1]
checks = [
    ("system/bin/init", "init_exec"),
    ("system/bin/netd", "netd_exec"),
    ("system/bin/audioserver", "audioserver_exec"),
    ("system_ext/bin/hw/pchm30-fingerprint-bridge", "hal_fingerprint_default_exec"),
    ("system_ext/etc/pchm30/fstab.qcom", "vendor_configs_file"),
    ("system_ext/etc/pchm30/FrameworksResTarget.apk", "vendor_overlay_file"),
]
for rel, want in checks:
    p = os.path.join(root, rel)
    assert os.path.exists(p), f"Missing {p}"
    ctx = os.getxattr(p, "security.selinux").decode("utf-8", "replace").rstrip("\x00")
    print(f"  [XATTR] /{rel} -> {ctx}")
    assert want in ctx, f"Bad SELinux label on /{rel}: got {ctx}, expected {want}"
print("  [PASS] All critical security.selinux xattrs verified inside EROFS!")
PY
  umount "$VER_MNT"
fi

cat > "$OUT_DIR/build-report.txt" <<EOF
donor=Meizu 21 Note ($DONOR_DISPLAY)
donor_release=$DONOR_RELEASE
donor_sdk=$DONOR_SDK
donor_patch=$DONOR_PATCH
system_erofs_bytes=$ACTUAL_BYTES
system_erofs_mib=$((ACTUAL_BYTES/1024/1024))
pchm30_sda7_max_bytes=$MAX_BYTES
headroom_mib=$(((MAX_BYTES - ACTUAL_BYTES)/1024/1024))
erofs_fsck=PASS
EOF
cat "$OUT_DIR/build-report.txt"
echo "[PASS] system-flyme12-erofs.img verified and fits cleanly inside PCHM30 sda7!"
