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

    // Immediately abort current typing, clear queue, and release all keys
    void abort();

    void setDefaultDelays(uint16_t pressMs, uint16_t gapMs);
    uint16_t getDefaultPressMs() const { return defaultPressMs_; }
    uint16_t getDefaultGapMs() const { return defaultGapMs_; }

    uint16_t getQueueUsed() const;
    uint16_t getQueueFree() const;
    bool isBusy() const;

private:
    static void workerTaskEntry(void* arg);
    void workerLoop();
    void executeAction(const HidAction& action);
    bool interruptibleDelay(uint32_t ms);

    HidKeyboard* keyboard_ = nullptr;
    StatusCallback onStatusChanged_;
    QueueHandle_t queue_ = nullptr;
    TaskHandle_t taskHandle_ = nullptr;

    volatile bool busy_ = false;
    volatile bool abortRequested_ = false;
    volatile uint16_t defaultPressMs_ = 12;
    volatile uint16_t defaultGapMs_ = 15;
};

} // namespace ih
