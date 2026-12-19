#pragma once

#include <stdint.h>

namespace ih {

// ---------------------------------------------------------------------------
// Protocol Version & BLE GATT UUIDs
// ---------------------------------------------------------------------------
constexpr uint8_t PROTOCOL_VERSION = 0x02;

constexpr const char* UUID_SERVICE         = "7a5c0001-4b3e-4f1a-9c2d-8e7b6a5d4c3b";
constexpr const char* UUID_CHAR_HID_CMD    = "7a5c0002-4b3e-4f1a-9c2d-8e7b6a5d4c3b";
constexpr const char* UUID_CHAR_TEXT_TX    = "7a5c0003-4b3e-4f1a-9c2d-8e7b6a5d4c3b";
constexpr const char* UUID_CHAR_CONTROL    = "7a5c0004-4b3e-4f1a-9c2d-8e7b6a5d4c3b";
constexpr const char* UUID_CHAR_STATUS     = "7a5c0005-4b3e-4f1a-9c2d-8e7b6a5d4c3b";
constexpr const char* UUID_CHAR_ASCII_BURST = "7a5c0006-4b3e-4f1a-9c2d-8e7b6a5d4c3b";

// ---------------------------------------------------------------------------
// HID_CMD Opcodes
// ---------------------------------------------------------------------------
enum HidOpcode : uint8_t {
    OP_TAP_KEY     = 0x01, // <mod:u8> <usage:u8>
    OP_TAP_KEY_EX  = 0x02, // <mod:u8> <usage:u8> <press_ms:u16_le> <gap_ms:u16_le>
    OP_DELAY       = 0x03, // <ms:u16_le>
    OP_KEY_DOWN    = 0x04, // <mod:u8> <usage:u8>
    OP_RELEASE_ALL = 0x05, // (no payload)
    OP_ENSURE_CAPS = 0x06, // <target:u8> (0 = off, 1 = on)
};

// ---------------------------------------------------------------------------
// CONTROL Opcodes (Immediate, out-of-band)
// ---------------------------------------------------------------------------
enum ControlOpcode : uint8_t {
    CTRL_ABORT            = 0x01,
    CTRL_SET_DELAY        = 0x02, // <press_ms:u16_le> <gap_ms:u16_le>
    CTRL_RELEASE_ALL      = 0x03,
    CTRL_PING_STATUS      = 0x04,
    CTRL_SET_BURST_TIMING = 0x05, // <press_ms:u8> <gap_ms:u8> <enter_gap_ms:u8> [flags:u8]
    CTRL_START_RAW_HID    = 0x06, // <total_bytes:u32_le> (routes burstBuf_ to Vendor HID binary stream)
    CTRL_STOP_RAW_HID     = 0x07, // exit Raw HID mode cleanly
    CTRL_REBOOT           = 0xFE,
    CTRL_ENTER_BOOTLOADER = 0xFF,
};

// Optional flags byte for CTRL_SET_BURST_TIMING (len >= 5; defaults to 0 for older clients)
constexpr uint8_t BURST_FLAG_ROLLOVER = 0x01; // 1-key rollover pipelining (half USB packets!)

// ---------------------------------------------------------------------------
// Status Flags & LED Bits
// ---------------------------------------------------------------------------
constexpr uint8_t STATUS_FLAG_USB_MOUNTED    = 0x01;
constexpr uint8_t STATUS_FLAG_QUEUE_BUSY     = 0x02;
constexpr uint8_t STATUS_FLAG_PAIRING_ACTIVE = 0x04;
constexpr uint8_t STATUS_FLAG_VENDOR_HID     = 0x08;
constexpr uint8_t STATUS_FLAG_RAW_HID_ACTIVE = 0x10;

constexpr uint8_t LED_BIT_NUMLOCK    = 0x01;
constexpr uint8_t LED_BIT_CAPSLOCK   = 0x02;
constexpr uint8_t LED_BIT_SCROLLLOCK = 0x04;
constexpr uint8_t LED_BIT_COMPOSE    = 0x08;
constexpr uint8_t LED_BIT_KANA       = 0x10;

// Common HID Usage IDs
constexpr uint8_t HID_USAGE_CAPSLOCK = 0x39;
constexpr uint8_t HID_USAGE_HANGUL   = 0x90;
constexpr uint8_t HID_USAGE_HANJA    = 0x91;

// ---------------------------------------------------------------------------
// Internal Action Struct (Queued in FreeRTOS)
// ---------------------------------------------------------------------------
struct HidAction {
    uint8_t  op;       // HidOpcode
    uint8_t  mod;      // HID modifier bitmask (or target for OP_ENSURE_CAPS)
    uint8_t  usage;    // HID Usage ID (0x00..0xFF)
    uint8_t  reserved;
    uint16_t press_ms; // Explicit press_ms (or delay_ms for OP_DELAY; 0 = use default)
    uint16_t gap_ms;   // Explicit gap_ms (0 = use default)
};

// ---------------------------------------------------------------------------
// 12-byte STATUS Notification Payload (v2, backwards-compatible with v1 8B)
// ---------------------------------------------------------------------------
struct __attribute__((packed)) StatusPacket {
    uint8_t  version;
    uint8_t  flags;
    uint8_t  hid_leds;
    uint8_t  reserved;
    uint16_t queue_used;
    uint16_t queue_free;
    uint16_t burst_used;
    uint16_t burst_free;
};

static_assert(sizeof(StatusPacket) == 12, "StatusPacket must be exactly 12 bytes");

inline uint16_t readU16LE(const uint8_t* p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

inline uint32_t readU32LE(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

} // namespace ih
