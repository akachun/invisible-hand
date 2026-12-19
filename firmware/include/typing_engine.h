#pragma once

#include "protocol.h"
#include "hid_keyboard.h"

#include <freertos/FreeRTOS.h>
#include <freertos/queue.h>
#include <freertos/task.h>
#include <functional>

namespace ih {

class TypingEngine {
public:
    using StatusCallback = std::function<void()>;

    void begin(HidKeyboard* keyboard, StatusCallback onStatusChanged);

    bool enqueue(const HidAction& action);
    size_t enqueueAsciiText(const uint8_t* data, size_t len);

    // Push pure ASCII bytes into the 64KB autonomous ultra-fast burst spool buffer
    size_t enqueueAsciiBurst(const uint8_t* data, size_t len);

    // Immediately abort current typing, clear BOTH queue & burst spool, and release all keys
    void abort();

    void setDefaultDelays(uint16_t pressMs, uint16_t gapMs);
    void setBurstTimings(uint8_t pressMs, uint8_t gapMs, uint8_t enterGapMs, uint8_t flags = 0);

    uint16_t getDefaultPressMs() const { return defaultPressMs_; }
    uint16_t getDefaultGapMs() const { return defaultGapMs_; }

    uint16_t getQueueUsed() const;
    uint16_t getQueueFree() const;
    uint16_t getBurstUsed() const;
    uint16_t getBurstFree() const;
    bool isBusy() const;

private:
    static void workerTaskEntry(void* arg);
    void workerLoop();
    void executeAction(const HidAction& action);
    void executeBurstByte(uint8_t ch);
    bool popBurstByte(uint8_t* out);
    bool interruptibleDelay(uint32_t ms);

    HidKeyboard* keyboard_ = nullptr;
    StatusCallback onStatusChanged_;
    QueueHandle_t queue_ = nullptr;
    TaskHandle_t taskHandle_ = nullptr;

    // 64KB circular spool buffer in ESP32-S3 SRAM
    uint8_t* burstBuf_ = nullptr;
    size_t burstCap_ = 0;
    volatile size_t burstHead_ = 0;
    volatile size_t burstTail_ = 0;
    volatile size_t burstCount_ = 0;
    mutable portMUX_TYPE burstMux_ = portMUX_INITIALIZER_UNLOCKED;

    volatile bool busy_ = false;
    volatile bool abortRequested_ = false;
    volatile uint16_t defaultPressMs_ = 12;
    volatile uint16_t defaultGapMs_ = 15;
    volatile uint8_t burstPressMs_ = 6;
    volatile uint8_t burstGapMs_ = 8;
    volatile uint8_t burstEnterGapMs_ = 50;
    volatile bool    burstRollover_ = false;
    uint8_t heldBurstMod_ = 0;
    uint8_t heldBurstUsage_ = 0;
};

} // namespace ih
