# Invisible Hand — BLE-to-USB-HID Protocol Specification (v1)

## 1. Overview

`Invisible Hand` bridges a smartphone (iOS / Android) over **BLE GATT** to an **ESP32-S3** dongle presenting itself as a standard **USB HID Boot Keyboard** (no host drivers or software required).

- **Korean (Hangul) decomposition**, OS-specific IME key selection (Windows / macOS), and typing timing profiles are computed on the smartphone client and streamed as compact binary HID commands.
- The ESP32-S3 firmware remains lightweight, deterministic, and OS-agnostic while providing hardware-accurate keystroke timing, real-time PC keyboard LED state feedback (`CapsLock` / `NumLock` / `ScrollLock`), and BLE bonding security.

---

## 2. BLE GATT Profile

- **Advertised Device Name:** `InvisibleHand` (configurable in `firmware/include/config.h`)
- **Security:** BLE LE Secure Connections (LESC) + Bonding + 6-digit Passkey (MITM protection)
- **MTU:** Client should request MTU `>= 185` (ESP32 NimBLE supports up to `517`).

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
| `0x05` | `SET_BURST_TIMING` | `<press_ms:u8> <gap_ms:u8> <enter_gap_ms:u8>` | Configure `ASCII_BURST` timings (`press/gap`: `0..50ms`, `enter`: `5..250ms`). |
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
                   bit 1 (0x02): queue_busy (HID queue OR 64KB burst spool active)
                   bit 2 (0x04): pairing_window_active
2       uint8    hid_leds (from PC USB HID Output Report):
                   bit 0 (0x01): Num Lock
                   bit 1 (0x02): Caps Lock
                   bit 2 (0x04): Scroll Lock
                   bit 3 (0x08): Compose
                   bit 4 (0x10): Kana
3       uint8    reserved (0x00)
4..5    uint16   queue_used (pending HID actions in 1024-op queue)
6..7    uint16   queue_free (free slots in HID queue)
8..9    uint16   burst_used (pending ASCII bytes in 64KB SRAM spool)
10..11  uint16   burst_free (free bytes in 64KB SRAM spool)
```

### Flow Control Guideline (Long Clipboards)
The dongle holds a ring buffer of `512` HID actions (`queue_free` reported in `STATUS`).
When streaming long texts, the client should check `queue_free` before writing the next chunk and wait for a `STATUS` notification whenever `queue_free < chunk_ops`.

---

## 6. Physical Button (`BOOT` / GPIO 0) Controls

| Action | Behavior |
| :--- | :--- |
| **Short press (< 1s)** | Emergency Stop — flush queue & release all keys |
| **Hold 3 seconds** | Open 60-second BLE pairing window (allows pairing a new smartphone) |
| **Hold 10 seconds** | Clear all bonded devices (factory reset BLE pairings) & reboot |
