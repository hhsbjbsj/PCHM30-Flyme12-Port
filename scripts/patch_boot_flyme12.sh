#!/usr/bin/env bash
# Patch PCHM30 Linux 4.14.357 boot.img into boot-flyme12.img:
# 1. Optionally swap kernel Image and patch sk_clone_lock() (clears newsk->sk_bpf_storage = NULL)
# 2. Switch /system first_stage_mount entry in ramdisk fstab from ext4 -> erofs (strip barrier=1/avb)
# 3. Drop legacy /vendor/euclid/my_* mounts so merged Flyme 12 root layout stays clean
set -Eeuo pipefail

BOOT_IN="${1:?usage: patch_boot_flyme12.sh <boot-in.img> <boot-out.img> [enforcing|permissive] [debug_kmsg:0|1] [kernel_image]}"
BOOT_OUT="${2:?usage: patch_boot_flyme12.sh <boot-in.img> <boot-out.img> [enforcing|permissive] [debug_kmsg:0|1] [kernel_image]}"
SELINUX_MODE="${3:-enforcing}"
DEBUG_KMSG="${4:-1}"
KERNEL_IMG="${5:-}"
MAGISKBOOT="${MAGISKBOOT:-magiskboot}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/boot-flyme12.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cp -f "$BOOT_IN" "$WORK/boot.img"
if [ -n "$KERNEL_IMG" ]; then
  KERNEL_IMG="$(realpath "$KERNEL_IMG")"
fi
cd "$WORK"

echo "===== UNPACKING BOOT IMAGE ====="
"$MAGISKBOOT" unpack -h boot.img

if [ -n "$KERNEL_IMG" ]; then
  echo "===== SWAPPING KERNEL & PATCHING sk_clone_lock() ====="
  [ -f "$KERNEL_IMG" ] || { echo "[FATAL] Missing kernel image: $KERNEL_IMG"; exit 1; }
  cp -f "$KERNEL_IMG" "$WORK/kernel"
  python3 - <<'PY_SK'
import pathlib, struct
p = pathlib.Path("kernel")
buf = bytearray(p.read_bytes())
assert buf[0x38:0x3c] == b"ARMd", f"Bad ARM64 Image magic: {buf[0x38:0x3c]!r}"
anchor = struct.pack("<6I",
    0xa9067ebf, # stp xzr, xzr, [x21, #96]
    0x9107c2a0, # add x0, x21, #0x1f0
    0xb9005ebf, # str wzr, [x21, #92]
    0xb9005abf, # str wzr, [x21, #88]
    0xb900bea8, # str w8, [x21, #188]
    0x910102a8, # add x8, x21, #0x40
)
if buf.count(anchor) == 1:
    off = buf.find(anchor)
    struct.pack_into("<2I", buf, off + 8, 0xf9002ebf, 0xf9017a7f)
    p.write_bytes(buf)
    print(f"  [PASS] Patched sk_clone_lock() @ +0x{off:x}: clears newsk->sk_bpf_storage")
else:
    print("  [INFO] sk_clone_lock() already patched or not matching legacy anchor")
PY_SK
fi

python3 - "$SELINUX_MODE" "$DEBUG_KMSG" <<'PY'
import sys, re
from pathlib import Path
mode = sys.argv[1]
dbg = sys.argv[2] == "1"
p = Path("header")
s = p.read_text(encoding="utf-8")
lines = []
for line in s.splitlines():
    if line.startswith("cmdline="):
        line = re.sub(r"\s*androidboot\.selinux=\S+", "", line)
        if mode == "permissive":
            line = line + " androidboot.selinux=permissive"
        if dbg or mode == "permissive":
            if "printk.devkmsg=" not in line:
                line = line + " printk.devkmsg=on"
    lines.append(line)
p.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

mkdir -p rd
(cd rd && cpio -idmu --no-absolute-filenames < ../ramdisk.cpio)

python3 - <<'PY'
from pathlib import Path
rd = Path("rd")
for fp in sorted(rd.rglob("*fstab*")):
    if not fp.is_file(): continue
    new_lines = []
    for line in fp.read_text(encoding="utf-8", errors="replace").splitlines():
        st = line.strip()
        if not st or st.startswith("#"):
            new_lines.append(line); continue
        parts = st.split()
        if len(parts) >= 2 and (parts[1].startswith("/my_") or "/euclid/my_" in parts[0] or parts[0].startswith("/mnt/product/my_")):
            new_lines.append(f"# [FLYME12-PORT-REMOVED] {line}"); continue
        if len(parts) >= 5 and parts[1] in ("/system", "/") and parts[2] == "ext4":
            opts = [o for o in parts[3].split(",") if o not in ("barrier=1", "barrier=0", "discard", "data=ordered", "errors=panic", "noauto_da_alloc")]
            if "ro" not in opts: opts.insert(0, "ro")
            mgr = [o for o in parts[4].split(",") if not o.startswith("avb") and not o.startswith("verify")]
            new_lines.append(f"{parts[0]}  {parts[1]}  erofs  {','.join(opts)}  {','.join(mgr)}")
            continue
        new_lines.append(line)
    fp.write_text("\n".join(new_lines) + "\n", encoding="utf-8")
PY

(cd rd && find . | LC_ALL=C sort | cpio -o -H newc > ../ramdisk.cpio)
"$MAGISKBOOT" repack boot.img "$BOOT_OUT"

BOOT_SIZE="$(stat -c%s "$BOOT_OUT")"
[ "$BOOT_SIZE" -le 100663296 ] || { echo "[FATAL] boot-flyme12.img exceeds 96 MiB!"; exit 1; }
echo "[PASS] boot-flyme12.img built cleanly: $BOOT_OUT ($BOOT_SIZE bytes)"
