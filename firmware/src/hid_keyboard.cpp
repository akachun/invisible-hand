#include "hid_keyboard.h"
#include "config.h"
#include "protocol.h"

#include <Arduino.h>
#include <USB.h>
#include <USBHIDKeyboard.h>
#if IH_ENABLE_VENDOR_HID
#include <USBHIDVendor.h>
#endif
#include <tusb.h>
#include <esp_system.h>
#include <soc/rtc_cntl_reg.h>
#include <soc/soc.h>

namespace ih {

namespace {
USBHIDKeyboard g_usbKeyboard;
#if IH_ENABLE_VENDOR_HID
USBHIDVendor g_usbVendor(63, false);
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
    g_usbVendor.onEvent(ARDUINO_USB_HID_VENDOR_OUTPUT_EVENT, vendorOutputCallback);
    g_usbVendor.begin();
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
            if (g_usbVendor.write(payload, 63) == 63) {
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
    uint8_t leds = data->leds;
    if (g_instance->ledState_ != leds) {
        g_instance->ledState_ = leds;
        IH_LOGF("PC Keyboard LEDs updated: 0x%02X (CapsLock=%d)", leds, (leds & LED_BIT_CAPSLOCK) ? 1 : 0);
        if (g_instance->onStateChanged_) g_instance->onStateChanged_();
    }
}

void HidKeyboard::vendorOutputCallback(void* /*arg*/, esp_event_base_t event_base, int32_t event_id, void* event_data) {
#if IH_ENABLE_VENDOR_HID
    if (event_base != ARDUINO_USB_HID_VENDOR_EVENTS ||
        event_id != ARDUINO_USB_HID_VENDOR_OUTPUT_EVENT ||
        !g_instance || !event_data) {
        return;
    }

    auto* data = static_cast<arduino_usb_hid_vendor_event_data_t*>(event_data);
    // Drain internal USBHIDVendor rx_queue so it never overflows
    while (g_usbVendor.available() > 0) {
        g_usbVendor.read();
    }

    // Check magic handshake: "IHGO"
    if (data->len >= 4 &&
        data->buffer[0] == 'I' &&
        data->buffer[1] == 'H' &&
        data->buffer[2] == 'G' &&
        data->buffer[3] == 'O') {
        IH_LOGF("Vendor HID handshake 'IHGO' received from PC");
        if (g_instance->onVendorReady_) {
            g_instance->onVendorReady_();
        }
    }
#else
    (void)event_base;
    (void)event_id;
    (void)event_data;
#endif
}

} // namespace ih
