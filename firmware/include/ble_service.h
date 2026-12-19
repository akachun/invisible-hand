#pragma once

#include "hid_keyboard.h"
#include "typing_engine.h"

#include <stdint.h>

class NimBLEServer;
class NimBLECharacteristic;

namespace ih {

class BleService {
public:
    void begin(HidKeyboard* keyboard, TypingEngine* engine);
    void loop();

    void markStatusDirty();
    void openPairingWindow(uint32_t durationMs);
    void clearAllBonds();

    bool isConnected() const { return connected_; }
    bool isPairingWindowActive() const;

    // Internal callbacks invoked from NimBLE handlers
    void handleConnect(uint16_t connHandle);
    void handleDisconnect();
    void handleAuthComplete(uint16_t connHandle, bool encrypted, bool authenticated, const uint8_t* peerAddr, uint8_t peerAddrType);
    void handleHidCmdWrite(const uint8_t* data, size_t len);
    void handleTextTxWrite(const uint8_t* data, size_t len);
    void handleAsciiBurstWrite(const uint8_t* data, size_t len);
    void handleControlWrite(const uint8_t* data, size_t len);

private:
    StatusPacket buildStatusPacket() const;
    void pushStatusIfNeeded(bool force);

    HidKeyboard* keyboard_ = nullptr;
    TypingEngine* engine_ = nullptr;
    NimBLEServer* server_ = nullptr;
    NimBLECharacteristic* statusChar_ = nullptr;

    volatile bool connected_ = false;
    volatile bool authenticated_ = false;
    volatile bool statusDirty_ = false;
    volatile bool forceStatusNotify_ = false;

    uint32_t pairingWindowUntilMs_ = 0;
    uint32_t lastStatusNotifyMs_ = 0;
    size_t bondsBeforeConnect_ = 0;
};

} // namespace ih
