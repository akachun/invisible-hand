#pragma once

#include <stdint.h>
#include <functional>
#include <esp_event.h>

namespace ih {

class HidKeyboard {
public:
    using StateCallback = std::function<void()>;
    using VendorReadyCallback = std::function<void()>;

    void begin(StateCallback onStateChanged);
    void setVendorReadyCallback(VendorReadyCallback cb);

    // Send raw USB HID keyboard report (supports ANY modifier mask and ANY 8-bit usage ID,
    // including Korean LANG1 0x90, LANG2 0x91, CapsLock 0x39, etc.)
    void sendRaw(uint8_t modifiers, uint8_t usageId);
    void releaseAll();

    // High-speed 63-byte Vendor HID Input Report (Report ID 6, 64B total on USB)
    bool isVendorHidEnabled() const;
    bool sendVendorReport(const uint8_t payload[63]);

    bool isUsbMounted() const;
    uint8_t getLedState() const;
    bool isCapsLockOn() const;

    // Trigger reboot into ESP32-S3 USB ROM Download Mode for reflashing release builds
    static void enterBootloader();

private:
    static void usbEventCallback(void* arg, esp_event_base_t event_base, int32_t event_id, void* event_data);
    static void ledEventCallback(void* arg, esp_event_base_t event_base, int32_t event_id, void* event_data);
    static void vendorOutputCallback(void* arg, esp_event_base_t event_base, int32_t event_id, void* event_data);

    StateCallback onStateChanged_;
    VendorReadyCallback onVendorReady_;
    volatile bool usbMounted_ = false;
    volatile uint8_t ledState_ = 0;
};

} // namespace ih
