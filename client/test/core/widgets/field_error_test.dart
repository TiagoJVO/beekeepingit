// The contract of [AnnouncedForm] and [fieldCounter] (#801, #802, FR-AX-1,
// D-18), on the `LabeledField` + field shape the screens use: the error stays
// on the field's own node as its `hint`, and each event sends ONE message on
// the real accessibility channel. Labels are compared with `==` (#662).

import 'package:beekeepingit_client/core/widgets/field_error.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';

const _fieldKey = Key('field-under-test');
const _dropdownKey = Key('dropdown-under-test');

/// Fields by label; each is wrong while its message is non-null.
class _Harness extends StatefulWidget {
  const _Harness({super.key, this.autovalidate = false, this.supportsAnnounce});

  final bool autovalidate;
  final bool? supportsAnnounce;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final formKey = GlobalKey<FormState>();
  String? nameError = 'Enter your name.';
  String? serverError;
  String? kindError = 'Choose a kind.';
  bool showLate = false;

  void update(VoidCallback change) => setState(change);

  @override
  Widget build(BuildContext context) {
    final form = AnnouncedForm(
      formKey: formKey,
      child: Column(
        children: [
          // Appears after the others register, but sits above them.
          if (showLate) TextFormField(validator: (_) => 'Choose a disease.'),
          LabeledField(
            label: 'Name',
            child: TextFormField(
              key: _fieldKey,
              forceErrorText: serverError,
              autovalidateMode: widget.autovalidate
                  ? AutovalidateMode.onUserInteraction
                  : null,
              validator: (v) => (v ?? '').isEmpty ? nameError : null,
            ),
          ),
          LabeledField(
            label: 'Kind',
            child: DropdownButtonFormField<String>(
              key: _dropdownKey,
              items: const [DropdownMenuItem(value: 'a', child: Text('A'))],
              onChanged: (_) {},
              validator: (_) => kindError,
            ),
          ),
        ],
      ),
    );
    return MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) {
            final supportsAnnounce = widget.supportsAnnounce;
            if (supportsAnnounce == null) return form;
            return MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(supportsAnnounce: supportsAnnounce),
              child: form,
            );
          },
        ),
      ),
    );
  }
}

Future<_HarnessState> _pump(
  WidgetTester tester, {
  bool autovalidate = false,
  bool? supportsAnnounce,
}) async {
  final key = GlobalKey<_HarnessState>();
  await tester.pumpWidget(
    _Harness(
      key: key,
      autovalidate: autovalidate,
      supportsAnnounce: supportsAnnounce,
    ),
  );
  return key.currentState!;
}

bool _isLiveRegion(WidgetTester tester, Finder finder) =>
    tester.getSemantics(finder).getSemanticsData().flagsCollection.isLiveRegion;

void main() {
  testWidgets('the test platform reports supportsAnnounce == true, like the '
      'web target', (tester) async {
    expect(
      tester.platformDispatcher.accessibilityFeatures.supportsAnnounce,
      isTrue,
    );
  });

  group('AnnouncedForm: the field keeps its error (#801)', () {
    testWidgets('a text field carries the message as its hint and is invalid', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final harness = await _pump(tester);

      harness.formKey.currentState!.validate();
      await tester.pumpAndSettle();

      final node = tester.getSemantics(find.byKey(_fieldKey));
      expect(node.hint, 'Enter your name.');
      expect(node.label, 'Name');
      expect(
        node.getSemanticsData().validationResult,
        SemanticsValidationResult.invalid,
      );
      expectLiveRegion(tester, find.byKey(_fieldKey), isLiveRegion: false);
      handle.dispose();
    });

    testWidgets('a dropdown with nothing selected carries the message too', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final harness = await _pump(tester);

      harness.formKey.currentState!.validate();
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.byKey(_dropdownKey)).hint,
        'Choose a kind.',
      );
      handle.dispose();
    });

    testWidgets('the message node says only the message and is not a live '
        'region', (tester) async {
      final handle = tester.ensureSemantics();
      final harness = await _pump(tester);

      harness.formKey.currentState!.validate();
      await tester.pumpAndSettle();

      final message = find.text('Enter your name.');
      expect(tester.getSemantics(message).label, 'Enter your name.');
      expect(_isLiveRegion(tester, message), isFalse);
      handle.dispose();
    });
  });

  group('AnnouncedForm: one message per event (#802)', () {
    testWidgets('a blocked save sends every error once, in one message, and '
        'sends it again on the next save', (tester) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);

      expect(harness.formKey.currentState!.validate(), isFalse);
      await tester.pumpAndSettle();
      expect(announced, ['Name: Enter your name. Kind: Choose a kind.']);

      expect(harness.formKey.currentState!.validate(), isFalse);
      await tester.pumpAndSettle();
      expect(announced, [
        'Name: Enter your name. Kind: Choose a kind.',
        'Name: Enter your name. Kind: Choose a kind.',
      ]);
    });

    testWidgets('two fields with one message are told apart by their '
        'labels', (tester) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);
      harness.update(() {
        harness.nameError = 'Required.';
        harness.kindError = 'Required.';
      });
      await tester.pumpAndSettle();

      harness.formKey.currentState!.validate();
      await tester.pumpAndSettle();

      expect(announced, ['Name: Required. Kind: Required.']);
    });

    testWidgets('errors are in screen order, not registration order', (
      tester,
    ) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);
      harness.update(() => harness.showLate = true);
      await tester.pumpAndSettle();

      harness.formKey.currentState!.validate();
      await tester.pumpAndSettle();

      expect(announced, [
        'Choose a disease. Name: Enter your name. Kind: Choose a kind.',
      ]);
    });

    testWidgets('a server error with no validate() call is sent once', (
      tester,
    ) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);
      await tester.pumpAndSettle();
      expect(announced, isEmpty);

      harness.update(() => harness.serverError = 'Server says no');
      await tester.pumpAndSettle();
      harness.update(() {});
      await tester.pumpAndSettle();

      expect(announced, ['Name: Server says no']);
    });

    testWidgets('a server error overrides the validator, keeps validate() '
        'false and is sent once by it', (tester) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);
      harness.update(() {
        harness.kindError = null;
        harness.serverError = 'Server says no';
      });
      await tester.pumpAndSettle();
      announced.clear();

      expect(harness.formKey.currentState!.validate(), isFalse);
      await tester.pumpAndSettle();
      expect(announced, ['Name: Server says no']);
    });

    testWidgets('an error raised while typing is sent once, when it appears', (
      tester,
    ) async {
      final announced = captureAnnouncements(tester);
      await _pump(tester, autovalidate: true);

      await tester.enterText(find.byKey(_fieldKey), 'a');
      await tester.pumpAndSettle();
      expect(announced, isEmpty);

      await tester.enterText(find.byKey(_fieldKey), '');
      await tester.pumpAndSettle();
      expect(announced, ['Name: Enter your name.']);
    });

    testWidgets('only a changed message is sent again', (tester) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);
      harness.formKey.currentState!.validate();
      await tester.pumpAndSettle();
      announced.clear();

      harness.update(() => harness.serverError = 'Server says no');
      await tester.pumpAndSettle();

      expect(announced, ['Name: Server says no']);
    });

    // Android: InputDecorator's own live region speaks there instead.
    testWidgets('a platform without announcements gets none, and the error '
        'node is a live region', (tester) async {
      final handle = tester.ensureSemantics();
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester, supportsAnnounce: false);

      harness.formKey.currentState!.validate();
      await tester.pumpAndSettle();

      expect(announced, isEmpty);
      expectLiveRegion(tester, find.text('Enter your name.'));
      handle.dispose();
    });
  });

  // A Future sent at once is interrupted there, so it waits a second, as the
  // SDK's own FormState does. True of Safari on iOS too.
  group('AnnouncedForm on iOS', () {
    const second = Duration(seconds: 1);

    void iOS(String name, Future<void> Function(WidgetTester) body) {
      testWidgets(name, (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          await body(tester);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    iOS('the message is sent after a second', (tester) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);

      harness.formKey.currentState!.validate();
      await tester.pump(const Duration(milliseconds: 999));
      expect(announced, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));

      expect(announced, ['Name: Enter your name. Kind: Choose a kind.']);
    });

    iOS('a second save replaces the pending message', (tester) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);

      harness.formKey.currentState!.validate();
      await tester.pump(const Duration(milliseconds: 500));
      harness.formKey.currentState!.validate();
      await tester.pump(second);

      expect(announced, ['Name: Enter your name. Kind: Choose a kind.']);
    });

    iOS('a change while one is pending sends all the current errors', (
      tester,
    ) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);

      harness.formKey.currentState!.validate();
      await tester.pump(const Duration(milliseconds: 500));
      harness.update(() => harness.serverError = 'Server says no');
      await tester.pump();
      await tester.pump(second);

      expect(announced, ['Name: Server says no Kind: Choose a kind.']);
    });

    iOS('errors fixed within the second are not sent', (tester) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);

      harness.formKey.currentState!.validate();
      await tester.pump(const Duration(milliseconds: 500));
      harness
        ..nameError = null
        ..kindError = null;
      harness.update(() {});
      await tester.pump();
      harness.formKey.currentState!.validate();
      await tester.pump(second);

      expect(announced, isEmpty);
    });

    iOS('a form that is gone sends nothing', (tester) async {
      final announced = captureAnnouncements(tester);
      final harness = await _pump(tester);

      harness.formKey.currentState!.validate();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(second);

      expect(announced, isEmpty);
    });
  });

  testWidgets('fieldCounter shows n/max and announces what is left (#803)', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextFormField(
            initialValue: 'abc',
            maxLength: 10,
            buildCounter: fieldCounter,
          ),
        ),
      ),
    );

    expect(find.text('3/10'), findsOneWidget);
    expect(
      tester.getSemantics(find.text('3/10')).label,
      '7 characters remaining',
    );
    handle.dispose();
  });
}
