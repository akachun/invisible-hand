import 'package:flutter_test/flutter_test.dart';
import 'package:invisible_hand/protocol/hangul_encoder.dart';
import 'package:invisible_hand/protocol/hid_protocol.dart';

void main() {
  group('HangulHidEncoder.decomposeHangulRune', () {
    test('decomposes basic syllables accurately', () {
      expect(HangulHidEncoder.decomposeHangulRune('한'.runes.first), 'gks');
      expect(HangulHidEncoder.decomposeHangulRune('글'.runes.first), 'rmf');
      expect(HangulHidEncoder.decomposeHangulRune('안'.runes.first), 'dks');
      expect(HangulHidEncoder.decomposeHangulRune('녕'.runes.first), 'sud');
    });

    test('decomposes double consonants, compound vowels, and double jongseong',
        () {
      // 까 = ㄲ(R) + ㅏ(k)
      expect(HangulHidEncoder.decomposeHangulRune('까'.runes.first), 'Rk');
      // 꿻 = ㄲ(R) + ㅞ(np) + ㄼ(fq)
      expect(HangulHidEncoder.decomposeHangulRune('꿻'.runes.first), 'Rnpfq');
      // 꿹 = ㄲ(R) + ㅞ(np) + ㄺ(fr)
      expect(HangulHidEncoder.decomposeHangulRune('꿹'.runes.first), 'Rnpfr');
      // 닭 = ㄷ(e) + ㅏ(k) + ㄺ(fr)
      expect(HangulHidEncoder.decomposeHangulRune('닭'.runes.first), 'ekfr');
      // 없 = ㅇ(d) + ㅓ(j) + ㅄ(qt)
      expect(HangulHidEncoder.decomposeHangulRune('없'.runes.first), 'djqt');
      // 의 = ㅇ(d) + ㅢ(ml)
      expect(HangulHidEncoder.decomposeHangulRune('의'.runes.first), 'dml');
      // 왜 = ㅇ(d) + ㅙ(ho)
      expect(HangulHidEncoder.decomposeHangulRune('왜'.runes.first), 'dho');
    });

    test('decomposes standalone compatibility jamo', () {
      expect(HangulHidEncoder.decomposeHangulRune('ㅋ'.runes.first), 'z');
      expect(HangulHidEncoder.decomposeHangulRune('ㅎ'.runes.first), 'g');
      expect(HangulHidEncoder.decomposeHangulRune('ㅠ'.runes.first), 'b');
      expect(HangulHidEncoder.decomposeHangulRune('ㄲ'.runes.first), 'R');
    });
  });

  group('HangulHidEncoder.encodeText', () {
    test('switches IME only when transitioning between Korean and Latin', () {
      // "안녕 123! Hi" starting in English, restoreInitialIme = true
      final res = HangulHidEncoder.encodeText(
        '안녕 123! Hi',
        initialIme: ImeMode.english,
        imeSwitchKey: ImeSwitchKey.winRightAlt,
        pressMs: 12,
        gapMs: 15,
        imeGapMs: 80,
        enterGapMs: 40,
        restoreInitialIme: true,
      );

      // Count IME switch ops (OP_TAP_KEY_EX with Right Alt mod=0x40, usage=0x00)
      final imeSwitches = res.ops.where((op) =>
          op.bytes[0] == IhProtocol.opTapKeyEx &&
          op.bytes[1] == IhProtocol.modRightAlt &&
          op.bytes[2] == 0x00);

      // Expect exactly 2 switches: EN->KO before '안', KO->EN before 'H'
      // Spaces, digits '123', and '!' must NOT trigger IME switches.
      expect(imeSwitches.length, 2);
      expect(res.finalIme, ImeMode.english);
      expect(res.skippedChars, 0);
    });

    test('restores initial IME after pure Korean when restoreInitialIme=true',
        () {
      final res = HangulHidEncoder.encodeText(
        '한글',
        initialIme: ImeMode.english,
        imeSwitchKey: ImeSwitchKey.macCapsLock,
        pressMs: 12,
        gapMs: 15,
        imeGapMs: 90,
        enterGapMs: 40,
        restoreInitialIme: true,
      );

      // First op: switch EN->KO (CapsLock 0x39), last op: switch KO->EN
      expect(res.ops.first.bytes[0], IhProtocol.opTapKeyEx);
      expect(res.ops.first.bytes[2], IhProtocol.keyCapsLock);
      expect(res.ops.last.bytes[0], IhProtocol.opTapKeyEx);
      expect(res.ops.last.bytes[2], IhProtocol.keyCapsLock);
      expect(res.finalIme, ImeMode.english);
    });

    test('prepends OP_ENSURE_CAPS when ensureCapsOff=true', () {
      final res = HangulHidEncoder.encodeText(
        'Ab',
        initialIme: ImeMode.english,
        imeSwitchKey: ImeSwitchKey.winRightAlt,
        pressMs: 12,
        gapMs: 15,
        imeGapMs: 80,
        enterGapMs: 40,
        ensureCapsOff: true,
      );

      expect(res.ops.first.bytes, [IhProtocol.opEnsureCaps, 0]);
    });

    test('switches to English before backtick and backslash after Korean', () {
      // "터미널의 `agy`" must switch KO->EN BEFORE '`' so Windows doesn't type '₩'
      final res = HangulHidEncoder.encodeText(
        '터미널의 `agy`',
        initialIme: ImeMode.english,
        imeSwitchKey: ImeSwitchKey.winRightAlt,
        pressMs: 12,
        gapMs: 15,
        imeGapMs: 80,
        enterGapMs: 40,
      );

      final backtickIndex = res.ops.indexWhere(
        (op) => op.bytes[0] == IhProtocol.opTapKey && op.bytes[2] == 0x35,
      );
      expect(backtickIndex, greaterThan(1));
      // The op immediately before backtick must be the IME switch (Right Alt)
      expect(res.ops[backtickIndex - 1].bytes[0], IhProtocol.opTapKeyEx);
      expect(res.ops[backtickIndex - 1].bytes[1], IhProtocol.modRightAlt);
    });

    test('normalizes smart quotes and skips unsupported emojis gracefully', () {
      final res = HangulHidEncoder.encodeText(
        '“Hi”😀',
        initialIme: ImeMode.english,
        imeSwitchKey: ImeSwitchKey.winRightAlt,
        pressMs: 12,
        gapMs: 15,
        imeGapMs: 80,
        enterGapMs: 40,
      );

      expect(res.skippedChars, 1); // Only the emoji
      expect(res.ops.length, 4); // ", H, i, "
    });

    test('packs operations into BLE chunks within byte and op limits', () {
      final res = HangulHidEncoder.encodeText(
        'Hello World! 안녕하세요 테스트 문장입니다. 1234567890',
        initialIme: ImeMode.english,
        imeSwitchKey: ImeSwitchKey.winRightAlt,
        pressMs: 12,
        gapMs: 15,
        imeGapMs: 80,
        enterGapMs: 40,
      );

      final chunks = HangulHidEncoder.packIntoChunks(
        res.ops,
        maxPayloadBytes: 60,
        maxOpsPerChunk: 15,
      );

      var totalOps = 0;
      for (final c in chunks) {
        expect(c.payload.length, lessThanOrEqualTo(60));
        expect(c.opCount, lessThanOrEqualTo(15));
        totalOps += c.opCount;
      }
      expect(totalOps, res.ops.length);
    });
  });

  group('HangulHidEncoder.estimateDuration & formatDurationKo', () {
    test('estimates realistic typing duration including modifier stagger', () {
      // "Ab" -> 'A' (Shift + a: press+gap+13+1) + 'b' (press+gap+1)
      final res = HangulHidEncoder.encodeText(
        'Ab',
        initialIme: ImeMode.english,
        imeSwitchKey: ImeSwitchKey.winRightAlt,
        pressMs: 10,
        gapMs: 20,
        imeGapMs: 80,
        enterGapMs: 40,
      );

      // Op 1 ('A'): 10 + 20 + 13 + 1 = 44ms
      // Op 2 ('b'): 10 + 20 + 0 + 1 = 31ms
      expect(res.estimatedDuration.inMilliseconds, 75);
    });

    test('formats durations cleanly in Korean', () {
      expect(HangulHidEncoder.formatDurationKo(Duration.zero), '0초');
      expect(
        HangulHidEncoder.formatDurationKo(const Duration(milliseconds: 450)),
        '약 1초 미만',
      );
      expect(
        HangulHidEncoder.formatDurationKo(const Duration(seconds: 14)),
        '약 14초',
      );
      expect(
        HangulHidEncoder.formatDurationKo(const Duration(seconds: 60)),
        '약 1분',
      );
      expect(
        HangulHidEncoder.formatDurationKo(const Duration(seconds: 95)),
        '약 1분 35초',
      );
    });
  });

  group('DongleStatus.fromBytes', () {
    test('parses 8-byte status packet accurately', () {
      final status = DongleStatus.fromBytes([
        0x01, // version
        0x05, // usbMounted (0x01) | pairingActive (0x04)
        0x03, // numLock (0x01) | capsLock (0x02)
        0x00,
        0x10, 0x00, // queueUsed = 16
        0xF0, 0x01, // queueFree = 496
      ]);

      expect(status.version, 1);
      expect(status.usbMounted, isTrue);
      expect(status.queueBusy, isFalse);
      expect(status.pairingActive, isTrue);
      expect(status.numLock, isTrue);
      expect(status.capsLock, isTrue);
      expect(status.scrollLock, isFalse);
      expect(status.queueUsed, 16);
      expect(status.queueFree, 496);
    });
  });
}
