import 'dart:async';

import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../widget_test.dart' show FakeDeviceLocationService;

/// #829 (FR-UX-1, FR-UX-2): unsaved organization details are not dropped
/// however the screen is left. Run against the live `routerProvider`, because
/// the prompt is the route's own `onExit`.
class _Organization extends OrganizationController {
  bool failSave = false;
  bool saved = false;
  Completer<void>? holdSave;

  @override
  Future<Organization?> build() async => Organization(
    id: 'org-1',
    name: 'Apiário Velho',
    address: '',
    createdBy: 'u1',
    role: 'admin',
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );

  @override
  Future<bool> saveDetails({
    required Organization from,
    required String name,
    required String address,
    required String registrationNumber,
  }) async {
    final hold = holdSave;
    if (hold != null) await hold.future;
    if (failSave) throw Exception('offline');
    return saved = true;
  }
}

class _Profile extends ProfileController {
  @override
  Future<Profile> build() async => Profile(
    id: 'u1',
    name: 'Ana',
    email: 'ana@example.com',
    locale: 'en',
    profileComplete: true,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

class _SignedIn extends Notifier<bool> {
  @override
  bool build() => true;

  void signOut() => state = false;
}

final _signedIn = NotifierProvider<_SignedIn, bool>(_SignedIn.new);

const _details = '/organization/details';
const _nameField = Key('organization-details-name-field');
const _backButton = Key('organization-details-back-button');
const _saveButton = Key('organization-details-save-button');
const _dialog = Key('discard-changes-dialog');

GoRouter _routerOf(WidgetTester tester) =>
    GoRouter.of(tester.element(find.byType(Navigator).first));

String _location(WidgetTester tester) =>
    _routerOf(tester).routerDelegate.currentConfiguration.uri.toString();

Future<_Organization> _openDetails(WidgetTester tester) async {
  final organization = _Organization();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        isAuthenticatedProvider.overrideWith((ref) => ref.watch(_signedIn)),
        deviceLocationServiceProvider.overrideWithValue(
          const FakeDeviceLocationService(),
        ),
        apiariesStreamProvider.overrideWith((ref) => Stream.value(const [])),
        todosStreamProvider.overrideWith((ref) => Stream.value(const <Todo>[])),
        journeysStreamProvider.overrideWith(
          (ref) => Stream.value(const <Journey>[]),
        ),
        activitiesStreamProvider.overrideWith(
          (ref) => Stream.value(const <Activity>[]),
        ),
        profileProvider.overrideWith(_Profile.new),
        organizationProvider.overrideWith(() => organization),
      ],
      child: const BeekeepingitApp(),
    ),
  );
  await tester.pumpAndSettle();
  _routerOf(tester).go(_details);
  await tester.pumpAndSettle();
  return organization;
}

Future<void> _edit(WidgetTester tester) async {
  await tester.enterText(find.byKey(_nameField), 'Apiário Novo');
  await tester.pumpAndSettle();
}

/// The three ways out: the app bar's arrow, the OS back gesture, and the
/// browser's own back, which on web arrives as new route information.
final _exits = <String, Future<void> Function(WidgetTester)>{
  'the app bar back button': (tester) => tester.tap(find.byKey(_backButton)),
  'the OS back gesture': (tester) => tester.binding.handlePopRoute(),
  'browser back': _browserBack,
};

Future<void> _browserBack(WidgetTester tester) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.navigation.name,
      SystemChannels.navigation.codec.encodeMethodCall(
        const MethodCall('pushRouteInformation', <String, Object?>{
          'location': '/account',
          'state': null,
        }),
      ),
      (_) {},
    );

void main() {
  for (final MapEntry(key: name, value: leave) in _exits.entries) {
    group(name, () {
      testWidgets('asks once, and Discard leaves for /account', (tester) async {
        await _openDetails(tester);
        await _edit(tester);

        await leave(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(_dialog), findsOneWidget);

        await tester.tap(find.byKey(const Key('discard-changes-confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(_dialog), findsNothing);
        expect(_location(tester), '/account');
      });

      testWidgets('asks once, and Keep editing keeps the edit', (tester) async {
        await _openDetails(tester);
        await _edit(tester);

        await leave(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(_dialog), findsOneWidget);

        await tester.tap(find.byKey(const Key('discard-changes-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(_dialog), findsNothing);
        expect(_location(tester), _details);
        expect(
          tester.widget<TextFormField>(find.byKey(_nameField)).controller!.text,
          'Apiário Novo',
        );
      });
    });
  }

  testWidgets('browser back while the prompt is open closes it and stays', (
    tester,
  ) async {
    await _openDetails(tester);
    await _edit(tester);

    await tester.tap(find.byKey(_backButton));
    await tester.pumpAndSettle();
    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsNothing);
    expect(_location(tester), '/organization/details');
  });

  testWidgets('leaving mid-save does not prompt', (tester) async {
    final organization = await _openDetails(tester);
    final hold = Completer<void>();
    organization.holdSave = hold;
    await _edit(tester);
    await tester.tap(find.byKey(_saveButton));
    await tester.pump();

    await tester.tap(find.byKey(_backButton));
    await tester.pumpAndSettle();
    expect(find.byKey(_dialog), findsNothing);
    expect(_location(tester), '/account');

    hold.complete();
    await tester.pumpAndSettle();
    expect(organization.saved, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed save leaves the edit guarded', (tester) async {
    final organization = await _openDetails(tester);
    organization.failSave = true;
    await _edit(tester);
    await tester.tap(find.byKey(_saveButton));
    await tester.pumpAndSettle();

    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsOneWidget);
  });

  testWidgets('a saved form leaves without a prompt', (tester) async {
    await _openDetails(tester);
    await _edit(tester);
    await tester.tap(find.byKey(_saveButton));
    await tester.pumpAndSettle();

    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsNothing);
    expect(_location(tester), '/account');
  });

  testWidgets('signing out with unsaved edits is not blocked', (tester) async {
    await _openDetails(tester);
    await _edit(tester);

    ProviderScope.containerOf(tester.element(find.byKey(_nameField)))
        .read(_signedIn.notifier)
        .signOut();
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsNothing);
    expect(_location(tester), '/login');
    expect(tester.takeException(), isNull);
  });
}
