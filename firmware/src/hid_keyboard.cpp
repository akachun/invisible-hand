#include "hid_keyboard.h"
#include "config.h"
#include "protocol.h"

#include <Arduino.h>
#include <USB.h>
#include <USBHID.h>
#include <USBHIDKeyboard.h>
#include <tusb.h>
#include <esp_system.h>
#include <soc/rtc_cntl_reg.h>
#include <soc/soc.h>
#include <string.h>

namespace ih {

namespace {
USBHIDKeyboard g_usbKeyboard;

#if IH_ENABLE_VENDOR_HID
// Least-Privilege Unidirectional (IN-Only) Vendor HID Top-Level Collection:
//   - Usage Page: 0xFF00 (Vendor Defined)
//   - InputReportByteLength:   64 bytes (Report ID 6 + 63B payload, Dongle -> PC)
//   - OutputReportByteLength:   0 bytes (NO PC -> Dongle 64B write path!)
//   - FeatureReportByteLength:  0 bytes (NO Feature report control path!)
// Windows hidusb.sys enforces read-only access at the kernel level (WriteFile/SetFeature rejected).
class VendorHidInOnly : public USBHIDDevice {
public:
    VendorHidInOnly() : hid_() {
        hid_.addDevice(this, sizeof(kReportDesc));
    }

    void begin() {
        hid_.begin();
    }

    bool sendReport(const uint8_t payload[63]) {
        return hid_.SendReport(HID_REPORT_ID_VENDOR, payload, 63);
    }

    uint16_t _onGetDescriptor(uint8_t* dst) override {
        memcpy(dst, kReportDesc, sizeof(kReportDesc));
        return sizeof(kReportDesc);
    }

private:
    USBHID hid_;
    static constexpr uint8_t kReportDesc[] = {
        HID_USAGE_PAGE_N(HID_USAGE_PAGE_VENDOR, 2),
        HID_USAGE(0x01),
        HID_COLLECTION(HID_COLLECTION_APPLICATION),
            HID_REPORT_ID(HID_REPORT_ID_VENDOR)
            HID_USAGE(0x02),
            HID_LOGICAL_MIN(0x00),
            HID_LOGICAL_MAX_N(0x00ff, 2),
            HID_REPORT_SIZE(8),
            HID_REPORT_COUNT(63),
            HID_INPUT(HID_DATA | HID_VARIABLE | HID_ABSOLUTE),
        HID_COLLECTION_END
    };
};

constexpr uint8_t VendorHidInOnly::kReportDesc[];
VendorHidInOnly g_usbVendorInOnly;
#endif
HidKeyboard* g_instance = nullptr;

// Wait until TinyUSB HID endpoint is ready (prevents silent report drops & stuck keys)
bool waitHidReady(uint32_t timeoutMs) {
    uint32_t start = millis();
    while (!tud_hid_n_ready(0)) {
        if (millis() - start >= timeoutMs) {
            return false;
        }
        vTaskDelay(pdMS_TO_TICKS(1));
    }
    return true;
}
} // namespace

void HidKeyboard::begin(StateCallback onStateChanged) {
    g_instance = this;
    onStateChanged_ = onStateChanged;

    USB.manufacturerName(IH_USB_MANUFACTURER);
    USB.productName(IH_USB_PRODUCT_NAME);

    USB.onEvent(usbEventCallback);
    g_usbKeyboard.onEvent(ARDUINO_USB_HID_KEYBOARD_LED_EVENT, ledEventCallback);

    g_usbKeyboard.begin();
#if IH_ENABLE_VENDOR_HID
    g_usbVendorInOnly.begin();
#endif
#if IH_DEBUG
    IHSerial.begin();
#endif
    USB.begin();
}

void HidKeyboard::setVendorReadyCallback(VendorReadyCallback cb) {
    onVendorReady_ = cb;
}

bool HidKeyboard::isVendorHidEnabled() const {
#if IH_ENABLE_VENDOR_HID
    return true;
#else
    return false;
#endif
}

bool HidKeyboard::sendVendorReport(const uint8_t payload[63]) {
#if IH_ENABLE_VENDOR_HID
    for (int attempt = 0; attempt < 8; ++attempt) {
        if (waitHidReady(150)) {
            if (g_usbVendorInOnly.sendReport(payload)) {
                return true;
            }
        }
        vTaskDelay(pdMS_TO_TICKS(2));
    }
    return false;
#else
    (void)payload;
    return false;
#endif
}

void HidKeyboard::sendRaw(uint8_t modifiers, uint8_t usageId) {
    if (!waitHidReady(150)) {
        IH_LOGF("WARN: HID endpoint not ready for sendRaw(0x%02X, 0x%02X)", modifiers, usageId);
        return;
    }
    KeyReport report = {};
    report.modifiers = modifiers;
    report.reserved  = 0;
    report.keys[0]   = usageId;
    g_usbKeyboard.sendReport(&report);
}

void HidKeyboard::releaseAll() {
    KeyReport report = {};
    // Retry aggressively so a key-up report is NEVER silently dropped (prevents stuck keys!)
    for (int attempt = 0; attempt < 5; ++attempt) {
        if (waitHidReady(150)) {
            g_usbKeyboard.sendReport(&report);
            return;
        }
        vTaskDelay(pdMS_TO_TICKS(10));
    }
    // Last-resort direct send
    g_usbKeyboard.sendReport(&report);
}

bool HidKeyboard::isUsbMounted() const {
    return usbMounted_ || static_cast<bool>(USB);
}

uint8_t HidKeyboard::getLedState() const {
    return ledState_;
}

bool HidKeyboard::isCapsLockOn() const {
    return (ledState_ & LED_BIT_CAPSLOCK) != 0;
}

void HidKeyboard::enterBootloader() {
    IH_LOGF("Rebooting into USB ROM Download Mode...");
    delay(100);
    REG_WRITE(RTC_CNTL_OPTION1_REG, RTC_CNTL_FORCE_DOWNLOAD_BOOT);
    esp_restart();
}

// Callback handlers using g_instance singleton above

void HidKeyboard::usbEventCallback(void* /*arg*/, esp_event_base_t event_base, int32_t event_id, void* /*event_data*/) {
    if (event_base != ARDUINO_USB_EVENTS || !g_instance) {
        return;
    }

    switch (event_id) {
        case ARDUINO_USB_STARTED_EVENT:
        case ARDUINO_USB_RESUME_EVENT:
            g_instance->usbMounted_ = true;
            IH_LOGF("USB HID Host Mounted/Resumed");
            if (g_instance->onStateChanged_) g_instance->onStateChanged_();
            break;
        case ARDUINO_USB_STOPPED_EVENT:
        case ARDUINO_USB_SUSPEND_EVENT:
            g_instance->usbMounted_ = false;
            IH_LOGF("USB HID Host Unmounted/Suspended");
            if (g_instance->onStateChanged_) g_instance->onStateChanged_();
            break;
        default:
            break;
    }
}

void HidKeyboard::ledEventCallback(void* /*arg*/, esp_event_base_t event_base, int32_t event_id, void* event_data) {
    if (event_base != ARDUINO_USB_HID_KEYBOARD_EVENTS ||
        event_id != ARDUINO_USB_HID_KEYBOARD_LED_EVENT ||
        !g_instance || !event_data) {
        return;
    }

    auto* data = static_cast<arduino_usb_hid_keyboard_event_data_t*>(event_data);
    uint8_t prev = g_instance->ledState_;
    uint8_t leds = data->leds;
    if (prev != leds) {
        g_instance->ledState_ = leds;
        IH_LOGF("PC Keyboard LEDs updated: 0x%02X (CapsLock=%d, ScrollLock=%d)",
                leds,
                (leds & LED_BIT_CAPSLOCK) ? 1 : 0,
                (leds & LED_BIT_SCROLLLOCK) ? 1 : 0);
#if IH_ENABLE_VENDOR_HID
        // Least-privilege IN-Only start handshake: PC toggles standard Keyboard ScrollLock
        // (1-bit LED edge) right after opening its GENERIC_READ Vendor HID handle.
        if (((prev ^ leds) & LED_BIT_SCROLLLOCK) != 0 && g_instance->onVendorReady_) {
            IH_LOGF("Vendor HID IN-Only ready signal (ScrollLock LED edge) received");
            g_instance->onVendorReady_();
        }
#endif
        if (g_instance->onStateChanged_) g_instance->onStateChanged_();
    }
}

} // namespace ih
