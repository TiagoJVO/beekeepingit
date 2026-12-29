import 'dart:io';

import 'package:beekeepingit_client/core/widgets/email_text.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _pump(
  WidgetTester tester,
  String email, {
  required double width,
  double scale = 1,
}) => tester.pumpWidget(
  MaterialApp(
    theme: AppTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: EmailText(email)),
        ),
      ),
    ),
  ),
);

/// What each line says, from the top.
List<String> _lines(WidgetTester tester) {
  final lines = <double, String>{};
  for (final text in tester.widgetList<Text>(
    find.descendant(of: find.byType(EmailText), matching: find.byType(Text)),
  )) {
    final top = tester.getTopLeft(find.byWidget(text)).dy;
    lines[top] = (lines[top] ?? '') + text.data!;
  }
  return lines.values.toList();
}

/// An address breaks where a person would break it (FR-AX-1, D-18).
void main() {
  setUpAll(() async {
    final loader = FontLoader(AppTheme.bodyFontFamily)
      ..addFont(
        Future.value(
          ByteData.sublistView(
            File('fonts/Archivo/Archivo-Regular.ttf').readAsBytesSync(),
          ),
        ),
      );
    await loader.load();
  });

  testWidgets('one line when it fits', (tester) async {
    await _pump(tester, 'ana.silva@example.com', width: 300);
    expect(_lines(tester), ['ana.silva@example.com']);
  });

  testWidgets('breaks before the @ and the dots', (tester) async {
    await _pump(
      tester,
      'test.beekeeper@beekeepingit.local',
      width: 200,
      scale: 2,
    );
    expect(_lines(tester), ['test.beekeeper', '@beekeepingit', '.local']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a part wider than the line is still shown whole', (
    tester,
  ) async {
    await _pump(tester, '${'a' * 60}@example.com', width: 200);
    final part = tester.getRect(find.text('a' * 60));
    expect(part.width, lessThanOrEqualTo(200));
    expect(part.height, greaterThan(tester.getSize(find.text('.com')).height));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen reader hears one address', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, 'ana.silva@example.com', width: 80);
    expect(find.bySemanticsLabel('ana.silva@example.com'), findsOneWidget);
    expect(find.bySemanticsLabel('.com'), findsNothing);
    semantics.dispose();
  });
}
