#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Please run with sudo: sudo bash $0"
  exit 1
fi

REAL_USER="${SUDO_USER:-root}"
REAL_HOME="$(getent passwd "${REAL_USER}" | cut -d: -f6 || echo "/root")"
WORK="${REAL_HOME}/u9311-acpi-work"

rm -rf "${WORK}"
mkdir -p "${WORK}"
trap 'chown -R "${REAL_USER}:${REAL_USER}" "${WORK}" 2>/dev/null || true' EXIT

echo "[1/6] Checking dependencies (acpica-tools / cpio / python3)..."
if ! command -v iasl >/dev/null 2>&1; then
  apt-get update && apt-get install -y acpica-tools
fi

echo "[2/6] Finding and decompiling IgfxSsdt ACPI table..."
SSDT_SRC=""
for t in /sys/firmware/acpi/tables/SSDT*; do
  if [[ -r "$t" ]] && grep -aq "IgfxSsdt" "$t"; then
    SSDT_SRC="$t"
    break
  fi
done
if [[ -z "${SSDT_SRC}" ]]; then
  echo "Error: Could not find an IgfxSsdt table under /sys/firmware/acpi/tables/SSDT*."
  exit 1
fi
echo "Found: ${SSDT_SRC}"
cp "${SSDT_SRC}" "${WORK}/ssdt4.aml"
cd "${WORK}"
iasl -d ssdt4.aml
cp ssdt4.dsl ssdt4.dsl.orig

echo "[3/6] Patching IgfxSsdt (_DOD and GLID VDDE conflicts)..."
python3 - <<PY
import pathlib, re, sys

p = pathlib.Path("${WORK}/ssdt4.dsl")
text = p.read_text(encoding="utf-8", errors="strict")

def_pat = re.compile(
    r'(DefinitionBlock\s*\("",\s*"SSDT",\s*2,\s*"INTEL\s*",\s*"IgfxSsdt",\s*)0x00003000(\s*\))'
)
if len(def_pat.findall(text)) != 1:
    print("ERROR: Expected exactly one IgfxSsdt DefinitionBlock (0x00003000).")
    sys.exit(2)

# Remove the two Windows-specific workaround blocks in _DOD and GLID
# that clear PP_CONTROL bit 3 (VDDE) and sleep 500ms behind i915's back.
vdde_pat = re.compile(
    r'([ \t]*)If\s*\(\(VDDE == One\)\)\s*\n'
    r'\1\{\s*\n'
    r'\1[ \t]+VDDE = Zero\s*\n'
    r'\1[ \t]+Sleep\s*\(0x01F4\)\s*\n'
    r'\1\}\s*\n'
)
matches = list(vdde_pat.finditer(text))
if len(matches) not in (1, 2):
    print(f"ERROR: Found {len(matches)} VDDE blocks (expected 1 or 2). Aborting without modifying /boot or GRUB.")
    sys.exit(3)

patched = def_pat.sub(r'\g<1>0x00003001\g<2>', text, count=1)
patched = vdde_pat.sub('', patched)
p.write_text(patched, encoding="utf-8")
print(f"PATCH OK: Removed {len(matches)} VDDE block(s) and bumped version 0x00003000 -> 0x00003001")
PY

echo "[4/6] Diff:"
diff -u ssdt4.dsl.orig ssdt4.dsl || true

echo "[5/6] Compiling patched AML and building /boot/acpi_override.img..."
rm -f "${WORK}/ssdt4.aml"
iasl ssdt4.dsl
mkdir -p "${WORK}/override/kernel/firmware/acpi"
cp "${WORK}/ssdt4.aml" "${WORK}/override/kernel/firmware/acpi/ssdt4.aml"
(
  cd "${WORK}/override"
  find kernel | cpio -H newc --create > /boot/acpi_override.img
)
ls -lh /boot/acpi_override.img

echo "[6/6] Updating GRUB to load acpi_override.img..."
if [[ ! -f /etc/default/grub.bak-acpi ]]; then
  cp /etc/default/grub /etc/default/grub.bak-acpi
fi
if grep -q '^GRUB_EARLY_INITRD_LINUX_CUSTOM=' /etc/default/grub; then
  sed -i 's|^GRUB_EARLY_INITRD_LINUX_CUSTOM=.*|GRUB_EARLY_INITRD_LINUX_CUSTOM="acpi_override.img"|' /etc/default/grub
else
  echo 'GRUB_EARLY_INITRD_LINUX_CUSTOM="acpi_override.img"' >> /etc/default/grub
fi
update-grub

echo ""
echo "Done! Please reboot your computer."
echo "After reboot, verify with:"
echo "  journalctl -k -b 0 | grep -i 'Table Upgrade'"
