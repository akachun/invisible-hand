import 'package:flutter_test/flutter_test.dart';
import 'package:invisible_hand/ble/dongle_controller.dart';
import 'package:invisible_hand/main.dart';

void main() {
  testWidgets('InvisibleHandApp renders primary controls', (tester) async {
    final controller = DongleController();
    await tester.pumpWidget(InvisibleHandApp(controller: controller));

    expect(find.text('Invisible Hand'), findsOneWidget);
    expect(find.text('클립보드 즉시 전송'), findsOneWidget);
    expect(find.text('동글 스캔'), findsOneWidget);
  });
}
