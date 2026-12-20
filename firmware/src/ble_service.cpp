#include "ble_service.h"
#include "config.h"
#include "protocol.h"

#include <Arduino.h>
#include <NimBLEDevice.h>

namespace ih {

namespace {

class ServerCallbacks : public NimBLEServerCallbacks {
public:
    explicit ServerCallbacks(BleService* owner) : owner_(owner) {}

    void onConnect(NimBLEServer* /*pServer*/, ble_gap_conn_desc* desc) override {
        // Do NOT call updateConnParams here — on Android (Samsung Galaxy),
        // simultaneous MTU + ConnParamUpdate + SMP createBond causes immediate disconnect.
        owner_->handleConnect(desc->conn_handle);
    }

    void onDisconnect(NimBLEServer* /*pServer*/, ble_gap_conn_desc* desc) override {
        IH_LOGF("BLE Disconnect handle=%u", desc ? desc->conn_handle : 0);
        owner_->handleDisconnect();
    }

    uint32_t onPassKeyRequest() override {
        IH_LOGF("BLE Passkey requested -> %06u", static_cast<unsigned>(IH_BLE_PASSKEY));
        return IH_BLE_PASSKEY;
    }

    void onAuthenticationComplete(ble_gap_conn_desc* desc) override {
        owner_->handleAuthComplete(
            desc->conn_handle,
            desc->sec_state.encrypted != 0,
            desc->sec_state.authenticated != 0,
            desc->peer_id_addr.val,
            desc->peer_id_addr.type
        );
    }

private:
    BleService* owner_;
};

class HidCmdCallbacks : public NimBLECharacteristicCallbacks {
public:
    explicit HidCmdCallbacks(BleService* owner) : owner_(owner) {}
    void onWrite(NimBLECharacteristic* pChar) override {
        std::string val = pChar->getValue();
        owner_->handleHidCmdWrite(reinterpret_cast<const uint8_t*>(val.data()), val.size());
    }
private:
    BleService* owner_;
};

class TextTxCallbacks : public NimBLECharacteristicCallbacks {
public:
    explicit TextTxCallbacks(BleService* owner) : owner_(owner) {}
    void onWrite(NimBLECharacteristic* pChar) override {
        std::string val = pChar->getValue();
        owner_->handleTextTxWrite(reinterpret_cast<const uint8_t*>(val.data()), val.size());
    }
private:
    BleService* owner_;
};

class AsciiBurstCallbacks : public NimBLECharacteristicCallbacks {
public:
    explicit AsciiBurstCallbacks(BleService* owner) : owner_(owner) {}
    void onWrite(NimBLECharacteristic* pChar) override {
        std::string val = pChar->getValue();
        owner_->handleAsciiBurstWrite(reinterpret_cast<const uint8_t*>(val.data()), val.size());
    }
private:
    BleService* owner_;
};

class ControlCallbacks : public NimBLECharacteristicCallbacks {
public:
    explicit ControlCallbacks(BleService* owner) : owner_(owner) {}
    void onWrite(NimBLECharacteristic* pChar) override {
        std::string val = pChar->getValue();
        owner_->handleControlWrite(reinterpret_cast<const uint8_t*>(val.data()), val.size());
    }
private:
    BleService* owner_;
};

} // namespace

void BleService::begin(HidKeyboard* keyboard, TypingEngine* engine) {
    keyboard_ = keyboard;
    engine_   = engine;

    NimBLEDevice::init(IH_BLE_DEVICE_NAME);
    NimBLEDevice::setPower(ESP_PWR_LVL_P9);
    // Max BLE 5.0 ATT MTU (517 -> up to 509-512B/write on Galaxy & iPhone, 2.1x faster!)
    NimBLEDevice::setMTU(517);

    // BLE Security: LE Secure Connections (LESC ECDH P-256) + Bonding (Just Works)
    // Screenless dongle best practice: 100% reliable on Samsung One UI & iOS without
    // static-passkey SMP mismatches, while enforcing encrypted-only GATT + physical BOOT pairing gate.
    NimBLEDevice::setSecurityAuth(true, false, true);
    NimBLEDevice::setSecurityIOCap(BLE_HS_IO_NO_INPUT_OUTPUT);

    // If no devices are bonded yet (first boot), automatically open pairing window
    if (NimBLEDevice::getNumBonds() == 0) {
        openPairingWindow(IH_FIRST_BOOT_PAIRING_MS);
    }

    server_ = NimBLEDevice::createServer();
    server_->setCallbacks(new ServerCallbacks(this));

    NimBLEService* service = server_->createService(UUID_SERVICE);

    constexpr uint32_t SEC_WRITE    = NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_ENC;
    constexpr uint32_t SEC_WRITE_NR = SEC_WRITE | NIMBLE_PROPERTY::WRITE_NR;
    constexpr uint32_t SEC_STATUS   = NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::READ_ENC | NIMBLE_PROPERTY::NOTIFY;

    NimBLECharacteristic* hidCmdChar = service->createCharacteristic(UUID_CHAR_HID_CMD, SEC_WRITE_NR);
    hidCmdChar->setCallbacks(new HidCmdCallbacks(this));

    NimBLECharacteristic* textTxChar = service->createCharacteristic(UUID_CHAR_TEXT_TX, SEC_WRITE);
    textTxChar->setCallbacks(new TextTxCallbacks(this));

    NimBLECharacteristic* ctrlChar = service->createCharacteristic(UUID_CHAR_CONTROL, SEC_WRITE);
    ctrlChar->setCallbacks(new ControlCallbacks(this));

    statusChar_ = service->createCharacteristic(UUID_CHAR_STATUS, SEC_STATUS);
    StatusPacket initStatus = buildStatusPacket();
    statusChar_->setValue(reinterpret_cast<const uint8_t*>(&initStatus), sizeof(initStatus));

    // Append new characteristics AFTER v1 characteristics so existing ATT handles never shift
    NimBLECharacteristic* asciiBurstChar = service->createCharacteristic(UUID_CHAR_ASCII_BURST, SEC_WRITE_NR);
    asciiBurstChar->setCallbacks(new AsciiBurstCallbacks(this));

    service->start();

    NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();

    // Primary Advertising Packet (<= 31 bytes):
    // Flags (3B) + Complete Name "InvisibleHand" (15B) + Appearance Keyboard 0x03C1 (4B) = 22B
    // Ensures Android/Galaxy Bluetooth settings & passive scanners immediately show the device name & icon.
    NimBLEAdvertisementData advData;
    advData.setFlags(BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP);
    advData.setName(IH_BLE_DEVICE_NAME);
    advData.setAppearance(0x03C1); // Generic Keyboard
    adv->setAdvertisementData(advData);

    // Scan Response Packet (<= 31 bytes):
    // 128-bit Custom Service UUID (18B)
    NimBLEAdvertisementData scanRespData;
    scanRespData.setCompleteServices(NimBLEUUID(UUID_SERVICE));
    adv->setScanResponseData(scanRespData);

    adv->setScanResponse(true);
    adv->start();

    IH_LOGF("BLE Ready: name=%s, bonds=%u, passkey=%06u",
            IH_BLE_DEVICE_NAME,
            static_cast<unsigned>(NimBLEDevice::getNumBonds()),
            static_cast<unsigned>(IH_BLE_PASSKEY));
}

void BleService::loop() {
    // Check pairing window expiry
    if (pairingWindowUntilMs_ != 0 && static_cast<int32_t>(millis() - pairingWindowUntilMs_) >= 0) {
        pairingWindowUntilMs_ = 0;
        IH_LOGF("BLE Pairing window closed");
        markStatusDirty();
    }

    pushStatusIfNeeded(forceStatusNotify_);
}

void BleService::markStatusDirty() {
    statusDirty_ = true;
}

void BleService::openPairingWindow(uint32_t durationMs) {
    uint32_t target = millis() + durationMs;
    if (target == 0) target = 1; // 0 means inactive
    pairingWindowUntilMs_ = target;
    IH_LOGF("BLE Pairing window OPEN for %lu ms (passkey=%06u)",
            static_cast<unsigned long>(durationMs),
            static_cast<unsigned>(IH_BLE_PASSKEY));
    markStatusDirty();
}

bool BleService::isPairingWindowActive() const {
    if (pairingWindowUntilMs_ == 0) return false;
    return static_cast<int32_t>(millis() - pairingWindowUntilMs_) < 0;
}

void BleService::clearAllBonds() {
    IH_LOGF("Clearing all BLE bonds (%u)...", static_cast<unsigned>(NimBLEDevice::getNumBonds()));
    NimBLEDevice::deleteAllBonds();
    delay(150);
    ESP.restart();
}

void BleService::handleConnect(uint16_t /*connHandle*/) {
    connected_ = true;
    authenticated_ = false;
    bondsBeforeConnect_ = NimBLEDevice::getNumBonds();
    IH_LOGF("BLE Client connected (existing bonds=%u)", static_cast<unsigned>(bondsBeforeConnect_));
}

void BleService::handleDisconnect() {
    connected_ = false;
    authenticated_ = false;
    IH_LOGF("BLE Client disconnected, restarting advertising");
    NimBLEDevice::startAdvertising();
}

void BleService::handleAuthComplete(
    uint16_t connHandle,
    bool encrypted,
    bool authenticated,
    const uint8_t* peerAddr,
    uint8_t peerAddrType
) {
    if (!encrypted) {
        IH_LOGF("BLE Auth FAILED (enc=%d, auth=%d) -> disconnecting", encrypted, authenticated);
        if (server_) server_->disconnect(connHandle);
        return;
    }

#if IH_REQUIRE_PAIRING_BUTTON
    size_t bondsNow = NimBLEDevice::getNumBonds();
    if (!isPairingWindowActive() && bondsBeforeConnect_ > 0 && bondsNow > bondsBeforeConnect_) {
        IH_LOGF("Unauthorized new bond outside pairing window -> deleting bond & disconnecting");
        uint8_t addrBytes[6];
        memcpy(addrBytes, peerAddr, sizeof(addrBytes));
        NimBLEAddress addr(addrBytes, peerAddrType);
        NimBLEDevice::deleteBond(addr);
        if (server_) server_->disconnect(connHandle);
        return;
    }
#else
    (void)peerAddr;
    (void)peerAddrType;
#endif

    authenticated_ = true;
    IH_LOGF("BLE Auth SUCCESS (total bonds=%u)", static_cast<unsigned>(NimBLEDevice::getNumBonds()));
    // Request ultra-low-latency connection interval (7.5-15ms) AFTER SMP pairing/auth completes
    // (15ms max complies with iOS CoreBluetooth guidelines while letting Android negotiate 7.5-11.25ms)
    if (server_) {
        server_->updateConnParams(connHandle, 6, 12, 0, 500);
    }
    forceStatusNotify_ = true;
}

void BleService::handleHidCmdWrite(const uint8_t* data, size_t len) {
    if (!authenticated_ || !engine_ || !data || len == 0) return;

    size_t i = 0;
    while (i < len) {
        uint8_t op = data[i++];
        HidAction act = {};
        act.op = op;

        switch (op) {
            case OP_TAP_KEY:
            case OP_KEY_DOWN:
                if (i + 2 > len) return;
                act.mod   = data[i++];
                act.usage = data[i++];
                engine_->enqueue(act);
                break;

            case OP_TAP_KEY_EX:
                if (i + 6 > len) return;
                act.mod      = data[i++];
                act.usage    = data[i++];
                act.press_ms = readU16LE(&data[i]); i += 2;
                act.gap_ms   = readU16LE(&data[i]); i += 2;
                engine_->enqueue(act);
                break;

            case OP_DELAY:
                if (i + 2 > len) return;
                act.press_ms = readU16LE(&data[i]); i += 2;
                engine_->enqueue(act);
                break;

            case OP_RELEASE_ALL:
                engine_->enqueue(act);
                break;

            case OP_ENSURE_CAPS:
                if (i + 1 > len) return;
                act.mod = data[i++];
                engine_->enqueue(act);
                break;

            default:
                IH_LOGF("Unknown HID_CMD opcode 0x%02X at offset %u", op, static_cast<unsigned>(i - 1));
                return;
        }
    }
}

void BleService::handleTextTxWrite(const uint8_t* data, size_t len) {
    if (!authenticated_ || !engine_ || !data || len == 0) return;
    size_t queued = engine_->enqueueAsciiText(data, len);
    IH_LOGF("TEXT_TX received %u bytes -> queued %u keys",
            static_cast<unsigned>(len),
            static_cast<unsigned>(queued));
}

void BleService::handleAsciiBurstWrite(const uint8_t* data, size_t len) {
    if (!authenticated_ || !engine_ || !data || len == 0) return;
    size_t queued = engine_->enqueueAsciiBurst(data, len);
    if (queued < len) {
        IH_LOGF("WARN: ASCII_BURST spool overflow (%u/%u written)",
                static_cast<unsigned>(queued),
                static_cast<unsigned>(len));
    }
}

void BleService::handleControlWrite(const uint8_t* data, size_t len) {
    if (!authenticated_ || !data || len == 0) return;

    uint8_t ctrl = data[0];
    switch (ctrl) {
        case CTRL_ABORT:
            if (engine_) engine_->abort();
            forceStatusNotify_ = true;
            break;

        case CTRL_SET_DELAY:
            if (len >= 5 && engine_) {
                uint16_t pressMs = readU16LE(&data[1]);
                uint16_t gapMs   = readU16LE(&data[3]);
                engine_->setDefaultDelays(pressMs, gapMs);
            }
            break;

        case CTRL_SET_BURST_TIMING:
            if (len >= 4 && engine_) {
                uint8_t flags = (len >= 5) ? data[4] : 0;
                engine_->setBurstTimings(data[1], data[2], data[3], flags);
            }
            break;

        case CTRL_START_RAW_HID:
            if (len >= 5 && engine_) {
                uint32_t totalBytes = readU32LE(&data[1]);
                engine_->startRawHid(totalBytes);
                forceStatusNotify_ = true;
            }
            break;

        case CTRL_STOP_RAW_HID:
            if (engine_) {
                engine_->stopRawHid();
                forceStatusNotify_ = true;
            }
            break;

        case CTRL_RELEASE_ALL:
            if (keyboard_) keyboard_->releaseAll();
            break;

        case CTRL_PING_STATUS:
            forceStatusNotify_ = true;
            break;

        case CTRL_REBOOT:
            IH_LOGF("CONTROL: Rebooting...");
            delay(100);
            ESP.restart();
            break;

        case CTRL_ENTER_BOOTLOADER:
            HidKeyboard::enterBootloader();
            break;

        default:
            IH_LOGF("Unknown CONTROL opcode 0x%02X", ctrl);
            break;
    }
}

StatusPacket BleService::buildStatusPacket() const {
    StatusPacket pkt = {};
    pkt.version = PROTOCOL_VERSION;
    pkt.flags = 0;
    if (keyboard_ && keyboard_->isUsbMounted())     pkt.flags |= STATUS_FLAG_USB_MOUNTED;
    if (engine_ && engine_->isBusy())               pkt.flags |= STATUS_FLAG_QUEUE_BUSY;
    if (isPairingWindowActive())                    pkt.flags |= STATUS_FLAG_PAIRING_ACTIVE;
    if (keyboard_ && keyboard_->isVendorHidEnabled()) pkt.flags |= STATUS_FLAG_VENDOR_HID;
    if (engine_ && engine_->isRawHidActive())       pkt.flags |= STATUS_FLAG_RAW_HID_ACTIVE;

    pkt.hid_leds   = keyboard_ ? keyboard_->getLedState() : 0;
    pkt.reserved   = 0;
    pkt.queue_used = engine_ ? engine_->getQueueUsed() : 0;
    pkt.queue_free = engine_ ? engine_->getQueueFree() : 0;
    pkt.burst_used = engine_ ? engine_->getBurstUsed() : 0;
    pkt.burst_free = engine_ ? engine_->getBurstFree() : 0;
    return pkt;
}

void BleService::pushStatusIfNeeded(bool force) {
    if (!statusChar_) return;
    if (!statusDirty_ && !force) return;

    uint32_t now = millis();
    uint32_t minGapMs = (engine_ && engine_->isRawHidActive()) ? 40 : 80;
    if (!force && (now - lastStatusNotifyMs_ < minGapMs)) {
        return;
    }

    statusDirty_ = false;
    forceStatusNotify_ = false;
    lastStatusNotifyMs_ = now;

    StatusPacket pkt = buildStatusPacket();
    statusChar_->setValue(reinterpret_cast<const uint8_t*>(&pkt), sizeof(pkt));

    if (connected_ && authenticated_) {
        statusChar_->notify();
    }
}

} // namespace ih
