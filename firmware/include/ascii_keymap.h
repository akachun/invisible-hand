#pragma once

#include <stdint.h>

namespace ih {

struct AsciiKey {
    uint8_t mod;
    uint8_t usage;
};

// US-QWERTY ASCII (0x00..0x7F) -> USB HID (modifier, usage_id)
// Used for the convenience TEXT_TX characteristic (quick testing via nRF Connect).
inline AsciiKey asciiToHid(uint8_t ch) {
    constexpr uint8_t SHIFT = 0x02;

    if (ch >= 'a' && ch <= 'z') {
        return {0, static_cast<uint8_t>(0x04 + (ch - 'a'))};
    }
    if (ch >= 'A' && ch <= 'Z') {
        return {SHIFT, static_cast<uint8_t>(0x04 + (ch - 'A'))};
    }
    if (ch >= '1' && ch <= '9') {
        return {0, static_cast<uint8_t>(0x1E + (ch - '1'))};
    }

    switch (ch) {
        case '0':  return {0, 0x27};
        case '\n': return {0, 0x28}; // Enter
        case '\r': return {0, 0x00}; // Ignore CR (LF handles newline)
        case '\t': return {0, 0x2B}; // Tab
        case '\b': return {0, 0x2A}; // Backspace
        case ' ':  return {0, 0x2C}; // Space
        case '-':  return {0, 0x2D};
        case '=':  return {0, 0x2E};
        case '[':  return {0, 0x2F};
        case ']':  return {0, 0x30};
        case '\\': return {0, 0x31};
        case ';':  return {0, 0x33};
        case '\'': return {0, 0x34};
        case '`':  return {0, 0x35};
        case ',':  return {0, 0x36};
        case '.':  return {0, 0x37};
        case '/':  return {0, 0x38};

        case '!':  return {SHIFT, 0x1E};
        case '@':  return {SHIFT, 0x1F};
        case '#':  return {SHIFT, 0x20};
        case '$':  return {SHIFT, 0x21};
        case '%':  return {SHIFT, 0x22};
        case '^':  return {SHIFT, 0x23};
        case '&':  return {SHIFT, 0x24};
        case '*':  return {SHIFT, 0x25};
        case '(':  return {SHIFT, 0x26};
        case ')':  return {SHIFT, 0x27};
        case '_':  return {SHIFT, 0x2D};
        case '+':  return {SHIFT, 0x2E};
        case '{':  return {SHIFT, 0x2F};
        case '}':  return {SHIFT, 0x30};
        case '|':  return {SHIFT, 0x31};
        case ':':  return {SHIFT, 0x33};
        case '"':  return {SHIFT, 0x34};
        case '~':  return {SHIFT, 0x35};
        case '<':  return {SHIFT, 0x36};
        case '>':  return {SHIFT, 0x37};
        case '?':  return {SHIFT, 0x38};
        default:   return {0, 0x00};
    }
}

} // namespace ih
