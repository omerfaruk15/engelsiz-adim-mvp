import 'package:flutter_test/flutter_test.dart';
import 'package:engelsiz_adim_mobile/main.dart';

void main() {
  testWidgets('EngelsizAdimApp smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const EngelsizAdimApp());
    expect(find.text('Engelsiz Adım — 6. Gün İstemci'), findsOneWidget);
  });
}