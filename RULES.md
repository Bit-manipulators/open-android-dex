# 🛡️ Phone Safety Rules — Open Android DeX

This document defines hard rules to prevent accidental damage to Android devices
when developing or using Open Android DeX. **Violating these rules can permanently
alter your phone's display, resolution, or system settings.**

---

## ❌ NEVER do these on a connected phone

| Command | Why it's dangerous | Status in this project |
|---------|-------------------|------------------------|
| `adb shell wm size <WxH>` | **Permanently changes your phone's display resolution.** Can make UI elements microscopic or huge, break touch targets, and require a factory reset to fix. | **BANNED** — Never used |
| `adb shell wm density <DPI>` | **Permanently changes your phone's DPI/font scaling.** Can make text unreadable or icons overlap. | **BANNED** — Never used |
| `adb shell settings put global force_resizable_activities 1` | Forces all activities to be resizable. Can cause apps to crash or render incorrectly. | **BANNED** — Removed |
| `adb shell settings put global enable_freeform_support 1` | Enables freeform window mode system-wide. Can destabilize the Android shell. | **BANNED** — Removed |
| `adb shell settings put global force_desktop_mode_on_external_displays 1` | Forces desktop mode on all external displays. Can break normal phone display behavior. | **BANNED** — Removed |
| `adb shell settings put global policy_control immersive.status=*` | Hides the system status bar. Can make the phone hard to navigate if it doesn't revert. | **RESTRICTED** — Only in `enableImmersiveStatusBar()`/`disableImmersiveStatusBar()`, with clear warnings |
| `adb shell monkey -p <pkg> ...` | Launches apps on the phone's physical Display 0, not the laptop desktop. Defeats the purpose of DeX. | **BANNED for app launching** — Replaced with `scrcpy --new-display` |
| `adb shell am start ...` | Launches activities on Display 0 (phone screen). | **RESTRICTED** — Only used in `_open_files()` for file picker, not for app launching |

---

## ✅ Safe to use

| Command | Why it's safe | Used in |
|---------|---------------|---------|
| `scrcpy --new-display=<WxH>/<dpi>` | Creates an **isolated virtual display** inside Android. Does **not** touch your phone's physical screen settings. | All app launching |
| `scrcpy --turn-screen-off` | Turns the phone's physical screen off while streaming. Reversible — just touch the phone or use `KEYCODE_WAKEUP`. | Virtual display mode |
| `adb shell input keyevent KEYCODE_WAKEUP` | Sends a single wake keypress. Does not change any settings. | Was previously used, now removed |
| `adb shell wm size reset` | **Recovery command** — resets display size to default. Use this if your phone's resolution is wrong. | Recovery only |
| `adb shell wm density reset` | **Recovery command** — resets DPI to default. | Recovery only |
| `adb shell settings delete global <key>` | **Recovery command** — removes a previously-set system setting. | Recovery only |

---

## 🆘 If your phone's display is already messed up

Run these recovery commands (replace `<SERIAL>` with your device serial):

```bash
SERIAL=<your-device-serial>

# Reset display resolution to default
adb -s $SERIAL shell wm size reset

# Reset display density/DPI to default
adb -s $SERIAL shell wm density reset

# Remove desktop mode settings
adb -s $SERIAL shell settings delete global force_desktop_mode_on_external_displays
adb -s $SERIAL shell settings delete global enable_freeform_support
adb -s $SERIAL shell settings delete global force_resizable_activities

# Remove immersive status bar setting
adb -s $SERIAL shell settings delete global policy_control

# Reboot to apply cleanly
adb -s $SERIAL reboot
```

---

## 📋 Code review checklist

Before merging any PR that runs `adb shell` commands, check:

- [ ] Does the command use `wm size`, `wm density`, or `wm overscan`? → **REJECT**
- [ ] Does the command use `settings put global`? → **REJECT** (unless explicitly approved with safety review)
- [ ] Does the command use `settings delete global`? → **REJECT** (unless it's a recovery tool)
- [ ] Does the command launch apps via `monkey` or `am start` on Display 0? → **REJECT** for app launching; use `scrcpy --new-display` instead
- [ ] Does the command only use `scrcpy --new-display`, `--turn-screen-off`, or read-only `dumpsys`? → **OK**

---

## 🔒 Project commitment

- **No `wm size` or `wm density` commands will ever be added to this project.**
- **No `settings put global` commands will be added without a safety review and explicit user consent.**
- **All app launching goes through `scrcpy --new-display`**, which creates an isolated virtual display without touching phone settings.
- **The phone's physical screen is never permanently modified** by this software.

---

*Last updated: December 2026*
