# Fujitsu LIFEBOOK U9311 (FMVU34013) Linux Suspend/Resume Black Screen & Instant Lid-Open Wake

**[English](./README.md) | [简体中文](./README.zh-CN.md)**

Fix the suspend/resume internal display black screen bug and XFCE lid-open blank-screen delay on **Fujitsu LIFEBOOK U9311 / FMVU34013** (Intel Tiger Lake-LP Iris Xe `i915`, BIOS `2.18`, Ubuntu / Xubuntu kernel `7.0.0-56-generic`).

---

## Symptoms

1. **Internal screen stays black after suspend/resume or lid close**: Backlight turns on, but the screen stays completely black. The OS and screen locker actually wake up normally in the background.
2. **Inconsistent AC vs battery lid behavior on XFCE**: `lid-action-on-ac` is unset by default (turns off screen without suspending), and opening the lid leaves `xfce4-screensaver` on a blank black screen until `Enter` is pressed.
3. **Slow Wi-Fi reconnect after suspend**: During full `suspend`, `NetworkManager` disconnects Wi-Fi; enterprise 802.1X networks such as `eduroam` (EAP-TTLS) take ~6–10 seconds to re-authenticate on wake.

---

## Root Cause

### 1. Kernel log errors
```text
# On boot
i915 0000:00:02.0: [drm] drm_WARN_ON(intel_dp->pps.vdd_wakeref)

# During normal use (PSR2)
i915 0000:00:02.0: [drm] Selective fetch area calculation failed in pipe A

# On resume (both s2idle and deep)
i915 0000:00:02.0: [drm] i915 raw-wakerefs=1 wakelocks=1 on cleanup
i915 0000:00:02.0: [drm] *ERROR* [CONNECTOR:587:eDP-1][ENCODER:586:DDI A/PHY A][DPRX] Failed to enable link training
i915 0000:00:02.0: [drm] *ERROR* Failed to read DPCD register 0x60
```

### 2. Fujitsu `IgfxSsdt` (`SSDT4`) ACPI firmware bug
Decompiling `/sys/firmware/acpi/tables/SSDT4` reveals **two** Windows-specific workaround blocks (in `_DOD` and `GLID`) that clear `PP_CONTROL` (`0xC7204`) bit 3 (`VDDE`) and sleep 500ms behind the Linux `i915` driver's back:

```asl
If ((VDDE == One))
{
    VDDE = Zero
    Sleep (0x01F4)
}
```

- The block in `_DOD` triggers the boot-time `vdd_wakeref` warning.
- The block in `GLID` (`CLID == 0x03`) triggers `eDP-1` link training failure and a black screen on lid open/resume.

---

## Fix

### Prerequisites
- Secure Boot disabled (`mokutil --sb-state` reports `SecureBoot disabled`) and kernel lockdown set to `[none]` (`cat /sys/kernel/security/lockdown`)
- Kernel built with `CONFIG_ACPI_TABLE_UPGRADE=y`

### 1. Apply the `IgfxSsdt` ACPI override patch
Run [fix-u9311-acpi.sh](./fix-u9311-acpi.sh):

```bash
sudo bash fix-u9311-acpi.sh
```

The script will:
1. Install `acpica-tools` if missing
2. Locate the `SSDT*` table containing `IgfxSsdt` and decompile it to `ssdt4.dsl`
3. Verify and remove the `VDDE = Zero` / `Sleep (0x01F4)` block(s) in `_DOD` and `GLID`, and bump the table revision from `0x00003000` to `0x00003001` (aborts safely without touching `/boot` or GRUB if the pattern does not match)
4. Recompile and pack it into `/boot/acpi_override.img` (`kernel/firmware/acpi/ssdt4.aml`)
5. Back up `/etc/default/grub` to `/etc/default/grub.bak-acpi`, set `GRUB_EARLY_INITRD_LINUX_CUSTOM="acpi_override.img"`, and run `update-grub`

### 2. Disable PSR/PSR2 (fixes `Selective fetch` errors)
Add `i915.enable_psr=0` to `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub`:

```bash
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash i915.enable_psr=0"
```

Then update GRUB and reboot:
```bash
sudo update-grub
sudo reboot
```

### 3. Verify after reboot
```bash
journalctl -k -b 0 | grep -i "Table Upgrade"
# Expected output:
# ACPI: Table Upgrade: override [SSDT-INTEL -IgfxSsdt]
# ACPI: SSDT ... (v02 INTEL  IgfxSsdt 00003001 INTL ...)

journalctl -k -b 0 | grep -iE "vdd_wakeref|raw-wakerefs|link training|DPCD|Selective fetch"
# Expected: no output
```

With this patch applied, `s2idle` resumes cleanly in **~0.4 seconds** without needing to force `deep` (S3) sleep.

---

### 4. Instant lid-open screen wake on XFCE (no `Enter` required)
Install [wake-screen-on-resume.sh](./wake-screen-on-resume.sh) and [wake-screen-on-resume.desktop](./wake-screen-on-resume.desktop):

```bash
mkdir -p ~/.local/bin ~/.config/autostart
cp wake-screen-on-resume.sh ~/.local/bin/
chmod +x ~/.local/bin/wake-screen-on-resume.sh
cp wake-screen-on-resume.desktop ~/.config/autostart/
sed -i "s|__HOME__|${HOME}|g" ~/.config/autostart/wake-screen-on-resume.desktop
```

The script uses `stdbuf -oL` (to avoid 4KB glibc pipe buffering) and monitors:
- `org.freedesktop.UPower` `LidIsClosed -> false` (instant **~10ms** wake when opening the lid on AC without suspending)
- `org.freedesktop.login1` `PrepareForSleep(false)` (immediately triggers `xset dpms force on` and `xfce4-screensaver-command --poke` after resuming from battery suspend)

### 5. Recommended lid policy (stay online on AC, suspend on battery)
```bash
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lid-action-on-ac -n -t int -s 0
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lid-action-on-battery -n -t int -s 1
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lock-screen-suspend-hibernate -s true
```
- **On AC power**: Closing the lid turns off and locks the screen without suspending — Wi-Fi (`eduroam`), VPN/proxy, and background tasks stay connected, and opening the lid lights up the screen immediately.
- **On battery**: Closing the lid enters `s2idle` suspend to save battery, and opening the lid wakes directly to the lock screen prompt.

---

## Rollback
```bash
sudo cp /etc/default/grub.bak-acpi /etc/default/grub
sudo rm -f /boot/acpi_override.img
sudo update-grub
sudo reboot
```

## References
- [ArchWiki — Fujitsu Lifebook U9311](https://wiki.archlinux.org/title/Fujitsu_Lifebook_U9311)
- [suikan4github/u9311-acpi-patch](https://github.com/suikan4github/u9311-acpi-patch)
