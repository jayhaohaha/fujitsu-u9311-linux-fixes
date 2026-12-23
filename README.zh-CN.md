# Fujitsu LIFEBOOK U9311 (FMVU34013) Linux 休眠黑屏与开盖秒亮修复方案

**[English](./README.md) | [简体中文](./README.zh-CN.md)**

记录并自动化修复 **Fujitsu LIFEBOOK U9311 / FMVU34013**（Intel Tiger Lake-LP Iris Xe `i915`，BIOS `2.18`，Ubuntu / Xubuntu `7.0.0-56-generic`）在 Linux 下合盖/休眠唤醒黑屏、以及 XFCE 下开盖需按 Enter 才亮屏的问题。

---

## 问题现象

1. **合盖或主动休眠（`suspend`）后无法点亮屏幕**：背光亮起但画面全黑；实际上系统已正常唤醒，锁屏进程也在运行。
2. **插电/电池合盖体验割裂**：XFCE 默认 `lid-action-on-ac` 未设置（仅关屏不休眠），开盖后 `xfce4-screensaver` 停留在纯黑画面，必须按 `Enter` 才出现密码框。
3. **休眠断网重连慢**：`suspend` 期间 `NetworkManager` 会断开 Wi-Fi，在 `eduroam`（802.1X EAP-TTLS）等企业网络下唤醒后需重新握手（约 6–10 秒）。

---

## 根本原因

### 1. 内核日志中的关键报错
```text
# 开机阶段
i915 0000:00:02.0: [drm] drm_WARN_ON(intel_dp->pps.vdd_wakeref)

# 日常运行（PSR2）
i915 0000:00:02.0: [drm] Selective fetch area calculation failed in pipe A

# 休眠唤醒（s2idle 与 deep 均复现）
i915 0000:00:02.0: [drm] i915 raw-wakerefs=1 wakelocks=1 on cleanup
i915 0000:00:02.0: [drm] *ERROR* [CONNECTOR:587:eDP-1][ENCODER:586:DDI A/PHY A][DPRX] Failed to enable link training
i915 0000:00:02.0: [drm] *ERROR* Failed to read DPCD register 0x60
```

### 2. Fujitsu `IgfxSsdt`（`SSDT4`）ACPI 固件缺陷
反编译 `/sys/firmware/acpi/tables/SSDT4` 后，发现里面有 **2 处**面向 Windows 驱动的 ACPI 补丁代码（分别位于 `_DOD` 和 `GLID` 方法中），会在 Linux `i915` 驱动不知情的情况下直接将 `PP_CONTROL`（`0xC7204`）的 `VDDE` 位清零并休眠 500ms：

```asl
If ((VDDE == One))
{
    VDDE = Zero
    Sleep (0x01F4)
}
```

- `_DOD` 中的代码导致开机 `vdd_wakeref` 警告
- `GLID`（`CLID == 0x03`）中的代码导致开合盖/唤醒时 `eDP-1` 链路训练失败、画面全黑

---

## 修复步骤

### 前置条件
- Secure Boot 已关闭（`mokutil --sb-state` 显示 `SecureBoot disabled`），内核处于非 Lockdown 模式（`cat /sys/kernel/security/lockdown` 显示 `[none]`）
- 内核已开启 `CONFIG_ACPI_TABLE_UPGRADE=y`

### 1. 应用 `IgfxSsdt` ACPI 覆盖补丁（根治黑屏）
运行仓库中的 [fix-u9311-acpi.sh](./fix-u9311-acpi.sh)：

```bash
sudo bash fix-u9311-acpi.sh
```

脚本会自动完成：
1. 安装 `acpica-tools`（如缺失）
2. 查找包含 `IgfxSsdt` 的 `SSDT*` 表并反编译为 `ssdt4.dsl`
3. 校验并移除 `_DOD` 与 `GLID` 中的 `VDDE = Zero` / `Sleep (0x01F4)` 块，同时将版本从 `0x00003000` 升至 `0x00003001`（如匹配异常则安全中止，不修改 `/boot` 和 GRUB）
4. 重新编译并打包为 `/boot/acpi_override.img`（路径 `kernel/firmware/acpi/ssdt4.aml`）
5. 备份 `/etc/default/grub` 至 `/etc/default/grub.bak-acpi`，配置 `GRUB_EARLY_INITRD_LINUX_CUSTOM="acpi_override.img"` 并执行 `update-grub`

### 2. 关闭 PSR/PSR2（消除 `Selective fetch` 报错）
在 `/etc/default/grub` 的 `GRUB_CMDLINE_LINUX_DEFAULT` 中加入 `i915.enable_psr=0`：

```bash
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash i915.enable_psr=0"
```

更新引导并重启：
```bash
sudo update-grub
sudo reboot
```

### 3. 验证补丁生效
```bash
journalctl -k -b 0 | grep -i "Table Upgrade"
# 预期看到:
# ACPI: Table Upgrade: override [SSDT-INTEL -IgfxSsdt]
# ACPI: SSDT ... (v02 INTEL  IgfxSsdt 00003001 INTL ...)

journalctl -k -b 0 | grep -iE "vdd_wakeref|raw-wakerefs|link training|DPCD|Selective fetch"
# 预期无输出
```

`s2idle` 配合此补丁即可实现 **~0.4 秒** 干净唤醒（无需强制改为较慢的 `deep` S3 睡眠）。

---

### 4. XFCE 开盖自动亮屏（Mac 式体验，不需按 Enter）
将 [wake-screen-on-resume.sh](./wake-screen-on-resume.sh) 和 [wake-screen-on-resume.desktop](./wake-screen-on-resume.desktop) 部署到用户目录：

```bash
mkdir -p ~/.local/bin ~/.config/autostart
cp wake-screen-on-resume.sh ~/.local/bin/
chmod +x ~/.local/bin/wake-screen-on-resume.sh
cp wake-screen-on-resume.desktop ~/.config/autostart/
sed -i "s|__HOME__|${HOME}|g" ~/.config/autostart/wake-screen-on-resume.desktop
```

脚本同时监听（使用 `stdbuf -oL` 避免管道 4KB 缓冲延迟）：
- `org.freedesktop.UPower` 的 `LidIsClosed -> false`（插电合盖不休眠时，开盖 **~10ms** 立刻亮屏）
- `org.freedesktop.login1` 的 `PrepareForSleep(false)`（电池休眠唤醒后，立刻执行 `xset dpms force on` + `xfce4-screensaver-command --poke`）

### 5. 推荐合盖策略（插电不断网，电池休眠）
```bash
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lid-action-on-ac -n -t int -s 0
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lid-action-on-battery -n -t int -s 1
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lock-screen-suspend-hibernate -s true
```
- **插电合盖**：仅关屏/锁屏，保持 Wi-Fi（如 `eduroam`）、代理与后台任务不断线，开盖秒亮
- **电池合盖**：进入 `s2idle` 休眠省电，开盖自动唤醒并弹出密码框

---

## 回滚方式
```bash
sudo cp /etc/default/grub.bak-acpi /etc/default/grub
sudo rm -f /boot/acpi_override.img
sudo update-grub
sudo reboot
```

## 参考
- [ArchWiki — Fujitsu Lifebook U9311](https://wiki.archlinux.org/title/Fujitsu_Lifebook_U9311)
- [suikan4github/u9311-acpi-patch](https://github.com/suikan4github/u9311-acpi-patch)
