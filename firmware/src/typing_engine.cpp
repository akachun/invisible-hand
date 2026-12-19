#include "typing_engine.h"
#include "ascii_keymap.h"
#include "config.h"

#include <Arduino.h>

namespace ih {

static constexpr uint32_t NOTIFY_ABORT_BIT = 0x01;

void TypingEngine::begin(HidKeyboard* keyboard, StatusCallback onStatusChanged) {
    keyboard_ = keyboard;
    onStatusChanged_ = onStatusChanged;
    defaultPressMs_ = IH_DEFAULT_PRESS_MS;
    defaultGapMs_   = IH_DEFAULT_GAP_MS;

    queue_ = xQueueCreate(IH_QUEUE_CAPACITY, sizeof(HidAction));
    xTaskCreatePinnedToCore(
        workerTaskEntry,
        "ih_typing",
        4096,
        this,
        2,
        &taskHandle_,
        1
    );
}

bool TypingEngine::enqueue(const HidAction& action) {
    if (!queue_) return false;
    bool ok = (xQueueSend(queue_, &action, 0) == pdTRUE);
    if (ok && onStatusChanged_) {
        onStatusChanged_();
    }
    return ok;
}

size_t TypingEngine::enqueueAsciiText(const uint8_t* data, size_t len) {
    size_t queued = 0;
    for (size_t i = 0; i < len; ++i) {
        AsciiKey key = asciiToHid(data[i]);
        if (key.usage == 0 && key.mod == 0) {
            continue;
        }
        HidAction act = {};
        if (data[i] == '\n') {
            act.op       = OP_TAP_KEY_EX;
            act.mod      = 0;
            act.usage    = key.usage;
            act.press_ms = defaultPressMs_;
            act.gap_ms   = (defaultGapMs_ < 40) ? 40 : defaultGapMs_;
        } else {
            act.op    = OP_TAP_KEY;
            act.mod   = key.mod;
            act.usage = key.usage;
        }
        if (!enqueue(act)) {
            break;
        }
        ++queued;
    }
    return queued;
}

void TypingEngine::abort() {
    abortRequested_ = true;
    if (queue_) {
        xQueueReset(queue_);
        HidAction rel = {};
        rel.op = OP_RELEASE_ALL;
        xQueueSendToFront(queue_, &rel, 0);
    }
    if (taskHandle_) {
        xTaskNotify(taskHandle_, NOTIFY_ABORT_BIT, eSetBits);
    }
    IH_LOGF("Typing ABORTED, queue cleared");
    if (onStatusChanged_) {
        onStatusChanged_();
    }
}

void TypingEngine::setDefaultDelays(uint16_t pressMs, uint16_t gapMs) {
    if (pressMs < 5) pressMs = 5;
    if (pressMs > 200) pressMs = 200;
    if (gapMs < 5) gapMs = 5;
    if (gapMs > 500) gapMs = 500;
    defaultPressMs_ = pressMs;
    defaultGapMs_   = gapMs;
    IH_LOGF("Default delays updated: press=%ums, gap=%ums", pressMs, gapMs);
}

uint16_t TypingEngine::getQueueUsed() const {
    if (!queue_) return 0;
    return static_cast<uint16_t>(uxQueueMessagesWaiting(queue_));
}

uint16_t TypingEngine::getQueueFree() const {
    if (!queue_) return 0;
    return static_cast<uint16_t>(uxQueueSpacesAvailable(queue_));
}

bool TypingEngine::isBusy() const {
    return busy_ || getQueueUsed() > 0;
}

void TypingEngine::workerTaskEntry(void* arg) {
    static_cast<TypingEngine*>(arg)->workerLoop();
}

void TypingEngine::workerLoop() {
    HidAction action = {};
    uint16_t opsSinceNotify = 0;

    while (true) {
        if (xQueueReceive(queue_, &action, portMAX_DELAY) == pdTRUE) {
            if (abortRequested_) {
                abortRequested_ = false;
                xTaskNotifyWait(0, NOTIFY_ABORT_BIT, nullptr, 0);
                keyboard_->releaseAll();
                continue;
            }

            busy_ = true;
            executeAction(action);

            if (abortRequested_) {
                abortRequested_ = false;
                xTaskNotifyWait(0, NOTIFY_ABORT_BIT, nullptr, 0);
                keyboard_->releaseAll();
                busy_ = false;
                opsSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
                continue;
            }

            ++opsSinceNotify;
            if (uxQueueMessagesWaiting(queue_) == 0) {
                // Redundant safety releaseAll when queue drains to guarantee zero stuck keys
                keyboard_->releaseAll();
                busy_ = false;
                opsSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
            } else if (opsSinceNotify >= 16) {
                opsSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
            }
        }
    }
}

bool TypingEngine::interruptibleDelay(uint32_t ms) {
    if (ms == 0) return !abortRequested_;
    uint32_t notified = 0;
    BaseType_t gotNotify = xTaskNotifyWait(
        0,
        NOTIFY_ABORT_BIT,
        &notified,
        pdMS_TO_TICKS(ms)
    );
    if (gotNotify == pdTRUE && (notified & NOTIFY_ABORT_BIT)) {
        return false;
    }
    return !abortRequested_;
}

void TypingEngine::executeAction(const HidAction& action) {
    if (!keyboard_) return;

    switch (action.op) {
        case OP_TAP_KEY:
        case OP_TAP_KEY_EX: {
            uint16_t pressMs = (action.op == OP_TAP_KEY_EX && action.press_ms > 0)
                                   ? action.press_ms
                                   : defaultPressMs_;
            uint16_t gapMs   = (action.op == OP_TAP_KEY_EX && action.gap_ms > 0)
                                   ? action.gap_ms
                                   : defaultGapMs_;

            if (action.mod != 0 && action.usage != 0) {
                // Stagger modifier press/release to eliminate Shift glitches
                // (critical for Korean double consonants ㄲ/ㄸ/ㅃ/ㅆ/ㅉ and RDP/macOS)
                keyboard_->sendRaw(action.mod, 0);
                if (!interruptibleDelay(IH_MODIFIER_LEAD_MS)) {
                    keyboard_->releaseAll();
                    return;
                }
                keyboard_->sendRaw(action.mod, action.usage);
                if (!interruptibleDelay(pressMs)) {
                    keyboard_->releaseAll();
                    return;
                }
                keyboard_->sendRaw(action.mod, 0);
                if (!interruptibleDelay(IH_MODIFIER_TRAIL_MS)) {
                    keyboard_->releaseAll();
                    return;
                }
                keyboard_->releaseAll();
            } else {
                // Pure key or pure modifier tap (e.g. Right Alt mod=0x40, usage=0x00)
                keyboard_->sendRaw(action.mod, action.usage);
                if (!interruptibleDelay(pressMs)) {
                    keyboard_->releaseAll();
                    return;
                }
                keyboard_->releaseAll();
            }

            interruptibleDelay(gapMs);
            break;
        }

        case OP_DELAY: {
            uint16_t ms = action.press_ms;
            if (ms > IH_MAX_SINGLE_DELAY_MS) ms = IH_MAX_SINGLE_DELAY_MS;
            interruptibleDelay(ms);
            break;
        }

        case OP_KEY_DOWN: {
            keyboard_->sendRaw(action.mod, action.usage);
            break;
        }

        case OP_RELEASE_ALL: {
            keyboard_->releaseAll();
            break;
        }

        case OP_ENSURE_CAPS: {
            bool wantCaps = (action.mod != 0);
            if (keyboard_->isCapsLockOn() != wantCaps) {
                keyboard_->sendRaw(0, HID_USAGE_CAPSLOCK);
                if (!interruptibleDelay(20)) {
                    keyboard_->releaseAll();
                    return;
                }
                keyboard_->releaseAll();
                interruptibleDelay(60);
            }
            break;
        }

        default:
            break;
    }
}

} // namespace ih
