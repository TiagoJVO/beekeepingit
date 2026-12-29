import 'dart:io';

import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/a11y_matchers.dart';
import '../widget_test.dart' show FakeDeviceLocationService;

/// What is cut or broken when the text is enlarged. The names under the
/// navigation icons are whole words at any text size
/// (FR-UX-1, FR-AX-1, D-18): "Atividades" was drawn as "Atividad/es".
final _date = DateTime.utc(2026, 1, 1);

class _Profile extends ProfileController {
  _Profile(this.locale);

  final String locale;

  @override
  Future<Profile> build() async => Profile(
    id: 'u1',
    name: 'Ana',
    email: 'ana@example.com',
    locale: locale,
    profileComplete: true,
    createdAt: _date,
    updatedAt: _date,
  );
}

class _Organization extends OrganizationController {
  @override
  Future<Organization?> build() async => Organization(
    id: 'org-1',
    name: 'Apiário',
    address: '',
    createdBy: 'u1',
    role: 'admin',
    createdAt: _date,
    updatedAt: _date,
  );
}

const _todo = Todo(
  id: 't1',
  title: 'Rever rainhas',
  priority: 'high',
  status: 'open',
  dueDate: '2026-01-02',
);

const _names = {
  'en-GB': {
    'apiaries': 'Apiaries',
    'activities': 'Activities',
    'home': 'Home',
    'journeys': 'Journeys',
    'todos': 'Todos',
  },
  'pt-PT': {
    'apiaries': 'Apiários',
    'activities': 'Atividades',
    'home': 'Início',
    'journeys': 'Jornadas',
    'todos': 'Tarefas',
  },
};

Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  required double scale,
  required String locale,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        isAuthenticatedProvider.overrideWithValue(true),
        deviceLocationServiceProvider.overrideWithValue(
          const FakeDeviceLocationService(),
        ),
        profileProvider.overrideWith(() => _Profile(locale)),
        organizationProvider.overrideWith(_Organization.new),
        apiariesStreamProvider.overrideWith(
          (ref) => Stream.value(const <Apiary>[]),
        ),
        activitiesStreamProvider.overrideWith(
          (ref) => Stream.value(const <Activity>[]),
        ),
        journeysStreamProvider.overrideWith(
          (ref) => Stream.value(const <Journey>[]),
        ),
        todosStreamProvider.overrideWith((ref) => Stream.value(const [_todo])),
      ],
      child: const BeekeepingitApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _label(String route, String name) => find.descendant(
  of: find.byKey(Key('shell-tab-$route')),
  matching: find.text(name),
);

/// The name is drawn whole, on one line.
RenderParagraph _expectWhole(WidgetTester tester, Finder label, String name) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: label, matching: find.byType(RichText)),
  );
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: name.length),
  );
  expect({for (final box in boxes) box.top}, hasLength(1), reason: name);
  expect(paragraph.didExceedMaxLines, isFalse, reason: name);
  return paragraph;
}

/// It may take several lines, but no "…" stands for a part of it, and no word
/// is wider than its line.
void _expectNotCut(WidgetTester tester, Finder text) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: text, matching: find.byType(RichText)),
  );
  expect(paragraph.maxLines, isNull);
  expect(
    paragraph.getMinIntrinsicWidth(double.infinity),
    lessThanOrEqualTo(paragraph.size.width),
  );
}

double _drawnSize(RenderParagraph paragraph) =>
    paragraph.textScaler.scale(paragraph.text.style!.fontSize!);

void main() {
  // The names must be measured in the typeface they are drawn in.
  setUpAll(() async {
    final loader = FontLoader(AppTheme.bodyFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      final bytes = File('fonts/Archivo/Archivo-$weight.ttf').readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  });

  for (final MapEntry(key: locale, value: names) in _names.entries) {
    for (final width in [320.0, 360.0, 412.0]) {
      for (final scale in [1.0, 1.3, 2.0, 3.0]) {
        testWidgets('$locale at ${width.round()}px, text ${scale}x', (
          tester,
        ) async {
          // Tall: the bar is what is judged.
          await _pump(
            tester,
            size: Size(width, 2400),
            scale: scale,
            locale: locale,
          );

          final sizes = <double>{};
          for (final MapEntry(key: route, value: name) in names.entries) {
            final tab = find.byKey(Key('shell-tab-$route'));
            final paragraph = _expectWhole(tester, _label(route, name), name);
            sizes.add(_drawnSize(paragraph));
            final drawn = tester.getRect(_label(route, name));
            final room = tester.getRect(tab);
            expect(drawn.left, greaterThanOrEqualTo(room.left), reason: name);
            expect(drawn.right, lessThanOrEqualTo(room.right), reason: name);
            expectMinTapTarget(tester, tab);
          }
          expect(sizes, hasLength(1), reason: 'one size for the five names');
          expect(sizes.single, greaterThanOrEqualTo(12));
          // Enlarging the text never makes the names smaller.
          tester.platformDispatcher.textScaleFactorTestValue = 1;
          await tester.pumpAndSettle();
          expect(
            sizes.single + 0.01, // Rounding.
            greaterThanOrEqualTo(
              _drawnSize(
                _expectWhole(
                  tester,
                  _label('home', names['home']!),
                  names['home']!,
                ),
              ),
            ),
          );
        });
      }
    }

    for (final width in [320.0, 360.0, 412.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('$locale: bold text at ${width.round()}px, text '
            '${scale}x', (tester) async {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(boldText: true);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          await _pump(
            tester,
            size: Size(width, 2400),
            scale: scale,
            locale: locale,
          );
          for (final MapEntry(key: route, value: name) in names.entries) {
            final drawn = _expectWhole(tester, _label(route, name), name);
            expect(_drawnSize(drawn), greaterThanOrEqualTo(12), reason: name);
          }
        });
      }
    }

    testWidgets('$locale: bold text and a notch at the side', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(boldText: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      tester.view.padding = const FakeViewPadding(left: 40);
      await _pump(
        tester,
        size: const Size(400, 2400),
        scale: 2,
        locale: locale,
      );
      for (final MapEntry(key: route, value: name) in names.entries) {
        _expectWhole(tester, _label(route, name), name);
      }
    });

    testWidgets('$locale: a long press shows the name at the text size asked '
        'for', (tester) async {
      await _pump(
        tester,
        size: const Size(360, 2400),
        scale: 2,
        locale: locale,
      );
      final name = names['activities']!;
      final before = find.text(name).evaluate().length;
      await tester.longPress(find.byKey(const Key('shell-tab-activities')));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text(name).evaluate(), hasLength(before + 1));
      final scales = tester
          .renderObjectList<RenderParagraph>(
            find.descendant(
              of: find.text(name),
              matching: find.byType(RichText),
            ),
          )
          .map((paragraph) => paragraph.textScaler.scale(10));
      expect(scales, contains(20));
      await tester.pumpAndSettle(const Duration(seconds: 3));
    });

    for (final scale in [1.3, 2.0]) {
      testWidgets('$locale, text ${scale}x: the lists cut nothing', (
        tester,
      ) async {
        await _pump(
          tester,
          size: const Size(360, 2400),
          scale: scale,
          locale: locale,
        );
        // A badge beside the title left "R…" of it.
        expect(find.byKey(const Key('home-todo-badge-t1')), findsOneWidget);
        _expectNotCut(tester, find.text(_todo.title));

        await tester.tap(find.byKey(const Key('shell-tab-todos')));
        await tester.pumpAndSettle();
        // The first filter stands for every todo; a late one is not "open".
        await tester.tap(find.text(locale == 'pt-PT' ? 'Todas' : 'All').first);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('todo-overdue-badge')), findsOneWidget);
        _expectNotCut(tester, find.text(_todo.title));

        for (final route in ['activities', 'journeys']) {
          await tester.tap(find.byKey(Key('shell-tab-$route')));
          await tester.pumpAndSettle();
          final button = tester.getRect(find.byType(FloatingActionButton));
          expect(button.left, greaterThanOrEqualTo(16));
          expect(button.right, lessThanOrEqualTo(344));
          // The field's name stands on its top border, clear of the header.
          final name = tester.getRect(
            find.text(locale == 'pt-PT' ? 'Tipo' : 'Type').first,
          );
          expect(
            name.top,
            greaterThanOrEqualTo(tester.getRect(find.byType(AppBar)).bottom),
          );
        }
        expect(tester.takeException(), isNull);
      });
    }

    for (final size in const [Size(1000, 800), Size(860, 390)]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('$locale side rail at ${size.width.round()}x'
            '${size.height.round()}, text ${scale}x', (tester) async {
          await _pump(tester, size: size, scale: scale, locale: locale);
          expect(find.byKey(const Key('shell-nav-rail')), findsOneWidget);
          for (final MapEntry(key: route, value: name) in names.entries) {
            _expectWhole(tester, find.byKey(Key('shell-tab-$route')), name);
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
