import 'package:flutter_test/flutter_test.dart';
import 'package:invisible_hand/ble/dongle_controller.dart';
import 'package:invisible_hand/protocol/hid_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DongleController settings persistence', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('preserves independent settings per TargetOs across OS switches and app restarts',
        () async {
      final ctrl = DongleController();
      await ctrl.init();

      // Customize Windows profile
      await ctrl.setTargetOs(TargetOs.windows);
      await ctrl.setImeSwitchKey(ImeSwitchKey.winHangul);
      await ctrl.setInitialIme(ImeMode.korean);
      await ctrl.setEnsureCapsOff(false);
      await ctrl.setCustomDelays(pressMs: 19, gapMs: 27);

      // Switch to macOS and customize macOS profile
      await ctrl.setTargetOs(TargetOs.macos);
      expect(ctrl.imeSwitchKey, ImeSwitchKey.macCapsLock);
      await ctrl.setImeSwitchKey(ImeSwitchKey.ctrlSpace);
      await ctrl.setInitialIme(ImeMode.english);
      await ctrl.setEnsureCapsOff(true);

      // Switch back to Windows -> must restore customized Windows settings, NOT defaults!
      await ctrl.setTargetOs(TargetOs.windows);
      expect(ctrl.imeSwitchKey, ImeSwitchKey.winHangul);
      expect(ctrl.initialIme, ImeMode.korean);
      expect(ctrl.ensureCapsOff, isFalse);

      // Simulate full app restart with a fresh DongleController
      final restored = DongleController();
      await restored.init();
      expect(restored.targetOs, TargetOs.windows);
      expect(restored.imeSwitchKey, ImeSwitchKey.winHangul);
      expect(restored.initialIme, ImeMode.korean);
      expect(restored.ensureCapsOff, isFalse);
      expect(restored.pressMs, 19);
      expect(restored.gapMs, 27);

      // Switching to macOS on restored instance also remembers macOS customizations
      await restored.setTargetOs(TargetOs.macos);
      expect(restored.imeSwitchKey, ImeSwitchKey.ctrlSpace);
      expect(restored.initialIme, ImeMode.english);
      expect(restored.ensureCapsOff, isTrue);
    });

    test('persists dongle aliases across app restarts', () async {
      final ctrl = DongleController();
      await ctrl.init();

      await ctrl.setDongleAlias('1C:29:04:BE:BC:76', '회사 Windows 동글');
      expect(
        ctrl.displayNameForDongle('1C:29:04:BE:BC:76', 'InvisibleHand'),
        '회사 Windows 동글',
      );

      final restored = DongleController();
      await restored.init();
      expect(
        restored.displayNameForDongle('1C:29:04:BE:BC:76', 'InvisibleHand'),
        '회사 Windows 동글',
      );
      expect(
        restored.displayNameForDongle('AA:BB:CC:DD:EE:FF', 'InvisibleHand'),
        'InvisibleHand',
      );
    });
  });

  group('LiveThroughputTracker', () {
    test('measures real-time speed and produces accurate remaining ETA', () {
      final t0 = DateTime(2026, 12, 20, 12, 0, 0);
      final tracker = LiveThroughputTracker();
      tracker.start(200000, now: t0); // 200 KB total

      // 1 second elapsed -> 10 KB sent => 10,000 B/s
      tracker.recordSent(10000, now: t0.add(const Duration(seconds: 1)));
      expect(tracker.hasMeasurement, isTrue);
      expect(tracker.bytesPerSec, closeTo(10000.0, 1.0));
      // 190 KB unsent + 10 KB in dongle buffer = 200 KB / 10 KB/s = 20s
      expect(
        tracker.estimateRemaining(donglePendingBytes: 10000).inSeconds,
        20,
      );

      // Pause for 15s waiting for Stage-1 handshake, then resetWindow -> must NOT poison EMA
      tracker.resetWindow(now: t0.add(const Duration(seconds: 16)));
      tracker.recordSent(20000, now: t0.add(const Duration(seconds: 17)));
      expect(tracker.bytesPerSec, closeTo(10000.0, 1.0));
      // 180 KB remaining / 10 KB/s = 18s
      expect(tracker.estimateRemaining().inSeconds, 18);
    });

    test('formats speeds cleanly in B/s and KB/s', () {
      expect(LiveThroughputTracker.formatSpeed(0), '측정 중...');
      expect(LiveThroughputTracker.formatSpeed(680), '680 B/s');
      expect(LiveThroughputTracker.formatSpeed(12698), '12.4 KB/s');
    });
  });
}
