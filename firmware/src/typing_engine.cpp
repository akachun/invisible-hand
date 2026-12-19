#include "typing_engine.h"
#include "ascii_keymap.h"
#include "config.h"

#include <Arduino.h>
#include <stdlib.h>

namespace ih {

static constexpr uint32_t NOTIFY_ABORT_BIT = 0x01;
static constexpr uint32_t NOTIFY_WORK_BIT  = 0x02;

void TypingEngine::begin(HidKeyboard* keyboard, StatusCallback onStatusChanged) {
    keyboard_ = keyboard;
    onStatusChanged_ = onStatusChanged;
    defaultPressMs_  = IH_DEFAULT_PRESS_MS;
    defaultGapMs_    = IH_DEFAULT_GAP_MS;
    burstPressMs_    = IH_DEFAULT_BURST_PRESS_MS;
    burstGapMs_      = IH_DEFAULT_BURST_GAP_MS;
    burstEnterGapMs_ = IH_DEFAULT_BURST_ENTER_GAP_MS;

    burstBuf_ = static_cast<uint8_t*>(malloc(IH_BURST_BUFFER_SIZE));
    if (burstBuf_) {
        burstCap_ = IH_BURST_BUFFER_SIZE;
        IH_LOGF("Allocated %u-byte ASCII burst spool buffer", static_cast<unsigned>(burstCap_));
    } else {
        burstCap_ = 0;
        IH_LOGF("WARN: Failed to allocate ASCII burst spool buffer");
    }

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
    if (ok) {
        if (taskHandle_) {
            xTaskNotify(taskHandle_, NOTIFY_WORK_BIT, eSetBits);
        }
        if (onStatusChanged_) {
            onStatusChanged_();
        }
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

size_t TypingEngine::enqueueAsciiBurst(const uint8_t* data, size_t len) {
    if (!burstBuf_ || burstCap_ == 0 || !data || len == 0) return 0;

    size_t written = 0;
    portENTER_CRITICAL(&burstMux_);
    for (size_t i = 0; i < len; ++i) {
        if (burstCount_ >= burstCap_) break;
        burstBuf_[burstHead_] = data[i];
        burstHead_ = (burstHead_ + 1) % burstCap_;
        ++burstCount_;
        ++written;
    }
    portEXIT_CRITICAL(&burstMux_);

    if (written > 0) {
        if (taskHandle_) {
            xTaskNotify(taskHandle_, NOTIFY_WORK_BIT, eSetBits);
        }
        if (onStatusChanged_) {
            onStatusChanged_();
        }
    }
    return written;
}

bool TypingEngine::popBurstByte(uint8_t* out) {
    bool ok = false;
    portENTER_CRITICAL(&burstMux_);
    if (burstCount_ > 0) {
        *out = burstBuf_[burstTail_];
        burstTail_ = (burstTail_ + 1) % burstCap_;
        --burstCount_;
        ok = true;
    }
    portEXIT_CRITICAL(&burstMux_);
    return ok;
}

size_t TypingEngine::popBurstChunk(uint8_t* out, size_t maxLen) {
    if (!out || maxLen == 0) return 0;
    size_t taken = 0;
    portENTER_CRITICAL(&burstMux_);
    while (taken < maxLen && burstCount_ > 0) {
        out[taken++] = burstBuf_[burstTail_];
        burstTail_ = (burstTail_ + 1) % burstCap_;
        --burstCount_;
    }
    portEXIT_CRITICAL(&burstMux_);
    return taken;
}

void TypingEngine::startRawHid(uint32_t totalBytes) {
    if (totalBytes == 0) return;
    portENTER_CRITICAL(&burstMux_);
    burstHead_  = 0;
    burstTail_  = 0;
    burstCount_ = 0;
    portEXIT_CRITICAL(&burstMux_);

    rawHidExpected_  = totalBytes;
    rawHidSent_      = 0;
    rawHidSeq_       = 0;
    rawHidPeerReady_ = false;
    rawHidStartMs_   = millis();
    rawHidActive_    = true;

    if (taskHandle_) {
        xTaskNotify(taskHandle_, NOTIFY_WORK_BIT, eSetBits);
    }
    IH_LOGF("Raw Vendor HID armed: expected=%lu bytes", static_cast<unsigned long>(totalBytes));
    if (onStatusChanged_) onStatusChanged_();
}

void TypingEngine::stopRawHid() {
    rawHidActive_    = false;
    rawHidPeerReady_ = false;
    rawHidExpected_  = 0;
    rawHidSent_      = 0;
    rawHidSeq_       = 0;

    portENTER_CRITICAL(&burstMux_);
    burstHead_  = 0;
    burstTail_  = 0;
    burstCount_ = 0;
    portEXIT_CRITICAL(&burstMux_);

    if (onStatusChanged_) onStatusChanged_();
}

void TypingEngine::notifyVendorPeerReady() {
    if (!rawHidActive_) return;
    rawHidPeerReady_ = true;
    rawHidStartMs_   = millis();
    if (taskHandle_) {
        xTaskNotify(taskHandle_, NOTIFY_WORK_BIT, eSetBits);
    }
}

void TypingEngine::abort() {
    abortRequested_  = true;
    rawHidActive_    = false;
    rawHidPeerReady_ = false;
    rawHidExpected_  = 0;
    rawHidSent_      = 0;

    portENTER_CRITICAL(&burstMux_);
    burstHead_  = 0;
    burstTail_  = 0;
    burstCount_ = 0;
    portEXIT_CRITICAL(&burstMux_);

    if (queue_) {
        xQueueReset(queue_);
        HidAction rel = {};
        rel.op = OP_RELEASE_ALL;
        xQueueSendToFront(queue_, &rel, 0);
    }
    if (taskHandle_) {
        xTaskNotify(taskHandle_, NOTIFY_ABORT_BIT | NOTIFY_WORK_BIT, eSetBits);
    }
    IH_LOGF("Typing ABORTED, queue & burst spool cleared");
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

void TypingEngine::setBurstTimings(uint8_t pressMs, uint8_t gapMs, uint8_t enterGapMs, uint8_t flags) {
    if (pressMs > 50) pressMs = 50;
    if (gapMs > 50) gapMs = 50;
    if (enterGapMs < 5) enterGapMs = 5;
    burstPressMs_    = pressMs;
    burstGapMs_      = gapMs;
    burstEnterGapMs_ = enterGapMs;
    burstRollover_   = (flags & BURST_FLAG_ROLLOVER) != 0;
    IH_LOGF("Burst timings updated: press=%ums, gap=%ums, enter=%ums, rollover=%d",
            pressMs, gapMs, enterGapMs, burstRollover_ ? 1 : 0);
}

uint16_t TypingEngine::getQueueUsed() const {
    if (!queue_) return 0;
    return static_cast<uint16_t>(uxQueueMessagesWaiting(queue_));
}

uint16_t TypingEngine::getQueueFree() const {
    if (!queue_) return 0;
    return static_cast<uint16_t>(uxQueueSpacesAvailable(queue_));
}

uint16_t TypingEngine::getBurstUsed() const {
    portENTER_CRITICAL(&burstMux_);
    size_t used = burstCount_;
    portEXIT_CRITICAL(&burstMux_);
    return (used > 65535) ? 65535 : static_cast<uint16_t>(used);
}

uint16_t TypingEngine::getBurstFree() const {
    portENTER_CRITICAL(&burstMux_);
    size_t freeBytes = (burstCap_ >= burstCount_) ? (burstCap_ - burstCount_) : 0;
    portEXIT_CRITICAL(&burstMux_);
    return (freeBytes > 65535) ? 65535 : static_cast<uint16_t>(freeBytes);
}

bool TypingEngine::isBusy() const {
    return busy_ || rawHidActive_ || getQueueUsed() > 0 || getBurstUsed() > 0;
}

void TypingEngine::workerTaskEntry(void* arg) {
    static_cast<TypingEngine*>(arg)->workerLoop();
}

void TypingEngine::workerLoop() {
    HidAction action = {};
    uint8_t burstCh = 0;
    uint16_t opsSinceNotify = 0;
    uint16_t burstSinceNotify = 0;

    while (true) {
        // Priority 1: Drain structured HID actions first (e.g. ENSURE_CAPS, IME switch)
        if (xQueueReceive(queue_, &action, 0) == pdTRUE) {
            if (heldBurstMod_ != 0 || heldBurstUsage_ != 0) {
                keyboard_->releaseAll();
                heldBurstMod_   = 0;
                heldBurstUsage_ = 0;
            }
            if (abortRequested_) {
                abortRequested_ = false;
                xTaskNotifyWait(0, NOTIFY_ABORT_BIT, nullptr, 0);
                keyboard_->releaseAll();
                busy_ = false;
                if (onStatusChanged_) onStatusChanged_();
                continue;
            }

            busy_ = true;
            executeAction(action);
            if (rawHidActive_) {
                rawHidStartMs_ = millis(); // Keep Raw HID timeout fresh while Stage 1 is still typing!
            }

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
            if (uxQueueMessagesWaiting(queue_) == 0 && getBurstUsed() == 0) {
                keyboard_->releaseAll();
                busy_ = false;
                opsSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
            } else if (opsSinceNotify >= 16) {
                opsSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
            }
            continue;
        }

        // Priority 2A: High-speed Vendor HID Binary Stream (10-30 KB/s, unlimited file size!)
        if (rawHidActive_) {
            busy_ = true;
            processRawHidStream();
            continue;
        }

        // Priority 2B: Drain ultra-fast 64KB ASCII burst spool autonomously
        if (popBurstByte(&burstCh)) {
            if (abortRequested_) {
                abortRequested_ = false;
                xTaskNotifyWait(0, NOTIFY_ABORT_BIT, nullptr, 0);
                keyboard_->releaseAll();
                heldBurstMod_   = 0;
                heldBurstUsage_ = 0;
                busy_ = false;
                burstSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
                continue;
            }

            busy_ = true;
            executeBurstByte(burstCh);

            if (abortRequested_) {
                abortRequested_ = false;
                xTaskNotifyWait(0, NOTIFY_ABORT_BIT, nullptr, 0);
                keyboard_->releaseAll();
                heldBurstMod_   = 0;
                heldBurstUsage_ = 0;
                busy_ = false;
                burstSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
                continue;
            }

            ++burstSinceNotify;
            if (uxQueueMessagesWaiting(queue_) == 0 && getBurstUsed() == 0) {
                keyboard_->releaseAll();
                heldBurstMod_   = 0;
                heldBurstUsage_ = 0;
                busy_ = false;
                burstSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
            } else if (burstSinceNotify >= 128) {
                burstSinceNotify = 0;
                if (onStatusChanged_) onStatusChanged_();
            }
            continue;
        }

        // Nothing pending: sleep cleanly until work or abort arrives
        if (busy_ || heldBurstMod_ != 0 || heldBurstUsage_ != 0) {
            keyboard_->releaseAll();
            heldBurstMod_   = 0;
            heldBurstUsage_ = 0;
            busy_ = false;
            if (onStatusChanged_) onStatusChanged_();
        }
        uint32_t notified = 0;
        xTaskNotifyWait(0, NOTIFY_ABORT_BIT | NOTIFY_WORK_BIT, &notified, pdMS_TO_TICKS(100));
        if (notified & NOTIFY_ABORT_BIT) {
            abortRequested_ = false;
            keyboard_->releaseAll();
            heldBurstMod_   = 0;
            heldBurstUsage_ = 0;
        }
    }
}

bool TypingEngine::interruptibleDelay(uint32_t ms) {
    if (ms == 0) return !abortRequested_;
    const TickType_t startTick  = xTaskGetTickCount();
    const TickType_t totalTicks = pdMS_TO_TICKS(ms);

    while (!abortRequested_) {
        TickType_t elapsed = xTaskGetTickCount() - startTick;
        if (elapsed >= totalTicks) {
            return true;
        }
        TickType_t remaining = totalTicks - elapsed;
        uint32_t notified = 0;
        BaseType_t gotNotify = xTaskNotifyWait(
            0,
            NOTIFY_ABORT_BIT | NOTIFY_WORK_BIT,
            &notified,
            remaining
        );
        if (gotNotify == pdTRUE && (notified & NOTIFY_ABORT_BIT)) {
            return false;
        }
        // Woken by NOTIFY_WORK_BIT (new BLE packet arrived) -> keep waiting remaining ticks!
    }
    return false;
}

void TypingEngine::processRawHidStream() {
    if (!keyboard_ || !keyboard_->isVendorHidEnabled()) {
        stopRawHid();
        return;
    }

    if (abortRequested_) {
        abortRequested_ = false;
        xTaskNotifyWait(0, NOTIFY_ABORT_BIT, nullptr, 0);
        stopRawHid();
        busy_ = false;
        return;
    }

    // Safety timeout: auto-exit if PC never sends "IHGO" or stalls for 45 seconds
    if (millis() - rawHidStartMs_ > 45000UL) {
        IH_LOGF("WARN: Raw Vendor HID timed out after 45s (sent=%lu/%lu)",
                static_cast<unsigned long>(rawHidSent_),
                static_cast<unsigned long>(rawHidExpected_));
        stopRawHid();
        busy_ = false;
        return;
    }

    // Step 1: Wait until PC PowerShell script opens Vendor HID and sends "IHGO"
    if (!rawHidPeerReady_) {
        uint32_t notified = 0;
        xTaskNotifyWait(0, NOTIFY_ABORT_BIT | NOTIFY_WORK_BIT, &notified, pdMS_TO_TICKS(50));
        if (notified & NOTIFY_ABORT_BIT) {
            abortRequested_ = false;
            stopRawHid();
            busy_ = false;
        }
        return;
    }

    // Step 2: Check if all expected bytes have been streamed -> send EOF report & finish!
    if (rawHidSent_ >= rawHidExpected_) {
        uint8_t eofPkt[63] = {};
        eofPkt[0] = 'I';
        eofPkt[1] = 'H';
        eofPkt[2] = 0x02; // EOF
        eofPkt[3] = static_cast<uint8_t>(rawHidExpected_ & 0xFF);
        eofPkt[4] = static_cast<uint8_t>((rawHidExpected_ >> 8) & 0xFF);
        eofPkt[5] = static_cast<uint8_t>((rawHidExpected_ >> 16) & 0xFF);
        eofPkt[6] = static_cast<uint8_t>((rawHidExpected_ >> 24) & 0xFF);
        keyboard_->sendVendorReport(eofPkt);
        IH_LOGF("Raw Vendor HID COMPLETE: %lu bytes in %u packets",
                static_cast<unsigned long>(rawHidSent_),
                static_cast<unsigned>(rawHidSeq_));
        stopRawHid();
        busy_ = false;
        return;
    }

    // Step 3: Coalesce up to 57 bytes per USB HID packet (wait briefly for BLE to fill a full packet)
    uint32_t remaining = rawHidExpected_ - rawHidSent_;
    size_t want = (remaining < 57) ? static_cast<size_t>(remaining) : 57;
    if (getBurstUsed() < want) {
        uint32_t notified = 0;
        xTaskNotifyWait(0, NOTIFY_ABORT_BIT | NOTIFY_WORK_BIT, &notified, pdMS_TO_TICKS(15));
        if (notified & NOTIFY_ABORT_BIT) {
            abortRequested_ = false;
            stopRawHid();
            busy_ = false;
            return;
        }
    }

    uint8_t pkt[63] = {};
    size_t taken = popBurstChunk(&pkt[6], want);
    if (taken == 0) {
        return;
    }

    pkt[0] = 'I';
    pkt[1] = 'H';
    pkt[2] = 0x01; // DATA
    pkt[3] = static_cast<uint8_t>(rawHidSeq_ & 0xFF);
    pkt[4] = static_cast<uint8_t>((rawHidSeq_ >> 8) & 0xFF);
    pkt[5] = static_cast<uint8_t>(taken);

    if (!keyboard_->sendVendorReport(pkt)) {
        IH_LOGF("WARN: sendVendorReport failed at seq=%u", static_cast<unsigned>(rawHidSeq_));
        stopRawHid();
        busy_ = false;
        return;
    }

    rawHidSent_ += static_cast<uint32_t>(taken);
    ++rawHidSeq_;
    rawHidStartMs_ = millis();

    // Refresh BLE burstFree frequently so phone can stream unlimited file sizes continuously!
    if ((rawHidSeq_ & 0x0F) == 0 || rawHidSent_ >= rawHidExpected_) {
        if (onStatusChanged_) onStatusChanged_();
    }
}

void TypingEngine::executeBurstByte(uint8_t ch) {
    if (!keyboard_) return;
    AsciiKey key = asciiToHid(ch);
    if (key.usage == 0 && key.mod == 0) {
        return;
    }

    const bool isEnter = (ch == '\n');

    // Held-Shift state machine:
    // - Keeps Shift held down across consecutive shifted chars (fast, zero redundant toggles)
    // - Applies a full 8ms settle ONLY when Shift transitions (0->Shift or Shift->0)
    //   so Windows NEVER bleeds Shift into adjacent digits/quotes ('2'->'@', '\''->'"').
    if (key.mod != heldBurstMod_) {
        if (heldBurstMod_ != 0 || heldBurstUsage_ != 0) {
            keyboard_->releaseAll();
            heldBurstMod_   = 0;
            heldBurstUsage_ = 0;
            if (!interruptibleDelay(IH_BURST_MOD_SETTLE_MS)) return;
        }
        if (key.mod != 0) {
            keyboard_->sendRaw(key.mod, 0);
            heldBurstMod_ = key.mod;
            if (!interruptibleDelay(IH_BURST_MOD_SETTLE_MS)) {
                keyboard_->releaseAll();
                heldBurstMod_   = 0;
                heldBurstUsage_ = 0;
                return;
            }
        }
    }

    if (burstRollover_ && !isEnter) {
        // 1-Key Rollover Pipelining (Zero-Overlap Direct Handoff):
        // - For repeated identical keys (e.g. "aa"), release first + wait gapMs.
        // - For distinct consecutive keys (~97.7% in Base44), directly send [mod, newUsage]:
        //   USB HID host atomically processes prev-UP + new-DOWN in ONE 1ms frame (2x faster!).
        if (heldBurstUsage_ == key.usage) {
            keyboard_->sendRaw(heldBurstMod_, 0);
            heldBurstUsage_ = 0;
            if (burstGapMs_ > 0 && !interruptibleDelay(burstGapMs_)) {
                keyboard_->releaseAll();
                heldBurstMod_   = 0;
                heldBurstUsage_ = 0;
                return;
            }
        }

        keyboard_->sendRaw(heldBurstMod_, key.usage);
        heldBurstUsage_ = key.usage;
        if (burstPressMs_ > 0 && !interruptibleDelay(burstPressMs_)) {
            keyboard_->releaseAll();
            heldBurstMod_   = 0;
            heldBurstUsage_ = 0;
            return;
        }
        return;
    }

    // Standard mode (or Enter key): release any previously held rolled-over key first
    if (heldBurstUsage_ != 0) {
        keyboard_->sendRaw(heldBurstMod_, 0);
        heldBurstUsage_ = 0;
        if (burstGapMs_ > 0 && !interruptibleDelay(burstGapMs_)) {
            keyboard_->releaseAll();
            heldBurstMod_   = 0;
            heldBurstUsage_ = 0;
            return;
        }
    }

    // Press key with modifier already settled
    keyboard_->sendRaw(heldBurstMod_, key.usage);
    if (burstPressMs_ > 0 && !interruptibleDelay(burstPressMs_)) {
        keyboard_->releaseAll();
        heldBurstMod_   = 0;
        heldBurstUsage_ = 0;
        return;
    }

    // Release ONLY the character key while preserving heldBurstMod_ for the next character
    keyboard_->sendRaw(heldBurstMod_, 0);

    uint8_t gap = isEnter ? burstEnterGapMs_ : burstGapMs_;
    if (gap > 0 && !interruptibleDelay(gap)) {
        keyboard_->releaseAll();
        heldBurstMod_   = 0;
        heldBurstUsage_ = 0;
    }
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
