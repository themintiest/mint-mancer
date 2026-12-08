import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/main.dart';

void main() {
  testWidgets('App starts and shows its name', (tester) async {
    await tester.pumpWidget(const MintMancerApp());

    expect(find.text('MintMancer'), findsOneWidget);
  });
}
