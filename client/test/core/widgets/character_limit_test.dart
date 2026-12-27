import 'package:beekeepingit_client/core/widgets/character_limit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Five characters (code points), one grapheme cluster.
const family = '👨‍👩‍👧';

TextEditingValue _value(String text) => TextEditingValue(
  text: text,
  selection: TextSelection.collapsed(offset: text.length),
);

String _format(int max, String before, String after) =>
    CharacterLimitFormatter(max)
        .formatEditUpdate(_value(before), _value(after))
        .text;

void main() {
  test('accents and emoji count once each, up to the limit', () {
    expect(_format(3, '', 'ãéç'), 'ãéç');
    expect(_format(3, '', 'ãéçó'), 'ãéç');
    expect(_format(3, '', '🐝🐝🐝'), '🐝🐝🐝');
    expect(_format(3, '', '🐝🐝🐝🐝'), '🐝🐝🐝');
  });

  test('an emoji made of several characters is never cut in half', () {
    expect(_format(10, '', family * 2), family * 2);
    expect(_format(9, '', family * 2), family);
  });

  test('a full field refuses more, and an over-long one can be shortened', () {
    expect(_format(3, 'abc', 'abXc'), 'abc');
    expect(_format(3, 'abcdef', 'abcde'), 'abcde');
  });

  testWidgets('the counter counts what the limit counts', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextField(
            controller: controller,
            maxLength: 10,
            inputFormatters: [CharacterLimitFormatter(10)],
            buildCounter: characterCounter(controller),
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), family);
    await tester.pump();

    expect(find.text('5/10'), findsOneWidget);
  });
}
