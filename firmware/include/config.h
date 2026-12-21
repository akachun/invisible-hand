#pragma once

#include <stdint.h>

// Optional user overrides (not tracked in git)
#if __has_include("config_local.h")
#include "config_local.h"
#endif

// ---------------------------------------------------------------------------
// Device Identity
// ---------------------------------------------------------------------------
#ifndef IH_BLE_DEVICE_NAME
#define IH_BLE_DEVICE_NAME "InvisibleHand"
#endif

#ifndef IH_USB_MANUFACTURER
#define IH_USB_MANUFACTURER "Generic"
#endif

#ifndef IH_USB_PRODUCT_NAME
#define IH_USB_PRODUCT_NAME "USB HID Keyboard"
#endif

// Default 6-digit BLE Passkey (override in firmware/include/config_local.h!)
#ifndef IH_BLE_PASSKEY
#define IH_BLE_PASSKEY 482910
#endif

// ---------------------------------------------------------------------------
// Security & Pairing Policy
// ---------------------------------------------------------------------------
// When 1, only bonded devices may connect once at least 1 device is bonded.
// Hold BOOT button for 3s to open a pairing window for additional devices.
#ifndef IH_REQUIRE_PAIRING_BUTTON
#define IH_REQUIRE_PAIRING_BUTTON 0
#endif

#ifndef IH_PAIRING_WINDOW_MS
#define IH_PAIRING_WINDOW_MS 60000UL
#endif

#ifndef IH_FIRST_BOOT_PAIRING_MS
#define IH_FIRST_BOOT_PAIRING_MS 180000UL
#endif

// ---------------------------------------------------------------------------
// Hardware Pins (Board-specific overrides in platformio.ini)
// ---------------------------------------------------------------------------
// Physical button (active LOW):
//   - ESP32-S3 Super Mini : GPIO 0 (BOOT)
//   - M5Stack AtomS3U     : GPIO 41 (SW)
//   - LILYGO T-Dongle-S3  : GPIO 0 (BOOT)
#ifndef IH_BUTTON_PIN
#define IH_BUTTON_PIN 0
#endif

// Optional LCD Backlight pin to force OFF on boot for stealth operation (-1 = none)
//   - LILYGO T-Dongle-S3  : GPIO 38 (active-LOW MOSFET -> HIGH = OFF)
#ifndef IH_LCD_BL_PIN
#define IH_LCD_BL_PIN -1
#endif

#ifndef IH_LCD_BL_OFF_LEVEL
#define IH_LCD_BL_OFF_LEVEL 1
#endif

#ifndef IH_BTN_PAIR_HOLD_MS
#define IH_BTN_PAIR_HOLD_MS 3000UL
#endif

#ifndef IH_BTN_RESET_HOLD_MS
#define IH_BTN_RESET_HOLD_MS 10000UL
#endif

// Enable unidirectional IN-Only Vendor HID channel (Report ID 6, 64B IN, Output=0, Feature=0)
// alongside Boot Keyboard for optional high-speed binary transfer (driverless hidusb.sys, read-only).
#ifndef IH_ENABLE_VENDOR_HID
#define IH_ENABLE_VENDOR_HID 1
#endif

// ---------------------------------------------------------------------------
// Typing Engine Defaults
// ---------------------------------------------------------------------------
#ifndef IH_QUEUE_CAPACITY
#define IH_QUEUE_CAPACITY 1024
#endif

// 64KB internal SRAM ring buffer for autonomous ultra-fast pure-ASCII batch spooling
#ifndef IH_BURST_BUFFER_SIZE
#define IH_BURST_BUFFER_SIZE 65536
#endif

#ifndef IH_DEFAULT_BURST_PRESS_MS
#define IH_DEFAULT_BURST_PRESS_MS 6
#endif

#ifndef IH_DEFAULT_BURST_GAP_MS
#define IH_DEFAULT_BURST_GAP_MS 8
#endif

#ifndef IH_DEFAULT_BURST_ENTER_GAP_MS
#define IH_DEFAULT_BURST_ENTER_GAP_MS 50
#endif

// Full modifier settle time (ms) applied ONLY when Held-Shift transitions (0<->Shift)
#ifndef IH_BURST_MOD_SETTLE_MS
#define IH_BURST_MOD_SETTLE_MS 8
#endif

#ifndef IH_DEFAULT_PRESS_MS
#define IH_DEFAULT_PRESS_MS 12
#endif

#ifndef IH_DEFAULT_GAP_MS
#define IH_DEFAULT_GAP_MS 15
#endif

#ifndef IH_MODIFIER_LEAD_MS
#define IH_MODIFIER_LEAD_MS 8
#endif

#ifndef IH_MODIFIER_TRAIL_MS
#define IH_MODIFIER_TRAIL_MS 5
#endif

#ifndef IH_MAX_SINGLE_DELAY_MS
#define IH_MAX_SINGLE_DELAY_MS 5000
#endif

// ---------------------------------------------------------------------------
// Debug Logging Macro
// ---------------------------------------------------------------------------
#ifndef IH_DEBUG
#define IH_DEBUG 0
#endif

#if IH_DEBUG
#include <Arduino.h>
#include <USBCDC.h>
extern USBCDC IHSerial;
// Only write CDC logs when a host terminal is actively attached (prevents TinyUSB stall on Windows)
#define IH_LOGF(fmt, ...)                                   \
    do {                                                    \
        if (IHSerial && IHSerial.availableForWrite() > 0) { \
            IHSerial.printf("[IH] " fmt "\n", ##__VA_ARGS__); \
        }                                                   \
    } while (0)
#else
#define IH_LOGF(fmt, ...) ((void)0)
#endif
