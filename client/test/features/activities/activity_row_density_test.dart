import 'dart:io';

import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/core/widgets/tap_target.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/activities/activity_filters.dart';
import 'package:beekeepingit_client/features/activities/activity_list_widgets.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Layout regression tests for the activity list row (#632, FR-AC-5, FR-AC-6,
/// FR-UX-1, D-18).
///
/// The defect: the row concatenated EVERY type attribute into one
/// middot-separated subtitle and reserved a wide fixed-width actor chip on the
/// right, squeezing the text into roughly a 145px column at a 375px viewport.
/// One honey harvest then rendered as nine wrapped lines (~230px tall), and
/// long values broke mid-token — two activities no longer fit on a phone
/// screen, on the screen a beekeeper opens to answer "what has been done
/// here".
///
/// The row is excellent at 1280px (one line per activity), so the fix is a
/// responsive rule, not a redesign: below the compact-row breakpoint the
/// row renders type · date + headline metric · actor — three single lines —
/// and above it the wide layout is preserved verbatim.
///
/// Mirrors todo_filter_bar_test.dart's conventions: real fonts loaded (text
/// metrics are the whole subject here) and the widget wrapped directly rather
/// than booting the whole app.
///
/// The last group covers the same compact row under an increased system text
/// size (#759, FR-AX-1, D-18, WCAG 2.2 AA SC 1.4.4) — the case every other
/// case here leaves at the platform default, and the one where a deliberately
/// tight `maxLines: 1` layout is most likely to clip.

/// The narrowest phone width the PWA targets, and the width #632 reproduces
/// at.
const _narrowViewport = Size(375, 812);

/// The desktop width the audit found the row already excellent at.
const _wideViewport = Size(1280, 800);

/// The row's own incoming width once #650's `ContentColumn` clamps the
/// Activities tab to `BrandDimens.maxWidthList` — the shipped column, not
/// just a bare 1280px viewport. `maxWidthList`'s own doc comment
/// (`brand_dimens.dart`) derives its safety margin against
/// `_kCompactRowBelowWidth` from a CONSERVATIVE 688px bound (720 minus the
/// widest gutter any list screen applies); the literal 720 used here is not
/// that bound but the real number, because neither
/// `activities_list_screen.dart` nor `apiary_activities_screen.dart` (the
/// two screens that actually embed this row) puts any horizontal padding
/// around `ActivityListView`. This is the case that suite must actually
/// prove: at 1280 the row had the FULL viewport; at 720 it has ~56% of
/// that, still comfortably above the 600px compact threshold, but no
/// longer with 1280's slack.
const _shippedColumnWidth = 720.0;

/// The vertical budget for a three-line row at [_narrowViewport]: three text
/// lines at the row's own type scale plus [ListTile]'s padding. The defect
/// rendered ~230px (and ~550px inside the apiary detail card).
const _threeLineHeightBudget = 100.0;

/// The vertical budget for the preserved WIDE row: title + a single subtitle
/// line, with the actor beside them rather than beneath.
const _wideHeightBudget = 96.0;

/// The vertical budget for the wide row at #650's shipped 720px column,
/// where the subtitle wraps onto its own permitted second line (`maxLines:
/// 2` in `activity_list_widgets.dart`) rather than staying on one, as it
/// does at the full 1280px viewport [_wideHeightBudget] covers.
///
/// Measured: 96px at 720px, against 88px at 1280px — the extra line costs
/// 8px, not the ~20px a naive "one more text line" guess would predict,
/// because [ListTile] already reserves room for a two-line subtitle by
/// default. 108px leaves ~12.5% headroom above the 96px measurement, so a
/// future font or padding change that grows the row moves this floor before
/// it moves the underlying assertion at [_wideHeightBudget].
const _shippedColumnHeightBudget = 108.0;

/// A realistic increased system text size (#759): the middle of the ~1.3x–2x
/// band `docs/design/accessibility-field-ux-checklist.md` asks every widget to
/// survive, and roughly where Android's "Large" font-size step and the larger
/// iOS Dynamic Type steps land. This is the setting a beekeeper reading a
/// phone at arm's length in the sun actually picks.
const _increasedTextScale = TextScaler.linear(1.5);

/// The outer end of that band — WCAG 2.2 AA's 200% resize obligation (SC
/// 1.4.4, D-18).
const _maxTextScale = TextScaler.linear(2.0);

/// The rows-per-phone-screen floor at each scale, measured rather than
/// assumed (#759 AC 2).
///
/// Deliberately NOT the default scale's eight: a row whose three text lines
/// are taller is a taller row, and fewer of them fit. Restating the number
/// honestly per scale is the point — carrying eight forward unchanged would
/// have been either a false claim or a vacuous assertion.
///
/// A row of this length measures 88px at the default scale (nine rows), 108px
/// at 1.5x and 192px at 2x, where the words wrap rather than be cut. These
/// floors exist so that extra padding or a fourth line fails here instead of
/// quietly shortening the list for the users who most need it.
const _scaledRowsPerScreen = <(TextScaler, int)>[
  (_increasedTextScale, 7),
  (_maxTextScale, 4),
];

/// Loads the app's real text fonts into the test binding.
///
/// Mandatory for this suite specifically (same reason todo_filter_bar_test
/// .dart loads them): the default test font draws every glyph as a full em
/// square, so measured text comes out roughly twice as wide as what a user
/// sees, and a line-count assertion made against it would be about a layout
/// nobody ships. Read from disk rather than `rootBundle` so the test does not
/// depend on the tool's asset bundle.
Future<void> _loadAppFonts() async {
  Future<void> load(String family, String path) async {
    final bytes = await File(path).readAsBytes();
    await (FontLoader(family)..addFont(
          Future.value(ByteData.sublistView(Uint8List.fromList(bytes))),
        ))
        .load();
  }

  await load(AppTheme.bodyFontFamily, 'fonts/Archivo/Archivo-Regular.ttf');
  await load(
    AppTheme.displayFontFamily,
    'fonts/PlayfairDisplay/PlayfairDisplay-SemiBold.ttf',
  );
}

class _StubProfileController extends ProfileController {
  @override
  Future<Profile> build() async => Profile(
    id: 'test-user',
    name: 'Test User',
    email: 'test@example.com',
    locale: 'en-GB',
    profileComplete: true,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

Activity _activity({
  String id = 'a1',
  String type = 'harvest',
  Map<String, dynamic> attributes = const {
    'honey_supers': 4,
    'honey_kg': 12.5,
    'hives_involved': 9,
    'lot_batch': '2026-07-A1',
    'notes': 'A long field note that has no business in a list row at all.',
  },
  String? performedBy = 'test-user',
}) => Activity(
  id: id,
  apiaryId: 'ap1',
  type: type,
  occurredAt: '2026-06-01',
  attributes: attributes,
  performedBy: performedBy,
);

void _useViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _buildList({
  required Locale locale,
  required List<Activity> activities,
  String? Function(String apiaryId)? apiaryNameOf,
  double? rowWidth,
  TextScaler textScaler = TextScaler.noScaling,
  // The embedded-preview shape (#42/#308): built up front inside an outer
  // scroll view, the way the apiary and journey detail pages mount it.
  bool shrinkWrap = false,
  Map<String, String> memberNames = const {},
}) {
  final list = ActivityListView(
    onRetry: () {},
    viewModel: AsyncValue.data(
      ActivitiesViewModel(hasAnyActivities: true, filtered: activities),
    ),
    emptyText: 'empty',
    showApiary: apiaryNameOf != null,
    apiaryNameOf: apiaryNameOf,
    shrinkWrap: shrinkWrap,
  );
  return ProviderScope(
    overrides: [
      profileProvider.overrideWith(_StubProfileController.new),
      memberNamesProvider.overrideWith((ref) async => memberNames),
    ],
    child: MaterialApp(
      locale: locale,
      theme: AppTheme.light(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: kSupportedLocales,
      // The system text-size setting, injected the same way a11y_field_ux_test
      // .dart does it: above `home` so every descendant inherits it, and via
      // `copyWith` so the view's real size/padding are preserved (#759).
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: textScaler),
        child: child!,
      ),
      home: Scaffold(
        body: switch ((shrinkWrap, rowWidth)) {
          // The detail pages' shape: a block inside the page's own scroll
          // view, which is what makes the list shrink-wrap in the first place.
          (true, _) => SingleChildScrollView(child: Column(children: [list])),
          (false, null) => list,
          (false, final width) => Center(
            child: SizedBox(width: width, child: list),
          ),
        },
      ),
    ),
  );
}

Finder _row(String id) => find.byKey(Key('activity-$id'));

/// Every TEXT paragraph rendered inside the row keyed [id] — icons also
/// render as paragraphs (a glyph in the `MaterialIcons` family) and are not
/// subject to the line-count rule, so they are filtered out.
List<RenderParagraph> _paragraphs(WidgetTester tester, String id) => tester
    .renderObjectList<RenderParagraph>(
      find.descendant(of: _row(id), matching: find.byType(RichText)),
    )
    .where((p) => p.text.style?.fontFamily != 'MaterialIcons')
    .toList();

/// Fails when any text in the row wraps onto a second line — the concrete
/// form of "long values wrap or truncate at a sensible boundary, never
/// mid-token": a capped, ellipsized single line, not a mid-word break.
void _expectEveryLineSingleAndEllipsized(WidgetTester tester, String id) {
  for (final paragraph in _paragraphs(tester, id)) {
    expect(
      paragraph.size.height,
      lessThan(paragraph.preferredLineHeight * 1.5),
      reason:
          '"${paragraph.text.toPlainText()}" wrapped onto a second line in '
          'the compact row',
    );
    expect(
      paragraph.maxLines,
      1,
      reason:
          '"${paragraph.text.toPlainText()}" must be capped at one line in '
          'the compact row',
    );
    expect(
      paragraph.overflow,
      TextOverflow.ellipsis,
      reason:
          '"${paragraph.text.toPlainText()}" must ellipsize rather than '
          'break mid-token',
    );
  }
}

/// Fails when a text in the row is cut: at large text it takes the lines it
/// needs instead.
void _expectNothingCut(WidgetTester tester, String id) {
  for (final paragraph in _paragraphs(tester, id)) {
    expect(
      paragraph.didExceedMaxLines,
      isFalse,
      reason: '"${paragraph.text.toPlainText()}" is cut',
    );
  }
}

/// Fails when laying the row out at this text scale reported anything.
///
/// A `RenderFlex overflowed` is not thrown: it goes through
/// [FlutterError.reportError], which the binding records and re-raises at the
/// end of the test. Taking it explicitly makes "the row does not overflow"
/// the stated subject of the assertion (#759 AC 1) rather than an incidental
/// crash in the run log. It takes ANY recorded exception, not only an
/// overflow — an overflow is merely the shape a failure is expected to take
/// here, and a different one is no less a failure.
void _expectNoOverflow(WidgetTester tester) {
  expect(
    tester.takeException(),
    isNull,
    reason:
        'the compact row must lay out at this text scale with nothing '
        'reported — a RenderFlex overflow is the expected shape of a '
        'failure here',
  );
}

/// Fails when any of the row's rendered text sits outside the row's own box.
///
/// The complement to [_expectNoOverflow]: a [ListTile] that stops growing
/// with its content clips rather than reporting an overflow, so a
/// scale-induced regression can be silent. All four edges are checked (the
/// vertical ones are where scaled text actually escapes; the horizontal pair
/// is cheap and keeps the check exhaustive rather than assuming an LTR
/// layout). Compared with a half-pixel tolerance because layout arithmetic is
/// not exact.
void _expectTextWithinRow(WidgetTester tester, String id) {
  final rowRect = tester.getRect(_row(id));
  final texts = find.descendant(of: _row(id), matching: find.byType(RichText));
  for (var i = 0; i < texts.evaluate().length; i++) {
    final rect = tester.getRect(texts.at(i));
    expect(
      rect.top,
      greaterThanOrEqualTo(rowRect.top - 0.5),
      reason: 'text is clipped off the top of the row',
    );
    expect(
      rect.bottom,
      lessThanOrEqualTo(rowRect.bottom + 0.5),
      reason: 'text is clipped off the bottom of the row',
    );
    expect(
      rect.left,
      greaterThanOrEqualTo(rowRect.left - 0.5),
      reason: 'text is clipped off the start of the row',
    );
    expect(
      rect.right,
      lessThanOrEqualTo(rowRect.right + 0.5),
      reason: 'text is clipped off the end of the row',
    );
  }
}

void main() {
  setUpAll(_loadAppFonts);

  group('activity row at 375px (#632, FR-AC-5/6, FR-UX-1)', () {
    testWidgets('a fully-populated harvest occupies at most three lines', (
      tester,
    ) async {
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(locale: const Locale('en', 'GB'), activities: [_activity()]),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSize(_row('a1')).height,
        lessThan(_threeLineHeightBudget),
        reason:
            'the row must fit three lines; the defect rendered nine (~230px)',
      );
      _expectEveryLineSingleAndEllipsized(tester, 'a1');
    });

    testWidgets('the compact row renders exactly three text lines — title, '
        'date + headline, attribution — not attribution folded into the '
        'subtitle string (#758)', (tester) async {
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(locale: const Locale('en', 'GB'), activities: [_activity()]),
      );
      await tester.pumpAndSettle();

      expect(_paragraphs(tester, 'a1'), hasLength(3));
    });

    testWidgets(
      'the subtitle is the date plus the headline metric only — the rest '
      'moves to the activity detail screen',
      (tester) async {
        _useViewport(tester, _narrowViewport);
        await tester.pumpWidget(
          _buildList(
            locale: const Locale('en', 'GB'),
            activities: [_activity()],
          ),
        );
        await tester.pumpAndSettle();

        // FR-AC-1 names the supers count the primary yield metric — the
        // headline for a harvest.
        expect(
          find.descendant(
            of: _row('a1'),
            matching: find.text('1 Jun 2026 · Supers: 4'),
          ),
          findsOneWidget,
        );
        // Everything else is detail-screen material now.
        expect(find.textContaining('Honey harvested (kg)'), findsNothing);
        expect(find.textContaining('Hives involved'), findsNothing);
        expect(find.textContaining('Lot / batch'), findsNothing);
        expect(find.textContaining('A long field note'), findsNothing);
      },
    );

    testWidgets('the actor no longer consumes a third of the row width', (
      tester,
    ) async {
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(locale: const Locale('en', 'GB'), activities: [_activity()]),
      );
      await tester.pumpAndSettle();

      final rowWidth = tester.getSize(_row('a1')).width;
      final subtitle = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: _row('a1'),
          matching: find.text('1 Jun 2026 · Supers: 4'),
        ),
      );
      expect(
        subtitle.constraints.maxWidth,
        greaterThan(rowWidth * 0.6),
        reason:
            'the defect left the text roughly 145px of a 375px row (39%) '
            'because the actor chip reserved the right-hand side',
      );
      // The actor is still shown per row (FR-TEN-2) — beneath the subtitle,
      // not beside it.
      expect(
        find.descendant(of: _row('a1'), matching: find.text('You')),
        findsOneWidget,
      );
    });

    testWidgets('attribution keeps its screen-reader label (D-18)', (
      tester,
    ) async {
      _useViewport(tester, _narrowViewport);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _buildList(locale: const Locale('en', 'GB'), activities: [_activity()]),
      );
      await tester.pumpAndSettle();

      expect(
        find.bySemanticsLabel(RegExp('Performed by: You')),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('the row still meets the 44px tap-target floor (D-18)', (
      tester,
    ) async {
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(locale: const Locale('en', 'GB'), activities: [_activity()]),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSize(_row('a1')).height,
        greaterThanOrEqualTo(kMinTapTarget),
      );
    });

    testWidgets('at least eight activities fit on one phone screen', (
      tester,
    ) async {
      // The issue's actual complaint, as a number: "at this density two
      // activities no longer fit on a phone screen and ten are unusable".
      //
      // Default text scale only. Eight rows is a DENSITY target, and density
      // is exactly what a user trades away when they turn the system text
      // size up — the scaled equivalent is asserted separately, at the number
      // that scale actually yields (#759).
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(
          locale: const Locale('en', 'GB'),
          activities: [for (var i = 0; i < 10; i++) _activity(id: 'a$i')],
        ),
      );
      await tester.pumpAndSettle();

      // Only the rows the viewport (plus the list's cache extent) reaches are
      // built at all — measure the first, which every row matches.
      final rowHeight = tester.getSize(_row('a0')).height;
      expect(
        (_narrowViewport.height / rowHeight).floor(),
        greaterThanOrEqualTo(8),
        reason:
            'a ${rowHeight.toStringAsFixed(1)}px row only fits '
            '${(_narrowViewport.height / rowHeight).floor()} activities on a '
            '${_narrowViewport.height.toInt()}px screen',
      );
    });

    testWidgets(
      'the apiary-detail card case (a narrower embedded width) is compact too',
      (tester) async {
        _useViewport(tester, _narrowViewport);
        await tester.pumpWidget(
          _buildList(
            locale: const Locale('en', 'GB'),
            activities: [_activity()],
            // The embedded per-apiary section renders the same list inside a
            // padded card — narrower than the screen, where the defect was
            // worst (~550px per activity).
            rowWidth: 343,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.getSize(_row('a1')).height,
          lessThan(_threeLineHeightBudget),
        );
        _expectEveryLineSingleAndEllipsized(tester, 'a1');
      },
    );

    testWidgets('an apiary-qualified title still fits on one line', (
      tester,
    ) async {
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(
          locale: const Locale('en', 'GB'),
          activities: [_activity()],
          apiaryNameOf: (_) =>
              'An apiary with a deliberately very long name indeed',
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSize(_row('a1')).height,
        lessThan(_threeLineHeightBudget),
      );
      _expectEveryLineSingleAndEllipsized(tester, 'a1');
      // Only the name is cut: what was done is always read.
      final type = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text(' · Honey harvest'),
          matching: find.byType(RichText),
        ),
      );
      expect(type.didExceedMaxLines, isFalse);
    });

    testWidgets('Portuguese renders the same compact three-line row', (
      tester,
    ) async {
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(locale: const Locale('pt', 'PT'), activities: [_activity()]),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: _row('a1'),
          matching: find.text('1 jun. 2026 · Alças: 4'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getSize(_row('a1')).height,
        lessThan(_threeLineHeightBudget),
      );
      _expectEveryLineSingleAndEllipsized(tester, 'a1');
    });

    testWidgets('a feeding shows what was fed and how much', (tester) async {
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(
          locale: const Locale('en', 'GB'),
          activities: [
            _activity(
              type: 'feeding',
              attributes: const {
                'feed_type': 'Xarope 1:1',
                'feed_amount': 2,
                'hives_involved': 9,
              },
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: _row('a1'),
          matching: find.text('1 Jun 2026 · 1:1 syrup · Amount: 2'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getSize(_row('a1')).height,
        lessThan(_threeLineHeightBudget),
      );
    });

    testWidgets('a generic activity shows just the date, not filler text', (
      tester,
    ) async {
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(
          locale: const Locale('en', 'GB'),
          activities: [
            _activity(type: 'generic', attributes: const {'notes': 'x'}),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: _row('a1'), matching: find.text('1 Jun 2026')),
        findsOneWidget,
      );
      expect(find.text('No additional details'), findsNothing);
    });
  });

  group('the wide layout is preserved above the breakpoint (#632)', () {
    testWidgets('at 1280px the full summary stays on one line beside the '
        'actor chip', (tester) async {
      _useViewport(tester, _wideViewport);
      await tester.pumpWidget(
        _buildList(locale: const Locale('en', 'GB'), activities: [_activity()]),
      );
      await tester.pumpAndSettle();

      // Every attribute, exactly as before the fix.
      final subtitle = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: _row('a1'),
          matching: find.textContaining('Honey supers harvested: 4'),
        ),
      );
      final text = subtitle.text.toPlainText();
      expect(text, contains('Honey harvested (kg): 12.5'));
      expect(text, contains('Hives involved: 9'));
      expect(text, contains('Lot / batch identifier: 2026-07-A1'));
      expect(
        subtitle.size.height,
        lessThan(subtitle.preferredLineHeight * 1.5),
        reason: 'the wide row is one line per activity',
      );

      // The actor keeps its trailing chip at this width.
      expect(
        find.descendant(of: _row('a1'), matching: find.byType(Chip)),
        findsOneWidget,
      );
      expect(tester.getSize(_row('a1')).height, lessThan(_wideHeightBudget));
    });

    testWidgets('a long member name leaves room for what was done', (
      tester,
    ) async {
      _useViewport(tester, _wideViewport);
      await tester.pumpWidget(
        _buildList(
          locale: const Locale('en', 'GB'),
          rowWidth: 620,
          activities: [_activity(performedBy: 'someone')],
          memberNames: {'someone': 'Maria ' * 14},
          apiaryNameOf: (_) =>
              'An apiary with a deliberately very long name indeed',
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.text(' · Honey harvest')).right,
        lessThan(
          tester.getRect(find.byKey(const Key('activity-attribution'))).left,
        ),
      );
    });

    testWidgets('at 1280px Portuguese keeps the same wide layout', (
      tester,
    ) async {
      _useViewport(tester, _wideViewport);
      await tester.pumpWidget(
        _buildList(locale: const Locale('pt', 'PT'), activities: [_activity()]),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: _row('a1'),
          matching: find.textContaining('Alças de mel colhidas: 4'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _row('a1'), matching: find.byType(Chip)),
        findsOneWidget,
      );
      expect(tester.getSize(_row('a1')).height, lessThan(_wideHeightBudget));
    });

    testWidgets(
      'at the shipped 720px column (#650) every attribute is still present '
      'and the actor chip stays trailing',
      (tester) async {
        _useViewport(tester, _wideViewport);
        await tester.pumpWidget(
          _buildList(
            locale: const Locale('en', 'GB'),
            activities: [_activity()],
            rowWidth: _shippedColumnWidth,
          ),
        );
        await tester.pumpAndSettle();

        // Every attribute, exactly as at 1280px — narrowing the row's
        // incoming constraints to #650's shipped column must not lose any
        // of them. Unlike the 1280px case, 720px is not wide enough to keep
        // the full concatenated summary on ONE line — it wraps onto the
        // subtitle's own second line instead (`subtitle: … Text(summary,
        // maxLines: 2, …)` in activity_list_widgets.dart already allows
        // this; it is not a `_kCompactRowBelowWidth` regression, which is
        // about the row switching to the compact THREE-line phone layout
        // altogether, not about how many lines the wide subtitle itself
        // wraps to). `didExceedMaxLines` is asserted false so a value that
        // silently overflowed past two lines — genuinely losing an
        // attribute, the case #650's task brief calls out to stop and
        // report on — fails loudly here instead.
        final subtitle = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: _row('a1'),
            matching: find.textContaining('Honey supers harvested: 4'),
          ),
        );
        final text = subtitle.text.toPlainText();
        expect(text, contains('Honey harvested (kg): 12.5'));
        expect(text, contains('Hives involved: 9'));
        expect(text, contains('Lot / batch identifier: 2026-07-A1'));
        expect(
          subtitle.didExceedMaxLines,
          isFalse,
          reason:
              'the summary must fit within its two-line cap at 720px, not '
              'truncate an attribute off the end',
        );
        expect(
          subtitle.size.height,
          lessThan(subtitle.preferredLineHeight * 2.5),
          reason: 'the summary must wrap to at most two lines at 720px',
        );

        // The actor keeps its trailing chip rather than dropping to the
        // compact row's stacked layout.
        expect(
          find.descendant(of: _row('a1'), matching: find.byType(Chip)),
          findsOneWidget,
        );
        // Measured: 96px at 720px (two-line subtitle) vs. 88px at the full
        // 1280px viewport (one-line subtitle) — [_shippedColumnBudget]
        // documents the headroom above this measurement.
        expect(
          tester.getSize(_row('a1')).height,
          lessThan(_shippedColumnHeightBudget),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'at the shipped 720px column (#650) Portuguese keeps the same wide '
      'layout',
      (tester) async {
        _useViewport(tester, _wideViewport);
        await tester.pumpWidget(
          _buildList(
            locale: const Locale('pt', 'PT'),
            activities: [_activity()],
            rowWidth: _shippedColumnWidth,
          ),
        );
        await tester.pumpAndSettle();

        final subtitle = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: _row('a1'),
            matching: find.textContaining('Alças de mel colhidas: 4'),
          ),
        );
        final text = subtitle.text.toPlainText();
        expect(text, contains('Mel colhido (kg): 12,5'));
        expect(text, contains('Colmeias envolvidas: 9'));
        expect(text, contains('Identificador de lote: 2026-07-A1'));
        expect(
          subtitle.didExceedMaxLines,
          isFalse,
          reason:
              'the Portuguese summary — typically longer than English — '
              'must still fit within the two-line cap at 720px',
        );
        expect(
          find.descendant(of: _row('a1'), matching: find.byType(Chip)),
          findsOneWidget,
        );
        expect(
          tester.getSize(_row('a1')).height,
          lessThan(_shippedColumnHeightBudget),
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('the compact row at an increased system text scale (#759, FR-AX-1, '
      'D-18)', () {
    for (final (scale, _) in _scaledRowsPerScreen) {
      final label = '${scale.scale(1).toStringAsFixed(1)}x';

      testWidgets('at $label the row lays out without overflowing or '
          'clipping', (tester) async {
        _useViewport(tester, _narrowViewport);
        await tester.pumpWidget(
          _buildList(
            locale: const Locale('en', 'GB'),
            activities: [_activity()],
            textScaler: scale,
          ),
        );
        await tester.pumpAndSettle();

        _expectNoOverflow(tester);
        _expectTextWithinRow(tester, 'a1');
        _expectNothingCut(tester, 'a1');
      });

      for (final locale in const [Locale('en', 'GB'), Locale('pt', 'PT')]) {
        testWidgets(
          'at $label the row still meets the 44px tap-target floor in '
          '${locale.languageCode} (D-18)',
          (tester) async {
            // Both locales, because the row's height follows its text and
            // PT's labels are the longer ones.
            _useViewport(tester, _narrowViewport);
            await tester.pumpWidget(
              _buildList(
                locale: locale,
                activities: [_activity()],
                textScaler: scale,
              ),
            );
            await tester.pumpAndSettle();

            expect(
              tester.getSize(_row('a1')).height,
              greaterThanOrEqualTo(kMinTapTarget),
            );
          },
        );
      }

      testWidgets('at $label the apiary-detail card case lays out too', (
        tester,
      ) async {
        _useViewport(tester, _narrowViewport);
        await tester.pumpWidget(
          _buildList(
            locale: const Locale('en', 'GB'),
            activities: [_activity()],
            // The narrowest place this tile renders (see the default-scale
            // case above): the apiary detail's padded card.
            rowWidth: 343,
            textScaler: scale,
          ),
        );
        await tester.pumpAndSettle();

        _expectNoOverflow(tester);
        _expectTextWithinRow(tester, 'a1');
        _expectNothingCut(tester, 'a1');
      });

      testWidgets('at $label Portuguese lays out too', (tester) async {
        _useViewport(tester, _narrowViewport);
        await tester.pumpWidget(
          _buildList(
            locale: const Locale('pt', 'PT'),
            activities: [_activity()],
            textScaler: scale,
          ),
        );
        await tester.pumpAndSettle();

        _expectNoOverflow(tester);
        _expectTextWithinRow(tester, 'a1');
        _expectNothingCut(tester, 'a1');
      });
    }

    testWidgets('an apiary-qualified title is shown whole at 2.0x', (
      tester,
    ) async {
      // The widest title this row can be asked to render, at the widest text
      // the checklist covers.
      _useViewport(tester, _narrowViewport);
      await tester.pumpWidget(
        _buildList(
          locale: const Locale('en', 'GB'),
          activities: [_activity()],
          apiaryNameOf: (_) =>
              'An apiary with a deliberately very long name indeed',
          textScaler: _maxTextScale,
        ),
      );
      await tester.pumpAndSettle();

      _expectNoOverflow(tester);
      _expectTextWithinRow(tester, 'a1');
      _expectNothingCut(tester, 'a1');
    });

    testWidgets('the attribution keeps its screen-reader label at 2.0x '
        '(D-18)', (tester) async {
      // Scaling text must not change what the row ANNOUNCES — the wide/
      // compact semantics parity #632 established has to survive it too.
      _useViewport(tester, _narrowViewport);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _buildList(
          locale: const Locale('en', 'GB'),
          activities: [_activity()],
          textScaler: _maxTextScale,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.bySemanticsLabel(RegExp('Performed by: You')),
        findsOneWidget,
      );
      handle.dispose();
    });

    for (final (scale, rows) in _scaledRowsPerScreen) {
      final label = '${scale.scale(1).toStringAsFixed(1)}x';

      testWidgets('at $label the density budget is restated at $rows rows, '
          'not assumed to still be eight', (tester) async {
        // The honest version of "at least eight activities fit on one phone
        // screen" (#759 AC 2) — see [_scaledRowsPerScreen] for where these
        // numbers come from.
        _useViewport(tester, _narrowViewport);
        await tester.pumpWidget(
          _buildList(
            locale: const Locale('en', 'GB'),
            activities: [for (var i = 0; i < 10; i++) _activity(id: 'a$i')],
            textScaler: scale,
          ),
        );
        await tester.pumpAndSettle();

        final rowHeight = tester.getSize(_row('a0')).height;
        final fit = (_narrowViewport.height / rowHeight).floor();
        expect(
          fit,
          greaterThanOrEqualTo(rows),
          reason:
              'a ${rowHeight.toStringAsFixed(1)}px row at $label only fits '
              '$fit activities on a '
              '${_narrowViewport.height.toInt()}px screen',
        );
      });
    }
  });

  // #789 (FR-UX-2, FR-AX-1): the bottom chrome band [ActivityListView] now
  // reserves belongs to the FULL-SCREEN list only. The same widget is also
  // embedded, shrink-wrapped, as a preview block inside the apiary and
  // journey detail pages, where the page's own scroll view already reserves
  // the band once — reserving it again there would open a 136px hole in the
  // middle of a card.
  //
  // A FORWARD guard, not a reproduction: the unpadded list reserved nothing
  // in either shape, so this passed before #789 too. What it pins is that the
  // fix stayed gated on `reserveBottomChrome` instead of padding every
  // instance, which is the way a sweep would have broken the detail pages.
  group('the bottom chrome band is the full-screen list\'s only (#789)', () {
    testWidgets('the embedded, shrink-wrapped preview reserves nothing', (
      tester,
    ) async {
      _useViewport(tester, const Size(375, 812));
      await tester.pumpWidget(
        _buildList(
          locale: const Locale('en'),
          activities: [for (var i = 0; i < 3; i++) _activity(id: 'a$i')],
          shrinkWrap: true,
        ),
      );
      await tester.pumpAndSettle();

      final list = tester.getRect(find.byKey(const Key('activity-list')));
      final lastRow = tester.getRect(_row('a2'));

      expect(
        list.bottom - lastRow.bottom,
        0.0,
        reason:
            'an embedded preview must end where its last row ends; the band '
            'is the enclosing page\'s to reserve, once, for the whole page',
      );
    });
  });
}
