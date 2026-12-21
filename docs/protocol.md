# Invisible Hand — BLE-to-USB-HID Protocol Specification (v2)

## 1. Overview

`Invisible Hand` bridges a smartphone (iOS / Android) over **BLE GATT** to an **ESP32-S3** dongle presenting itself as a standard **USB HID Boot Keyboard** (Report ID `1`) plus an optional **unidirectional IN-Only Vendor HID** channel (Report ID `6`, 64-byte IN, `OutputReportByteLength = 0`, `FeatureReportByteLength = 0`, Usage Page `0xFF00`) within the same single USB HID interface (zero drivers, zero USB Mass Storage, zero COM ports, zero 64B PC→Dongle write path).

- **Korean (Hangul) decomposition**, OS-specific IME key selection (Windows / macOS), and typing timing profiles are computed on the smartphone client and streamed as compact binary HID commands.
- The ESP32-S3 firmware remains lightweight, deterministic, and OS-agnostic while providing hardware-accurate keystroke timing, 64KB autonomous SRAM spooling, optional 10–20 KB/s Vendor HID binary streaming, real-time PC keyboard LED state feedback, and BLE bonding security.

---

## 2. BLE GATT Profile

- **Advertised Device Name:** `InvisibleHand` (configurable in `firmware/include/config.h`)
- **Security:** BLE LE Secure Connections (LESC ECDH P-256) + Bonding (Just Works) + Encrypted-only GATT + Physical `BOOT` button pairing gate (`IH_REQUIRE_PAIRING_BUTTON=1` in `supermini_release`).
- **MTU:** Client should request MTU `>= 185` (ESP32 NimBLE supports up to `256`–`517`).

### Service & Characteristics

| Name | UUID | Properties | Security | Purpose |
| :--- | :--- | :--- | :--- | :--- |
| **Main Service** | `7a5c0001-4b3e-4f1a-9c2d-8e7b6a5d4c3b` | Primary | — | Invisible Hand Service |
| **`HID_CMD`** | `7a5c0002-4b3e-4f1a-9c2d-8e7b6a5d4c3b` | Write, WriteNR | Enc | Packed binary HID action stream |
| **`TEXT_TX`** | `7a5c0003-4b3e-4f1a-9c2d-8e7b6a5d4c3b` | Write | Enc | Plain ASCII text (for quick testing) |
| **`CONTROL`** | `7a5c0004-4b3e-4f1a-9c2d-8e7b6a5d4c3b` | Write | Enc | Immediate out-of-band control (Abort, Delay config, Burst timing, Bootloader) |
| **`STATUS`** | `7a5c0005-4b3e-4f1a-9c2d-8e7b6a5d4c3b` | Read, Notify | Enc | Real-time USB state, PC Keyboard LEDs, queue & 64KB burst spool capacity |
| **`ASCII_BURST`** | `7a5c0006-4b3e-4f1a-9c2d-8e7b6a5d4c3b` | Write, WriteNR | Enc | Raw pure-ASCII stream into 64KB autonomous SRAM spool (zero Shift stagger, 1–2ms USB pace) |

---

## 3. `HID_CMD` Binary Frame Format

A single BLE write to `HID_CMD` may contain **one or more packed operations** concatenated sequentially up to the negotiated ATT payload (`MTU - 3`). All multi-byte integers are **little-endian**.

| Opcode | Name | Length | Payload | Behavior |
| :---: | :--- | :---: | :--- | :--- |
| `0x01` | `TAP_KEY` | 3 B | `<mod:u8> <usage:u8>` | Tap key with default press/gap delays. When `mod != 0`, applies staggered modifier press/release (`mod down → 8ms → key down → press_ms → key up → 5ms → mod up → gap_ms`) to prevent Shift glitches. |
| `0x02` | `TAP_KEY_EX` | 7 B | `<mod:u8> <usage:u8> <press_ms:u16> <gap_ms:u16>` | Same as `TAP_KEY` with explicit `press_ms` and `gap_ms` (e.g., IME switch: `press=20, gap=80`). |
| `0x03` | `DELAY` | 3 B | `<ms:u16>` | Pause typing queue for `ms` milliseconds (clamped to `0..5000`). |
| `0x04` | `KEY_DOWN` | 3 B | `<mod:u8> <usage:u8>` | Send raw HID report holding `(mod, usage)` down without auto-release. |
| `0x05` | `RELEASE_ALL` | 1 B | — | Release all pressed modifiers and keys. |
| `0x06` | `ENSURE_CAPS` | 2 B | `<target:u8>` | If PC CapsLock LED state (`0` or `1`) differs from `target`, tap `CapsLock (0x39)` and wait `60ms`. |

### USB HID Modifier Bitmask (`mod:u8`)

| Bit | Mask | Key |
| :---: | :---: | :--- |
| 0 | `0x01` | Left Ctrl |
| 1 | `0x02` | Left Shift |
| 2 | `0x04` | Left Alt / Option |
| 3 | `0x08` | Left GUI (Win / Cmd) |
| 4 | `0x10` | Right Ctrl |
| 5 | `0x20` | Right Shift |
| 6 | `0x40` | Right Alt (Windows Hangul / 한영 on 106-key layout) |
| 7 | `0x80` | Right GUI |

### Common IME / Special HID Usage IDs (`usage:u8`)

| Key | Usage ID | Notes |
| :--- | :---: | :--- |
| `Enter` | `0x28` | Recommended gap: `40ms` |
| `Escape` | `0x29` | |
| `Backspace` | `0x2A` | |
| `Tab` | `0x2B` | |
| `Space` | `0x2C` | |
| `Caps Lock` | `0x39` | macOS default 한/영 switch (short tap) |
| `LANG1 (Hangul)` | `0x90` | Korean 106-key dedicated 한/영 key (Windows) |
| `LANG2 (Hanja)` | `0x91` | Korean 106-key 한자 key |
| `Right Alt` | `mod=0x40, usage=0x00` | Alternative Windows 한/영 key (standard 104-key Korean IME) |

---

## 4. `CONTROL` Characteristic Commands

Commands written to `CONTROL` execute **immediately** (bypassing the typing queue):

| Opcode | Name | Payload | Behavior |
| :---: | :--- | :--- | :--- |
| `0x01` | `ABORT` | — | Immediately flush typing queue and send `RELEASE_ALL`. |
| `0x02` | `SET_DELAY` | `<press_ms:u16> <gap_ms:u16>` | Update default `press_ms` (`5..200`) and `gap_ms` (`5..500`). |
| `0x03` | `RELEASE_ALL` | — | Immediately release all keys (does not clear queue). |
| `0x04` | `PING_STATUS` | — | Force an immediate `STATUS` notification. |
| `0x05` | `SET_BURST_TIMING` | `<press_ms:u8> <gap_ms:u8> <enter_gap_ms:u8> [flags:u8]` | Configure `ASCII_BURST` timings (`press/gap`: `0..50ms`, `enter`: `5..250ms`). Optional `flags` bit 0 (`0x01`) enables 1-Key Rollover pipelining. |
| `0x06` | `START_RAW_HID` | `<total_bytes:u32_le>` | Arm IN-Only Vendor HID binary streaming mode: after Priority-1 `HID_CMD` drains and PC toggles standard Keyboard ScrollLock LED (1-bit ready edge), routes `ASCII_BURST` bytes directly over USB Vendor HID IN (`Report ID 6`, `Output=0, Feature=0`) until `total_bytes` + EOF. |
| `0x07` | `STOP_RAW_HID` | — | Exit Vendor HID binary streaming mode and clear the 64KB ring buffer. |
| `0xFE` | `REBOOT` | — | Restart ESP32-S3 cleanly. |
| `0xFF` | `ENTER_BOOTLOADER` | — | Reboot ESP32-S3 into USB ROM Download Mode (useful for flashing `release` builds). |

---

## 5. `STATUS` Characteristic Payload (12 Bytes, v2)

```text
Offset  Type     Field
------  -------  ---------------------------------------------------------
0       uint8    protocol_version (0x02)
1       uint8    flags:
                   bit 0 (0x01): usb_mounted
                   bit 1 (0x02): queue_busy (HID queue, burst spool, or raw HID active)
                   bit 2 (0x04): pairing_window_active
                   bit 3 (0x08): vendor_hid_enabled (firmware supports Report ID 6)
                   bit 4 (0x10): raw_hid_active (Vendor HID stream in progress)
2       uint8    hid_leds (from PC USB HID Output Report):
                   bit 0 (0x01): Num Lock
                   bit 1 (0x02): Caps Lock
                   bit 2 (0x04): Scroll Lock
                   bit 3 (0x08): Compose
                   bit 4 (0x10): Kana
3       uint8    reserved (0x00)
4..5    uint16   queue_used (pending HID actions in 1024-op queue)
6..7    uint16   queue_free (free slots in HID queue)
8..9    uint16   burst_used (pending bytes in 64KB SRAM ring buffer)
10..11  uint16   burst_free (free bytes in 64KB SRAM ring buffer)
```

### Flow Control Guideline
- **HID Queue:** `1024` HID actions (`queue_free` in `STATUS`).
- **64KB Ring Buffer (`ASCII_BURST`):** `65,536` bytes (`burst_free` in `STATUS`). In Vendor HID mode, the dongle continuously drains the buffer over USB while BLE refills it, supporting arbitrarily large transfers.

---

## 6. Vendor HID Binary Framing (USB Report ID `6`, 64 Bytes)

- **PC → Dongle (Output Report, 64B):** `[0x06, 'I', 'H', 'G', 'O', ...]` signals that the host has opened the Vendor HID handle (`UsagePage 0xFF00, Usage 0x01`) and is ready to receive.
- **Dongle → PC (Input Report, 64B):**
  - `DATA`: `[0x06, 'I', 'H', 0x01, seq_lo, seq_hi, len(1..57), payload[0..56]]`
  - `EOF`:  `[0x06, 'I', 'H', 0x02, total_u32_le, ...]`

---

## 7. Physical Button (`BOOT` / GPIO 0) Controls

| Action | Behavior |
| :--- | :--- |
| **Short press (< 1s)** | Emergency Stop — flush queue & release all keys |
| **Hold 3 seconds** | Open 60-second BLE pairing window (allows pairing a new smartphone) |
| **Hold 10 seconds** | Clear all bonded devices (factory reset BLE pairings) & reboot |
