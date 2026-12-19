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
}
