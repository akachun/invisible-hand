#include "config.h"
#include "hid_keyboard.h"
#include "typing_engine.h"
#include "ble_service.h"

#include <Arduino.h>

#if IH_DEBUG
USBCDC IHSerial;
#endif

namespace {

ih::HidKeyboard  g_keyboard;
ih::TypingEngine g_engine;
ih::BleService   g_ble;

// BOOT button state machine (GPIO 0, active LOW)
bool     g_btnWasPressed = false;
uint32_t g_btnPressedAt  = 0;
bool     g_pairTriggered = false;

void handleButton() {
    bool pressed = (digitalRead(IH_BUTTON_PIN) == LOW);
    uint32_t now = millis();

    if (pressed && !g_btnWasPressed) {
        g_btnWasPressed = true;
        g_btnPressedAt  = now;
        g_pairTriggered = false;
    } else if (pressed && g_btnWasPressed) {
        uint32_t heldMs = now - g_btnPressedAt;
        if (heldMs >= IH_BTN_RESET_HOLD_MS) {
            IH_LOGF("BOOT held 10s -> Factory resetting BLE bonds");
            g_ble.clearAllBonds();
        } else if (!g_pairTriggered && heldMs >= IH_BTN_PAIR_HOLD_MS) {
            g_pairTriggered = true;
            IH_LOGF("BOOT held 3s -> Opening BLE pairing window");
            g_ble.openPairingWindow(IH_PAIRING_WINDOW_MS);
        }
    } else if (!pressed && g_btnWasPressed) {
        uint32_t heldMs = now - g_btnPressedAt;
        g_btnWasPressed = false;
        if (heldMs >= 40 && heldMs < 1000) {
            // Short tap -> Emergency Stop
            IH_LOGF("BOOT short press -> Emergency typing abort");
            g_engine.abort();
        }
    }
}

} // namespace

void setup() {
#if IH_LCD_BL_PIN >= 0
    // Keep onboard LCD backlight cleanly OFF in stealth dongle mode
    pinMode(IH_LCD_BL_PIN, OUTPUT);
    digitalWrite(IH_LCD_BL_PIN, IH_LCD_BL_OFF_LEVEL);
#endif

    pinMode(IH_BUTTON_PIN, INPUT_PULLUP);

    g_keyboard.begin([]() {
        g_ble.markStatusDirty();
    });

#if IH_DEBUG
    // Brief non-blocking wait so USB CDC debug logs are visible when attached
    uint32_t start = millis();
    while (!IHSerial && (millis() - start < 1500)) {
        delay(10);
    }
    IH_LOGF("=== Invisible Hand Booting (DEV: HID + CDC) ===");
#endif

    g_engine.begin(&g_keyboard, []() {
        g_ble.markStatusDirty();
    });

    g_keyboard.setVendorReadyCallback([]() {
        g_engine.notifyVendorPeerReady();
    });

    g_ble.begin(&g_keyboard, &g_engine);
}

void loop() {
    handleButton();
    g_ble.loop();
    delay(10);
}
