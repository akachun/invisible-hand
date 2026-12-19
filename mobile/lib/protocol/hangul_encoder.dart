import 'dart:typed_data';

import 'hid_protocol.dart';

/// A single HID operation encoded into its exact wire bytes.
class EncodedHidOp {
  const EncodedHidOp(this.bytes);

  final Uint8List bytes;

  factory EncodedHidOp.tapKey(int mod, int usage) => EncodedHidOp(
        Uint8List.fromList([IhProtocol.opTapKey, mod & 0xFF, usage & 0xFF]),
      );

  factory EncodedHidOp.tapKeyEx(
    int mod,
    int usage, {
    required int pressMs,
    required int gapMs,
  }) =>
      EncodedHidOp(
        Uint8List.fromList([
          IhProtocol.opTapKeyEx,
          mod & 0xFF,
          usage & 0xFF,
          pressMs & 0xFF,
          (pressMs >> 8) & 0xFF,
          gapMs & 0xFF,
          (gapMs >> 8) & 0xFF,
        ]),
      );

  factory EncodedHidOp.delay(int ms) {
    final clamped = ms.clamp(0, 5000);
    return EncodedHidOp(
      Uint8List.fromList([
        IhProtocol.opDelay,
        clamped & 0xFF,
        (clamped >> 8) & 0xFF,
      ]),
    );
  }

  factory EncodedHidOp.ensureCaps(bool on) => EncodedHidOp(
        Uint8List.fromList([IhProtocol.opEnsureCaps, on ? 1 : 0]),
      );
}

class EncodingResult {
  const EncodingResult({
    required this.ops,
    required this.finalIme,
    required this.skippedChars,
    required this.estimatedDuration,
  });

  final List<EncodedHidOp> ops;
  final ImeMode finalIme;
  final int skippedChars;
  final Duration estimatedDuration;
}

/// Converts arbitrary Unicode text (Korean Hangul + ASCII) into a stream of
/// USB HID keyboard operations using KS X 5002 2-bulsik layout.
class HangulHidEncoder {
  static const int _hangulBase = 0xAC00;
  static const int _hangulEnd = 0xD7A3;

  // 19 Choseong (initial consonants) -> 2-bulsik QWERTY keys
  static const List<String> _choseong = [
    'r', 'R', 's', 'e', 'E', 'f', 'a', 'q', 'Q', 't',
    'T', 'd', 'w', 'W', 'c', 'z', 'x', 'v', 'g',
  ];

  // 21 Jungseong (vowels, including compound vowels) -> 2-bulsik QWERTY keys
  static const List<String> _jungseong = [
    'k', 'o', 'i', 'O', 'j', 'p', 'u', 'P', 'h', 'hk',
    'ho', 'hl', 'y', 'n', 'nj', 'np', 'nl', 'b', 'm', 'ml',
    'l',
  ];

  // 28 Jongseong (final consonants, index 0 = none) -> 2-bulsik QWERTY keys
  static const List<String> _jongseong = [
    '', 'r', 'R', 'rt', 's', 'sw', 'sg', 'e', 'f', 'fr',
    'fa', 'fq', 'ft', 'fx', 'fv', 'fg', 'a', 'q', 'qt', 't',
    'T', 'd', 'w', 'c', 'z', 'x', 'v', 'g',
  ];

  // Hangul Compatibility Jamo (U+3131..U+3163): e.g. ㅋㅋㅋ, ㅎㅎ, ㅠㅠ, ㅇㅇ
  static const Map<int, String> _compatJamo = {
    0x3131: 'r',  // ㄱ
    0x3132: 'R',  // ㄲ
    0x3133: 'rt', // ㄳ
    0x3134: 's',  // ㄴ
    0x3135: 'sw', // ㄵ
    0x3136: 'sg', // ㄶ
    0x3137: 'e',  // ㄷ
    0x3138: 'E',  // ㄸ
    0x3139: 'f',  // ㄹ
    0x313A: 'fr', // ㄺ
    0x313B: 'fa', // ㄻ
    0x313C: 'fq', // ㄼ
    0x313D: 'ft', // ㄽ
    0x313E: 'fx', // ㄾ
    0x313F: 'fv', // ㄿ
    0x3140: 'fg', // ㅀ
    0x3141: 'a',  // ㅁ
    0x3142: 'q',  // ㅂ
    0x3143: 'Q',  // ㅃ
    0x3144: 'qt', // ㅄ
    0x3145: 't',  // ㅅ
    0x3146: 'T',  // ㅆ
    0x3147: 'd',  // ㅇ
    0x3148: 'w',  // ㅈ
    0x3149: 'W',  // ㅉ
    0x314A: 'c',  // ㅊ
    0x314B: 'z',  // ㅋ
    0x314C: 'x',  // ㅌ
    0x314D: 'v',  // ㅍ
    0x314E: 'g',  // ㅎ
    0x314F: 'k',  // ㅏ
    0x3150: 'o',  // ㅐ
    0x3151: 'i',  // ㅑ
    0x3152: 'O',  // ㅒ
    0x3153: 'j',  // ㅓ
    0x3154: 'p',  // ㅔ
    0x3155: 'u',  // ㅕ
    0x3156: 'P',  // ㅖ
    0x3157: 'h',  // ㅗ
    0x3158: 'hk', // ㅘ
    0x3159: 'ho', // ㅙ
    0x315A: 'hl', // ㅚ
    0x315B: 'y',  // ㅛ
    0x315C: 'n',  // ㅜ
    0x315D: 'nj', // ㅝ
    0x315E: 'np', // ㅞ
    0x315F: 'nl', // ㅟ
    0x3160: 'b',  // ㅠ
    0x3161: 'm',  // ㅡ
    0x3162: 'ml', // ㅢ
    0x3163: 'l',  // ㅣ
  };

  /// Decomposes a single Hangul rune into its 2-bulsik ASCII keystroke sequence,
  /// or returns null if the rune is not a Hangul syllable or compatibility jamo.
  static String? decomposeHangulRune(int rune) {
    if (rune >= _hangulBase && rune <= _hangulEnd) {
      final sIndex = rune - _hangulBase;
      final cho = sIndex ~/ (21 * 28);
      final jung = (sIndex % (21 * 28)) ~/ 28;
      final jong = sIndex % 28;
      return '${_choseong[cho]}${_jungseong[jung]}${_jongseong[jong]}';
    }
    return _compatJamo[rune];
  }

  /// Maps a US-QWERTY ASCII code unit to (modifier, usageId), or null if unsupported.
  static ({int mod, int usage})? asciiToHid(int code) {
    const shift = IhProtocol.modLeftShift;

    if (code >= 0x61 && code <= 0x7A) {
      // 'a'..'z'
      return (mod: 0, usage: 0x04 + (code - 0x61));
    }
    if (code >= 0x41 && code <= 0x5A) {
      // 'A'..'Z'
      return (mod: shift, usage: 0x04 + (code - 0x41));
    }
    if (code >= 0x31 && code <= 0x39) {
      // '1'..'9'
      return (mod: 0, usage: 0x1E + (code - 0x31));
    }

    return switch (code) {
      0x30 => (mod: 0, usage: 0x27), // '0'
      0x0A => (mod: 0, usage: IhProtocol.keyEnter), // '\n'
      0x09 => (mod: 0, usage: IhProtocol.keyTab), // '\t'
      0x08 => (mod: 0, usage: IhProtocol.keyBackspace), // '\b'
      0x20 => (mod: 0, usage: IhProtocol.keySpace), // ' '
      0x2D => (mod: 0, usage: 0x2D), // '-'
      0x3D => (mod: 0, usage: 0x2E), // '='
      0x5B => (mod: 0, usage: 0x2F), // '['
      0x5D => (mod: 0, usage: 0x30), // ']'
      0x5C => (mod: 0, usage: 0x31), // '\'
      0x3B => (mod: 0, usage: 0x33), // ';'
      0x27 => (mod: 0, usage: 0x34), // '\''
      0x60 => (mod: 0, usage: 0x35), // '`'
      0x2C => (mod: 0, usage: 0x36), // ','
      0x2E => (mod: 0, usage: 0x37), // '.'
      0x2F => (mod: 0, usage: 0x38), // '/'
      0x21 => (mod: shift, usage: 0x1E), // '!'
      0x40 => (mod: shift, usage: 0x1F), // '@'
      0x23 => (mod: shift, usage: 0x20), // '#'
      0x24 => (mod: shift, usage: 0x21), // '$'
      0x25 => (mod: shift, usage: 0x22), // '%'
      0x5E => (mod: shift, usage: 0x23), // '^'
      0x26 => (mod: shift, usage: 0x24), // '&'
      0x2A => (mod: shift, usage: 0x25), // '*'
      0x28 => (mod: shift, usage: 0x26), // '('
      0x29 => (mod: shift, usage: 0x27), // ')'
      0x5F => (mod: shift, usage: 0x2D), // '_'
      0x2B => (mod: shift, usage: 0x2E), // '+'
      0x7B => (mod: shift, usage: 0x2F), // '{'
      0x7D => (mod: shift, usage: 0x30), // '}'
      0x7C => (mod: shift, usage: 0x31), // '|'
      0x3A => (mod: shift, usage: 0x33), // ':'
      0x22 => (mod: shift, usage: 0x34), // '"'
      0x7E => (mod: shift, usage: 0x35), // '~'
      0x3C => (mod: shift, usage: 0x36), // '<'
      0x3E => (mod: shift, usage: 0x37), // '>'
      0x3F => (mod: shift, usage: 0x38), // '?'
      _ => null,
    };
  }

  /// Normalizes common smart punctuation (e.g., curly quotes from iOS/Korean apps)
  /// to standard ASCII equivalents so clipboard text doesn't lose quotes/dashes.
  static int _normalizeRune(int rune) {
    return switch (rune) {
      0x2018 || 0x2019 => 0x27, // ‘ ’ -> '
      0x201C || 0x201D => 0x22, // “ ” -> "
      0x2013 || 0x2014 => 0x2D, // – — -> -
      0x00A0 => 0x20, // NBSP -> space
      _ => rune,
    };
  }

  static bool _requiresEnglishIme(int rune) {
    // Latin letters + characters that Korean IME on Windows remaps (e.g. ` and \ -> ₩)
    return (rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A) ||
        rune == 0x60 || // '`' (backtick -> ₩ in Windows Korean IME)
        rune == 0x7E || // '~'
        rune == 0x5C;   // '\' (backslash -> ₩ in Windows Korean IME)
  }

  /// Encodes [text] into an ordered list of [EncodedHidOp]s ready to pack into
  /// BLE writes for `HID_CMD`.
  static EncodingResult encodeText(
    String text, {
    required ImeMode initialIme,
    required ImeSwitchKey imeSwitchKey,
    required int pressMs,
    required int gapMs,
    required int imeGapMs,
    required int enterGapMs,
    bool ensureCapsOff = false,
    bool restoreInitialIme = true,
  }) {
    final ops = <EncodedHidOp>[];
    var currentIme = initialIme;
    var skipped = 0;

    if (ensureCapsOff) {
      ops.add(EncodedHidOp.ensureCaps(false));
    }

    void switchImeTo(ImeMode target) {
      if (currentIme == target) return;
      ops.add(
        EncodedHidOp.tapKeyEx(
          imeSwitchKey.modifier,
          imeSwitchKey.usageId,
          pressMs: 20,
          gapMs: imeGapMs,
        ),
      );
      currentIme = target;
    }

    void emitAsciiKey(int code) {
      final hid = asciiToHid(code);
      if (hid == null) {
        skipped++;
        return;
      }
      if (code == 0x0A) {
        ops.add(
          EncodedHidOp.tapKeyEx(
            0,
            hid.usage,
            pressMs: pressMs,
            gapMs: enterGapMs,
          ),
        );
      } else {
        ops.add(EncodedHidOp.tapKey(hid.mod, hid.usage));
      }
    }

    for (final rawRune in text.runes) {
      if (rawRune == 0x0D) continue; // Skip CR in CRLF

      final rune = _normalizeRune(rawRune);
      final hangulKeys = decomposeHangulRune(rune);

      if (hangulKeys != null) {
        switchImeTo(ImeMode.korean);
        for (var i = 0; i < hangulKeys.length; i++) {
          emitAsciiKey(hangulKeys.codeUnitAt(i));
        }
      } else if (_requiresEnglishIme(rune)) {
        switchImeTo(ImeMode.english);
        emitAsciiKey(rune);
      } else if (rune <= 0x7F) {
        // Digits, spaces, newline, punctuation work in both English and Korean IME
        emitAsciiKey(rune);
      } else {
        skipped++;
      }
    }

    if (restoreInitialIme && currentIme != initialIme) {
      switchImeTo(initialIme);
    }

    final estimated = estimateDuration(
      ops,
      defaultPressMs: pressMs,
      defaultGapMs: gapMs,
    );

    return EncodingResult(
      ops: ops,
      finalIme: currentIme,
      skippedChars: skipped,
      estimatedDuration: estimated,
    );
  }

  /// Mirrors firmware/src/typing_engine.cpp timing constants (IH_MODIFIER_LEAD_MS=8, TRAIL_MS=5)
  /// to estimate total physical typing time on the PC.
  static Duration estimateDuration(
    List<EncodedHidOp> ops, {
    required int defaultPressMs,
    required int defaultGapMs,
  }) {
    const modStaggerMs = 13; // 8ms lead + 5ms trail
    const usbOverheadMs = 1; // ~1ms USB HID polling overhead per op
    var totalMs = 0;

    for (final op in ops) {
      final b = op.bytes;
      if (b.isEmpty) continue;
      switch (b[0]) {
        case IhProtocol.opTapKey:
          final mod = b[1];
          final usage = b[2];
          final stagger = (mod != 0 && usage != 0) ? modStaggerMs : 0;
          totalMs += defaultPressMs + defaultGapMs + stagger + usbOverheadMs;
        case IhProtocol.opTapKeyEx:
          final mod = b[1];
          final usage = b[2];
          final exPress = b[3] | (b[4] << 8);
          final exGap = b[5] | (b[6] << 8);
          final p = exPress > 0 ? exPress : defaultPressMs;
          final g = exGap > 0 ? exGap : defaultGapMs;
          final stagger = (mod != 0 && usage != 0) ? modStaggerMs : 0;
          totalMs += p + g + stagger + usbOverheadMs;
        case IhProtocol.opDelay:
          totalMs += b[1] | (b[2] << 8);
        case IhProtocol.opEnsureCaps:
          totalMs += 5;
        default:
          totalMs += usbOverheadMs;
      }
    }

    return Duration(milliseconds: totalMs);
  }

  /// Formats a duration concisely in Korean (e.g. "약 1초 미만", "약 14초", "약 1분 25초").
  static String formatDurationKo(Duration duration) {
    final ms = duration.inMilliseconds;
    if (ms <= 0) return '0초';
    if (ms < 1000) return '약 1초 미만';
    final totalSec = (ms / 1000).ceil();
    final mins = totalSec ~/ 60;
    final secs = totalSec % 60;
    if (mins == 0) return '약 $secs초';
    if (secs == 0) return '약 $mins분';
    return '약 $mins분 $secs초';
  }

  /// Packs [ops] into BLE write chunks respecting both [maxPayloadBytes] (MTU - 3)
  /// and [maxOpsPerChunk] (for smooth dongle queue flow control).
  static List<({Uint8List payload, int opCount})> packIntoChunks(
    List<EncodedHidOp> ops, {
    int maxPayloadBytes = 180,
    int maxOpsPerChunk = 40,
  }) {
    final chunks = <({Uint8List payload, int opCount})>[];
    final current = BytesBuilder(copy: false);
    var currentOps = 0;

    for (final op in ops) {
      if (currentOps > 0 &&
          (current.length + op.bytes.length > maxPayloadBytes ||
              currentOps >= maxOpsPerChunk)) {
        chunks.add((payload: current.takeBytes(), opCount: currentOps));
        currentOps = 0;
      }
      current.add(op.bytes);
      currentOps++;
    }

    if (currentOps > 0) {
      chunks.add((payload: current.takeBytes(), opCount: currentOps));
    }

    return chunks;
  }
}
