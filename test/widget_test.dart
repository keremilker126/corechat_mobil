import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('CoreChat theme smoke test', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: const Scaffold(body: Text('CoreChat')),
      ),
    );

    expect(find.text('CoreChat'), findsOneWidget);
  });
}
