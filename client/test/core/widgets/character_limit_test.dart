import 'package:beekeepingit_client/core/widgets/character_limit.dart';
import 'package:flutter/services.dart';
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

  group('a word the keyboard is still composing', () {
    TextEditingValue composing(String text) =>
        _value(text).copyWith(composing: TextRange(start: 0, end: text.length));

    test('is left whole, and cut once it ends', () {
      final limit = CharacterLimitFormatter(5);
      final typing = composing('abcdefg');

      expect(limit.formatEditUpdate(composing('abcd'), typing), typing);
      expect(limit.formatEditUpdate(typing, _value('abcdefg')).text, 'abcde');
    });

    test('a full field goes back to what it held before', () {
      final limit = CharacterLimitFormatter(5);
      final typing = composing('abXcde');

      limit.formatEditUpdate(_value('abcde'), typing);

      expect(limit.formatEditUpdate(typing, _value('abXcde')).text, 'abcde');
    });

    test('an over-long value can still be shortened', () {
      final limit = CharacterLimitFormatter(3);
      final deleting = composing('abcde');

      limit.formatEditUpdate(_value('abcdef'), deleting);

      expect(limit.formatEditUpdate(deleting, _value('abcde')).text, 'abcde');
    });
  });

  testWidgets('deleting from an over-long field keeps its end', (tester) async {
    final controller = TextEditingController(text: 'abcdefgh');
    addTearDown(controller.dispose);
    final limit = CharacterLimitFormatter(5);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextField(
            controller: controller,
            maxLength: 5,
            maxLengthEnforcement: MaxLengthEnforcement.none,
            inputFormatters: [limit],
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'acdefgh');

    expect(controller.text, 'acdefgh');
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
