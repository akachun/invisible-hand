import 'dart:typed_data';

/// BLE GATT UUIDs matching firmware/include/protocol.h
class IhProtocol {
  static const int version = 0x02;

  static const String deviceName = 'InvisibleHand';
  static const String serviceUuid = '7a5c0001-4b3e-4f1a-9c2d-8e7b6a5d4c3b';
  static const String charHidCmdUuid = '7a5c0002-4b3e-4f1a-9c2d-8e7b6a5d4c3b';
  static const String charTextTxUuid = '7a5c0003-4b3e-4f1a-9c2d-8e7b6a5d4c3b';
  static const String charControlUuid = '7a5c0004-4b3e-4f1a-9c2d-8e7b6a5d4c3b';
  static const String charStatusUuid = '7a5c0005-4b3e-4f1a-9c2d-8e7b6a5d4c3b';
  static const String charAsciiBurstUuid =
      '7a5c0006-4b3e-4f1a-9c2d-8e7b6a5d4c3b';

  // HID_CMD opcodes
  static const int opTapKey = 0x01;
  static const int opTapKeyEx = 0x02;
  static const int opDelay = 0x03;
  static const int opKeyDown = 0x04;
  static const int opReleaseAll = 0x05;
  static const int opEnsureCaps = 0x06;

  // CONTROL opcodes
  static const int ctrlAbort = 0x01;
  static const int ctrlSetDelay = 0x02;
  static const int ctrlReleaseAll = 0x03;
  static const int ctrlPingStatus = 0x04;
  static const int ctrlSetBurstTiming = 0x05;
  static const int ctrlStartRawHid = 0x06;
  static const int ctrlStopRawHid = 0x07;
  static const int ctrlReboot = 0xFE;
  static const int ctrlEnterBootloader = 0xFF;

  // Optional flags byte for CTRL_SET_BURST_TIMING (backwards-compatible with 4-byte clients)
  static const int burstFlagRollover = 0x01;

  // HID Modifier bitmasks
  static const int modLeftCtrl = 0x01;
  static const int modLeftShift = 0x02;
  static const int modLeftAlt = 0x04;
  static const int modLeftGui = 0x08;
  static const int modRightCtrl = 0x10;
  static const int modRightShift = 0x20;
  static const int modRightAlt = 0x40;
  static const int modRightGui = 0x80;

  // Common HID Usage IDs
  static const int keyEnter = 0x28;
  static const int keyEscape = 0x29;
  static const int keyBackspace = 0x2A;
  static const int keyTab = 0x2B;
  static const int keySpace = 0x2C;
  static const int keyCapsLock = 0x39;
  static const int keyHangul = 0x90;
  static const int keyHanja = 0x91;

  static Uint8List buildAbortControl() => Uint8List.fromList([ctrlAbort]);

  static Uint8List buildPingStatusControl() =>
      Uint8List.fromList([ctrlPingStatus]);

  static Uint8List buildSetDelayControl(int pressMs, int gapMs) {
    final p = pressMs.clamp(5, 200);
    final g = gapMs.clamp(5, 500);
    return Uint8List.fromList([
      ctrlSetDelay,
      p & 0xFF,
      (p >> 8) & 0xFF,
      g & 0xFF,
      (g >> 8) & 0xFF,
    ]);
  }

  static Uint8List buildSetBurstTimingControl(
    int pressMs,
    int gapMs,
    int enterGapMs, {
    bool rollover = false,
  }) {
    return Uint8List.fromList([
      ctrlSetBurstTiming,
      pressMs.clamp(0, 50),
      gapMs.clamp(0, 50),
      enterGapMs.clamp(5, 250),
      rollover ? burstFlagRollover : 0,
    ]);
  }

  static Uint8List buildStartRawHidControl(int totalBytes) {
    return Uint8List.fromList([
      ctrlStartRawHid,
      totalBytes & 0xFF,
      (totalBytes >> 8) & 0xFF,
      (totalBytes >> 16) & 0xFF,
      (totalBytes >> 24) & 0xFF,
    ]);
  }

  static Uint8List buildStopRawHidControl() =>
      Uint8List.fromList([ctrlStopRawHid]);

  static Uint8List buildEnterBootloaderControl() =>
      Uint8List.fromList([ctrlEnterBootloader]);
}

enum TargetOs {
  windows('Windows', ImeSwitchKey.winRightAlt),
  macos('macOS', ImeSwitchKey.macCapsLock);

  const TargetOs(this.label, this.defaultImeKey);
  final String label;
  final ImeSwitchKey defaultImeKey;
}

enum ImeSwitchKey {
  winRightAlt('Right Alt (Win 기본)', IhProtocol.modRightAlt, 0x00),
  winHangul('한/영 키 0x90 (106키)', 0x00, IhProtocol.keyHangul),
  macCapsLock('Caps Lock (macOS 기본)', 0x00, IhProtocol.keyCapsLock),
  ctrlSpace('Ctrl + Space', IhProtocol.modLeftCtrl, IhProtocol.keySpace),
  cmdSpace('Cmd/Win + Space', IhProtocol.modLeftGui, IhProtocol.keySpace);

  const ImeSwitchKey(this.label, this.modifier, this.usageId);
  final String label;
  final int modifier;
  final int usageId;
}

enum ImeMode {
  english('영문'),
  korean('한글');

  const ImeMode(this.label);
  final String label;
}

class TypingProfile {
  const TypingProfile({
    required this.name,
    required this.pressMs,
    required this.gapMs,
    required this.imeGapMs,
    required this.enterGapMs,
  });

  final String name;
  final int pressMs;
  final int gapMs;
  final int imeGapMs;
  final int enterGapMs;

  static const fast = TypingProfile(
    name: '빠름',
    pressMs: 10,
    gapMs: 12,
    imeGapMs: 75,
    enterGapMs: 35,
  );

  static const normal = TypingProfile(
    name: '보통',
    pressMs: 14,
    gapMs: 18,
    imeGapMs: 95,
    enterGapMs: 45,
  );

  static const safe = TypingProfile(
    name: '안전 (원격/VDI)',
    pressMs: 22,
    gapMs: 32,
    imeGapMs: 140,
    enterGapMs: 70,
  );

  static const List<TypingProfile> presets = [fast, normal, safe];
}

/// Decoded 8-byte (v1) or 12-byte (v2) STATUS payload from the ESP32-S3 dongle.
class DongleStatus {
  const DongleStatus({
    required this.version,
    required this.usbMounted,
    required this.queueBusy,
    required this.pairingActive,
    this.vendorHidEnabled = false,
    this.rawHidActive = false,
    required this.numLock,
    required this.capsLock,
    required this.scrollLock,
    required this.queueUsed,
    required this.queueFree,
    this.burstUsed = 0,
    this.burstFree = 65535,
  });

  factory DongleStatus.empty() => const DongleStatus(
        version: 0,
        usbMounted: false,
        queueBusy: false,
        pairingActive: false,
        vendorHidEnabled: false,
        rawHidActive: false,
        numLock: false,
        capsLock: false,
        scrollLock: false,
        queueUsed: 0,
        queueFree: 1024,
        burstUsed: 0,
        burstFree: 65535,
      );

  factory DongleStatus.fromBytes(List<int> bytes) {
    if (bytes.length < 8) return DongleStatus.empty();
    final flags = bytes[1];
    final leds = bytes[2];
    final used = bytes[4] | (bytes[5] << 8);
    final free = bytes[6] | (bytes[7] << 8);
    final burstUsed =
        bytes.length >= 12 ? (bytes[8] | (bytes[9] << 8)) : 0;
    final burstFree =
        bytes.length >= 12 ? (bytes[10] | (bytes[11] << 8)) : 0;
    return DongleStatus(
      version: bytes[0],
      usbMounted: (flags & 0x01) != 0,
      queueBusy: (flags & 0x02) != 0,
      pairingActive: (flags & 0x04) != 0,
      vendorHidEnabled: (flags & 0x08) != 0,
      rawHidActive: (flags & 0x10) != 0,
      numLock: (leds & 0x01) != 0,
      capsLock: (leds & 0x02) != 0,
      scrollLock: (leds & 0x04) != 0,
      queueUsed: used,
      queueFree: free,
      burstUsed: burstUsed,
      burstFree: burstFree,
    );
  }

  final int version;
  final bool usbMounted;
  final bool queueBusy;
  final bool pairingActive;
  final bool vendorHidEnabled;
  final bool rawHidActive;
  final bool numLock;
  final bool capsLock;
  final bool scrollLock;
  final int queueUsed;
  final int queueFree;
  final int burstUsed;
  final int burstFree;

  int get totalPendingKeys => queueUsed + burstUsed;
}
